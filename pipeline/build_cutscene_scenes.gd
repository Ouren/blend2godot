extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")
const CutsceneSceneValidator = preload("res://Tools/CutscenePipeline/cutscene_scene_validator.gd")

const DATA_DIR := "res://Cutscenes/Data"
const PROPS_DIR := "res://Cutscenes/Props"
const MATERIAL_RULES_PATH := "res://Tools/CutscenePipeline/material_rules.json"
const MANIFESTS_PATH := "res://Tools/CutscenePipeline/manifests.json"
const CONTROLLER_SCRIPT_PATH := "res://Cutscenes/Runtime/CutsceneController.gd"

const MAX_ANIM_RES_BYTES := 1258291 # 1.2 MB combined (director .res + imported animlibs)
const MAX_TSCN_BYTES := 102400      # 100 KB

var _rules: Dictionary = {}
var _manifests: Dictionary = {}
var _mat_compiler: RefCounted


func _initialize() -> void:
	_rules = PipelinePaths.load_json_dict(MATERIAL_RULES_PATH)
	if _rules.is_empty():
		printerr("ERROR: Invalid JSON in ", MATERIAL_RULES_PATH)
		quit(1)
		return

	_manifests = PipelinePaths.load_json_dict(MANIFESTS_PATH)
	_mat_compiler = CutsceneMaterialCompiler.new()
	if not _mat_compiler.init_from_dicts(_rules, _manifests, true):
		quit(1)
		return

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
		if not _build_one(cid):
			all_ok = false
			break

	quit(0 if all_ok else 1)


func _load_glb(path: String) -> Node:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	state.set_bake_fps(60.0)
	var err := doc.append_from_file(path, state)
	if err != OK:
		printerr("ERROR: GLTF append_from_file failed for ", path, " err=", err)
		return null
	return doc.generate_scene(state)


func _clean_stale_outputs(cid: String) -> void:
	for info in [[PROPS_DIR, ["%s_m" % cid, "%s_batch_" % cid]], [DATA_DIR, ["%s_gn_" % cid, "%s_crowd_" % cid, "%s_cam_anim" % cid, "%s_config" % cid]]]:
		var dir_path: String = info[0]
		var prefixes: Array = info[1]
		var d := DirAccess.open(dir_path)
		if d == null:
			continue
		d.list_dir_begin()
		var fn := d.get_next()
		while not fn.is_empty():
			if not d.current_is_dir() and fn.ends_with(".res"):
				for pfx in prefixes:
					if fn.begins_with(str(pfx)):
						DirAccess.remove_absolute(ProjectSettings.globalize_path("%s/%s" % [dir_path, fn]))
						break
			fn = d.get_next()
		d.list_dir_end()


func _find_repo_glb_replacement(node: Node) -> Dictionary:
	if not (node is MeshInstance3D) or node.get_child_count() > 0:
		return {}
	var mi := node as MeshInstance3D
	if mi.mesh == null:
		return {}
	var nname := String(mi.name)
	for rule_var in _rules.get("repo_mesh_replacements", []):
		if not (rule_var is Dictionary):
			continue
		var r: Dictionary = rule_var
		var pat := str(r.get("pattern", ""))
		if pat.is_empty():
			continue
		var mtype := str(r.get("match", "equals"))
		var matched := false
		if mtype == "equals":
			matched = (nname == pat)
		elif mtype == "startswith":
			matched = nname.begins_with(pat)
		elif mtype == "equals_or_prefix":
			matched = (nname == pat or nname.begins_with(pat + "_"))
		elif mtype == "contains":
			matched = (pat in nname)
		if matched:
			return r
	return {}


