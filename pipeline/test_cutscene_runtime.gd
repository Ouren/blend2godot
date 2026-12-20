extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const CutsceneBoneRigScript = preload("res://Cutscenes/Runtime/CutsceneBoneRig.gd")
const CutsceneBoneAttScript = preload("res://Cutscenes/Runtime/Config/CutsceneBoneAttachment.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")
const CutsceneSceneValidator = preload("res://Tools/CutscenePipeline/cutscene_scene_validator.gd")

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

	# 2b. CutsceneMaterialCompiler (build-time rules, detection, MultiMesh & impostor cache, texture validation)
	var rules := CutsceneMaterialCompiler.load_rules()
	var mc := CutsceneMaterialCompiler.new()
	var mc_ok: bool = mc.init_from_dicts(rules, {}, true)
	_check(mc_ok, "Seam/MaterialCompiler_init")

	var first_cid := str(ids[0]) if not ids.is_empty() else "TestCutscene"
	var mm_cache := {}
	var ecat: Dictionary = rules.get("enemy_catalog", {})
	var m1: ShaderMaterial = null
	if not ecat.is_empty():
		var sp0 := str(ecat.keys()[0])
		var spec0: Dictionary = ecat[sp0]
		var vars0: Array = spec0.get("variants", [])
		var v0_name := str((vars0[0] as Dictionary).get("name", "")) if not vars0.is_empty() else ""
		var det_e: Dictionary = CutsceneMaterialCompiler.detect_enemy_species_and_texture(sp0, v0_name, rules)
		_check(str(det_e.get("kind", "")) == sp0 and str(det_e.get("variant", "")) == v0_name, "Seam/MaterialCompiler_enemy_detect")
		m1 = mc.get_or_create_multimesh_material(str(det_e.get("texture_path", "")), first_cid, mm_cache)
		var m2: ShaderMaterial = mc.get_or_create_multimesh_material(str(det_e.get("texture_path", "")), first_cid, mm_cache)
		_check(m1 != null and m1 == m2 and mm_cache.size() == 1, "Seam/MaterialCompiler_mm_cache_reuse")
		_check(CutsceneMaterialCompiler.get_enemy_impostor_cell(sp0, v0_name, rules) == int(spec0.get("atlas_row", 0)) * 4, "Seam/MaterialCompiler_impostor_cells")
		var imp_m: ShaderMaterial = mc.get_or_create_impostor_material(first_cid, mm_cache)
		_check(imp_m != null and mc.get_or_create_impostor_material(first_cid, mm_cache) == imp_m, "Seam/MaterialCompiler_impostor_mat_cache")
		var expected_imp_count := 0
		for ek in ecat.keys():
			expected_imp_count += ((ecat[ek] as Dictionary).get("variants", []) as Array).size()
		var imp_vars: Array[Dictionary] = CutsceneMaterialCompiler.get_impostor_variants(rules)
		_check(imp_vars.size() == expected_imp_count, "Seam/MaterialCompiler_impostor_variants", "got=%d exp=%d" % [imp_vars.size(), expected_imp_count])
	else:
		m1 = mc.get_or_create_multimesh_material("", first_cid, mm_cache)
		_check(m1 != null, "Seam/MaterialCompiler_mm_fallback")

	var ex_rules: Array = rules.get("exact_or_prefix_rules", [])
	if not ex_rules.is_empty():
		var r0 := ex_rules[0] as Dictionary
		var pat0 := str(r0.get("pattern", ""))
		var matched_r := CutsceneMaterialCompiler.match_exact_or_prefix_rule(str(r0.get("alt_node_equals", "")), pat0, rules)
		_check(str(matched_r.get("kind", "")) == str(r0.get("kind", "")), "Seam/MaterialCompiler_match_exact_or_prefix")

	var vfx_rules: Array = rules.get("vfx_overrides", [])
	if not vfx_rules.is_empty():
		var vr0 := vfx_rules[0] as Dictionary
		var vr_probe := str(vr0.get("exact", vr0.get("pattern", "")))
		var vfx_rule := CutsceneMaterialCompiler.match_vfx_override(vr_probe, rules, first_cid)
		_check(not vfx_rule.is_empty(), "Seam/MaterialCompiler_match_vfx")

	var fb_rules: Array = rules.get("texture_fallbacks", [])
	if not fb_rules.is_empty():
		var fb0 := fb_rules[0] as Dictionary
		var fb_rule := CutsceneMaterialCompiler.match_texture_fallback(str(fb0.get("alt_node_pattern", "")), str(fb0.get("pattern", "")), rules)
		_check(not str(fb_rule.get("path", "")).is_empty(), "Seam/MaterialCompiler_match_fallback")

	var bad_toon := mc.make_toon_material("", null, Color.BLACK, false)
	bad_toon.set_shader_parameter(&"use_base_tex", 1.0)
	bad_toon.set_shader_parameter(&"base_tex", null)
	_check(mc.validate_material_textures({"ok_mm": m1}), "Seam/MaterialCompiler_validate_pass")
	_check(not mc.validate_material_textures({"broken": bad_toon}), "Seam/MaterialCompiler_validate_fail")

	# MultiMesh 3x4 buffer stride parity check
	var test_mm := MultiMesh.new()
	test_mm.transform_format = MultiMesh.TRANSFORM_3D
	test_mm.use_custom_data = false
	test_mm.instance_count = 1
	var test_xf := Transform3D(Basis.from_euler(Vector3(0.2, 0.7, -0.3)).scaled(Vector3(1.5, 2.0, 0.8)), Vector3(4.0, -5.0, 6.0))
	test_mm.set_instance_transform(0, test_xf)
	var b := test_mm.buffer
	_check(b.size() == 12 and is_equal_approx(b[0], test_xf.basis.x.x) and is_equal_approx(b[3], test_xf.origin.x) and is_equal_approx(b[7], test_xf.origin.y) and is_equal_approx(b[11], test_xf.origin.z), "Seam/Crowd_3x4_buffer_layout")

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

	# 4. CutsceneMeshGeometry unit tests
	# Construct inside-out tetrahedron (positive signed volume) and verify fix flips winding to negative.
	var inv_verts := PackedVector3Array([
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, 1.0),
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 0.0),
		Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0),
		Vector3(0.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(1.0, 0.0, 0.0),
	])
	var inv_norms := PackedVector3Array()
	for _ni in inv_verts.size():
		inv_norms.append(Vector3.UP)
	var inv_mesh := ArrayMesh.new()
	var inv_arrs := []
	inv_arrs.resize(Mesh.ARRAY_MAX)
	inv_arrs[Mesh.ARRAY_VERTEX] = inv_verts
	inv_arrs[Mesh.ARRAY_NORMAL] = inv_norms
	inv_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, inv_arrs)
	var fixed_tet := CutsceneMeshGeometry.fix_negative_volume_mesh(inv_mesh, "TestTet")
	var fixed_v: PackedVector3Array = fixed_tet.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var fixed_sv := 0.0
	var fi := 0
	while fi + 2 < fixed_v.size():
		fixed_sv += fixed_v[fi].dot(fixed_v[fi + 1].cross(fixed_v[fi + 2])) / 6.0
		fi += 3
	_check(fixed_tet != inv_mesh and fixed_sv < -0.05, "Seam/MeshGeom_fix_negative_volume", "sv=%.4f" % fixed_sv)

	var neg_mesh := CutsceneMeshGeometry.negate_and_flip_mesh(fixed_tet)
	var neg_v: PackedVector3Array = neg_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	_check(neg_v.size() == fixed_v.size() and neg_v[0].is_equal_approx(-fixed_v[0]), "Seam/MeshGeom_negate_and_flip")
	_check(CutsceneMeshGeometry.mesh_fingerprint(fixed_tet) == CutsceneMeshGeometry.mesh_fingerprint(fixed_tet), "Seam/MeshGeom_fingerprint_stable")

	var raw_3x4 := [1.0, 0.0, 0.0, 2.5, 0.0, 1.0, 0.0, -1.5, 0.0, 0.0, 1.0, 4.0]
	var rt_xf := CutsceneMeshGeometry.xform_from_3x4(raw_3x4)
	var rt_buf := PackedFloat32Array()
	CutsceneMeshGeometry.append_transform_to_3x4(rt_buf, rt_xf)
	_check(rt_buf.size() == 12 and is_equal_approx(rt_buf[3], 2.5) and is_equal_approx(rt_buf[7], -1.5) and is_equal_approx(rt_buf[11], 4.0), "Seam/MeshGeom_3x4_roundtrip")

	var crowd_items := [{
		"times": [0.0, 0.05, 0.10],
		"pos": [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]],
		"rot": [[0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 1.0]],
		"scale": [[1.0, 1.0, 1.0], [1.0, 1.0, 1.0], [1.0, 1.0, 1.0]],
	}]
	var packed_c := CutsceneMeshGeometry.pack_crowd_anim_frames(crowd_items, "pose0", Vector3.ONE, 1.0, 0.5, Vector3.ZERO)
	_check((packed_c["kept_ts"] as PackedFloat32Array).size() == 2, "Seam/MeshGeom_pack_crowd_dedup")

	# 4b. Bug regression: PBR material fingerprint + batching preserves embedded materials
	var mat_red := StandardMaterial3D.new()
	mat_red.albedo_color = Color(1.0, 0.0, 0.0, 1.0)
	var mat_blue := StandardMaterial3D.new()
	mat_blue.albedo_color = Color(0.0, 0.0, 1.0, 1.0)
	var m_red := fixed_tet.duplicate() as ArrayMesh
	m_red.surface_set_material(0, mat_red)
	var m_blue := fixed_tet.duplicate() as ArrayMesh
	m_blue.surface_set_material(0, mat_blue)
	_check(CutsceneMeshGeometry.mesh_fingerprint(m_red) != CutsceneMeshGeometry.mesh_fingerprint(m_blue), "Seam/MeshGeom_fingerprint_pbr_differs")

	var tmp_batch_dir := "user://test_pbr_batch_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(tmp_batch_dir))
	ResourceSaver.save(m_red, tmp_batch_dir + "/m_red.res")
	ResourceSaver.save(m_blue, tmp_batch_dir + "/m_blue.res")
	var m_red_ld := ResourceLoader.load(tmp_batch_dir + "/m_red.res", "", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
	var m_blue_ld := ResourceLoader.load(tmp_batch_dir + "/m_blue.res", "", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
	var b_root := Node3D.new()
	var b_props := Node3D.new()
	b_props.name = "PropsVFX"
	var b_cams := Node3D.new()
	b_cams.name = "Cameras"
	b_root.add_child(b_props)
	b_root.add_child(b_cams)
	var b_holder := Node3D.new()
	b_holder.name = "Holder"
	b_props.add_child(b_holder)
	for bi_idx in 4:
		var bmi := MeshInstance3D.new()
		bmi.name = "Mixed_%d" % bi_idx
		bmi.mesh = m_red_ld if bi_idx < 2 else m_blue_ld
		b_holder.add_child(bmi)
	CutsceneMeshGeometry.batch_static_identical_children(b_props, b_cams, Animation.new(), CutsceneConfig.new(), b_root, "BatchTest", tmp_batch_dir)
	_check(b_holder.get_child_count() == 4, "Seam/MeshGeom_batch_keeps_distinct_pbr_separate", "count=%d" % b_holder.get_child_count())
	for bi_idx in 4:
		var smi := MeshInstance3D.new()
		smi.name = "Same_%d" % bi_idx
		smi.mesh = m_red_ld
		b_holder.add_child(smi)
	CutsceneMeshGeometry.batch_static_identical_children(b_props, b_cams, Animation.new(), CutsceneConfig.new(), b_root, "BatchSame", tmp_batch_dir)
	var batched_node := b_holder.get_node_or_null("Batched_01") as MeshInstance3D
	var batched_mat := batched_node.mesh.surface_get_material(0) as StandardMaterial3D if (batched_node != null and batched_node.mesh != null) else null
	_check(batched_node != null and batched_mat != null and batched_mat.albedo_color.r > 0.9, "Seam/MeshGeom_batch_preserves_embedded_pbr")
	b_root.free()

	# 4c. Bug regression: coincident open quads stay unflipped & non-indexed tangents stay aligned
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
	_check(CutsceneMeshGeometry.fix_negative_volume_mesh(dup_mesh, "DupOpenQuad") == dup_mesh, "Seam/MeshGeom_coincident_open_unflipped")

	var tan_dirs: Array[Vector3] = [Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(-1.0, 0.0, 0.0)]
	var tan_arr := PackedFloat32Array()
	for vi_t in inv_verts.size():
		var td: Vector3 = tan_dirs[vi_t % 3]
		tan_arr.append_array([td.x, td.y, td.z, 1.0])
	var inv_tan_arrs := []
	inv_tan_arrs.resize(Mesh.ARRAY_MAX)
	inv_tan_arrs[Mesh.ARRAY_VERTEX] = inv_verts
	inv_tan_arrs[Mesh.ARRAY_NORMAL] = inv_norms
	inv_tan_arrs[Mesh.ARRAY_TANGENT] = tan_arr
	var inv_tan_mesh := ArrayMesh.new()
	inv_tan_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, inv_tan_arrs)
	var fixed_tan_mesh := CutsceneMeshGeometry.fix_negative_volume_mesh(inv_tan_mesh, "InvTanTet")
	var fixed_tans: PackedFloat32Array = fixed_tan_mesh.surface_get_arrays(0)[Mesh.ARRAY_TANGENT]
	_check(fixed_tans[4] < -0.9 and fixed_tans[10] > 0.9, "Seam/MeshGeom_nonindexed_tangent_swap", "t4=%.3f t10=%.3f" % [fixed_tans[4], fixed_tans[10]])

	# 4d. Bug regression: build_actor_form_swaps works with empty visible_mesh_keywords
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
	var built_sw: Array[CutsceneMaterialSwap] = mc.build_actor_form_swaps(sw_root, sw_actor, "Base", "Hyper", 1.0, sw_cfg, {}, [])
	_check(built_sw.size() == 1, "Seam/MaterialCompiler_swap_empty_keywords", "got=%d" % built_sw.size())
	sw_root.free()

	# 4e. Bug regression: build_opacity_tracks supports BaseMaterial3D PBR alpha animation
	var op_root := Node3D.new()
	var op_mi := MeshInstance3D.new()
	op_mi.name = "FadeBox"
	op_mi.mesh = BoxMesh.new()
	var op_mat := StandardMaterial3D.new()
	op_mat.albedo_color = Color(0.2, 0.6, 0.9, 1.0)
	op_mi.set_surface_override_material(0, op_mat)
	op_root.add_child(op_mi)
	var op_anim := Animation.new()
	CutsceneTrackCompiler.build_opacity_tracks(
		{"MatPBR": "FadeBox:surface_material_override/0"},
		{"MatPBR": {"opacity_track": [[0.0, 1.0], [1.0, 0.25]]}},
		op_root,
		op_anim
	)
	var op_ti := op_anim.find_track(NodePath("FadeBox:surface_material_override/0:albedo_color"), Animation.TYPE_VALUE)
	var op_v1: Color = op_anim.track_get_key_value(op_ti, 1) if op_ti != -1 else Color.BLACK
	_check(op_ti != -1 and is_equal_approx(op_v1.r, 0.2) and is_equal_approx(op_v1.a, 0.25), "Seam/TrackComp_pbr_alpha_opacity_track")
	op_root.free()

	# 4f. Bug regression: CutsceneOverlay._input consumes echo key-repeat events of skip_actions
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

	# 5. CutsceneTrackCompiler unit tests
	var ts_tc := [1.0, 3.0]
	var vs_tc := [[0.0, 0.0, 0.0], [2.0, 4.0, 6.0]]
	_check(CutsceneTrackCompiler.sample_track_vec3(ts_tc, vs_tc, 0.0, Vector3.ONE).is_equal_approx(Vector3.ZERO), "Seam/TrackComp_vec3_clamp")
	_check(CutsceneTrackCompiler.sample_track_vec3(ts_tc, vs_tc, 2.0, Vector3.ZERO).is_equal_approx(Vector3(1.0, 2.0, 3.0)), "Seam/TrackComp_vec3_mid")
	_check(is_equal_approx(CutsceneTrackCompiler.sample_track_float(ts_tc, [10.0, 20.0], 2.0, 0.0), 15.0), "Seam/TrackComp_float_mid")
	_check(CutsceneTrackCompiler.is_sphere_in_frustum(Transform3D.IDENTITY, 45.0, 16.0 / 9.0, 100.0, Vector3(0.0, 0.0, -10.0), 1.0), "Seam/TrackComp_frustum_in")
	_check(not CutsceneTrackCompiler.is_sphere_in_frustum(Transform3D.IDENTITY, 45.0, 16.0 / 9.0, 100.0, Vector3(0.0, 0.0, 10.0), 1.0), "Seam/TrackComp_frustum_behind")

	var src_anim := Animation.new()
	var ti_s := src_anim.add_track(Animation.TYPE_SCALE_3D)
	src_anim.track_set_path(ti_s, NodePath("Dummy:scale"))
	src_anim.scale_track_insert_key(ti_s, 0.0, Vector3.ONE)
	var ti_p := src_anim.add_track(Animation.TYPE_POSITION_3D)
	src_anim.track_set_path(ti_p, NodePath("Dummy:position"))
	src_anim.position_track_insert_key(ti_p, 0.5, Vector3(1.0, 2.0, 3.0))
	_check(CutsceneTrackCompiler.is_identity_scale_track(src_anim, ti_s), "Seam/TrackComp_identity_scale_true")
	var dst_anim := Animation.new()
	CutsceneTrackCompiler.clone_track(src_anim, ti_p, dst_anim, NodePath("Moved"), 0.25, true)
	CutsceneTrackCompiler.clone_track(src_anim, ti_s, dst_anim, NodePath("Moved"), 0.0, true)
	_check(is_equal_approx(dst_anim.track_get_key_time(0, 0), 0.25), "Seam/TrackComp_clone_timeshift")
	CutsceneTrackCompiler.strip_identity_tracks(dst_anim)
	_check(dst_anim.get_track_count() == 1, "Seam/TrackComp_strip_identity")

	var vis_keys := CutsceneTrackCompiler.compute_crowd_frustum_vis_keys(
		[{"times": [0.0, 1.0], "pos": [[0.0, 0.0, -10.0], [0.0, 0.0, 50.0]]}],
		{"cameras": {"Cam": {"times": [0.0, 1.0], "pos": [[0, 0, 0], [0, 0, 0]], "rot": [[0, 0, 0, 1], [0, 0, 0, 1]], "fov": [45.0, 45.0]}}, "cuts": []},
		1.0
	)
	_check(vis_keys.size() >= 1 and bool(vis_keys[0][1]) == true, "Seam/TrackComp_crowd_frustum_vis")

	# 6. CutsceneSceneValidator unit tests
	var val_root := Node3D.new()
	var val_child := Node3D.new()
	val_child.name = "Moved"
	val_root.add_child(val_child)
	_check(CutsceneSceneValidator.validate_animation_tracks(val_root, dst_anim), "Seam/Validator_tracks_pass")
	var bad_anim := Animation.new()
	var bi := bad_anim.add_track(Animation.TYPE_POSITION_3D)
	bad_anim.track_set_path(bi, NodePath("DoesNotExist"))
	bad_anim.position_track_insert_key(bi, 0.0, Vector3.ZERO)
	_check(not CutsceneSceneValidator.validate_animation_tracks(val_root, bad_anim), "Seam/Validator_tracks_fail")
	val_root.free()
	_check(CutsceneSceneValidator.validate_scene_budgets("TestCid", 1024, 1024, 1024, 1024, 100000, 100000), "Seam/Validator_budget_pass")
	_check(not CutsceneSceneValidator.validate_scene_budgets("TestCid", 200000, 1024, 1024, 1024, 100000, 100000), "Seam/Validator_budget_fail")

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
