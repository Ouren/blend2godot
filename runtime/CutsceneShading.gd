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
const SSJ_RIM_COLOR := Color(0.869, 0.636, 0.203, 1.0)
const HYPER_RIM_COLOR := Color(0.067, 0.535, 1.0, 1.0)

const _TATO_BODY_TEXTURES := {
	"Base": "res://Assets/Models/Player/Tato/Textures/TEX_Tato_Body.png",
	"Wounded": "res://Cutscenes/Textures/TEX_Tato_Body_Wounded.png",
	"Hyper": "res://Cutscenes/Textures/TEX_Tato_Body_Wounded.png",
	"SSJ1": "res://Assets/Models/Player/Tato/Textures/TEX_Tato_Body_SSJ1.png",
	"SSJ2": "res://Assets/Models/Player/Tato/Textures/TEX_Tato_Body_SSJ2.png",
	"SSJ3": "res://Assets/Models/Player/Tato/Textures/TEX_Tato_Body_SSJ3.png",
}

const _TATO_FACE_TEXTURES := {
	"Base": "res://Assets/Models/Player/Tato/Textures/TEX_Tato_Face.png",
	"Wounded": "res://Cutscenes/Textures/TEX_Tato_Face_Wounded.png",
	"Hyper": "res://Cutscenes/Textures/TEX_Tato_Face_Hyper.png",
}

const _ENEMY_CATALOG := {
	"grassman": {
		"default_variant": "Green",
		"variants": {
			"Green": "res://Assets/Models/Enemies/Textures/TEX_GrassMan_Green.png",
			"Orange": "res://Assets/Models/Enemies/Textures/TEX_GrassMan_Orange.png",
			"Yellow": "res://Assets/Models/Enemies/Textures/TEX_GrassMan_Yellow.png",
			"Dark": "res://Assets/Models/Enemies/Textures/TEX_GrassMan_Dark.png",
		},
	},
	"gummie": {
		"default_variant": "Pink",
		"variants": {
			"Pink": "res://Assets/Models/Enemies/Textures/TEX_Gummie_Pink.png",
			"Red": "res://Assets/Models/Enemies/Textures/TEX_Gummie_Red.png",
			"Purple": "res://Assets/Models/Enemies/Textures/TEX_Gummie_Purple.png",
			"Black": "res://Assets/Models/Enemies/Textures/TEX_Gummie_Black.png",
		},
	},
	"parasite": {
		"default_variant": "Blue",
		"variants": {
			"Blue": "res://Assets/Models/Enemies/Textures/TEX_Parasite_Blue.png",
			"Cyan": "res://Assets/Models/Enemies/Textures/TEX_Parasite_Cyan.png",
			"Grey": "res://Assets/Models/Enemies/Textures/TEX_Parasite_Grey.png",
			"Purple": "res://Assets/Models/Enemies/Textures/TEX_Parasite_Purple.png",
		},
	},
}


static func resolve_rim_curve(rim_strength: float, rim_ior: float) -> Dictionary:
	var rim_pow := 4.2 if rim_ior <= 0.95 else (6.0 if rim_ior <= 0.985 else 7.5)
	var rim_thr := 0.62 if rim_ior <= 0.95 else 0.78
	var rim_str_eff := rim_strength * (1.0 if rim_ior <= 0.95 else 0.45)
	return {
		"power": rim_pow,
		"threshold": rim_thr,
		"strength": rim_str_eff,
	}


static func get_tato_body_texture(form: String) -> String:
	return str(_TATO_BODY_TEXTURES.get(form, _TATO_BODY_TEXTURES["Base"]))


static func get_tato_face_texture(form: String) -> String:
	return str(_TATO_FACE_TEXTURES.get(form, _TATO_FACE_TEXTURES["Base"]))


static func get_enemy_texture_path(kind: String, variant: String) -> String:
	var k := kind.to_lower()
	if not _ENEMY_CATALOG.has(k):
		return str(_ENEMY_CATALOG["grassman"]["variants"]["Green"])
	var entry: Dictionary = _ENEMY_CATALOG[k]
	var vars: Dictionary = entry["variants"]
	var def_var := str(entry["default_variant"])
	return str(vars.get(variant, vars[def_var]))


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
	sm.set_shader_parameter(&"shadow_color", sh_col)
	sm.set_shader_parameter(&"shadow_mix", sh_mix)
	sm.set_shader_parameter(&"shadow_threshold", sh_thr)
	sm.set_shader_parameter(&"shadow_smoothness", 0.015)
	sm.set_shader_parameter(&"unshaded_mix", unsh)
	sm.set_shader_parameter(&"rim_strength", float(curve["strength"]))
	sm.set_shader_parameter(&"rim_color", rim_col)
	sm.set_shader_parameter(&"rim_power", float(curve["power"]))
	sm.set_shader_parameter(&"rim_threshold", float(curve["threshold"]))
	return sm


static func _default_hyper_body_profile() -> CutsceneShadingProfile:
	var p := CutsceneShadingProfile.new()
	p.slot_name = "Hyper"
	p.shadow_mix = 0.858
	p.shadow_color = Color(0.0, 0.001, 0.009, 1.0)
	p.shadow_threshold = 0.523
	p.rim_color = HYPER_RIM_COLOR
	p.rim_strength = 1.0
	p.rim_ior = 0.94
	return p


static func _default_hyper_face_profile() -> CutsceneShadingProfile:
	var p := CutsceneShadingProfile.new()
	p.slot_name = "HyperFace"
	p.shadow_mix = 0.717
	p.shadow_color = Color(0.001, 0.002, 0.046, 1.0)
	p.shadow_threshold = 0.418
	p.rim_strength = 0.0
	return p


