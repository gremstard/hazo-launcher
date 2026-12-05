## Accounts: Firebase Auth over its REST API (the launcher is a "Web app" in
## the Firebase project). DESIGN.md §10.3 in hazo-source.
##
## Google is the default sign-in (user, 2026-12-05). A desktop app can't host
## Google's popup itself, so the launcher serves a one-page site on
## http://localhost:<port>, opens it in the player's browser, and that page
## signs in with Firebase's own JS SDK, then posts the result back to the
## launcher. `localhost` is a Firebase authorised domain by default. A random
## state value in the page's address keeps other web pages from posting a
## login into it.
##
## Email + password works too, with a warning in the UI: there is no
## password reset for it.
##
## The refresh token is kept encrypted (key from this machine's id), so the
## player stays signed in between launches.
##
## After the first sign-in the player picks a PROFILE (user, 2026-12-05):
## a username - private, unique, what friend requests will use - and a
## display name, what other players see. The Google/email account's own name
## is never shown. Profiles live in Cloud Firestore (same Firebase project),
## read and written over its REST API with the player's ID token; the
## security rules that keep usernames unique are in DESIGN.md §10.3.
class_name HazoAuth
extends Node

const CONFIG := "res://config/firebase.json"
const SAVE := "user://account.dat"
const ID := "https://identitytoolkit.googleapis.com/v1/accounts:%s?key=%s"
const TOKEN := "https://securetoken.googleapis.com/v1/token?key=%s"
const PORTS := [47821, 47822, 47823, 47824, 47825]
const FIREBASE_JS := "https://www.gstatic.com/firebasejs/10.14.1/"
const FIRESTORE := "https://firestore.googleapis.com/v1/projects/%s/databases/(default)/documents"
## Usernames: lower case letters, digits and _, 3-16 long. Lower case only so
## "Ash" and "ash" can't be two people. The Firestore rules check the same.
const USERNAME_MIN := 3
const USERNAME_MAX := 16
const DISPLAY_MAX := 24

signal signed_in
signal failed(reason: String)

var config: Dictionary = {}
var uid := ""
var display_name := ""
var email := ""
var id_token := ""
var refresh_token := ""
## Private: never sent to the game or shown to other players.
var username := ""

var _servers: Array[TCPServer] = []
var _clients: Array = []      # [StreamPeerTCP, buffer]
var _state := ""
var _port := 0


func _ready() -> void:
	var f := FileAccess.open(CONFIG, FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if d is Dictionary and d.has("apiKey"):
			config = d
	set_process(false)


func available() -> bool:
	return not config.is_empty()


func is_signed_in() -> bool:
	return not uid.is_empty()


## The environment the game gets (the game uses the name now; servers will
## verify the token later). The name is the profile's DISPLAY name; the
## username stays in the launcher.
func game_env() -> Dictionary:
	return {"HAZO_ACCOUNT_NAME": display_name, "HAZO_ACCOUNT_ID": uid,
			"HAZO_ID_TOKEN": id_token}


# ------------------------------------------------------------- saved login
## Back to a saved account. Online: refreshed tokens. Offline: the saved name
## still lets the player into their installed game.
func restore(host: Node) -> bool:
	var f := FileAccess.open_encrypted_with_pass(SAVE, FileAccess.READ, _key())
	if f == null:
		return false
	var d = JSON.parse_string(f.get_as_text())
	if not (d is Dictionary):
		return false
	refresh_token = d.get("refresh", "")
	uid = d.get("uid", "")
	display_name = d.get("name", "")
	email = d.get("email", "")
	username = d.get("username", "")
	if refresh_token.is_empty():
		return false
	var r := await _refresh(host)
	if r == "rejected":
		sign_out()
		return false
	return is_signed_in()


func sign_out() -> void:
	uid = ""
	display_name = ""
	email = ""
	username = ""
	id_token = ""
	refresh_token = ""
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))


func _save() -> void:
	var f := FileAccess.open_encrypted_with_pass(SAVE, FileAccess.WRITE, _key())
	if f != null:
		f.store_string(JSON.stringify({"refresh": refresh_token, "uid": uid,
				"name": display_name, "email": email, "username": username}))


