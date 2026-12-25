@tool
extends RefCounted


static func clean_name(n: String) -> String:
	return n.replace(".", "_").replace(" ", "_")


static func quat_angle_rad(a: Quaternion, b: Quaternion) -> float:
	return 2.0 * acos(clampf(absf(a.dot(b)), 0.0, 1.0))


static func sample_track_vec3(times: Array, vals: Array, t: float, fallback: Vector3) -> Vector3:
	if times.is_empty() or vals.is_empty():
		return fallback
	var n := mini(times.size(), vals.size())
	if n == 1 or t <= float(times[0]):
		var v0: Array = vals[0]
		return Vector3(float(v0[0]), float(v0[1]), float(v0[2]))
	if t >= float(times[n - 1]):
		var vn: Array = vals[n - 1]
		return Vector3(float(vn[0]), float(vn[1]), float(vn[2]))
	for i in range(1, n):
		if t <= float(times[i]):
			var t0 := float(times[i - 1])
			var t1 := float(times[i])
			var alpha := clampf((t - t0) / maxf(t1 - t0, 0.00001), 0.0, 1.0)
			var va: Array = vals[i - 1]
			var vb: Array = vals[i]
			return Vector3(float(va[0]), float(va[1]), float(va[2])).lerp(Vector3(float(vb[0]), float(vb[1]), float(vb[2])), alpha)
	return fallback


static func sample_track_quat(times: Array, vals: Array, t: float, fallback: Quaternion) -> Quaternion:
	if times.is_empty() or vals.is_empty():
		return fallback
	var n := mini(times.size(), vals.size())
	if n == 1 or t <= float(times[0]):
		var q0: Array = vals[0]
		return Quaternion(float(q0[0]), float(q0[1]), float(q0[2]), float(q0[3])).normalized()
	if t >= float(times[n - 1]):
		var qn: Array = vals[n - 1]
		return Quaternion(float(qn[0]), float(qn[1]), float(qn[2]), float(qn[3])).normalized()
	for i in range(1, n):
		if t <= float(times[i]):
			var t0 := float(times[i - 1])
			var t1 := float(times[i])
			var alpha := clampf((t - t0) / maxf(t1 - t0, 0.00001), 0.0, 1.0)
			var qa: Array = vals[i - 1]
			var qb: Array = vals[i]
			var a := Quaternion(float(qa[0]), float(qa[1]), float(qa[2]), float(qa[3])).normalized()
			var b := Quaternion(float(qb[0]), float(qb[1]), float(qb[2]), float(qb[3])).normalized()
			return a.slerp(b, alpha)
	return fallback


static func sample_track_float(times: Array, vals: Array, t: float, fallback: float) -> float:
	if times.is_empty() or vals.is_empty():
		return fallback
	var n := mini(times.size(), vals.size())
	if n == 1 or t <= float(times[0]):
		return float(vals[0])
	if t >= float(times[n - 1]):
		return float(vals[n - 1])
	for i in range(1, n):
		if t <= float(times[i]):
			var t0 := float(times[i - 1])
			var t1 := float(times[i])
			var alpha := clampf((t - t0) / maxf(t1 - t0, 0.00001), 0.0, 1.0)
			return lerpf(float(vals[i - 1]), float(vals[i]), alpha)
	return fallback


static func eval_panim_xform(panim: Dictionary, t: float) -> Transform3D:
	if panim.is_empty():
		return Transform3D.IDENTITY
	var times: Array = panim.get("times", [])
	var pos := sample_track_vec3(times, panim.get("pos", []), t, Vector3.ZERO)
	var rot := sample_track_quat(times, panim.get("rot", []), t, Quaternion.IDENTITY)
	var scl := sample_track_vec3(times, panim.get("scale", []), t, Vector3.ONE)
	return Transform3D(Basis(rot) * Basis.from_scale(scl), pos)


static func is_visible_at(vt: Array, t: float) -> bool:
	if vt.is_empty():
		return true
	var val := bool(vt[0][1])
	for kv in vt:
		if float(kv[0]) <= t + 0.0001:
			val = bool(kv[1])
		else:
			break
	return val


static func is_sphere_in_frustum(cam_xform: Transform3D, vfov_deg: float, aspect: float, far_d: float, center: Vector3, radius: float) -> bool:
	var local := cam_xform.affine_inverse() * center
	var z := -local.z
	if z + radius < 0.05 or z - radius > far_d:
		return false
	var half_h := maxf(z, 0.05) * tan(deg_to_rad(vfov_deg) * 0.5) * 1.40
	var half_w := half_h * aspect
	return absf(local.x) <= half_w + radius and absf(local.y) <= half_h + radius


static func is_identity_scale_track(anim: Animation, idx: int) -> bool:
	if anim.track_get_type(idx) != Animation.TYPE_SCALE_3D:
		return false
	var kc := anim.track_get_key_count(idx)
	if kc == 0:
		return true
	for k in kc:
		var v: Vector3 = anim.track_get_key_value(idx, k)
		if v.distance_to(Vector3.ONE) > 0.005:
			return false
	return true