func _build_one(cid: String) -> bool:
	_clean_stale_outputs(cid)
	var tl_path := PipelinePaths.timeline_path(cid)
	var props_glb_path := PipelinePaths.props_glb_path(cid)

	if not FileAccess.file_exists(tl_path):
		printerr("ERROR: Missing timeline JSON: ", tl_path)
		return false

	var tl: Dictionary = PipelinePaths.load_json_dict(tl_path)
	if tl.is_empty():
		printerr("ERROR: Invalid timeline JSON: ", tl_path)
		return false

	var duration := float(tl.get("duration", 10.0))
	var root := Node3D.new()
	root.name = cid
	root.set_script(load(CONTROLLER_SCRIPT_PATH))
	root.set("cutscene_id", cid)
	root.set("duration", duration)
	root.set("animation_name", &"cutscene")
	var cfg_res := CutsceneConfig.new()

	# 1. WorldEnvironment
	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	var env := Environment.new()
	var bg_arr: Array = tl.get("world_bg_color", [0.15, 0.6, 0.95])
	var bg_col := Color(float(bg_arr[0]), float(bg_arr[1]), float(bg_arr[2]))
	env.background_mode = Environment.BG_COLOR
	env.background_color = bg_col
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = bg_col.lerp(Color.WHITE, 0.35)
	env.ambient_light_energy = float(tl.get("ambient_energy", 0.45)) * 0.40
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false
	var env_res_path := "%s/%s_env.res" % [DATA_DIR, cid]
	ResourceSaver.save(env, env_res_path)
	world_env.environment = load(env_res_path) as Environment
	root.add_child(world_env)
	world_env.owner = root

	# 2. FadeLayer
	var fade_layer := CanvasLayer.new()
	fade_layer.name = "FadeLayer"
	fade_layer.layer = 10
	root.add_child(fade_layer)
	fade_layer.owner = root
	var fade_rect := ColorRect.new()
	fade_rect.name = "FadeRect"
	fade_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)
	fade_layer.add_child(fade_rect)
	fade_rect.owner = root

	# 3. Containers
	var lights_dir := Node3D.new()
	lights_dir.name = "Lights"
	root.add_child(lights_dir)
	lights_dir.owner = root

	var cams_dir := Node3D.new()
	cams_dir.name = "Cameras"
	root.add_child(cams_dir)
	cams_dir.owner = root

	var actors_dir := Node3D.new()
	actors_dir.name = "Actors"
	root.add_child(actors_dir)
	actors_dir.owner = root

	var props_dir := Node3D.new()
	props_dir.name = "PropsVFX"
	root.add_child(props_dir)
	props_dir.owner = root

	var crowds_dir := Node3D.new()
	crowds_dir.name = "Crowds"
	root.add_child(crowds_dir)
	crowds_dir.owner = root

	var vfx_dir := Node3D.new()
	vfx_dir.name = "VFX"
	root.add_child(vfx_dir)
	vfx_dir.owner = root

	var audio_dir := Node3D.new()
	audio_dir.name = "Audio"
	root.add_child(audio_dir)
	audio_dir.owner = root

	# 4. Build Root Director Animation + Dedicated Lossless Camera Animation
	var anim := Animation.new()
	anim.length = duration
	anim.step = 1.0 / 60.0
	anim.loop_mode = Animation.LOOP_NONE
	var cam_anim := Animation.new()
	cam_anim.length = duration
	cam_anim.step = 1.0 / 60.0
	cam_anim.loop_mode = Animation.LOOP_NONE

	# Build explicit clean_to_raw name map (never reconstruct with replace("_", "."))
	var name_map: Dictionary = tl.get("name_map", {})
	var clean_to_raw: Dictionary = {}
	for raw_k in name_map.keys():
		clean_to_raw[str(name_map[raw_k])] = str(raw_k)
	var mats_meta: Dictionary = tl.get("materials", {})

	# 5. Load Per-Cutscene Imported AnimationLibraries
	var anim_libs_meta: Dictionary = tl.get("anim_libs", {})
	var loaded_cutscene_libs: Dictionary = {}
	for rig_k in anim_libs_meta.keys():
		var lib_path := str(anim_libs_meta[rig_k])
		var lib := load(lib_path) as AnimationLibrary
		if lib == null:
			printerr("ERROR: Failed to load imported AnimationLibrary: ", lib_path)
			root.free()
			return false
		loaded_cutscene_libs[str(rig_k)] = lib

	# 6. Instanced Cloned Actors + World Root Tracks + Per-Cutscene Library Binding
	var actors_meta: Dictionary = tl.get("actors", {})
	var actor_root_tracks: Dictionary = tl.get("actor_root_tracks", {})
	var mf_actors: Dictionary = _manifests.get(cid, {}).get("actors", {})
	var actor_nodes: Dictionary = {}
	var actor_cfgs_by_clean: Dictionary = {}
	var actor_cfgs_by_raw: Dictionary = {}

	for raw_name in actors_meta.keys():
		var cfg: Dictionary = actors_meta[raw_name]
		var mf_actor: Dictionary = mf_actors.get(raw_name, {})
		var clean := CutsceneTrackCompiler.clean_name(str(raw_name))
		var scene_path := str(cfg["scene"])
		var actor_ps := load(scene_path) as PackedScene
		if actor_ps == null:
			printerr("ERROR: Missing actor scene ", scene_path)
			root.free()
			return false
		var inst := actor_ps.instantiate() as Node3D
		inst.name = clean
		actors_dir.add_child(inst)
		inst.owner = root

		var skel := inst.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null:
			printerr("ERROR: Missing Skeleton3D in ", clean)
			root.free()
			return false
		var root_pos_arr: Array = cfg.get("root_pos", [0.0, 0.0, 0.0])
		var root_rot_arr: Array = cfg.get("root_rot", [0.0, 0.0, 0.0, 1.0])
		var root_scale_arr: Array = cfg.get("root_scale", [1.0, 1.0, 1.0])
		inst.position = Vector3(float(root_pos_arr[0]), float(root_pos_arr[1]), float(root_pos_arr[2]))
		inst.quaternion = Quaternion(float(root_rot_arr[0]), float(root_rot_arr[1]), float(root_rot_arr[2]), float(root_rot_arr[3])).normalized()
		inst.scale = Vector3(float(root_scale_arr[0]), float(root_scale_arr[1]), float(root_scale_arr[2]))
		actor_nodes[clean] = inst

		if actor_root_tracks.has(raw_name):
			var rt_samp: Dictionary = actor_root_tracks[raw_name]
			if not rt_samp.get("scale", []).is_empty():
				CutsceneTrackCompiler.write_transform_tracks(anim, "Actors/" + clean, rt_samp)
			else:
				CutsceneTrackCompiler.write_pos_rot_tracks(anim, "Actors/" + clean, rt_samp)

		var rig_catalog: Dictionary = CutsceneMaterialCompiler.get_rig_catalog(_rules)
		var enemy_catalog: Dictionary = _rules.get("enemy_catalog", {})
		var rig_kind := str(cfg.get("rig_kind", ""))
		var actor_kind := str(cfg.get("kind", ""))
		var sl := scene_path.to_lower()
		if rig_kind.is_empty():
			if rig_catalog.has(actor_kind):
				rig_kind = actor_kind
			elif enemy_catalog.has(actor_kind):
				rig_kind = "enemy"
			else:
				for rk in rig_catalog.keys():
					var ascene := str((rig_catalog[rk] as Dictionary).get("actor_scene", "")).to_lower()
					if not ascene.is_empty() and ascene == sl:
						rig_kind = str(rk)
						break
				if rig_kind.is_empty():
					for ek in enemy_catalog.keys():
						var escene := str((enemy_catalog[ek] as Dictionary).get("actor_scene", "")).to_lower()
						if (not escene.is_empty() and escene == sl) or (str(ek).to_lower() in sl):
							rig_kind = "enemy"
							if actor_kind.is_empty():
								actor_kind = str(ek)
							break
				if rig_kind.is_empty():
					rig_kind = "enemy" if ("enemy" in sl) else "hero"

		var rspec: Dictionary = rig_catalog.get(rig_kind, {})
		var role := str(rspec.get("role", "enemy" if (enemy_catalog.has(actor_kind) or rig_kind == "enemy") else "hero"))
		if actor_kind.is_empty():
			if role == "hero":
				actor_kind = rig_kind
			else:
				for ek in enemy_catalog.keys():
					var escene2 := str((enemy_catalog[ek] as Dictionary).get("actor_scene", "")).to_lower()
					if (not escene2.is_empty() and escene2 == sl) or (str(ek).to_lower() in sl):
						actor_kind = str(ek)
						break
				if actor_kind.is_empty() and not enemy_catalog.is_empty():
					actor_kind = str(enemy_catalog.keys()[0])

		var ac := CutsceneActorConfig.new()
		ac.actor_name = clean
		ac.kind = actor_kind
		ac.rig_role = role
		var smode := str(cfg.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(mf_actor.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(rspec.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(_rules.get("default_material_mode", "pbr"))
		ac.shading_mode = smode
		ac.root_scale = Vector3.ONE
		if loaded_cutscene_libs.has(rig_kind):
			ac.cutscene_library = loaded_cutscene_libs[rig_kind] as AnimationLibrary

		if role == "hero":
			var init_form := str(cfg.get("initial_form", "Base"))
			ac.initial_form = init_form
			ac.energy_aura_boost = float(cfg.get("energy_aura_boost", mf_actor.get("energy_aura_boost", 1.0)))
			ac.body_textures = (rspec.get("body_textures", {}) as Dictionary).duplicate()
			ac.face_textures = (rspec.get("face_textures", {}) as Dictionary).duplicate()
			ac.form_mesh_suffixes = (rspec.get("form_mesh_suffixes", {}) as Dictionary).duplicate()
			ac.form_max_shadow_mix = (rspec.get("form_max_shadow_mix", {}) as Dictionary).duplicate()

			var alias_arr := PackedStringArray()
			for af in rspec.get("base_alias_forms", ["Base"]):
				alias_arr.append(str(af))
			ac.base_alias_forms = alias_arr

			var vis_kws := PackedStringArray()
			for vk in rspec.get("body_mesh_keywords", []):
				vis_kws.append(str(vk))
			ac.visible_mesh_keywords = vis_kws

			var en_kws := PackedStringArray()
			for ek_w in rspec.get("energy_mesh_keywords", []):
				en_kws.append(str(ek_w))
			ac.energy_mesh_keywords = en_kws

			ac.unshaded_iris = bool(rspec.get("unshaded_iris", false))
			var recolor_arr := PackedStringArray()
			for rf in rspec.get("iris_recolor_forms", []):
				recolor_arr.append(str(rf))
			ac.iris_recolor_forms = recolor_arr

			var rim_dict: Dictionary = {}
			var raw_rims: Dictionary = rspec.get("form_rim_colors", {})
			for rk_f in raw_rims.keys():
				rim_dict[str(rk_f)] = CutsceneMaterialCompiler.color_from_arr(raw_rims[rk_f] as Array, CutsceneShadingScript.DEFAULT_RIM_COLOR)
			ac.form_rim_colors = rim_dict

			ac.unshaded_override_mesh = str(cfg.get("unshaded_override_mesh", mf_actor.get("unshaded_override_mesh", "")))
			if ac.unshaded_override_mesh.is_empty() and bool(cfg.get("unshaded_override", mf_actor.get("unshaded_override", false))):
				ac.unshaded_override_mesh = str(rspec.get("unshaded_override_mesh", ""))

			var cands_by_slot: Dictionary = (rspec.get("material_candidates", {}) as Dictionary).duplicate()
			var by_init: Dictionary = rspec.get("by_initial_form", {})
			if by_init.has(init_form) and (by_init[init_form] is Dictionary):
				var ov_slots: Dictionary = by_init[init_form]
				for ov_k in ov_slots.keys():
					cands_by_slot[ov_k] = ov_slots[ov_k]
			var built_profiles: Array[CutsceneShadingProfile] = []
			for slot_k in cands_by_slot.keys():
				var slot_s := str(slot_k)
				var def_thr := 0.418 if ("Face" in slot_s) else 0.523
				built_profiles.append(CutsceneMaterialCompiler.extract_shading_profile(mats_meta, cands_by_slot[slot_k] as Array, slot_s, def_thr))
			ac.shading_profiles = built_profiles
		else:
			var sp_spec: Dictionary = enemy_catalog.get(actor_kind, {})
			var v := str(cfg.get("variant", sp_spec.get("default_variant", "")))
			var det_en := CutsceneMaterialCompiler.detect_enemy_species_and_texture(actor_kind, v, _rules)
			var en_cands: Array = []
			for tmpl in sp_spec.get("material_candidates", []):
				en_cands.append(str(tmpl).replace("{variant}", v))
			ac.variant = v
			ac.texture_path = str(det_en.get("texture_path", ""))
			ac.shading_profiles = [CutsceneMaterialCompiler.extract_shading_profile(mats_meta, en_cands, "Base", 0.523)]

		cfg_res.actor_configs.append(ac)
		actor_cfgs_by_clean[clean] = ac
		actor_cfgs_by_raw[str(raw_name)] = ac

	var raw_clip_tracks: Array = tl.get("actor_clip_tracks", [])
	for ct in raw_clip_tracks:
		if not (ct is Dictionary):
			continue
		var ctd := ct as Dictionary
		var track := CutsceneClipTrack.new()
		track.actor = str(ctd.get("actor", ""))
		track.library = StringName(str(ctd.get("library", "cutscene")))
		track.clip = StringName(str(ctd.get("clip", "")))
		track.start = float(ctd.get("start", 0.0))
		track.end = float(ctd.get("end", duration))
		track.rate = float(ctd.get("rate", 1.0))
		track.offset = float(ctd.get("offset", 0.0))
		track.loop = bool(ctd.get("loop", false))
		cfg_res.actor_clip_tracks.append(track)

	# 7. Cameras + cuts (built before props so camera-attached VFX can parent cleanly)
	var cam_nodes: Dictionary = CutsceneTrackCompiler.build_cameras(tl.get("cameras", {}), cams_dir, root, cam_anim)

	# 8. Import props_vfx_<id>.glb -> external binary meshes + material binding + track merging
	var props_scene := _load_glb(props_glb_path)
	if props_scene == null:
		root.free()
		return false

	var mat_cache: Dictionary = {}
	var mesh_counter := 0
	var mesh_res_cache: Dictionary = {}
	var prop_parents: Dictionary = tl.get("prop_parents", {})
	var prop_cam_parents: Dictionary = tl.get("prop_cam_parents", {})
	var prop_bone_parents: Dictionary = tl.get("prop_bone_parents", {})
	var bone_att_list: Array[Dictionary] = []
	var sky_tex_path := str(_manifests.get(cid, {}).get("sky_texture", tl.get("sky_texture", "")))

	var top_children: Array[Node] = []
	for ch in props_scene.get_children():
		if ch is AnimationPlayer:
			continue
		top_children.append(ch)

	var prop_node_map: Dictionary = {}
	var opacity_anim_targets: Dictionary = {}
	for ch in top_children:
		props_scene.remove_child(ch)
		_clear_owner_recursive(ch)
		var ch_raw := str(clean_to_raw.get(ch.name, ch.name))
		var target_parent: Node = props_dir
		if prop_parents.has(ch_raw) or prop_parents.has(ch.name):
			var p_actor := str(prop_parents.get(ch_raw, prop_parents.get(ch.name, "")))
			var ac := CutsceneTrackCompiler.clean_name(p_actor)
			if actor_nodes.has(ac):
				target_parent = actor_nodes[ac]
		elif prop_cam_parents.has(ch_raw) or prop_cam_parents.has(ch.name):
			var p_cam := str(prop_cam_parents.get(ch_raw, prop_cam_parents.get(ch.name, "")))
			if cam_nodes.has(p_cam):
				target_parent = cam_nodes[p_cam]

		var final_node: Node = ch
		var rep := _find_repo_glb_replacement(ch)
		if not rep.is_empty() and ResourceLoader.exists(str(rep["path"])):
			var orig_mi := ch as MeshInstance3D
			var surf_names: Array[String] = []
			for s in orig_mi.mesh.get_surface_count():
				var om := orig_mi.mesh.surface_get_material(s)
				surf_names.append(om.resource_name if om != null else "")
			var repo_ps := load(str(rep["path"])) as PackedScene
			var inst := repo_ps.instantiate() as Node3D
			inst.name = orig_mi.name
			inst.position = orig_mi.position
			inst.quaternion = orig_mi.quaternion
			var child_mi := CutsceneMeshGeometry.find_first_mesh_instance(inst)
			var mode := str(rep.get("mode", "exact"))
			if mode == "sky_neg_radius":
				inst.scale = -orig_mi.scale / float(rep.get("repo_radius", 23.31))
				tl["_sky_uses_repo_glb"] = true
			elif mode == "aabb_scale" and child_mi != null and child_mi.mesh != null:
				var orig_sz := orig_mi.mesh.get_aabb().size
				var repo_sz := child_mi.mesh.get_aabb().size
				var rx := orig_sz.x / maxf(repo_sz.x, 0.0001)
				var ry := orig_sz.y / maxf(repo_sz.y, 0.0001)
				var rz := orig_sz.z / maxf(repo_sz.z, 0.0001)
				inst.scale = Vector3(orig_mi.scale.x * rx, orig_mi.scale.y * ry, orig_mi.scale.z * rz)
			else:
				inst.scale = orig_mi.scale
			target_parent.add_child(inst)
			inst.owner = root
			var inst_rel := str(root.get_path_to(inst))
			prop_node_map[inst.name] = inst_rel
			if child_mi != null and child_mi.mesh != null:
				var surf_mats: Array = []
				var child_rel := str(root.get_path_to(child_mi))
				for s in child_mi.mesh.get_surface_count():
					var mname := surf_names[s] if s < surf_names.size() else ""
					if mname.is_empty():
						var rmat := child_mi.mesh.surface_get_material(s)
						if rmat != null:
							mname = rmat.resource_name
					var ch_aabb := child_mi.mesh.get_aabb()
					var ch_ext := maxf(ch_aabb.size.x * absf(inst.scale.x * child_mi.scale.x), ch_aabb.size.z * absf(inst.scale.z * child_mi.scale.z))
					var mat: Material = _mat_compiler.get_or_build_prop_material(inst.name, mname, tl, mats_meta, sky_tex_path, mat_cache, ch_ext, cid)
					surf_mats.append(mat)
					if mat is ShaderMaterial and mats_meta.has(mname):
						var ot: Array = mats_meta[mname].get("opacity_track", [])
						var dt: Array = mats_meta[mname].get("dissolve_track", [])
						if (ot.size() > 1 or dt.size() > 1) and not opacity_anim_targets.has(mname):
							opacity_anim_targets[mname] = "%s:surface_material_override/%d" % [child_rel, s]
				var po := CutscenePropOverride.new()
				po.node_path = NodePath(inst_rel)
				for sm_item in surf_mats:
					po.materials.append(sm_item as Material)
				cfg_res.prop_material_overrides.append(po)
			ch.free()
			final_node = inst
		else:
			target_parent.add_child(ch)
			_set_owner_recursive(ch, root)
			mesh_counter = _process_prop_subtree(
				ch, cid, tl, mats_meta, sky_tex_path, mat_cache, mesh_res_cache,
				mesh_counter, prop_node_map, opacity_anim_targets, root
			)

		var bkey: String = ch_raw if prop_bone_parents.has(ch_raw) else (String(final_node.name) if prop_bone_parents.has(String(final_node.name)) else "")
		if not bkey.is_empty():
			var binfo: Dictionary = prop_bone_parents[bkey]
			var batt := {
				"node": str(root.get_path_to(final_node)),
				"actor": CutsceneTrackCompiler.clean_name(str(binfo["actor"])),
				"bone": str(binfo["bone"]),
				"local_pos": binfo.get("local_pos", [0.0, 0.0, 0.0]),
				"local_rot": binfo.get("local_rot", [0.0, 0.0, 0.0, 1.0]),
				"local_scale": binfo.get("local_scale", [1.0, 1.0, 1.0]),
			}
			if binfo.has("local_track"):
				batt["local_track"] = binfo["local_track"]
			bone_att_list.append(batt)

	cfg_res.bone_attachments.clear()
	for batt_entry in bone_att_list:
		cfg_res.bone_attachments.append(CutsceneBoneAttachment.from_dict(batt_entry))

	var form_swaps: Array = tl.get("form_swaps", [])
	if form_swaps.is_empty():
		form_swaps = _manifests.get(cid, {}).get("form_swaps", [])
	if form_swaps.is_empty():
		form_swaps = tl.get("material_swaps", [])
	var rig_cat_sw: Dictionary = CutsceneMaterialCompiler.get_rig_catalog(_rules)
	for fs in form_swaps:
		if not (fs is Dictionary):
			continue
		var fsd := fs as Dictionary
		var ac_raw := str(fsd.get("actor", ""))
		if ac_raw.is_empty():
			continue
		var ac_clean := CutsceneTrackCompiler.clean_name(ac_raw)
		var actor_inst := actor_nodes.get(ac_clean) as Node3D
		var ac_cfg := actor_cfgs_by_raw.get(ac_raw, actor_cfgs_by_clean.get(ac_clean)) as CutsceneActorConfig
		if actor_inst != null and ac_cfg != null:
			var swap_meshes: Array = (rig_cat_sw.get(ac_cfg.kind, {}) as Dictionary).get("swap_mesh_names", [])
			if swap_meshes.is_empty() and not str(fsd.get("mesh", "")).is_empty():
				swap_meshes = [str(fsd["mesh"])]
			var built_swaps: Array[CutsceneMaterialSwap] = _mat_compiler.build_actor_form_swaps(
				root,
				actor_inst,
				ac_cfg.initial_form,
				str(fsd.get("to_form", fsd.get("form_after", "Alternate"))),
				float(fsd.get("time", -1.0)),
				ac_cfg,
				mat_cache,
				swap_meshes
			)
			for sw in built_swaps:
				cfg_res.material_swaps.append(sw)

	var skip_xform_nodes: Dictionary = {}
	for b_entry in bone_att_list:
		skip_xform_nodes[str(b_entry.get("node", ""))] = true

	var props_ap := props_scene.find_child("AnimationPlayer", true, false) as AnimationPlayer
	if props_ap != null:
		var prop_shift := float(tl.get("frame_start", 1)) / maxf(float(tl.get("fps", 30.0)), 1.0)
		for an in props_ap.get_animation_list():
			var src_anim := props_ap.get_animation(an)
			CutsceneTrackCompiler.copy_prop_tracks(src_anim, anim, prop_node_map, clean_to_raw, root, skip_xform_nodes, prop_shift)
	props_scene.free()

	CutsceneTrackCompiler.build_opacity_tracks(opacity_anim_targets, mats_meta, root, anim)

	# 9. Lights
	CutsceneTrackCompiler.build_lights(tl.get("lights", []), lights_dir, root, anim)

	# 10. Visibility & Fade tracks + Static prop batching + Actor mesh/frustum optimization metadata
	CutsceneTrackCompiler.build_visibility_tracks(tl.get("visibility", {}), tl.get("vis_parents", {}), clean_to_raw, actor_nodes, prop_node_map, root, anim, actor_cfgs_by_clean)
	CutsceneTrackCompiler.build_fade_tracks(tl.get("fade_objects", []), mats_meta, fade_rect, anim, _rules, _manifests, cid)
	CutsceneMeshGeometry.batch_static_identical_children(props_dir, cams_dir, anim, cfg_res, root, cid, PROPS_DIR)
	CutsceneTrackCompiler.populate_actor_used_meshes_and_windows(tl, anim, cfg_res, actor_nodes, actor_cfgs_by_raw, duration)

	# 11. GeoNodes armies + Crowds + Rain
	var mm_mat_cache: Dictionary = {}
	_build_geonodes(tl.get("geonodes", []), tl.get("visibility", {}), tl.get("cameras", {}), cid, crowds_dir, root, anim, mm_mat_cache)
	_build_crowds(tl.get("crowd_static", []), tl.get("crowd_animated", []), tl.get("cameras", {}), cid, crowds_dir, root, anim, mm_mat_cache, cfg_res)
	if bool(tl.get("has_rain", false)):
		_build_rain(cid, vfx_dir, root)

	# 12. Audio cues (existing repo Assets/SFX)
	cfg_res.audio_cues = _build_audio_cues(tl.get("audio_cues", []), audio_dir, root)

	# 13. ShaderPrewarmRig & Config Resource
	for mk in mm_mat_cache.keys():
		mat_cache["__mm__" + str(mk)] = mm_mat_cache[mk]
	_build_prewarm_rig(mat_cache, root)
	var cfg_res_path := "%s/%s_config.res" % [DATA_DIR, cid]
	var cfg_save_err := ResourceSaver.save(cfg_res, cfg_res_path)
	if cfg_save_err != OK:
		printerr("ERROR: Failed to save CutsceneConfig .res: ", cfg_res_path)
		root.free()
		return false
	var saved_cfg := ResourceLoader.load(cfg_res_path, "", ResourceLoader.CACHE_MODE_REPLACE) as CutsceneConfig
	if saved_cfg == null:
		printerr("ERROR: Failed to reload CutsceneConfig .res: ", cfg_res_path)
		root.free()
		return false
	root.set("config", saved_cfg)

	# 14. Optimize & Compress director Animation .res (keep camera tracks lossless in separate .res)
	CutsceneTrackCompiler.strip_identity_tracks(anim)
	anim.optimize(0.001, 0.001, 3)
	anim.compress(32768, 120, 4.0)

	var anim_res_path := "%s/%s_anim.res" % [DATA_DIR, cid]
	var save_err := ResourceSaver.save(anim, anim_res_path)
	if save_err != OK:
		printerr("ERROR: Failed to save animation .res: ", anim_res_path)
		root.free()
		return false

	var cam_anim_res_path := "%s/%s_cam_anim.res" % [DATA_DIR, cid]
	var cam_save_err := ResourceSaver.save(cam_anim, cam_anim_res_path)
	if cam_save_err != OK:
		printerr("ERROR: Failed to save camera animation .res: ", cam_anim_res_path)
		root.free()
		return false

	var ap := AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	var lib := AnimationLibrary.new()
	lib.add_animation(&"cutscene", load(anim_res_path) as Animation)
	ap.add_animation_library(&"", lib)
	root.add_child(ap)
	ap.owner = root

	var cam_ap := AnimationPlayer.new()
	cam_ap.name = "CameraAnimPlayer"
	cam_ap.root_node = NodePath("..")
	var cam_lib := AnimationLibrary.new()
	cam_lib.add_animation(&"camera", load(cam_anim_res_path) as Animation)
	cam_ap.add_animation_library(&"", cam_lib)
	cams_dir.add_child(cam_ap)
	cam_ap.owner = root

	# 15. Hard Validation Gates (director tracks, lossless camera tracks, actor AnimationLibrary clips/tracks, ShaderMaterial textures)
	if not CutsceneSceneValidator.validate_animation_tracks(root, load(anim_res_path) as Animation):
		root.free()
		return false
	if not CutsceneSceneValidator.validate_animation_tracks(cams_dir, load(cam_anim_res_path) as Animation):
		root.free()
		return false
	if not CutsceneSceneValidator.validate_actor_libraries(actor_nodes, cfg_res.actor_configs, cfg_res.actor_clip_tracks):
		root.free()
		return false
	if not CutsceneSceneValidator.validate_material_swaps(root, cfg_res.material_swaps):
		root.free()
		return false
	if not _mat_compiler.validate_material_textures(mat_cache):
		root.free()
		return false

	# 16. Save .tscn and check Web size budgets
	var tscn_path := CutsceneCatalogScript.scene_path_for(cid)
	var packed := PackedScene.new()
	var pack_err := packed.pack(root)
	if pack_err != OK:
		printerr("ERROR: Failed to pack scene ", tscn_path, " err=", pack_err)
		root.free()
		return false
	ResourceSaver.save(packed, tscn_path)
	root.free()

	var anim_bytes := FileAccess.get_file_as_bytes(anim_res_path).size()
	var cam_anim_bytes := FileAccess.get_file_as_bytes(cam_anim_res_path).size()
	var imported_lib_bytes := _sum_imported_animlib_bytes(anim_libs_meta)
	var tscn_bytes := FileAccess.get_file_as_bytes(tscn_path).size()
	return CutsceneSceneValidator.validate_scene_budgets(
		cid,
		anim_bytes,
		cam_anim_bytes,
		imported_lib_bytes,
		tscn_bytes,
		MAX_ANIM_RES_BYTES,
		MAX_TSCN_BYTES
	)


func _sum_imported_animlib_bytes(anim_libs_meta: Dictionary) -> int:
	var total := 0
	for lib_path_val in anim_libs_meta.values():
		var imp_cfg_path := str(lib_path_val) + ".import"
		if not FileAccess.file_exists(imp_cfg_path):
			continue
		var cfg := ConfigFile.new()
		if cfg.load(imp_cfg_path) != OK:
			continue
		var res_path := str(cfg.get_value("remap", "path", ""))
		if not res_path.is_empty() and FileAccess.file_exists(res_path):
			total += FileAccess.get_file_as_bytes(res_path).size()
	return total


func _clear_owner_recursive(n: Node) -> void:
	n.owner = null
	for c in n.get_children():
		_clear_owner_recursive(c)


func _set_owner_recursive(n: Node, owner_node: Node) -> void:
	n.owner = owner_node
	for c in n.get_children():
		_set_owner_recursive(c, owner_node)


func _process_prop_subtree(
	node: Node,
	cid: String,
	tl: Dictionary,
	mats_meta: Dictionary,
	sky_tex_path: String,
	mat_cache: Dictionary,
	mesh_res_cache: Dictionary,
	mesh_counter: int,
	prop_node_map: Dictionary,
	opacity_anim_targets: Dictionary,
	root: Node3D
) -> int:
	var rel := str(root.get_path_to(node))
	prop_node_map[node.name] = rel
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if mi.mesh != null:
			var surf_names: Array[String] = []
			for s in mi.mesh.get_surface_count():
				var om := mi.mesh.surface_get_material(s)
				surf_names.append(om.resource_name if om != null else "")
			var fixed_mesh := CutsceneMeshGeometry.fix_negative_volume_mesh(mi.mesh, mi.name)
			var m_key := CutsceneMeshGeometry.mesh_fingerprint(fixed_mesh)
			if not mesh_res_cache.has(m_key):
				mesh_counter += 1
				var m_path := "%s/%s_m%03d.res" % [PROPS_DIR, cid, mesh_counter]
				ResourceSaver.save(fixed_mesh, m_path)
				mesh_res_cache[m_key] = load(m_path) as Mesh
			var saved_mesh: Mesh = mesh_res_cache[m_key]
			mi.mesh = saved_mesh
			var m_aabb := saved_mesh.get_aabb()
			var mesh_ext := maxf(m_aabb.size.x * absf(mi.scale.x), m_aabb.size.z * absf(mi.scale.z))
			for s in saved_mesh.get_surface_count():
				var mname := surf_names[s] if s < surf_names.size() else ""
				var mat: Material = _mat_compiler.get_or_build_prop_material(mi.name, mname, tl, mats_meta, sky_tex_path, mat_cache, mesh_ext, cid)
				if mat != null:
					mi.set_surface_override_material(s, mat)
					if mat is ShaderMaterial and mats_meta.has(mname):
						var ot: Array = mats_meta[mname].get("opacity_track", [])
						var dt: Array = mats_meta[mname].get("dissolve_track", [])
						if (ot.size() > 1 or dt.size() > 1) and not opacity_anim_targets.has(mname):
							opacity_anim_targets[mname] = "%s:surface_material_override/%d" % [rel, s]
				elif mats_meta.has(mname) and (mats_meta[mname].get("opacity_track", []) as Array).size() > 1 and not opacity_anim_targets.has(mname):
					var emb_mat := saved_mesh.surface_get_material(s) as BaseMaterial3D
					if emb_mat != null:
						var pbr_mat := emb_mat.duplicate() as BaseMaterial3D
						pbr_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
						mi.set_surface_override_material(s, pbr_mat)
						opacity_anim_targets[mname] = "%s:surface_material_override/%d" % [rel, s]

	for ch in node.get_children():
		mesh_counter = _process_prop_subtree(
			ch, cid, tl, mats_meta, sky_tex_path, mat_cache, mesh_res_cache,
			mesh_counter, prop_node_map, opacity_anim_targets, root
		)
	return mesh_counter


func _get_enemy_mesh_and_tex(src_name: String, mat_name: String) -> Array:
	var detected := CutsceneMaterialCompiler.detect_enemy_species_and_texture(src_name, mat_name, _rules)
	if detected.is_empty():
		return [null, ""]
	var kind := str(detected["kind"])
	var mesh_scene_path := str(detected["scene_path"])
	var tex_path := str(detected["texture_path"])

	var am_path := "res://Cutscenes/Actors/Meshes/%s_crowd.res" % kind
	if not FileAccess.file_exists(am_path):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://Cutscenes/Actors/Meshes"))
		var lod_glb := "%s/crowd_lods/%s_lod.glb" % [PipelinePaths.get_staging_root(), kind]
		var src_mesh: Mesh = null
		var tmp_owner: Node = null
		if FileAccess.file_exists(lod_glb):
			var lod_root := _load_glb(lod_glb)
			if lod_root != null:
				tmp_owner = lod_root
				var lmi := CutsceneMeshGeometry.find_first_mesh_instance(lod_root)
				if lmi != null:
					src_mesh = lmi.mesh
		if src_mesh == null:
			var ps := load(mesh_scene_path) as PackedScene
			var tmp := ps.instantiate()
			tmp_owner = tmp
			var mi := tmp.find_child("*MESH*", true, false) as MeshInstance3D
			if mi != null:
				src_mesh = mi.mesh
		if src_mesh != null:
			var clean_mesh := ArrayMesh.new()
			for s in src_mesh.get_surface_count():
				clean_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, src_mesh.surface_get_arrays(s))
			ResourceSaver.save(clean_mesh, am_path)
		if tmp_owner != null:
			tmp_owner.free()
	var mesh_res := load(am_path) as Mesh if FileAccess.file_exists(am_path) else null
	return [mesh_res, tex_path]


func _save_and_verify_multimesh(mm: MultiMesh, mm_path: String) -> MultiMesh:
	var err := ResourceSaver.save(mm, mm_path)
	if err != OK:
		printerr("ERROR: Failed to save MultiMesh ", mm_path, " err=", err)
		return mm
	var loaded := ResourceLoader.load(mm_path, "", ResourceLoader.CACHE_MODE_IGNORE) as MultiMesh
	if loaded == null or loaded.buffer.is_empty():
		printerr("ERROR: MultiMesh saved with empty buffer (run with --rendering-driver opengl3): ", mm_path)
		assert(false, "MultiMesh buffer empty: " + mm_path)
		return mm
	if loaded.instance_count > 0:
		var bx_len := loaded.get_instance_transform(0).basis.x.length()
		if bx_len <= 0.00001:
			printerr("ERROR: MultiMesh instance 0 basis is degenerate at ", mm_path)
			assert(false, "MultiMesh basis zero: " + mm_path)
	return loaded


static func _compute_panim_delta_sig(panim: Dictionary, vt: Array) -> String:
	var ps: Array = panim.get("pos", [])
	var rs: Array = panim.get("rot", [])
	var ss: Array = panim.get("scale", [])
	var ts: Array = panim.get("times", [])
	if ps.size() <= 1:
		return ""
	var r0_a: Array = rs[0] if rs.size() > 0 else [0.0, 0.0, 0.0, 1.0]
	var r0 := Quaternion(float(r0_a[0]), float(r0_a[1]), float(r0_a[2]), float(r0_a[3])).normalized()
	for rk_v in rs:
		var rk_a: Array = rk_v
		var rk := Quaternion(float(rk_a[0]), float(rk_a[1]), float(rk_a[2]), float(rk_a[3])).normalized()
		if absf(r0.dot(rk)) < 0.99995:
			return ""
	var s0_a: Array = ss[0] if ss.size() > 0 else [1.0, 1.0, 1.0]
	var s0 := Vector3(float(s0_a[0]), float(s0_a[1]), float(s0_a[2]))
	for sk_v in ss:
		var sk_a: Array = sk_v
		var sk := Vector3(float(sk_a[0]), float(sk_a[1]), float(sk_a[2]))
		if s0.distance_to(sk) > 0.001:
			return ""
	var p0: Array = ps[0]
	var n := ps.size()
	var sample_idxs: Array[int] = [0, n >> 2, n >> 1, (n * 3) >> 2, n - 1]
	var parts := PackedStringArray([str(vt), "%.3f" % float(ts[0]), "%.3f" % float(ts[n - 1])])
	for si in sample_idxs:
		var pk: Array = ps[si]
		parts.append("%d,%d,%d" % [
			roundi((float(pk[0]) - float(p0[0])) * 50.0),
			roundi((float(pk[1]) - float(p0[1])) * 50.0),
			roundi((float(pk[2]) - float(p0[2])) * 50.0),
		])
	return "delta__" + "|".join(parts)


static func _rebase_xform_3x4(rel: Transform3D, raw: Array) -> Array:
	var xf := rel * CutsceneMeshGeometry.xform_from_3x4(raw)
	return [
		xf.basis.x.x, xf.basis.y.x, xf.basis.z.x, xf.origin.x,
		xf.basis.x.y, xf.basis.y.y, xf.basis.z.y, xf.origin.y,
		xf.basis.x.z, xf.basis.y.z, xf.basis.z.z, xf.origin.z,
	]


func _build_geonodes(geonodes: Array, vis_map: Dictionary, cam_meta: Dictionary, cid: String, crowds_dir: Node3D, root: Node3D, anim: Animation, mm_mat_cache: Dictionary) -> void:
	if geonodes.is_empty():
		return
	var cam_samples := CutsceneTrackCompiler.build_cam_samples_for_geonodes(cam_meta)
	var imp_quad: Mesh = _mat_compiler.impostor_quad
	var use_impostors := imp_quad != null and ResourceLoader.exists(CutsceneShadingScript.IMPOSTOR_ATLAS_PATH)

	# Bucket static groups by visibility; merge animated parents sharing identical delta-translation trajectories
	var buckets: Dictionary = {}
	for g in geonodes:
		var xforms: Array = g.get("transforms", [])
		if xforms.is_empty():
			continue
		var parent_raw := str(g.get("parent", "GeoNodes"))
		var panim_v = g.get("parent_anim", null)
		var panim: Dictionary = (panim_v as Dictionary) if panim_v is Dictionary else {}
		var has_panim := not panim.is_empty()
		var vt: Array = vis_map.get(parent_raw, [])
		var bkey := ""
		if has_panim:
			var dsig := _compute_panim_delta_sig(panim, vt)
			bkey = dsig if not dsig.is_empty() else ("anim__" + parent_raw)
		else:
			bkey = "static__" + str(vt)
		if not buckets.has(bkey):
			buckets[bkey] = {
				"parent_raw": parent_raw,
				"panim": panim,
				"leader_xf0": CutsceneTrackCompiler.eval_panim_xform(panim, 0.0) if has_panim else Transform3D.IDENTITY,
				"vis_track": vt,
				"groups": [],
			}
		var b_ent: Dictionary = buckets[bkey]
		var g_to_add: Dictionary = g
		if has_panim and parent_raw != str(b_ent["parent_raw"]):
			var leader_xf0: Transform3D = b_ent["leader_xf0"]
			var parent_xf0 := CutsceneTrackCompiler.eval_panim_xform(panim, 0.0)
			var rel := leader_xf0.affine_inverse() * parent_xf0
			var new_xforms: Array = []
			new_xforms.resize(xforms.size())
			for xi in xforms.size():
				new_xforms[xi] = _rebase_xform_3x4(rel, xforms[xi])
			g_to_add = g.duplicate()
			g_to_add["transforms"] = new_xforms
		(b_ent["groups"] as Array).append(g_to_add)

	var mm_idx := 0
	var bucket_idx := 0
	var mesh_tex_cb := Callable(self, "_get_enemy_mesh_and_tex")
	for bkey in buckets.keys():
		bucket_idx += 1
		var b: Dictionary = buckets[bkey]
		var parent_raw: String = str(b["parent_raw"])
		var panim: Dictionary = b["panim"]
		var vt: Array = b["vis_track"]
		var has_panim := not panim.is_empty()

		var active_cam_ctx: Array = []
		for cs in cam_samples:
			var t_s := float(cs["t"])
			if not CutsceneTrackCompiler.is_visible_at(vt, t_s):
				continue
			active_cam_ctx.append({
				"cpos": cs["cpos"],
				"tan_half": cs["tan_half"],
				"pxf": CutsceneTrackCompiler.eval_panim_xform(panim, t_s),
			})

		var part := CutsceneMeshGeometry.partition_geonodes_bucket(
			b["groups"],
			active_cam_ctx,
			use_impostors,
			_rules,
			mesh_tex_cb
		)
		var mesh_subgroups: Dictionary = part["mesh_subgroups"]
		var imp_xforms: Array[Transform3D] = part["imp_xforms"]
		var imp_customs: Array[Color] = part["imp_customs"]

		var holder_name := CutsceneTrackCompiler.clean_name(parent_raw) if has_panim else ("GeoStatic_%02d" % bucket_idx)
		var holder := Node3D.new()
		holder.name = holder_name
		crowds_dir.add_child(holder)
		holder.owner = root

		if not vt.is_empty():
			holder.visible = bool(vt[0][1])
			var ti_v := anim.add_track(Animation.TYPE_VALUE)
			anim.track_set_path(ti_v, NodePath("Crowds/" + holder.name + ":visible"))
			anim.value_track_set_update_mode(ti_v, Animation.UPDATE_DISCRETE)
			for kv in vt:
				anim.track_insert_key(ti_v, float(kv[0]), bool(kv[1]))

		if has_panim:
			var p_arr: Array = panim.get("pos", [])
			var r_arr: Array = panim.get("rot", [])
			var s_arr: Array = panim.get("scale", [])
			if p_arr.size() > 0:
				var p0: Array = p_arr[0]
				holder.position = Vector3(float(p0[0]), float(p0[1]), float(p0[2]))
			if r_arr.size() > 0:
				var r0: Array = r_arr[0]
				holder.quaternion = Quaternion(float(r0[0]), float(r0[1]), float(r0[2]), float(r0[3])).normalized()
			if s_arr.size() > 0:
				var s0: Array = s_arr[0]
				holder.scale = Vector3(float(s0[0]), float(s0[1]), float(s0[2]))
			CutsceneTrackCompiler.write_transform_tracks(anim, "Crowds/" + holder.name, panim)

		# Build 3D close-up MultiMeshes
		for sub_k in mesh_subgroups.keys():
			var sg: Dictionary = mesh_subgroups[sub_k]
			var sxforms: Array = sg["xforms"]
			if sxforms.is_empty():
				continue
			mm_idx += 1
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = sg["mesh"] as Mesh
			mm.instance_count = sxforms.size()
			var scustoms: Array = sg["customs"]
			for j in sxforms.size():
				mm.set_instance_transform(j, sxforms[j])
				mm.set_instance_custom_data(j, scustoms[j])
			var mm_path := "%s/%s_gn_%02d.res" % [DATA_DIR, cid, mm_idx]
			var verified_mm := _save_and_verify_multimesh(mm, mm_path)

			var mmi := MultiMeshInstance3D.new()
			mmi.name = CutsceneTrackCompiler.clean_name("Mesh_%s_%02d" % [sub_k, mm_idx])
			mmi.multimesh = verified_mm
			mmi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_mm, sg["mesh"] as Mesh, 1.5)
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.material_override = _mat_compiler.get_or_create_multimesh_material(str(sg["tex"]), cid, mm_mat_cache, bool(sg.get("use_atlas", false)))
			holder.add_child(mmi)
			mmi.owner = root

		# Build batched Impostor MultiMesh
		if not imp_xforms.is_empty():
			mm_idx += 1
			var imm := MultiMesh.new()
			imm.transform_format = MultiMesh.TRANSFORM_3D
			imm.use_custom_data = true
			imm.mesh = imp_quad
			imm.instance_count = imp_xforms.size()
			for j in imp_xforms.size():
				imm.set_instance_transform(j, imp_xforms[j])
				imm.set_instance_custom_data(j, imp_customs[j])
			var imm_path := "%s/%s_gn_%02d.res" % [DATA_DIR, cid, mm_idx]
			var verified_imm := _save_and_verify_multimesh(imm, imm_path)

			var immi := MultiMeshInstance3D.new()
			immi.name = "Impostors_%02d" % mm_idx
			immi.multimesh = verified_imm
			immi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_imm, imp_quad, 2.0)
			immi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			immi.material_override = _mat_compiler.get_or_create_impostor_material(cid, mm_mat_cache)
			holder.add_child(immi)
			immi.owner = root


