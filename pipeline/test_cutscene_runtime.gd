extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const CutsceneBoneRigScript = preload("res://Cutscenes/Runtime/CutsceneBoneRig.gd")
const CutsceneBoneAttScript = preload("res://Cutscenes/Runtime/Config/CutsceneBoneAttachment.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")
const CutsceneSceneCompiler = preload("res://Tools/CutscenePipeline/cutscene_scene_compiler.gd")

var _passed := 0
var _failed := 0
var _failures: Array[String] = []


func _initialize() -> void:
	_run_all_tests()


func _check(cond: bool, label: String, detail: String = "") -> bool:
	if cond:
		_passed += 1
		return true
	_failed += 1
	var msg := "[FAIL] %s%s" % [label, (": " + detail) if not detail.is_empty() else ""]
	_failures.append(msg)
	printerr(msg)
	return false


func _collect_multimeshes(node: Node, out: Array[MultiMeshInstance3D]) -> void:
	if node is MultiMeshInstance3D:
		out.append(node as MultiMeshInstance3D)
	for c in node.get_children():
		_collect_multimeshes(c, out)


func _wait_prewarm_done(ctrl: CutsceneController, max_frames: int = 12) -> void:
	for _i in max_frames:
		if not is_instance_valid(ctrl) or not ctrl.is_prewarming():
			return
		await process_frame


func _run_all_tests() -> void:
	get_root().size = Vector2i(1280, 720)
	await process_frame

	var uargs := OS.get_cmdline_user_args()
	var suite := str(uargs[0]).to_upper() if uargs.size() > 0 else "ALL"

	if suite in ["ALL", "A"]:
		for cid in CutsceneCatalogScript.get_ids():
			await _test_cutscene_scene(cid)
	if suite in ["ALL", "B"]:
		await _test_overlay_contract()
	if suite in ["ALL", "C"]:
		await _test_launcher_contract()
	if suite in ["ALL", "D"]:
		await _test_deep_module_seams()

	print("TEST SUMMARY (%s): passed=%d failed=%d" % [suite, _passed, _failed])
	if _failed > 0:
		for f in _failures:
			printerr("  ", f)
		quit(1)
	else:
		print("RUNTIME TESTS: ALL PASS")
		quit(0)


