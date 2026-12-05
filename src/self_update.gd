## The launcher's own update (DESIGN.md §10.3 in hazo-source). Launcher
## updates are rare, but every start checks.
##
## Fetches gremstard/hazo-launcher's manifest.json. Newer version listed ->
## the launcher downloads the build for this platform, checks its SHA-256,
## swaps it in over itself and restarts. Offline -> carry on with this one.
## Can't write over the install (read-only folder, macOS App Translocation of
## an app run straight from Downloads) -> the new build goes to Downloads and
## is shown in the file manager.
##
## Which download is "ours" comes from a feature tag in each export preset
## (hazo_windows_x64 ...). Skipped when run from the editor, or headless
## unless HAZO_UPDATE_TEST=1.
extends Node

## The launcher repo. HAZO_MANIFEST_URL overrides it
## (tests serve a fake manifest from localhost).
const MANIFEST_URL := "https://raw.githubusercontent.com/gremstard/hazo-launcher/main/manifest.json"
const RELEASES_PAGE := "https://github.com/gremstard/hazo-launcher/releases/latest"
## What the archives hold: "HAZO Launcher.app" on macOS, a "HAZO Launcher"
## folder elsewhere (tools/release.sh).
const BUNDLE := "HAZO Launcher"
const CHECK_TIMEOUT := 8.0

## Download names, also the manifest's keys. tools/release.sh uses the same.
const BUILD_KEYS := ["windows-x64", "windows-arm64", "macos-apple-silicon",
		"macos-intel", "linux-x64", "linux-arm64"]

enum State { SKIPPED, CHECKING, UP_TO_DATE, OFFLINE, DOWNLOADING, INSTALLING,
		MANUAL, FAILED }

signal changed

var state := State.SKIPPED
var message := ""
var latest := ""
## 0..1 while downloading.
var progress := 0.0
## Where a player can fetch the build by hand.
var page_url := RELEASES_PAGE

var _http: HTTPRequest
var _entry: Dictionary
var _archive := ""
var _test := false


func _ready() -> void:
	_test = OS.get_environment("HAZO_UPDATE_TEST") == "1"
	if OS.has_feature("editor") or OS.has_feature("steam"):
		return
	if DisplayServer.get_name() == "headless" and not _test:
		return
	check()


## True when the menu may start a game.
func can_play() -> bool:
	return state in [State.SKIPPED, State.UP_TO_DATE, State.OFFLINE]


func check() -> void:
	_clear_old_downloads()
	_to(State.CHECKING, "Checking")
	_new_http()
	_http.timeout = CHECK_TIMEOUT
	_http.request_completed.connect(_on_manifest, CONNECT_ONE_SHOT)
	var url := OS.get_environment("HAZO_MANIFEST_URL")
	if url.is_empty():
		url = MANIFEST_URL
	# raw.githubusercontent caches for minutes; a query string skips that.
	url += "?t=%d" % int(Time.get_unix_time_from_system())
	if _http.request(url) != OK:
		_to(State.OFFLINE, "Offline")


## The download that matches this build.
static func build_key() -> String:
	for k in BUILD_KEYS:
		if OS.has_feature("hazo_" + str(k).replace("-", "_")):
			return k
	var arm := Engine.get_architecture_name().begins_with("arm")
	match OS.get_name():
		"Windows":
			return "windows-arm64" if arm else "windows-x64"
		"macOS":
			return "macos-apple-silicon" if arm else "macos-intel"
		_:
			return "linux-arm64" if arm else "linux-x64"


func _process(_delta: float) -> void:
	if state == State.DOWNLOADING and _http != null:
		var total := float(_entry.get("size", 0))
		if total <= 0.0:
			total = maxf(1.0, float(_http.get_body_size()))
		progress = clampf(_http.get_downloaded_bytes() / total, 0.0, 1.0)
		message = "Updating"
		changed.emit()


