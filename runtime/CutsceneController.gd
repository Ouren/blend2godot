class_name CutsceneController
extends Node3D

signal cutscene_finished(was_skipped: bool)
signal time_updated(current_time: float, duration: float)
signal cutscene_event(event_name: String, payload: Dictionary)
signal subtitle_changed(speaker: String, text: String, duration: float)

const _CATALOG_SCRIPT = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const _SHADING_SCRIPT = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const _BONE_RIG_SCRIPT = preload("res://Cutscenes/Runtime/CutsceneBoneRig.gd")
const _CONFIG_SCRIPT = preload("res://Cutscenes/Runtime/Config/CutsceneConfig.gd")
const TARGET_FPS: float = 60.0

@export var cutscene_id: String = ""
@export var duration: float = 10.0
@export var animation_name: StringName = &"cutscene"
@export var autostart: bool = true
@export var qa_mode: bool = false
@export var camera_shake_enabled: bool = true
@export var camera_shake_max_offset: float = 0.35
@export var translate_subtitles: bool = false
@export var config: CutsceneConfig = null

@onready var anim_player: AnimationPlayer = get_node_or_null("AnimationPlayer") as AnimationPlayer
@onready var cam_anim_player: AnimationPlayer = get_node_or_null("Cameras/CameraAnimPlayer") as AnimationPlayer
@onready var prewarm_rig: Node3D = get_node_or_null("ShaderPrewarmRig") as Node3D
@onready var fade_rect: ColorRect = get_node_or_null("FadeLayer/FadeRect") as ColorRect
@onready var rain_volume: Node3D = get_node_or_null("VFX/RainVolume") as Node3D

var _current_time: float = 0.0
var _is_playing: bool = false
var _is_paused: bool = false
var _focus_paused: bool = false
var _finished_emitted: bool = false
var _prewarming: bool = false
var _prewarm_frames_left: int = 0
var _prewarm_prev_fade: Color = Color(0.0, 0.0, 0.0, 0.0)
var _vfx_materials: Array[ShaderMaterial] = []
var _audio_players: Array[AudioStreamPlayer] = []
var _triggered_cues: Dictionary = {}
var _stopped_cues: Dictionary = {}
var _fired_events: Dictionary = {}
var _active_subtitle_idx: int = -1
var _last_shaken_camera: Camera3D = null
var _actor_anim_players: Dictionary = {}
var _actor_nodes: Dictionary = {}
var _actor_cfg_by_name: Dictionary = {}
var _material_swap_state: Dictionary = {}
var _bone_rig: CutsceneBoneRig = CutsceneBoneRig.new()
var _ct_mmis: Array[MultiMeshInstance3D] = []
var _ct_times: Array = []
var _ct_bufs: Array = []
var _ct_last_idx: PackedInt32Array = PackedInt32Array()


func _ready() -> void:
	_apply_actor_configs()
	_apply_prop_material_overrides()
	_setup_actor_anim_players()
	_setup_crowd_tracks()
	if config != null:
		_bone_rig.bind(self, config.bone_attachments)
	_collect_vfx_materials(self)
	_collect_config_vfx_materials()
	_collect_audio_players(self)

	if anim_player != null:
		anim_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		if anim_player.has_animation(animation_name):
			anim_player.play(animation_name)
			anim_player.seek(0.0, true)
	if cam_anim_player != null:
		cam_anim_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		if cam_anim_player.has_animation(&"camera"):
			cam_anim_player.play(&"camera")
			cam_anim_player.seek(0.0, true)

	_apply_frame(0.0)

	if qa_mode:
		if prewarm_rig != null:
			prewarm_rig.visible = false
		_is_playing = false
		return

	if autostart:
		start_playback()


func _exit_tree() -> void:
	_reset_camera_shake()
	_cancel_prewarm(false)
	_is_playing = false
	_stop_all_audio()


func _notification(what: int) -> void:
	if qa_mode:
		return
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_focus_paused = true
		_set_audio_paused(true)
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN or what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
		_focus_paused = false
		if not _is_paused:
			_set_audio_paused(false)


