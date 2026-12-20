## The launcher: self-update -> sign in -> get the game -> compile -> launch.
## DESIGN.md §10.3 in hazo-source. Labels, not explanations (§12).
##
## Look (user, 2026-12-06): terminal style, white on black, monospace, square
## corners, thin borders, hover inverts. Colour only where it means
## something: the logo and title, Launch, and buttons that destroy things.
## Five sections:
##
##   +--------+-----------------------+--------+
##   |        |       (empty)         |Account |
##   | Launch +-----------------------+Manage  |
##   |        |  logo  HAZO  versions |Settings|
##   | (bar   |  name  status         |        |
##   | while  +-----------------------+        |
##   | busy)  |       (empty)         |  Quit  |
##   +--------+-----------------------+--------+
##
## Left: one tall Launch button; while anything downloads, updates or
## compiles it IS the progress bar, filling bottom to top. Right: pages.
## A page takes the whole middle (all three strips) until closed.
##
## HAZO_LAUNCHER_TEST=1 runs the whole game path headless with no sign-in
## and starts the game with --headless --quit-after, then exits with the
## game's exit code (tools/test_launcher.sh).
extends Control

const GAME_REPO := "gremstard/hazo"
const GAME_DIR := "user://games/hazo"
const ENGINES_DIR := "user://engines"
const SETTINGS := "user://launcher.cfg"

