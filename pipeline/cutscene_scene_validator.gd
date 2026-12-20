extends RefCounted


static func check_animation_tracks(root: Node3D, anim: Animation, stage: StringName = &"validate_tracks") -> Dictionary:
	var errors: Array[Dictionary] = []
	var track_count := anim.get_track_count() if anim != null else 0
	if root == null or anim == null:
		errors.append({"stage": stage, "code": &"VALIDATION_TRACK_FAILED", "message": "Missing root node or animation", "node_path": ""})
		return {"ok": false, "track_count": track_count, "errors": errors}
	for i in track_count:
		var np := anim.track_get_path(i)
		var np_s := str(np)
		var ttype := anim.track_get_type(i)
		var node := root.get_node_or_null(NodePath(np.get_concatenated_names()))
		if node == null:
			errors.append({"stage": stage, "code": &"VALIDATION_TRACK_FAILED", "message": "Missing track node for %s" % np_s, "node_path": np_s})
			continue
		if ttype == Animation.TYPE_BLEND_SHAPE:
			if not (node is MeshInstance3D):
				errors.append({"stage": stage, "code": &"VALIDATION_TRACK_FAILED", "message": "Blend shape track does not point to MeshInstance3D: %s" % np_s, "node_path": np_s})
				continue
			var mi := node as MeshInstance3D
			var shape := np.get_concatenated_subnames()
			if mi.find_blend_shape_by_name(shape) == -1:
				errors.append({"stage": stage, "code": &"VALIDATION_TRACK_FAILED", "message": "Missing blend shape '%s' on %s" % [shape, np_s], "node_path": np_s})
		elif (ttype == Animation.TYPE_POSITION_3D or ttype == Animation.TYPE_ROTATION_3D or ttype == Animation.TYPE_SCALE_3D) and node is Skeleton3D:
			var bone := np.get_concatenated_subnames()
			if not bone.is_empty() and (node as Skeleton3D).find_bone(bone) == -1:
				errors.append({"stage": stage, "code": &"VALIDATION_TRACK_FAILED", "message": "Missing bone '%s' on %s" % [bone, np_s], "node_path": np_s})
	return {"ok": errors.is_empty(), "track_count": track_count, "errors": errors}


static func check_actor_libraries(
	actor_nodes: Dictionary,
	actor_cfgs: Array[CutsceneActorConfig],
	clip_tracks: Array[CutsceneClipTrack]
) -> Dictionary:
	var errors: Array[Dictionary] = []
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
			errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Unknown actor '%s' in actor_clip_tracks" % ac, "node_path": ac})
			continue
		var ainst: Node3D = actor_nodes[ac]
		var ap := ainst.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap == null:
			errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Actor '%s' missing AnimationPlayer" % ac, "node_path": ac})
			continue
		var lib: AnimationLibrary = null
		if lib_name == "cutscene":
			lib = cfg_libs.get(ac) as AnimationLibrary
		elif ap.has_animation_library(StringName(lib_name)):
			lib = ap.get_animation_library(StringName(lib_name))
		if lib == null or not lib.has_animation(StringName(clip_name)):
			errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Clip '%s/%s' not found on actor '%s'" % [lib_name, clip_name, ac], "node_path": ac})
			continue
		var clip := lib.get_animation(StringName(clip_name))
		validated_clips += 1
		for i in clip.get_track_count():
			var np := clip.track_get_path(i)
			var np_s := str(np)
			var ttype := clip.track_get_type(i)
			var node := ainst.get_node_or_null(NodePath(np.get_concatenated_names()))
			if node == null:
				errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Missing node for %s inside %s/%s on %s" % [np_s, lib_name, clip_name, ac], "node_path": np_s})
				continue
			if ttype == Animation.TYPE_BLEND_SHAPE and node is MeshInstance3D:
				var shape := np.get_concatenated_subnames()
				if (node as MeshInstance3D).find_blend_shape_by_name(shape) == -1:
					errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Missing blend shape '%s' in %s/%s" % [shape, lib_name, clip_name], "node_path": np_s})
					continue
			elif (ttype == Animation.TYPE_POSITION_3D or ttype == Animation.TYPE_ROTATION_3D or ttype == Animation.TYPE_SCALE_3D) and node is Skeleton3D:
				var bone := np.get_concatenated_subnames()
				if not bone.is_empty() and (node as Skeleton3D).find_bone(bone) == -1:
					errors.append({"stage": &"validate_actors", "code": &"VALIDATION_ACTOR_LIB_FAILED", "message": "Missing bone '%s' in %s/%s" % [bone, lib_name, clip_name], "node_path": np_s})
					continue
			validated_tracks += 1

	return {
		"ok": errors.is_empty(),
		"validated_clips": validated_clips,
		"validated_tracks": validated_tracks,
		"errors": errors,
	}


