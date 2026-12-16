class_name CutsceneBoneRig
extends RefCounted

const _BONE_ATT_SCRIPT = preload("res://Cutscenes/Runtime/Config/CutsceneBoneAttachment.gd")

var _bound: Array[Dictionary] = []


func bind(root: Node3D, attachments: Array[CutsceneBoneAttachment]) -> int:
	_bound.clear()
	if root == null:
		return 0
	for att in attachments:
		if att == null or att.node_path.is_empty() or att.actor_name.is_empty() or att.bone_name.is_empty():
			continue
		var prop_node := root.get_node_or_null(att.node_path) as Node3D
		var actor_node := root.get_node_or_null(NodePath("Actors/" + att.actor_name)) as Node3D
		if prop_node == null or actor_node == null:
			continue
		var skel := actor_node.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null:
			continue
		var bone_idx := skel.find_bone(att.bone_name)
		if bone_idx == -1:
			continue
		_bound.append({
			"prop": prop_node,
			"skel": skel,
			"bone_idx": bone_idx,
			"attachment": att,
		})
	return _bound.size()


func sync(t: float) -> void:
	for entry in _bound:
		var prop: Node3D = entry.get("prop") as Node3D
		var skel: Skeleton3D = entry.get("skel") as Skeleton3D
		var bone_idx: int = int(entry.get("bone_idx", -1))
		var att: CutsceneBoneAttachment = entry.get("attachment") as CutsceneBoneAttachment
		if is_instance_valid(prop) and is_instance_valid(skel) and bone_idx != -1 and att != null:
			var bone_global := skel.global_transform * skel.get_bone_global_pose(bone_idx)
			prop.global_transform = bone_global * sample_track(att, t)


func get_bound_count() -> int:
	return _bound.size()


func clear() -> void:
	_bound.clear()


static func _sample_quat(rots: PackedFloat32Array, idx: int) -> Quaternion:
	var base := idx * 4
	return Quaternion(rots[base], rots[base + 1], rots[base + 2], rots[base + 3]).normalized()


static func sample_track(att: CutsceneBoneAttachment, t: float) -> Transform3D:
	if att == null:
		return Transform3D.IDENTITY
	var times := att.track_times
	var n := times.size()
	if n == 0 or att.track_positions.size() < n or att.track_rotations.size() < n * 4 or att.track_scales.size() < n:
		return att.local_transform
	if n == 1 or t <= times[0]:
		var q0 := _sample_quat(att.track_rotations, 0)
		return Transform3D(Basis(q0) * Basis.from_scale(att.track_scales[0]), att.track_positions[0])
	if t >= times[n - 1]:
		var qn := _sample_quat(att.track_rotations, n - 1)
		return Transform3D(Basis(qn) * Basis.from_scale(att.track_scales[n - 1]), att.track_positions[n - 1])

	var idx := 0
	for k in range(1, n):
		if t <= times[k]:
			idx = k - 1
			break
	var t0 := times[idx]
	var t1 := times[idx + 1]
	var alpha := clampf((t - t0) / maxf(t1 - t0, 0.00001), 0.0, 1.0)
	var pos := att.track_positions[idx].lerp(att.track_positions[idx + 1], alpha)
	var rot := _sample_quat(att.track_rotations, idx).slerp(_sample_quat(att.track_rotations, idx + 1), alpha)
	var scl := att.track_scales[idx].lerp(att.track_scales[idx + 1], alpha)
	return Transform3D(Basis(rot) * Basis.from_scale(scl), pos)