const BG := Color(0, 0, 0)
const FG := Color(1, 1, 1)
const DIM := Color(0.55, 0.55, 0.55)
const LINE := Color(1, 1, 1, 0.22)
## From the HAZO logo: its amber, its neon green, the launcher icon's blue.
const AMBER := Color(1.0, 0.72, 0.16)
const GREEN := Color(0.49, 1.0, 0.42)
const RED := Color(1.0, 0.33, 0.3)
const FONTS := ["Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "Liberation Mono", "monospace"]

var auth: HazoAuth
var updater: Node
var sync: GameSync
var engine: EngineGodot

var _test := false
var _ready_to_play := false
var _preparing := false
## On the home screen with a profile (or a guest build): Launch may work.
var _home := false
var _busy := false
var _pulse := false              # busy with no fraction to show
var _game_ver := ""
var _settings := ConfigFile.new()

# The frame.
var _launch: Button
## Launch was pressed: the game is starting, nothing more starts it.
var _launched := false
var _bar: ProgressBar
var _bar_fill: StyleBoxFlat
var _bar_text: Label
var _strips: VBoxContainer
var _box: VBoxContainer          # the middle strip's content
var _page: PanelContainer
var _page_title: Label
var _page_box: VBoxContainer
var _page_name := ""
var _tabs := {}                  # page name -> its right-strip Button
var _status: Label
var _ver: Label
var _logo: Texture2D


func _ready() -> void:
	_test = OS.get_environment("HAZO_LAUNCHER_TEST") == "1"
	RenderingServer.set_default_clear_color(BG)
	_settings.load(SETTINGS)
	theme = _make_theme()
	_build_frame()
	auth = HazoAuth.new()
	add_child(auth)
	sync = GameSync.new(GAME_REPO, GAME_DIR)
	sync.progress.connect(_on_progress)
	_game_ver = sync.game_version()
	var shot := _shot_args()
	if shot.has("shot"):
		_take_shot(shot)
		return
	# Option (Alt) held as it opens: straight into the game, offline.
	if not _test and _offline_boot():
		return
	if not _test:
		_apply_window()
	if _test:
		_prepare()
		return
	if not _setting("check_updates", true):
		_after_update()
		return
	updater = preload("res://src/self_update.gd").new()
	add_child(updater)
	updater.changed.connect(_on_self_update)
	_on_self_update()


## Offline (user, 2026-12-17: "if you hold option while the launcher opens,
## it skips the launcher and boots directly, locking you in offline mode (no
## online, just singleplayer)"). With the game and its engine already here
## (offline can't download them) the game starts with `-- --offline`, no
## account passed, and the launcher closes - no update check, no sign-in.
## Nothing installed yet: the launcher opens as usual.
func _offline_boot() -> bool:
	if not _option_held() or not sync.installed() or sync.needs_import():
		return false
	var recipe := sync.recipe()
	if recipe.get("engine", "") != "godot":
		return false
	engine = EngineGodot.new(str(recipe.get("version", "")), ENGINES_DIR)
	if not engine.installed():
		return false
	print("Launcher: Option held - starting the game offline")
	# HAZO_OFFLINE_DRY=1 (tests): say what would start, start nothing.
	if OS.get_environment("HAZO_OFFLINE_DRY") == "1":
		print("Launcher: would run %s --path %s -- --offline" % [engine.game_executable(sync.src), sync.src])
	else:
		engine.launch(sync.src, {"HAZO_OFFLINE": "1"}, PackedStringArray(["--", "--offline"]))
	get_tree().quit.call_deferred()
	return true


## Is Option (Alt; Z on Linux) down right now? Asked of the system, not of Godot's
## input: a key held before our window existed sends us no event.
##   macOS    NSEvent.modifierFlags through JavaScript for Automation
##   Windows  .NET's Control.ModifierKeys through PowerShell
##   Linux    Z instead (user, 2026-12-17: first "If on linux there isn't a
##            way to read ALT, use command or control", then "Just do a key
##            like Z or X"): the X server's keymap through Python's ctypes
##            and libX11 (X11, and XWayland while an X window has focus);
##            else Godot's own state. Without Z held it opens online, as
##            everywhere - HAZO_OFFLINE=1 is only for whoever sets it.
func _option_held() -> bool:
	# HAZO_OFFLINE=1: as if Option were held (tests; Linux without a way to ask).
	if OS.get_environment("HAZO_OFFLINE") == "1":
		return true
	var out := []
	match OS.get_name():
		"macOS":
			if OS.execute("/usr/bin/osascript", ["-l", "JavaScript", "-e",
					"ObjC.import('AppKit'); $.NSEvent.modifierFlags"], out) == 0 and not out.is_empty():
				return (int(str(out[0]).strip_edges()) & (1 << 19)) != 0      # NSEventModifierFlagOption
		"Windows":
			if OS.execute("powershell", ["-NoProfile", "-Command",
					"Add-Type -AssemblyName System.Windows.Forms; [int][System.Windows.Forms.Control]::ModifierKeys"],
					out) == 0 and not out.is_empty():
				return (int(str(out[0]).strip_edges()) & 0x40000) != 0         # Keys.Alt
		"Linux", "FreeBSD":
			# Z is X keycode 52 (evdev KEY_Z 44 + 8).
			var py := "import ctypes\nx = ctypes.cdll.LoadLibrary('libX11.so.6')\n" \
					+ "x.XOpenDisplay.restype = ctypes.c_void_p\nd = x.XOpenDisplay(None)\n" \
					+ "k = (ctypes.c_char * 32)()\nx.XQueryKeymap(ctypes.c_void_p(d), k)\nb = bytes(k)\n" \
					+ "print(int(b[52 // 8] >> (52 % 8) & 1))"
			if OS.execute("python3", ["-c", py], out) == 0 and not out.is_empty():
				return str(out[0]).strip_edges() == "1"
			return Input.is_key_pressed(KEY_Z)
	return Input.is_key_pressed(KEY_ALT)


## Dev: `--windowed -- --shot=<png> --screen=NAME` draws a screen, saves it
## and quits (checking the look without signing in). Screens: main,
## updating, signin, email, profile, account, manage, settings.
func _shot_args() -> Dictionary:
	var args := {}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--") and a.contains("="):
			args[a.get_slice("=", 0).trim_prefix("--")] = a.get_slice("=", 1)
	return args


func _take_shot(args: Dictionary) -> void:
	# A 1600x900 window, not full screen: screenshots must not take over the
	# desktop of whoever is working.
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	DisplayServer.window_set_size(Vector2i(1600, 900))
	var screen: String = args.get("screen", "main")
	if not screen in ["signin", "email", "profile"]:
		auth.display_name = "Player"
		auth.username = "player"
		auth.email = "player@example.com"
		auth.uid = "x"
	match screen:
		"signin":
			_show_sign_in()
		"email":
			_show_email()
		"profile":
			_show_profile()
		"updating":
			_show_main()
			_set_status("Downloading", 0.42)
		_:
			_show_main()
			_ready_to_play = true
			_set_status("", -2.0)
			if screen in ["account", "manage", "settings"]:
				_open_page(screen)
	await get_tree().create_timer(1.5).timeout
	get_viewport().get_texture().get_image().save_png(args["shot"])
	get_tree().quit()


# ------------------------------------------------------------- self update
func _on_self_update() -> void:
	if updater.can_play():
		if updater.changed.is_connected(_on_self_update):
			updater.changed.disconnect(_on_self_update)
		_after_update()
		return
	_show_status_only()
	var st: int = updater.state
	var f := -1.0
	if st == updater.State.DOWNLOADING:
		f = updater.progress
	elif st in [updater.State.MANUAL, updater.State.FAILED]:
		f = -2.0
	_set_status(updater.message, f)


func _after_update() -> void:
	if not auth.available():
		_show_main()            # dev build without Firebase config: guest
		_prepare()
		return
	_show_status_only()
	_set_status("Signing in", -1.0)
	if await auth.restore(self):
		_ensure_profile()
	else:
		_show_sign_in()


# ------------------------------------------------------------------ frame
func _build_frame() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 14)
	add_child(margin)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	margin.add_child(row)

	# Left: Launch, or the progress bar while busy.
	var left := Control.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left.size_flags_stretch_ratio = 0.15
	row.add_child(left)
	_launch = _button("Launch", _on_play, GREEN, 17)
	_launch.set_anchors_preset(Control.PRESET_FULL_RECT)
	_launch.disabled = true
	left.add_child(_launch)
	_bar = ProgressBar.new()
	_bar.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bar.fill_mode = ProgressBar.FILL_BOTTOM_TO_TOP
	_bar.show_percentage = false
	_bar.add_theme_stylebox_override("background", _box_style(BG, FG, 1))
	_bar_fill = _box_style(GREEN, GREEN, 0)
	_bar.add_theme_stylebox_override("fill", _bar_fill)
	_bar.visible = false
	left.add_child(_bar)
	_bar_text = _label("", 13, FG)
	_bar_text.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bar_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_bar_text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_bar_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_bar_text.add_theme_color_override("font_outline_color", BG)
	_bar_text.add_theme_constant_override("outline_size", 8)
	_bar_text.visible = false
	left.add_child(_bar_text)

	# Middle: three strips, or one page over all three.
	var mid := Control.new()
	mid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mid.size_flags_stretch_ratio = 0.70
	row.add_child(mid)
	_strips = VBoxContainer.new()
	_strips.set_anchors_preset(Control.PRESET_FULL_RECT)
	_strips.add_theme_constant_override("separation", 12)
	mid.add_child(_strips)
	for ratio in [1.0, 4.0, 1.0]:
		var strip := PanelContainer.new()
		strip.add_theme_stylebox_override("panel", _box_style(BG, LINE, 1))
		strip.size_flags_vertical = Control.SIZE_EXPAND_FILL
		strip.size_flags_stretch_ratio = ratio
		_strips.add_child(strip)
		if ratio > 1.0:
			var centre := CenterContainer.new()
			strip.add_child(centre)
			_box = VBoxContainer.new()
			_box.custom_minimum_size = Vector2(420, 0)
			_box.add_theme_constant_override("separation", 10)
			centre.add_child(_box)
	_page = PanelContainer.new()
	_page.set_anchors_preset(Control.PRESET_FULL_RECT)
	_page.add_theme_stylebox_override("panel", _box_style(BG, FG, 1, 22))
	_page.visible = false
	mid.add_child(_page)
	var page_v := VBoxContainer.new()
	page_v.add_theme_constant_override("separation", 14)
	_page.add_child(page_v)
	var head := HBoxContainer.new()
	_page_title = _label("", 22, AMBER)
	_page_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_page_title)
	var close := _button("Back", _close_page, FG, 14)
	close.custom_minimum_size = Vector2(110, 36)
	head.add_child(close)
	page_v.add_child(head)
	var rule := ColorRect.new()
	rule.color = LINE
	rule.custom_minimum_size = Vector2(0, 1)
	page_v.add_child(rule)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page_v.add_child(scroll)
	_page_box = VBoxContainer.new()
	_page_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_page_box.add_theme_constant_override("separation", 12)
	scroll.add_child(_page_box)

	# Right: the pages, and Quit (borderless full screen has no close box).
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_stretch_ratio = 0.15
	right.add_theme_constant_override("separation", 12)
	row.add_child(right)
	for page in ["account", "manage", "settings"]:
		var b := _button(page.capitalize(), _open_page.bind(page), FG, 15)
		b.toggle_mode = true
		b.custom_minimum_size.y = 52
		right.add_child(b)
		_tabs[page] = b
	var fill := Control.new()
	fill.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(fill)
	var quit := _button("Quit", func(): get_tree().quit(), DIM, 14)
	quit.custom_minimum_size.y = 44
	right.add_child(quit)


