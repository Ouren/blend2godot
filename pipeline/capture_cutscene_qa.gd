extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		printerr("Usage: godot --rendering-driver opengl3 --path <proj> --script capture_cutscene_qa.gd -- <CutsceneId>")
		quit(1)
		return
	var cid := str(args[0])
	_run_capture(cid)


func _run_capture(cid: String) -> void:
	var idx_path: String = PipelinePaths.ref_index_path(cid)
	var scene_path: String = CutsceneCatalogScript.scene_path_for(cid)
	var out_dir: String = PipelinePaths.godot_frames_dir(cid)
	DirAccess.make_dir_recursive_absolute(out_dir)

	var index: Array = PipelinePaths.load_json_array(idx_path)
	var packed := load(scene_path) as PackedScene
	if packed == null:
		printerr("ERROR: Cannot load ", scene_path)
		quit(1)
		return

	var inst := packed.instantiate()
	inst.set("qa_mode", true)
	inst.set("autostart", false)
	get_root().add_child(inst)

	# Ensure viewport is 1280x720 for 1:1 comparison with reference frames
	DisplayServer.window_set_size(Vector2i(1280, 720))
	get_root().size = Vector2i(1280, 720)
	await process_frame
	await process_frame

	var logged_sz := false
	for entry in index:
		var t := float(entry["time"])
		var fname := str(entry["file"])
		inst.call("seek_deterministic", t)
		await process_frame
		await process_frame
		var img := get_root().get_texture().get_image()
		if img == null:
			printerr("ERROR: Null viewport image at t=", t)
			quit(1)
			return
		if not logged_sz:
			print("CAPTURE_SIZE %s: %s" % [cid, str(img.get_size())])
			logged_sz = true
		img.save_png("%s/%s" % [out_dir, fname])

	print("CAPTURED %d Godot frames for %s -> %s" % [index.size(), cid, out_dir])
	inst.queue_free()
	quit(0)