static func strip_identity_tracks(anim: Animation) -> void:
	for i in range(anim.get_track_count() - 1, -1, -1):
		var kc := anim.track_get_key_count(i)
		if kc == 0 or is_identity_scale_track(anim, i):
			anim.remove_track(i)


static func clone_track(
	src: Animation,
	src_idx: int,
	dst: Animation,
	dst_path: NodePath,
	time_shift: float = 0.0,
	preserve_loop_wrap: bool = false
) -> int:
	var ttype := src.track_get_type(src_idx)
	var existing := dst.find_track(dst_path, ttype)
	if existing != -1:
		return existing
	var ti := dst.add_track(ttype)
	dst.track_set_path(ti, dst_path)
	dst.track_set_interpolation_type(ti, src.track_get_interpolation_type(src_idx))
	if preserve_loop_wrap:
		dst.track_set_interpolation_loop_wrap(ti, src.track_get_interpolation_loop_wrap(src_idx))
	var k_cnt := src.track_get_key_count(src_idx)
	for k in k_cnt:
		dst.track_insert_key(
			ti,
			maxf(0.0, src.track_get_key_time(src_idx, k) - time_shift),
			src.track_get_key_value(src_idx, k),
			src.track_get_key_transition(src_idx, k)
		)
	return ti


static func copy_prop_tracks(
	src: Animation,
	dst: Animation,
	prop_node_map: Dictionary,
	clean_to_raw: Dictionary,
	root: Node3D,
	skip_xform_nodes: Dictionary = {},
	time_shift: float = 0.0
) -> void:
	for i in src.get_track_count():
		var path_str := str(src.track_get_path(i))
		var colon_idx := path_str.find(":")
		var node_part := path_str.substr(0, colon_idx) if colon_idx != -1 else path_str
		var prop_part := path_str.substr(colon_idx + 1) if colon_idx != -1 else ""
		var leaf := node_part.get_file()
		var key_leaf := leaf if prop_node_map.has(leaf) else str(clean_to_raw.get(leaf, ""))
		if not prop_node_map.has(key_leaf):
			continue
		var rel_path: String = prop_node_map[key_leaf]
		var ttype := src.track_get_type(i)
		if skip_xform_nodes.has(rel_path) and ttype in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D]:
			continue
		var full_np := NodePath("%s:%s" % [rel_path, prop_part]) if not prop_part.is_empty() else NodePath(rel_path)
		if root.get_node_or_null(NodePath(rel_path)) == null:
			continue
		clone_track(src, i, dst, full_np, time_shift)


static func write_pos_rot_tracks(anim: Animation, node_path: String, samp: Dictionary) -> void:
	var times: Array = samp.get("times", [])
	if times.is_empty():
		return
	var ti_p := anim.add_track(Animation.TYPE_POSITION_3D)
	anim.track_set_path(ti_p, NodePath(node_path))
	var ti_r := anim.add_track(Animation.TYPE_ROTATION_3D)
	anim.track_set_path(ti_r, NodePath(node_path))
	var poss: Array = samp["pos"]
	var rots: Array = samp["rot"]
	for k in times.size():
		var t := float(times[k])
		var p: Array = poss[k]
		var r: Array = rots[k]
		anim.position_track_insert_key(ti_p, t, Vector3(float(p[0]), float(p[1]), float(p[2])))
		anim.rotation_track_insert_key(ti_r, t, Quaternion(float(r[0]), float(r[1]), float(r[2]), float(r[3])).normalized())


static func write_transform_tracks(anim: Animation, node_path: String, samp: Dictionary) -> void:
	var times: Array = samp.get("times", [])
	if times.is_empty():
		return
	var ti_p := anim.add_track(Animation.TYPE_POSITION_3D)
	anim.track_set_path(ti_p, NodePath(node_path))
	var ti_r := anim.add_track(Animation.TYPE_ROTATION_3D)
	anim.track_set_path(ti_r, NodePath(node_path))
	var ti_s := anim.add_track(Animation.TYPE_SCALE_3D)
	anim.track_set_path(ti_s, NodePath(node_path))

	var poss: Array = samp["pos"]
	var rots: Array = samp["rot"]
	var scls: Array = samp["scale"]
	for k in times.size():
		var t := float(times[k])
		var p: Array = poss[k]
		var r: Array = rots[k]
		var s: Array = scls[k]
		anim.position_track_insert_key(ti_p, t, Vector3(float(p[0]), float(p[1]), float(p[2])))
		anim.rotation_track_insert_key(ti_r, t, Quaternion(float(r[0]), float(r[1]), float(r[2]), float(r[3])).normalized())
		anim.scale_track_insert_key(ti_s, t, Vector3(float(s[0]), float(s[1]), float(s[2])))