func start_playback() -> void:
	_cancel_prewarm(true)
	_finished_emitted = false
	_focus_paused = false
	_current_time = 0.0
	_triggered_cues.clear()
	_stopped_cues.clear()
	_fired_events.clear()
	_active_subtitle_idx = -1
	_stop_all_audio()

	if prewarm_rig != null:
		_begin_prewarm()
	else:
		_begin_timeline()


func resume_playback() -> void:
	if _current_time >= duration - 0.01:
		restart()
		return
	_cancel_prewarm(true)
	_finished_emitted = false
	_focus_paused = false
	_is_playing = true
	set_paused(false)
	_apply_frame(_current_time)
	_process_audio_cues(_current_time)
	_process_events(_current_time)


func set_paused(paused: bool) -> void:
	_is_paused = paused
	if not paused:
		_focus_paused = false
	_set_audio_paused(paused or _focus_paused)


func toggle_play_pause() -> bool:
	if not _is_playing and not _prewarming:
		resume_playback()
		return true
	var next_paused := not _is_paused
	set_paused(next_paused)
	return not next_paused


func restart() -> void:
	start_playback()


func skip() -> void:
	_cancel_prewarm(true)
	_is_playing = false
	_stop_all_audio()
	_emit_finished(true)


func seek_deterministic(target_time: float) -> void:
	_cancel_prewarm(false)
	_is_playing = false
	_stop_all_audio()
	_current_time = clampf(target_time, 0.0, duration)
	if prewarm_rig != null:
		prewarm_rig.visible = false
	_sync_fired_events_for_seek(_current_time)
	_apply_frame(_current_time)


func step_playback(delta: float) -> void:
	if _prewarming:
		if _prewarm_frames_left > 0:
			_prewarm_frames_left -= 1
			return
		_finish_prewarm()
		return
	if not _is_playing or _is_paused:
		return

	_current_time += minf(delta, 0.05)
	if _current_time >= duration:
		_current_time = duration
		_apply_frame(_current_time)
		_process_events(_current_time)
		_is_playing = false
		_stop_all_audio()
		time_updated.emit(_current_time, duration)
		_emit_finished(false)
		return

	_apply_frame(_current_time)
	_process_audio_cues(_current_time)
	_process_events(_current_time)
	time_updated.emit(_current_time, duration)


func _process(delta: float) -> void:
	if _focus_paused:
		return
	step_playback(delta)


func get_current_time() -> float:
	return _current_time


func get_duration() -> float:
	return duration


func is_actively_playing() -> bool:
	return _is_playing


func is_playback_paused() -> bool:
	return _is_paused


func is_prewarming() -> bool:
	return _prewarming


func get_configured_material_swap_count(tag: String = "") -> int:
	if config == null:
		return 0
	if tag.is_empty():
		return config.material_swaps.size()
	var cnt := 0
	for sw in config.material_swaps:
		if sw != null and sw.tag == tag:
			cnt += 1
	return cnt


func get_active_material_swap_count(tag: String = "") -> int:
	if config == null:
		return 0
	var cnt := 0
	for i in config.material_swaps.size():
		var sw := config.material_swaps[i]
		if sw == null:
			continue
		if not tag.is_empty() and sw.tag != tag:
			continue
		if bool(_material_swap_state.get(i, false)):
			cnt += 1
	return cnt


func get_playback_state() -> Dictionary:
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	return {
		"cutscene_id": cutscene_id,
		"current_time": _current_time,
		"duration": duration,
		"is_playing": _is_playing,
		"is_paused": _is_paused,
		"is_prewarming": _prewarming,
		"prewarm_visible": prewarm_rig.visible if (prewarm_rig != null and is_instance_valid(prewarm_rig)) else false,
		"prewarm_frames_left": _prewarm_frames_left,
		"active_camera": String(cam.name) if cam != null else "",
		"frame_index": int(round(_current_time * TARGET_FPS)) + 1,
		"target_fps": TARGET_FPS,
	}