# ------------------------------------------------------------------ check
func _on_manifest(result: int, code: int, _headers: PackedStringArray,
		body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_to(State.OFFLINE, "Offline")
		return
	var m = JSON.parse_string(body.get_string_from_utf8())
	# "version", not "latest": "latest" is the legacy field kept for
	# delta.0.0 launchers (HazoVersion.LEGACY_LATEST).
	if not (m is Dictionary) or HazoVersion.parse(str(m.get("version", ""))).is_empty():
		_to(State.OFFLINE, "Offline")
		return
	latest = str(m["version"])
	page_url = str(m.get("page", RELEASES_PAGE))
	if HazoVersion.compare(latest, HazoVersion.current()) <= 0:
		_to(State.UP_TO_DATE, "")
		return
	_entry = (m.get("builds", {}) as Dictionary).get(build_key(), {})
	if _entry.is_empty() or str(_entry.get("url", "")).is_empty():
		_to(State.MANUAL, "Update on the releases page")
		return
	_download()


# --------------------------------------------------------------- download
func _download() -> void:
	var dir := _updates_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	_archive = dir.path_join(str(_entry.get("file", "update.zip")).get_file())
	_new_http()
	_http.timeout = 0.0                     # big file: no overall timeout
	_http.use_threads = true
	_http.download_chunk_size = 1 << 20
	_http.download_file = _archive
	_http.request_completed.connect(_on_downloaded, CONNECT_ONE_SHOT)
	progress = 0.0
	_to(State.DOWNLOADING, "Updating")
	if _http.request(str(_entry["url"])) != OK:
		_to(State.FAILED, "Update failed")


func _on_downloaded(result: int, code: int, _headers: PackedStringArray,
		_body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_to(State.FAILED, "Update failed")
		return
	var want := str(_entry.get("sha256", "")).to_lower()
	if not want.is_empty() and FileAccess.get_sha256(_archive) != want:
		_to(State.FAILED, "Update failed")
		return
	progress = 1.0
	_to(State.INSTALLING, "Installing")
	# Let the menu draw "Installing" before extraction blocks for a moment.
	await get_tree().process_frame
	await get_tree().process_frame
	_install()


# ---------------------------------------------------------------- install
func _install() -> void:
	var stage := _updates_dir().path_join("staged")
	_remove_tree(stage)
	DirAccess.make_dir_recursive_absolute(stage)
	if not _extract(_archive, stage):
		_to(State.FAILED, "Update failed")
		return

	# What gets replaced. macOS: the .app bundle. Windows/Linux: the files in
	# the folder holding the executable (copied over, never the folder
	# itself - it might be someone's Downloads).
	var exe := OS.get_executable_path()
	var target := exe.get_base_dir()
	var fresh := stage.path_join(BUNDLE)
	if OS.get_name() == "macOS":
		target = exe.get_base_dir().get_base_dir().get_base_dir()
		fresh = stage.path_join(BUNDLE + ".app")
	if not DirAccess.dir_exists_absolute(fresh):
		_to(State.FAILED, "Update failed")
		return

	if not _can_replace(target):
		_hand_over(fresh)
		return
	var script := _write_swap_script(fresh, target)
	if script.is_empty():
		_hand_over(fresh)
		return
	var pid: int
	if OS.get_name() == "Windows":
		pid = OS.create_process("cmd.exe", ["/c", script])
	else:
		pid = OS.create_process("/bin/sh", [script])
	if pid <= 0:
		_hand_over(fresh)
		return
	_to(State.INSTALLING, "Restarting")
	await get_tree().create_timer(1.0).timeout
	get_tree().quit()


func _extract(archive: String, into: String) -> bool:
	var out := []
	var code: int
	match OS.get_name():
		"macOS":
			# ditto keeps the bundle's symlinks and signature intact.
			code = OS.execute("/usr/bin/ditto", ["-x", "-k", archive, into], out, true)
		"Windows":
			# tar.exe (bsdtar) ships with Windows 10 1803+ and reads .zip.
			var tar := OS.get_environment("SystemRoot").path_join("System32/tar.exe")
			code = OS.execute(tar, ["-xf", archive, "-C", into], out, true)
		_:
			code = OS.execute("tar", ["-xzf", archive, "-C", into], out, true)
	if code != 0:
		push_warning("Updater: extract failed (%d): %s" % [code, "".join(out)])
	return code == 0


func _can_replace(target: String) -> bool:
	if target.contains("/AppTranslocation/"):
		return false        # macOS ran us from a read-only random mount
	if OS.get_name() == "macOS" and not target.ends_with(".app"):
		return false
	var probe := (target.get_base_dir() if OS.get_name() == "macOS" else target) \
			.path_join(".hazo-write-test")
	var f := FileAccess.open(probe, FileAccess.WRITE)
	if f == null:
		return false
	f.close()
	DirAccess.remove_absolute(probe)
	return true


## Waits for this process to exit, puts the new build in place, relaunches.
func _write_swap_script(fresh: String, target: String) -> String:
	var pid := OS.get_process_id()
	var args := OS.get_cmdline_args()
	var lines: PackedStringArray = []
	var path: String
	if OS.get_name() == "Windows":
		path = _updates_dir().path_join("apply.cmd")
		var exe_name := _first_file(fresh, ".exe")
		var quoted := " ".join(Array(args).map(func(a): return "\"%s\"" % a))
		lines = [
			"@echo off",
			"rem Written by HAZO's updater (scripts/release/updater.gd).",
			":wait",
			"tasklist /FI \"PID eq %d\" 2>nul | find \"%d\" >nul" % [pid, pid],
			"if not errorlevel 1 ( timeout /t 1 /nobreak >nul & goto wait )",
			"robocopy \"%s\" \"%s\" /E /MOVE /NFL /NDL /NJH /NJS >nul" % [
				fresh.replace("/", "\\"), target.replace("/", "\\")],
			"start \"\" \"%s\" %s" % [target.path_join(exe_name).replace("/", "\\"), quoted],
		]
	else:
		path = _updates_dir().path_join("apply.sh")
		var quoted := " ".join(Array(args).map(func(a): return _sh(a)))
		lines = [
			"#!/bin/sh",
			"# Written by HAZO's updater (scripts/release/updater.gd).",
			"while kill -0 %d 2>/dev/null; do sleep 0.2; done" % pid,
		]
		if OS.get_name() == "macOS":
			var exe_name := _first_file(fresh.path_join("Contents/MacOS"), "")
			var old := target + ".old-update"
			lines.append_array([
				"rm -rf %s" % _sh(old),
				"mv %s %s || exit 1" % [_sh(target), _sh(old)],
				"if ! mv %s %s; then mv %s %s; exit 1; fi" % [
					_sh(fresh), _sh(target), _sh(old), _sh(target)],
				"rm -rf %s" % _sh(old),
				"%s %s &" % [_sh(target.path_join("Contents/MacOS").path_join(exe_name)), quoted],
			])
		else:
			var exe_name := _first_file(fresh, "." + _linux_arch())
			lines.append_array([
				"cp -Rf %s/. %s/ || exit 1" % [_sh(fresh), _sh(target)],
				"rm -rf %s" % _sh(fresh),
				"chmod +x %s" % _sh(target.path_join(exe_name)),
				"%s %s &" % [_sh(target.path_join(exe_name)), quoted],
			])
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return ""
	f.store_string("\n".join(lines) + "\n")
	f.close()
	return path


## Can't install in place: leave the new build in Downloads and show it.
func _hand_over(fresh: String) -> void:
	var dl := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	var dest := dl.path_join(fresh.get_file().get_basename() + "-" + latest
			+ ("." + fresh.get_extension() if fresh.get_extension() != "" else ""))
	_remove_tree(dest)
	if DirAccess.rename_absolute(fresh, dest) != OK:
		dest = fresh
	OS.shell_show_in_file_manager(dest)
	_to(State.MANUAL, "New launcher in Downloads")


# ---------------------------------------------------------------- helpers
func _to(s: State, msg: String) -> void:
	state = s
	message = msg
	print("SelfUpdate: %s - %s" % [State.find_key(s), msg])
	changed.emit()
	if _test and s in [State.UP_TO_DATE, State.OFFLINE, State.MANUAL, State.FAILED]:
		get_tree().quit()


func _new_http() -> void:
	if _http != null:
		_http.queue_free()
	_http = HTTPRequest.new()
	add_child(_http)


func _updates_dir() -> String:
	return OS.get_user_data_dir().path_join("updates")


func _clear_old_downloads() -> void:
	_remove_tree(_updates_dir())


## Recursive delete through the OS: app bundles hold framework symlinks
## that a DirAccess walk would follow into.
func _remove_tree(path: String) -> void:
	if DirAccess.dir_exists_absolute(path):
		if OS.get_name() == "Windows":
			OS.execute("cmd.exe", ["/c", "rmdir", "/s", "/q", path.replace("/", "\\")])
		else:
			OS.execute("rm", ["-rf", path])
	elif FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _first_file(dir: String, suffix: String) -> String:
	var d := DirAccess.open(dir)
	if d == null:
		return "HAZO"
	for f in d.get_files():
		if suffix.is_empty() or f.ends_with(suffix):
			return f
	return "HAZO"


func _linux_arch() -> String:
	return "arm64" if Engine.get_architecture_name().begins_with("arm") else "x86_64"


static func _sh(s: String) -> String:
	return "'" + s.replace("'", "'\\''") + "'"