static func build_cameras(cam_meta: Dictionary, cams_dir: Node3D, root: Node3D, cam_anim: Animation) -> Dictionary:
	var tracks: Dictionary = cam_meta.get("cameras", {})
	var cuts: Array = cam_meta.get("cuts", [])
	var cam_nodes: Dictionary = {}

	var first_cam := ""
	if cuts.size() > 0:
		first_cam = str(cuts[0]["camera"])

	const POS_EPS := 0.00001
	const ROT_EPS := 0.00001
	const FOV_EPS := 0.0001

	for raw_name in tracks.keys():
		var data: Dictionary = tracks[raw_name]
		var clean := clean_name(str(raw_name))
		var times: Array = data["times"]
		var poss: Array = data["pos"]
		var rots: Array = data["rot"]
		var fovs: Array = data["fov"]
		var cam := Camera3D.new()
		cam.name = clean
		cam.keep_aspect = Camera3D.KEEP_HEIGHT
		cam.near = maxf(float(data.get("near", 0.1)), 0.05)
		cam.far = maxf(float(data.get("far", 5000.0)), 5000.0)
		cam.current = (str(raw_name) == first_cam)
		var fov0 := float(fovs[0]) if fovs.size() > 0 else 44.0959
		var shift_x := float(data.get("shift_x", 0.0))
		var shift_y := float(data.get("shift_y", 0.0))
		if absf(shift_x) > 0.00001 or absf(shift_y) > 0.00001:
			var aspect := float(data.get("aspect", 16.0 / 9.0))
			var h_near := 2.0 * cam.near * tan(deg_to_rad(fov0) * 0.5)
			var w_near := h_near * aspect
			cam.projection = Camera3D.PROJECTION_FRUSTUM
			cam.size = h_near
			cam.frustum_offset = Vector2(shift_x * w_near, shift_y * w_near)
		else:
			cam.projection = Camera3D.PROJECTION_PERSPECTIVE
			cam.fov = fov0
		if poss.size() > 0:
			var p0: Array = poss[0]
			cam.position = Vector3(float(p0[0]), float(p0[1]), float(p0[2]))
		if rots.size() > 0:
			var r0: Array = rots[0]
			cam.quaternion = Quaternion(float(r0[0]), float(r0[1]), float(r0[2]), float(r0[3])).normalized()
		var dof_v: Variant = data.get("dof", {})
		if dof_v is Dictionary and bool((dof_v as Dictionary).get("enabled", false)):
			var dof := dof_v as Dictionary
			var ca := CameraAttributesPractical.new()
			var fdist := maxf(float(dof.get("focus_distance", 10.0)), 0.1)
			var fstop := maxf(float(dof.get("fstop", 2.8)), 0.7)
			ca.dof_blur_far_enabled = true
			ca.dof_blur_far_distance = fdist
			ca.dof_blur_far_transition = maxf(fdist * 0.5, 1.0)
			ca.dof_blur_amount = clampf(0.12 / fstop, 0.02, 0.25)
			cam.attributes = ca
		cams_dir.add_child(cam)
		cam.owner = root
		cam_nodes[str(raw_name)] = cam

		if times.size() <= 1:
			continue

		var pos_vecs: Array[Vector3] = []
		var rot_quats: Array[Quaternion] = []
		var pos_changes := false
		var rot_changes := false
		var fov_changes := false
		for k in times.size():
			var pk: Array = poss[k]
			var rk: Array = rots[k]
			var pv := Vector3(float(pk[0]), float(pk[1]), float(pk[2]))
			var rq := Quaternion(float(rk[0]), float(rk[1]), float(rk[2]), float(rk[3])).normalized()
			pos_vecs.append(pv)
			rot_quats.append(rq)
			if k > 0:
				if pv.distance_to(pos_vecs[0]) > POS_EPS:
					pos_changes = true
				if quat_angle_rad(rq, rot_quats[0]) > ROT_EPS:
					rot_changes = true
				if absf(float(fovs[k]) - fov0) > FOV_EPS:
					fov_changes = true

		if pos_changes:
			var ti_pos := cam_anim.add_track(Animation.TYPE_POSITION_3D)
			cam_anim.track_set_path(ti_pos, NodePath(clean))
			var last_p := pos_vecs[0]
			for k in times.size():
				var cur_p := pos_vecs[k]
				var keep := (k == 0) or (k == times.size() - 1) or (cur_p.distance_to(last_p) > POS_EPS) or (cur_p.distance_to(pos_vecs[k + 1]) > POS_EPS)
				if keep:
					cam_anim.position_track_insert_key(ti_pos, float(times[k]), cur_p)
					last_p = cur_p

		if rot_changes:
			var ti_rot := cam_anim.add_track(Animation.TYPE_ROTATION_3D)
			cam_anim.track_set_path(ti_rot, NodePath(clean))
			var last_r := rot_quats[0]
			for k in times.size():
				var cur_r := rot_quats[k]
				var keep := (k == 0) or (k == times.size() - 1) or (quat_angle_rad(cur_r, last_r) > ROT_EPS) or (quat_angle_rad(cur_r, rot_quats[k + 1]) > ROT_EPS)
				if keep:
					cam_anim.rotation_track_insert_key(ti_rot, float(times[k]), cur_r)
					last_r = cur_r

		if fov_changes and cam.projection == Camera3D.PROJECTION_PERSPECTIVE:
			var ti_fov := cam_anim.add_track(Animation.TYPE_VALUE)
			cam_anim.track_set_path(ti_fov, NodePath(clean + ":fov"))
			var last_f := float(fovs[0])
			for k in times.size():
				var cur_f := float(fovs[k])
				var keep := (k == 0) or (k == times.size() - 1) or (absf(cur_f - last_f) > FOV_EPS) or (absf(cur_f - float(fovs[k + 1])) > FOV_EPS)
				if keep:
					cam_anim.track_insert_key(ti_fov, float(times[k]), cur_f)
					last_f = cur_f

	for raw_name in cam_nodes.keys():
		var cam_obj: Camera3D = cam_nodes[raw_name]
		var ti_cur := cam_anim.add_track(Animation.TYPE_VALUE)
		cam_anim.track_set_path(ti_cur, NodePath("%s:current" % cam_obj.name))
		cam_anim.value_track_set_update_mode(ti_cur, Animation.UPDATE_DISCRETE)
		cam_anim.track_set_interpolation_type(ti_cur, Animation.INTERPOLATION_NEAREST)
		if cuts.is_empty():
			cam_anim.track_insert_key(ti_cur, 0.0, true)
		else:
			var prev: bool = (raw_name == first_cam)
			cam_anim.track_insert_key(ti_cur, 0.0, prev)
			for c in cuts:
				var ct := float(c["time"])
				var active: bool = (str(c["camera"]) == raw_name)
				if ct > 0.0001 and active != prev:
					cam_anim.track_insert_key(ti_cur, ct, active)
					prev = active

	return cam_nodes