func get_runtime_diagnostics() -> Dictionary:
	var missing_clips: Array[String] = []
	var lib_ready := true
	if config != null:
		for ac in config.actor_configs:
			if ac == null:
				continue
			var aap := _actor_anim_players.get(ac.actor_name) as AnimationPlayer
			if aap == null or not aap.has_animation_library(&"cutscene"):
				lib_ready = false
		for ct in config.actor_clip_tracks:
			if ct == null:
				continue
			var aap := _actor_anim_players.get(ct.actor) as AnimationPlayer
			var anim_key := StringName("%s/%s" % [ct.library, ct.clip])
			if aap == null or not aap.has_animation(anim_key):
				missing_clips.append("%s:%s" % [ct.actor, str(anim_key)])
	var vfx_time := -1.0
	if not _vfx_materials.is_empty():
		var p = _vfx_materials[0].get_shader_parameter(&"cutscene_time")
		if p != null:
			vfx_time = float(p)
	var active_skels := 0
	var active_bones := 0
	for ac_name in _actor_nodes.keys():
		var anode := _actor_nodes[ac_name] as Node3D
		if anode == null or not anode.visible:
			continue
		var skel := anode.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null or not skel.visible:
			continue
		var any_vis := false
		for ch in skel.get_children():
			if ch is MeshInstance3D and (ch as MeshInstance3D).visible:
				any_vis = true
				break
		if any_vis:
			active_skels += 1
			active_bones += skel.get_bone_count()
	return {
		"bound_bone_attachments": _bone_rig.get_bound_count(),
		"configured_bone_attachments": config.bone_attachments.size() if config != null else 0,
		"actor_libraries_ready": lib_ready,
		"actor_library_count": _actor_anim_players.size(),
		"active_skeletons": active_skels,
		"active_bones": active_bones,
		"missing_clips": missing_clips,
		"vfx_material_count": _vfx_materials.size(),
		"vfx_cutscene_time": vfx_time,
		"configured_swaps": config.material_swaps.size() if config != null else 0,
		"active_swaps": get_active_material_swap_count(),
	}


func _begin_prewarm() -> void:
	_prewarming = true
	_prewarm_frames_left = 2
	_is_playing = false
	_prewarm_prev_fade = Color(0.0, 0.0, 0.0, 0.0)
	if fade_rect != null:
		_prewarm_prev_fade = fade_rect.color
		fade_rect.color = Color(0.0, 0.0, 0.0, 1.0)
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	if cam != null:
		prewarm_rig.global_transform = cam.global_transform.translated_local(Vector3(0.0, 0.0, -2.0))
	prewarm_rig.visible = true


func _cancel_prewarm(restore_fade: bool) -> void:
	if not _prewarming:
		return
	_prewarming = false
	_prewarm_frames_left = 0
	if prewarm_rig != null and is_instance_valid(prewarm_rig):
		prewarm_rig.visible = false
	if restore_fade and fade_rect != null and is_instance_valid(fade_rect):
		fade_rect.color = _prewarm_prev_fade


func _finish_prewarm() -> void:
	_cancel_prewarm(true)
	if not is_inside_tree():
		return
	_begin_timeline()


func _begin_timeline() -> void:
	_current_time = 0.0
	_is_playing = true
	_is_paused = false
	_apply_frame(0.0)
	_process_audio_cues(0.0)
	_process_events(0.0)


func get_active_subtitle(t: float = -1.0) -> Dictionary:
	if config == null or config.events.is_empty():
		return {}
	var query_t := _current_time if t < 0.0 else t
	var best: CutsceneEvent = null
	for ev in config.events:
		if ev == null or ev.kind != "subtitle":
			continue
		var dur := float(ev.payload.get("duration", 2.5))
		if query_t >= ev.time - 0.0001 and query_t <= ev.time + dur + 0.0001:
			if best == null or ev.time >= best.time:
				best = ev
	if best == null:
		return {}
	var sp := str(best.payload.get("speaker", ""))
	var tx := str(best.payload.get("text", ""))
	if translate_subtitles:
		if not sp.is_empty():
			sp = tr(sp)
		if not tx.is_empty():
			tx = tr(tx)
	return {
		"speaker": sp,
		"text": tx,
		"duration": float(best.payload.get("duration", 2.5)),
	}