func _test_cutscene_scene(cid: String) -> void:
	var path: String = CutsceneCatalogScript.scene_path_for(cid)
	var before_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	var packed := load(path) as PackedScene
	if not _check(packed != null, "%s/load" % cid, path):
		return

	var raw_inst := packed.instantiate()
	var ctrl := raw_inst as CutsceneController
	if not _check(ctrl != null, "%s/controller" % cid):
		if raw_inst != null:
			raw_inst.queue_free()
		return

	ctrl.autostart = false
	get_root().add_child(ctrl)
	await process_frame
	await process_frame

	var cfg := ctrl.config
	_check(cfg != null, "%s/typed_config_present" % cid)

	# 2. Core structure & 60 FPS timeline alignment
	var ap := ctrl.get_node_or_null("AnimationPlayer") as AnimationPlayer
	_check(ap != null and ap.has_animation(&"cutscene"), "%s/director_anim" % cid)
	if ap != null and ap.has_animation(&"cutscene"):
		var dir_anim := ap.get_animation(&"cutscene")
		_check(dir_anim != null and absf(dir_anim.step - (1.0 / 60.0)) < 0.0005, "%s/director_step_60fps" % cid, "step=%.5f" % (dir_anim.step if dir_anim != null else -1.0))
	var cam_ap := ctrl.get_node_or_null("Cameras/CameraAnimPlayer") as AnimationPlayer
	_check(cam_ap != null and cam_ap.has_animation(&"camera"), "%s/camera_anim_player" % cid)
	if cam_ap != null and cam_ap.has_animation(&"camera"):
		var c_anim := cam_ap.get_animation(&"camera")
		_check(c_anim != null and absf(c_anim.step - (1.0 / 60.0)) < 0.0005, "%s/camera_step_60fps" % cid, "step=%.5f" % (c_anim.step if c_anim != null else -1.0))
	_check(absf(float(ctrl.get_playback_state().get("target_fps", 0.0)) - 60.0) < 0.01, "%s/target_fps_60" % cid)
	_check(ctrl.get_node_or_null("FadeLayer/FadeRect") is ColorRect, "%s/fade_rect" % cid)
	_check(ctrl.get_node_or_null("ShaderPrewarmRig") is Node3D, "%s/prewarm_rig" % cid)

	# 3. prop_material_overrides applied
	if cfg != null:
		for i in cfg.prop_material_overrides.size():
			var po := cfg.prop_material_overrides[i]
			var target := ctrl.get_node_or_null(po.node_path) if po != null else null
			var mi := CutsceneMeshGeometry.find_first_mesh_instance(target) if target != null else null
			var ok_target := _check(mi != null, "%s/prop_override_%d_node" % [cid, i], str(po.node_path) if po != null else "")
			if ok_target:
				_check(mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "%s/prop_override_%d_shadow" % [cid, i], str(po.node_path))
				for s in po.materials.size():
					if po.materials[s] != null:
						_check(mi.get_surface_override_material(s) != null, "%s/prop_override_%d_surf_%d" % [cid, i, s], str(po.node_path))

	# 4-5. Bone attachments, actor libraries & clips resolved via inspection seam
	var diag := ctrl.get_runtime_diagnostics()
	_check(int(diag["bound_bone_attachments"]) == int(diag["configured_bone_attachments"]), "%s/bone_attachments" % cid, "%s != %s" % [str(diag["bound_bone_attachments"]), str(diag["configured_bone_attachments"])])
	_check(bool(diag["actor_libraries_ready"]), "%s/actor_libraries_ready" % cid)
	var missing_clips: Array = diag["missing_clips"]
	_check(missing_clips.is_empty(), "%s/actor_clips_resolved" % cid, str(missing_clips))
	if cfg != null:
		var clips_step_ok := true
		for ac in cfg.actor_configs:
			if ac == null or ac.cutscene_library == null:
				continue
			for an in ac.cutscene_library.get_animation_list():
				if String(an) == "RESET":
					continue
				var clip_res := ac.cutscene_library.get_animation(an)
				if clip_res == null or absf(clip_res.step - (1.0 / 60.0)) >= 0.0005:
					clips_step_ok = false
		_check(clips_step_ok, "%s/actor_clips_step_60fps" % cid)

	# 6. MultiMesh persistence
	var mms: Array[MultiMeshInstance3D] = []
	_collect_multimeshes(ctrl, mms)
	for mi_idx in mms.size():
		var mmi := mms[mi_idx]
		var ok_mm := mmi.multimesh != null and mmi.multimesh.instance_count > 0 and not mmi.multimesh.buffer.is_empty()
		_check(ok_mm, "%s/multimesh_%d" % [cid, mi_idx], mmi.name)

	# 7. Active camera & lossless CameraAnimPlayer sync across start / mid / end
	for frac in [0.0, 0.5, 1.0]:
		ctrl.seek_deterministic(ctrl.get_duration() * frac)
		var cam := get_root().get_camera_3d()
		var ok_cam := _check(cam != null, "%s/camera_at_%.1f" % [cid, frac])
		if ok_cam:
			_check(cam.keep_aspect == Camera3D.KEEP_HEIGHT, "%s/camera_keep_aspect_%.1f" % [cid, frac])
			_check(cam.fov > 1.0 and cam.fov < 120.0, "%s/camera_fov_%.1f" % [cid, frac], "fov=%.3f" % cam.fov)
			_check(cam.near >= 0.05 and cam.far >= 5000.0, "%s/camera_clip_%.1f" % [cid, frac], "near=%.3f far=%.1f" % [cam.near, cam.far])
		if cam_ap != null and cam_ap.has_animation(&"camera"):
			var cam_pos_t := cam_ap.current_animation_position
			_check(absf(cam_pos_t - ctrl.get_current_time()) < 0.02, "%s/camera_anim_sync_%.1f" % [cid, frac], "cam=%.3f ctrl=%.3f" % [cam_pos_t, ctrl.get_current_time()])

	# 8. Audio cues
	if cfg != null:
		for ai in cfg.audio_cues.size():
			var cue := cfg.audio_cues[ai]
			var asp := ctrl.get_node_or_null(cue.player_path) as AudioStreamPlayer
			_check(asp != null and asp.stream != null, "%s/audio_%d_player" % [cid, ai], str(cue.player_path))
			_check(cue.start <= cue.end, "%s/audio_%d_window" % [cid, ai])

	var lifecycle_cids: Array[String] = []
	var all_ids := CutsceneCatalogScript.get_ids()
	for idx in mini(all_ids.size(), 2):
		lifecycle_cids.append(str(all_ids[idx]))

	# 9. Full playback lifecycle on up to the first two cataloged cutscenes
	if cid in lifecycle_cids:
		var sig_stats := {"finished": 0, "skipped_last": false, "time_updates": 0}
		ctrl.cutscene_finished.connect(func(was_skipped: bool) -> void:
			sig_stats["finished"] += 1
			sig_stats["skipped_last"] = was_skipped
		)
		ctrl.time_updated.connect(func(_ct: float, _dur: float) -> void:
			sig_stats["time_updates"] += 1
		)

		ctrl.start_playback()
		await _wait_prewarm_done(ctrl)
		var st_start := ctrl.get_playback_state()
		_check(bool(st_start["is_playing"]), "%s/play_started" % cid)
		_check(not bool(st_start["prewarm_visible"]), "%s/prewarm_hidden" % cid)

		for _f in 4:
			await process_frame
		_check(ctrl.get_current_time() > 0.0 and int(sig_stats["time_updates"]) >= 1, "%s/advances_time" % cid, "t=%.3f" % ctrl.get_current_time())

		ctrl.set_paused(true)
		var t_paused := ctrl.get_current_time()
		for _f in 4:
			await process_frame
		_check(absf(ctrl.get_current_time() - t_paused) < 0.0001, "%s/pause_holds" % cid)

		ctrl.set_paused(false)
		for _f in 4:
			await process_frame
		_check(ctrl.get_current_time() > t_paused, "%s/unpause_advances" % cid)

		ctrl.seek_deterministic(ctrl.get_duration() * 0.5)
		_check(not ctrl.is_actively_playing() and absf(ctrl.get_current_time() - ctrl.get_duration() * 0.5) < 0.01, "%s/seek_mid" % cid)
		var mid_diag := ctrl.get_runtime_diagnostics()
		if int(mid_diag["vfx_material_count"]) > 0:
			var shader_t := float(mid_diag["vfx_cutscene_time"])
			_check(absf(shader_t - ctrl.get_current_time()) < 0.01, "%s/vfx_cutscene_time_sync" % cid)

		sig_stats["finished"] = 0
		ctrl.skip()
		ctrl.skip()
		_check(int(sig_stats["finished"]) == 1 and bool(sig_stats["skipped_last"]), "%s/skip_idempotent" % cid)

		sig_stats["finished"] = 0
		ctrl.seek_deterministic(ctrl.get_duration() - 0.03)
		ctrl.resume_playback()
		ctrl.step_playback(0.05)
		_check(int(sig_stats["finished"]) == 1 and not bool(sig_stats["skipped_last"]) and not ctrl.is_actively_playing(), "%s/natural_finish" % cid, "fin=%d t=%.3f" % [int(sig_stats["finished"]), ctrl.get_current_time()])

		# 9.5. Prewarm interruption regression via public seam
		if not lifecycle_cids.is_empty() and cid == lifecycle_cids[0]:
			ctrl.restart()
			var st_pw := ctrl.get_playback_state()
			_check(bool(st_pw["is_prewarming"]), "%s/prewarm_active_on_restart" % cid)
			ctrl.restart()
			st_pw = ctrl.get_playback_state()
			_check(bool(st_pw["is_prewarming"]) and int(st_pw["prewarm_frames_left"]) == 2, "%s/restart_during_prewarm" % cid)
			ctrl.seek_deterministic(minf(2.0, ctrl.get_duration() * 0.5))
			await process_frame
			_check(not ctrl.is_prewarming() and absf(ctrl.get_current_time() - minf(2.0, ctrl.get_duration() * 0.5)) < 0.01 and not ctrl.is_actively_playing(), "%s/seek_cancels_prewarm" % cid)
			ctrl.start_playback()
			sig_stats["finished"] = 0
			ctrl.skip()
			await process_frame
			_check(not ctrl.is_prewarming() and int(sig_stats["finished"]) == 1, "%s/skip_cancels_prewarm" % cid)
			ctrl.start_playback()

	# 10. Dynamic material swap regression checks via public material-swap seam
	if cfg != null and not cfg.material_swaps.is_empty():
		var first_sw: CutsceneMaterialSwap = null
		for sw in cfg.material_swaps:
			if sw != null and sw.swap_time >= 0.0:
				first_sw = sw
				break
		if first_sw != null:
			var tag := first_sw.tag
			var tag_cfg_cnt := ctrl.get_configured_material_swap_count(tag)
			_check(tag_cfg_cnt >= 1, "%s/swaps_configured_%s" % [cid, tag], "cnt=%d" % tag_cfg_cnt)
			ctrl.seek_deterministic(minf(first_sw.swap_time + 0.2, ctrl.get_duration()))
			_check(ctrl.get_active_material_swap_count(tag) >= 1, "%s/swap_on_%s" % [cid, tag])
			ctrl.seek_deterministic(maxf(0.0, first_sw.swap_time - 0.5))
			_check(ctrl.get_active_material_swap_count(tag) == 0, "%s/swap_off_%s" % [cid, tag])
			ctrl.seek_deterministic(minf(first_sw.swap_time + 0.2, ctrl.get_duration()))
			ctrl.restart()
			await _wait_prewarm_done(ctrl)
			_check(ctrl.get_active_material_swap_count(tag) == 0, "%s/swap_reset_on_restart_%s" % [cid, tag])

	# 10b. Active-window actor gating & animated crowd MultiMesh checks when present
	var crowds_node := ctrl.get_node_or_null("Crowds")
	var crowd_mmis: Array[MultiMeshInstance3D] = []
	var total_crowd_inst := 0
	if crowds_node != null:
		for ch in crowds_node.get_children():
			if ch is MultiMeshInstance3D and String(ch.name).begins_with("CrowdAnimated_"):
				var cmmi := ch as MultiMeshInstance3D
				if cmmi.multimesh != null:
					total_crowd_inst += cmmi.multimesh.instance_count
					crowd_mmis.append(cmmi)
	if not crowd_mmis.is_empty():
		var first_vis_pos: Dictionary = {}
		var max_crowd_move := 0.0
		for frac in [0.15, 0.30, 0.45, 0.60, 0.75, 0.90]:
			ctrl.seek_deterministic(ctrl.get_duration() * frac)
			for cmmi in crowd_mmis:
				if cmmi.is_visible_in_tree():
					var pos := cmmi.multimesh.get_instance_transform(0).origin
					if not first_vis_pos.has(cmmi):
						first_vis_pos[cmmi] = pos
					else:
						max_crowd_move = maxf(max_crowd_move, (first_vis_pos[cmmi] as Vector3).distance_to(pos))
		_check(total_crowd_inst >= 1, "%s/batched_animated_crowd" % cid, "total=%d" % total_crowd_inst)
		_check(max_crowd_move > 0.01, "%s/batched_crowd_moves" % cid, "dist=%.3f" % max_crowd_move)
	if cfg != null and not cfg.crowd_tracks.is_empty() and cfg.crowd_tracks[0].times.size() >= 2:
		var ctimes := cfg.crowd_tracks[0].times
		var min_dt := 999.0
		for ci in range(1, ctimes.size()):
			min_dt = minf(min_dt, ctimes[ci] - ctimes[ci - 1])
		_check(min_dt <= (1.0 / 59.0), "%s/crowd_track_60hz" % cid, "min_dt=%.5f" % min_dt)

	# 11. Zero orphan-node leak check
	ctrl.cleanup_and_free()
	await process_frame
	await process_frame
	await process_frame
	var after_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_check(after_orphans <= before_orphans, "%s/no_orphan_leak" % cid, "before=%d after=%d" % [before_orphans, after_orphans])


