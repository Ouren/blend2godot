class_name CutsceneShading
extends RefCounted

const _PROFILE_SCRIPT = preload("res://Cutscenes/Runtime/Config/CutsceneShadingProfile.gd")
const _ACTOR_CFG_SCRIPT = preload("res://Cutscenes/Runtime/Config/CutsceneActorConfig.gd")
const _MAT_SWAP_SCRIPT = preload("res://Cutscenes/Runtime/Config/CutsceneMaterialSwap.gd")

const TOON_SHADER_PATH := "res://Cutscenes/Shaders/cutscene_toon.gdshader"
const VFX_SHADER_PATH := "res://Cutscenes/Shaders/cutscene_vfx_uber.gdshader"
const IMPOSTOR_ATLAS_PATH := "res://Cutscenes/Textures/TEX_Enemy_Impostor_Atlas.png"
const IMPOSTOR_QUAD_PATH := "res://Cutscenes/Actors/Meshes/enemy_impostor_quad.res"

const DEFAULT_RIM_COLOR := Color(0.275, 0.313, 0.353, 1.0)


static func resolve_rim_curve(rim_strength: float, rim_ior: float) -> Dictionary:
	var rim_pow := 4.2 if rim_ior <= 0.95 else (6.0 if rim_ior <= 0.985 else 7.5)
	var rim_thr := 0.62 if rim_ior <= 0.95 else 0.78
	var rim_str_eff := rim_strength * (1.0 if rim_ior <= 0.95 else 0.45)
	return {
		"power": rim_pow,
		"threshold": rim_thr,
		"strength": rim_str_eff,
	}


static func get_actor_body_texture(cfg: CutsceneActorConfig, form: String) -> String:
	if cfg == null:
		return ""
	if cfg.body_textures.has(form):
		return str(cfg.body_textures[form])
	if cfg.body_textures.has("Base"):
		return str(cfg.body_textures["Base"])
	return cfg.texture_path


static func get_actor_face_texture(cfg: CutsceneActorConfig, form: String) -> String:
	if cfg == null:
		return ""
	if cfg.face_textures.has(form):
		return str(cfg.face_textures[form])
	return str(cfg.face_textures.get("Base", ""))


static func resolve_form_for_mesh(mesh_name: String, cfg: CutsceneActorConfig) -> String:
	if cfg == null:
		return "Base"
	for suffix in cfg.form_mesh_suffixes.keys():
		var s := str(suffix)
		if not s.is_empty() and s in mesh_name:
			return str(cfg.form_mesh_suffixes[suffix])
	return "Base"


static func _matches_any_keyword(text: String, keywords: PackedStringArray) -> bool:
	for kw in keywords:
		var k := str(kw)
		if not k.is_empty() and k in text:
			return true
	return false


static func make_toon_material(
	tex_path: String,
	profile: CutsceneShadingProfile = null,
	default_rim_col: Color = DEFAULT_RIM_COLOR,
	force_unshaded: bool = false,
	toon_shader: Shader = null
) -> ShaderMaterial:
	var shader := toon_shader if toon_shader != null else (load(TOON_SHADER_PATH) as Shader)
	var sm := ShaderMaterial.new()
	sm.shader = shader
	if not tex_path.is_empty() and ResourceLoader.exists(tex_path):
		sm.set_shader_parameter(&"albedo_tex", load(tex_path))

	var sh_col := Color(0.001, 0.002, 0.065, 1.0)
	var sh_mix := 0.50
	var sh_thr := 0.523
	var rim_col := default_rim_col
	var rim_str := 0.0
	var rim_ior := 0.99
	var unsh := 1.0 if force_unshaded else 0.0
	if profile != null:
		sh_col = profile.shadow_color
		sh_mix = profile.shadow_mix
		sh_thr = profile.shadow_threshold
		rim_col = profile.rim_color
		rim_str = profile.rim_strength
		rim_ior = profile.rim_ior
		if force_unshaded or profile.is_unshaded:
			unsh = 1.0

	var curve := resolve_rim_curve(rim_str, rim_ior)
	# shadow_color and rim_color are linear vec4 uniforms (no source_color hint); pass Vector4
	# explicitly so Godot 4 serializes/applies exact Blender linear values instead of dropping them.
	sm.set_shader_parameter(&"shadow_color", Vector4(sh_col.r, sh_col.g, sh_col.b, sh_col.a))
	sm.set_shader_parameter(&"shadow_mix", sh_mix)
	sm.set_shader_parameter(&"shadow_threshold", sh_thr)
	sm.set_shader_parameter(&"shadow_smoothness", 0.015)
	sm.set_shader_parameter(&"unshaded_mix", unsh)
	sm.set_shader_parameter(&"rim_strength", float(curve["strength"]))
	sm.set_shader_parameter(&"rim_color", Vector4(rim_col.r, rim_col.g, rim_col.b, rim_col.a))
	sm.set_shader_parameter(&"rim_power", float(curve["power"]))
	sm.set_shader_parameter(&"rim_threshold", float(curve["threshold"]))
	return sm