func get_events() -> Array[CutsceneEvent]:
	if config == null:
		return []
	return config.events.duplicate()


func jump_to_event(event_name: String) -> bool:
	if config == null or config.events.is_empty() or event_name.is_empty():
		return false
	for ev in config.events:
		if ev == null:
			continue
		if ev.name == event_name or str(ev.payload.get("raw", "")) == event_name:
			seek_deterministic(ev.time)
			return true
	return false


func get_active_camera_shake(t: float = -1.0) -> Vector2:
	if not camera_shake_enabled or config == null or config.events.is_empty():
		return Vector2.ZERO
	var query_t := _current_time if t < 0.0 else t
	var ox := 0.0
	var oy := 0.0
	for i in config.events.size():
		var ev := config.events[i]
		if ev == null or ev.kind != "shake":
			continue
		var dur := maxf(float(ev.payload.get("duration", 0.45)), 0.05)
		var elapsed := query_t - ev.time
		if elapsed < 0.0 or elapsed > dur:
			continue
		var intensity := clampf(float(ev.payload.get("intensity", 1.0)), 0.0, 5.0)
		var trauma := clampf(intensity * (1.0 - elapsed / dur), 0.0, 1.0)
		var mag := trauma * trauma * camera_shake_max_offset
		var seed_phase := float(i + 1) * 17.31
		ox += sin(elapsed * 47.0 + seed_phase) * 0.65 * mag + cos(elapsed * 79.0 + seed_phase * 1.7) * 0.35 * mag
		oy += cos(elapsed * 53.0 + seed_phase * 2.3) * 0.65 * mag + sin(elapsed * 83.0 + seed_phase * 0.9) * 0.35 * mag
	return Vector2(
		clampf(ox, -camera_shake_max_offset, camera_shake_max_offset),
		clampf(oy, -camera_shake_max_offset, camera_shake_max_offset)
	)


func _reset_camera_shake() -> void:
	if _last_shaken_camera != null and is_instance_valid(_last_shaken_camera):
		_last_shaken_camera.h_offset = 0.0
		_last_shaken_camera.v_offset = 0.0
	_last_shaken_camera = null


func _find_active_camera() -> Camera3D:
	var vp := get_viewport()
	if vp != null:
		var vpc := vp.get_camera_3d()
		if vpc != null:
			return vpc
	var cams_dir := get_node_or_null("Cameras")
	if cams_dir != null:
		for ch in cams_dir.get_children():
			if ch is Camera3D and (ch as Camera3D).current:
				return ch as Camera3D
	return null


func _apply_camera_shake(t: float) -> void:
	if qa_mode or not camera_shake_enabled:
		_reset_camera_shake()
		return
	var cam := _find_active_camera()
	if _last_shaken_camera != null and is_instance_valid(_last_shaken_camera) and _last_shaken_camera != cam:
		_last_shaken_camera.h_offset = 0.0
		_last_shaken_camera.v_offset = 0.0
		_last_shaken_camera = null
	if cam == null:
		return
	var shake := get_active_camera_shake(t)
	cam.h_offset = shake.x
	cam.v_offset = shake.y
	if shake.length_squared() > 0.0:
		_last_shaken_camera = cam
	else:
		_last_shaken_camera = null


func _sync_fired_events_for_seek(t: float) -> void:
	_fired_events.clear()
	_active_subtitle_idx = -1
	if config == null:
		return
	for i in config.events.size():
		var ev := config.events[i]
		if ev != null and ev.time < t - 0.0001:
			_fired_events[i] = true


func _process_events(t: float) -> void:
	if config == null or config.events.is_empty():
		return
	for i in config.events.size():
		if _fired_events.has(i):
			continue
		var ev := config.events[i]
		if ev == null:
			continue
		if ev.time <= t + 0.0001:
			_fired_events[i] = true
			cutscene_event.emit(ev.name, ev.payload.duplicate(true))
			if ev.kind == "subtitle":
				_active_subtitle_idx = i
				var sp_ev := str(ev.payload.get("speaker", ""))
				var tx_ev := str(ev.payload.get("text", ""))
				if translate_subtitles:
					if not sp_ev.is_empty():
						sp_ev = tr(sp_ev)
					if not tx_ev.is_empty():
						tx_ev = tr(tx_ev)
				subtitle_changed.emit(
					sp_ev,
					tx_ev,
					float(ev.payload.get("duration", 2.5))
				)


