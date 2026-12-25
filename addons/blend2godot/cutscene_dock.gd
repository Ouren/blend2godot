@tool
extends VBoxContainer

signal request_scan_and_reload(scene_path: String)
signal request_open_scene(scene_path: String)

const MANIFESTS_RES := "res://Tools/CutscenePipeline/manifests.json"
const LOCAL_CFG_RES := "res://Tools/CutscenePipeline/pipeline.local.json"
const CLI_SCRIPT_RES := "res://Tools/CutscenePipeline/blend2godot.py"
const SCENES_DIR_RES := "res://Cutscenes/Scenes"
const POLL_INTERVAL_SEC := 1.0

var _target_select: OptionButton = null
var _auto_reload_chk: CheckBox = null
var _status_label: Label = null
var _log_view: TextEdit = null
var _action_buttons: Array[Button] = []
var _poll_timer: Timer = null

var _entries: Array[Dictionary] = []
var _python_bin: String = "python"
var _staging_root: String = ""
var _last_reload_ts: float = -1.0
var _worker: Thread = null
var _worker_busy: bool = false


func _init() -> void:
	custom_minimum_size = Vector2(0, 210)
	_build_ui()


func _ready() -> void:
	if _poll_timer != null:
		_poll_timer.start()
	refresh_targets()


func _build_ui() -> void:
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	add_child(bar)

	_target_select = OptionButton.new()
	_target_select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_target_select.custom_minimum_size = Vector2(220, 0)
	bar.add_child(_target_select)

	var specs := [
		["Refresh", _on_refresh_pressed],
		["Convert", _on_convert_pressed],
		["Rebuild", _on_rebuild_pressed],
		["Inspect", _on_inspect_pressed],
		["Report", _on_report_pressed],
		["Test", _on_test_pressed],
		["Open Scene", _on_open_scene_pressed],
	]
	for sp in specs:
		var btn := Button.new()
		btn.text = str(sp[0])
		btn.pressed.connect(sp[1])
		bar.add_child(btn)
		if str(sp[0]) != "Refresh" and str(sp[0]) != "Open Scene":
			_action_buttons.append(btn)

	_auto_reload_chk = CheckBox.new()
	_auto_reload_chk.text = "Auto-reload"
	_auto_reload_chk.button_pressed = true
	bar.add_child(_auto_reload_chk)

	_status_label = Label.new()
	_status_label.text = "Idle"
	add_child(_status_label)

	_log_view = TextEdit.new()
	_log_view.editable = false
	_log_view.wrap_mode = TextEdit.LINE_WRAPPING_NONE
	_log_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log_view.custom_minimum_size = Vector2(0, 150)
	add_child(_log_view)

	_poll_timer = Timer.new()
	_poll_timer.wait_time = POLL_INTERVAL_SEC
	_poll_timer.one_shot = false
	_poll_timer.timeout.connect(_poll_live_reload)
	add_child(_poll_timer)


func cleanup() -> void:
	if _poll_timer != null:
		_poll_timer.stop()
	if _worker != null:
		if _worker.is_started():
			_worker.wait_to_finish()
		_worker = null
	_worker_busy = false


func _read_json_file(abs_path: String) -> Variant:
	if abs_path.is_empty() or not FileAccess.file_exists(abs_path):
		return null
	var f := FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		return null
	var raw := f.get_as_text()
	f.close()
	var parsed := JSON.new()
	if parsed.parse(raw) != OK:
		return null
	return parsed.data


func _load_local_settings() -> Dictionary:
	var cfg_abs := ProjectSettings.globalize_path(LOCAL_CFG_RES)
	var data: Variant = _read_json_file(cfg_abs)
	var out: Dictionary = data if data is Dictionary else {}
	var py := str(out.get("python", "")).strip_edges()
	if py.is_empty():
		_python_bin = "python" if OS.get_name() == "Windows" else "python3"
	else:
		_python_bin = py
	var data_dir := str(out.get("data_dir", "")).strip_edges()
	var staging := str(out.get("staging_root", "")).strip_edges()
	if staging.is_empty() and not data_dir.is_empty():
		staging = data_dir.path_join("_staging")
	_staging_root = staging
	return out


func refresh_targets() -> void:
	var local_cfg := _load_local_settings()
	var manifests_abs := ProjectSettings.globalize_path(MANIFESTS_RES)
	var mf_data: Variant = _read_json_file(manifests_abs)
	var manifests: Dictionary = mf_data if mf_data is Dictionary else {}

	_entries.clear()
	_target_select.clear()
	var known_blends: Dictionary = {}

	var cids := manifests.keys()
	cids.sort()
	for cid_v in cids:
		var cid := str(cid_v)
		var mf_v: Variant = manifests[cid_v]
		var mf: Dictionary = mf_v if mf_v is Dictionary else {}
		var blend_name := str(mf.get("blend", ""))
		if not blend_name.is_empty():
			known_blends[blend_name.to_lower()] = true
		var scene_path := "%s/%s.tscn" % [SCENES_DIR_RES, cid]
		_entries.append({
			"label": "%s (registered)" % cid,
			"kind": "registered",
			"target": cid,
			"scene_path": scene_path,
		})
		_target_select.add_item("%s (registered)" % cid)

	var data_dir := str(local_cfg.get("data_dir", "")).strip_edges()
	if not data_dir.is_empty() and DirAccess.dir_exists_absolute(data_dir):
		var da := DirAccess.open(data_dir)
		if da != null:
			da.list_dir_begin()
			var fn := da.get_next()
			var blends: Array[String] = []
			while not fn.is_empty():
				if not da.current_is_dir() and fn.to_lower().ends_with(".blend"):
					if not known_blends.has(fn.to_lower()):
						blends.append(fn)
				fn = da.get_next()
			da.list_dir_end()
			blends.sort()
			for bn in blends:
				var abs_b := data_dir.path_join(bn)
				var stem := bn.get_basename()
				_entries.append({
					"label": "%s (.blend)" % bn,
					"kind": "blend",
					"target": abs_b,
					"scene_path": "%s/%s.tscn" % [SCENES_DIR_RES, stem],
				})
				_target_select.add_item("%s (.blend)" % bn)

	if _entries.is_empty():
		_target_select.add_item("(no cutscenes found)")
		_target_select.disabled = true
	else:
		_target_select.disabled = false
		_target_select.selected = 0


