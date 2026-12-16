class_name CutsceneActorConfig
extends Resource

@export var actor_name: String = ""
@export var kind: String = "tato"
@export var initial_form: String = "Base"
@export var variant: String = "Green"
@export var root_scale: Vector3 = Vector3.ONE
@export var unshaded_base_bigarm: bool = false
@export var energy_aura_boost: float = 1.0
@export var cutscene_library: AnimationLibrary = null
@export var shading_profiles: Array[CutsceneShadingProfile] = []
@export var active_windows: PackedFloat32Array = PackedFloat32Array()
@export var used_mesh_names: PackedStringArray = PackedStringArray()


func get_shading_profile(slot: String) -> CutsceneShadingProfile:
	for p in shading_profiles:
		if p != null and p.slot_name == slot:
			return p
	return null