func _apply_frame(t: float) -> void:
	if anim_player != null and anim_player.has_animation(animation_name):
		if anim_player.current_animation != animation_name:
			anim_player.play(animation_name)
		anim_player.seek(t, true)
	if cam_anim_player != null and cam_anim_player.has_animation(&"camera"):
		if cam_anim_player.current_animation != &"camera":
			cam_anim_player.play(&"camera")
		cam_anim_player.seek(t, true)
	_update_actor_clips(t)
	_update_crowd_tracks(t)
	if config != null:
		CutsceneShading.apply_material_swaps(self, config.material_swaps, _material_swap_state, t)
	_bone_rig.sync(t)
	_apply_cutscene_time(t)
	_sync_rain_to_active_camera()
	_apply_camera_shake(t)


func _is_actor_active_at(actor_name: String, t: float) -> bool:
	var ac := _actor_cfg_by_name.get(actor_name) as CutsceneActorConfig
	if ac == null or ac.active_windows.is_empty():
		return true
	var wins := ac.active_windows
	var i := 0
	while i + 1 < wins.size():
		if t >= wins[i] - 0.001 and t <= wins[i + 1] + 0.001:
			return true
		i += 2
	return false


func _setup_crowd_tracks() -> void:
	_ct_mmis.clear()
	_ct_times.clear()
	_ct_bufs.clear()
	_ct_last_idx.clear()
	if config == null or config.crowd_tracks.is_empty():
		return
	for ct in config.crowd_tracks:
		if ct == null or ct.node_path.is_empty() or ct.instance_count <= 0:
			continue
		var mmi := get_node_or_null(ct.node_path) as MultiMeshInstance3D
		if mmi == null or mmi.multimesh == null:
			continue
		var floats_per_inst := 16 if ct.has_custom_data else 12
		var stride := ct.instance_count * floats_per_inst
		var n := ct.times.size()
		if stride <= 0 or n <= 0 or ct.transforms_3x4.size() < n * stride:
			continue
		var frame_buffers: Array[PackedFloat32Array] = []
		frame_buffers.resize(n)
		for fi in n:
			var base := fi * stride
			frame_buffers[fi] = ct.transforms_3x4.slice(base, base + stride)
		_ct_mmis.append(mmi)
		_ct_times.append(ct.times)
		_ct_bufs.append(frame_buffers)
		_ct_last_idx.append(-1)


func _update_crowd_tracks(t: float) -> void:
	var count := _ct_mmis.size()
	for i in count:
		var mmi := _ct_mmis[i]
		if not is_instance_valid(mmi) or mmi.multimesh == null or not mmi.visible:
			continue
		var times: PackedFloat32Array = _ct_times[i]
		var bufs: Array[PackedFloat32Array] = _ct_bufs[i]
		var n := times.size()
		if n == 0 or bufs.size() != n:
			continue
		var prev_idx := _ct_last_idx[i]
		var idx := 0
		if t >= times[n - 1]:
			idx = n - 1
		elif t > times[0]:
			if prev_idx >= 0 and prev_idx < n - 1 and t >= times[prev_idx] and t <= times[prev_idx + 1]:
				idx = prev_idx if (t - times[prev_idx] <= times[prev_idx + 1] - t) else (prev_idx + 1)
			elif prev_idx >= 0 and prev_idx + 2 < n and t >= times[prev_idx + 1] and t <= times[prev_idx + 2]:
				idx = (prev_idx + 1) if (t - times[prev_idx + 1] <= times[prev_idx + 2] - t) else (prev_idx + 2)
			else:
				var lo := 0
				var hi := n - 1
				while lo + 1 < hi:
					var mid := (lo + hi) >> 1
					if times[mid] <= t:
						lo = mid
					else:
						hi = mid
				idx = lo if (t - times[lo] <= times[hi] - t) else hi
		if prev_idx == idx:
			continue
		_ct_last_idx[i] = idx
		mmi.multimesh.buffer = bufs[idx]