static func check_material_swaps(root: Node3D, swaps: Array[CutsceneMaterialSwap]) -> Dictionary:
	var errors: Array[Dictionary] = []
	for i in swaps.size():
		var sw := swaps[i]
		if sw == null or sw.node_path.is_empty():
			errors.append({"stage": &"validate_swaps", "code": &"VALIDATION_SWAP_FAILED", "message": "Null or empty node_path at swap index %d" % i, "node_path": ""})
			continue
		var np_s := str(sw.node_path)
		var mi := root.get_node_or_null(sw.node_path) as MeshInstance3D
		if mi == null:
			errors.append({"stage": &"validate_swaps", "code": &"VALIDATION_SWAP_FAILED", "message": "Missing MeshInstance3D at %s" % np_s, "node_path": np_s})
			continue
		if mi.mesh != null and sw.surface >= mi.mesh.get_surface_count():
			errors.append({"stage": &"validate_swaps", "code": &"VALIDATION_SWAP_FAILED", "message": "Surface %d out of bounds on %s" % [sw.surface, np_s], "node_path": np_s})
	return {"ok": errors.is_empty(), "errors": errors}


static func check_scene_budgets(
	anim_bytes: int,
	cam_anim_bytes: int,
	imported_lib_bytes: int,
	tscn_bytes: int,
	max_anim_bytes: int,
	max_tscn_bytes: int
) -> Dictionary:
	var errors: Array[Dictionary] = []
	var total_anim_bytes := anim_bytes + cam_anim_bytes + imported_lib_bytes
	if total_anim_bytes > max_anim_bytes:
		errors.append({
			"stage": &"validate_budget",
			"code": &"BUDGET_EXCEEDED",
			"message": "Combined animation .res (%d bytes) exceeds cap (%d bytes)" % [total_anim_bytes, max_anim_bytes],
			"node_path": "",
		})
	if tscn_bytes > max_tscn_bytes:
		errors.append({
			"stage": &"validate_budget",
			"code": &"BUDGET_EXCEEDED",
			"message": "Scene .tscn (%d bytes) exceeds cap (%d bytes)" % [tscn_bytes, max_tscn_bytes],
			"node_path": "",
		})
	return {"ok": errors.is_empty(), "total_anim_bytes": total_anim_bytes, "errors": errors}


static func validate_animation_tracks(root: Node3D, anim: Animation) -> bool:
	return bool(check_animation_tracks(root, anim)["ok"])


static func validate_actor_libraries(
	actor_nodes: Dictionary,
	actor_cfgs: Array[CutsceneActorConfig],
	clip_tracks: Array[CutsceneClipTrack]
) -> bool:
	return bool(check_actor_libraries(actor_nodes, actor_cfgs, clip_tracks)["ok"])


static func validate_material_swaps(root: Node3D, swaps: Array[CutsceneMaterialSwap]) -> bool:
	return bool(check_material_swaps(root, swaps)["ok"])


static func validate_scene_budgets(
	_cid: String,
	anim_bytes: int,
	cam_anim_bytes: int,
	imported_lib_bytes: int,
	tscn_bytes: int,
	max_anim_bytes: int,
	max_tscn_bytes: int
) -> bool:
	return bool(check_scene_budgets(anim_bytes, cam_anim_bytes, imported_lib_bytes, tscn_bytes, max_anim_bytes, max_tscn_bytes)["ok"])
