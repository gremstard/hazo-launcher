## The launcher: self-update -> sign in -> get the game -> compile -> play.
## DESIGN.md §10.3 in hazo-source. Labels, not explanations (§12): the
## status line says one or two words, progress is a bar.
##
## HAZO_LAUNCHER_TEST=1 runs the whole game path headless with no sign-in
## and starts the game with --headless --quit-after, then exits with the
## game's exit code (tools/test_launcher.sh).
extends Control

const GAME_REPO := "gremstard/hazo"
const GAME_DIR := "user://games/hazo"
const ENGINES_DIR := "user://engines"

const BG := Color(0.086, 0.094, 0.114)
const PANEL := Color(0.13, 0.14, 0.17)
const TEXT := Color(0.91, 0.91, 0.91)
const DIM := Color(0.55, 0.56, 0.6)
const WARN := Color(0.95, 0.72, 0.3)

var auth: HazoAuth
var updater: Node
var sync: GameSync
var engine: EngineGodot
var _ver: Label

var _test := false
var _ready_to_play := false
var _box: VBoxContainer
var _play: Button
var _bar: ProgressBar
var _status: Label
var _account: HBoxContainer
var _account_name: Label


func _ready() -> void:
	_test = OS.get_environment("HAZO_LAUNCHER_TEST") == "1"
	RenderingServer.set_default_clear_color(BG)
	_build_frame()
	auth = HazoAuth.new()
	add_child(auth)
	var shot := _shot_args()
	if shot.has("shot"):
		_take_shot(shot)
		return
	sync = GameSync.new(GAME_REPO, GAME_DIR)
	sync.progress.connect(_on_progress)
	if _test:
		_prepare()
		return
	updater = preload("res://src/self_update.gd").new()
	add_child(updater)
	updater.changed.connect(_on_self_update)
	_on_self_update()


## Dev: `--windowed -- --shot=<png> --screen=main|signin|email|profile` draws that
## screen, saves it and quits (checking the look without signing in). Pass
## --windowed: the project starts full screen otherwise.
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
	match args.get("screen", "main"):
		"signin":
			_show_sign_in()
		"email":
			_show_email()
		"profile":
			_show_profile()
		_:
			auth.display_name = "Player"
			auth.uid = "x"
			_show_main()
			_set_status("Compiling", 0.62)
	await get_tree().create_timer(1.0).timeout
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
	_set_status(updater.message, updater.progress if updater.state == updater.State.DOWNLOADING else -1.0)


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
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)
	_box = VBoxContainer.new()
	_box.custom_minimum_size = Vector2(380, 0)
	_box.add_theme_constant_override("separation", 12)
	centre.add_child(_box)

	# The launcher's own number alone read as the GAME's (user, 2026-12-06:
	# "How are we still on 0.1?"). Both, named: the game's once it's here.
	var ver := _label("Launcher " + HazoVersion.pretty(), 12, DIM)
	_ver = ver
	ver.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	ver.position = Vector2(14, -26)
	ver.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(ver)

	# Borderless full screen (user, 2026-12-05), so the window has no close
	# button: a quiet Quit, top left. (Not Esc: it would quit mid-typing.)
	var quit := _button("Quit", func(): get_tree().quit(), 12, true)
	quit.position = Vector2(8, 8)
	add_child(quit)

	# Top right: who is signed in, and the way out.
	_account = HBoxContainer.new()
	_account.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_account.alignment = BoxContainer.ALIGNMENT_END
	_account.offset_left = -420
	_account.offset_right = -12
	_account.offset_top = 8
	_account.add_theme_constant_override("separation", 10)
	_account_name = _label("", 13, DIM)
	_account.add_child(_account_name)
	_account.add_child(_button("Sign out", func():
		auth.sign_out()
		_show_sign_in(), 12, true))
	_account.visible = false
	add_child(_account)


func _clear() -> void:
	for c in _box.get_children():
		_box.remove_child(c)
		c.queue_free()
	_play = null
	_bar = null
	_status = null


func _title() -> void:
	var t := _label("HAZO", 56, TEXT)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_box.add_child(t)
	_box.add_child(_spacer(16))


func _progress_row() -> void:
	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.custom_minimum_size = Vector2(0, 4)
	var bg := StyleBoxFlat.new()
	bg.bg_color = PANEL
	var fg := StyleBoxFlat.new()
	fg.bg_color = TEXT
	_bar.add_theme_stylebox_override("background", bg)
	_bar.add_theme_stylebox_override("fill", fg)
	_bar.visible = false
	_box.add_child(_bar)
	_status = _label("", 13, DIM)
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_box.add_child(_status)


func _show_status_only() -> void:
	if _status != null and _play == null:
		return
	_clear()
	_title()
	_progress_row()


func _show_main() -> void:
	_clear()
	_title()
	_play = _button("Launch", _on_play, 22)   # "Play" until 2026-12-06 (user)
	_play.custom_minimum_size.y = 58
	_play.disabled = not _ready_to_play
	_box.add_child(_play)
	_progress_row()
	_refresh_account()


func _refresh_account() -> void:
	_account.visible = auth.is_signed_in()
	_account_name.text = auth.display_name


# --------------------------------------------------------------- sign in
func _show_sign_in() -> void:
	_clear()
	_title()
	_account.visible = false
	_box.add_child(_button("Continue with Google", func():
		_hook_auth()
		_set_status("Browser", -1.0)
		auth.google_sign_in(), 18))
	_box.add_child(_button("Email", _show_email, 14, true))
	_progress_row()


