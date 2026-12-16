extends RefCounted


static func validate_animation_tracks(root: Node3D, anim: Animation) -> bool:
	var ok := true
	for i in anim.get_track_count():
		var np := anim.track_get_path(i)
		var ttype := anim.track_get_type(i)
		var node := root.get_node_or_null(NodePath(np.get_concatenated_names()))
		if node == null:
			printerr("VALIDATION FAIL: Missing track node for ", np)
			ok = false
			continue
		if ttype == Animation.TYPE_BLEND_SHAPE:
			if not (node is MeshInstance3D):
				printerr("VALIDATION FAIL: Blend shape track does not point to MeshInstance3D: ", np)
				ok = false
				continue
			var mi := node as MeshInstance3D
			var shape := np.get_concatenated_subnames()
			if mi.find_blend_shape_by_name(shape) == -1:
				printerr("VALIDATION FAIL: Missing blend shape '", shape, "' on ", np)
				ok = false
		elif (ttype == Animation.TYPE_POSITION_3D or ttype == Animation.TYPE_ROTATION_3D or ttype == Animation.TYPE_SCALE_3D) and node is Skeleton3D:
			var bone := np.get_concatenated_subnames()
			if not bone.is_empty() and (node as Skeleton3D).find_bone(bone) == -1:
				printerr("VALIDATION FAIL: Missing bone '", bone, "' on ", np)
				ok = false
	print("Validated ", anim.get_track_count(), " director animation tracks: ", "PASS" if ok else "FAIL")
	return ok


static func validate_actor_libraries(
	actor_nodes: Dictionary,
	actor_cfgs: Array[CutsceneActorConfig],
	clip_tracks: Array[CutsceneClipTrack]
) -> bool:
	var ok := true
	var validated_clips := 0
	var validated_tracks := 0
	var cfg_libs: Dictionary = {}
	for ac_cfg in actor_cfgs:
		if ac_cfg != null and ac_cfg.cutscene_library != null:
			cfg_libs[ac_cfg.actor_name] = ac_cfg.cutscene_library

	for ct in clip_tracks:
		if ct == null:
			continue
		var ac := ct.actor
		var lib_name := str(ct.library)
		var clip_name := str(ct.clip)
		if not actor_nodes.has(ac):
			printerr("ACTOR LIB FAIL: Unknown actor '", ac, "' in actor_clip_tracks")
			ok = false
			continue
		var ainst: Node3D = actor_nodes[ac]
		var ap := ainst.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap == null:
			printerr("ACTOR LIB FAIL: Actor '", ac, "' missing AnimationPlayer")
			ok = false
			continue
		var lib: AnimationLibrary = null
		if lib_name == "cutscene":
			lib = cfg_libs.get(ac) as AnimationLibrary
		elif ap.has_animation_library(StringName(lib_name)):
			lib = ap.get_animation_library(StringName(lib_name))
		if lib == null or not lib.has_animation(StringName(clip_name)):
			printerr("ACTOR LIB FAIL: Clip '%s/%s' not found on actor '%s'" % [lib_name, clip_name, ac])
			ok = false
			continue
		var clip := lib.get_animation(StringName(clip_name))
		validated_clips += 1
		for i in clip.get_track_count():
			var np := clip.track_get_path(i)
			var ttype := clip.track_get_type(i)
			var node := ainst.get_node_or_null(NodePath(np.get_concatenated_names()))
			if node == null:
				printerr("ACTOR TRACK FAIL: Missing node for %s inside %s/%s on %s" % [np, lib_name, clip_name, ac])
				ok = false
				continue
			if ttype == Animation.TYPE_BLEND_SHAPE and node is MeshInstance3D:
				var shape := np.get_concatenated_subnames()
				if (node as MeshInstance3D).find_blend_shape_by_name(shape) == -1:
					printerr("ACTOR TRACK FAIL: Missing blend shape '%s' in %s/%s" % [shape, lib_name, clip_name])
					ok = false
					continue
			elif (ttype == Animation.TYPE_POSITION_3D or ttype == Animation.TYPE_ROTATION_3D or ttype == Animation.TYPE_SCALE_3D) and node is Skeleton3D:
				var bone := np.get_concatenated_subnames()
				if not bone.is_empty() and (node as Skeleton3D).find_bone(bone) == -1:
					printerr("ACTOR TRACK FAIL: Missing bone '%s' in %s/%s" % [bone, lib_name, clip_name])
					ok = false
					continue
			validated_tracks += 1

	print("Validated %d actor clips (%d tracks): %s" % [validated_clips, validated_tracks, "PASS" if ok else "FAIL"])
	return ok


static func validate_material_swaps(root: Node3D, swaps: Array[CutsceneMaterialSwap]) -> bool:
	var ok := true
	for i in swaps.size():
		var sw := swaps[i]
		if sw == null or sw.node_path.is_empty():
			printerr("SWAP FAIL: Null or empty node_path at index ", i)
			ok = false
			continue
		var mi := root.get_node_or_null(sw.node_path) as MeshInstance3D
		if mi == null:
			printerr("SWAP FAIL: Missing MeshInstance3D at ", sw.node_path)
			ok = false
			continue
		if mi.mesh != null and sw.surface >= mi.mesh.get_surface_count():
			printerr("SWAP FAIL: Surface ", sw.surface, " out of bounds on ", sw.node_path)
			ok = false
	return ok


static func validate_scene_budgets(
	cid: String,
	anim_bytes: int,
	cam_anim_bytes: int,
	imported_lib_bytes: int,
	tscn_bytes: int,
	max_anim_bytes: int,
	max_tscn_bytes: int
) -> bool:
	var total_anim_bytes := anim_bytes + cam_anim_bytes + imported_lib_bytes
	print("BUILT %s: director_anim=%dKB + cam_anim=%dKB + imported_libs=%dKB = %dKB (cap %dKB), .tscn=%dKB (cap %dKB)" % [
		cid,
		anim_bytes / 1024,
		cam_anim_bytes / 1024,
		imported_lib_bytes / 1024,
		total_anim_bytes / 1024,
		max_anim_bytes / 1024,
		tscn_bytes / 1024,
		max_tscn_bytes / 1024,
	])
	if total_anim_bytes > max_anim_bytes:
		printerr("BUDGET FAIL: combined animation .res exceeds 1.2 MB: ", total_anim_bytes)
		return false
	if tscn_bytes > max_tscn_bytes:
		printerr("BUDGET FAIL: .tscn exceeds 100 KB: ", tscn_bytes)
		return false
	return true
