extends Control

const _CATALOG_SCRIPT = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")

@onready var list_box: VBoxContainer = $Sidebar/Margin/VBox/CutsceneList
@onready var overlay_toggle: CheckButton = $Sidebar/Margin/VBox/OverlayToggle
@onready var play_pause_btn: Button = $Sidebar/Margin/VBox/Controls/PlayPauseBtn
@onready var restart_btn: Button = $Sidebar/Margin/VBox/Controls/RestartBtn
@onready var stop_btn: Button = $Sidebar/Margin/VBox/Controls/StopBtn
@onready var scrub_slider: HSlider = $Sidebar/Margin/VBox/ScrubSlider
@onready var stats_label: Label = $Sidebar/Margin/VBox/StatsLabel
@onready var stage_holder: Node3D = $StandaloneStage
@onready var overlay: CutsceneOverlay = $CutsceneOverlay

var _active_ctrl: CutsceneController = null
var _active_name: String = ""
var _scrubbing: bool = false
var _entries: Array[Dictionary] = []
var _last_event_text: String = ""


func _ready() -> void:
	overlay.visible = false
	overlay.cutscene_completed.connect(_on_overlay_completed)
	play_pause_btn.pressed.connect(toggle_play_pause)
	restart_btn.pressed.connect(restart_active)
	stop_btn.pressed.connect(stop_current)
	scrub_slider.drag_started.connect(func() -> void: _scrubbing = true)
	scrub_slider.drag_ended.connect(_on_scrub_ended)
	scrub_slider.value_changed.connect(_on_scrub_changed)

	_entries = CutsceneCatalog.get_entries()
	for entry in _entries:
		var btn := Button.new()
		var label_name := str(entry["label"])
		var scene_path := str(entry["scene_path"])
		btn.text = label_name
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.pressed.connect(_launch_cutscene_entry.bind(label_name, scene_path))
		list_box.add_child(btn)


func launch_cutscene(id_or_label: String) -> bool:
	for entry in _entries:
		if str(entry["id"]) == id_or_label or str(entry["label"]) == id_or_label:
			return _launch_cutscene_entry(str(entry["label"]), str(entry["scene_path"]))
	stats_label.text = "Unknown cutscene: %s" % id_or_label
	return false


func _launch_cutscene_entry(label_name: String, path: String) -> bool:
	stop_current()
	var vp := get_viewport()
	if vp != null:
		vp.gui_release_focus()
	if not ResourceLoader.exists(path):
		stats_label.text = "Not yet built: %s" % path
		return false
	_active_name = label_name

	if overlay_toggle.button_pressed:
		overlay.visible = true
		if overlay.play_cutscene(path, label_name):
			_active_ctrl = overlay.get_controller()
			_setup_slider(_active_ctrl)
			return true
		return false

	var packed := load(path) as PackedScene
	if packed == null:
		stats_label.text = "Failed to load: %s" % path
		return false
	var inst := packed.instantiate() as CutsceneController
	if inst == null:
		stats_label.text = "Invalid root script in %s" % path
		return false
	_active_ctrl = inst
	inst.cutscene_finished.connect(_on_standalone_finished)
	stage_holder.add_child(inst)
	_setup_slider(inst)
	return true


func _setup_slider(ctrl: CutsceneController) -> void:
	if ctrl == null:
		return
	_last_event_text = ""
	if not ctrl.cutscene_event.is_connected(_on_cutscene_event):
		ctrl.cutscene_event.connect(_on_cutscene_event)
	scrub_slider.max_value = maxf(ctrl.get_duration(), 0.1)
	scrub_slider.value = 0.0
	play_pause_btn.text = "Pause"


func _on_cutscene_event(event_name: String, _payload: Dictionary) -> void:
	_last_event_text = event_name


