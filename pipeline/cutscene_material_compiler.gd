extends RefCounted

const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")

const MATERIAL_RULES_PATH := "res://Tools/CutscenePipeline/material_rules.json"

var rules: Dictionary = {}
var manifests: Dictionary = {}
var shaders: Dictionary = {}
var noise_perlin: Texture2D
var noise_voronoi: Texture2D
var water_tex: Texture2D
var water_deep_tex: Texture2D
var water_wave_tex: Texture2D
var impostor_quad: Mesh


static func load_rules(path: String = MATERIAL_RULES_PATH) -> Dictionary:
	return PipelinePaths.load_json_dict(path)


static func _load_optional_tex(tex_path: String) -> Texture2D:
	if tex_path.is_empty() or not ResourceLoader.exists(tex_path):
		return null
	return load(tex_path) as Texture2D


func init_from_dicts(p_rules: Dictionary, p_manifests: Dictionary = {}, load_gpu_resources: bool = true, out_errors: Array = []) -> bool:
	rules = p_rules
	manifests = p_manifests
	if not load_gpu_resources:
		if rules.is_empty():
			out_errors.append({"stage": &"config", "code": &"RESOURCE_INIT_FAILED", "message": "Rules dictionary is empty", "node_path": ""})
			return false
		return true

	var reg: Dictionary = rules.get("shader_registry", {})
	for skey in reg.keys():
		var spath := str((reg[skey] as Dictionary).get("path", ""))
		if spath.is_empty():
			continue
		var sh := load(spath) as Shader
		if sh == null:
			out_errors.append({
				"stage": &"config",
				"code": &"RESOURCE_INIT_FAILED",
				"message": "Failed to load shader '%s' from %s" % [skey, spath],
				"node_path": spath,
			})
			return false
		shaders[str(skey)] = sh

	var shared_tex: Dictionary = rules.get("shared_textures", {})
	var p_perlin := str(shared_tex.get("noise_perlin", ""))
	var p_voronoi := str(shared_tex.get("noise_voronoi", ""))
	var p_water := str(shared_tex.get("water_tile", ""))
	var p_water_deep := str(shared_tex.get("water_deep", ""))
	var p_water_wave := str(shared_tex.get("water_wave", ""))

	noise_perlin = _load_optional_tex(p_perlin)
	noise_voronoi = _load_optional_tex(p_voronoi)
	water_tex = _load_optional_tex(p_water)
	water_deep_tex = _load_optional_tex(p_water_deep)
	water_wave_tex = _load_optional_tex(p_water_wave)
	if ResourceLoader.exists(CutsceneShadingScript.IMPOSTOR_QUAD_PATH):
		impostor_quad = load(CutsceneShadingScript.IMPOSTOR_QUAD_PATH) as Mesh

	for pair in [
		["noise_perlin", p_perlin, noise_perlin],
		["noise_voronoi", p_voronoi, noise_voronoi],
		["water_tile", p_water, water_tex],
		["water_deep", p_water_deep, water_deep_tex],
		["water_wave", p_water_wave, water_wave_tex],
	]:
		var cfg_p := str(pair[1])
		if not cfg_p.is_empty() and pair[2] == null:
			out_errors.append({
				"stage": &"config",
				"code": &"RESOURCE_INIT_FAILED",
				"message": "Failed to load configured shared_textures.%s at %s" % [pair[0], cfg_p],
				"node_path": cfg_p,
			})
			return false
	return true


static func color_from_arr(a: Array, fallback: Color = Color.WHITE) -> Color:
	if a.size() < 3:
		return fallback
	var al := float(a[3]) if a.size() > 3 else 1.0
	return Color(float(a[0]), float(a[1]), float(a[2]), al)


static func get_crowd_tint(cutscene_id: String, p_rules: Dictionary) -> Color:
	var tints: Dictionary = p_rules.get("crowd_tints", {})
	if not tints.has(cutscene_id):
		return Color.WHITE
	return color_from_arr(tints[cutscene_id] as Array, Color.WHITE)


static func get_crowd_haze(cutscene_id: String, p_rules: Dictionary) -> Dictionary:
	var hazes: Dictionary = p_rules.get("crowd_haze", {})
	if not hazes.has(cutscene_id):
		return {"color": Color.BLACK, "mix": 0.0}
	var d: Dictionary = hazes[cutscene_id]
	return {
		"color": color_from_arr(d.get("color", [0.0, 0.0, 0.0, 1.0]), Color.BLACK),
		"mix": clampf(float(d.get("mix", 0.0)), 0.0, 1.0),
	}


