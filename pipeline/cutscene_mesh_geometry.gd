extends RefCounted

const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")


static func find_first_mesh_instance(node: Node, require_mesh: bool = false) -> MeshInstance3D:
	if node is MeshInstance3D and (not require_mesh or (node as MeshInstance3D).mesh != null):
		return node as MeshInstance3D
	for c in node.get_children():
		var found := find_first_mesh_instance(c, require_mesh)
		if found != null:
			return found
	return null


static func _tex_fingerprint(tex: Texture2D) -> String:
	if tex == null:
		return "none"
	if not tex.resource_path.is_empty():
		return tex.resource_path
	return str(tex.get_instance_id())


static func _material_fingerprint(mat: Material) -> String:
	if mat == null:
		return "null"
	var parts: PackedStringArray = [mat.get_class(), mat.resource_name, mat.resource_path]
	if mat is BaseMaterial3D:
		var bm := mat as BaseMaterial3D
		parts.append("c:%d,%d,%d,%d" % [
			roundi(bm.albedo_color.r * 1000.0),
			roundi(bm.albedo_color.g * 1000.0),
			roundi(bm.albedo_color.b * 1000.0),
			roundi(bm.albedo_color.a * 1000.0),
		])
		parts.append("m:%d:r:%d:t:%d:cu:%d:sh:%d" % [
			roundi(bm.metallic * 1000.0),
			roundi(bm.roughness * 1000.0),
			bm.transparency,
			bm.cull_mode,
			bm.shading_mode,
		])
		parts.append("em:%d:%d,%d,%d:%d" % [
			1 if bm.emission_enabled else 0,
			roundi(bm.emission.r * 1000.0),
			roundi(bm.emission.g * 1000.0),
			roundi(bm.emission.b * 1000.0),
			roundi(bm.emission_energy_multiplier * 1000.0),
		])
		parts.append("tx:%s|%s|%s|%s|%s|%s" % [
			_tex_fingerprint(bm.albedo_texture),
			_tex_fingerprint(bm.normal_texture),
			_tex_fingerprint(bm.orm_texture),
			_tex_fingerprint(bm.roughness_texture),
			_tex_fingerprint(bm.metallic_texture),
			_tex_fingerprint(bm.emission_texture),
		])
	elif mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		parts.append("sh:%s:%d" % [sm.shader.resource_path if sm.shader != null else "", sm.get_instance_id()])
	else:
		parts.append("id:%d" % mat.get_instance_id())
	return ",".join(parts)


static func mesh_fingerprint(mesh: Mesh) -> String:
	var parts: PackedStringArray = [str(mesh.get_surface_count())]
	var aabb := mesh.get_aabb()
	parts.append("%d,%d,%d|%d,%d,%d" % [
		roundi(aabb.position.x * 1000.0), roundi(aabb.position.y * 1000.0), roundi(aabb.position.z * 1000.0),
		roundi(aabb.size.x * 1000.0), roundi(aabb.size.y * 1000.0), roundi(aabb.size.z * 1000.0),
	])
	for s in mesh.get_surface_count():
		var arrs := mesh.surface_get_arrays(s)
		if arrs.size() <= Mesh.ARRAY_VERTEX:
			parts.append("s%d:empty" % s)
			continue
		var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrs[Mesh.ARRAY_INDEX] if arrs.size() > Mesh.ARRAY_INDEX and arrs[Mesh.ARRAY_INDEX] is PackedInt32Array else PackedInt32Array()
		var has_uv := arrs.size() > Mesh.ARRAY_TEX_UV and arrs[Mesh.ARRAY_TEX_UV] is PackedVector2Array
		var uvs: PackedVector2Array = arrs[Mesh.ARRAY_TEX_UV] if has_uv else PackedVector2Array()
		var n := verts.size()
		parts.append("s%d:%d:%d:mat:%s" % [s, n, idx.size(), _material_fingerprint(mesh.surface_get_material(s))])
		if n > 0:
			var sample_indices := [0, n / 2, n - 1]
			if n >= 4:
				sample_indices.append(n / 3)
			for vi in sample_indices:
				var v := verts[vi]
				var u := uvs[vi] if vi < uvs.size() else Vector2.ZERO
				parts.append("%d,%d,%d:%d,%d" % [
					roundi(v.x * 1000.0), roundi(v.y * 1000.0), roundi(v.z * 1000.0),
					roundi(u.x * 1000.0), roundi(u.y * 1000.0),
				])
	return "|".join(parts)


