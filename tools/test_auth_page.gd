## Serves the Google sign-in page without a browser, for
## tools/test_auth_page.sh. Prints the URL, quits after 20 s.
extends SceneTree


func _initialize() -> void:
	var auth := HazoAuth.new()
	root.add_child(auth)
	await process_frame
	auth.failed.connect(func(why): print("Auth failed: " + why))
	auth.google_sign_in()
	await create_timer(20.0).timeout
	quit()
