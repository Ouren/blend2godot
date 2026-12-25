class_name CutsceneOverlay
extends CanvasLayer

signal cutscene_completed(cutscene_id: String, was_skipped: bool)
signal cutscene_event(event_name: String, payload: Dictionary)

const HOLD_SKIP_DURATION := 0.4

@export var skip_actions: PackedStringArray = PackedStringArray(["ui_accept", "ui_cancel"])
@export var blocked_actions: PackedStringArray = PackedStringArray()
@export_range(0.0, 0.25, 0.01) var letterbox_height: float = 0.0

@onready var viewport: SubViewport = $SubViewportContainer/SubViewport
@onready var skip_button: Button = $SkipBar/SkipButton
@onready var hold_progress: ProgressBar = $SkipBar/HoldProgress
@onready var subtitle_panel: Control = get_node_or_null("SubtitlePanel") as Control
@onready var subtitle_label: Label = get_node_or_null("SubtitlePanel/SubtitleLabel") as Label
@onready var letterbox_top: ColorRect = get_node_or_null("LetterboxTop") as ColorRect
@onready var letterbox_bottom: ColorRect = get_node_or_null("LetterboxBottom") as ColorRect

var _active_cutscene: CutsceneController = null
var _hold_timer: float = 0.0
var _is_holding_skip: bool = false
var _active_id: String = ""
var _subtitle_timer: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 90
	var svc := viewport.get_parent() as SubViewportContainer
	if svc == null or not svc.stretch:
		viewport.size = Vector2i(1280, 720) if OS.has_feature("web") else Vector2i(1920, 1080)
	viewport.msaa_3d = Viewport.MSAA_DISABLED
	viewport.own_world_3d = true
	if hold_progress != null:
		hold_progress.max_value = HOLD_SKIP_DURATION
		hold_progress.value = 0.0
		hold_progress.visible = false
	if skip_button != null:
		skip_button.pressed.connect(_on_skip_pressed)
	set_letterbox(letterbox_height)


func play_cutscene(scene_path: String, cutscene_id: String = "") -> bool:
	clear_cutscene()
	_active_id = cutscene_id
	if scene_path.is_empty() or not ResourceLoader.exists(scene_path):
		push_error("CutsceneOverlay: Failed to find scene at %s" % scene_path)
		return false
	var packed := load(scene_path) as PackedScene
	if packed == null:
		push_error("CutsceneOverlay: Failed to load scene at %s" % scene_path)
		return false
	var inst := packed.instantiate()
	var ctrl := inst as CutsceneController
	if ctrl == null:
		push_error("CutsceneOverlay: Root is not CutsceneController in %s" % scene_path)
		inst.queue_free()
		return false
	_active_cutscene = ctrl
	ctrl.cutscene_finished.connect(_on_cutscene_finished)
	ctrl.cutscene_event.connect(_on_cutscene_event)
	ctrl.subtitle_changed.connect(_on_subtitle_changed)
	viewport.add_child(ctrl)
	return true


func clear_cutscene() -> void:
	_hold_timer = 0.0
	_is_holding_skip = false
	_subtitle_timer = 0.0
	if subtitle_panel != null:
		subtitle_panel.visible = false
	if subtitle_label != null:
		subtitle_label.text = ""
	if hold_progress != null:
		hold_progress.value = 0.0
		hold_progress.visible = false
	if _active_cutscene != null:
		_active_cutscene.cleanup_and_free()
		_active_cutscene = null


func get_controller() -> CutsceneController:
	return _active_cutscene


func set_letterbox(ratio: float) -> void:
	var r := clampf(ratio, 0.0, 0.25)
	letterbox_height = r
	var show_bars := r > 0.001
	if letterbox_top != null:
		letterbox_top.visible = show_bars
		letterbox_top.anchor_top = 0.0
		letterbox_top.anchor_bottom = r
		letterbox_top.offset_top = 0.0
		letterbox_top.offset_bottom = 0.0
	if letterbox_bottom != null:
		letterbox_bottom.visible = show_bars
		letterbox_bottom.anchor_top = 1.0 - r
		letterbox_bottom.anchor_bottom = 1.0
		letterbox_bottom.offset_top = 0.0
		letterbox_bottom.offset_bottom = 0.0


func _process(delta: float) -> void:
	if _active_cutscene == null:
		return
	if _subtitle_timer > 0.0:
		_subtitle_timer = maxf(0.0, _subtitle_timer - minf(delta, 0.05))
		if _subtitle_timer <= 0.0 and subtitle_panel != null:
			subtitle_panel.visible = false
	if _is_holding_skip:
		_hold_timer += minf(delta, 0.05)
		if hold_progress != null:
			hold_progress.visible = true
			hold_progress.value = _hold_timer
		if _hold_timer >= HOLD_SKIP_DURATION:
			_is_holding_skip = false
			_active_cutscene.skip()
	else:
		if _hold_timer > 0.0:
			_hold_timer = maxf(0.0, _hold_timer - delta * 2.0)
			if hold_progress != null:
				hold_progress.value = _hold_timer
				hold_progress.visible = _hold_timer > 0.01


func _input(event: InputEvent) -> void:
	if _active_cutscene == null or not visible:
		return
	for skip_act in skip_actions:
		var sa := StringName(skip_act)
		if not InputMap.has_action(sa):
			continue
		if event.is_action_pressed(sa, true):
			_is_holding_skip = true
			get_viewport().set_input_as_handled()
			return
		if event.is_action_released(sa):
			_is_holding_skip = false
			get_viewport().set_input_as_handled()
			return
	for blocked in blocked_actions:
		var ba := StringName(blocked)
		if InputMap.has_action(ba) and event.is_action(ba):
			get_viewport().set_input_as_handled()
			return


func _on_cutscene_event(event_name: String, payload: Dictionary) -> void:
	cutscene_event.emit(event_name, payload)


func _on_subtitle_changed(speaker: String, text: String, dur: float) -> void:
	if text.is_empty():
		_subtitle_timer = 0.0
		if subtitle_panel != null:
			subtitle_panel.visible = false
		return
	var line := ("%s: %s" % [speaker, text]) if not speaker.is_empty() else text
	if subtitle_label != null:
		subtitle_label.text = line
	if subtitle_panel != null:
		subtitle_panel.visible = true
	_subtitle_timer = maxf(dur, 0.1)


func _on_skip_pressed() -> void:
	if _active_cutscene != null:
		_active_cutscene.skip()


func _on_cutscene_finished(was_skipped: bool) -> void:
	var cid := _active_id if not _active_id.is_empty() else (_active_cutscene.cutscene_id if _active_cutscene != null else "")
	clear_cutscene()
	cutscene_completed.emit(cid, was_skipped)