func _setup_actor_anim_players() -> void:
	_actor_anim_players.clear()
	_actor_nodes.clear()
	_actor_cfg_by_name.clear()
	if config == null:
		return
	var lib_map: Dictionary = {}
	for ac in config.actor_configs:
		if ac != null:
			_actor_cfg_by_name[ac.actor_name] = ac
			if ac.cutscene_library != null:
				lib_map[ac.actor_name] = ac.cutscene_library
	var actors_dir := get_node_or_null("Actors")
	if actors_dir == null:
		return
	for ch in actors_dir.get_children():
		_actor_nodes[ch.name] = ch
		var ap := ch.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap == null:
			continue
		ap.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		if lib_map.has(ch.name):
			var lib := lib_map[ch.name] as AnimationLibrary
			if lib != null:
				if ap.has_animation_library(&"cutscene"):
					ap.remove_animation_library(&"cutscene")
				ap.add_animation_library(&"cutscene", lib)
		_actor_anim_players[ch.name] = ap


func _update_actor_clips(t: float) -> void:
	if config == null:
		return
	for ac_name in _actor_cfg_by_name.keys():
		var anode := _actor_nodes.get(ac_name) as Node3D
		if anode != null:
			anode.visible = _is_actor_active_at(str(ac_name), t)
	for entry in config.actor_clip_tracks:
		if entry == null:
			continue
		if t < entry.start - 0.0001 or t > entry.end + 0.0001:
			continue
		if not _is_actor_active_at(entry.actor, t):
			continue
		var ap := _actor_anim_players.get(entry.actor) as AnimationPlayer
		if ap == null:
			continue
		if String(entry.clip).is_empty():
			continue
		var anim_key := StringName("%s/%s" % [entry.library, entry.clip])
		if not ap.has_animation(anim_key):
			continue
		var clip := ap.get_animation(anim_key)
		var clip_len := clip.length if clip != null else 0.0
		var local_t := (t - entry.start) * entry.rate + entry.offset
		if entry.loop and clip_len > 0.0001:
			local_t = fposmod(local_t, clip_len)
		else:
			local_t = clampf(local_t, 0.0, clip_len)
		if ap.current_animation != anim_key:
			ap.play(anim_key, 0.0)
		ap.seek(local_t, true)


func _apply_cutscene_time(t: float) -> void:
	for mat in _vfx_materials:
		mat.set_shader_parameter(&"cutscene_time", t)


func _sync_rain_to_active_camera() -> void:
	if rain_volume == null:
		return
	var vp := get_viewport()
	if vp == null:
		return
	var cam := vp.get_camera_3d()
	if cam != null:
		rain_volume.global_position = cam.global_position


func _process_audio_cues(t: float) -> void:
	if config == null:
		return
	for i in config.audio_cues.size():
		var cue := config.audio_cues[i]
		if cue == null or cue.player_path.is_empty():
			continue
		var player := get_node_or_null(cue.player_path) as AudioStreamPlayer
		if player == null:
			continue
		if not _triggered_cues.has(i) and t >= cue.start and t < cue.end:
			_triggered_cues[i] = true
			player.volume_db = cue.volume_db
			player.play(maxf(0.0, t - cue.start))
		elif _triggered_cues.has(i) and not _stopped_cues.has(i) and t >= cue.end:
			_stopped_cues[i] = true
			player.stop()


func _set_audio_paused(paused: bool) -> void:
	for p in _audio_players:
		p.stream_paused = paused


func _stop_all_audio() -> void:
	for p in _audio_players:
		p.stop()
		p.stream_paused = false


func _emit_finished(was_skipped: bool) -> void:
	if _finished_emitted:
		return
	_finished_emitted = true
	cutscene_finished.emit(was_skipped)


func _shader_has_uniform(shader: Shader, uname: String) -> bool:
	for u in shader.get_shader_uniform_list():
		if str(u.get("name", "")) == uname:
			return true
	return false