func _test_overlay_contract() -> void:
	var before_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var packed := load("res://Cutscenes/Runtime/CutsceneOverlay.tscn") as PackedScene
	if not _check(packed != null, "Overlay/load"):
		return
	var ov := packed.instantiate() as CutsceneOverlay
	if not _check(ov != null, "Overlay/type"):
		return
	get_root().add_child(ov)
	await process_frame
	await process_frame

	var comp_log: Array = []
	ov.cutscene_completed.connect(func(id: String, skipped: bool) -> void:
		comp_log.append([id, skipped])
	)

	var all_ids := CutsceneCatalogScript.get_ids()
	if not all_ids.is_empty():
		var cid0 := str(all_ids[0])
		var cid1 := str(all_ids[1]) if all_ids.size() > 1 else cid0
		var ok1 := ov.play_cutscene(CutsceneCatalogScript.scene_path_for(cid0), cid0)
		_check(ok1 and ov.get_controller() != null, "Overlay/play_first")
		for _f in 4:
			await process_frame
		ov.get_controller().skip()
		await process_frame
		await process_frame
		_check(comp_log.size() == 1 and str(comp_log[0][0]) == cid0 and bool(comp_log[0][1]), "Overlay/skip_signal")
		_check(ov.get_controller() == null, "Overlay/cleared_after_finish")

		var ok2 := ov.play_cutscene(CutsceneCatalogScript.scene_path_for(cid1), cid1)
		_check(ok2 and ov.get_controller() != null, "Overlay/play_second")
		for _f in 4:
			await process_frame
		ov.clear_cutscene()
		_check(ov.get_controller() == null, "Overlay/clear_cutscene")

	var ok_bad := ov.play_cutscene("res://Cutscenes/Scenes/DoesNotExist.tscn", "Bad")
	_check(not ok_bad, "Overlay/missing_scene_returns_false")

	ov.queue_free()
	await process_frame
	await process_frame
	await process_frame
	var after_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_check(after_orphans <= before_orphans, "Overlay/no_orphan_leak", "before=%d after=%d" % [before_orphans, after_orphans])