static func build_lights(lights: Array, lights_dir: Node3D, root: Node3D, anim: Animation) -> void:
	var count := 0
	for ldata in lights:
		if count >= 3:
			break
		count += 1
		var ltype := str(ldata.get("type", "SUN"))
		var clean := clean_name(str(ldata.get("name", "Light_%d" % count)))
		var col_a: Array = ldata.get("color", [1.0, 1.0, 1.0])
		var col := Color(float(col_a[0]), float(col_a[1]), float(col_a[2]))
		var lnode: Light3D
		if ltype == "SUN":
			var dl := DirectionalLight3D.new()
			dl.shadow_enabled = false
			lnode = dl
		elif ltype == "SPOT":
			var sl := SpotLight3D.new()
			sl.spot_range = 600.0
			sl.spot_attenuation = 1.5
			sl.spot_angle = clampf(float(ldata.get("spot_deg", 45.0)) * 0.5, 1.0, 89.0)
			sl.shadow_enabled = false
			lnode = sl
		else:
			var pl := OmniLight3D.new()
			pl.omni_range = 600.0
			pl.shadow_enabled = false
			lnode = pl
		lnode.name = clean
		lnode.light_color = col
		var energies: Array = ldata.get("energy", [1.0])
		lnode.light_energy = float(energies[0])
		lights_dir.add_child(lnode)
		lnode.owner = root

		var times: Array = ldata.get("times", [0.0])
		var poss: Array = ldata.get("pos", [[0, 10, 0]])
		var rots: Array = ldata.get("rot", [[0, 0, 0, 1]])
		var p0: Array = poss[0]
		var r0: Array = rots[0]
		lnode.position = Vector3(float(p0[0]), float(p0[1]), float(p0[2]))
		lnode.quaternion = Quaternion(float(r0[0]), float(r0[1]), float(r0[2]), float(r0[3])).normalized()

		if times.size() > 1:
			var rel := "Lights/" + clean
			var ti_p := anim.add_track(Animation.TYPE_POSITION_3D)
			anim.track_set_path(ti_p, NodePath(rel))
			var ti_r := anim.add_track(Animation.TYPE_ROTATION_3D)
			anim.track_set_path(ti_r, NodePath(rel))
			var ti_e := anim.add_track(Animation.TYPE_VALUE)
			anim.track_set_path(ti_e, NodePath(rel + ":light_energy"))
			for k in times.size():
				var t := float(times[k])
				var pk: Array = poss[k]
				var rk: Array = rots[k]
				anim.position_track_insert_key(ti_p, t, Vector3(float(pk[0]), float(pk[1]), float(pk[2])))
				anim.rotation_track_insert_key(ti_r, t, Quaternion(float(rk[0]), float(rk[1]), float(rk[2]), float(rk[3])).normalized())
				anim.track_insert_key(ti_e, t, float(energies[k]))


