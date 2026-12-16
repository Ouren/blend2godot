extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")

const MAX_HEADLESS_P95_MS := 3.0
const MAX_GL_P95_MS := 8.0
const MAX_DRAW_CALLS := 65
const MAX_PRIMITIVES := 350000


func _initialize() -> void:
	_run()


func _count_active_rig_stats(ctrl: Node) -> Array[int]:
	var skels := 0
	var bones := 0
	var actors_dir := ctrl.get_node_or_null("Actors")
	if actors_dir == null:
		return [0, 0]
	for ac in actors_dir.get_children():
		if not (ac is Node3D) or not (ac as Node3D).is_visible_in_tree():
			continue
		var skel := ac.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null or not skel.is_visible_in_tree():
			continue
		var any_vis := false
		for ch in skel.get_children():
			if ch is MeshInstance3D and (ch as MeshInstance3D).visible:
				any_vis = true
				break
		if any_vis:
			skels += 1
			bones += skel.get_bone_count()
	return [skels, bones]


func _calc_percentiles(samples: PackedFloat64Array) -> Dictionary:
	if samples.is_empty():
		return {"avg": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
	var sorted := samples.duplicate()
	sorted.sort()
	var sum := 0.0
	for v in sorted:
		sum += v
	var n := sorted.size()
	var i95 := mini(n - 1, int(floor(float(n) * 0.95)))
	var i99 := mini(n - 1, int(floor(float(n) * 0.99)))
	return {
		"avg": sum / float(n),
		"p95": sorted[i95],
		"p99": sorted[i99],
		"max": sorted[n - 1],
	}


func _run() -> void:
	var mode := "opengl3"
	var do_check := false
	var target_ids: Array[String] = []
	var uargs := OS.get_cmdline_user_args()
	var i := 0
	while i < uargs.size():
		var a := str(uargs[i])
		if a == "--mode" and i + 1 < uargs.size():
			mode = str(uargs[i + 1]).to_lower()
			i += 2
			continue
		elif a == "--check":
			do_check = true
			i += 1
			continue
		elif not a.begins_with("-"):
			target_ids.append(a)
		i += 1

	if target_ids.is_empty():
		for cid in CutsceneCatalogScript.get_ids():
			target_ids.append(cid)

	if mode == "headless":
		OS.low_processor_usage_mode_sleep_usec = 0
	else:
		DisplayServer.window_set_size(Vector2i(1280, 720))
		get_root().size = Vector2i(1280, 720)
	await process_frame

	var any_fail := false
	for cid in target_ids:
		var path := CutsceneCatalogScript.scene_path_for(cid)
		var packed := load(path) as PackedScene
		if packed == null:
			printerr("PROFILE ERROR: Cannot load ", path)
			quit(1)
			return
		var ctrl := packed.instantiate() as CutsceneController
		if ctrl == null:
			printerr("PROFILE ERROR: Root is not CutsceneController in ", path)
			quit(1)
			return
		ctrl.qa_mode = (mode != "headless")
		ctrl.autostart = false
		get_root().add_child(ctrl)

		if mode == "headless":
			await process_frame
			var samples := PackedFloat64Array()
			var peak_skels := 0
			var peak_bones := 0
			var dur := ctrl.get_duration()
			for f in 120:
				var st_t := fmod(float(f) / 120.0 * dur, maxf(dur - 0.1, 0.1))
				var t0 := Time.get_ticks_usec()
				ctrl.seek_deterministic(st_t)
				ctrl.resume_playback()
				ctrl.step_playback(1.0 / 60.0)
				var dt_ms := float(Time.get_ticks_usec() - t0) / 1000.0
				samples.append(dt_ms)
				var rig_stats := _count_active_rig_stats(ctrl)
				peak_skels = maxi(peak_skels, rig_stats[0])
				peak_bones = maxi(peak_bones, rig_stats[1])
			var stats := _calc_percentiles(samples)
			print("PROFILE headless %s: avg=%.2fms p95=%.2fms p99=%.2fms max=%.2fms draws=0 tris=0 skels=%d bones=%d" % [
				cid, stats["avg"], stats["p95"], stats["p99"], stats["max"], peak_skels, peak_bones
			])
			if do_check and float(stats["p95"]) > MAX_HEADLESS_P95_MS:
				printerr("PERF CHECK FAIL (%s headless): p95=%.2fms > %.2fms" % [cid, stats["p95"], MAX_HEADLESS_P95_MS])
				any_fail = true
		else:
			ctrl.seek_deterministic(0.0)
			for _w in 10:
				await process_frame
			var dur := ctrl.get_duration()
			# Warm shader variants across the timeline (qa_mode disables ShaderPrewarmRig)
			for wfrac in [0.0, 0.25, 0.5, 0.75, 0.95]:
				ctrl.seek_deterministic(dur * wfrac)
				await process_frame
			var samples_gl := PackedFloat64Array()
			var peak_draws := 0
			var peak_tris := 0
			var peak_skels := 0
			var peak_bones := 0

			# Sweep across 45 evenly spaced timestamps for peak geometry / draw calls
			for s in 45:
				var st_t := (float(s) / 44.0) * dur
				ctrl.seek_deterministic(st_t)
				var t0 := Time.get_ticks_usec()
				await process_frame
				var dt_ms := float(Time.get_ticks_usec() - t0) / 1000.0
				samples_gl.append(dt_ms)
				var dc := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var pr := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				var rs := _count_active_rig_stats(ctrl)
				peak_draws = maxi(peak_draws, dc)
				peak_tris = maxi(peak_tris, pr)
				peak_skels = maxi(peak_skels, rs[0])
				peak_bones = maxi(peak_bones, rs[1])

			# Live 60 FPS stepping window around middle of cutscene
			ctrl.seek_deterministic(clampf(dur * 0.25, 0.0, maxf(dur - 1.5, 0.0)))
			ctrl.resume_playback()
			for _f in 60:
				var t0 := Time.get_ticks_usec()
				ctrl.step_playback(1.0 / 60.0)
				await process_frame
				var dt_ms := float(Time.get_ticks_usec() - t0) / 1000.0
				samples_gl.append(dt_ms)
				var dc := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var pr := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				var rs := _count_active_rig_stats(ctrl)
				peak_draws = maxi(peak_draws, dc)
				peak_tris = maxi(peak_tris, pr)
				peak_skels = maxi(peak_skels, rs[0])
				peak_bones = maxi(peak_bones, rs[1])

			var stats_gl := _calc_percentiles(samples_gl)
			print("PROFILE opengl3 %s: avg=%.2fms p95=%.2fms p99=%.2fms max=%.2fms draws=%d tris=%d skels=%d bones=%d" % [
				cid, stats_gl["avg"], stats_gl["p95"], stats_gl["p99"], stats_gl["max"],
				peak_draws, peak_tris, peak_skels, peak_bones
			])
			if do_check:
				if peak_tris > MAX_PRIMITIVES:
					printerr("PERF CHECK FAIL (%s opengl3): tris=%d > %d" % [cid, peak_tris, MAX_PRIMITIVES])
					any_fail = true
				if peak_draws > MAX_DRAW_CALLS:
					printerr("PERF CHECK FAIL (%s opengl3): draws=%d > %d" % [cid, peak_draws, MAX_DRAW_CALLS])
					any_fail = true
				if float(stats_gl["p95"]) > MAX_GL_P95_MS:
					printerr("PERF CHECK FAIL (%s opengl3): p95=%.2fms > %.2fms" % [cid, stats_gl["p95"], MAX_GL_P95_MS])
					any_fail = true

		ctrl.skip()
		ctrl.cleanup_and_free()
		await process_frame
		await process_frame

	OS.delay_msec(40)
	await process_frame
	quit(1 if any_fail else 0)