func _test_launcher_contract() -> void:
	var before_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var packed := load("res://Cutscenes/Debug/CutsceneDebugLauncher.tscn") as PackedScene
	if not _check(packed != null, "Launcher/load"):
		return
	var dbg := packed.instantiate()
	if not _check(dbg != null, "Launcher/instantiate"):
		return
	get_root().add_child(dbg)
	await process_frame
	await process_frame

	var all_ids := CutsceneCatalogScript.get_ids()
	_check(dbg.get_cutscene_button_count() == all_ids.size(), "Launcher/catalog_button_count", "count=%d" % dbg.get_cutscene_button_count())
	dbg.set_overlay_mode(false)
	var first_cid := str(all_ids[0]) if not all_ids.is_empty() else ""
	_check(not first_cid.is_empty() and dbg.launch_cutscene(first_cid), "Launcher/launch_returns_true")
	var ctrl: CutsceneController = dbg.get_active_controller()
	_check(ctrl != null, "Launcher/launch_standalone")
	if ctrl != null:
		await _wait_prewarm_done(ctrl)
		for _f in 3:
			await process_frame

		# Pause & Resume via public seam
		dbg.toggle_play_pause()
		_check(ctrl.is_playback_paused() and dbg.get_play_pause_label() == "Resume", "Launcher/pause_state")
		dbg.toggle_play_pause()
		_check(not ctrl.is_playback_paused() and dbg.get_play_pause_label() == "Pause", "Launcher/resume_state")

		# Scrub -> Resume without resetting to 0
		var scrub_t: float = minf(3.0, ctrl.get_duration() * 0.5)
		dbg.scrub_to(scrub_t)
		_check(dbg.get_play_pause_label() == "Resume" and absf(ctrl.get_current_time() - scrub_t) < 0.05, "Launcher/scrub_stop_sync")
		dbg.toggle_play_pause()
		_check(ctrl.is_actively_playing() and absf(ctrl.get_current_time() - scrub_t) < 0.25 and dbg.get_play_pause_label() == "Pause", "Launcher/resume_from_scrub", "t=%.3f" % ctrl.get_current_time())

		# Frame step
		var t_before_step: float = ctrl.get_current_time()
		dbg.step_timeline(1.0 / 60.0)
		_check(absf(ctrl.get_current_time() - (t_before_step + 1.0 / 60.0)) < 0.01 and dbg.get_play_pause_label() == "Resume", "Launcher/step_frame")

		# End-of-cutscene -> Replay
		ctrl.seek_deterministic(ctrl.get_duration() - 0.03)
		ctrl.resume_playback()
		ctrl.step_playback(0.05)
		await process_frame
		_check(dbg.get_play_pause_label() == "Replay", "Launcher/replay_label", "text=" + dbg.get_play_pause_label())
		dbg.toggle_play_pause()
		_check((ctrl.is_actively_playing() or ctrl.is_prewarming()) and dbg.get_play_pause_label() == "Pause", "Launcher/replay_restarts")

		dbg.stop_current()
		await process_frame
		_check(dbg.get_active_controller() == null, "Launcher/stop_clears")

	dbg.queue_free()
	await process_frame
	await process_frame
	await process_frame
	var after_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_check(after_orphans <= before_orphans, "Launcher/no_orphan_leak", "before=%d after=%d" % [before_orphans, after_orphans])


