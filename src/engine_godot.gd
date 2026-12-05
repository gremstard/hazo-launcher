## The "godot" engine recipe: fetch the official Godot editor build a game
## asks for (launcher.json: {"engine": "godot", "version": "4.7.2-stable"}),
## import ("compile") the source, run it.
##
## The official build is signed by the Godot Foundation, and files the
## launcher downloads carry no quarantine / Mark-of-the-Web, so the game runs
## without a Gatekeeper or SmartScreen prompt. Other engines get their own
## recipe next to this one.
class_name EngineGodot
extends RefCounted

const RELEASES := "https://github.com/godotengine/godot/releases/download/%s/"

var version: String
var dir: String               # engines/godot-<version>
## (fraction 0..1 or -1, short label)
signal progress(fraction: float, label: String)


func _init(p_version: String, engines_dir: String) -> void:
	version = p_version
	dir = ProjectSettings.globalize_path(engines_dir).path_join("godot-" + version)


## The archive for this machine. Windows on ARM takes the x64 build: there
## is no ARM64 Windows editor for 4.7.2, and the game's voxel library is x64
## only there anyway; Windows 11 runs it under emulation.
func _archive() -> String:
	var v := "Godot_v%s_" % version
	match OS.get_name():
		"macOS":
			return v + "macos.universal.zip"
		"Windows":
			return v + "win64.exe.zip"
		_:
			return v + ("linux.arm64.zip" if Engine.get_architecture_name().begins_with("arm")
					else "linux.x86_64.zip")


## The binary that runs games. `console` = the Windows console twin, which
## gives the importer's output a pipe.
func executable(console := false) -> String:
	var v := "Godot_v%s_" % version
	match OS.get_name():
		"macOS":
			return dir.path_join("Godot.app/Contents/MacOS/Godot")
		"Windows":
			return dir.path_join(v + ("win64_console.exe" if console else "win64.exe"))
		_:
			return dir.path_join(v + ("linux.arm64" if Engine.get_architecture_name().begins_with("arm")
					else "linux.x86_64"))


func installed() -> bool:
	return FileAccess.file_exists(executable())


func ensure(host: Node) -> bool:
	if installed():
		return true
	var file := _archive()
	var zip := dir + ".zip"
	var r := await Http.download(host, RELEASES % version + file, zip,
			func(done: int, total: int):
				progress.emit(float(done) / total if total > 0 else -1.0, "Engine"))
	if not r.ok:
		return false
	progress.emit(-1.0, "Engine")
	var sums := await Http.fetch(host, RELEASES % version + "SHA512-SUMS.txt")
	if sums.ok and not _sha512_matches(zip, file, (sums.body as PackedByteArray).get_string_from_utf8()):
		DirAccess.remove_absolute(zip)
		return false
	DirAccess.make_dir_recursive_absolute(dir)
	var ok := _extract(zip)
	DirAccess.remove_absolute(zip)
	if ok and OS.get_name() == "Linux":
		OS.execute("chmod", ["+x", executable()])
	return ok and installed()


## Godot has no SHA-512 in HashingContext; the OS tools do. If no tool
## answers, HTTPS from GitHub is the check.
func _sha512_matches(path: String, name: String, sums: String) -> bool:
	var want := ""
	for line in sums.split("\n"):
		if line.strip_edges().ends_with(name):
			want = line.split(" ", false)[0].to_lower()
	if want.is_empty():
		return true
	var out := []
	if OS.get_name() == "Windows":
		OS.execute("certutil", ["-hashfile", path, "SHA512"], out)
	else:
		OS.execute("shasum", ["-a", "512", path], out)
	var text := "".join(out).to_lower().replace(" ", "")
	if text.is_empty():
		return true
	return text.contains(want)


func _extract(zip: String) -> bool:
	if OS.get_name() == "macOS":
		# ditto keeps the signed bundle intact.
		return OS.execute("/usr/bin/ditto", ["-x", "-k", zip, dir]) == 0
	var z := ZIPReader.new()
	if z.open(zip) != OK:
		return false
	for f in z.get_files():
		if f.ends_with("/"):
			continue
		var w := FileAccess.open(dir.path_join(f.get_file()), FileAccess.WRITE)
		if w == null:
			z.close()
			return false
		w.store_buffer(z.read_file(f))
		w.close()
	z.close()
	return true


## "Compile": Godot's import of every asset into the source's .godot/.
## Progress comes from the importer's own "[ NN% ]" lines.
func import_project(host: Node, project: String) -> bool:
	var p := OS.execute_with_pipe(executable(true), ["--headless", "--path", project, "--import"])
	if p.is_empty():
		return false
	var pipe: FileAccess = p["stdio"]
	var re := RegEx.create_from_string("\\[\\s*(\\d+)%\\s*\\]")
	var last := [0.0]
	var t := Thread.new()
	t.start(func():
		while pipe.is_open() and pipe.get_error() == OK:
			var line := pipe.get_line()
			var m := re.search(line)
			if m != null:
				last[0] = m.get_string(1).to_float() / 100.0)
	# stderr drained too: an unread pipe fills up and stalls the importer.
	var err_pipe: FileAccess = p["stderr"]
	var t2 := Thread.new()
	t2.start(func():
		while err_pipe.is_open() and err_pipe.get_error() == OK:
			err_pipe.get_line())
	while OS.is_process_running(p["pid"]):
		progress.emit(last[0], "Compiling")
		await host.get_tree().process_frame
	t.wait_to_finish()
	t2.wait_to_finish()
	return OS.get_process_exit_code(p["pid"]) == 0


## Starts the game. `env` goes in through the environment, not the command
## line, so tokens don't show up in process lists.
func launch(project: String, env: Dictionary, extra_args := PackedStringArray()) -> int:
	for k in env:
		OS.set_environment(k, str(env[k]))
	var args := PackedStringArray(["--path", project])
	args.append_array(extra_args)
	return OS.create_process(executable(), args)