func _clear() -> void:
	for c in _box.get_children():
		_box.remove_child(c)
		c.queue_free()
	_status = null
	_ver = null
	_home = false
	_refresh_launch()


## Logo, title, versions: the home screen and every form start with it.
func _title(big := true) -> void:
	if big:
		var logo := TextureRect.new()
		logo.texture = _game_logo()
		logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		logo.custom_minimum_size = Vector2(0, 120)
		_box.add_child(logo)
	var t := _label("HAZO", 60 if big else 40, AMBER)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_box.add_child(t)
	_ver = _label("", 13, DIM)
	_ver.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_box.add_child(_ver)
	_show_game_version()


## The game's own logo, from its source once it's here; the launcher's
## icon until then.
func _game_logo() -> Texture2D:
	if _logo != null:
		return _logo
	var path := sync.src.path_join("assets/hazologo.png")
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null and not img.is_empty():
			img.resize(256, 256, Image.INTERPOLATE_LANCZOS)
			_logo = ImageTexture.create_from_image(img)
			return _logo
	return load("res://icon.png")


func _status_row() -> void:
	_status = _label("", 13, AMBER)
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_box.add_child(_status)


func _show_status_only() -> void:
	if _status != null and not _home and _box.get_child_count() > 0:
		return
	_clear()
	_title()
	_status_row()