static func _default_face_profile() -> CutsceneShadingProfile:
	var p := CutsceneShadingProfile.new()
	p.slot_name = "Face"
	p.shadow_threshold = 0.418
	p.rim_strength = 0.0
	return p


static func _make_tato_body_mat(form: String, cfg: CutsceneActorConfig, toon_shader: Shader) -> ShaderMaterial:
	var slot := "Base" if form in ["Base", "Wounded"] else form
	var profile := cfg.get_shading_profile(slot)
	if profile == null and form == "Hyper":
		profile = _default_hyper_body_profile()
	var def_rim := HYPER_RIM_COLOR if form == "Hyper" else (SSJ_RIM_COLOR if slot != "Base" else DEFAULT_RIM_COLOR)
	var mat := make_toon_material(get_tato_body_texture(form), profile, def_rim, false, toon_shader)
	mat.set_shader_parameter(&"unshaded_iris_mode", 1.0)
	if form == "Hyper":
		mat.set_shader_parameter(&"hyper_iris_mode", 1.0)
	elif form == "SSJ3":
		mat.set_shader_parameter(&"shadow_mix", minf(profile.shadow_mix if profile != null else 0.5, 0.34))
	return mat


static func _make_tato_face_mat(form: String, cfg: CutsceneActorConfig, toon_shader: Shader) -> ShaderMaterial:
	var slot := "HyperFace" if form == "Hyper" else "Face"
	var profile := cfg.get_shading_profile(slot)
	if profile == null:
		profile = _default_hyper_face_profile() if form == "Hyper" else _default_face_profile()
	var mat := make_toon_material(get_tato_face_texture(form), profile, DEFAULT_RIM_COLOR, false, toon_shader)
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
	var toon := toon_shader if toon_shader != null else (load(TOON_SHADER_PATH) as Shader)
	var vfx := vfx_shader if vfx_shader != null else (load(VFX_SHADER_PATH) as Shader)

	if cfg.kind != "tato":
		var tex_path := get_enemy_texture_path(cfg.kind, cfg.variant)
		var profile := cfg.get_shading_profile("Base")
		var mat := make_toon_material(tex_path, profile, DEFAULT_RIM_COLOR, false, toon)
		for ch in skel.get_children():
			if ch is MeshInstance3D:
				var mi := ch as MeshInstance3D
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.extra_cull_margin = 8.0
				mi.set_surface_override_material(0, mat)
		return

	var base_form := "Wounded" if cfg.initial_form == "Wounded" else ("Hyper" if cfg.initial_form == "Hyper" else "Base")
	var face_mat := _make_tato_face_mat(base_form, cfg, toon)
	var body_mats := {
		"Base": _make_tato_body_mat(base_form, cfg, toon),
		"SSJ1": _make_tato_body_mat("SSJ1", cfg, toon),
		"SSJ2": _make_tato_body_mat("SSJ2", cfg, toon),
		"SSJ3": _make_tato_body_mat("SSJ3", cfg, toon),
	}
	var bigarm_unshaded := make_toon_material(
		get_tato_body_texture(base_form),
		cfg.get_shading_profile("Base"),
		Color.BLACK,
		true,
		toon
	)

	var active_form := "Base" if cfg.initial_form in ["Base", "Wounded", "Hyper"] else cfg.initial_form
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
		var form := "Base"
		if "_SSJ1" in mi.name:
			form = "SSJ1"
		elif "_SSJ2" in mi.name:
			form = "SSJ2"
		elif "_SSJ3" in mi.name:
			form = "SSJ3"

		if ("BackEnergy" in mi.name or "BigArm" in mi.name) and form != "Base" and vfx != null:
			var aura := ShaderMaterial.new()
			aura.shader = vfx
			aura.set_shader_parameter(&"use_base_tex", 1.0)
			aura.set_shader_parameter(&"base_tex", load(get_tato_body_texture(form)))
			aura.set_shader_parameter(&"color_a", Color(1.0, 0.92, 0.46, 1.0))
			aura.set_shader_parameter(&"color_b", Color(1.0, 0.97, 0.74, 1.0))
			aura.set_shader_parameter(&"front_only", 1.0)
			aura.set_shader_parameter(&"fresnel_to_emission", 1.0)
			aura.set_shader_parameter(&"fresnel_power", 2.0)
			aura.set_shader_parameter(&"fresnel_strength", 0.25)
			var ab_boost := maxf(cfg.energy_aura_boost, 0.1)
			aura.set_shader_parameter(&"emission_boost", 1.08 * ab_boost)
			var base_opac := 0.72 if ("BigArm" in mi.name) else 0.66
			aura.set_shader_parameter(&"opacity", clampf(base_opac * clampf(ab_boost, 1.0, 1.25), 0.0, 0.95))
			aura.set_shader_parameter(&"additive_mix", 0.0)
			mi.set_surface_override_material(0, aura)
		elif cfg.unshaded_base_bigarm and mi.name == "Tato_BigArm_MESH":
			mi.set_surface_override_material(0, bigarm_unshaded)
		else:
			mi.set_surface_override_material(0, body_mats[form])
			if mi.mesh != null and mi.mesh.get_surface_count() > 1:
				mi.set_surface_override_material(1, face_mat)

		mi.visible = (form == active_form) and (("Body_MESH" in mi.name) or ("Hair_MESH" in mi.name))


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