func _load_crowd_pose_mesh(cid: String, pose_key: String, mirrored: bool, cache: Dictionary) -> Mesh:
	var ckey := "%s|%d" % [pose_key, 1 if mirrored else 0]
	if cache.has(ckey):
		return cache[ckey] as Mesh
	var out_path := "%s/%s_crowd_%s%s.res" % [DATA_DIR, cid, pose_key, "_mir" if mirrored else ""]
	var pose_glb := "%s/%s/crowd_poses/%s.glb" % [PipelinePaths.get_staging_root(), cid, pose_key]
	if FileAccess.file_exists(pose_glb):
		var p_root := _load_glb(pose_glb)
		if p_root != null:
			var pmi := CutsceneMeshGeometry.find_first_mesh_instance(p_root)
			if pmi != null and pmi.mesh != null:
				var clean_m := ArrayMesh.new()
				for s in pmi.mesh.get_surface_count():
					clean_m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, pmi.mesh.surface_get_arrays(s))
				var to_save: Mesh = CutsceneMeshGeometry.negate_and_flip_mesh(clean_m) if mirrored else clean_m
				ResourceSaver.save(to_save, out_path)
			p_root.free()
	var loaded := load(out_path) as Mesh if ResourceLoader.exists(out_path) else null
	cache[ckey] = loaded
	return loaded


