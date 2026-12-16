extends SceneTree

const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const CutsceneShadingProfileScript = preload("res://Cutscenes/Runtime/Config/CutsceneShadingProfile.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")

const CELL_SIZE := 128
const ATLAS_COLS := 4
const ATLAS_OUT_PATH := "res://Cutscenes/Textures/TEX_Enemy_Impostor_Atlas.png"
const QUAD_OUT_PATH := "res://Cutscenes/Actors/Meshes/enemy_impostor_quad.res"


func _initialize() -> void:
	_bake()


func _load_posed_lod(kind: String, col: int) -> Node3D:
	var lod_glb := "%s/crowd_lods/%s_pose%d_lod.glb" % [PipelinePaths.get_staging_root(), kind, col]
	if not FileAccess.file_exists(lod_glb):
		return null
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(lod_glb, st) != OK:
		return null
	return doc.generate_scene(st) as Node3D


func _bake() -> void:
	var toon_shader := load(CutsceneShadingScript.TOON_SHADER_PATH) as Shader
	if toon_shader == null:
		printerr("IMPOSTOR BAKE ERROR: Missing toon shader")
		quit(1)
		return

	var vp := SubViewport.new()
	vp.size = Vector2i(CELL_SIZE, CELL_SIZE)
	vp.transparent_bg = true
	vp.own_world_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.msaa_3d = Viewport.MSAA_DISABLED
	get_root().add_child(vp)

	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.0, 0.0, 0.0, 0.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.65, 0.68, 0.72, 1.0)
	env.ambient_light_energy = 0.65
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false
	we.environment = env
	vp.add_child(we)

	var light := DirectionalLight3D.new()
	light.light_energy = 2.8
	light.rotation_degrees = Vector3(-35.0, 28.0, 0.0)
	vp.add_child(light)

	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.near = 0.1
	cam.far = 50.0
	cam.current = true
	vp.add_child(cam)
	await process_frame

	var imp_profile := CutsceneShadingProfileScript.new()
	imp_profile.shadow_mix = 0.32
	imp_profile.shadow_threshold = 0.38
	imp_profile.shadow_color = Color(0.02, 0.03, 0.10, 1.0)
	imp_profile.rim_color = CutsceneShadingScript.DEFAULT_RIM_COLOR
	imp_profile.rim_strength = 0.18
	imp_profile.rim_ior = 0.94

	var rules := CutsceneMaterialCompiler.load_rules()
	var atlas_rows := CutsceneMaterialCompiler.get_impostor_atlas_rows(rules)
	var atlas := Image.create(CELL_SIZE * ATLAS_COLS, CELL_SIZE * atlas_rows, false, Image.FORMAT_RGBA8)
	atlas.fill(Color(0.0, 0.0, 0.0, 0.0))

	var variants := CutsceneMaterialCompiler.get_impostor_variants(rules)
	for idx in variants.size():
		var item: Dictionary = variants[idx]
		var col := idx % ATLAS_COLS
		var row := idx / ATLAS_COLS
		var kind := str(item["kind"])

		var inst := _load_posed_lod(kind, col)
		if inst == null:
			var ps := load(str(item["scene"])) as PackedScene
			if ps == null:
				printerr("IMPOSTOR BAKE ERROR: Cannot load ", item["scene"])
				quit(1)
				return
			inst = ps.instantiate() as Node3D
		vp.add_child(inst)

		var mi := inst.find_child("*MESH*", true, false) as MeshInstance3D
		if mi == null or mi.mesh == null:
			mi = CutsceneMeshGeometry.find_first_mesh_instance(inst, true)
		if mi == null or mi.mesh == null:
			printerr("IMPOSTOR BAKE ERROR: Missing mesh for ", kind, " col=", col)
			quit(1)
			return
		var tex_path := str(item.get("texture", ""))
		var mat := CutsceneShadingScript.make_toon_material(tex_path, imp_profile, CutsceneShadingScript.DEFAULT_RIM_COLOR, false, toon_shader)
		mi.set_surface_override_material(0, mat)

		# Frame camera uniformly around gd_max * 1.15 so quad scaling by (src_max * 1.15) matches 1:1
		var aabb := mi.mesh.get_aabb()
		var gd_max := maxf(aabb.size.x, maxf(aabb.size.y, aabb.size.z))
		var span := gd_max * 1.15
		var cx := aabb.position.x + aabb.size.x * 0.5
		var cz := aabb.position.z + aabb.size.z * 0.5
		var bot_y := aabb.position.y - span * 0.02
		var cy := bot_y + span * 0.5
		cam.size = span
		cam.look_at_from_position(Vector3(cx, cy, cz + 10.0), Vector3(cx, cy, cz), Vector3.UP)

		await process_frame
		await process_frame

		var cell_img := vp.get_texture().get_image()
		if cell_img == null:
			printerr("IMPOSTOR BAKE ERROR: Null viewport image at ", idx)
			quit(1)
			return
		if cell_img.get_format() != Image.FORMAT_RGBA8:
			cell_img.convert(Image.FORMAT_RGBA8)

		atlas.blit_rect(cell_img, Rect2i(0, 0, CELL_SIZE, CELL_SIZE), Vector2i(col * CELL_SIZE, row * CELL_SIZE))
		vp.remove_child(inst)
		inst.queue_free()

	atlas.save_png(ProjectSettings.globalize_path(ATLAS_OUT_PATH))
	print("BAKED ENEMY IMPOSTOR ATLAS %dx%d -> %s" % [atlas.get_width(), atlas.get_height(), ATLAS_OUT_PATH])

	# Save unit bottom-pivoted billboard QuadMesh (matching bot_y offset cleanly)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://Cutscenes/Actors/Meshes"))
	var qm := QuadMesh.new()
	qm.size = Vector2(1.0, 1.0)
	qm.center_offset = Vector3(0.0, 0.48, 0.0)
	ResourceSaver.save(qm, QUAD_OUT_PATH)
	print("SAVED IMPOSTOR QUAD -> %s" % QUAD_OUT_PATH)

	vp.queue_free()
	quit(0)