static func _flip_surface_arrays(arrs: Array, negate_verts: bool, flip_tangents: bool = true) -> Array:
	var new_arrs := arrs.duplicate()
	var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
	if negate_verts:
		var neg_v := verts.duplicate()
		for vi in neg_v.size():
			neg_v[vi] = -neg_v[vi]
		new_arrs[Mesh.ARRAY_VERTEX] = neg_v
	if arrs.size() > Mesh.ARRAY_NORMAL and arrs[Mesh.ARRAY_NORMAL] is PackedVector3Array:
		var norms: PackedVector3Array = (arrs[Mesh.ARRAY_NORMAL] as PackedVector3Array).duplicate()
		for ni in norms.size():
			norms[ni] = -norms[ni]
		new_arrs[Mesh.ARRAY_NORMAL] = norms
	var idx: PackedInt32Array = arrs[Mesh.ARRAY_INDEX] if arrs.size() > Mesh.ARRAY_INDEX and arrs[Mesh.ARRAY_INDEX] is PackedInt32Array else PackedInt32Array()
	if not idx.is_empty():
		var idx_flip := idx.duplicate()
		var ti := 0
		while ti + 2 < idx_flip.size():
			var tmp := idx_flip[ti + 1]
			idx_flip[ti + 1] = idx_flip[ti + 2]
			idx_flip[ti + 2] = tmp
			ti += 3
		new_arrs[Mesh.ARRAY_INDEX] = idx_flip
		return new_arrs

	# Non-indexed mesh: swap vertices (tri+1, tri+2) across all per-vertex attribute arrays.
	# Always swap ARRAY_TANGENT indices so tangent data stays paired with its vertex.
	var vc := verts.size()
	for ai in new_arrs.size():
		var attr = new_arrs[ai]
		if attr == null or ai == Mesh.ARRAY_INDEX:
			continue
		if attr is PackedVector3Array and (attr as PackedVector3Array).size() == vc:
			var pv3 := (attr as PackedVector3Array).duplicate()
			var i3 := 0
			while i3 + 2 < vc:
				var t3 := pv3[i3 + 1]
				pv3[i3 + 1] = pv3[i3 + 2]
				pv3[i3 + 2] = t3
				i3 += 3
			new_arrs[ai] = pv3
		elif attr is PackedVector2Array and (attr as PackedVector2Array).size() == vc:
			var pv2 := (attr as PackedVector2Array).duplicate()
			var i2 := 0
			while i2 + 2 < vc:
				var t2 := pv2[i2 + 1]
				pv2[i2 + 1] = pv2[i2 + 2]
				pv2[i2 + 2] = t2
				i2 += 3
			new_arrs[ai] = pv2
		elif attr is PackedColorArray and (attr as PackedColorArray).size() == vc:
			var pc := (attr as PackedColorArray).duplicate()
			var ic := 0
			while ic + 2 < vc:
				var tc := pc[ic + 1]
				pc[ic + 1] = pc[ic + 2]
				pc[ic + 2] = tc
				ic += 3
			new_arrs[ai] = pc
		elif attr is PackedFloat32Array and (attr as PackedFloat32Array).size() == vc * 4:
			var pf := (attr as PackedFloat32Array).duplicate()
			var i4 := 0
			while i4 + 2 < vc:
				for k in 4:
					var tf := pf[(i4 + 1) * 4 + k]
					pf[(i4 + 1) * 4 + k] = pf[(i4 + 2) * 4 + k]
					pf[(i4 + 2) * 4 + k] = tf
				i4 += 3
			new_arrs[ai] = pf
	return new_arrs


static func _vkey(v: Vector3) -> Vector3i:
	return Vector3i(roundi(v.x * 10000.0), roundi(v.y * 10000.0), roundi(v.z * 10000.0))


