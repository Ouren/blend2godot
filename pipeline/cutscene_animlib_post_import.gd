@tool
extends EditorScenePostImport

const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")
const MATERIAL_RULES_PATH := "res://Tools/CutscenePipeline/material_rules.json"


func _resolve_rig_import_config(src_path: String) -> Dictionary:
	var lower_src := src_path.to_lower()
	var target_skel := "Skeleton3D"
	var is_enemy := ("_enemy_anim.glb" in lower_src) or ("enemy" in lower_src)
	var default_morphs: Array[String] = []
	var species_map: Dictionary = {}
	if not FileAccess.file_exists(MATERIAL_RULES_PATH):
		return {
			"target_skel": target_skel,
			"is_enemy": is_enemy,
			"defaults": default_morphs,
			"species": species_map,
		}

	var parsed = JSON.parse_string(FileAccess.get_file_as_string(MATERIAL_RULES_PATH))
	if not (parsed is Dictionary):
		return {
			"target_skel": target_skel,
			"is_enemy": is_enemy,
			"defaults": default_morphs,
			"species": species_map,
		}

	var rules: Dictionary = parsed
	var rig_catalog: Dictionary = rules.get("rig_catalog", {})
	var matched_key := ""
	for rk in rig_catalog.keys():
		var rspec: Dictionary = rig_catalog[rk]
		var rk_low := str(rk).to_lower()
		var title_low := str(rspec.get("title", rk)).to_lower()
		if ("_%s_anim.glb" % title_low) in lower_src or ("_%s_anim.glb" % rk_low) in lower_src:
			matched_key = str(rk)
			break
	if matched_key.is_empty():
		var want_role := "enemy" if ("enemy" in lower_src) else "hero"
		for rk in rig_catalog.keys():
			var rspec2: Dictionary = rig_catalog[rk]
			if str(rspec2.get("role", "")) == want_role:
				matched_key = str(rk)
				break
	if matched_key.is_empty() and not rig_catalog.is_empty():
		matched_key = str(rig_catalog.keys()[0])

	var matched_spec: Dictionary = rig_catalog.get(matched_key, {})
	if not matched_spec.is_empty():
		target_skel = str(matched_spec.get("skeleton_path", "Skeleton3D"))
		is_enemy = str(matched_spec.get("role", "enemy" if is_enemy else "hero")) == "enemy"

	if is_enemy:
		var cat: Dictionary = rules.get("enemy_catalog", {})
		for k in cat.keys():
			var ent: Dictionary = cat[k]
			var mpath := str(ent.get("morph_mesh", ""))
			if not mpath.is_empty():
				default_morphs.append(mpath)
				species_map[str(k)] = [mpath]
	else:
		for m in matched_spec.get("morph_targets", []):
			var ms := str(m)
			if not ms.is_empty():
				default_morphs.append(ms)

	return {
		"target_skel": target_skel,
		"is_enemy": is_enemy,
		"defaults": default_morphs,
		"species": species_map,
	}


func _post_import(scene: Node) -> Object:
	var src_file := get_source_file()
	var lower_src := src_file.to_lower()
	var cfg := _resolve_rig_import_config(lower_src)
	var target_skel := str(cfg["target_skel"])
	var is_enemy := bool(cfg["is_enemy"])
	var default_morph_targets: Array = cfg["defaults"]
	var species_morphs: Dictionary = cfg["species"]

	var ap := scene.find_child("AnimationPlayer", true, false) as AnimationPlayer
	if ap == null:
		print("POST_IMPORT %s: no AnimationPlayer found" % src_file)
		return scene

	var lib_names: Array[StringName] = ap.get_animation_library_list()
	var clip_summary: Array[String] = []
	var track_counts: Array[String] = []

	for lib_name in lib_names:
		var lib := ap.get_animation_library(lib_name)
		if lib == null:
			continue
		var anim_names: Array[StringName] = lib.get_animation_list()
		for an in anim_names:
			var an_str := String(an)
			if an_str.ends_with("__static"):
				continue
			var src_anim := lib.get_animation(an)
			if src_anim == null:
				continue
			var dst_anim := _remap_and_compress_anim(src_anim, an_str, target_skel, default_morph_targets, species_morphs, is_enemy)
			lib.remove_animation(an)
			var static_key := StringName(an_str + "__static")
			if lib.has_animation(static_key):
				lib.remove_animation(static_key)
			lib.add_animation(an, dst_anim)
			clip_summary.append(an_str)
			track_counts.append("%s:%d" % [an_str, dst_anim.get_track_count()])

	print("POST_IMPORT %s: clips=[%s] tracks=[%s]" % [src_file, ", ".join(clip_summary), ", ".join(track_counts)])
	return scene


func _remap_and_compress_anim(
	src: Animation,
	anim_name: String,
	target_skel: String,
	default_morph_targets: Array,
	species_morphs: Dictionary,
	is_enemy: bool
) -> Animation:
	var dst := Animation.new()
	dst.length = src.length
	dst.step = 1.0 / 60.0
	dst.loop_mode = Animation.LOOP_NONE

	for i in src.get_track_count():
		var path_str := String(src.track_get_path(i))
		var ttype := src.track_get_type(i)
		var colon_idx := path_str.find(":")
		var node_part := path_str.substr(0, colon_idx) if colon_idx != -1 else path_str
		var prop_part := path_str.substr(colon_idx + 1) if colon_idx != -1 else ""

		if ttype == Animation.TYPE_BLEND_SHAPE:
			if prop_part.is_empty():
				continue
			var targets := default_morph_targets
			if is_enemy:
				var nl := node_part.to_lower()
				for sk in species_morphs.keys():
					if str(sk) in nl:
						targets = species_morphs[sk]
						break
			for mpath in targets:
				CutsceneTrackCompiler.clone_track(src, i, dst, NodePath("%s:%s" % [mpath, prop_part]), 0.0, true)
			continue

		# Bone tracks (Skeleton3D:<bone>)
		if "Skeleton3D:" in path_str:
			if prop_part.is_empty() or prop_part.ends_with("_end"):
				continue
			if ttype == Animation.TYPE_SCALE_3D and CutsceneTrackCompiler.is_identity_scale_track(src, i):
				continue
			CutsceneTrackCompiler.clone_track(src, i, dst, NodePath("%s:%s" % [target_skel, prop_part]), 0.0, true)
			continue

		# Drop armature root transform tracks and MorphProxy object tracks:
		# world root motion is handled on Actors/<name> and root_scale lives on Skeleton3D.

	if anim_name != "RESET" and dst.get_track_count() > 0:
		dst.optimize(0.001, 0.001, 3)
		dst.compress(32768, 120, 4.0)

	return dst