func _build_crowds(crowd_static: Array, crowd_anim: Array, cam_meta: Dictionary, cid: String, crowds_dir: Node3D, root: Node3D, anim: Animation, mm_mat_cache: Dictionary, cfg_res: CutsceneConfig) -> void:
	var enemy_cat: Dictionary = _rules.get("enemy_catalog", {})
	var default_species := str(enemy_cat.keys()[0]) if not enemy_cat.is_empty() else "enemy"
	var groups: Dictionary = {}
	for item in crowd_static:
		var mn := str(item.get("material", ""))
		var item_name := str(item.get("name", ""))
		var det_s := CutsceneMaterialCompiler.detect_enemy_species_and_texture(item_name, mn, _rules)
		if det_s.is_empty():
			det_s = CutsceneMaterialCompiler.detect_enemy_species_and_texture(default_species, mn, _rules)
		var atlas_s := str(det_s.get("variant_atlas", ""))
		var use_atlas_s := not atlas_s.is_empty() and ResourceLoader.exists(atlas_s)
		var gkey_s := str(det_s.get("kind", default_species)) if use_atlas_s else mn
		if not groups.has(gkey_s):
			groups[gkey_s] = {"items": [], "use_atlas": use_atlas_s, "tex": atlas_s if use_atlas_s else ""}
		(groups[gkey_s]["items"] as Array).append({
			"item": item,
			"variant_idx": int(det_s.get("variant_idx", 0)) if use_atlas_s else 0,
			"mn": mn,
			"item_name": item_name,
		})

	var idx := 0
	for gkey_s in groups.keys():
		var g_s: Dictionary = groups[gkey_s]
		var entries: Array = g_s["items"]
		var use_atlas_s := bool(g_s["use_atlas"])
		idx += 1
		var ent0 := entries[0] as Dictionary
		var mn0 := str(ent0["mn"])
		var name0 := str(ent0["item_name"])
		var pair := _get_enemy_mesh_and_tex(name0 if not name0.is_empty() else default_species, mn0)
		var mesh_res: Mesh = pair[0]
		var tex_path: String = str(g_s["tex"]) if use_atlas_s else str(pair[1])
		if mesh_res == null:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh_res
		mm.instance_count = entries.size()
		var gd_sz_s := mesh_res.get_aabb().size
		var gd_max_s := maxf(gd_sz_s.x, maxf(gd_sz_s.y, gd_sz_s.z))
		for j in entries.size():
			var ent_s: Dictionary = entries[j]
			var item: Dictionary = ent_s["item"]
			var xf_s := CutsceneMeshGeometry.xform_from_3x4(item["xform_3x4"])
			var src_h_s := float(item.get("src_height", 0.0))
			var src_max_s := float(item.get("src_max_extent", 0.0))
			if src_h_s > 0.0 and gd_sz_s.y > 0.001:
				xf_s.basis = xf_s.basis.scaled(Vector3.ONE * (src_h_s / gd_sz_s.y))
			elif src_max_s > 0.0 and gd_max_s > 0.001:
				xf_s.basis = xf_s.basis.scaled(Vector3.ONE * (src_max_s / gd_max_s))
			mm.set_instance_transform(j, xf_s)
			var ca_w := float(ent_s["variant_idx"]) if use_atlas_s else 0.0
			mm.set_instance_custom_data(j, Color(float(j % 13) * 0.48, 0.5, 1.0, ca_w))
		var mm_path := "%s/%s_crowd_%02d.res" % [DATA_DIR, cid, idx]
		var verified_crowd := _save_and_verify_multimesh(mm, mm_path)

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "CrowdStatic_%02d" % idx
		mmi.multimesh = verified_crowd
		mmi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_crowd, mesh_res, 1.5)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.material_override = _mat_compiler.get_or_create_multimesh_material(tex_path, cid, mm_mat_cache, use_atlas_s)
		crowds_dir.add_child(mmi)
		mmi.owner = root

	if crowd_anim.size() > 0:
		var anim_groups: Dictionary = {}
		var pose_mesh_cache: Dictionary = {}
		for item in crowd_anim:
			var mn := str(item.get("material", ""))
			var item_name := str(item.get("name", ""))
			var det_a := CutsceneMaterialCompiler.detect_enemy_species_and_texture(item_name, mn, _rules)
			if det_a.is_empty():
				det_a = CutsceneMaterialCompiler.detect_enemy_species_and_texture(default_species, mn, _rules)
			var kind_a := str(det_a.get("kind", default_species))
			var atlas_a := str(det_a.get("variant_atlas", ""))
			var use_atlas_a := not atlas_a.is_empty() and ResourceLoader.exists(atlas_a)
			var pkey := str(item.get("pose_mesh", ""))
			var mir := bool(item.get("mirrored", false))
			var gkey := ("%s|%s|%d" % [pkey, kind_a, 1 if mir else 0]) if use_atlas_a else ("%s|%s|%d" % [pkey, mn, 1 if mir else 0])
			if not anim_groups.has(gkey):
				anim_groups[gkey] = {"items": [], "variants": [], "use_atlas": use_atlas_a, "atlas": atlas_a, "kind": kind_a}
			(anim_groups[gkey]["items"] as Array).append(item)
			(anim_groups[gkey]["variants"] as Array).append(int(det_a.get("variant_idx", 0)))

		var a_idx := 0
		for gkey in anim_groups.keys():
			a_idx += 1
			var ag: Dictionary = anim_groups[gkey]
			var g_items: Array = ag["items"]
			var use_atlas_a := bool(ag["use_atlas"])
			var item0: Dictionary = g_items[0]
			var mn := str(item0.get("material", ""))
			var item0_name := str(item0.get("name", default_species))
			var pkey := str(item0.get("pose_mesh", ""))
			var mir := bool(item0.get("mirrored", false))
			var pair := _get_enemy_mesh_and_tex(item0_name, mn)
			var tex_path: String = str(ag["atlas"]) if use_atlas_a else str(pair[1])
			var shared_mesh: Mesh = _load_crowd_pose_mesh(cid, pkey, mir, pose_mesh_cache) if not pkey.is_empty() else pair[0]
			if not pkey.is_empty() and shared_mesh == null:
				shared_mesh = pair[0]
			if shared_mesh == null or g_items.is_empty():
				continue

			var var_indices: Array[int] = []
			if use_atlas_a:
				for v in ag["variants"]:
					var_indices.append(int(v))

			var gm_sz := shared_mesh.get_aabb().size
			var gm_max := maxf(gm_sz.x, maxf(gm_sz.y, gm_sz.z))
			var m_rad := gm_sz.length() * 0.5
			var m_ctr := shared_mesh.get_aabb().get_center()
			var packed_res := CutsceneMeshGeometry.pack_crowd_anim_frames(g_items, pkey, gm_sz, gm_max, m_rad, m_ctr, var_indices)
			var first_xforms: Array[Transform3D] = packed_res["first_xforms"]

			var mm_anim := MultiMesh.new()
			mm_anim.transform_format = MultiMesh.TRANSFORM_3D
			mm_anim.use_custom_data = use_atlas_a
			mm_anim.mesh = shared_mesh
			mm_anim.instance_count = g_items.size()
			for j in first_xforms.size():
				mm_anim.set_instance_transform(j, first_xforms[j])
				if use_atlas_a:
					mm_anim.set_instance_custom_data(j, Color(0.0, 0.0, 0.0, float(var_indices[j])))

			var c_track := CutsceneCrowdTrack.new()
			c_track.instance_count = g_items.size()
			c_track.has_custom_data = use_atlas_a
			c_track.times = packed_res["kept_ts"]
			c_track.transforms_3x4 = packed_res["packed_3x4"]
			var mm_a_path := "%s/%s_crowd_anim_%02d.res" % [DATA_DIR, cid, a_idx]
			var verified_anim_mm := _save_and_verify_multimesh(mm_anim, mm_a_path)

			var mmi := MultiMeshInstance3D.new()
			mmi.name = "CrowdAnimated_%02d" % a_idx
			mmi.multimesh = verified_anim_mm
			mmi.custom_aabb = packed_res["bounds"]
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var mat_k := "toon_crowd|%s|%d" % [tex_path, 1 if use_atlas_a else 0]
			if not mm_mat_cache.has(mat_k):
				var tmat: ShaderMaterial = _mat_compiler.make_toon_material(tex_path, null, CutsceneShadingScript.DEFAULT_RIM_COLOR, false)
				if use_atlas_a:
					tmat.set_shader_parameter(&"variant_atlas", 1.0)
				mm_mat_cache[mat_k] = tmat
			mmi.material_override = mm_mat_cache[mat_k] as Material
			crowds_dir.add_child(mmi)
			mmi.owner = root
			CutsceneTrackCompiler.add_crowd_frustum_vis_track(mmi, g_items, cam_meta, m_rad, anim)
			c_track.node_path = root.get_path_to(mmi)
			cfg_res.crowd_tracks.append(c_track)