static func build_visibility_tracks(
	vis_dict: Dictionary,
	vis_parents: Dictionary,
	_clean_to_raw: Dictionary,
	actor_nodes: Dictionary,
	prop_node_map: Dictionary,
	root: Node3D,
	anim: Animation,
	actor_cfgs: Dictionary = {}
) -> void:
	var merged: Dictionary = {}
	for raw_name in vis_dict.keys():
		var keys: Array = vis_dict[raw_name]
		if keys.is_empty():
			continue
		var parent_raw := str(vis_parents.get(raw_name, ""))
		var ac_clean := clean_name(parent_raw) if not parent_raw.is_empty() else ""
		var is_actor_energy_vis := false
		if keys.size() == 1 and bool(keys[0][1]):
			var ac_check: CutsceneActorConfig = actor_cfgs.get(ac_clean) as CutsceneActorConfig if not ac_clean.is_empty() else null
			if ac_check != null:
				is_actor_energy_vis = CutsceneShading._matches_any_keyword(String(raw_name), ac_check.energy_mesh_keywords)
			else:
				for ac_v in actor_cfgs.values():
					var ac_any := ac_v as CutsceneActorConfig
					if ac_any != null and CutsceneShading._matches_any_keyword(String(raw_name), ac_any.energy_mesh_keywords):
						is_actor_energy_vis = true
						break
		var is_single_hidden: bool = (keys.size() == 1 and not bool(keys[0][1]))
		if keys.size() <= 1 and not is_single_hidden and not is_actor_energy_vis:
			continue

		var clean := clean_name(str(raw_name))
		var target_paths: Array[String] = []
		if prop_node_map.has(clean):
			target_paths.append(str(prop_node_map[clean]))
		else:
			var candidate_actors: Array = [ac_clean] if (not ac_clean.is_empty() and actor_nodes.has(ac_clean)) else actor_nodes.keys()
			var base_mesh_name := str(raw_name).split(".")[0]
			for ac in candidate_actors:
				var ainst: Node3D = actor_nodes[ac]
				var found := ainst.find_child(clean, true, false)
				if found == null:
					found = ainst.find_child(base_mesh_name, true, false)
				if found != null:
					target_paths.append(str(root.get_path_to(found)))

		for tp in target_paths:
			if not merged.has(tp):
				merged[tp] = []
			(merged[tp] as Array).append(keys)

	for tp in merged.keys():
		var streams: Array = merged[tp]
		if streams.size() == 1 and (streams[0] as Array).size() == 1:
			var n := root.get_node_or_null(NodePath(str(tp))) as Node3D
			if n != null:
				var v0 := bool(streams[0][0][1])
				n.visible = v0
				var np1 := NodePath(str(tp) + ":visible")
				var ti1 := anim.add_track(Animation.TYPE_VALUE)
				anim.track_set_path(ti1, np1)
				anim.value_track_set_update_mode(ti1, Animation.UPDATE_DISCRETE)
				anim.track_set_interpolation_type(ti1, Animation.INTERPOLATION_NEAREST)
				anim.track_insert_key(ti1, float(streams[0][0][0]), v0)
			continue

		var np := NodePath(str(tp) + ":visible")
		var ti := anim.add_track(Animation.TYPE_VALUE)
		anim.track_set_path(ti, np)
		anim.value_track_set_update_mode(ti, Animation.UPDATE_DISCRETE)
		anim.track_set_interpolation_type(ti, Animation.INTERPOLATION_NEAREST)
		if streams.size() == 1:
			for kv in streams[0]:
				anim.track_insert_key(ti, float(kv[0]), bool(kv[1]))
		else:
			var all_t: Array[float] = []
			for st in streams:
				for kv in st:
					var ft := float(kv[0])
					if not all_t.has(ft):
						all_t.append(ft)
			all_t.sort()
			for ft in all_t:
				var any_on := false
				for st in streams:
					var val := false
					for kv in st:
						if float(kv[0]) <= ft + 0.0001:
							val = bool(kv[1])
						else:
							break
					if val:
						any_on = true
						break
				anim.track_insert_key(ti, ft, any_on)


static func _color_from_arr(a: Array, fallback: Color = Color.WHITE) -> Color:
	if a.size() < 3:
		return fallback
	var al := float(a[3]) if a.size() > 3 else 1.0
	return Color(float(a[0]), float(a[1]), float(a[2]), al)


static func build_fade_tracks(
	_fade_objs: Array,
	mats_meta: Dictionary,
	fade_rect: ColorRect,
	anim: Animation,
	rules: Dictionary,
	manifests: Dictionary,
	cid: String = ""
) -> void:
	var fade_mat_keys: Array = rules.get("flash_fade_materials", ["White", "White_Fide", "White_Fide.001"])
	var active_tracks: Array = []
	for mk_v in fade_mat_keys:
		var mk := str(mk_v)
		if mats_meta.has(mk):
			var ft: Array = mats_meta[mk].get("opacity_track", mats_meta[mk].get("fade_track", []))
			if ft.size() > 0:
				var has_visible_flash := false
				for kv in ft:
					if float(kv[1]) > 0.01:
						has_visible_flash = true
						break
				if has_visible_flash:
					var fc_arr: Array = mats_meta[mk].get("fade_color", [1.0, 1.0, 1.0, 1.0])
					active_tracks.append({"keys": ft, "color": _color_from_arr(fc_arr, Color.WHITE)})
	if active_tracks.is_empty():
		var mf: Dictionary = manifests.get(cid, {})
		var cft: Array = mf.get("custom_fade_track", [])
		if not cft.is_empty():
			var cfc := _color_from_arr(mf.get("custom_fade_color", [1.0, 1.0, 1.0, 1.0]), Color(1.0, 1.0, 1.0, 1.0))
			var ti_c := anim.add_track(Animation.TYPE_VALUE)
			anim.track_set_path(ti_c, NodePath("FadeLayer/FadeRect:color"))
			for kv in cft:
				anim.track_insert_key(ti_c, float(kv[0]), Color(cfc.r, cfc.g, cfc.b, clampf(float(kv[1]), 0.0, 1.0)))
			var a0 := clampf(float(cft[0][1]), 0.0, 1.0)
			fade_rect.color = Color(cfc.r, cfc.g, cfc.b, a0)
			return
		fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)
		return
	var ti := anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(ti, NodePath("FadeLayer/FadeRect:color"))
	var chosen: Dictionary = active_tracks[0]
	var base_c: Color = chosen["color"]
	if base_c.r > 0.9 and base_c.g > 0.9 and base_c.b > 0.9:
		base_c = Color(1.0, 1.0, 1.0, 1.0)
	elif base_c.get_luminance() < 0.1:
		base_c = Color(0.0, 0.0, 0.0, 1.0)
	elif base_c.r > 0.85 and base_c.g > 0.75 and base_c.b < 0.25:
		base_c = Color(0.99, 0.92, 0.16, 1.0)
	var fade_gamma := float((manifests.get(cid, {}) as Dictionary).get("fade_gamma", 0.56))
	for kv in chosen["keys"]:
		var raw_a := clampf(float(kv[1]), 0.0, 1.0)
		var a := clampf(pow(raw_a, fade_gamma), 0.0, 1.0) if raw_a > 0.0 else 0.0
		anim.track_insert_key(ti, float(kv[0]), Color(base_c.r, base_c.g, base_c.b, a))
	fade_rect.color = Color(base_c.r, base_c.g, base_c.b, 0.0)