func _test_deep_module_seams() -> void:
	# 1. CutsceneCatalog
	var ids: PackedStringArray = CutsceneCatalogScript.get_ids()
	_check(ids.size() >= 1, "Seam/Catalog_non_empty")
	if not ids.is_empty():
		var cid0 := str(ids[0])
		_check(CutsceneCatalogScript.has_id(cid0), "Seam/Catalog_has_first_id")
		_check(CutsceneCatalogScript.scene_path_for(cid0) == "res://Cutscenes/Scenes/%s.tscn" % cid0 or ResourceLoader.exists(CutsceneCatalogScript.scene_path_for(cid0)), "Seam/Catalog_scene_path")
		_check(not CutsceneCatalogScript.label_for(cid0).is_empty(), "Seam/Catalog_label")

	# 2. CutsceneShading rim curve regimes + enemy detection + MultiMesh material cache
	var c_low: Dictionary = CutsceneShadingScript.resolve_rim_curve(0.8, 0.94)
	var c_mid: Dictionary = CutsceneShadingScript.resolve_rim_curve(0.8, 0.97)
	var c_high: Dictionary = CutsceneShadingScript.resolve_rim_curve(0.8, 0.99)
	_check(is_equal_approx(float(c_low["power"]), 4.2) and is_equal_approx(float(c_low["threshold"]), 0.62) and is_equal_approx(float(c_low["strength"]), 0.8), "Seam/Shading_rim_low")
	_check(is_equal_approx(float(c_mid["power"]), 6.0) and is_equal_approx(float(c_mid["threshold"]), 0.78) and is_equal_approx(float(c_mid["strength"]), 0.36), "Seam/Shading_rim_mid")
	_check(is_equal_approx(float(c_high["power"]), 7.5) and is_equal_approx(float(c_high["threshold"]), 0.78) and is_equal_approx(float(c_high["strength"]), 0.36), "Seam/Shading_rim_high")
	var toon_mat_chk := CutsceneShadingScript.make_toon_material("", null, Color(0.2, 0.4, 0.6, 1.0), false)
	_check(toon_mat_chk.get_shader_parameter(&"shadow_color") is Vector4 and toon_mat_chk.get_shader_parameter(&"rim_color") is Vector4, "Seam/Shading_vector4_uniforms")
	if ResourceLoader.exists("res://addons/blend2godot/cutscene_dock.gd"):
		var dock_scr := ResourceLoader.load("res://addons/blend2godot/cutscene_dock.gd") as Script
		var dock_ok := dock_scr != null
		if dock_ok:
			var dock_inst: Control = dock_scr.new() as Control
			dock_inst.call("cleanup")
			dock_inst.free()
		_check(dock_ok, "Seam/Addon_dock_loads_cleanly")

	# 2b. Shared static helpers still called directly by bake_* and animlib post-import scripts
	var rules := CutsceneMaterialCompiler.load_rules()
	var ecat: Dictionary = rules.get("enemy_catalog", {})
	if not ecat.is_empty():
		var expected_imp_count := 0
		for ek in ecat.keys():
			expected_imp_count += ((ecat[ek] as Dictionary).get("variants", []) as Array).size()
		var imp_vars: Array[Dictionary] = CutsceneMaterialCompiler.get_impostor_variants(rules)
		_check(imp_vars.size() == expected_imp_count, "Seam/Shared_impostor_variants", "got=%d exp=%d" % [imp_vars.size(), expected_imp_count])
		_check(CutsceneMaterialCompiler.get_impostor_atlas_rows(rules) >= 1, "Seam/Shared_impostor_rows")

	var probe_root := Node3D.new()
	var probe_mi := MeshInstance3D.new()
	probe_mi.mesh = BoxMesh.new()
	probe_root.add_child(probe_mi)
	_check(CutsceneMeshGeometry.find_first_mesh_instance(probe_root) == probe_mi, "Seam/Shared_find_first_mesh_instance")
	probe_root.free()

	var src_anim := Animation.new()
	var ti_s := src_anim.add_track(Animation.TYPE_SCALE_3D)
	src_anim.track_set_path(ti_s, NodePath("Dummy:scale"))
	src_anim.scale_track_insert_key(ti_s, 0.0, Vector3.ONE)
	var ti_p := src_anim.add_track(Animation.TYPE_POSITION_3D)
	src_anim.track_set_path(ti_p, NodePath("Dummy:position"))
	src_anim.position_track_insert_key(ti_p, 0.5, Vector3(1.0, 2.0, 3.0))
	_check(CutsceneTrackCompiler.is_identity_scale_track(src_anim, ti_s), "Seam/Shared_identity_scale_true")
	var dst_anim := Animation.new()
	CutsceneTrackCompiler.clone_track(src_anim, ti_p, dst_anim, NodePath("Moved"), 0.25, true)
	_check(is_equal_approx(dst_anim.track_get_key_time(0, 0), 0.25), "Seam/Shared_clone_timeshift")

	# Form swap regression with empty visible_mesh_keywords
	var mc_sw := CutsceneMaterialCompiler.new()
	mc_sw.init_from_dicts({"default_material_mode": "pbr"}, {}, false)
	var sw_root := Node3D.new()
	var sw_actor := Node3D.new()
	sw_actor.name = "Hero"
	var sw_skel := Skeleton3D.new()
	sw_skel.name = "Skeleton3D"
	var sw_mi := MeshInstance3D.new()
	sw_mi.name = "HeroMesh"
	sw_mi.mesh = BoxMesh.new()
	sw_skel.add_child(sw_mi)
	sw_actor.add_child(sw_skel)
	sw_root.add_child(sw_actor)
	var sw_cfg := CutsceneActorConfig.new()
	sw_cfg.visible_mesh_keywords = PackedStringArray()
	var built_sw: Array[CutsceneMaterialSwap] = mc_sw.build_actor_form_swaps(sw_root, sw_actor, "Base", "Hyper", 1.0, sw_cfg, {}, [])
	_check(built_sw.size() == 1, "Seam/MaterialCompiler_swap_empty_keywords", "got=%d" % built_sw.size())
	sw_root.free()

	# 3. CutsceneBoneRig static track & interpolation
	var att_static := CutsceneBoneAttScript.new()
	att_static.local_transform = Transform3D(Basis(), Vector3(1.0, 2.0, 3.0))
	_check(CutsceneBoneRigScript.sample_track(att_static, 5.0).origin.is_equal_approx(Vector3(1.0, 2.0, 3.0)), "Seam/BoneRig_static_fallback")

	var att_anim := CutsceneBoneAttScript.from_dict({
		"node": "PropsVFX/Phone",
		"actor": "Hero_Rig",
		"bone": "hand.R",
		"local_track": {
			"times": [1.0, 3.0],
			"pos": [[0.0, 0.0, 0.0], [2.0, 4.0, 6.0]],
			"rot": [[0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 1.0]],
			"scale": [[1.0, 1.0, 1.0], [3.0, 3.0, 3.0]],
		},
	})
	_check(CutsceneBoneRigScript.sample_track(att_anim, 0.0).origin.is_equal_approx(Vector3.ZERO), "Seam/BoneRig_clamp_before")
	var mid_xf: Transform3D = CutsceneBoneRigScript.sample_track(att_anim, 2.0)
	_check(mid_xf.origin.is_equal_approx(Vector3(1.0, 2.0, 3.0)) and mid_xf.basis.get_scale().is_equal_approx(Vector3(2.0, 2.0, 2.0)), "Seam/BoneRig_midpoint")
	_check(CutsceneBoneRigScript.sample_track(att_anim, 9.0).origin.is_equal_approx(Vector3(2.0, 4.0, 6.0)), "Seam/BoneRig_clamp_after")

	# 4. CutsceneOverlay echo key-repeat consumption
	var ov_ps := load("res://Cutscenes/Runtime/CutsceneOverlay.tscn") as PackedScene
	if ov_ps != null:
		var ov := ov_ps.instantiate() as CutsceneOverlay
		get_root().add_child(ov)
		ov.visible = true
		var dummy_cs := CutsceneController.new()
		ov.set("_active_cutscene", dummy_cs)
		var kev_echo := InputEventKey.new()
		kev_echo.keycode = KEY_ESCAPE
		kev_echo.pressed = true
		kev_echo.echo = true
		ov._input(kev_echo)
		_check(bool(ov.get("_is_holding_skip")), "Seam/Overlay_consumes_skip_echo")
		ov.set("_active_cutscene", null)
		dummy_cs.free()
		ov.free()

	# 5. Deep CutsceneSceneCompiler end-to-end synthetic seam tests (replaces helper-poking tests)
	await _test_scene_compiler_seam()

	# 7. CutsceneController _exit_tree() audio cleanup
	if not ids.is_empty():
		var ctrl_ps := load(CutsceneCatalogScript.scene_path_for(str(ids[0]))) as PackedScene
		if _check(ctrl_ps != null, "Seam/Controller_load_first"):
			var c_inst := ctrl_ps.instantiate() as CutsceneController
			c_inst.qa_mode = true
			c_inst.autostart = false
			get_root().add_child(c_inst)
			await process_frame
			c_inst.seek_deterministic(0.2)
			c_inst.resume_playback()
			c_inst.step_playback(1.0 / 60.0)
			get_root().remove_child(c_inst)
			var any_playing := false
			for ch in c_inst.get_node("Audio").get_children():
				if ch is AudioStreamPlayer and (ch as AudioStreamPlayer).playing:
					any_playing = true
			_check(not any_playing, "Seam/Controller_exit_tree_stops_audio")
			c_inst.cleanup_and_free()
			await process_frame
			await process_frame
			OS.delay_msec(40)
			await process_frame