func _build_rain(cid: String, vfx_dir: Node3D, root: Node3D) -> void:
	var qm := QuadMesh.new()
	qm.size = Vector2(0.035, 0.85)
	var qm_path := "%s/%s_rain_quad.res" % [DATA_DIR, cid]
	ResourceSaver.save(qm, qm_path)

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = load(qm_path) as Mesh
	mm.instance_count = 600
	var rng := RandomNumberGenerator.new()
	rng.seed = 30401
	for i in 600:
		var x := rng.randf_range(-16.0, 16.0)
		var z := rng.randf_range(-18.0, 4.0)
		mm.set_instance_transform(i, Transform3D(Basis(), Vector3(x, 0.0, z)))
		mm.set_instance_custom_data(i, Color(rng.randf(), rng.randf_range(0.75, 1.35), 0.0, 0.0))

	var mm_path := "%s/%s_rain_mm.res" % [DATA_DIR, cid]
	var verified_rain := _save_and_verify_multimesh(mm, mm_path)

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "RainVolume"
	mmi.multimesh = verified_rain
	mmi.custom_aabb = AABB(Vector3(-25, -25, -25), Vector3(50, 50, 50))
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sm := ShaderMaterial.new()
	sm.shader = _mat_compiler.get_shader("vfx")
	sm.set_shader_parameter(&"color_a", Color(0.72, 0.82, 0.95, 1.0))
	sm.set_shader_parameter(&"color_b", Color(0.72, 0.82, 0.95, 1.0))
	sm.set_shader_parameter(&"opacity", 0.38)
	sm.set_shader_parameter(&"additive_mix", 0.6)
	sm.set_shader_parameter(&"rain_speed", 28.0)
	sm.set_shader_parameter(&"rain_box_height", 24.0)
	mmi.material_override = sm
	vfx_dir.add_child(mmi)
	mmi.owner = root