## Machine-bound key. Some platforms have no unique id: then a random key
## kept next to the account file (still keeps the token out of plain text).
func _key() -> String:
	var id := OS.get_unique_id()
	if id.is_empty():
		var kp := "user://machine.key"
		var f := FileAccess.open(kp, FileAccess.READ)
		if f != null:
			id = f.get_as_text()
		else:
			id = Crypto.new().generate_random_bytes(24).hex_encode()
			var w := FileAccess.open(kp, FileAccess.WRITE)
			if w != null:
				w.store_string(id)
	return "hazo-launcher:" + id


## "ok", "offline" or "rejected".
func _refresh(host: Node) -> String:
	var r := await Http.fetch_json(host, TOKEN % config.get("apiKey", ""),
			PackedStringArray(["Content-Type: application/x-www-form-urlencoded"]),
			HTTPClient.METHOD_POST, "grant_type=refresh_token&refresh_token=" + refresh_token.uri_encode())
	if r.code == 0:
		return "offline"
	if not r.ok or not (r.data is Dictionary):
		return "rejected"
	id_token = r.data.get("id_token", "")
	refresh_token = r.data.get("refresh_token", refresh_token)
	uid = r.data.get("user_id", uid)
	await _lookup(host)
	_save()
	return "ok"


## Only the email: the display name comes from the profile, never from the
## Google account (load_profile).
func _lookup(host: Node) -> void:
	var r := await Http.post_json(host, ID % ["lookup", config.apiKey], {"idToken": id_token})
	if r.ok and r.data is Dictionary and not r.data.get("users", []).is_empty():
		var u: Dictionary = r.data.users[0]
		email = u.get("email", email)


# ------------------------------------------------------------------ profile
func has_profile() -> bool:
	return not username.is_empty() and not display_name.is_empty()


func _fs() -> String:
	return FIRESTORE % config.get("projectId", "")


func _bearer() -> PackedStringArray:
	return PackedStringArray(["Authorization: Bearer " + id_token,
			"Content-Type: application/json"])


## Reads users/{uid}. "ok" (profile loaded), "missing" (never made one),
## "offline" (no network: the saved profile stands), or "error".
func load_profile(host: Node) -> String:
	var r := await Http.fetch_json(host, "%s/users/%s" % [_fs(), uid], _bearer())
	if r.code == 0:
		return "offline"
	if r.code == 404:
		# Firestore says 404 both for "no such document" and "no database";
		# the second one's message is about the database.
		if _firestore_message(r.data).contains("database"):
			return "error"
		username = ""
		return "missing"
	if not r.ok or not (r.data is Dictionary):
		return "error"
	var f: Dictionary = r.data.get("fields", {})
	username = str(f.get("username", {}).get("stringValue", ""))
	display_name = str(f.get("displayName", {}).get("stringValue", ""))
	_save()
	if has_profile():
		_claim_display_name(host)
	return "ok" if has_profile() else "missing"


## Profiles made before display names were unique hold no claim: take it
## now if it's free, so nobody new can pick the same name. Best effort, in
## the background - a name already claimed by someone else just stays.
func _claim_display_name(host: Node) -> void:
	var dk := display_key(display_name)
	if dk.is_empty():
		return
	var root := "projects/%s/databases/(default)/documents" % config.get("projectId", "")
	var body := {"writes": [{"update": {"name": "%s/displaynames/%s" % [root, dk],
			"fields": {"uid": {"stringValue": uid}}}, "currentDocument": {"exists": false}}]}
	Http.fetch_json(host, "%s:commit" % _fs(), _bearer(), HTTPClient.METHOD_POST, JSON.stringify(body))


## Lower case, only [a-z0-9_]: what the username field turns typing into.
static func clean_username(text: String) -> String:
	var out := ""
	for c in text.to_lower():
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "_":
			out += c
	return out.substr(0, USERNAME_MAX)


## Display names may be anything printable; control characters and runs of
## spaces go.
static func clean_display_name(text: String) -> String:
	var out := ""
	for c in text:
		# No "/": the name, lower-cased, is the key of its claim document
		# (display_key), and Firestore keys can't hold one.
		if c.unicode_at(0) >= 32 and c.unicode_at(0) != 127 and c != "/":
			out += c
	while out.contains("  "):
		out = out.replace("  ", " ")
	return out.strip_edges().substr(0, DISPLAY_MAX)


