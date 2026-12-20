extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneSceneCompiler = preload("res://Tools/CutscenePipeline/cutscene_scene_compiler.gd")


func _initialize() -> void:
	var compiler := CutsceneSceneCompiler.new()
	var args := OS.get_cmdline_user_args()
	var ids: Array[String] = []
	if args.size() > 0:
		for a in args:
			ids.append(str(a))
	else:
		for cid_str in CutsceneCatalogScript.get_ids():
			ids.append(cid_str)

	var all_ok := true
	for cid in ids:
		print("=== BUILDING CUTSCENE: ", cid, " ===")
		var res := compiler.compile_from_disk(cid)
		if res.director_track_count > 0 or res.camera_track_count > 0 or res.validated_actor_clips > 0 or res.validated_material_count > 0:
			print("Validated %d director animation tracks: %s" % [res.director_track_count, "PASS" if not res.has_error(&"VALIDATION_TRACK_FAILED") else "FAIL"])
			print("Validated %d actor clips (%d tracks): %s" % [res.validated_actor_clips, res.validated_actor_tracks, "PASS" if not res.has_error(&"VALIDATION_ACTOR_LIB_FAILED") else "FAIL"])
			print("Validated %d materials: %s" % [res.validated_material_count, "PASS" if not res.has_error(&"VALIDATION_TEXTURE_FAILED") else "FAIL"])
		if not res.scene_path.is_empty():
			print("BUILT %s: director_anim=%dKB + cam_anim=%dKB + imported_libs=%dKB = %dKB (cap %dKB), .tscn=%dKB (cap %dKB)" % [
				res.cutscene_id,
				res.director_anim_bytes / 1024,
				res.cam_anim_bytes / 1024,
				res.imported_lib_bytes / 1024,
				res.total_anim_bytes / 1024,
				res.max_anim_bytes / 1024,
				res.tscn_bytes / 1024,
				res.max_tscn_bytes / 1024,
			])
		if not res.ok:
			for err in res.errors:
				printerr("ERROR [%s/%s] %s%s" % [
					err.stage,
					err.code,
					err.message,
					(" (%s)" % err.node_path) if not err.node_path.is_empty() else "",
				])
			all_ok = false
			break

	quit(0 if all_ok else 1)
