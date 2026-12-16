class_name CutsceneBoneAttachment
extends Resource

@export var node_path: NodePath = NodePath("")
@export var actor_name: String = ""
@export var bone_name: String = ""
@export var local_transform: Transform3D = Transform3D.IDENTITY
@export var track_times: PackedFloat32Array = PackedFloat32Array()
@export var track_positions: PackedVector3Array = PackedVector3Array()
@export var track_rotations: PackedFloat32Array = PackedFloat32Array()
@export var track_scales: PackedVector3Array = PackedVector3Array()


static func from_dict(entry: Dictionary) -> CutsceneBoneAttachment:
	var att := CutsceneBoneAttachment.new()
	att.node_path = NodePath(str(entry.get("node", "")))
	att.actor_name = str(entry.get("actor", ""))
	att.bone_name = str(entry.get("bone", ""))

	var lpos_a: Array = entry.get("local_pos", [0.0, 0.0, 0.0])
	var lrot_a: Array = entry.get("local_rot", [0.0, 0.0, 0.0, 1.0])
	var lscl_a: Array = entry.get("local_scale", [1.0, 1.0, 1.0])
	var lpos := Vector3(float(lpos_a[0]), float(lpos_a[1]), float(lpos_a[2]))
	var lrot := Quaternion(float(lrot_a[0]), float(lrot_a[1]), float(lrot_a[2]), float(lrot_a[3])).normalized()
	var lscl := Vector3(float(lscl_a[0]), float(lscl_a[1]), float(lscl_a[2]))
	att.local_transform = Transform3D(Basis(lrot) * Basis.from_scale(lscl), lpos)

	var ltrack: Variant = entry.get("local_track", {})
	if ltrack is Dictionary and not (ltrack as Dictionary).is_empty():
		var lt := ltrack as Dictionary
		var times: Array = lt.get("times", [])
		var poss: Array = lt.get("pos", [])
		var rots: Array = lt.get("rot", [])
		var scls: Array = lt.get("scale", [])
		var t_arr := PackedFloat32Array()
		var p_arr := PackedVector3Array()
		var r_arr := PackedFloat32Array()
		var s_arr := PackedVector3Array()
		for i in times.size():
			t_arr.append(float(times[i]))
			var pv: Array = poss[i]
			var rv: Array = rots[i]
			var sv: Array = scls[i]
			p_arr.append(Vector3(float(pv[0]), float(pv[1]), float(pv[2])))
			var q := Quaternion(float(rv[0]), float(rv[1]), float(rv[2]), float(rv[3])).normalized()
			r_arr.append(q.x)
			r_arr.append(q.y)
			r_arr.append(q.z)
			r_arr.append(q.w)
			s_arr.append(Vector3(float(sv[0]), float(sv[1]), float(sv[2])))
		att.track_times = t_arr
		att.track_positions = p_arr
		att.track_rotations = r_arr
		att.track_scales = s_arr
	return att