## Display names are unique too (user, 2026-12-06: "detect if a display
## name was taken on setting it"), case-blind: "Riz" and "riz" are the same
## name. Claimed like usernames, at displaynames/{display_key} - see
## firestore.rules.
static func display_key(d: String) -> String:
	var k := clean_display_name(d).to_lower()
	if k in [".", ".."] or (k.begins_with("__") and k.ends_with("__")):
		return ""
	return k


## Claims the username and writes the profile in ONE commit, so a username
## can't be half-taken. Returns "" on success, else a couple of words.
func create_profile(host: Node, p_username: String, p_display: String) -> String:
	var u := clean_username(p_username)
	var d := clean_display_name(p_display)
	if u.length() < USERNAME_MIN:
		return "Username too short"
	if d.is_empty():
		return "Display name"
	# Taken? (A get, so the reply is a clear yes/no; the commit's precondition
	# still guards the race between two people picking it at once.)
	var look := await Http.fetch_json(host, "%s/usernames/%s" % [_fs(), u], _bearer())
	if look.code == 0:
		return "Offline"
	if look.ok:
		return "Username taken"
	var dk := display_key(d)
	if dk.is_empty():
		return "Display name"
	var dlook := await Http.fetch_json(host, "%s/displaynames/%s" % [_fs(), dk.uri_encode()], _bearer())
	if dlook.code == 0:
		return "Offline"
	if dlook.ok:
		return "Display name taken"
	var root := "projects/%s/databases/(default)/documents" % config.get("projectId", "")
	var body := {"writes": [
		{"update": {"name": "%s/usernames/%s" % [root, u],
				"fields": {"uid": {"stringValue": uid}}},
		 "currentDocument": {"exists": false}},
		{"update": {"name": "%s/displaynames/%s" % [root, dk],
				"fields": {"uid": {"stringValue": uid}}},
		 "currentDocument": {"exists": false}},
		{"update": {"name": "%s/users/%s" % [root, uid],
				"fields": {"username": {"stringValue": u}, "displayName": {"stringValue": d}}},
		 "currentDocument": {"exists": false}},
	]}
	var r := await Http.fetch_json(host, "%s:commit" % _fs(), _bearer(),
			HTTPClient.METHOD_POST, JSON.stringify(body))
	if r.code == 0:
		return "Offline"
	if not r.ok:
		var st := _firestore_status(r.data)
		if st in ["FAILED_PRECONDITION", "ALREADY_EXISTS"]:
			# Someone took one of them between the look and the commit.
			var again := await Http.fetch_json(host, "%s/usernames/%s" % [_fs(), u], _bearer())
			return "Username taken" if again.ok else "Display name taken"
		push_warning("Profile commit: %d %s" % [r.code, _firestore_message(r.data)])
		return "Couldn't save"
	username = u
	display_name = d
	_save()
	await _set_auth_name(host, d)
	return ""


## The Auth account's own name too, so the ID token a server will check
## later carries the display name, not the Google one. Not fatal.
func _set_auth_name(host: Node, d: String) -> void:
	var up := await Http.post_json(host, ID % ["update", config.apiKey],
			{"idToken": id_token, "displayName": d, "returnSecureToken": true})
	if up.ok and up.data is Dictionary:
		id_token = up.data.get("idToken", id_token)
		refresh_token = up.data.get("refreshToken", refresh_token)
		_save()