static func build_opacity_tracks(
	targets: Dictionary,
	mats_meta: Dictionary,
	root: Node3D,
	anim: Animation,
	vfx_opacity_scales: Dictionary = {}
) -> void:
	for mname in targets.keys():
		if not mats_meta.has(mname):
			continue
		var ot: Array = mats_meta[mname].get("opacity_track", [])
		var dt: Array = mats_meta[mname].get("dissolve_track", [])
		if ot.size() <= 1 and dt.size() <= 1:
			continue
		var target_str := str(targets[mname])
		var parts := target_str.split(":")
		var mi_rel := parts[0]
		var surf_idx := int(parts[1].get_file()) if parts.size() > 1 else 0
		var mi_node := root.get_node_or_null(NodePath(mi_rel)) as MeshInstance3D
		if mi_node == null:
			continue
		var scale_f := float(vfx_opacity_scales.get(mname, mats_meta[mname].get("vfx_opacity_scale", 1.0)))
		var raw_mat := mi_node.get_surface_override_material(surf_idx)
		var sm := raw_mat as ShaderMaterial
		if sm == null and raw_mat is BaseMaterial3D:
			if ot.size() > 1:
				var bm := raw_mat as BaseMaterial3D
				var base_col := bm.albedo_color
				var ti_bm := anim.add_track(Animation.TYPE_VALUE)
				anim.track_set_path(ti_bm, NodePath(target_str + ":albedo_color"))
				for kv in ot:
					anim.track_insert_key(ti_bm, float(kv[0]), Color(base_col.r, base_col.g, base_col.b, clampf(float(kv[1]), 0.0, 1.0)))
			continue
		var base_opac := 1.0
		if sm != null:
			var add_p = sm.get_shader_parameter(&"additive_mix")
			if add_p != null and float(add_p) > 0.5:
				scale_f *= float(mats_meta[mname].get("additive_opacity_scale", 1.0))
			var op_p = sm.get_shader_parameter(&"opacity")
			if op_p != null:
				base_opac = float(op_p)
		if ot.size() > 1:
			var ti := anim.add_track(Animation.TYPE_VALUE)
			anim.track_set_path(ti, NodePath(target_str + ":shader_parameter/opacity"))
			for kv in ot:
				anim.track_insert_key(ti, float(kv[0]), clampf(float(kv[1]) * scale_f, 0.0, 1.0))
		if dt.size() > 1:
			var ti_d := anim.add_track(Animation.TYPE_VALUE)
			anim.track_set_path(ti_d, NodePath(target_str + ":shader_parameter/dissolve_cutoff"))
			for kv in dt:
				var dv := float(kv[1])
				anim.track_insert_key(ti_d, float(kv[0]), clampf((dv - 0.34) / 0.56, -0.20, 1.05))
			if ot.size() <= 1:
				var ti_do := anim.add_track(Animation.TYPE_VALUE)
				anim.track_set_path(ti_do, NodePath(target_str + ":shader_parameter/opacity"))
				for kv in dt:
					var dv2 := float(kv[1])
					var fade_tail := clampf((0.94 - dv2) / 0.22, 0.0, 1.0)
					anim.track_insert_key(ti_do, float(kv[0]), clampf(base_opac * fade_tail, 0.0, 1.0))


