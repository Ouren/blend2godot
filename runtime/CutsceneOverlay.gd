class_name CutsceneOverlay
extends CanvasLayer

signal cutscene_completed(cutscene_id: String, was_skipped: bool)

const HOLD_SKIP_DURATION := 0.4

@export var skip_actions: PackedStringArray = PackedStringArray(["ui_accept", "ui_cancel"])
@export var blocked_actions: PackedStringArray = PackedStringArray()

@onready var viewport: SubViewport = $SubViewportContainer/SubViewport
@onready var skip_button: Button = $SkipBar/SkipButton
@onready var hold_progress: ProgressBar = $SkipBar/HoldProgress

var _active_cutscene: CutsceneController = null
var _hold_timer: float = 0.0
var _is_holding_skip: bool = false
var _active_id: String = ""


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
	viewport.add_child(ctrl)
	return true


func clear_cutscene() -> void:
	_hold_timer = 0.0
	_is_holding_skip = false
	if hold_progress != null:
		hold_progress.value = 0.0
		hold_progress.visible = false
	if _active_cutscene != null:
		_active_cutscene.cleanup_and_free()
		_active_cutscene = null


func get_controller() -> CutsceneController:
	return _active_cutscene


func _process(delta: float) -> void:
	if _active_cutscene == null:
		return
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


func _on_skip_pressed() -> void:
	if _active_cutscene != null:
		_active_cutscene.skip()


func _on_cutscene_finished(was_skipped: bool) -> void:
	var cid := _active_id if not _active_id.is_empty() else (_active_cutscene.cutscene_id if _active_cutscene != null else "")
	clear_cutscene()
	cutscene_completed.emit(cid, was_skipped)