func _show_main() -> void:
	_clear()
	_title()
	if auth.is_signed_in():
		var who := _label(auth.display_name, 16, FG)
		who.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_box.add_child(who)
	_status_row()
	_home = true
	_refresh_launch()


# --------------------------------------------------------------- sign in
func _show_sign_in() -> void:
	_close_page()
	_clear()
	_title(false)
	_box.add_child(_spacer(6))
	_box.add_child(_button("Continue with Google", func():
		_hook_auth()
		_set_status("Browser", -1.0)
		auth.google_sign_in(), FG, 16))
	_box.add_child(_button("Email", _show_email, DIM, 14))
	_status_row()


func _show_email() -> void:
	auth.cancel_google()
	_clear()
	_title(false)
	var email := _field("Email")
	var password := _field("Password")
	password.secret = true
	# No name here: every account picks a username and display name next
	# (_show_profile), Google or email alike.
	_box.add_child(email)
	_box.add_child(password)
	# The one warning the user asked for (2026-12-05).
	_box.add_child(_label("!  No password reset", 12, AMBER))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var go := func(create: bool):
		_hook_auth()
		_set_status("Signing in", -1.0)
		auth.email_sign_in(self, email.text.strip_edges(), password.text, create)
	var a := _button("Sign in", go.bind(false), FG, 15)
	var b := _button("Create", go.bind(true), FG, 15)
	a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(a)
	row.add_child(b)
	_box.add_child(row)
	_box.add_child(_button("Back", _show_sign_in, DIM, 13))
	_status_row()


func _hook_auth() -> void:
	if not auth.signed_in.is_connected(_on_signed_in):
		auth.signed_in.connect(_on_signed_in)
		auth.failed.connect(func(why): _set_status(why, -2.0))


func _on_signed_in() -> void:
	_ensure_profile()


# ---------------------------------------------------------------- profile
## Every account needs a username and a display name before Launch (user,
## 2026-12-05). A saved profile carries an offline launch; without one the
## profile screen shows and saving says what is wrong.
func _ensure_profile() -> void:
	_show_status_only()
	_set_status("Profile", -1.0)
	var r := await auth.load_profile(self)
	if r == "ok" or (r in ["offline", "error"] and auth.has_profile()):
		_show_main()
		_prepare()
	else:
		_show_profile()