static func build_cam_samples_for_geonodes(cam_meta: Dictionary) -> Array:
	var cam_tracks: Dictionary = cam_meta.get("cameras", {})
	var cuts: Array = cam_meta.get("cuts", [])
	if cam_tracks.is_empty():
		return []
	var max_t := 0.0
	for cn in cam_tracks.keys():
		var ts: Array = cam_tracks[cn].get("times", [])
		if not ts.is_empty():
			max_t = maxf(max_t, float(ts[ts.size() - 1]))
	var first_cam := str(cuts[0].get("camera", "")) if not cuts.is_empty() else str(cam_tracks.keys()[0])
	var samples: Array = []
	var step := maxf(max_t / 40.0, 0.25)
	var cur_t := 0.0
	while cur_t <= max_t + 0.001:
		var cam_name := first_cam
		for c in cuts:
			if float(c.get("time", 0.0)) <= cur_t + 0.0001:
				cam_name = str(c.get("camera", cam_name))
		var cd: Dictionary = cam_tracks.get(cam_name, {})
		if not cd.is_empty():
			var cpos := sample_track_vec3(cd.get("times", []), cd.get("pos", []), cur_t, Vector3.ZERO)
			var cfov := sample_track_float(cd.get("times", []), cd.get("fov", []), cur_t, 45.0)
			samples.append({"t": cur_t, "cpos": cpos, "tan_half": tan(deg_to_rad(cfov) * 0.5)})
		cur_t += step
	return samples


static func compute_crowd_frustum_vis_keys(g_items: Array, cam_meta: Dictionary, rad_est: float) -> Array:
	if cam_meta.is_empty() or g_items.is_empty():
		return []
	var cam_tracks: Dictionary = cam_meta.get("cameras", {})
	var cuts: Array = cam_meta.get("cuts", [])
	if cam_tracks.is_empty():
		return []
	var first_cam := str(cuts[0].get("camera", "")) if not cuts.is_empty() else str(cam_tracks.keys()[0])
	var sample_ts: Array = g_items[0].get("times", [])
	if sample_ts.is_empty():
		return []
	var vis_arr: Array[bool] = []
	for tv in sample_ts:
		var t := float(tv)
		var cam_name := first_cam
		for c in cuts:
			if float(c.get("time", 0.0)) <= t + 0.0001:
				cam_name = str(c.get("camera", cam_name))
		var cd: Dictionary = cam_tracks.get(cam_name, {})
		var cpos := sample_track_vec3(cd.get("times", []), cd.get("pos", []), t, Vector3.ZERO)
		var crot := sample_track_quat(cd.get("times", []), cd.get("rot", []), t, Quaternion.IDENTITY)
		var cfov := sample_track_float(cd.get("times", []), cd.get("fov", []), t, 45.0)
		var tan_y := tan(deg_to_rad(cfov) * 0.5) * 1.18
		var tan_x := tan_y * (16.0 / 9.0)
		var cam_inv := Transform3D(Basis(crot), cpos).affine_inverse()
		var any_vis := false
		for item in g_items:
			var p := sample_track_vec3(item.get("times", []), item.get("pos", []), t, Vector3.ZERO)
			var lp := cam_inv * p
			var depth := -lp.z
			if depth > -rad_est - 1.0 and depth < 130.0:
				var d_eff := maxf(depth, 0.5)
				if absf(lp.y) <= d_eff * tan_y + rad_est + 1.5 and absf(lp.x) <= d_eff * tan_x + rad_est + 1.5:
					any_vis = true
					break
		vis_arr.append(any_vis)
	# Dilate visibility by 1 sample step (~0.13s) to eliminate pop-in on fast cuts
	var vis_keys: Array = []
	var prev_v := false
	var has_prev := false
	for i in sample_ts.size():
		var av := vis_arr[i] or (i > 0 and vis_arr[i - 1]) or (i + 1 < vis_arr.size() and vis_arr[i + 1])
		if not has_prev or av != prev_v:
			vis_keys.append([float(sample_ts[i]), av])
			prev_v = av
			has_prev = true
	return vis_keys


static func add_crowd_frustum_vis_track(mmi: MultiMeshInstance3D, g_items: Array, cam_meta: Dictionary, rad_est: float, anim: Animation) -> void:
	var vis_keys := compute_crowd_frustum_vis_keys(g_items, cam_meta, rad_est)
	if vis_keys.is_empty():
		return
	mmi.visible = bool(vis_keys[0][1])
	var ti_v := anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(ti_v, NodePath("Crowds/" + mmi.name + ":visible"))
	anim.value_track_set_update_mode(ti_v, Animation.UPDATE_DISCRETE)
	for kv in vis_keys:
		anim.track_insert_key(ti_v, float(kv[0]), bool(kv[1]))


