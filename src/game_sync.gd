## Keeps a local copy of a game's source in step with its public repo.
## DESIGN.md §10.3 (in hazo-source).
##
## First install: the commit's zip (one download). After that: GitHub's tree
## for the new commit is compared with the saved index (path -> blob sha) and
## only changed files are fetched from raw.githubusercontent; deleted files
## are removed. The engine's import cache (.godot/) is never touched, so an
## update re-imports only what changed.
##
## Two GitHub API calls per update (commit + tree): far inside the 60/hour
## anonymous limit. Unreachable GitHub = keep the copy we have.
class_name GameSync
extends RefCounted

## A big change is cheaper as one zip than as hundreds of small requests.
const ZIP_IF_MORE_THAN := 300
const PARALLEL := 6

var repo: String
var dir: String               # where this game lives under user://
var src: String               # absolute path of the source copy
var state: Dictionary = {}    # {commit, index: {path: sha}, imported: commit}

## (fraction 0..1 or -1, short label)
signal progress(fraction: float, label: String)


func _init(p_repo: String, p_dir: String) -> void:
	repo = p_repo
	dir = ProjectSettings.globalize_path(p_dir)
	src = dir.path_join("src")
	var f := FileAccess.open(dir.path_join("state.json"), FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if d is Dictionary:
			state = d


func installed() -> bool:
	return not str(state.get("commit", "")).is_empty() and DirAccess.dir_exists_absolute(src)


func needs_import() -> bool:
	return state.get("imported", "") != state.get("commit", "") \
			or not DirAccess.dir_exists_absolute(src.path_join(".godot"))


func mark_imported() -> void:
	state["imported"] = state.get("commit", "")
	_save()


## The launcher.json at the source root: which engine, which version.
func recipe() -> Dictionary:
	var f := FileAccess.open(src.path_join("launcher.json"), FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return d if d is Dictionary else {}


## Brings the copy up to date. Returns "updated", "current", "offline" or
## "failed".
func update(host: Node) -> String:
	progress.emit(-1.0, "Checking")
	var head := await Http.fetch_json(host, "https://api.github.com/repos/%s/commits/HEAD" % repo,
			PackedStringArray(["Accept: application/vnd.github+json"]))
	if not head.ok or not (head.data is Dictionary):
		return "offline"
	var commit := str(head.data.get("sha", ""))
	if commit == state.get("commit", "") and installed():
		return "current"
	var tree := await Http.fetch_json(host,
			"https://api.github.com/repos/%s/git/trees/%s?recursive=1" % [repo, commit],
			PackedStringArray(["Accept: application/vnd.github+json"]))
	if not tree.ok or not (tree.data is Dictionary):
		return "offline"
	var index := {}
	var sizes := {}
	for e in tree.data.get("tree", []):
		if e.get("type") == "blob":
			index[e["path"]] = e["sha"]
			sizes[e["path"]] = int(e.get("size", 0))

	var old: Dictionary = state.get("index", {})
	var changed: Array = []
	for p in index:
		if old.get(p, "") != index[p] or not FileAccess.file_exists(src.path_join(p)):
			changed.append(p)
	var ok: bool
	if not installed() or changed.size() > ZIP_IF_MORE_THAN or tree.data.get("truncated", false):
		ok = await _full(host, commit)
	else:
		ok = await _files(host, commit, changed, sizes)
	if not ok:
		return "failed"
	# Gone from the repo -> gone from disk.
	for p in old:
		if not index.has(p):
			DirAccess.remove_absolute(src.path_join(p))
	state["commit"] = commit
	state["index"] = index
	_save()
	return "updated"


func _full(host: Node, commit: String) -> bool:
	var zip := dir.path_join("download.zip")
	var r := await Http.download(host, "https://codeload.github.com/%s/zip/%s" % [repo, commit], zip,
			func(done: int, total: int):
				progress.emit(float(done) / total if total > 0 else -1.0,
						"Downloading %d MB" % (done >> 20)))
	if not r.ok:
		return false
	progress.emit(-1.0, "Unpacking")
	# Off the main thread: ~2,000 files.
	var t := Thread.new()
	t.start(_unzip.bind(zip, src))
	while t.is_alive():
		await host.get_tree().process_frame
	var ok: bool = t.wait_to_finish()
	DirAccess.remove_absolute(zip)
	return ok


static func _unzip(zip: String, into: String) -> bool:
	var z := ZIPReader.new()
	if z.open(zip) != OK:
		return false
	for f in z.get_files():
		var rel := f.substr(f.find("/") + 1)        # drop "<repo>-<sha>/"
		if rel.is_empty() or rel.ends_with("/"):
			continue
		var out := into.path_join(rel)
		DirAccess.make_dir_recursive_absolute(out.get_base_dir())
		var w := FileAccess.open(out, FileAccess.WRITE)
		if w == null:
			z.close()
			return false
		w.store_buffer(z.read_file(f))
		w.close()
	z.close()
	return true


func _files(host: Node, commit: String, paths: Array, sizes: Dictionary) -> bool:
	var total := 0
	for p in paths:
		total += sizes.get(p, 0)
	var done := [0]
	var failed := [false]
	var queue := paths.duplicate()
	var running := [0]
	while (not queue.is_empty() or running[0] > 0) and not failed[0]:
		while running[0] < PARALLEL and not queue.is_empty():
			var p: String = queue.pop_back()
			running[0] += 1
			_one(host, commit, p, func(ok: bool):
				running[0] -= 1
				done[0] += sizes.get(p, 0)
				if not ok:
					failed[0] = true)
		progress.emit(float(done[0]) / maxf(1.0, total), "Updating")
		await host.get_tree().process_frame
	return not failed[0]


func _one(host: Node, commit: String, path: String, finished: Callable) -> void:
	var url := "https://raw.githubusercontent.com/%s/%s/%s" % [repo, commit,
			"/".join(Array(path.split("/")).map(func(s): return s.uri_encode()))]
	var r := await Http.download(host, url, src.path_join(path), func(_d, _t): pass)
	finished.call(r.ok)


func _save() -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir.path_join("state.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(state))


# ---------------------------------------------------------------- manage
## Launcher Manage page (2026-12-06). Forgets the copy: the next update()
## downloads it whole and the engine imports it again. Removing the files
## is `remove_tree(dir)`, run off the main thread by the caller.
func forget() -> void:
	state = {}


## The game's version as its source says ("delta.7.3"), "" if not here.
func game_version() -> String:
	var cfg := ConfigFile.new()
	if cfg.load(src.path_join("project.godot")) != OK:
		return ""
	return str(cfg.get_value("application", "config/version", ""))


## Deletes a folder and everything in it. Plain files only: links are
## removed, not followed. Slow on big trees - call it from a Thread.
static func remove_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		DirAccess.remove_absolute(path)
		return
	d.include_hidden = true
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		var p := path.path_join(n)
		if d.current_is_dir() and not d.is_link(p):
			remove_tree(p)
		else:
			DirAccess.remove_absolute(p)
		n = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)


## Bytes under a folder. Call it from a Thread.
static func tree_size(path: String) -> int:
	var d := DirAccess.open(path)
	if d == null:
		return 0
	d.include_hidden = true
	var total := 0
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		var p := path.path_join(n)
		if d.current_is_dir():
			if not d.is_link(p):
				total += tree_size(p)
		else:
			var f := FileAccess.open(p, FileAccess.READ)
			if f != null:
				total += f.get_length()
		n = d.get_next()
	d.list_dir_end()
	return total