static func _is_closed_manifold(verts: PackedVector3Array, idx: PackedInt32Array) -> bool:
	var tri_count := (idx.size() / 3) if not idx.is_empty() else (verts.size() / 3)
	if tri_count < 4:
		return false
	var dir_edge_counts: Dictionary = {}
	var ti := 0
	while ti < tri_count:
		var b := ti * 3
		var k0 := _vkey(verts[idx[b] if not idx.is_empty() else b])
		var k1 := _vkey(verts[idx[b + 1] if not idx.is_empty() else (b + 1)])
		var k2 := _vkey(verts[idx[b + 2] if not idx.is_empty() else (b + 2)])
		for pair in [[k0, k1], [k1, k2], [k2, k0]]:
			var a: Vector3i = pair[0]
			var c: Vector3i = pair[1]
			if a == c:
				continue
			var key_s := "%d,%d,%d>%d,%d,%d" % [a.x, a.y, a.z, c.x, c.y, c.z]
			dir_edge_counts[key_s] = int(dir_edge_counts.get(key_s, 0)) + 1
		ti += 1
	if dir_edge_counts.is_empty():
		return false
	for key_s_v in dir_edge_counts.keys():
		var key_s := str(key_s_v)
		var sep := key_s.find(">")
		var opp_s := "%s>%s" % [key_s.substr(sep + 1), key_s.substr(0, sep)]
		if int(dir_edge_counts[key_s]) != int(dir_edge_counts.get(opp_s, 0)):
			return false
	return true


