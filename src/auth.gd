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
class_name HazoAuth
extends Node

const CONFIG := "res://config/firebase.json"
const SAVE := "user://account.dat"
const ID := "https://identitytoolkit.googleapis.com/v1/accounts:%s?key=%s"
const TOKEN := "https://securetoken.googleapis.com/v1/token?key=%s"
const PORTS := [47821, 47822, 47823, 47824, 47825]
const FIREBASE_JS := "https://www.gstatic.com/firebasejs/10.14.1/"

signal signed_in
signal failed(reason: String)

var config: Dictionary = {}
var uid := ""
var display_name := ""
var email := ""
var id_token := ""
var refresh_token := ""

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
## verify the token later).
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
	id_token = ""
	refresh_token = ""
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))


func _save() -> void:
	var f := FileAccess.open_encrypted_with_pass(SAVE, FileAccess.WRITE, _key())
	if f != null:
		f.store_string(JSON.stringify({"refresh": refresh_token, "uid": uid,
				"name": display_name, "email": email}))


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


func _lookup(host: Node) -> void:
	var r := await Http.post_json(host, ID % ["lookup", config.apiKey], {"idToken": id_token})
	if r.ok and r.data is Dictionary and not r.data.get("users", []).is_empty():
		var u: Dictionary = r.data.users[0]
		display_name = u.get("displayName", display_name)
		email = u.get("email", email)
	if display_name.is_empty():
		display_name = email.get_slice("@", 0)


# ------------------------------------------------------------ email/password
func email_sign_in(host: Node, p_email: String, password: String, create: bool,
		name := "") -> void:
	var r := await Http.post_json(host, ID % ["signUp" if create else "signInWithPassword",
			config.apiKey], {"email": p_email, "password": password, "returnSecureToken": true})
	if not r.ok:
		failed.emit(_reason(r.data))
		return
	id_token = r.data.get("idToken", "")
	refresh_token = r.data.get("refreshToken", "")
	uid = r.data.get("localId", "")
	email = p_email
	if create and not name.strip_edges().is_empty():
		var u := await Http.post_json(host, ID % ["update", config.apiKey],
				{"idToken": id_token, "displayName": name.strip_edges(), "returnSecureToken": true})
		if u.ok:
			id_token = u.data.get("idToken", id_token)
			refresh_token = u.data.get("refreshToken", refresh_token)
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
			display_name = d.get("name", "")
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
      body:JSON.stringify({refreshToken:u.refreshToken,uid:u.uid,name:u.displayName||'',email:u.email||''})});
    document.body.innerHTML='<h1 style="font-size:64px">&#10003;</h1>';
    setTimeout(()=>window.close(),900);
  }catch(e){m.textContent=e.code||String(e);}
};
</script></body></html>""" % [FIREBASE_JS, FIREBASE_JS, cfg, _state]