func _remove_dir_recursive(abs_path: String) -> void:
	var d := DirAccess.open(abs_path)
	if d == null:
		return
	d.list_dir_begin()
	var fn := d.get_next()
	while not fn.is_empty():
		var full := abs_path.path_join(fn)
		if d.current_is_dir():
			_remove_dir_recursive(full)
		else:
			DirAccess.remove_absolute(full)
		fn = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(abs_path)


func _make_tet_mesh(mat: Material, with_tangents: bool = false) -> ArrayMesh:
	var verts := PackedVector3Array([
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, 1.0),
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 0.0),
		Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0),
		Vector3(0.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(1.0, 0.0, 0.0),
	])
	var norms := PackedVector3Array()
	for _ni in verts.size():
		norms.append(Vector3.UP)
	var arrs := []
	arrs.resize(Mesh.ARRAY_MAX)
	arrs[Mesh.ARRAY_VERTEX] = verts
	arrs[Mesh.ARRAY_NORMAL] = norms
	if with_tangents:
		var tan_dirs: Array[Vector3] = [Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(-1.0, 0.0, 0.0)]
		var tan_arr := PackedFloat32Array()
		for vi_t in verts.size():
			var td: Vector3 = tan_dirs[vi_t % 3]
			tan_arr.append_array([td.x, td.y, td.z, 1.0])
		arrs[Mesh.ARRAY_TANGENT] = tan_arr
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrs)
	if mat != null:
		mesh.surface_set_material(0, mat)
	return mesh