static func _default_face_profile() -> CutsceneShadingProfile:
	var p := CutsceneShadingProfile.new()
	p.slot_name = "Face"
	p.shadow_threshold = 0.418
	p.rim_strength = 0.0
	return p


static func make_actor_body_material(form: String, cfg: CutsceneActorConfig, toon_shader: Shader) -> ShaderMaterial:
	var slot := form
	var profile := cfg.get_shading_profile(form)
	if profile == null and (form in cfg.base_alias_forms):
		slot = "Base"
		profile = cfg.get_shading_profile("Base")
	var def_rim := DEFAULT_RIM_COLOR
	if cfg.form_rim_colors.has(form):
		def_rim = cfg.form_rim_colors[form] as Color
	elif cfg.form_rim_colors.has(slot):
		def_rim = cfg.form_rim_colors[slot] as Color
	var mat := make_toon_material(get_actor_body_texture(cfg, form), profile, def_rim, false, toon_shader)
	if cfg.unshaded_iris:
		mat.set_shader_parameter(&"unshaded_iris_mode", 1.0)
		mat.set_shader_parameter(&"iris_uv_rect", cfg.iris_uv_rect)
		mat.set_shader_parameter(&"sclera_uv_rect", cfg.sclera_uv_rect)
	if form in cfg.iris_recolor_forms:
		mat.set_shader_parameter(&"hyper_iris_mode", 1.0)
		mat.set_shader_parameter(&"iris_uv_rect", cfg.iris_uv_rect)
		mat.set_shader_parameter(&"iris_recolor_rgb", Vector3(cfg.iris_recolor_rgb.r, cfg.iris_recolor_rgb.g, cfg.iris_recolor_rgb.b))
	if cfg.form_max_shadow_mix.has(form):
		var cur_mix := float(mat.get_shader_parameter(&"shadow_mix"))
		mat.set_shader_parameter(&"shadow_mix", minf(cur_mix, float(cfg.form_max_shadow_mix[form])))
	return mat


static func make_actor_face_material(form: String, cfg: CutsceneActorConfig, toon_shader: Shader) -> ShaderMaterial:
	var profile := cfg.get_shading_profile("%sFace" % form)
	if profile == null:
		profile = cfg.get_shading_profile("Face")
	if profile == null:
		profile = _default_face_profile()
	var mat := make_toon_material(get_actor_face_texture(cfg, form), profile, DEFAULT_RIM_COLOR, false, toon_shader)
	mat.set_shader_parameter(&"alpha_scissor", 0.5)
	return mat


