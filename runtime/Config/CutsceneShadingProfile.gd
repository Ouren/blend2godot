class_name CutsceneShadingProfile
extends Resource

@export var slot_name: String = ""
@export var is_unshaded: bool = false
@export var shadow_mix: float = 0.5
@export var shadow_color: Color = Color(0.001, 0.002, 0.065, 1.0)
@export var shadow_threshold: float = 0.523
@export var rim_color: Color = Color(0.0, 0.0, 0.0, 1.0)
@export var rim_strength: float = 0.0
@export var rim_ior: float = 0.99


static func _color_from_arr(arr: Variant, fallback: Color) -> Color:
	if not (arr is Array) or arr.size() < 3:
		return fallback
	var a := arr as Array
	var alpha := float(a[3]) if a.size() > 3 else 1.0
	return Color(float(a[0]), float(a[1]), float(a[2]), alpha)


static func from_meta(meta: Dictionary, slot: String = "", default_thresh: float = 0.523) -> CutsceneShadingProfile:
	var p := CutsceneShadingProfile.new()
	p.slot_name = slot
	p.is_unshaded = bool(meta.get("is_unshaded", false))
	p.shadow_mix = float(meta.get("shadow_mix", 0.5))
	p.shadow_color = _color_from_arr(meta.get("shadow_color", []), Color(0.001, 0.002, 0.065, 1.0))
	p.shadow_threshold = float(meta.get("shadow_threshold", default_thresh))
	p.rim_color = _color_from_arr(meta.get("rim_color", []), Color(0.0, 0.0, 0.0, 1.0))
	p.rim_strength = float(meta.get("rim_strength", 0.0))
	p.rim_ior = float(meta.get("rim_ior", 0.99))
	return p