func _show_profile() -> void:
	_close_page()
	_clear()
	_title(false)
	var user := _field("Username  (private)")
	user.max_length = HazoAuth.USERNAME_MAX
	# Typing is cleaned as it goes (lower case, a-z 0-9 _), so what you see
	# is what you get - no error after the fact.
	user.text_changed.connect(func(t: String):
		var c := HazoAuth.clean_username(t)
		if c != t:
			var caret := user.caret_column - (t.length() - c.length())
			user.text = c
			user.caret_column = clampi(caret, 0, c.length()))
	var shown := _field("Display name")
	shown.max_length = HazoAuth.DISPLAY_MAX
	_box.add_child(user)
	_box.add_child(shown)
	var save := func():
		_set_status("Saving", -1.0)
		var why := await auth.create_profile(self, user.text, shown.text)
		if why.is_empty():
			_show_main()
			_prepare()
		else:
			_set_status(why, -2.0)
	_box.add_child(_button("Continue", save, AMBER, 16))
	_box.add_child(_button("Sign out", func():
		auth.sign_out()
		_show_sign_in(), DIM, 13))
	_status_row()
	user.grab_focus.call_deferred()


# ---------------------------------------------------------- get the game
func _prepare() -> void:
	if _preparing:
		return
	_preparing = true
	_ready_to_play = false
	if _page_name == "manage":
		_open_page("manage", true)       # its buttons wait while this runs
	var r := await sync.update(self)
	if r == "failed" or (r == "offline" and not sync.installed()):
		_end_prepare("Offline" if r == "offline" else "Download failed")
		_finish_test(1)
		return
	var recipe := sync.recipe()
	if recipe.get("engine", "") != "godot":
		_end_prepare("Unknown engine")
		_finish_test(1)
		return
	engine = EngineGodot.new(str(recipe.get("version", "")), ENGINES_DIR)
	_game_ver = sync.game_version()
	_logo = null
	_show_game_version()
	engine.progress.connect(_on_progress)
	if not await engine.ensure(self):
		_end_prepare("Engine download failed")
		_finish_test(1)
		return
	if sync.needs_import():
		if not await engine.import_project(self, sync.src):
			_end_prepare("Compile failed")
			_finish_test(1)
			return
		sync.mark_imported()
	_ready_to_play = true
	_end_prepare("" if r != "offline" else "Offline")
	if _home:
		_show_main()            # the game's own logo, now it's here
	if _test:
		_on_play()


func _end_prepare(message: String) -> void:
	_preparing = false
	_set_status(message, -2.0)
	if _page_name == "manage":
		_open_page("manage", true)


## "HAZO Δ.7.3   ·   Launcher 1.1", from the game source's project.godot.
func _show_game_version() -> void:
	if _ver == null:
		return
	var v := HazoVersion.pretty_game(_game_ver)
	_ver.text = ("HAZO %s   ·   " % v if not v.is_empty() else "") \
			+ "Launcher " + HazoVersion.pretty()


func _on_play() -> void:
	if not _ready_to_play or _launched:
		return
	# Once only (user, 2026-12-20: "for some reason two hazo's booted up"):
	# the launcher stays open 1.5 s after Launch, and a second click or a
	# double-click in that time started a second game.
	_launched = true
	if _launch != null:
		_launch.disabled = true
	var env := auth.game_env() if auth.is_signed_in() else {}
	if _test:
		print("Launcher: starting the game headless")
		var out := []
		for k in env:
			OS.set_environment(k, str(env[k]))
		var code := OS.execute(engine.executable(true), ["--headless", "--path", sync.src,
				"--quit-after", "300"], out, true)
		var text := "".join(out)
		var errors := text.count("SCRIPT ERROR") + text.count("\nERROR:")
		print("Launcher: game exited %d, %d errors" % [code, errors])
		_finish_test(0 if code == 0 and errors == 0 else 1)
		return
	engine.launch(sync.src, env)
	if _setting("close_on_launch", true):
		# Out of the way: the game wants the RAM more than we do.
		await get_tree().create_timer(1.5).timeout
		get_tree().quit()
	else:
		# Staying open: Launch works again once this game has had time to
		# come up, for a second game on purpose.
		await get_tree().create_timer(5.0).timeout
		_launched = false
		_refresh_launch()


func _finish_test(code: int) -> void:
	if _test:
		print("Launcher: done (%d)" % code)
		get_tree().quit(code)