## A new display name (launcher Account page, 2026-12-06). Unique ignoring
## case, like create_profile. ONE commit: claim the new name, rewrite the
## profile, let go of the old claim - firestore.rules checks each write
## against the state after the others (getAfter). Returns "" or a couple of
## words.
func change_display_name(host: Node, p_display: String) -> String:
	var d := clean_display_name(p_display)
	var dk := display_key(d)
	if d.is_empty() or dk.is_empty():
		return "Display name"
	if d == display_name:
		return ""
	if username.is_empty():
		return "No profile"
	var old_key := display_key(display_name)
	# Who holds the new name, and the old one? (Rules refuse deleting a claim
	# that isn't ours or isn't there, which would sink the whole commit.)
	var new_holder := await _claim_holder(host, dk)
	if new_holder == "?":
		return "Offline"
	if not new_holder.is_empty() and new_holder != uid:
		return "Display name taken"
	var old_holder := ""
	if not old_key.is_empty() and old_key != dk:
		old_holder = await _claim_holder(host, old_key)
	var root := "projects/%s/databases/(default)/documents" % config.get("projectId", "")
	var writes := []
	if new_holder.is_empty():
		writes.append({"update": {"name": "%s/displaynames/%s" % [root, dk],
				"fields": {"uid": {"stringValue": uid}}}, "currentDocument": {"exists": false}})
	writes.append({"update": {"name": "%s/users/%s" % [root, uid],
			"fields": {"username": {"stringValue": username}, "displayName": {"stringValue": d}}},
			"currentDocument": {"exists": true}})
	if old_holder == uid:
		writes.append({"delete": "%s/displaynames/%s" % [root, old_key]})
	var r := await Http.fetch_json(host, "%s:commit" % _fs(), _bearer(),
			HTTPClient.METHOD_POST, JSON.stringify({"writes": writes}))
	if r.code == 0:
		return "Offline"
	if not r.ok:
		if _firestore_status(r.data) in ["FAILED_PRECONDITION", "ALREADY_EXISTS"]:
			return "Display name taken"     # claimed between the look and the commit
		push_warning("Display name commit: %d %s" % [r.code, _firestore_message(r.data)])
		return "Couldn't save"
	display_name = d
	_save()
	await _set_auth_name(host, d)
	return ""


## The uid holding displaynames/{key}: "" if nobody, "?" if offline/unknown.
func _claim_holder(host: Node, key: String) -> String:
	var r := await Http.fetch_json(host, "%s/displaynames/%s" % [_fs(), key.uri_encode()], _bearer())
	if r.code == 404:
		return ""
	if not r.ok or not (r.data is Dictionary):
		return "?"
	return str(r.data.get("fields", {}).get("uid", {}).get("stringValue", "?"))


static func _firestore_status(data) -> String:
	if data is Array and not data.is_empty():
		data = data[0]
	if data is Dictionary:
		return str(data.get("error", {}).get("status", ""))
	return ""


static func _firestore_message(data) -> String:
	if data is Array and not data.is_empty():
		data = data[0]
	if data is Dictionary:
		return str(data.get("error", {}).get("message", ""))
	return ""


# ------------------------------------------------------------ email/password
func email_sign_in(host: Node, p_email: String, password: String, create: bool) -> void:
	var r := await Http.post_json(host, ID % ["signUp" if create else "signInWithPassword",
			config.apiKey], {"email": p_email, "password": password, "returnSecureToken": true})
	if not r.ok:
		failed.emit(_reason(r.data))
		return
	id_token = r.data.get("idToken", "")
	refresh_token = r.data.get("refreshToken", "")
	uid = r.data.get("localId", "")
	email = p_email
	await _lookup(host)
	_save()
	signed_in.emit()


## Firebase's error codes, in a few words.
static func _reason(data) -> String:
	var code := ""
	if data is Dictionary:
		code = str(data.get("error", {}).get("message", ""))
	if code.begins_with("EMAIL_EXISTS"):
		return "Email taken"
	if code.begins_with("INVALID_EMAIL"):
		return "Invalid email"
	if code.begins_with("WEAK_PASSWORD"):
		return "Password too short"
	if code.begins_with("TOO_MANY_ATTEMPTS"):
		return "Too many tries"
	if code.begins_with("OPERATION_NOT_ALLOWED"):
		return "Sign-in method off"
	if code.is_empty():
		return "Offline"
	return "Wrong email or password"


# -------------------------------------------------------------------- Google
func google_sign_in() -> void:
	_stop_server()
	_state = Crypto.new().generate_random_bytes(16).hex_encode()
	for port in PORTS:
		var s4 := TCPServer.new()
		if s4.listen(port, "127.0.0.1") == OK:
			_servers.append(s4)
			# Browsers may try ::1 for "localhost" first.
			var s6 := TCPServer.new()
			if s6.listen(port, "::1") == OK:
				_servers.append(s6)
			_port = port
			break
	if _servers.is_empty():
		failed.emit("No free port")
		return
	set_process(true)
	var url := "http://localhost:%d/?s=%s" % [_port, _state]
	if OS.get_environment("HAZO_AUTH_NO_BROWSER") == "1":
		print("Auth: " + url)     # tools/test_auth_page.sh drives it with curl
	else:
		OS.shell_open(url)