func _selected_entry() -> Dictionary:
	if _entries.is_empty():
		return {}
	var idx := _target_select.selected
	if idx < 0 or idx >= _entries.size():
		return {}
	return _entries[idx]


func _set_busy(busy: bool, status_text: String) -> void:
	_worker_busy = busy
	_status_label.text = status_text
	for b in _action_buttons:
		b.disabled = busy


func _append_log(line: String) -> void:
	if _log_view == null:
		return
	if not _log_view.text.is_empty() and not _log_view.text.ends_with("\n"):
		_log_view.text += "\n"
	_log_view.text += line
	_log_view.scroll_vertical = _log_view.get_line_count()


func _run_cli_async(cli_args: PackedStringArray, reload_scene_path: String = "") -> void:
	if _worker_busy:
		_append_log("[busy] A command is already running.")
		return
	var cli_abs := ProjectSettings.globalize_path(CLI_SCRIPT_RES)
	if not FileAccess.file_exists(cli_abs):
		_append_log("[error] Pipeline CLI not found: %s" % cli_abs)
		return
	var full_args := PackedStringArray([cli_abs])
	for a in cli_args:
		full_args.append(a)
	var cmd_line := "%s %s" % [_python_bin, " ".join(full_args)]
	_append_log("> " + cmd_line)
	_set_busy(true, "Running: " + " ".join(cli_args))

	if _worker != null and _worker.is_started():
		_worker.wait_to_finish()
	_worker = Thread.new()
	_worker.start(_thread_exec.bind(_python_bin, full_args, reload_scene_path))


func _thread_exec(py_bin: String, args: PackedStringArray, reload_scene_path: String) -> void:
	var output: Array = []
	var exit_code := OS.execute(py_bin, args, output, true)
	var combined := "\n".join(output)
	call_deferred("_on_cli_finished", exit_code, combined, reload_scene_path)


func _on_cli_finished(exit_code: int, output_text: String, reload_scene_path: String) -> void:
	if _worker != null and _worker.is_started():
		_worker.wait_to_finish()
	_worker = null
	if not output_text.strip_edges().is_empty():
		_append_log(output_text.strip_edges())
	var status := "OK (exit 0)" if exit_code == 0 else "Failed (exit %d)" % exit_code
	_set_busy(false, status)
	if exit_code == 0:
		refresh_targets()
		if not reload_scene_path.is_empty():
			request_scan_and_reload.emit(reload_scene_path)


func _poll_live_reload() -> void:
	if _auto_reload_chk == null or not _auto_reload_chk.button_pressed:
		return
	if _staging_root.is_empty():
		return
	var marker_path := _staging_root.path_join("_live_reload.json")
	var data: Variant = _read_json_file(marker_path)
	if not (data is Dictionary):
		return
	var d := data as Dictionary
	var ts := float(d.get("timestamp", 0.0))
	if _last_reload_ts < 0.0:
		_last_reload_ts = ts
		return
	if ts > _last_reload_ts:
		_last_reload_ts = ts
		var cid := str(d.get("cutscene_id", ""))
		var sp := str(d.get("scene_path", "%s/%s.tscn" % [SCENES_DIR_RES, cid] if not cid.is_empty() else ""))
		_append_log("[live-reload] %s updated" % (cid if not cid.is_empty() else sp))
		request_scan_and_reload.emit(sp)


func _on_refresh_pressed() -> void:
	refresh_targets()
	_status_label.text = "Refreshed (%d targets)" % _entries.size()


func _on_convert_pressed() -> void:
	var ent := _selected_entry()
	if ent.is_empty():
		return
	_run_cli_async(PackedStringArray(["convert", str(ent["target"])]), str(ent["scene_path"]))


func _on_rebuild_pressed() -> void:
	var ent := _selected_entry()
	if ent.is_empty():
		return
	_run_cli_async(PackedStringArray(["convert", str(ent["target"]), "--force"]), str(ent["scene_path"]))


func _on_inspect_pressed() -> void:
	var ent := _selected_entry()
	if ent.is_empty():
		return
	_run_cli_async(PackedStringArray(["inspect", str(ent["target"])]))


func _on_report_pressed() -> void:
	var ent := _selected_entry()
	if ent.is_empty():
		return
	if str(ent["kind"]) != "registered":
		_append_log("[info] Convert the .blend file first to generate a report.")
		return
	_run_cli_async(PackedStringArray(["report", str(ent["target"]), "--open"]))


func _on_test_pressed() -> void:
	_run_cli_async(PackedStringArray(["test"]))


func _on_open_scene_pressed() -> void:
	var ent := _selected_entry()
	if ent.is_empty():
		return
	var sp := str(ent["scene_path"])
	if ResourceLoader.exists(sp):
		request_open_scene.emit(sp)
	else:
		_append_log("[info] Scene not built yet: %s" % sp)