# ------------------------------------------------------------- feedback
## fraction: 0..1 bar, -1 busy (the bar pulses), -2 not busy.
func _on_progress(fraction: float, label: String) -> void:
	_set_status(label, fraction)


func _set_status(text: String, fraction: float) -> void:
	if _test and not text.is_empty():
		print("Launcher: %s %s" % [text, "" if fraction < 0 else "%d%%" % int(fraction * 100)])
	_busy = fraction > -2.0
	_pulse = _busy and fraction < 0.0
	if _busy:
		_bar_text.text = text + ("\n%d%%" % int(fraction * 100.0) if fraction >= 0.0 else "")
		_bar.value = fraction * 100.0 if fraction >= 0.0 else 100.0
		_bar_fill.bg_color = GREEN
	# Busy words live in the bar; what's left over (errors, "Offline") under
	# the title.
	if _status != null:
		_status.text = "" if _busy else text
	_refresh_launch()


func _refresh_launch() -> void:
	if _launch == null:
		return
	# While busy the strip IS the bar: no Launch to press (user, 2026-12-06:
	# "When updating, remove the play icon").
	_launch.visible = not _busy
	_bar.visible = _busy
	_bar_text.visible = _busy
	_launch.disabled = not (_ready_to_play and _home) or _launched
	set_process(_busy)


func _process(_delta: float) -> void:
	# Busy with no fraction: the full bar breathes.
	if _pulse:
		_bar_fill.bg_color = Color(GREEN, 0.25 + 0.35 * (0.5 + 0.5 * sin(Time.get_ticks_msec() / 260.0)))


# ------------------------------------------------------------------ pages
func _open_page(page: String, refresh := false) -> void:
	if page == _page_name and not refresh:
		_close_page()
		return
	_page_name = page
	for k in _tabs:
		(_tabs[k] as Button).set_pressed_no_signal(k == page)
	for c in _page_box.get_children():
		_page_box.remove_child(c)
		c.queue_free()
	_page_title.text = page.capitalize()
	match page:
		"account":
			_page_account()
		"manage":
			_page_manage()
		"settings":
			_page_settings()
	_strips.visible = false
	_page.visible = true


func _close_page() -> void:
	_page_name = ""
	for k in _tabs:
		(_tabs[k] as Button).set_pressed_no_signal(false)
	if _page != null:
		_page.visible = false
		_strips.visible = true


func _page_account() -> void:
	if not auth.is_signed_in():
		if not auth.available():
			_page_box.add_child(_label("Guest", 16, DIM))
			return
		_page_box.add_child(_label("Not signed in", 16, DIM))
		_page_box.add_child(_button("Sign in", _show_sign_in, FG, 15, 220))
		return
	var name_field := _field("Display name")
	name_field.text = auth.display_name
	name_field.max_length = HazoAuth.DISPLAY_MAX
	name_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var msg := _label("", 13, AMBER)
	var save := _button("Save", Callable(), AMBER, 14, 110)
	var do_save := func():
		save.disabled = true
		msg.text = "..."
		var why := await auth.change_display_name(self, name_field.text)
		save.disabled = false
		msg.text = why if not why.is_empty() else "Saved"
		name_field.text = auth.display_name
	save.pressed.connect(do_save)
	name_field.text_submitted.connect(func(_t): do_save.call())
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 10)
	line.add_child(name_field)
	line.add_child(save)
	_page_box.add_child(_row("Display name", line))
	_page_box.add_child(msg)
	_page_box.add_child(_row("Username", _label(auth.username, 15, FG)))
	if not auth.email.is_empty():
		_page_box.add_child(_row("Email", _label(auth.email, 15, FG)))
	_page_box.add_child(_spacer(10))
	_page_box.add_child(_button("Sign out", func():
		# The game stays installed; Launch waits for a profile again.
		auth.sign_out()
		_show_sign_in(), RED, 14, 160))