static func configure_actor(
	actor_root: Node3D,
	cfg: CutsceneActorConfig,
	toon_shader: Shader = null,
	vfx_shader: Shader = null
) -> void:
	if actor_root == null or cfg == null:
		return
	var skel := actor_root.find_child("Skeleton3D", true, false) as Skeleton3D
	if skel == null:
		return
	skel.scale = cfg.root_scale
	if cfg.shading_mode.to_lower() == "pbr":
		var has_used_pbr := not cfg.used_mesh_names.is_empty()
		for ch in skel.get_children():
			if not (ch is MeshInstance3D):
				continue
			var mi := ch as MeshInstance3D
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.extra_cull_margin = 8.0
			if has_used_pbr and not (String(mi.name) in cfg.used_mesh_names):
				mi.visible = false
			elif not cfg.visible_mesh_keywords.is_empty():
				mi.visible = _matches_any_keyword(String(mi.name), cfg.visible_mesh_keywords)
		return

	var toon := toon_shader if toon_shader != null else (load(TOON_SHADER_PATH) as Shader)
	var vfx := vfx_shader if vfx_shader != null else (load(VFX_SHADER_PATH) as Shader)

	if cfg.rig_role != "hero":
		if cfg.texture_path.is_empty() and cfg.shading_profiles.is_empty():
			return
		var profile := cfg.get_shading_profile("Base")
		var mat := make_toon_material(cfg.texture_path, profile, DEFAULT_RIM_COLOR, false, toon)
		for ch in skel.get_children():
			if ch is MeshInstance3D:
				var mi := ch as MeshInstance3D
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.extra_cull_margin = 8.0
				mi.set_surface_override_material(0, mat)
		return

	if cfg.body_textures.is_empty() and cfg.texture_path.is_empty() and cfg.shading_profiles.is_empty():
		return

	var base_form := cfg.initial_form if (cfg.initial_form in cfg.base_alias_forms) else "Base"
	var face_tex := get_actor_face_texture(cfg, base_form)
	var face_mat: ShaderMaterial = make_actor_face_material(base_form, cfg, toon) if not face_tex.is_empty() else null
	var body_mats := {
		"Base": make_actor_body_material(base_form, cfg, toon),
	}
	for fv in cfg.form_mesh_suffixes.values():
		var fkey := str(fv)
		if not fkey.is_empty() and not body_mats.has(fkey):
			body_mats[fkey] = make_actor_body_material(fkey, cfg, toon)

	var unshaded_override_mat: ShaderMaterial = null
	if not cfg.unshaded_override_mesh.is_empty():
		unshaded_override_mat = make_toon_material(
			get_actor_body_texture(cfg, base_form),
			cfg.get_shading_profile("Base"),
			Color.BLACK,
			true,
			toon
		)

	var active_form := "Base" if (cfg.initial_form in cfg.base_alias_forms) else cfg.initial_form
	var has_used_filter := not cfg.used_mesh_names.is_empty()
	for ch in skel.get_children():
		if not (ch is MeshInstance3D):
			continue
		var mi := ch as MeshInstance3D
		if has_used_filter and not (String(mi.name) in cfg.used_mesh_names):
			mi.visible = false
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 8.0
		var form := resolve_form_for_mesh(String(mi.name), cfg)

		if _matches_any_keyword(String(mi.name), cfg.energy_mesh_keywords) and form != "Base" and vfx != null:
			var aura := ShaderMaterial.new()
			aura.shader = vfx
			var aura_tex := get_actor_body_texture(cfg, form)
			if not aura_tex.is_empty() and ResourceLoader.exists(aura_tex):
				aura.set_shader_parameter(&"use_base_tex", 1.0)
				aura.set_shader_parameter(&"base_tex", load(aura_tex))
			aura.set_shader_parameter(&"color_a", Color(1.0, 0.92, 0.46, 1.0))
			aura.set_shader_parameter(&"color_b", Color(1.0, 0.97, 0.74, 1.0))
			aura.set_shader_parameter(&"front_only", 1.0)
			aura.set_shader_parameter(&"fresnel_to_emission", 1.0)
			aura.set_shader_parameter(&"fresnel_power", 2.0)
			aura.set_shader_parameter(&"fresnel_strength", 0.25)
			var ab_boost := maxf(cfg.energy_aura_boost, 0.1)
			aura.set_shader_parameter(&"emission_boost", 1.08 * ab_boost)
			var base_opac := 0.72 if (cfg.energy_mesh_keywords.size() > 1 and str(cfg.energy_mesh_keywords[1]) in String(mi.name)) else 0.66
			aura.set_shader_parameter(&"opacity", clampf(base_opac * clampf(ab_boost, 1.0, 1.25), 0.0, 0.95))
			aura.set_shader_parameter(&"additive_mix", 0.0)
			mi.set_surface_override_material(0, aura)
		elif unshaded_override_mat != null and String(mi.name) == cfg.unshaded_override_mesh:
			mi.set_surface_override_material(0, unshaded_override_mat)
		else:
			mi.set_surface_override_material(0, body_mats.get(form, body_mats["Base"]) as Material)
			if face_mat != null and mi.mesh != null and mi.mesh.get_surface_count() > 1:
				mi.set_surface_override_material(1, face_mat)

		mi.visible = (form == active_form) and (cfg.visible_mesh_keywords.is_empty() or _matches_any_keyword(String(mi.name), cfg.visible_mesh_keywords))


static func apply_material_swaps(
	root: Node3D,
	swaps: Array[CutsceneMaterialSwap],
	swap_state: Dictionary,
	t: float
) -> void:
	if root == null or swaps.is_empty():
		return
	for i in swaps.size():
		var sw := swaps[i]
		if sw == null or sw.swap_time < 0.0 or sw.node_path.is_empty():
			continue
		var want_after := t >= sw.swap_time
		if swap_state.get(i, null) == want_after:
			continue
		var mi := root.get_node_or_null(sw.node_path) as MeshInstance3D
		if not is_instance_valid(mi):
			continue
		var mat := sw.after_material if want_after else sw.before_material
		if mat != null:
			mi.set_surface_override_material(sw.surface, mat)
		swap_state[i] = want_after