func _register_vfx_material(sm: ShaderMaterial) -> void:
	if sm == null or sm.shader == null:
		return
	if not _shader_has_uniform(sm.shader, "cutscene_time"):
		return
	if sm.get_shader_parameter(&"use_noise_ramp") != null and float(sm.get_shader_parameter(&"use_noise_ramp")) <= 0.5:
		return
	if sm.get_shader_parameter(&"sky_preset") != null and int(sm.get_shader_parameter(&"sky_preset")) == 3:
		return
	if not _vfx_materials.has(sm):
		_vfx_materials.append(sm)


func _collect_vfx_materials(node: Node) -> void:
	if node is GeometryInstance3D:
		var gi := node as GeometryInstance3D
		if gi.material_override is ShaderMaterial:
			_register_vfx_material(gi.material_override as ShaderMaterial)
		if node is MeshInstance3D:
			var mi := node as MeshInstance3D
			if mi.mesh != null:
				for s in mi.mesh.get_surface_count():
					_register_vfx_material(mi.get_active_material(s) as ShaderMaterial)
		elif node is MultiMeshInstance3D:
			var mmi := node as MultiMeshInstance3D
			if mmi.multimesh != null and mmi.multimesh.mesh != null:
				for s in mmi.multimesh.mesh.get_surface_count():
					_register_vfx_material(mmi.multimesh.mesh.surface_get_material(s) as ShaderMaterial)
	for child in node.get_children():
		_collect_vfx_materials(child)


func _collect_config_vfx_materials() -> void:
	if config == null:
		return
	for sw in config.material_swaps:
		if sw == null:
			continue
		if sw.before_material is ShaderMaterial:
			_register_vfx_material(sw.before_material as ShaderMaterial)
		if sw.after_material is ShaderMaterial:
			_register_vfx_material(sw.after_material as ShaderMaterial)


func _collect_audio_players(node: Node) -> void:
	if node is AudioStreamPlayer:
		_audio_players.append(node as AudioStreamPlayer)
	for child in node.get_children():
		_collect_audio_players(child)


func _find_first_mesh_instance(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node as MeshInstance3D
	for c in node.get_children():
		var found := _find_first_mesh_instance(c)
		if found != null:
			return found
	return null


func _apply_prop_material_overrides() -> void:
	if config == null:
		return
	for entry in config.prop_material_overrides:
		if entry == null or entry.node_path.is_empty():
			continue
		var target := get_node_or_null(entry.node_path)
		if target == null:
			continue
		var mi := _find_first_mesh_instance(target)
		if mi == null:
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for s in entry.materials.size():
			var m := entry.materials[s]
			if m != null:
				mi.set_surface_override_material(s, m)


func _apply_actor_configs() -> void:
	if config == null or config.actor_configs.is_empty():
		return
	var toon_shader := load(CutsceneShading.TOON_SHADER_PATH) as Shader
	var vfx_shader := load(CutsceneShading.VFX_SHADER_PATH) as Shader
	if toon_shader == null:
		return
	for ac in config.actor_configs:
		if ac == null or ac.actor_name.is_empty():
			continue
		var inst := get_node_or_null(NodePath("Actors/" + ac.actor_name)) as Node3D
		if inst != null:
			CutsceneShading.configure_actor(inst, ac, toon_shader, vfx_shader)


func cleanup_and_free() -> void:
	_reset_camera_shake()
	_cancel_prewarm(false)
	_is_playing = false
	_stop_all_audio()
	for p in _audio_players:
		p.stream = null
	for ap_val in _actor_anim_players.values():
		var ap := ap_val as AnimationPlayer
		if ap != null and is_instance_valid(ap):
			ap.stop()
			if ap.has_animation_library(&"cutscene"):
				ap.remove_animation_library(&"cutscene")
	_actor_anim_players.clear()
	_actor_nodes.clear()
	_actor_cfg_by_name.clear()
	_ct_mmis.clear()
	_ct_times.clear()
	_ct_bufs.clear()
	_ct_last_idx.clear()
	_bone_rig.clear()
	_vfx_materials.clear()
	_audio_players.clear()
	_material_swap_state.clear()
	queue_free()
