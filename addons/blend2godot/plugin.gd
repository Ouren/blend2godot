@tool
extends EditorPlugin

const _DOCK_SCRIPT = preload("res://addons/blend2godot/cutscene_dock.gd")

var _dock: Control = null


func _enter_tree() -> void:
	_dock = _DOCK_SCRIPT.new()
	_dock.name = "Cutscenes"
	if _dock.has_signal("request_scan_and_reload"):
		_dock.connect("request_scan_and_reload", _on_request_scan_and_reload)
	if _dock.has_signal("request_open_scene"):
		_dock.connect("request_open_scene", _on_request_open_scene)
	add_control_to_bottom_panel(_dock, "Cutscenes")


func _exit_tree() -> void:
	if _dock != null:
		if _dock.is_connected("request_scan_and_reload", _on_request_scan_and_reload):
			_dock.disconnect("request_scan_and_reload", _on_request_scan_and_reload)
		if _dock.is_connected("request_open_scene", _on_request_open_scene):
			_dock.disconnect("request_open_scene", _on_request_open_scene)
		remove_control_from_bottom_panel(_dock)
		if _dock.has_method("cleanup"):
			_dock.call("cleanup")
		_dock.queue_free()
		_dock = null


func _on_request_scan_and_reload(scene_path: String) -> void:
	var ei := get_editor_interface()
	if ei == null:
		return
	var rfs := ei.get_resource_filesystem()
	if rfs != null:
		rfs.scan()
	if not scene_path.is_empty():
		var open_scenes := ei.get_open_scenes()
		if scene_path in open_scenes:
			ei.reload_scene_from_path(scene_path)


func _on_request_open_scene(scene_path: String) -> void:
	if scene_path.is_empty() or not ResourceLoader.exists(scene_path):
		return
	var ei := get_editor_interface()
	if ei != null:
		ei.open_scene_from_path(scene_path)