func _process(_delta: float) -> void:
	for s in _servers:
		while s.is_connection_available():
			_clients.append([s.take_connection(), PackedByteArray()])
	for c in _clients.duplicate():
		var peer: StreamPeerTCP = c[0]
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_clients.erase(c)
			continue
		var n := peer.get_available_bytes()
		if n > 0:
			c[1].append_array(peer.get_data(n)[1])
		var req := (c[1] as PackedByteArray).get_string_from_utf8()
		var head_end := req.find("\r\n\r\n")
		if head_end < 0:
			continue
		var body_len := 0
		for line in req.substr(0, head_end).split("\r\n"):
			if line.to_lower().begins_with("content-length:"):
				body_len = line.get_slice(":", 1).strip_edges().to_int()
		if c[1].size() < head_end + 4 + body_len:
			continue
		_handle(peer, req.substr(0, head_end), req.substr(head_end + 4))
		_clients.erase(c)


func _handle(peer: StreamPeerTCP, head: String, body: String) -> void:
	var first := head.get_slice("\r\n", 0).split(" ")
	var method := first[0]
	var path := first[1] if first.size() > 1 else "/"
	if method == "GET" and path.begins_with("/?s=" + _state):
		_reply(peer, 200, "text/html; charset=utf-8", _page())
	elif method == "POST" and path == "/done?s=" + _state:
		_reply(peer, 200, "text/plain", "ok")
		var d = JSON.parse_string(body)
		if d is Dictionary and not str(d.get("refreshToken", "")).is_empty():
			_stop_server()
			refresh_token = d["refreshToken"]
			uid = d.get("uid", "")
			email = d.get("email", "")
			# Trade the browser's token for our own: proves it came from Google.
			if await _refresh(get_parent()) == "ok":
				signed_in.emit()
			else:
				sign_out()
				failed.emit("Sign-in failed")
	else:
		_reply(peer, 404, "text/plain", "")


func _reply(peer: StreamPeerTCP, code: int, type: String, text: String) -> void:
	var body := text.to_utf8_buffer()
	var head := "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" \
			% [code, "OK" if code == 200 else "Not Found", type, body.size()]
	peer.put_data(head.to_utf8_buffer())
	peer.put_data(body)
	peer.disconnect_from_host()


func _stop_server() -> void:
	for s in _servers:
		s.stop()
	_servers.clear()
	_clients.clear()
	set_process(false)


func cancel_google() -> void:
	_stop_server()


## The page the browser shows: one button. Labels, not explanations.
func _page() -> String:
	var cfg := JSON.stringify({"apiKey": config.apiKey, "authDomain": config.get("authDomain", ""),
			"projectId": config.get("projectId", "")})
	return """<!doctype html><html><head><meta charset="utf-8"><title>HAZO</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
body{background:#16181d;color:#e8e8e8;font-family:system-ui,sans-serif;margin:0;height:100vh;display:flex;align-items:center;justify-content:center}
h1{letter-spacing:.3em;font-weight:600;margin:0 0 28px}
button{font:inherit;font-size:17px;padding:14px 30px;border:0;border-radius:8px;background:#e8e8e8;color:#16181d;cursor:pointer}
#m{margin-top:16px;font-size:13px;opacity:.6;min-height:1em}
</style></head><body><div style="text-align:center">
<h1>HAZO</h1><button id="b">Continue with Google</button><div id="m"></div></div>
<script src="%sfirebase-app-compat.js"></script>
<script src="%sfirebase-auth-compat.js"></script>
<script>
firebase.initializeApp(%s);
const m=document.getElementById('m');
document.getElementById('b').onclick=async()=>{
  try{
    const r=await firebase.auth().signInWithPopup(new firebase.auth.GoogleAuthProvider());
    const u=r.user;
    await fetch('/done?s=%s',{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({refreshToken:u.refreshToken,uid:u.uid,email:u.email||''})});
    document.body.innerHTML='<h1 style="font-size:64px">&#10003;</h1>';
    setTimeout(()=>window.close(),900);
  }catch(e){m.textContent=e.code||String(e);}
};
</script></body></html>""" % [FIREBASE_JS, FIREBASE_JS, cfg, _state]