static func populate_actor_used_meshes_and_windows(
	tl: Dictionary,
	anim: Animation,
	cfg_res: CutsceneConfig,
	actor_nodes: Dictionary,
	actor_cfgs_by_raw: Dictionary,
	duration: float
) -> void:
	# 1. used_mesh_names for hero rigs (avoids initializing unused form MeshInstance3Ds)
	for ac in cfg_res.actor_configs:
		if ac == null or ac.rig_role != "hero":
			continue
		var anode := actor_nodes.get(ac.actor_name) as Node3D
		if anode == null:
			continue
		var skel := anode.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null:
			continue
		var used_set: Dictionary = {}
		var active_form := "Base" if (ac.initial_form in ac.base_alias_forms) else ac.initial_form
		for ch in skel.get_children():
			if not (ch is MeshInstance3D):
				continue
			var mname := String(ch.name)
			var form := CutsceneShading.resolve_form_for_mesh(mname, ac)
			if form == active_form and (ac.visible_mesh_keywords.is_empty() or CutsceneShading._matches_any_keyword(mname, ac.visible_mesh_keywords)):
				used_set[mname] = true
		var pfx := "Actors/%s/" % ac.actor_name
		for ti in anim.get_track_count():
			var np_str := String(anim.track_get_path(ti))
			if np_str.begins_with(pfx) and np_str.ends_with(":visible"):
				var node_sub := np_str.substr(0, np_str.length() - ":visible".length())
				used_set[node_sub.get_file()] = true
		for sw in cfg_res.material_swaps:
			if sw != null and str(sw.node_path).begins_with(pfx):
				used_set[str(sw.node_path).get_file()] = true
		var used_arr := PackedStringArray()
		for k in used_set.keys():
			used_arr.append(str(k))
		ac.used_mesh_names = used_arr

	# 2. active_windows frustum gating for multi-actor cutscenes
	var actors_meta: Dictionary = tl.get("actors", {})
	if actors_meta.size() <= 1:
		return
	var cam_meta: Dictionary = tl.get("cameras", {})
	var cam_tracks: Dictionary = cam_meta.get("cameras", {})
	var cuts: Array = cam_meta.get("cuts", [])
	if cam_tracks.is_empty():
		return
	var actor_root_tracks: Dictionary = tl.get("actor_root_tracks", {})

	var sample_ts: Array[float] = []
	var steps := maxi(1, int(ceil(duration / 0.1)))
	for si in range(steps + 1):
		sample_ts.append(minf(float(si) * 0.1, duration))
	for c in cuts:
		var ct := clampf(float(c.get("time", 0.0)), 0.0, duration)
		sample_ts.append(ct)
		if ct + 0.05 <= duration:
			sample_ts.append(ct + 0.05)
	sample_ts.sort()

	var unique_ts: Array[float] = []
	for t_val in sample_ts:
		if unique_ts.is_empty() or absf(t_val - unique_ts[unique_ts.size() - 1]) > 0.005:
			unique_ts.append(t_val)

	var first_cam := str(cuts[0].get("camera", "")) if not cuts.is_empty() else str(cam_tracks.keys()[0])
	for raw_name in actors_meta.keys():
		var ac := actor_cfgs_by_raw.get(str(raw_name)) as CutsceneActorConfig
		if ac == null:
			continue
		var ameta: Dictionary = actors_meta[raw_name]
		var rp_a: Array = ameta.get("root_pos", [0.0, 0.0, 0.0])
		var pos0 := Vector3(float(rp_a[0]), float(rp_a[1]), float(rp_a[2]))
		var rtrack: Dictionary = actor_root_tracks.get(raw_name, {})

		var raw_intervals: Array = []
		var in_span := false
		var span_start := 0.0
		for t in unique_ts:
			var cam_name := first_cam
			for c in cuts:
				if float(c.get("time", 0.0)) <= t + 0.0001:
					cam_name = str(c.get("camera", cam_name))
			var cdata: Dictionary = cam_tracks.get(cam_name, {})
			if cdata.is_empty():
				continue
			var c_times: Array = cdata.get("times", [])
			var c_pos := sample_track_vec3(c_times, cdata.get("pos", []), t, Vector3.ZERO)
			var c_rot := sample_track_quat(c_times, cdata.get("rot", []), t, Quaternion.IDENTITY)
			var c_fov := sample_track_float(c_times, cdata.get("fov", []), t, 45.0)
			var aspect := float(cdata.get("aspect", 16.0 / 9.0))
			var far_d := maxf(float(cdata.get("far", 5000.0)), 5000.0)
			var cam_xf := Transform3D(Basis(c_rot), c_pos)

			var a_pos := sample_track_vec3(rtrack.get("times", []), rtrack.get("pos", []), t, pos0)
			var vis_now := is_sphere_in_frustum(cam_xf, c_fov, aspect, far_d, a_pos + Vector3(0.0, 1.5, 0.0), 5.0)
			if vis_now and not in_span:
				in_span = true
				span_start = t
			elif not vis_now and in_span:
				in_span = false
				raw_intervals.append([maxf(0.0, span_start - 0.05), minf(duration, t + 0.05)])
		if in_span:
			raw_intervals.append([maxf(0.0, span_start - 0.05), duration])

		if raw_intervals.is_empty():
			continue
		var merged: Array = [raw_intervals[0]]
		for k in range(1, raw_intervals.size()):
			var cur: Array = raw_intervals[k]
			var prev: Array = merged[merged.size() - 1]
			if float(cur[0]) <= float(prev[1]) + 0.05:
				prev[1] = maxf(float(prev[1]), float(cur[1]))
			else:
				merged.append(cur)

		if merged.size() == 1 and float(merged[0][0]) <= 0.01 and float(merged[0][1]) >= duration - 0.01:
			ac.active_windows = PackedFloat32Array()
		else:
			var flat := PackedFloat32Array()
			for iv in merged:
				flat.append(float(iv[0]))
				flat.append(float(iv[1]))
			ac.active_windows = flat