static func detect_enemy_species_and_texture(src_name: String, mat_name: String, p_rules: Dictionary) -> Dictionary:
	var cat: Dictionary = p_rules.get("enemy_catalog", {})
	var ln := (src_name + " " + mat_name).to_lower()
	var species := ""
	for k in cat.keys():
		var entry: Dictionary = cat[k]
		var kws: Array = entry.get("match_keywords", [str(k)])
		for kw in kws:
			if str(kw).to_lower() in ln:
				species = str(k)
				break
		if not species.is_empty():
			break
	if species.is_empty():
		return {}
	var spec: Dictionary = cat[species]
	var vars: Array = spec.get("variants", [])
	var def_var := str(spec.get("default_variant", ""))
	var chosen := def_var
	var chosen_tex := ""
	var chosen_idx := 0
	var mat_ln := mat_name.to_lower()
	var src_ln := src_name.to_lower()
	var matched := false
	for i in vars.size():
		var vd: Dictionary = vars[i]
		var vn := str(vd.get("name", ""))
		if vn == def_var and chosen_tex.is_empty():
			chosen_tex = str(vd.get("texture", ""))
			chosen_idx = i
		if vn.to_lower() in mat_ln:
			chosen = vn
			chosen_tex = str(vd.get("texture", ""))
			chosen_idx = i
			matched = true
			break
	if not matched:
		for i in vars.size():
			var vd2: Dictionary = vars[i]
			var vn2 := str(vd2.get("name", ""))
			if vn2.to_lower() in src_ln:
				chosen = vn2
				chosen_tex = str(vd2.get("texture", ""))
				chosen_idx = i
				break
	return {
		"kind": species,
		"scene_path": str(spec.get("actor_scene", "")),
		"variant": chosen,
		"variant_idx": chosen_idx,
		"texture_path": chosen_tex,
		"variant_atlas": str(spec.get("variant_atlas", "")),
	}


static func get_rig_catalog(p_rules: Dictionary) -> Dictionary:
	var rc = p_rules.get("rig_catalog", {})
	return rc if rc is Dictionary else {}


static func get_impostor_atlas_rows(p_rules: Dictionary) -> int:
	var cat: Dictionary = p_rules.get("enemy_catalog", {})
	var max_row := 0
	for k in cat.keys():
		var spec: Dictionary = cat[k]
		max_row = maxi(max_row, int(spec.get("atlas_row", 0)))
	return maxi(1, max_row + 1)


static func get_enemy_impostor_cell(kind: String, variant: String, p_rules: Dictionary) -> int:
	var cat: Dictionary = p_rules.get("enemy_catalog", {})
	var k := kind.to_lower()
	if not cat.has(k):
		return 0
	var spec: Dictionary = cat[k]
	var vars: Array = spec.get("variants", [])
	var col := 0
	for i in vars.size():
		if str((vars[i] as Dictionary).get("name", "")) == variant:
			col = i
			break
	return int(spec.get("atlas_row", 0)) * 4 + col


static func get_impostor_variants(p_rules: Dictionary) -> Array[Dictionary]:
	var cat: Dictionary = p_rules.get("enemy_catalog", {})
	var ordered: Array[Dictionary] = []
	for k in cat.keys():
		var spec: Dictionary = cat[k]
		var scene_path := str(spec.get("actor_scene", ""))
		var row := int(spec.get("atlas_row", 0))
		var vars: Array = spec.get("variants", [])
		for col in vars.size():
			var vd: Dictionary = vars[col]
			ordered.append({
				"kind": str(k),
				"scene": scene_path,
				"variant": str(vd.get("name", "")),
				"texture": str(vd.get("texture", "")),
				"row": row,
				"col": col,
			})
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return (int(a["row"]) * 4 + int(a["col"])) < (int(b["row"]) * 4 + int(b["col"]))
	)
	return ordered


static func match_exact_or_prefix_rule(node_name: String, mat_name: String, p_rules: Dictionary) -> Dictionary:
	for r_var in p_rules.get("exact_or_prefix_rules", []):
		var r: Dictionary = r_var
		var mtype := str(r.get("match", ""))
		var pat := str(r.get("pattern", ""))
		var matched := false
		if mtype == "mat_startswith" and mat_name.begins_with(pat):
			matched = true
		elif mtype == "mat_equals" and mat_name == pat:
			matched = true
		elif mtype == "mat_contains" and (pat in mat_name):
			matched = true
		if not matched and r.has("alt_node_equals") and node_name == str(r["alt_node_equals"]):
			matched = true
		if not matched and r.has("alt_node_contains"):
			for anc in r["alt_node_contains"]:
				if str(anc) in node_name:
					matched = true
					break
		if matched:
			return r
	return {}


static func match_vfx_override(mat_name: String, p_rules: Dictionary, cid: String = "") -> Dictionary:
	for vr_var in p_rules.get("vfx_overrides", []):
		var vr: Dictionary = vr_var
		if vr.has("cutscenes"):
			var cs: Array = vr["cutscenes"]
			if cid.is_empty() or not (cid in cs):
				continue
		if vr.has("exact") and mat_name == str(vr["exact"]):
			return vr
		if vr.has("pattern") and (str(vr["pattern"]) in mat_name):
			return vr
	return {}


static func match_texture_fallback(node_name: String, mat_name: String, p_rules: Dictionary) -> Dictionary:
	for tf_var in p_rules.get("texture_fallbacks", []):
		var tf: Dictionary = tf_var
		var p := str(tf.get("pattern", ""))
		var ap := str(tf.get("alt_node_pattern", ""))
		if (not p.is_empty() and p in mat_name) or (not ap.is_empty() and ap in node_name):
			return tf
	return {}