func stop_current() -> void:
	overlay.clear_cutscene()
	overlay.visible = false
	for ch in stage_holder.get_children():
		if ch is CutsceneController:
			(ch as CutsceneController).cleanup_and_free()
		else:
			ch.queue_free()
	_active_ctrl = null
	_active_name = ""
	_last_event_text = ""


func toggle_play_pause() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.gui_release_focus()
	if _active_ctrl == null:
		return
	var playing := _active_ctrl.toggle_play_pause()
	play_pause_btn.text = "Pause" if playing else "Resume"


func restart_active() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.gui_release_focus()
	if _active_ctrl == null:
		return
	_last_event_text = ""
	_active_ctrl.restart()
	play_pause_btn.text = "Pause"


func scrub_to(target_time: float) -> void:
	if _active_ctrl == null:
		return
	_active_ctrl.seek_deterministic(target_time)
	scrub_slider.set_value_no_signal(_active_ctrl.get_current_time())
	play_pause_btn.text = "Resume"


func step_timeline(delta_sec: float) -> void:
	if _active_ctrl == null:
		return
	var target := clampf(_active_ctrl.get_current_time() + delta_sec, 0.0, _active_ctrl.get_duration())
	scrub_to(target)


func get_active_controller() -> CutsceneController:
	return _active_ctrl


func get_play_pause_label() -> String:
	return play_pause_btn.text


func get_cutscene_button_count() -> int:
	return list_box.get_child_count()


func set_overlay_mode(enabled: bool) -> void:
	overlay_toggle.button_pressed = enabled


func _on_scrub_changed(val: float) -> void:
	if _scrubbing and _active_ctrl != null:
		_active_ctrl.seek_deterministic(val)


func _on_scrub_ended(_changed: bool) -> void:
	_scrubbing = false
	if _active_ctrl != null:
		play_pause_btn.text = "Resume"


func _unhandled_input(event: InputEvent) -> void:
	if overlay.visible:
		return
	if not (event is InputEventKey):
		return
	var kev := event as InputEventKey
	if not kev.pressed or kev.echo:
		return
	match kev.keycode:
		KEY_SPACE:
			toggle_play_pause()
			get_viewport().set_input_as_handled()
		KEY_R:
			restart_active()
			get_viewport().set_input_as_handled()
		KEY_LEFT:
			step_timeline(-0.5 if kev.shift_pressed else (-1.0 / 60.0))
			get_viewport().set_input_as_handled()
		KEY_RIGHT:
			step_timeline(0.5 if kev.shift_pressed else (1.0 / 60.0))
			get_viewport().set_input_as_handled()
		KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
			var idx := int(kev.keycode - KEY_1)
			if idx >= 0 and idx < _entries.size():
				var entry := _entries[idx]
				_launch_cutscene_entry(str(entry["label"]), str(entry["scene_path"]))
				get_viewport().set_input_as_handled()


func _on_standalone_finished(_skipped: bool) -> void:
	play_pause_btn.text = "Replay"


func _on_overlay_completed(_id: String, _skipped: bool) -> void:
	overlay.visible = false
	_active_ctrl = null


func _process(_delta: float) -> void:
	var fps := Engine.get_frames_per_second()
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	if _active_ctrl != null:
		var st := _active_ctrl.get_playback_state()
		var ct := float(st["current_time"])
		if not _scrubbing:
			scrub_slider.set_value_no_signal(ct)
		var cam_name := str(st["active_camera"])
		if cam_name.is_empty():
			cam_name = "None"
		var ev_suffix := ("\nEvent: %s" % _last_event_text) if not _last_event_text.is_empty() else ""
		stats_label.text = "%s\n%.2fs / %.2fs (f%d)\nCam: %s\n%d FPS | %d draws%s" % [
			_active_name,
			ct,
			float(st["duration"]),
			int(st["frame_index"]),
			cam_name,
			fps,
			draws,
			ev_suffix,
		]
	else:
		stats_label.text = "Idle\n%d FPS | %d draws" % [fps, draws]