## Installs. One today; more will appear when servers run different
## versions (they update on the weekly wipe), so it is a list.
func _page_manage() -> void:
	_page_box.add_child(_label("Game", 13, DIM))
	if sync.installed():
		_page_box.add_child(_install_row())
	else:
		var none := HBoxContainer.new()
		none.add_child(_label("Not installed", 15, DIM))
		var fill := Control.new()
		fill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		none.add_child(fill)
		var install := _button("Install", _prepare, GREEN, 14, 120)
		install.disabled = _preparing
		none.add_child(install)
		_page_box.add_child(none)
	_page_box.add_child(_spacer(8))
	_page_box.add_child(_label("Engines", 13, DIM))
	var engines_dir := ProjectSettings.globalize_path(ENGINES_DIR)
	var found := false
	var folders := DirAccess.get_directories_at(engines_dir) \
			if DirAccess.dir_exists_absolute(engines_dir) else PackedStringArray()
	for e in folders:
		found = true
		_page_box.add_child(_engine_row(engines_dir.path_join(e), e))
	if not found:
		_page_box.add_child(_label("None", 15, DIM))


func _install_row() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 10)
	var v := sync.game_version()
	var name := _label("HAZO " + (HazoVersion.pretty_game(v) if not v.is_empty() else "?"), 17, FG)
	name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(name)
	var size := _label("", 13, DIM)
	line.add_child(size)
	_measure(sync.dir, size)
	box.add_child(line)
	var path := _label(sync.dir, 12, DIM)
	path.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	path.clip_text = true
	box.add_child(path)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 10)
	buttons.add_child(_button("Open folder", func(): OS.shell_open(sync.dir), FG, 13, 150))
	var repair := _button("Repair", func():
		_wipe(sync.dir, true), FG, 13, 120)
	repair.disabled = _preparing
	buttons.add_child(repair)
	var remove := _confirm_button("Remove", func(): _wipe(sync.dir, false), 120)
	remove.disabled = _preparing
	buttons.add_child(remove)
	box.add_child(buttons)
	return box


func _engine_row(path: String, folder: String) -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 10)
	var name := _label(folder.replace("godot-", "Godot "), 15, FG)
	name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(name)
	var size := _label("", 13, DIM)
	line.add_child(size)
	_measure(path, size)
	var wanted := str(sync.recipe().get("version", ""))
	if folder == "godot-" + wanted:
		var used := _label("in use", 13, GREEN)
		used.custom_minimum_size.x = 120
		used.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		line.add_child(used)
	else:
		var remove := _confirm_button("Remove", func():
			_wipe(path, false), 120)
		remove.disabled = _preparing
		line.add_child(remove)
	return line


## Size of a folder, filled in when counted (off the main thread).
func _measure(path: String, into: Label) -> void:
	var t := Thread.new()
	t.start(GameSync.tree_size.bind(path))
	while t.is_alive():
		await get_tree().process_frame
	var bytes: int = t.wait_to_finish()
	if is_instance_valid(into):
		into.text = String.humanize_size(bytes)


## Deletes a folder off the main thread. `reinstall`: then fetch it again.
func _wipe(path: String, reinstall: bool) -> void:
	if _preparing:
		return
	_preparing = true
	if path == sync.dir:
		_ready_to_play = false
		sync.forget()
	_set_status("Removing", -1.0)
	var t := Thread.new()
	t.start(GameSync.remove_tree.bind(path))
	while t.is_alive():
		await get_tree().process_frame
	t.wait_to_finish()
	_preparing = false
	_set_status("", -2.0)
	if reinstall:
		_prepare()
	if _page_name == "manage":
		_open_page("manage", true)


## Asks once, in place: the button turns red and must be pressed again.
func _confirm_button(text: String, action: Callable, width: int) -> Button:
	var b := _button(text, Callable(), FG, 13, width)
	var armed := [false]
	b.pressed.connect(func():
		if armed[0]:
			action.call()
		else:
			armed[0] = true
			b.text = "Sure?"
			_accent(b, RED))
	b.focus_exited.connect(func():
		armed[0] = false
		b.text = text
		_accent(b, FG))
	return b


func _page_settings() -> void:
	_page_box.add_child(_toggle("Close on launch", "close_on_launch", true, Callable()))
	_page_box.add_child(_toggle("Full screen", "fullscreen", true, func(_v): _apply_window()))
	_page_box.add_child(_toggle("Check for launcher updates", "check_updates", true, Callable()))