static func fix_negative_volume_mesh(mesh: Mesh, node_name: String) -> Mesh:
	if mesh == null or mesh.get_surface_count() == 0:
		return mesh
	# Godot ArrayMesh uses CW front-face winding, so outward-facing closed meshes
	# have negative v0.(v1 x v2)/6.0 and inside-out meshes have surf_vol > +1e-8.
	# Never flip open shells, planes, ribbons, or single-sided VFX cards.
	var needs_fix := false
	var surf_vols: Array[float] = []
	var surf_closed: Array[bool] = []
	for s in mesh.get_surface_count():
		var arrs := mesh.surface_get_arrays(s)
		var sv := 0.0
		var is_closed := false
		if arrs.size() > Mesh.ARRAY_VERTEX and arrs[Mesh.ARRAY_VERTEX] is PackedVector3Array:
			var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
			var idx: PackedInt32Array = arrs[Mesh.ARRAY_INDEX] if arrs.size() > Mesh.ARRAY_INDEX and arrs[Mesh.ARRAY_INDEX] is PackedInt32Array else PackedInt32Array()
			is_closed = _is_closed_manifold(verts, idx)
			if is_closed:
				if not idx.is_empty():
					var i := 0
					while i + 2 < idx.size():
						sv += verts[idx[i]].dot(verts[idx[i + 1]].cross(verts[idx[i + 2]])) / 6.0
						i += 3
				else:
					var i := 0
					while i + 2 < verts.size():
						sv += verts[i].dot(verts[i + 1].cross(verts[i + 2])) / 6.0
						i += 3
		surf_vols.append(sv)
		surf_closed.append(is_closed)
		if is_closed and sv > 1e-8:
			needs_fix = true
	if not needs_fix:
		return mesh
	var out := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var arrs := mesh.surface_get_arrays(s)
		if arrs.size() <= Mesh.ARRAY_VERTEX or not (arrs[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var flip_this := surf_closed[s] and surf_vols[s] > 1e-8
		var new_arrs := _flip_surface_arrays(arrs, false, false) if flip_this else arrs.duplicate()
		if flip_this:
			print("FIXED_INVERTED_NORMALS: %s surf=%d vol=%.8f" % [node_name, s, surf_vols[s]])
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, new_arrs)
		var orig_mat := mesh.surface_get_material(s)
		if orig_mat != null:
			out.surface_set_material(s, orig_mat)
	return out


static func negate_and_flip_mesh(src_mesh: Mesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	for s in src_mesh.get_surface_count():
		var arrs := src_mesh.surface_get_arrays(s)
		if arrs.size() <= Mesh.ARRAY_VERTEX or not (arrs[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var flipped := _flip_surface_arrays(arrs, true, true)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, flipped)
	return out


static func xform_from_3x4(a: Array) -> Transform3D:
	var bx := Vector3(float(a[0]), float(a[4]), float(a[8]))
	var by := Vector3(float(a[1]), float(a[5]), float(a[9]))
	var bz := Vector3(float(a[2]), float(a[6]), float(a[10]))
	var org := Vector3(float(a[3]), float(a[7]), float(a[11]))
	return Transform3D(Basis(bx, by, bz), org)


static func append_transform_to_3x4(buf: PackedFloat32Array, xf: Transform3D) -> void:
	buf.append(xf.basis.x.x)
	buf.append(xf.basis.y.x)
	buf.append(xf.basis.z.x)
	buf.append(xf.origin.x)
	buf.append(xf.basis.x.y)
	buf.append(xf.basis.y.y)
	buf.append(xf.basis.z.y)
	buf.append(xf.origin.y)
	buf.append(xf.basis.x.z)
	buf.append(xf.basis.y.z)
	buf.append(xf.basis.z.z)
	buf.append(xf.origin.z)


static func packed_3x4_differs(a: PackedFloat32Array, b: PackedFloat32Array, eps: float = 0.0005) -> bool:
	if a.size() != b.size():
		return true
	for i in a.size():
		if absf(a[i] - b[i]) > eps:
			return true
	return false


static func compute_multimesh_aabb(mm: MultiMesh, mesh_res: Mesh, pad: float = 1.5) -> AABB:
	if mm == null or mm.instance_count <= 0 or mesh_res == null:
		return AABB(Vector3(-50, -50, -50), Vector3(100, 100, 100))
	var maabb := mesh_res.get_aabb()
	var mcenter := maabb.get_center()
	var mradius := maabb.size.length() * 0.5
	var out := AABB()
	var has_init := false
	for i in mm.instance_count:
		var xf := mm.get_instance_transform(i)
		var b := xf.basis
		var max_scl := maxf(b.x.length(), maxf(b.y.length(), b.z.length()))
		var r := max_scl * mradius + pad
		var wc := xf * mcenter
		var inst_box := AABB(wc - Vector3(r, r, r), Vector3(r * 2.0, r * 2.0, r * 2.0))
		if not has_init:
			out = inst_box
			has_init = true
		else:
			out = out.merge(inst_box)
	return out


static func partition_geonodes_bucket(
	groups: Array,
	active_cam_ctx: Array,
	use_impostors: bool,
	rules: Dictionary,
	get_mesh_and_tex: Callable
) -> Dictionary:
	var total_bucket_insts := 0
	for g in groups:
		total_bucket_insts += (g.get("transforms", []) as Array).size()
	var allow_impostors := use_impostors and total_bucket_insts >= 64

	var imp_candidates: Array = []
	var mesh_subgroups: Dictionary = {}
	var j_counter := 0

	for g in groups:
		var xforms: Array = g.get("transforms", [])
		var src_mesh := str(g.get("source_mesh", ""))
		var mat_name := str(g.get("material", ""))
		var detected := CutsceneMaterialCompiler.detect_enemy_species_and_texture(src_mesh, mat_name, rules)
		var pair: Array = get_mesh_and_tex.call(src_mesh, mat_name)
		var mesh_res: Mesh = pair[0]
		var tex_path: String = pair[1]
		if mesh_res == null or detected.is_empty():
			continue
		var kind := str(detected["kind"])
		var variant := str(detected["variant"])
		var var_idx := int(detected.get("variant_idx", 0))
		var atlas_path := str(detected.get("variant_atlas", ""))
		var use_atlas := not atlas_path.is_empty() and ResourceLoader.exists(atlas_path)
		var sub_key := kind if use_atlas else ("%s|%s" % [kind, variant])
		var sub_tex := atlas_path if use_atlas else tex_path
		var cell_idx := float(CutsceneMaterialCompiler.get_enemy_impostor_cell(kind, variant, rules))

		var gd_sz := mesh_res.get_aabb().size
		var gd_max := maxf(gd_sz.x, maxf(gd_sz.y, gd_sz.z))
		var src_max := float(g.get("src_max_extent", gd_max))
		var comp := src_max / maxf(gd_max, 0.001)

		for xf_raw in xforms:
			j_counter += 1
			var xf := xform_from_3x4(xf_raw)
			var inst_s := xf.basis.x.length()
			var est_h := src_max * inst_s
			var max_px := 0.0
			for ctx in active_cam_ctx:
				var pxf: Transform3D = ctx["pxf"]
				var wpos := pxf * xf.origin
				var p_scl := pxf.basis.x.length()
				var dist := maxf(0.1, wpos.distance_to(ctx["cpos"]))
				var px := (est_h * p_scl / (2.0 * dist * float(ctx["tan_half"]))) * 720.0
				if px > max_px:
					max_px = px

			var custom_col := Color(float(j_counter % 17) * 0.37, 0.8 + float(j_counter % 5) * 0.1, 1.0, cell_idx)
			var mesh_custom_a := float(var_idx) if use_atlas else 0.0
			if allow_impostors and max_px > 0.0 and max_px < 96.0:
				imp_candidates.append({
					"xf": xf,
					"custom": custom_col,
					"q_scl": est_h * 1.15,
					"sub_k": sub_key,
					"mesh": mesh_res,
					"tex": sub_tex,
					"use_atlas": use_atlas,
					"mesh_custom_a": mesh_custom_a,
					"comp": comp,
				})
			else:
				if not mesh_subgroups.has(sub_key):
					mesh_subgroups[sub_key] = {"mesh": mesh_res, "tex": sub_tex, "use_atlas": use_atlas, "xforms": [], "customs": []}
				var sg: Dictionary = mesh_subgroups[sub_key]
				xf.basis = xf.basis.scaled(Vector3.ONE * comp)
				(sg["xforms"] as Array).append(xf)
				(sg["customs"] as Array).append(Color(custom_col.r, custom_col.g, custom_col.b, mesh_custom_a))

	var imp_xforms: Array[Transform3D] = []
	var imp_customs: Array[Color] = []
	if imp_candidates.size() < 20 and not mesh_subgroups.is_empty():
		for cand in imp_candidates:
			var sk: String = str(cand["sub_k"])
			if not mesh_subgroups.has(sk):
				mesh_subgroups[sk] = {"mesh": cand["mesh"], "tex": cand["tex"], "use_atlas": bool(cand["use_atlas"]), "xforms": [], "customs": []}
			var sg2: Dictionary = mesh_subgroups[sk]
			var cxf: Transform3D = cand["xf"]
			cxf.basis = cxf.basis.scaled(Vector3.ONE * float(cand["comp"]))
			var cc: Color = cand["custom"]
			(sg2["xforms"] as Array).append(cxf)
			(sg2["customs"] as Array).append(Color(cc.r, cc.g, cc.b, float(cand["mesh_custom_a"])))
	else:
		for cand in imp_candidates:
			var qs := float(cand["q_scl"])
			var cxf: Transform3D = cand["xf"]
			imp_xforms.append(Transform3D(Basis.from_scale(Vector3(qs, qs, qs)), cxf.origin))
			imp_customs.append(cand["custom"])

	return {
		"mesh_subgroups": mesh_subgroups,
		"imp_xforms": imp_xforms,
		"imp_customs": imp_customs,
	}


static func pack_crowd_anim_frames(
	g_items: Array,
	pkey: String,
	gm_sz: Vector3,
	gm_max: float,
	m_rad: float,
	m_ctr: Vector3,
	variant_indices: Array[int] = []
) -> Dictionary:
	var use_custom := (not variant_indices.is_empty()) and (variant_indices.size() == g_items.size())
	var raw_ts: Array[float] = []
	for item in g_items:
		for tv in item.get("times", []):
			raw_ts.append(float(tv))
	raw_ts.sort()
	var t_min := raw_ts[0] if not raw_ts.is_empty() else 0.0
	var t_max := raw_ts[raw_ts.size() - 1] if not raw_ts.is_empty() else 0.0
	var cand_ts: Array[float] = []
	if t_max - t_min <= 0.001:
		cand_ts.append(t_min)
	else:
		var dt60 := 1.0 / 60.0
		var step_cnt := int(floor((t_max - t_min) / dt60 + 0.0001))
		for si in range(step_cnt + 1):
			cand_ts.append(t_min + float(si) * dt60)
		if absf(t_max - cand_ts[cand_ts.size() - 1]) > 0.0005:
			cand_ts.append(t_max)

	var bounds := AABB()
	var has_bounds := false
	var first_xforms: Array[Transform3D] = []
	var frames: Array[PackedFloat32Array] = []
	for ti in cand_ts.size():
		var t_val := cand_ts[ti]
		var frame_buf := PackedFloat32Array()
		for j in g_items.size():
			var item: Dictionary = g_items[j]
			var its: Array = item.get("times", [])
			var pos := CutsceneTrackCompiler.sample_track_vec3(its, item.get("pos", []), t_val, Vector3.ZERO)
			var rot := CutsceneTrackCompiler.sample_track_quat(its, item.get("rot", []), t_val, Quaternion.IDENTITY)
			var scl := CutsceneTrackCompiler.sample_track_vec3(its, item.get("scale", []), t_val, Vector3.ONE)
			if pkey.is_empty():
				var src_h := float(item.get("src_height", 0.0))
				var src_max_ca := float(item.get("src_max_extent", 0.0))
				if src_h > 0.0 and gm_sz.y > 0.001:
					scl *= (src_h / gm_sz.y)
				elif src_max_ca > 0.0 and gm_max > 0.001:
					scl *= (src_max_ca / gm_max)
			var xf := Transform3D(Basis(rot) * Basis.from_scale(scl), pos)
			if ti == 0:
				first_xforms.append(xf)
			append_transform_to_3x4(frame_buf, xf)
			if use_custom:
				frame_buf.append(0.0)
				frame_buf.append(0.0)
				frame_buf.append(0.0)
				frame_buf.append(float(variant_indices[j]))
			var r := maxf(xf.basis.x.length(), maxf(xf.basis.y.length(), xf.basis.z.length())) * m_rad + 1.5
			var wc := xf * m_ctr
			var ib := AABB(wc - Vector3(r, r, r), Vector3(r * 2.0, r * 2.0, r * 2.0))
			if not has_bounds:
				bounds = ib
				has_bounds = true
			else:
				bounds = bounds.merge(ib)
		frames.append(frame_buf)

	var kept_ts := PackedFloat32Array()
	var packed_3x4 := PackedFloat32Array()
	var prev_kept := PackedFloat32Array()
	for ti in frames.size():
		var cur := frames[ti]
		var keep := (ti == 0) or (ti == frames.size() - 1)
		if not keep:
			keep = packed_3x4_differs(prev_kept, cur, 0.002) or packed_3x4_differs(cur, frames[ti + 1], 0.002)
		if keep:
			kept_ts.append(cand_ts[ti])
			packed_3x4.append_array(cur)
			prev_kept = cur

	return {
		"cand_ts": cand_ts,
		"kept_ts": kept_ts,
		"packed_3x4": packed_3x4,
		"first_xforms": first_xforms,
		"bounds": bounds,
	}


static func batch_static_identical_children(
	props_dir: Node3D,
	cams_dir: Node3D,
	anim: Animation,
	cfg_res: CutsceneConfig,
	root: Node3D,
	cid: String,
	props_out_dir: String
) -> void:
	if props_dir == null or root == null:
		return
	var targeted: Dictionary = {}
	if anim != null:
		for ti in anim.get_track_count():
			var np_str := String(anim.track_get_path(ti))
			var colon := np_str.find(":")
			var node_sub := np_str.substr(0, colon) if colon != -1 else np_str
			if not node_sub.is_empty():
				targeted[node_sub] = true
	if cfg_res != null:
		for ba in cfg_res.bone_attachments:
			if ba != null and not ba.node_path.is_empty():
				targeted[str(ba.node_path)] = true
		for sw in cfg_res.material_swaps:
			if sw != null and not sw.node_path.is_empty():
				targeted[str(sw.node_path)] = true
		for pmo in cfg_res.prop_material_overrides:
			if pmo != null and not pmo.node_path.is_empty():
				targeted[str(pmo.node_path)] = true

	var holders: Array[Node3D] = []
	var walk_stack: Array[Node] = []
	for c in props_dir.get_children():
		walk_stack.append(c)
	if cams_dir != null:
		for c in cams_dir.get_children():
			walk_stack.append(c)
	while not walk_stack.is_empty():
		var cur_n := walk_stack.pop_back() as Node
		if cur_n is Node3D and not (cur_n is MeshInstance3D):
			holders.append(cur_n as Node3D)
			for ch_n in cur_n.get_children():
				walk_stack.append(ch_n)

	var batch_idx := 0
	var replaced_paths: Dictionary = {}
	for holder in holders:
		var groups: Dictionary = {}
		for ch in holder.get_children():
			if not (ch is MeshInstance3D):
				continue
			var mi := ch as MeshInstance3D
			if mi.get_child_count() > 0 or mi.mesh == null or mi.mesh.resource_path.is_empty():
				continue
			var rel_path := str(root.get_path_to(mi))
			if targeted.has(rel_path):
				continue
			var surf_cnt := mi.mesh.get_surface_count()
			if surf_cnt <= 0:
				continue
			var key_parts: PackedStringArray = [str(surf_cnt), "1" if mi.visible else "0"]
			for s in surf_cnt:
				var ov := mi.get_surface_override_material(s)
				var emb := mi.mesh.surface_get_material(s)
				var mat_key := ("ov:%d" % ov.get_instance_id()) if ov != null else (("emb:%s" % _material_fingerprint(emb)) if emb != null else "null")
				var fmt_mask: int = int(mi.mesh.surface_get_format(s)) & (Mesh.ARRAY_FORMAT_NORMAL | Mesh.ARRAY_FORMAT_TEX_UV)
				key_parts.append("%s:%d" % [mat_key, fmt_mask])
			var gkey := "|".join(key_parts)
			if not groups.has(gkey):
				groups[gkey] = []
			(groups[gkey] as Array).append(mi)

		for gkey in groups.keys():
			var mis: Array = groups[gkey]
			if mis.size() < 4:
				continue
			var ref_mi := mis[0] as MeshInstance3D
			var ref_mesh := ref_mi.mesh
			var surf_cnt := ref_mesh.get_surface_count()
			var can_batch := true
			for item in mis:
				var cm := (item as MeshInstance3D).mesh
				for s in surf_cnt:
					if cm.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
						can_batch = false
						break
				if not can_batch:
					break
			if not can_batch:
				continue

			var merged := ArrayMesh.new()
			for s in surf_cnt:
				var st := SurfaceTool.new()
				st.begin(Mesh.PRIMITIVE_TRIANGLES)
				for item in mis:
					var m_i := item as MeshInstance3D
					st.append_from(m_i.mesh, s, m_i.transform)
				st.commit(merged)
				if ref_mi.get_surface_override_material(s) == null:
					var ref_emb := ref_mesh.surface_get_material(s)
					if ref_emb != null:
						merged.surface_set_material(s, ref_emb)
			if merged.get_surface_count() != surf_cnt:
				continue
			var has_verts := true
			for s in surf_cnt:
				if merged.surface_get_array_len(s) <= 0:
					has_verts = false
					break
			if not has_verts:
				continue

			batch_idx += 1
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(props_out_dir))
			var bpath := "%s/%s_batch_%02d.res" % [props_out_dir, cid, batch_idx]
			if ResourceSaver.save(merged, bpath) != OK:
				continue
			var saved_mesh := ResourceLoader.load(bpath, "", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
			if saved_mesh == null:
				continue

			var batched := MeshInstance3D.new()
			batched.name = "Batched_%02d" % batch_idx
			batched.mesh = saved_mesh
			batched.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			batched.visible = ref_mi.visible
			for s in surf_cnt:
				var ov := ref_mi.get_surface_override_material(s)
				if ov != null:
					batched.set_surface_override_material(s, ov)
			holder.add_child(batched)
			batched.owner = root
			for item in mis:
				var m_i := item as MeshInstance3D
				if not m_i.mesh.resource_path.is_empty():
					replaced_paths[m_i.mesh.resource_path] = true
				holder.remove_child(m_i)
				m_i.free()
			print("BATCHED_STATIC_PROPS %s/%s: %d -> 1 (%s)" % [holder.name, batched.name, mis.size(), bpath])

	if not replaced_paths.is_empty():
		var still_used: Dictionary = {}
		var stack: Array[Node] = [root]
		while not stack.is_empty():
			var cur := stack.pop_back() as Node
			if cur is MeshInstance3D:
				var cmesh := (cur as MeshInstance3D).mesh
				if cmesh != null and not cmesh.resource_path.is_empty():
					still_used[cmesh.resource_path] = true
			for ch in cur.get_children():
				stack.append(ch)
		var prop_pfx := "%s/%s_m" % [props_out_dir, cid]
		for p in replaced_paths.keys():
			var p_str := str(p)
			if p_str.begins_with(prop_pfx) and not still_used.has(p_str):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(p_str))
