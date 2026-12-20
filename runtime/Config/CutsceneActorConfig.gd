class_name CutsceneActorConfig
extends Resource

@export var actor_name: String = ""
@export var kind: String = "hero"
@export var rig_role: String = "hero"
@export var shading_mode: String = "pbr"
@export var initial_form: String = "Base"
@export var variant: String = ""
@export var texture_path: String = ""
@export var root_scale: Vector3 = Vector3.ONE
@export var energy_aura_boost: float = 1.0
@export var cutscene_library: AnimationLibrary = null
@export var shading_profiles: Array[CutsceneShadingProfile] = []
@export var active_windows: PackedFloat32Array = PackedFloat32Array()
@export var used_mesh_names: PackedStringArray = PackedStringArray()

@export var body_textures: Dictionary = {}
@export var face_textures: Dictionary = {}
@export var form_rim_colors: Dictionary = {}
@export var form_mesh_suffixes: Dictionary = {}
@export var form_max_shadow_mix: Dictionary = {}
@export var base_alias_forms: PackedStringArray = PackedStringArray(["Base"])
@export var visible_mesh_keywords: PackedStringArray = PackedStringArray()
@export var energy_mesh_keywords: PackedStringArray = PackedStringArray()
@export var unshaded_override_mesh: String = ""
@export var unshaded_iris: bool = false
@export var iris_recolor_forms: PackedStringArray = PackedStringArray()
@export var iris_uv_rect: Vector4 = Vector4(0.27, 0.50, 0.35, 0.58)
@export var sclera_uv_rect: Vector4 = Vector4(0.875, 0.558, 0.920, 0.608)
@export var iris_recolor_rgb: Color = Color(0.10, 0.85, 1.0, 1.0)


func get_shading_profile(slot: String) -> CutsceneShadingProfile:
	for p in shading_profiles:
		if p != null and p.slot_name == slot:
			return p
	return null