## "[x] Label": a checkbox the terminal way.
func _toggle(text: String, key: String, default: bool, on_change: Callable) -> Button:
	var b := _button("", Callable(), FG, 15)
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size = Vector2(0, 44)
	var show := func():
		b.text = ("[x]  " if _setting(key, default) else "[ ]  ") + text
	show.call()
	b.pressed.connect(func():
		var v: bool = not _setting(key, default)
		_settings.set_value("launcher", key, v)
		_settings.save(SETTINGS)
		show.call()
		if on_change.is_valid():
			on_change.call(v))
	return b


func _setting(key: String, default: Variant) -> Variant:
	return _settings.get_value("launcher", key, default)


func _apply_window() -> void:
	if _setting("fullscreen", true):
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		var screen := DisplayServer.window_get_current_screen()
		var area := DisplayServer.screen_get_usable_rect(screen)
		var size := Vector2i(mini(1280, area.size.x), mini(760, area.size.y))
		DisplayServer.window_set_size(size)
		DisplayServer.window_set_position(area.position + (area.size - size) / 2)


# --------------------------------------------------------------- widgets
func _make_theme() -> Theme:
	var t := Theme.new()
	var f := SystemFont.new()
	f.font_names = PackedStringArray(FONTS)
	t.default_font = f
	t.default_font_size = 15
	t.set_color("font_color", "Label", FG)
	t.set_stylebox("normal", "LineEdit", _box_style(BG, DIM, 1, 10))
	t.set_stylebox("focus", "LineEdit", _box_style(Color(0, 0, 0, 0), FG, 1, 10))
	t.set_stylebox("read_only", "LineEdit", _box_style(BG, LINE, 1, 10))
	t.set_color("font_color", "LineEdit", FG)
	t.set_color("caret_color", "LineEdit", FG)
	t.set_color("font_placeholder_color", "LineEdit", DIM)
	t.set_color("selection_color", "LineEdit", Color(1, 1, 1, 0.3))
	t.set_stylebox("scroll", "VScrollBar", _box_style(BG, BG, 0, 0))
	t.set_stylebox("grabber", "VScrollBar", _box_style(DIM, DIM, 0, 2))
	t.set_stylebox("grabber_highlight", "VScrollBar", _box_style(FG, FG, 0, 2))
	t.set_stylebox("grabber_pressed", "VScrollBar", _box_style(FG, FG, 0, 2))
	return t


func _box_style(bg: Color, border: Color, width: int, pad := 12) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(width)
	s.set_content_margin_all(pad)
	s.anti_aliasing = false
	return s


func _label(text: String, size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c


## Outlined in `color`; hover and pressed fill with it and the text goes
## black - a terminal's inverse video.
func _button(text: String, on_press: Callable, color := FG, size := 15, width := 0) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(width, 46)
	b.add_theme_font_size_override("font_size", size)
	b.focus_mode = Control.FOCUS_ALL
	_accent(b, color)
	if width > 0:
		# A set width means "this wide", not "fill the row".
		b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	if on_press.is_valid():
		b.pressed.connect(on_press)
	return b


func _accent(b: Button, color: Color) -> void:
	b.add_theme_stylebox_override("normal", _box_style(BG, color, 1))
	b.add_theme_stylebox_override("hover", _box_style(color, color, 1))
	b.add_theme_stylebox_override("pressed", _box_style(color, color, 1))
	b.add_theme_stylebox_override("hover_pressed", _box_style(color.lightened(0.15), color, 1))
	b.add_theme_stylebox_override("disabled", _box_style(BG, Color(color, 0.25), 1))
	b.add_theme_stylebox_override("focus", _box_style(Color(0, 0, 0, 0), color, 2))
	b.add_theme_color_override("font_color", color)
	b.add_theme_color_override("font_focus_color", color)
	b.add_theme_color_override("font_hover_color", BG)
	b.add_theme_color_override("font_pressed_color", BG)
	b.add_theme_color_override("font_hover_pressed_color", BG)
	b.add_theme_color_override("font_disabled_color", Color(color, 0.3))


func _field(placeholder: String) -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.custom_minimum_size = Vector2(0, 42)
	e.add_theme_font_size_override("font_size", 15)
	return e


## A labelled line on a page: name left, value right.
func _row(name: String, value: Control) -> HBoxContainer:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 14)
	var l := _label(name, 14, DIM)
	l.custom_minimum_size = Vector2(170, 0)
	line.add_child(l)
	value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(value)
	return line
