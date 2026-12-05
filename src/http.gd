## Small awaitable wrappers around HTTPRequest.
class_name Http
extends RefCounted

const UA := "HAZO-Launcher"


## One request, body kept in memory. Returns
## {ok, result, code, body: PackedByteArray}.
static func fetch(host: Node, url: String, headers := PackedStringArray(),
		method := HTTPClient.METHOD_GET, body := "", timeout := 20.0) -> Dictionary:
	var h := HTTPRequest.new()
	h.timeout = timeout
	host.add_child(h)
	var hdr := headers.duplicate()
	hdr.append("User-Agent: " + UA)
	if h.request(url, hdr, method, body) != OK:
		h.queue_free()
		return {"ok": false, "result": -1, "code": 0, "body": PackedByteArray()}
	var r: Array = await h.request_completed
	h.queue_free()
	return {"ok": r[0] == HTTPRequest.RESULT_SUCCESS and r[1] >= 200 and r[1] < 300,
			"result": r[0], "code": r[1], "body": r[3]}


## fetch() + JSON. Returns {ok, code, data}.
static func fetch_json(host: Node, url: String, headers := PackedStringArray(),
		method := HTTPClient.METHOD_GET, body := "", timeout := 20.0) -> Dictionary:
	var r := await fetch(host, url, headers, method, body, timeout)
	var data = JSON.parse_string((r.body as PackedByteArray).get_string_from_utf8())
	return {"ok": r.ok, "code": r.code, "data": data}


## POST a JSON body, get JSON back.
static func post_json(host: Node, url: String, payload: Dictionary) -> Dictionary:
	return await fetch_json(host, url, PackedStringArray(["Content-Type: application/json"]),
			HTTPClient.METHOD_POST, JSON.stringify(payload))


## Streams a URL to a file. `progress` gets (done_bytes, total_bytes or -1)
## every frame. Returns {ok, code}.
static func download(host: Node, url: String, path: String, progress: Callable) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var h := HTTPRequest.new()
	h.use_threads = true
	h.download_chunk_size = 1 << 20
	h.download_file = path
	host.add_child(h)
	var done := []
	h.request_completed.connect(func(res, code, _hd, _b): done.append([res, code]))
	if h.request(url, PackedStringArray(["User-Agent: " + UA])) != OK:
		h.queue_free()
		return {"ok": false, "code": 0}
	while done.is_empty():
		progress.call(h.get_downloaded_bytes(), h.get_body_size())
		await host.get_tree().process_frame
	h.queue_free()
	var r: Array = done[0]
	return {"ok": r[0] == HTTPRequest.RESULT_SUCCESS and r[1] == 200, "code": r[1]}