static func resolve_ocean_preset(_cid: String, sky_tex_path: String, tl: Dictionary, p_manifests: Dictionary) -> String:
	var preset_name := str((p_manifests.get(_cid, {}) as Dictionary).get("ocean_preset", ""))
	if not preset_name.is_empty():
		return preset_name
	if "Night" in sky_tex_path:
		return "night"
	if "Evening" in sky_tex_path:
		return "evening"
	var bg_a: Array = tl.get("world_bg_color", [0.16, 0.62, 0.98])
	if bg_a.size() >= 3:
		var bg_c := Color(float(bg_a[0]), float(bg_a[1]), float(bg_a[2]))
		if bg_c.get_luminance() < 0.25:
			return "night"
		if bg_c.r > bg_c.b * 1.15:
			return "evening"
	return "day"


static func extract_shading_profile(mats_meta: Dictionary, mat_names: Array, slot: String, default_thresh: float = 0.523) -> CutsceneShadingProfile:
	for mn in mat_names:
		var mkey := str(mn)
		if mats_meta.has(mkey):
			return CutsceneShadingProfile.from_meta(mats_meta[mkey], slot, default_thresh)
	return CutsceneShadingProfile.from_meta({}, slot, default_thresh)


func get_shader(key: String) -> Shader:
	if shaders.has(key):
		return shaders[key] as Shader
	var reg: Dictionary = rules.get("shader_registry", {})
	if reg.has(key):
		var sh := load(str((reg[key] as Dictionary).get("path", ""))) as Shader
		if sh != null:
			shaders[key] = sh
			return sh
	return null


func get_or_create_impostor_material(cutscene_id: String, cache: Dictionary) -> ShaderMaterial:
	var tint := get_crowd_tint(cutscene_id, rules)
	var haze := get_crowd_haze(cutscene_id, rules)
	var bob_amp := 0.0
	var cache_key := "impostor|%s|%s|%.2f|%.2f" % [str(tint), str(haze["color"]), float(haze["mix"]), bob_amp]
	if cache.has(cache_key):
		return cache[cache_key] as ShaderMaterial
	var sm := ShaderMaterial.new()
	sm.shader = get_shader("impostor")
	if ResourceLoader.exists(CutsceneShadingScript.IMPOSTOR_ATLAS_PATH):
		sm.set_shader_parameter(&"atlas_tex", load(CutsceneShadingScript.IMPOSTOR_ATLAS_PATH))
	if tint != Color.WHITE:
		sm.set_shader_parameter(&"albedo_tint", tint)
	sm.set_shader_parameter(&"haze_color", haze["color"])
	sm.set_shader_parameter(&"haze_mix", float(haze["mix"]))
	sm.set_shader_parameter(&"atlas_grid", Vector2(4.0, float(get_impostor_atlas_rows(rules))))
	sm.set_shader_parameter(&"alpha_scissor", 0.20)
	sm.set_shader_parameter(&"bob_amplitude", bob_amp)
	cache[cache_key] = sm
	return sm


func get_or_create_multimesh_material(tex_path: String, cutscene_id: String, cache: Dictionary, use_variant_atlas: bool = false) -> ShaderMaterial:
	var tint := get_crowd_tint(cutscene_id, rules)
	var haze := get_crowd_haze(cutscene_id, rules)
	var cache_key := "%s|%s|%s|%.2f|%d" % [tex_path, str(tint), str(haze["color"]), float(haze["mix"]), 1 if use_variant_atlas else 0]
	if cache.has(cache_key):
		return cache[cache_key] as ShaderMaterial
	var sm := ShaderMaterial.new()
	sm.shader = get_shader("multimesh")
	if not tex_path.is_empty() and ResourceLoader.exists(tex_path):
		sm.set_shader_parameter(&"albedo_tex", load(tex_path))
	if tint != Color.WHITE:
		sm.set_shader_parameter(&"albedo_tint", tint)
	sm.set_shader_parameter(&"haze_color", haze["color"])
	sm.set_shader_parameter(&"haze_mix", float(haze["mix"]))
	sm.set_shader_parameter(&"variant_atlas", 1.0 if use_variant_atlas else 0.0)
	cache[cache_key] = sm
	return sm


func make_toon_material(
	tex_path: String,
	profile: CutsceneShadingProfile = null,
	default_rim_col: Color = CutsceneShadingScript.DEFAULT_RIM_COLOR,
	force_unshaded: bool = false
) -> ShaderMaterial:
	return CutsceneShadingScript.make_toon_material(tex_path, profile, default_rim_col, force_unshaded, get_shader("toon"))