func _build_audio_cues(cues: Array, audio_dir: Node3D, root: Node3D) -> Array[CutsceneAudioCue]:
	var out: Array[CutsceneAudioCue] = []
	var player_map: Dictionary = {}
	for i in cues.size():
		var c: Dictionary = cues[i]
		var rp := str(c.get("res_path", ""))
		if rp.is_empty() or not ResourceLoader.exists(rp):
			continue
		var pname := "SFX_%02d" % i
		if not player_map.has(rp):
			var asp := AudioStreamPlayer.new()
			asp.name = pname
			asp.stream = load(rp) as AudioStream
			var desired_bus := str(_rules.get("audio_bus", "Master"))
			asp.bus = StringName(desired_bus) if AudioServer.get_bus_index(StringName(desired_bus)) != -1 else &"Master"
			audio_dir.add_child(asp)
			asp.owner = root
			player_map[rp] = "Audio/" + pname
		var cue := CutsceneAudioCue.new()
		cue.start = float(c.get("start", 0.0))
		cue.end = float(c.get("end", 10.0))
		cue.volume_db = float(c.get("volume_db", 0.0))
		cue.player_path = NodePath(str(player_map[rp]))
		out.append(cue)
	return out


func _build_prewarm_rig(mat_cache: Dictionary, root: Node3D) -> void:
	var rig := Node3D.new()
	rig.name = "ShaderPrewarmRig"
	rig.visible = false
	root.add_child(rig)
	rig.owner = root

	var idx := 0
	var used_shaders := {}
	var warm_quad: QuadMesh = null
	for mk in mat_cache.keys():
		var mat = mat_cache[mk]
		var mk_s := str(mk)
		var is_mm := mk_s.begins_with("__mm__")
		var key := ("mm_" if is_mm else "") + str(mat.get_class())
		if mat is ShaderMaterial and mat.shader != null:
			key = ("mm_" if is_mm else "") + mat.shader.resource_path + "_" + str(mat.get_shader_parameter(&"additive_mix"))
		if used_shaders.has(key):
			continue
		used_shaders[key] = true
		idx += 1
		if warm_quad == null:
			warm_quad = QuadMesh.new()
			warm_quad.size = Vector2(0.01, 0.01)
		if is_mm:
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "WarmMM_%02d" % idx
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = warm_quad
			mm.instance_count = 1
			mm.set_instance_transform(0, Transform3D.IDENTITY)
			mm.set_instance_custom_data(0, Color.BLACK)
			mmi.multimesh = mm
			mmi.material_override = mat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rig.add_child(mmi)
			mmi.owner = root
		else:
			var mi := MeshInstance3D.new()
			mi.name = "Warm_%02d" % idx
			mi.mesh = warm_quad
			mi.material_override = mat
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rig.add_child(mi)
			mi.owner = root