func _test_scene_compiler_seam() -> void:
	var tmp_root := "user://test_scene_compiler_%d" % Time.get_ticks_usec()
	var before_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var compiler := CutsceneSceneCompiler.new()

	# Build reusable in-memory props fixture covering PBR dedup, batching, manifold guard, tangents, visibility, and PBR alpha
	var mat_red := StandardMaterial3D.new()
	mat_red.resource_name = "Mat_Red"
	mat_red.albedo_color = Color(1.0, 0.0, 0.0, 1.0)
	var mat_blue := StandardMaterial3D.new()
	mat_blue.resource_name = "Mat_Blue"
	mat_blue.albedo_color = Color(0.0, 0.0, 1.0, 1.0)
	var mat_fade := StandardMaterial3D.new()
	mat_fade.resource_name = "Mat_FadePBR"
	mat_fade.albedo_color = Color(0.2, 0.6, 0.9, 1.0)

	var props_root := Node3D.new()
	props_root.name = "PropsRoot"

	var red_mi := MeshInstance3D.new()
	red_mi.name = "TetRed"
	red_mi.mesh = _make_tet_mesh(mat_red, true)
	props_root.add_child(red_mi)

	var blue_mi := MeshInstance3D.new()
	blue_mi.name = "TetBlue"
	blue_mi.mesh = _make_tet_mesh(mat_blue, false)
	props_root.add_child(blue_mi)

	var fade_mi := MeshInstance3D.new()
	fade_mi.name = "FadeBox"
	var fade_box := BoxMesh.new()
	fade_box.material = mat_fade
	fade_mi.mesh = fade_box
	props_root.add_child(fade_mi)

	# Coincident same-winding open quads (must remain unflipped +Y)
	var dup_v := PackedVector3Array([
		Vector3(0, 1, 0), Vector3(1, 1, 0), Vector3(1, 1, 1),
		Vector3(0, 1, 0), Vector3(1, 1, 1), Vector3(0, 1, 1),
		Vector3(0, 1, 0), Vector3(1, 1, 0), Vector3(1, 1, 1),
		Vector3(0, 1, 0), Vector3(1, 1, 1), Vector3(0, 1, 1),
	])
	var dup_n := PackedVector3Array()
	for _dni in dup_v.size():
		dup_n.append(Vector3.UP)
	var dup_arrs := []
	dup_arrs.resize(Mesh.ARRAY_MAX)
	dup_arrs[Mesh.ARRAY_VERTEX] = dup_v
	dup_arrs[Mesh.ARRAY_NORMAL] = dup_n
	var dup_mesh := ArrayMesh.new()
	dup_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, dup_arrs)
	var dup_mi := MeshInstance3D.new()
	dup_mi.name = "DupOpenQuad"
	dup_mi.mesh = dup_mesh
	props_root.add_child(dup_mi)

	# Static holder with 2 blue (stay separate) + 4 red (batch preserving embedded red PBR)
	var holder := Node3D.new()
	holder.name = "EnvHolder"
	props_root.add_child(holder)
	for bi_idx in 2:
		var bmi := MeshInstance3D.new()
		bmi.name = "BlueProp_%d" % bi_idx
		bmi.mesh = _make_tet_mesh(mat_blue)
		holder.add_child(bmi)
	for ri_idx in 4:
		var rmi := MeshInstance3D.new()
		rmi.name = "RedProp_%d" % ri_idx
		rmi.mesh = _make_tet_mesh(mat_red)
		holder.add_child(rmi)

	var tl := {
		"duration": 2.0,
		"world_bg_color": [0.1, 0.2, 0.35],
		"cameras": {
			"cameras": {
				"MainCam": {
					"times": [0.0, 2.0],
					"pos": [[0.0, 2.0, 6.0], [0.0, 2.0, 4.0]],
					"rot": [[0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 1.0]],
					"fov": [45.0, 45.0],
					"dof": {"enabled": true, "focus_distance": 6.0, "fstop": 2.8},
				},
			},
			"cuts": [{"time": 0.0, "camera": "MainCam"}],
		},
		"lights": [{"name": "Sun", "type": "SUN", "color": [1.0, 1.0, 1.0], "energy": [1.2]}],
		"visibility": {"TetBlue": [[0.0, true], [1.0, false]]},
		"materials": {
			"Mat_FadePBR": {"opacity_track": [[0.0, 1.0], [1.0, 0.25]]},
		},
		"events": [
			{"time": 0.0, "name": "subtitle", "kind": "subtitle", "payload": {"speaker": "Guide", "text": "Hello!", "duration": 0.8}},
			{"time": 0.5, "name": "beat", "kind": "signal", "payload": {"power": 5}},
			{"time": 0.5, "name": "shake", "kind": "shake", "payload": {"intensity": 0.8, "duration": 0.4}},
		],
	}

	# 1. Positive end-to-end synthetic compile + live CutsceneController verification
	var spec := CutsceneSceneCompiler.CompileSpec.new()
	spec.cutscene_id = "Synth_01"
	spec.timeline = tl
	spec.props_scene = props_root
	spec.rules = {"default_material_mode": "pbr"}
	spec.output_root = tmp_root

	var ok_res := compiler.compile(spec)
	_check(ok_res.ok and ok_res.errors.is_empty(), "Compiler/synth_ok", str(ok_res.error_messages()))
	_check(ok_res.scene_path == "%s/Scenes/Synth_01.tscn" % tmp_root and FileAccess.file_exists(ok_res.scene_path), "Compiler/synth_tscn_exists")
	_check(not tl.has("_sky_uses_repo_glb"), "Compiler/synth_input_unmutated")

	var packed := ResourceLoader.load(ok_res.scene_path, "", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
	if _check(packed != null, "Compiler/synth_reloads"):
		var ctrl := packed.instantiate() as CutsceneController
		ctrl.qa_mode = true
		ctrl.autostart = false
		get_root().add_child(ctrl)
		await process_frame

		var out_red := ctrl.get_node_or_null("PropsVFX/TetRed") as MeshInstance3D
		var out_blue := ctrl.get_node_or_null("PropsVFX/TetBlue") as MeshInstance3D
		var out_red_mat := out_red.mesh.surface_get_material(0) as StandardMaterial3D if (out_red != null and out_red.mesh != null) else null
		var out_blue_mat := out_blue.mesh.surface_get_material(0) as StandardMaterial3D if (out_blue != null and out_blue.mesh != null) else null
		_check(out_red_mat != null and out_blue_mat != null and out_red_mat.albedo_color.r > 0.9 and out_blue_mat.albedo_color.b > 0.9, "Compiler/synth_pbr_dedup_distinct")

		var out_tans: PackedFloat32Array = out_red.mesh.surface_get_arrays(0)[Mesh.ARRAY_TANGENT] if (out_red != null and out_red.mesh != null) else PackedFloat32Array()
		_check(out_tans.size() > 10 and out_tans[4] < -0.9 and out_tans[10] > 0.9, "Compiler/synth_tangent_swap")

		var out_dup := ctrl.get_node_or_null("PropsVFX/DupOpenQuad") as MeshInstance3D
		var out_dup_n: PackedVector3Array = out_dup.mesh.surface_get_arrays(0)[Mesh.ARRAY_NORMAL] if (out_dup != null and out_dup.mesh != null) else PackedVector3Array()
		_check(out_dup_n.size() > 0 and out_dup_n[0].y > 0.9, "Compiler/synth_coincident_open_unflipped")

		var out_holder := ctrl.get_node_or_null("PropsVFX/EnvHolder") as Node3D
		var out_batch := out_holder.get_node_or_null("Batched_01") as MeshInstance3D if out_holder != null else null
		var out_batch_mat := out_batch.mesh.surface_get_material(0) as StandardMaterial3D if (out_batch != null and out_batch.mesh != null) else null
		_check(out_holder != null and out_holder.get_child_count() == 3 and out_batch_mat != null and out_batch_mat.albedo_color.r > 0.9, "Compiler/synth_pbr_batch_preserves_material")

		ctrl.seek_deterministic(1.2)
		_check(out_blue != null and not out_blue.visible, "Compiler/synth_visibility_track")
		var out_fade := ctrl.get_node_or_null("PropsVFX/FadeBox") as MeshInstance3D
		var out_fade_mat := out_fade.get_surface_override_material(0) as StandardMaterial3D if out_fade != null else null
		_check(out_fade_mat != null and out_fade_mat.albedo_color.a < 0.45 and is_equal_approx(out_fade_mat.albedo_color.r, 0.2), "Compiler/synth_pbr_alpha_track")

		# Events & subtitles runtime contract
		var sub_active := ctrl.get_active_subtitle(0.3)
		_check(str(sub_active.get("speaker", "")) == "Guide" and str(sub_active.get("text", "")) == "Hello!", "Events/active_subtitle_inside_window")
		_check(ctrl.get_active_subtitle(1.2).is_empty(), "Events/active_subtitle_outside_window")

		var received_events: Array[String] = []
		var received_subs: Array[String] = []
		ctrl.cutscene_event.connect(func(ev_n: String, _p: Dictionary) -> void: received_events.append(ev_n))
		ctrl.subtitle_changed.connect(func(sp: String, tx: String, _d: float) -> void: received_subs.append("%s:%s" % [sp, tx]))
		ctrl.start_playback()
		if ctrl.is_prewarming():
			ctrl.seek_deterministic(0.0)
			ctrl.resume_playback()
		ctrl.step_playback(0.05)
		ctrl.step_playback(0.05)
		_check(received_events.size() == 1 and received_events[0] == "subtitle", "Events/fires_subtitle_once")
		_check(received_subs.size() == 1 and received_subs[0] == "Guide:Hello!", "Events/emits_subtitle_changed")
		ctrl.set_paused(true)
		ctrl.set_paused(false)
		ctrl.resume_playback()
		_check(received_events.size() == 1, "Events/resume_does_not_double_fire")
		for _st_i in 12:
			ctrl.step_playback(0.05)
		_check(received_events.size() >= 2 and received_events.has("beat") and received_events.has("shake"), "Events/fires_signal_at_time", "got=%s" % str(received_events))
		var ev_count_before := received_events.size()
		ctrl.seek_deterministic(0.0)
		ctrl.resume_playback()
		_check(received_events.size() == ev_count_before + 1, "Events/seek_zero_resets_events", "count=%d" % received_events.size())

		# Camera DoF, deterministic SHAKE:, and event jump helpers
		var main_cam := ctrl.get_node_or_null("Cameras/MainCam") as Camera3D
		_check(main_cam != null and main_cam.attributes is CameraAttributesPractical and (main_cam.attributes as CameraAttributesPractical).dof_blur_far_enabled, "Camera/dof_attributes_applied")
		_check(ctrl.get_active_camera_shake(0.1) == Vector2.ZERO, "Shake/zero_before_window")
		var sh1 := ctrl.get_active_camera_shake(0.6)
		var sh2 := ctrl.get_active_camera_shake(0.6)
		_check(sh1.length() > 0.001 and sh1 == sh2, "Shake/deterministic_in_window", "sh=%s" % str(sh1))
		_check(ctrl.get_active_camera_shake(1.1) == Vector2.ZERO, "Shake/zero_after_window")
		ctrl.qa_mode = false
		ctrl.seek_deterministic(0.6)
		_check(main_cam != null and Vector2(main_cam.h_offset, main_cam.v_offset).length() > 0.001, "Shake/applies_camera_offset")
		ctrl.seek_deterministic(1.1)
		_check(main_cam != null and is_zero_approx(main_cam.h_offset) and is_zero_approx(main_cam.v_offset), "Shake/resets_camera_offset")
		_check(ctrl.get_events().size() == 3, "Events/get_events_count")
		_check(ctrl.jump_to_event("beat") and absf(ctrl.get_current_time() - 0.5) < 0.01, "Events/jump_to_event_found")
		_check(not ctrl.jump_to_event("does_not_exist"), "Events/jump_to_event_missing")

		ctrl.cleanup_and_free()
		await process_frame

		# Overlay event forwarding & subtitle panel lifecycle
		var ov_ps2 := load("res://Cutscenes/Runtime/CutsceneOverlay.tscn") as PackedScene
		if ov_ps2 != null:
			var ov2 := ov_ps2.instantiate() as CutsceneOverlay
			get_root().add_child(ov2)
			var ov_evs: Array[String] = []
			ov2.cutscene_event.connect(func(ev_n: String, _p: Dictionary) -> void: ov_evs.append(ev_n))
			_check(ov2.play_cutscene(ok_res.scene_path, "Synth_01"), "Overlay/plays_synth_scene")
			var ov_ctrl := ov2.get_controller()
			if ov_ctrl != null and ov_ctrl.is_prewarming():
				ov_ctrl.seek_deterministic(0.0)
				ov_ctrl.resume_playback()
			var sub_panel := ov2.get_node_or_null("SubtitlePanel") as Control
			_check(sub_panel != null and sub_panel.visible, "Overlay/subtitle_panel_visible")
			_check(ov_evs.size() >= 1 and ov_evs[0] == "subtitle", "Overlay/forwards_cutscene_event")
			ov2.set_letterbox(0.1)
			var lb_top := ov2.get_node_or_null("LetterboxTop") as ColorRect
			var lb_bot := ov2.get_node_or_null("LetterboxBottom") as ColorRect
			_check(lb_top != null and lb_bot != null and lb_top.visible and lb_bot.visible and is_equal_approx(lb_top.anchor_bottom, 0.1) and is_equal_approx(lb_bot.anchor_top, 0.9), "Overlay/letterbox_enable")
			ov2.set_letterbox(0.0)
			_check(lb_top != null and lb_bot != null and not lb_top.visible and not lb_bot.visible, "Overlay/letterbox_disable")
			ov2.clear_cutscene()
			_check(sub_panel != null and not sub_panel.visible, "Overlay/subtitle_panel_clears")
			ov2.free()
			await process_frame

	# 2. Negative spec validation (empty timeline + mutually exclusive props)
	var empty_spec := CutsceneSceneCompiler.CompileSpec.new()
	empty_spec.cutscene_id = "Synth_Empty"
	empty_spec.output_root = tmp_root
	var empty_res := compiler.compile(empty_spec)
	_check(not empty_res.ok and empty_res.has_error(&"INVALID_SPEC"), "Compiler/neg_empty_spec")

	var both_spec := CutsceneSceneCompiler.CompileSpec.new()
	both_spec.cutscene_id = "Synth_Both"
	both_spec.timeline = tl
	both_spec.props_scene = props_root
	both_spec.props_glb_path = "user://fake.glb"
	both_spec.output_root = tmp_root
	var both_res := compiler.compile(both_spec)
	_check(not both_res.ok and both_res.has_error(&"INVALID_SPEC"), "Compiler/neg_mutually_exclusive_props")

	# 3. Negative actor validation (blocks .tscn emission before packing)
	var bad_tl := tl.duplicate(true)
	bad_tl["actor_clip_tracks"] = [{"actor": "MissingHero", "library": "cutscene", "clip": "Idle", "start": 0.0, "end": 1.0}]
	var bad_spec := CutsceneSceneCompiler.CompileSpec.new()
	bad_spec.cutscene_id = "Synth_BadActor"
	bad_spec.timeline = bad_tl
	bad_spec.rules = {"default_material_mode": "pbr"}
	bad_spec.output_root = tmp_root
	var bad_res := compiler.compile(bad_spec)
	_check(not bad_res.ok and bad_res.scene_path.is_empty() and bad_res.has_error(&"VALIDATION_ACTOR_LIB_FAILED"), "Compiler/neg_missing_actor_blocks_pack")

	# 4. Negative budget gate (reuses spec + borrowed props_root safely)
	spec.max_tscn_bytes = 16
	var bud_res := compiler.compile(spec)
	_check(not bud_res.ok and bud_res.has_error(&"BUDGET_EXCEEDED") and bud_res.tscn_bytes > 16, "Compiler/neg_budget_exceeded")

	# Caller retains ownership and frees borrowed fixture; verify zero leaked orphan nodes
	props_root.free()
	_remove_dir_recursive(ProjectSettings.globalize_path(tmp_root))
	await process_frame
	var after_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_check(after_orphans <= before_orphans, "Compiler/zero_orphan_nodes", "before=%d after=%d" % [before_orphans, after_orphans])