func _show_email() -> void:
	auth.cancel_google()
	_clear()
	_title()
	var email := _field("Email")
	var password := _field("Password")
	password.secret = true
	# No name here: every account picks a username and display name next
	# (_show_profile), Google or email alike.
	_box.add_child(email)
	_box.add_child(password)
	# The one warning the user asked for (2026-12-05).
	_box.add_child(_label("⚠  No password reset", 12, WARN))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var go := func(create: bool):
		_hook_auth()
		_set_status("Signing in", -1.0)
		auth.email_sign_in(self, email.text.strip_edges(), password.text, create)
	var a := _button("Sign in", go.bind(false), 16)
	var b := _button("Create", go.bind(true), 16)
	a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(a)
	row.add_child(b)
	_box.add_child(row)
	_box.add_child(_button("Back", _show_sign_in, 13, true))
	_progress_row()


func _hook_auth() -> void:
	if not auth.signed_in.is_connected(_on_signed_in):
		auth.signed_in.connect(_on_signed_in)
		auth.failed.connect(func(why): _set_status(why, -2.0))


func _on_signed_in() -> void:
	_ensure_profile()


# ---------------------------------------------------------------- profile
## Every account needs a username and a display name before Play (user,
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
	_clear()
	_title()
	_account.visible = false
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
	_box.add_child(_button("Continue", save, 18))
	_box.add_child(_button("Sign out", func():
		auth.sign_out()
		_show_sign_in(), 13, true))
	_progress_row()
	user.grab_focus.call_deferred()


# ---------------------------------------------------------- get the game
func _prepare() -> void:
	_ready_to_play = false
	var r := await sync.update(self)
	if r == "failed" or (r == "offline" and not sync.installed()):
		_set_status("Offline" if r == "offline" else "Download failed", -2.0)
		_finish_test(1)
		return
	var recipe := sync.recipe()
	if recipe.get("engine", "") != "godot":
		_set_status("Unknown engine", -2.0)
		_finish_test(1)
		return
	engine = EngineGodot.new(str(recipe.get("version", "")), ENGINES_DIR)
	_show_game_version()
	engine.progress.connect(_on_progress)
	if not await engine.ensure(self):
		_set_status("Engine download failed", -2.0)
		_finish_test(1)
		return
	if sync.needs_import():
		if not await engine.import_project(self, sync.src):
			_set_status("Compile failed", -2.0)
			_finish_test(1)
			return
		sync.mark_imported()
	_ready_to_play = true
	_set_status("" if r != "offline" else "Offline", -2.0)
	if _play != null:
		_play.disabled = false
	if _test:
		_on_play()


## "HAZO Δ.3.0   ·   Launcher 0.2", from the game source's project.godot.
func _show_game_version() -> void:
	var cfg := ConfigFile.new()
	if _ver == null or cfg.load(sync.src.path_join("project.godot")) != OK:
		return
	var v := str(cfg.get_value("application", "config/version", ""))
	var p := v.split(".")
	var stages := {"delta": "Δ", "beta": "β", "alpha": "α", "omega": "Ω"}
	if p.size() == 3 and stages.has(p[0]):
		v = "%s.%s.%s" % [stages[p[0]], p[1], p[2]]
	if not v.is_empty():
		_ver.text = "HAZO %s   ·   Launcher %s" % [v, HazoVersion.pretty()]


func _on_play() -> void:
	if not _ready_to_play:
		return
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
	# Out of the way: the game wants the RAM more than we do.
	await get_tree().create_timer(1.5).timeout
	get_tree().quit()


func _finish_test(code: int) -> void:
	if _test:
		print("Launcher: done (%d)" % code)
		get_tree().quit(code)


# ------------------------------------------------------------- feedback
## fraction: 0..1 bar, -1 busy (bar full width pulsing), -2 no bar.
func _on_progress(fraction: float, label: String) -> void:
	_set_status(label, fraction)


func _set_status(text: String, fraction: float) -> void:
	if _test and not text.is_empty():
		print("Launcher: %s %s" % [text, "" if fraction < 0 else "%d%%" % int(fraction * 100)])
	if _status == null:
		return
	_status.text = text
	_bar.visible = fraction > -2.0
	if fraction >= 0.0:
		_bar.value = fraction * 100.0
	elif fraction > -2.0:
		_bar.value = 100.0 * (0.5 + 0.5 * sin(Time.get_ticks_msec() / 300.0))


# --------------------------------------------------------------- widgets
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


func _button(text: String, on_press: Callable, size := 16, flat := false) -> Button:
	var b := Button.new()
	b.text = text
	b.flat = flat
	b.add_theme_font_size_override("font_size", size)
	if not flat:
		b.custom_minimum_size = Vector2(0, 46)
		var n := StyleBoxFlat.new()
		n.bg_color = PANEL
		n.set_corner_radius_all(6)
		var h := n.duplicate()
		h.bg_color = PANEL.lightened(0.12)
		var d := n.duplicate()
		d.bg_color = PANEL.darkened(0.25)
		b.add_theme_stylebox_override("normal", n)
		b.add_theme_stylebox_override("hover", h)
		b.add_theme_stylebox_override("pressed", h)
		b.add_theme_stylebox_override("disabled", d)
		b.add_theme_color_override("font_color", TEXT)
		b.add_theme_color_override("font_disabled_color", DIM)
	else:
		b.add_theme_color_override("font_color", DIM)
		b.add_theme_color_override("font_hover_color", TEXT)
	b.pressed.connect(on_press)
	return b


func _field(placeholder: String) -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.custom_minimum_size = Vector2(0, 40)
	e.add_theme_font_size_override("font_size", 15)
	return e