func build_actor_form_swaps(
	root: Node3D,
	actor_root: Node3D,
	from_form: String,
	to_form: String,
	swap_time: float,
	cfg: CutsceneActorConfig,
	mat_cache: Dictionary,
	swap_mesh_names: Array = []
) -> Array[CutsceneMaterialSwap]:
	var swaps: Array[CutsceneMaterialSwap] = []
	if root == null or actor_root == null or cfg == null:
		return swaps
	var skel := actor_root.find_child("Skeleton3D", true, false) as Skeleton3D
	if skel == null:
		return swaps
	var toon := get_shader("toon")
	var before_body := CutsceneShadingScript.make_actor_body_material(from_form, cfg, toon)
	var before_face := CutsceneShadingScript.make_actor_face_material(from_form, cfg, toon)
	var before_override := CutsceneShadingScript.make_toon_material(
		CutsceneShadingScript.get_actor_body_texture(cfg, from_form),
		cfg.get_shading_profile("Base"),
		Color.BLACK,
		true,
		toon
	) if not cfg.unshaded_override_mesh.is_empty() else before_body
	var after_body := CutsceneShadingScript.make_actor_body_material(to_form, cfg, toon)
	var after_face := CutsceneShadingScript.make_actor_face_material(to_form, cfg, toon)

	mat_cache["__swap_before_body_%s" % from_form] = before_body
	mat_cache["__swap_before_face_%s" % from_form] = before_face
	mat_cache["__swap_after_body_%s" % to_form] = after_body
	mat_cache["__swap_after_face_%s" % to_form] = after_face

	var tag := to_form.to_lower()
	var explicit_names: Array[String] = []
	for sn in swap_mesh_names:
		explicit_names.append(str(sn))
	for ch in skel.get_children():
		if not (ch is MeshInstance3D):
			continue
		var mi := ch as MeshInstance3D
		var matches_swap := (String(mi.name) in explicit_names) if not explicit_names.is_empty() else (cfg.visible_mesh_keywords.is_empty() or CutsceneShadingScript._matches_any_keyword(String(mi.name), cfg.visible_mesh_keywords))
		if not matches_swap:
			continue
		var sw0 := CutsceneMaterialSwap.new()
		sw0.node_path = root.get_path_to(mi)
		sw0.surface = 0
		sw0.swap_time = swap_time
		sw0.before_material = before_override if (not cfg.unshaded_override_mesh.is_empty() and String(mi.name) == cfg.unshaded_override_mesh) else before_body
		sw0.after_material = after_body
		sw0.tag = tag
		swaps.append(sw0)

		if mi.mesh != null and mi.mesh.get_surface_count() > 1:
			var sw1 := CutsceneMaterialSwap.new()
			sw1.node_path = root.get_path_to(mi)
			sw1.surface = 1
			sw1.swap_time = swap_time
			sw1.before_material = before_face
			sw1.after_material = after_face
			sw1.tag = tag
			swaps.append(sw1)
	return swaps


