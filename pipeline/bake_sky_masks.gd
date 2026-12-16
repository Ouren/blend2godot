extends SceneTree

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		printerr("Usage: godot --rendering-driver opengl3 --path <proj> --script bake_sky_masks.gd -- <CutsceneId> <index_json_path> <masks_out_dir>")
		quit(1)
		return
	var cid := str(args[0])
	var index_path := str(args[1])
	var out_dir := str(args[2])
	call_deferred("_run_masks", cid, index_path, out_dir)


func _find_world_env(n: Node) -> WorldEnvironment:
	if n is WorldEnvironment:
		return n as WorldEnvironment
	for ch in n.get_children():
		var found := _find_world_env(ch)
		if found != null:
			return found
	return null


func _collect_fog_nodes(n: Node, fog_nodes: Dictionary, fog_patterns: Array) -> void:
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var is_fog := "DistanceFog" in mi.name
		if not is_fog and mi.mesh != null:
			for s in mi.mesh.get_surface_count():
				var bm := mi.mesh.surface_get_material(s)
				if bm != null:
					for fp in fog_patterns:
						if str(fp) in bm.resource_name:
							is_fog = true
							break
					if is_fog:
						break
				var om := mi.get_surface_override_material(s)
				if om is ShaderMaterial:
					var sm := om as ShaderMaterial
					var uga = sm.get_shader_parameter(&"uv_grad_alpha")
					var opa = sm.get_shader_parameter(&"opacity")
					if uga != null and float(uga) > 0.5 and opa != null and float(opa) <= 0.35:
						is_fog = true
						break
		if is_fog:
			fog_nodes[mi.get_instance_id()] = true
	for ch in n.get_children():
		_collect_fog_nodes(ch, fog_nodes, fog_patterns)


func _apply_mask_materials(n: Node, sky_mi: MeshInstance3D, fog_nodes: Dictionary, mat_white: Material, mat_black: Material) -> void:
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		if fog_nodes.has(mi.get_instance_id()):
			mi.visible = false
		elif mi == sky_mi:
			mi.visible = true
			mi.material_override = mat_white
			if mi.mesh != null:
				for s in mi.mesh.get_surface_count():
					mi.set_surface_override_material(s, mat_white)
		else:
			mi.material_override = mat_black
	elif n is GeometryInstance3D:
		(n as GeometryInstance3D).material_override = mat_black

	for ch in n.get_children():
		_apply_mask_materials(ch, sky_mi, fog_nodes, mat_white, mat_black)


func _run_masks(cid: String, index_path: String, out_dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(out_dir)
	var index: Array = PipelinePaths.load_json_array(index_path)
	if index.is_empty():
		printerr("ERROR: Empty or missing index JSON: ", index_path)
		quit(1)
		return

	var scene_path: String = CutsceneCatalogScript.scene_path_for(cid)
	var packed := load(scene_path) as PackedScene
	if packed == null:
		printerr("ERROR: Cannot load scene: ", scene_path)
		quit(1)
		return

	var inst := packed.instantiate()
	inst.set("qa_mode", true)
	inst.set("autostart", false)
	get_root().add_child(inst)

	DisplayServer.window_set_size(Vector2i(1280, 720))
	get_root().size = Vector2i(1280, 720)
	await process_frame
	await process_frame

	var rules := CutsceneMaterialCompiler.load_rules()
	var fog_patterns: Array = rules.get("fog_material_patterns", ["Distamnce_Fog"])
	var fog_nodes: Dictionary = {}
	_collect_fog_nodes(inst, fog_nodes, fog_patterns)

	var sky_node := inst.find_child("Sky", true, false)
	var sky_mi: MeshInstance3D = CutsceneMeshGeometry.find_first_mesh_instance(sky_node) if sky_node != null else null
	if sky_mi == null or sky_mi.mesh == null:
		printerr("ERROR: Missing Sky MeshInstance3D in ", cid)
		quit(1)
		return

	var arrs := sky_mi.mesh.surface_get_arrays(0)
	var verts := arrs[Mesh.ARRAY_VERTEX] as PackedVector3Array
	if verts.is_empty():
		printerr("ERROR: Sky mesh has no vertices in ", cid)
		quit(1)
		return
	var sky_radius_local := verts[0].length()

	var we := _find_world_env(inst)
	if we != null and we.environment != null:
		we.environment.background_mode = Environment.BG_COLOR
		we.environment.background_color = Color.BLACK
		we.environment.ambient_light_energy = 0.0

	var mat_white := StandardMaterial3D.new()
	mat_white.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_white.albedo_color = Color.WHITE
	mat_white.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat_white.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS

	var mat_black := StandardMaterial3D.new()
	mat_black.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_black.albedo_color = Color.BLACK
	mat_black.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat_black.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
	mat_black.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED

	var fade_layer := inst.get_node_or_null("FadeLayer") as CanvasLayer
	var fade_rect := inst.get_node_or_null("FadeLayer/FadeRect") as ColorRect
	var prewarm := inst.get_node_or_null("ShaderPrewarmRig") as Node3D

	var frames_meta: Array = []
	for entry in index:
		var t := float(entry["time"])
		var fname := str(entry["file"])
		var fnum := int(entry["frame"])
		inst.call("seek_deterministic", t)

		var fade_alpha := fade_rect.color.a if fade_rect != null else 0.0
		if fade_layer != null:
			fade_layer.visible = false
		if prewarm != null:
			prewarm.visible = false

		_apply_mask_materials(inst, sky_mi, fog_nodes, mat_white, mat_black)

		await process_frame
		await process_frame

		var cam := get_root().get_camera_3d()
		if cam == null:
			printerr("ERROR: No active Camera3D at t=", t, " in ", cid)
			quit(1)
			return

		var img := get_root().get_texture().get_image()
		if img == null:
			printerr("ERROR: Null viewport image at t=", t)
			quit(1)
			return
		img.save_png("%s/%s" % [out_dir, fname])

		var cg := cam.global_transform
		frames_meta.append({
			"frame": fnum,
			"time": t,
			"file": fname,
			"fade_alpha": fade_alpha,
			"cam_fov": cam.fov,
			"cam_origin": [cg.origin.x, cg.origin.y, cg.origin.z],
			"cam_bx": [cg.basis.x.x, cg.basis.x.y, cg.basis.x.z],
			"cam_by": [cg.basis.y.x, cg.basis.y.y, cg.basis.y.z],
			"cam_bz": [cg.basis.z.x, cg.basis.z.y, cg.basis.z.z],
		})

	var sg := sky_mi.global_transform
	var meta := {
		"cutscene_id": cid,
		"width": 1280,
		"height": 720,
		"sky_radius_local": sky_radius_local,
		"sky_origin": [sg.origin.x, sg.origin.y, sg.origin.z],
		"sky_bx": [sg.basis.x.x, sg.basis.x.y, sg.basis.x.z],
		"sky_by": [sg.basis.y.x, sg.basis.y.y, sg.basis.y.z],
		"sky_bz": [sg.basis.z.x, sg.basis.z.y, sg.basis.z.z],
		"frames": frames_meta,
	}
	var meta_path := "%s/masks_meta.json" % out_dir
	var mf := FileAccess.open(meta_path, FileAccess.WRITE)
	if mf == null:
		printerr("ERROR: Could not write ", meta_path)
		quit(1)
		return
	mf.store_string(JSON.stringify(meta, "\t"))
	mf.close()

	print("BAKED_SKY_MASKS %s: frames=%d -> %s" % [cid, frames_meta.size(), out_dir])
	inst.queue_free()
	quit(0)