func apply_vfx_rule_params(
	sm: ShaderMaterial,
	r: Dictionary,
	meta: Dictionary,
	mat_name: String = "",
	vfx_opacity_scales: Dictionary = {}
) -> void:
	if r.has("use_noise_tex"):
		sm.set_shader_parameter(&"use_noise_tex", float(r["use_noise_tex"]))
	if r.has("noise"):
		sm.set_shader_parameter(&"noise_tex", noise_voronoi if str(r["noise"]) == "voronoi" else noise_perlin)
	for vec_key in [&"noise_scale", &"noise_scroll", &"uv_scroll"]:
		var ks := String(vec_key)
		if r.has(ks):
			var arr: Array = r[ks]
			sm.set_shader_parameter(vec_key, Vector2(float(arr[0]), float(arr[1])))
	for flt_key in [
		&"dissolve_cutoff", &"dissolve_softness", &"invert_noise", &"noise_contrast",
		&"fresnel_power", &"fresnel_strength", &"fresnel_invert", &"fresnel_to_emission", &"fresnel_base_alpha",
		&"front_only", &"uv_grad_alpha", &"radial_twist", &"radial_outer", &"aura_mode",
		&"additive_mix", &"emission_boost",
	]:
		var fks := String(flt_key)
		if r.has(fks):
			sm.set_shader_parameter(flt_key, float(r[fks]))
	if r.has("radial_mode"):
		sm.set_shader_parameter(&"radial_mode", float(r["radial_mode"]))
	elif bool(meta.get("radial_mode", false)):
		sm.set_shader_parameter(&"radial_mode", 1.0)
	if r.has("opacity_scale"):
		if not mat_name.is_empty():
			vfx_opacity_scales[mat_name] = float(r["opacity_scale"])
	if r.has("opacity"):
		var opac := float(r["opacity"])
		var add_p = sm.get_shader_parameter(&"additive_mix")
		var add_val := float(add_p) if add_p != null else 0.0
		if add_val > 0.5:
			opac *= float(meta.get("additive_opacity_scale", 1.0))
		sm.set_shader_parameter(&"opacity", clampf(opac, 0.0, 1.0))
	if r.has("color_a"):
		sm.set_shader_parameter(&"color_a", color_from_arr(r["color_a"]))
	if r.has("color_b"):
		sm.set_shader_parameter(&"color_b", color_from_arr(r["color_b"]))
	if bool(r.get("use_meta_fade_color", false)) and meta.has("fade_color"):
		var fc := color_from_arr(meta["fade_color"])
		if maxf(fc.r, maxf(fc.g, fc.b)) > 0.05:
			if fc.r > 0.90 and fc.g > 0.80 and fc.b < 0.15:
				fc = fc.lerp(Color(1.0, 0.93, 0.32, 1.0), 0.35)
			sm.set_shader_parameter(&"color_a", fc)
			sm.set_shader_parameter(&"color_b", fc.lerp(Color(1.0, 0.97, 0.66, 1.0), 0.25))
	if bool(r.get("use_blend_emission", false)):
		var em_str := maxf(float(meta.get("emission_strength", 1.0)), 0.01)
		var ramp: Array = meta.get("ramp_colors", [])
		if ramp.size() >= 2:
			var lin_a: Array = ramp[0]
			var lin_b: Array = ramp[1]
			var mix_lo := Color(
				lerpf(float(lin_a[0]), float(lin_b[0]), 0.40),
				lerpf(float(lin_a[1]), float(lin_b[1]), 0.40),
				lerpf(float(lin_a[2]), float(lin_b[2]), 0.40),
				1.0
			)
			var mix_hi := Color(
				lerpf(float(lin_a[0]), float(lin_b[0]), 0.80),
				lerpf(float(lin_a[1]), float(lin_b[1]), 0.80),
				lerpf(float(lin_a[2]), float(lin_b[2]), 0.80),
				1.0
			)
			var srgb_a := Color(
				pow(clampf(mix_lo.r * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(mix_lo.g * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(mix_lo.b * em_str, 0.0, 1.0), 1.0 / 2.2),
				1.0
			)
			var srgb_b := Color(
				pow(clampf(mix_hi.r * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(mix_hi.g * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(mix_hi.b * em_str, 0.0, 1.0), 1.0 / 2.2),
				1.0
			)
			sm.set_shader_parameter(&"color_a", srgb_a)
			sm.set_shader_parameter(&"color_b", srgb_b.lerp(Color(1.0, 0.99, 0.86, 1.0), 0.30))
		elif meta.has("emission_color_linear"):
			var ec: Array = meta["emission_color_linear"]
			var srgb_e := Color(
				pow(clampf(float(ec[0]) * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(float(ec[1]) * em_str, 0.0, 1.0), 1.0 / 2.2),
				pow(clampf(float(ec[2]) * em_str, 0.0, 1.0), 1.0 / 2.2),
				1.0
			)
			sm.set_shader_parameter(&"color_a", srgb_e)
			sm.set_shader_parameter(&"color_b", srgb_e.lerp(Color(1.0, 1.0, 1.0, 1.0), 0.35))
		if not r.has("opacity_scale") and em_str > 1.01:
			if not mat_name.is_empty():
				vfx_opacity_scales[mat_name] = clampf(pow(em_str, 1.0 / 2.2) * 1.4, 1.0, 3.0)


func _build_exact_rule_material(
	r: Dictionary,
	tl: Dictionary,
	meta: Dictionary,
	sky_tex_path: String,
	mesh_extent: float,
	cid: String,
	sky_uses_repo_glb: bool = false,
	mat_name: String = "",
	vfx_opacity_scales: Dictionary = {}
) -> Material:
	var textures: Array = meta.get("textures", [])
	var kind := str(r.get("kind", ""))
	if kind == "sky":
		var s_sky := ShaderMaterial.new()
		s_sky.shader = get_shader("sky")
		var baked_pfx := str(rules.get("sky_baked_prefix", "TEX_Sky_Baked_"))
		if baked_pfx in sky_tex_path:
			s_sky.set_shader_parameter(&"sky_preset", 3)
			s_sky.set_shader_parameter(&"flip_v", 0.0)
			s_sky.set_shader_parameter(&"saturation", 1.0)
		else:
			var preset := 0
			if "Evening" in sky_tex_path:
				preset = 1
			elif "Night" in sky_tex_path:
				preset = 2
			s_sky.set_shader_parameter(&"sky_preset", preset)
			var do_flip := bool(tl.get("sky_flip_v", false)) and not sky_uses_repo_glb
			s_sky.set_shader_parameter(&"flip_v", 1.0 if do_flip else 0.0)
		if not sky_tex_path.is_empty() and ResourceLoader.exists(sky_tex_path):
			s_sky.set_shader_parameter(&"sky_tex", load(sky_tex_path))
		return s_sky
	if kind == "space_blender":
		var s_sp := ShaderMaterial.new()
		s_sp.shader = get_shader("space")
		var sp_baked := str(r.get("baked_texture", ""))
		if not sp_baked.is_empty() and ResourceLoader.exists(sp_baked):
			s_sp.set_shader_parameter(&"space_tex", load(sp_baked))
			s_sp.set_shader_parameter(&"use_baked_tex", 1.0)
		if r.has("ambient_lift"):
			var al: Array = r["ambient_lift"]
			s_sp.set_shader_parameter(&"ambient_lift", Vector3(float(al[0]), float(al[1]), float(al[2])))
		return s_sp
	if kind == "planet_blender":
		var s_pl := ShaderMaterial.new()
		s_pl.shader = get_shader("planet")
		var pl_tex := str(r.get("baked_texture", ""))
		if not pl_tex.is_empty() and ResourceLoader.exists(pl_tex):
			s_pl.set_shader_parameter(&"planet_tex", load(pl_tex))
			s_pl.set_shader_parameter(&"use_baked_tex", 1.0)
		return s_pl
	if kind == "portal_blender":
		var s_pt := ShaderMaterial.new()
		s_pt.shader = get_shader("portal")
		s_pt.set_shader_parameter(&"portal_layer", int(r.get("portal_layer", 0)))
		s_pt.set_shader_parameter(&"noise_tex", noise_perlin)
		s_pt.set_shader_parameter(&"opacity", float(r.get("opacity", 1.0)))
		s_pt.set_shader_parameter(&"emission_boost", float(r.get("emission_boost", 1.0)))
		var pt_tex := str(r.get("baked_texture", ""))
		if not pt_tex.is_empty() and ResourceLoader.exists(pt_tex):
			s_pt.set_shader_parameter(&"portal_tex", load(pt_tex))
			s_pt.set_shader_parameter(&"use_baked_tex", 1.0)
		return s_pt
	if kind == "space":
		var st2 := StandardMaterial3D.new()
		st2.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		st2.cull_mode = BaseMaterial3D.CULL_DISABLED
		st2.albedo_color = color_from_arr(r.get("albedo_color", [0.015, 0.025, 0.07, 1.0]))
		if r.has("uv_scale"):
			var uvs: Array = r["uv_scale"]
			st2.uv1_scale = Vector3(float(uvs[0]), float(uvs[1]), 1.0)
		var sp_tex := str(textures[0]) if textures.size() > 0 else str(r.get("texture", ""))
		if not sp_tex.is_empty() and ResourceLoader.exists(sp_tex):
			st2.albedo_texture = load(sp_tex)
		return st2
	if kind == "alpha_shadow":
		var st_sh := StandardMaterial3D.new()
		st_sh.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		st_sh.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		st_sh.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		st_sh.cull_mode = BaseMaterial3D.CULL_DISABLED
		st_sh.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		st_sh.texture_repeat = bool(r.get("repeat", false))
		st_sh.albedo_color = color_from_arr(r.get("albedo_color", [1.0, 1.0, 1.0, float(r.get("opacity", 0.85))]))
		var sh_tex := str(textures[0]) if textures.size() > 0 else str(r.get("texture", ""))
		if not sh_tex.is_empty() and ResourceLoader.exists(sh_tex):
			st_sh.albedo_texture = load(sh_tex)
		return st_sh
	if kind == "toon":
		var p_toon := CutsceneShadingProfile.new()
		p_toon.rim_strength = float(r.get("rim_strength", 0.0))
		p_toon.rim_color = color_from_arr(r.get("rim_color", [1.0, 1.0, 1.0, 1.0]))
		p_toon.shadow_color = color_from_arr(r.get("shadow_color", [0.001, 0.002, 0.065, 1.0]))
		p_toon.shadow_mix = float(r.get("shadow_mix", 0.50))
		p_toon.shadow_threshold = float(r.get("shadow_threshold", 0.523))
		p_toon.is_unshaded = float(r.get("unshaded_mix", 0.0)) >= 0.5
		p_toon.rim_ior = 0.99
		var tp := make_toon_material("", p_toon, Color.WHITE, p_toon.is_unshaded)
		tp.set_shader_parameter(&"unshaded_mix", float(r.get("unshaded_mix", 0.0)))
		tp.set_shader_parameter(&"albedo_tint", color_from_arr(r.get("albedo_tint", [1.0, 1.0, 1.0, 1.0])))
		return tp
	if kind == "toon_ocean":
		var preset_name := resolve_ocean_preset(cid, sky_tex_path, tl, manifests)
		var presets: Dictionary = r.get("presets", {})
		var pdict: Dictionary = presets.get(preset_name, presets.get("day", {}))
		var ext := mesh_extent if mesh_extent > 1.0 else 199.0
		var f_scale := clampf(ext / float(r.get("foam_tile_meters", 3.6)), 40.0, 260.0)
		var d_scale := clampf(ext / float(r.get("deep_tile_meters", 90.0)), 1.8, 11.0)
		var w_scale := minf(0.05, 5.0 / f_scale)
		var tw := ShaderMaterial.new()
		tw.shader = get_shader("toon_water")
		tw.render_priority = 0
		tw.set_shader_parameter(&"water_texture", water_tex)
		tw.set_shader_parameter(&"deep_water_texture", water_deep_tex)
		tw.set_shader_parameter(&"wave_displacement_map", water_wave_tex)
		tw.set_shader_parameter(&"deep_scale", d_scale)
		tw.set_shader_parameter(&"foam_scale", f_scale)
		tw.set_shader_parameter(&"base_water_color", color_from_arr(pdict.get("base", [0.0684, 0.5518, 1.0, 1.0])))
		tw.set_shader_parameter(&"deep_water_color", color_from_arr(pdict.get("deep", [0.0, 0.4022, 0.9255, 1.0])))
		tw.set_shader_parameter(&"foam_color", color_from_arr(pdict.get("foam", [0.0430, 0.6252, 1.0, 1.0])))
		tw.set_shader_parameter(&"wave_scale", w_scale)
		tw.set_shader_parameter(&"wave_speed", float(pdict.get("wave_speed", 0.01)))
		tw.set_shader_parameter(&"foam_pan_speed", Vector2(0.0, 0.05))
		tw.set_shader_parameter(&"deep_pan_speed", Vector2(0.02, 0.02))
		tw.set_shader_parameter(&"plane_scale", Vector3(1.0, 1.0, 1.0))
		tw.set_shader_parameter(&"topdown_darken", float(pdict.get("topdown_darken", 0.0)))
		return tw
	if kind == "toon_planet":
		var p_pl := CutsceneShadingProfile.new()
		p_pl.rim_strength = float(r.get("rim_strength", 0.35))
		p_pl.rim_color = color_from_arr(r.get("rim_color", [0.72, 0.90, 1.0, 1.0]))
		p_pl.shadow_color = color_from_arr(r.get("shadow_color", [0.05, 0.12, 0.28, 1.0]))
		p_pl.shadow_mix = float(r.get("shadow_mix", 0.60))
		p_pl.shadow_threshold = 0.523
		p_pl.rim_ior = 0.94
		var tp_pl := make_toon_material("", p_pl, p_pl.rim_color, false)
		tp_pl.set_shader_parameter(&"rim_power", 4.2)
		tp_pl.set_shader_parameter(&"rim_threshold", 0.55)
		tp_pl.set_shader_parameter(&"unshaded_mix", float(r.get("unshaded_mix", 0.95)))
		tp_pl.set_shader_parameter(&"use_noise_ramp", 1.0)
		tp_pl.set_shader_parameter(&"noise_tex", noise_perlin if str(r.get("noise", "perlin")) == "perlin" else noise_voronoi)
		var ns_p: Array = r.get("noise_scale", [3.5, 3.5])
		tp_pl.set_shader_parameter(&"noise_scale", Vector2(float(ns_p[0]), float(ns_p[1])))
		tp_pl.set_shader_parameter(&"noise_scroll", Vector2(0.0, 0.0))
		tp_pl.set_shader_parameter(&"albedo_tint", color_from_arr(r.get("color_a", [0.22, 0.45, 0.72, 1.0])))
		tp_pl.set_shader_parameter(&"ramp_color_b", color_from_arr(r.get("color_b", [0.78, 0.90, 0.97, 1.0])))
		tp_pl.set_shader_parameter(&"ramp_power", float(r.get("ramp_power", 1.2)))
		tp_pl.set_shader_parameter(&"alpha_scissor", 0.0)
		return tp_pl
	if kind == "cloud_shader":
		var sc := ShaderMaterial.new()
		sc.shader = get_shader("cloud")
		sc.set_shader_parameter(&"noise_texture1", noise_perlin)
		sc.set_shader_parameter(&"noise_texture2", noise_voronoi)
		var n1s: Array = r.get("noise1_scale", [1.5, 6.0])
		var n2s: Array = r.get("noise2_scale", [3.5, 14.0])
		var n1p: Array = r.get("noise1_pan_speed", [0.004, 0.001])
		var n2p: Array = r.get("noise2_pan_speed", [0.008, -0.001])
		var soff: Array = r.get("shadow_offset", [-0.012, 0.010])
		sc.set_shader_parameter(&"noise1_scale", Vector2(float(n1s[0]), float(n1s[1])))
		sc.set_shader_parameter(&"noise2_scale", Vector2(float(n2s[0]), float(n2s[1])))
		sc.set_shader_parameter(&"noise1_pan_speed", Vector2(float(n1p[0]), float(n1p[1])))
		sc.set_shader_parameter(&"noise2_pan_speed", Vector2(float(n2p[0]), float(n2p[1])))
		sc.set_shader_parameter(&"cloud_threshold", float(r.get("cloud_threshold", 0.34)))
		sc.set_shader_parameter(&"cloud_smoothness", float(r.get("cloud_smoothness", 0.18)))
		sc.set_shader_parameter(&"shadow_offset", Vector2(float(soff[0]), float(soff[1])))
		sc.set_shader_parameter(&"shadow_color", color_from_arr(r.get("shadow_color", [0.18, 0.35, 0.55, 0.35])))
		sc.set_shader_parameter(&"color_a", color_from_arr(r.get("color_a", [0.70, 0.90, 0.98, 1.0])))
		sc.set_shader_parameter(&"color_b", color_from_arr(r.get("color_b", [0.94, 0.98, 1.0, 1.0])))
		sc.set_shader_parameter(&"opacity", float(r.get("opacity", 0.28)))
		var cl_tex := str(r.get("baked_texture", ""))
		if not cl_tex.is_empty() and ResourceLoader.exists(cl_tex):
			sc.set_shader_parameter(&"baked_tex", load(cl_tex))
			sc.set_shader_parameter(&"use_baked_tex", 1.0)
		return sc
	if kind == "vfx":
		var smg := ShaderMaterial.new()
		smg.shader = get_shader("vfx")
		apply_vfx_rule_params(smg, r, meta, mat_name, vfx_opacity_scales)
		return smg
	return null


func get_or_build_prop_material(
	node_name: String,
	mat_name: String,
	tl: Dictionary,
	mats_meta: Dictionary,
	sky_tex_path: String,
	cache: Dictionary,
	mesh_extent: float = 0.0,
	cid: String = "",
	sky_uses_repo_glb: bool = false,
	vfx_opacity_scales: Dictionary = {}
) -> Material:
	var exact_rule := match_exact_or_prefix_rule(node_name, mat_name, rules)
	var key := mat_name if not mat_name.is_empty() else ("__node__" + node_name)
	if str(exact_rule.get("kind", "")) == "toon_ocean":
		key = "%s|%d" % [key, roundi(mesh_extent)]
	if cache.has(key):
		return cache[key]

	var meta: Dictionary = mats_meta.get(mat_name, {})
	var textures: Array = meta.get("textures", [])
	var colors: Array = meta.get("colors", [])
	var mat: Material = null

	if not exact_rule.is_empty():
		mat = _build_exact_rule_material(exact_rule, tl, meta, sky_tex_path, mesh_extent, cid, sky_uses_repo_glb, mat_name, vfx_opacity_scales)

	if mat == null:
		var vr := match_vfx_override(mat_name, rules, cid)
		if not vr.is_empty():
			var smv := ShaderMaterial.new()
			smv.shader = get_shader("vfx")
			smv.set_shader_parameter(&"use_noise_tex", 1.0)
			smv.set_shader_parameter(&"noise_tex", noise_perlin)
			smv.set_shader_parameter(&"noise_scale", Vector2(2.5, 2.5))
			smv.set_shader_parameter(&"noise_scroll", Vector2(0.25, 0.35))
			smv.set_shader_parameter(&"dissolve_cutoff", -0.2)
			smv.set_shader_parameter(&"color_a", Color(1.0, 0.90, 0.30, 1.0))
			smv.set_shader_parameter(&"color_b", Color(1.0, 0.55, 0.08, 1.0))
			apply_vfx_rule_params(smv, vr, meta, mat_name, vfx_opacity_scales)
			if bool(vr.get("use_meta_colors", false)) and colors.size() >= 1:
				var ca := color_from_arr(colors[0])
				var cb := color_from_arr(colors[1]) if colors.size() >= 2 else ca
				smv.set_shader_parameter(&"color_a", ca)
				smv.set_shader_parameter(&"color_b", cb)
			mat = smv

	if mat == null:
		var tf := match_texture_fallback(node_name, mat_name, rules)
		var def_mode := str(rules.get("default_material_mode", "pbr")).to_lower()
		var is_toon_meta := bool(meta.get("has_toon_lit", false))
		if def_mode == "pbr" and tf.is_empty() and not is_toon_meta:
			return null
		var tex_res := ""
		var scissor := 0.0
		if textures.size() > 0:
			tex_res = str(textures[0])
		elif not tf.is_empty():
			tex_res = str(tf.get("path", ""))
			if tf.has("alpha_scissor"):
				scissor = float(tf["alpha_scissor"])
		var scissor_pats: Array = rules.get("alpha_scissor_material_patterns", ["Shadow"])
		for sp_v in scissor_pats:
			var sp_s := str(sp_v)
			if not sp_s.is_empty() and sp_s in mat_name:
				scissor = 0.5
				break
		var prop_profile := CutsceneShadingProfile.from_meta(meta, mat_name, 0.523)
		var tm := make_toon_material(tex_res, prop_profile, Color.BLACK, false)
		if scissor > 0.0:
			tm.set_shader_parameter(&"alpha_scissor", scissor)
		if "Shadow" in mat_name:
			tm.set_shader_parameter(&"uv_clip", 1.0)
		if tex_res.is_empty():
			var solid_arr: Array = meta.get("fade_color", []) if meta.has("fade_color") else (colors[0] if colors.size() > 0 else [1.0, 1.0, 1.0, 1.0])
			tm.set_shader_parameter(&"albedo_tint", color_from_arr(solid_arr, Color.WHITE))
			tm.set_shader_parameter(&"unshaded_mix", 1.0)
			tm.set_shader_parameter(&"alpha_scissor", 0.0)
		mat = tm

	cache[key] = mat
	return mat


func collect_material_texture_errors(mat_cache: Dictionary) -> Array[Dictionary]:
	var errs: Array[Dictionary] = []
	var reg: Dictionary = rules.get("shader_registry", {})
	var path_to_reqs: Dictionary = {}
	for skey in reg.keys():
		var ent: Dictionary = reg[skey]
		path_to_reqs[str(ent.get("path", ""))] = ent.get("required_textures", [])

	for key in mat_cache.keys():
		var m = mat_cache[key]
		if not (m is ShaderMaterial):
			continue
		var sm := m as ShaderMaterial
		var key_s := str(key)
		var ubt = sm.get_shader_parameter(&"use_base_tex")
		if ubt != null and float(ubt) > 0.5 and not (sm.get_shader_parameter(&"base_tex") is Texture2D):
			errs.append({"stage": &"validate_materials", "code": &"VALIDATION_TEXTURE_FAILED", "message": "Material '%s' has use_base_tex>0.5 but null base_tex" % key_s, "node_path": key_s})
		var unt = sm.get_shader_parameter(&"use_noise_tex")
		if unt != null and float(unt) > 0.5 and not (sm.get_shader_parameter(&"noise_tex") is Texture2D):
			errs.append({"stage": &"validate_materials", "code": &"VALIDATION_TEXTURE_FAILED", "message": "Material '%s' has use_noise_tex>0.5 but null noise_tex" % key_s, "node_path": key_s})
		var unr = sm.get_shader_parameter(&"use_noise_ramp")
		if unr != null and float(unr) > 0.5 and not (sm.get_shader_parameter(&"noise_tex") is Texture2D):
			errs.append({"stage": &"validate_materials", "code": &"VALIDATION_TEXTURE_FAILED", "message": "Material '%s' has use_noise_ramp>0.5 but null noise_tex" % key_s, "node_path": key_s})
		if sm.shader != null and path_to_reqs.has(sm.shader.resource_path):
			for req_name in path_to_reqs[sm.shader.resource_path]:
				if not (sm.get_shader_parameter(StringName(str(req_name))) is Texture2D):
					errs.append({"stage": &"validate_materials", "code": &"VALIDATION_TEXTURE_FAILED", "message": "Material '%s' missing required uniform %s" % [key_s, str(req_name)], "node_path": key_s})
	return errs


func validate_material_textures(mat_cache: Dictionary) -> bool:
	return collect_material_texture_errors(mat_cache).is_empty()
