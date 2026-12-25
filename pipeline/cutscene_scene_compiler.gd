class_name CutsceneSceneCompiler
extends RefCounted

const CutsceneCatalogScript = preload("res://Cutscenes/Runtime/CutsceneCatalog.gd")
const CutsceneShadingScript = preload("res://Cutscenes/Runtime/CutsceneShading.gd")
const PipelinePaths = preload("res://Tools/CutscenePipeline/pipeline_paths.gd")
const CutsceneMaterialCompiler = preload("res://Tools/CutscenePipeline/cutscene_material_compiler.gd")
const CutsceneMeshGeometry = preload("res://Tools/CutscenePipeline/cutscene_mesh_geometry.gd")
const CutsceneTrackCompiler = preload("res://Tools/CutscenePipeline/cutscene_track_compiler.gd")
const CutsceneSceneValidator = preload("res://Tools/CutscenePipeline/cutscene_scene_validator.gd")

const DEFAULT_OUTPUT_ROOT := "res://Cutscenes"
const DEFAULT_MAX_ANIM_BYTES := 1258291 # 1.2 MB combined (director .res + cam_anim .res + imported animlibs)
const DEFAULT_MAX_TSCN_BYTES := 102400  # 100 KB

const MATERIAL_RULES_PATH := "res://Tools/CutscenePipeline/material_rules.json"
const MANIFESTS_PATH := "res://Tools/CutscenePipeline/manifests.json"
const CONTROLLER_SCRIPT_PATH := "res://Cutscenes/Runtime/CutsceneController.gd"


class CompileSpec extends RefCounted:
	var cutscene_id: String = ""
	var timeline: Dictionary = {}
	var props_scene: Node3D = null
	var props_glb_path: String = ""
	var rules: Dictionary = {}
	var manifests: Dictionary = {}
	var output_root: String = ""
	var scene_path_override: String = ""
	var staging_root: String = ""
	var max_anim_bytes: int = DEFAULT_MAX_ANIM_BYTES
	var max_tscn_bytes: int = DEFAULT_MAX_TSCN_BYTES
	var load_gpu_resources: bool = true


class CompileError extends RefCounted:
	var code: StringName = &""
	var stage: StringName = &""
	var message: String = ""
	var node_path: String = ""

	static func make(p_stage: StringName, p_code: StringName, p_message: String, p_node_path: String = "") -> CompileError:
		var e := CompileError.new()
		e.stage = p_stage
		e.code = p_code
		e.message = p_message
		e.node_path = p_node_path
		return e


class CompileResult extends RefCounted:
	var ok: bool = false
	var cutscene_id: String = ""
	var scene_path: String = ""
	var config_path: String = ""
	var anim_path: String = ""
	var cam_anim_path: String = ""
	var env_path: String = ""
	var artifact_paths: PackedStringArray = PackedStringArray()
	var errors: Array[CompileError] = []

	var director_anim_bytes: int = 0
	var cam_anim_bytes: int = 0
	var imported_lib_bytes: int = 0
	var total_anim_bytes: int = 0
	var tscn_bytes: int = 0
	var max_anim_bytes: int = DEFAULT_MAX_ANIM_BYTES
	var max_tscn_bytes: int = DEFAULT_MAX_TSCN_BYTES

	var director_track_count: int = 0
	var camera_track_count: int = 0
	var validated_actor_clips: int = 0
	var validated_actor_tracks: int = 0
	var validated_material_count: int = 0

	func has_error(code: StringName) -> bool:
		for e in errors:
			if e != null and e.code == code:
				return true
		return false

	func error_messages() -> PackedStringArray:
		var out := PackedStringArray()
		for e in errors:
			if e != null:
				out.append("[%s/%s] %s" % [e.stage, e.code, e.message])
		return out


class _CompileContext extends RefCounted:
	var cid: String = ""
	var duration: float = 10.0
	var tl: Dictionary = {}
	var mats_meta: Dictionary = {}
	var rules: Dictionary = {}
	var manifests: Dictionary = {}
	var staging_root: String = ""
	var scenes_dir: String = ""
	var data_dir: String = ""
	var props_dir: String = ""
	var actor_meshes_dir: String = ""
	var scene_path: String = ""
	var max_anim_bytes: int = DEFAULT_MAX_ANIM_BYTES
	var max_tscn_bytes: int = DEFAULT_MAX_TSCN_BYTES
	var mat_compiler: RefCounted = null

	var root: Node3D = null
	var fade_rect: ColorRect = null
	var lights_dir: Node3D = null
	var cams_dir: Node3D = null
	var actors_dir: Node3D = null
	var props_dir_node: Node3D = null
	var crowds_dir: Node3D = null
	var vfx_dir: Node3D = null
	var audio_dir: Node3D = null
	var cfg_res: CutsceneConfig = null
	var anim: Animation = null
	var cam_anim: Animation = null

	var clean_to_raw: Dictionary = {}
	var loaded_cutscene_libs: Dictionary = {}
	var actor_nodes: Dictionary = {}
	var actor_cfgs_by_clean: Dictionary = {}
	var actor_cfgs_by_raw: Dictionary = {}
	var cam_nodes: Dictionary = {}
	var prop_node_map: Dictionary = {}
	var opacity_anim_targets: Dictionary = {}
	var bone_att_list: Array[Dictionary] = []
	var mat_cache: Dictionary = {}
	var mm_mat_cache: Dictionary = {}
	var mesh_res_cache: Dictionary = {}
	var enemy_mesh_cache: Dictionary = {}
	var mesh_counter: int = 0
	var sky_tex_path: String = ""
	var sky_uses_repo_glb: bool = false
	var vfx_opacity_scales: Dictionary = {}

	var owned_temp_nodes: Array[Node] = []
	var res: CompileResult = null

	func add_error(stage: StringName, code: StringName, message: String, node_path: String = "") -> void:
		res.errors.append(CompileError.make(stage, code, message, node_path))

	func add_dict_errors(err_dicts: Array) -> void:
		for d_v in err_dicts:
			if d_v is Dictionary:
				var d := d_v as Dictionary
				add_error(
					StringName(str(d.get("stage", "compile"))),
					StringName(str(d.get("code", "COMPILE_ERROR"))),
					str(d.get("message", "")),
					str(d.get("node_path", ""))
				)

	func track_temp(n: Node) -> void:
		if n != null and not owned_temp_nodes.has(n):
			owned_temp_nodes.append(n)

	func dispose() -> void:
		for n in owned_temp_nodes:
			if is_instance_valid(n) and n.get_parent() == null:
				n.free()
		owned_temp_nodes.clear()
		if is_instance_valid(root):
			root.free()
		root = null


var _default_rules: Dictionary = {}
var _default_manifests: Dictionary = {}
var _default_mat_compiler: RefCounted = null
var _default_init_errors: Array[CompileError] = []
var _defaults_loaded: bool = false


func compile_from_disk(
	cutscene_id: String,
	output_root: String = DEFAULT_OUTPUT_ROOT,
	max_anim_bytes: int = DEFAULT_MAX_ANIM_BYTES,
	max_tscn_bytes: int = DEFAULT_MAX_TSCN_BYTES
) -> CompileResult:
	var res := CompileResult.new()
	res.cutscene_id = cutscene_id
	res.max_anim_bytes = max_anim_bytes
	res.max_tscn_bytes = max_tscn_bytes

	if cutscene_id.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "cutscene_id must not be empty"))
		return res
	if output_root.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "output_root must not be empty"))
		return res

	if not _ensure_defaults_loaded():
		for e in _default_init_errors:
			res.errors.append(e)
		return res

	var tl_path := PipelinePaths.timeline_path(cutscene_id)
	if not FileAccess.file_exists(tl_path):
		res.errors.append(CompileError.make(&"inputs", &"INPUT_LOAD_FAILED", "Missing timeline JSON: %s" % tl_path, tl_path))
		return res
	var tl := PipelinePaths.load_json_dict(tl_path)
	if tl.is_empty():
		res.errors.append(CompileError.make(&"inputs", &"INPUT_LOAD_FAILED", "Invalid timeline JSON: %s" % tl_path, tl_path))
		return res

	var spec := CompileSpec.new()
	spec.cutscene_id = cutscene_id
	spec.timeline = tl
	spec.props_glb_path = PipelinePaths.props_glb_path(cutscene_id)
	spec.rules = _default_rules
	spec.manifests = _default_manifests
	spec.output_root = output_root
	if output_root == DEFAULT_OUTPUT_ROOT:
		spec.scene_path_override = CutsceneCatalogScript.scene_path_for(cutscene_id)
	spec.staging_root = PipelinePaths.get_staging_root()
	spec.max_anim_bytes = max_anim_bytes
	spec.max_tscn_bytes = max_tscn_bytes
	spec.load_gpu_resources = true
	return _compile_internal(spec, _default_mat_compiler)


func compile(spec: CompileSpec) -> CompileResult:
	return _compile_internal(spec, null)


func _ensure_defaults_loaded() -> bool:
	if _defaults_loaded:
		return _default_mat_compiler != null and _default_init_errors.is_empty()
	_defaults_loaded = true
	_default_init_errors.clear()
	_default_rules = PipelinePaths.load_json_dict(MATERIAL_RULES_PATH)
	if _default_rules.is_empty():
		_default_init_errors.append(CompileError.make(&"config", &"RESOURCE_INIT_FAILED", "Invalid JSON in %s" % MATERIAL_RULES_PATH, MATERIAL_RULES_PATH))
		return false
	_default_manifests = PipelinePaths.load_json_dict(MANIFESTS_PATH)
	var mc := CutsceneMaterialCompiler.new()
	var init_errs: Array = []
	if not mc.init_from_dicts(_default_rules, _default_manifests, true, init_errs):
		for d_v in init_errs:
			if d_v is Dictionary:
				var d := d_v as Dictionary
				_default_init_errors.append(CompileError.make(
					StringName(str(d.get("stage", "config"))),
					StringName(str(d.get("code", "RESOURCE_INIT_FAILED"))),
					str(d.get("message", "")),
					str(d.get("node_path", ""))
				))
		if _default_init_errors.is_empty():
			_default_init_errors.append(CompileError.make(&"config", &"RESOURCE_INIT_FAILED", "Failed to initialize default material compiler"))
		return false
	_default_mat_compiler = mc
	return true


func _compile_internal(spec: CompileSpec, cached_mat_compiler: RefCounted) -> CompileResult:
	var res := CompileResult.new()
	if spec == null:
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "CompileSpec must not be null"))
		return res
	res.cutscene_id = spec.cutscene_id
	res.max_anim_bytes = spec.max_anim_bytes
	res.max_tscn_bytes = spec.max_tscn_bytes

	if spec.cutscene_id.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "cutscene_id must not be empty"))
		return res
	if spec.output_root.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "output_root must not be empty"))
		return res
	if spec.timeline.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "timeline must not be empty"))
		return res
	if spec.props_scene != null and not spec.props_glb_path.is_empty():
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "props_scene and props_glb_path are mutually exclusive"))
		return res
	if spec.max_anim_bytes < 0 or spec.max_tscn_bytes < 0:
		res.errors.append(CompileError.make(&"options", &"INVALID_SPEC", "Budget caps must be non-negative"))
		return res

	var root_dir := spec.output_root.trim_suffix("/")
	var ctx := _CompileContext.new()
	ctx.res = res
	ctx.cid = spec.cutscene_id
	ctx.tl = spec.timeline
	ctx.mats_meta = ctx.tl.get("materials", {})
	ctx.rules = spec.rules
	ctx.manifests = spec.manifests
	ctx.staging_root = spec.staging_root
	ctx.scenes_dir = "%s/Scenes" % root_dir
	ctx.data_dir = "%s/Data" % root_dir
	ctx.props_dir = "%s/Props" % root_dir
	ctx.actor_meshes_dir = "%s/Actors/Meshes" % root_dir
	ctx.scene_path = spec.scene_path_override if not spec.scene_path_override.is_empty() else ("%s/%s.tscn" % [ctx.scenes_dir, ctx.cid])
	ctx.max_anim_bytes = spec.max_anim_bytes
	ctx.max_tscn_bytes = spec.max_tscn_bytes
	ctx.duration = float(ctx.tl.get("duration", 10.0))

	if cached_mat_compiler != null:
		ctx.mat_compiler = cached_mat_compiler
	else:
		var mc := CutsceneMaterialCompiler.new()
		var init_errs: Array = []
		if spec.rules.is_empty():
			# Minimal PBR defaults when caller passes empty rules dict in synthetic compile()
			mc.rules = {}
			mc.manifests = spec.manifests
		elif not mc.init_from_dicts(spec.rules, spec.manifests, spec.load_gpu_resources, init_errs):
			ctx.add_dict_errors(init_errs)
			ctx.dispose()
			return res
		ctx.mat_compiler = mc

	_execute_pipeline(ctx, spec)
	ctx.dispose()
	return res


func _execute_pipeline(ctx: _CompileContext, spec: CompileSpec) -> void:
	_ensure_dir(ctx.scenes_dir)
	_ensure_dir(ctx.data_dir)
	_ensure_dir(ctx.props_dir)
	_clean_stale_outputs(ctx)

	var ctrl_script := load(CONTROLLER_SCRIPT_PATH) as Script
	if ctrl_script == null:
		ctx.add_error(&"config", &"RESOURCE_INIT_FAILED", "Missing controller script: %s" % CONTROLLER_SCRIPT_PATH, CONTROLLER_SCRIPT_PATH)
		return

	ctx.root = Node3D.new()
	ctx.root.name = ctx.cid
	ctx.root.set_script(ctrl_script)
	ctx.root.set("cutscene_id", ctx.cid)
	ctx.root.set("duration", ctx.duration)
	ctx.root.set("animation_name", &"cutscene")
	ctx.cfg_res = CutsceneConfig.new()

	# 1. WorldEnvironment
	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	var env := Environment.new()
	var bg_arr: Array = ctx.tl.get("world_bg_color", [0.15, 0.6, 0.95])
	var bg_col := Color(float(bg_arr[0]), float(bg_arr[1]), float(bg_arr[2]))
	env.background_mode = Environment.BG_COLOR
	env.background_color = bg_col
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = bg_col.lerp(Color.WHITE, 0.35)
	env.ambient_light_energy = float(ctx.tl.get("ambient_energy", 0.45)) * 0.40
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false
	var env_res_path := "%s/%s_env.res" % [ctx.data_dir, ctx.cid]
	var saved_env := _save_and_reload_res(ctx, env, env_res_path) as Environment
	if saved_env == null:
		return
	ctx.res.env_path = env_res_path
	world_env.environment = saved_env
	ctx.root.add_child(world_env)
	world_env.owner = ctx.root

	# 2. FadeLayer
	var fade_layer := CanvasLayer.new()
	fade_layer.name = "FadeLayer"
	fade_layer.layer = 10
	ctx.root.add_child(fade_layer)
	fade_layer.owner = ctx.root
	ctx.fade_rect = ColorRect.new()
	ctx.fade_rect.name = "FadeRect"
	ctx.fade_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	ctx.fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ctx.fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)
	fade_layer.add_child(ctx.fade_rect)
	ctx.fade_rect.owner = ctx.root

	# 3. Containers
	ctx.lights_dir = _add_container(ctx, "Lights")
	ctx.cams_dir = _add_container(ctx, "Cameras")
	ctx.actors_dir = _add_container(ctx, "Actors")
	ctx.props_dir_node = _add_container(ctx, "PropsVFX")
	ctx.crowds_dir = _add_container(ctx, "Crowds")
	ctx.vfx_dir = _add_container(ctx, "VFX")
	ctx.audio_dir = _add_container(ctx, "Audio")

	# 4. Director Animation + Lossless Camera Animation
	ctx.anim = Animation.new()
	ctx.anim.length = ctx.duration
	ctx.anim.step = 1.0 / 60.0
	ctx.anim.loop_mode = Animation.LOOP_NONE
	ctx.cam_anim = Animation.new()
	ctx.cam_anim.length = ctx.duration
	ctx.cam_anim.step = 1.0 / 60.0
	ctx.cam_anim.loop_mode = Animation.LOOP_NONE

	var name_map: Dictionary = ctx.tl.get("name_map", {})
	for raw_k in name_map.keys():
		ctx.clean_to_raw[str(name_map[raw_k])] = str(raw_k)

	# 5. Imported AnimationLibraries
	var anim_libs_meta: Dictionary = ctx.tl.get("anim_libs", {})
	for rig_k in anim_libs_meta.keys():
		var lib_path := str(anim_libs_meta[rig_k])
		var lib := load(lib_path) as AnimationLibrary
		if lib == null:
			ctx.add_error(&"actors", &"ACTOR_LOAD_FAILED", "Failed to load imported AnimationLibrary: %s" % lib_path, lib_path)
			return
		ctx.loaded_cutscene_libs[str(rig_k)] = lib

	# 6. Actors + root tracks + clip tracks + self-contained Auto-Actors
	if not _build_actors(ctx):
		return
	if not _build_auto_actors(ctx):
		return

	# 7. Cameras + cuts (before props so camera-attached VFX can parent cleanly)
	ctx.cam_nodes = CutsceneTrackCompiler.build_cameras(ctx.tl.get("cameras", {}), ctx.cams_dir, ctx.root, ctx.cam_anim)

	# 8. Props ingestion (borrowed Node3D duplicate, GLB, or empty props tree)
	var working_props: Node3D = null
	if spec.props_scene != null:
		working_props = spec.props_scene.duplicate(0) as Node3D
		if working_props == null:
			ctx.add_error(&"inputs", &"INPUT_LOAD_FAILED", "Failed to duplicate injected props_scene")
			return
		ctx.track_temp(working_props)
	elif not spec.props_glb_path.is_empty():
		var loaded_props := _load_glb(ctx, spec.props_glb_path)
		if loaded_props == null:
			return
		working_props = loaded_props as Node3D
		ctx.track_temp(working_props)

	ctx.sky_tex_path = str(ctx.manifests.get(ctx.cid, {}).get("sky_texture", ctx.tl.get("sky_texture", "")))
	if working_props != null:
		_ingest_props(ctx, working_props)

	_build_form_swaps(ctx)

	var skip_xform_nodes: Dictionary = {}
	for b_entry in ctx.bone_att_list:
		skip_xform_nodes[str(b_entry.get("node", ""))] = true

	if working_props != null:
		var props_ap := working_props.find_child("AnimationPlayer", true, false) as AnimationPlayer
		if props_ap != null:
			var prop_shift := float(ctx.tl.get("frame_start", 1)) / maxf(float(ctx.tl.get("fps", 30.0)), 1.0)
			for an in props_ap.get_animation_list():
				var src_anim := props_ap.get_animation(an)
				CutsceneTrackCompiler.copy_prop_tracks(src_anim, ctx.anim, ctx.prop_node_map, ctx.clean_to_raw, ctx.root, skip_xform_nodes, prop_shift)

	CutsceneTrackCompiler.build_opacity_tracks(ctx.opacity_anim_targets, ctx.mats_meta, ctx.root, ctx.anim, ctx.vfx_opacity_scales)

	# 9. Lights
	CutsceneTrackCompiler.build_lights(ctx.tl.get("lights", []), ctx.lights_dir, ctx.root, ctx.anim)

	# 10. Visibility & Fade tracks + Static prop batching + Actor mesh/frustum metadata
	CutsceneTrackCompiler.build_visibility_tracks(ctx.tl.get("visibility", {}), ctx.tl.get("vis_parents", {}), ctx.clean_to_raw, ctx.actor_nodes, ctx.prop_node_map, ctx.root, ctx.anim, ctx.actor_cfgs_by_clean)
	CutsceneTrackCompiler.build_fade_tracks(ctx.tl.get("fade_objects", []), ctx.mats_meta, ctx.fade_rect, ctx.anim, ctx.rules, ctx.manifests, ctx.cid)
	CutsceneMeshGeometry.batch_static_identical_children(ctx.props_dir_node, ctx.cams_dir, ctx.anim, ctx.cfg_res, ctx.root, ctx.cid, ctx.props_dir, false)
	CutsceneTrackCompiler.populate_actor_used_meshes_and_windows(ctx.tl, ctx.anim, ctx.cfg_res, ctx.actor_nodes, ctx.actor_cfgs_by_raw, ctx.duration)

	# 11. GeoNodes armies + Crowds + Rain
	_build_geonodes(ctx, ctx.tl.get("geonodes", []), ctx.tl.get("visibility", {}), ctx.tl.get("cameras", {}))
	_build_crowds(ctx, ctx.tl.get("crowd_static", []), ctx.tl.get("crowd_animated", []), ctx.tl.get("cameras", {}))
	if bool(ctx.tl.get("has_rain", false)):
		_build_rain(ctx)

	# 12. Audio cues & Timeline Marker Events
	ctx.cfg_res.audio_cues = _build_audio_cues(ctx, ctx.tl.get("audio_cues", []))
	ctx.cfg_res.events = _build_events(ctx.tl.get("events", []))

	# 13. ShaderPrewarmRig & Config Resource
	var all_mats: Dictionary = ctx.mat_cache.duplicate()
	for mk in ctx.mm_mat_cache.keys():
		all_mats["__mm__" + str(mk)] = ctx.mm_mat_cache[mk]
	_build_prewarm_rig(all_mats, ctx.root)

	var cfg_res_path := "%s/%s_config.res" % [ctx.data_dir, ctx.cid]
	var saved_cfg := _save_and_reload_res(ctx, ctx.cfg_res, cfg_res_path) as CutsceneConfig
	if saved_cfg == null:
		return
	ctx.res.config_path = cfg_res_path
	ctx.root.set("config", saved_cfg)

	# 14. Optimize & compress director Animation; keep camera tracks lossless
	CutsceneTrackCompiler.strip_identity_tracks(ctx.anim)
	ctx.anim.optimize(0.001, 0.001, 3)
	ctx.anim.compress(32768, 120, 4.0)

	var anim_res_path := "%s/%s_anim.res" % [ctx.data_dir, ctx.cid]
	var saved_anim := _save_and_reload_res(ctx, ctx.anim, anim_res_path) as Animation
	if saved_anim == null:
		return
	ctx.res.anim_path = anim_res_path

	var cam_anim_res_path := "%s/%s_cam_anim.res" % [ctx.data_dir, ctx.cid]
	var saved_cam_anim := _save_and_reload_res(ctx, ctx.cam_anim, cam_anim_res_path) as Animation
	if saved_cam_anim == null:
		return
	ctx.res.cam_anim_path = cam_anim_res_path

	var ap := AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	var lib_dir := AnimationLibrary.new()
	lib_dir.add_animation(&"cutscene", saved_anim)
	ap.add_animation_library(&"", lib_dir)
	ctx.root.add_child(ap)
	ap.owner = ctx.root

	var cam_ap := AnimationPlayer.new()
	cam_ap.name = "CameraAnimPlayer"
	cam_ap.root_node = NodePath("..")
	var cam_lib := AnimationLibrary.new()
	cam_lib.add_animation(&"camera", saved_cam_anim)
	cam_ap.add_animation_library(&"", cam_lib)
	ctx.cams_dir.add_child(cam_ap)
	cam_ap.owner = ctx.root

	# 15. Run ALL 5 validation gates before deciding pass/fail
	var dir_check := CutsceneSceneValidator.check_animation_tracks(ctx.root, saved_anim, &"validate_tracks")
	ctx.res.director_track_count = int(dir_check["track_count"])
	ctx.add_dict_errors(dir_check["errors"])

	var cam_check := CutsceneSceneValidator.check_animation_tracks(ctx.cams_dir, saved_cam_anim, &"validate_camera_tracks")
	ctx.res.camera_track_count = int(cam_check["track_count"])
	ctx.add_dict_errors(cam_check["errors"])

	var act_check := CutsceneSceneValidator.check_actor_libraries(ctx.actor_nodes, ctx.cfg_res.actor_configs, ctx.cfg_res.actor_clip_tracks)
	ctx.res.validated_actor_clips = int(act_check["validated_clips"])
	ctx.res.validated_actor_tracks = int(act_check["validated_tracks"])
	ctx.add_dict_errors(act_check["errors"])

	var sw_check := CutsceneSceneValidator.check_material_swaps(ctx.root, ctx.cfg_res.material_swaps)
	ctx.add_dict_errors(sw_check["errors"])

	ctx.res.validated_material_count = all_mats.size()
	var tex_errs: Array[Dictionary] = ctx.mat_compiler.collect_material_texture_errors(all_mats)
	ctx.add_dict_errors(tex_errs)

	if not ctx.res.errors.is_empty():
		return

	# 16. Pack & save .tscn and validate Web size budgets
	var packed := PackedScene.new()
	var pack_err := packed.pack(ctx.root)
	if pack_err != OK:
		ctx.add_error(&"serialize", &"ARTIFACT_SAVE_FAILED", "Failed to pack scene %s (err=%d)" % [ctx.scene_path, pack_err], ctx.scene_path)
		return
	var save_scene_err := ResourceSaver.save(packed, ctx.scene_path)
	if save_scene_err != OK:
		ctx.add_error(&"serialize", &"ARTIFACT_SAVE_FAILED", "Failed to save scene %s (err=%d)" % [ctx.scene_path, save_scene_err], ctx.scene_path)
		return
	ctx.res.scene_path = ctx.scene_path
	ctx.res.artifact_paths.append(ctx.scene_path)

	ctx.res.director_anim_bytes = FileAccess.get_file_as_bytes(anim_res_path).size()
	ctx.res.cam_anim_bytes = FileAccess.get_file_as_bytes(cam_anim_res_path).size()
	ctx.res.imported_lib_bytes = _sum_imported_animlib_bytes(anim_libs_meta)
	ctx.res.tscn_bytes = FileAccess.get_file_as_bytes(ctx.scene_path).size()
	var bud := CutsceneSceneValidator.check_scene_budgets(
		ctx.res.director_anim_bytes,
		ctx.res.cam_anim_bytes,
		ctx.res.imported_lib_bytes,
		ctx.res.tscn_bytes,
		ctx.max_anim_bytes,
		ctx.max_tscn_bytes
	)
	ctx.res.total_anim_bytes = int(bud["total_anim_bytes"])
	ctx.add_dict_errors(bud["errors"])
	ctx.res.ok = ctx.res.errors.is_empty()


func _add_container(ctx: _CompileContext, node_name: String) -> Node3D:
	var n := Node3D.new()
	n.name = node_name
	ctx.root.add_child(n)
	n.owner = ctx.root
	return n


func _ensure_dir(res_dir: String) -> void:
	if not res_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(res_dir))


func _save_and_reload_res(ctx: _CompileContext, resource: Resource, path: String) -> Resource:
	_ensure_dir(path.get_base_dir())
	var err := ResourceSaver.save(resource, path)
	if err != OK:
		ctx.add_error(&"serialize", &"ARTIFACT_SAVE_FAILED", "Failed to save resource %s (err=%d)" % [path, err], path)
		return null
	ctx.res.artifact_paths.append(path)
	var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if loaded == null:
		ctx.add_error(&"serialize", &"ARTIFACT_SAVE_FAILED", "Failed to reload resource %s" % path, path)
		return null
	return loaded


func _load_glb(ctx: _CompileContext, path: String) -> Node:
	if not FileAccess.file_exists(path):
		ctx.add_error(&"inputs", &"INPUT_LOAD_FAILED", "Missing GLB file: %s" % path, path)
		return null
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	state.set_bake_fps(60.0)
	var err := doc.append_from_file(path, state)
	if err != OK:
		ctx.add_error(&"inputs", &"INPUT_LOAD_FAILED", "GLTF append_from_file failed for %s (err=%d)" % [path, err], path)
		return null
	return doc.generate_scene(state)


func _clean_stale_outputs(ctx: _CompileContext) -> void:
	var cid := ctx.cid
	for info in [
		[ctx.props_dir, ["%s_m" % cid, "%s_batch_" % cid, "%s_aa_" % cid]],
		[ctx.data_dir, ["%s_gn_" % cid, "%s_crowd_" % cid, "%s_cam_anim" % cid, "%s_config" % cid, "%s_aa_" % cid]],
	]:
		var dir_path: String = info[0]
		var prefixes: Array = info[1]
		var d := DirAccess.open(dir_path)
		if d == null:
			continue
		d.list_dir_begin()
		var fn := d.get_next()
		while not fn.is_empty():
			if not d.current_is_dir() and fn.ends_with(".res"):
				for pfx in prefixes:
					if fn.begins_with(str(pfx)):
						DirAccess.remove_absolute(ProjectSettings.globalize_path("%s/%s" % [dir_path, fn]))
						break
			fn = d.get_next()
		d.list_dir_end()


func _build_actors(ctx: _CompileContext) -> bool:
	var actors_meta: Dictionary = ctx.tl.get("actors", {})
	var actor_root_tracks: Dictionary = ctx.tl.get("actor_root_tracks", {})
	var mf_actors: Dictionary = ctx.manifests.get(ctx.cid, {}).get("actors", {})
	var rig_catalog: Dictionary = CutsceneMaterialCompiler.get_rig_catalog(ctx.rules)
	var enemy_catalog: Dictionary = ctx.rules.get("enemy_catalog", {})

	for raw_name in actors_meta.keys():
		var cfg: Dictionary = actors_meta[raw_name]
		var mf_actor: Dictionary = mf_actors.get(raw_name, {})
		var clean := CutsceneTrackCompiler.clean_name(str(raw_name))
		var scene_path := str(cfg.get("scene", ""))
		var actor_ps := load(scene_path) as PackedScene if not scene_path.is_empty() else null
		if actor_ps == null:
			ctx.add_error(&"actors", &"ACTOR_LOAD_FAILED", "Missing actor scene: %s" % scene_path, scene_path)
			return false
		var inst := actor_ps.instantiate() as Node3D
		inst.name = clean
		ctx.actors_dir.add_child(inst)
		inst.owner = ctx.root

		var skel := inst.find_child("Skeleton3D", true, false) as Skeleton3D
		if skel == null:
			ctx.add_error(&"actors", &"ACTOR_LOAD_FAILED", "Missing Skeleton3D in %s" % clean, clean)
			return false
		var root_pos_arr: Array = cfg.get("root_pos", [0.0, 0.0, 0.0])
		var root_rot_arr: Array = cfg.get("root_rot", [0.0, 0.0, 0.0, 1.0])
		var root_scale_arr: Array = cfg.get("root_scale", [1.0, 1.0, 1.0])
		inst.position = Vector3(float(root_pos_arr[0]), float(root_pos_arr[1]), float(root_pos_arr[2]))
		inst.quaternion = Quaternion(float(root_rot_arr[0]), float(root_rot_arr[1]), float(root_rot_arr[2]), float(root_rot_arr[3])).normalized()
		inst.scale = Vector3(float(root_scale_arr[0]), float(root_scale_arr[1]), float(root_scale_arr[2]))
		ctx.actor_nodes[clean] = inst

		if actor_root_tracks.has(raw_name):
			var rt_samp: Dictionary = actor_root_tracks[raw_name]
			if not rt_samp.get("scale", []).is_empty():
				CutsceneTrackCompiler.write_transform_tracks(ctx.anim, "Actors/" + clean, rt_samp)
			else:
				CutsceneTrackCompiler.write_pos_rot_tracks(ctx.anim, "Actors/" + clean, rt_samp)

		var rig_kind := str(cfg.get("rig_kind", ""))
		var actor_kind := str(cfg.get("kind", ""))
		var sl := scene_path.to_lower()
		if rig_kind.is_empty():
			if rig_catalog.has(actor_kind):
				rig_kind = actor_kind
			elif enemy_catalog.has(actor_kind):
				rig_kind = "enemy"
			else:
				for rk in rig_catalog.keys():
					var ascene := str((rig_catalog[rk] as Dictionary).get("actor_scene", "")).to_lower()
					if not ascene.is_empty() and ascene == sl:
						rig_kind = str(rk)
						break
				if rig_kind.is_empty():
					for ek in enemy_catalog.keys():
						var escene := str((enemy_catalog[ek] as Dictionary).get("actor_scene", "")).to_lower()
						if (not escene.is_empty() and escene == sl) or (str(ek).to_lower() in sl):
							rig_kind = "enemy"
							if actor_kind.is_empty():
								actor_kind = str(ek)
							break
				if rig_kind.is_empty():
					rig_kind = "enemy" if ("enemy" in sl) else "hero"

		var rspec: Dictionary = rig_catalog.get(rig_kind, {})
		var role := str(rspec.get("role", "enemy" if (enemy_catalog.has(actor_kind) or rig_kind == "enemy") else "hero"))
		if actor_kind.is_empty():
			if role == "hero":
				actor_kind = rig_kind
			else:
				for ek in enemy_catalog.keys():
					var escene2 := str((enemy_catalog[ek] as Dictionary).get("actor_scene", "")).to_lower()
					if (not escene2.is_empty() and escene2 == sl) or (str(ek).to_lower() in sl):
						actor_kind = str(ek)
						break
				if actor_kind.is_empty() and not enemy_catalog.is_empty():
					actor_kind = str(enemy_catalog.keys()[0])

		var ac := CutsceneActorConfig.new()
		ac.actor_name = clean
		ac.kind = actor_kind
		ac.rig_role = role
		var smode := str(cfg.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(mf_actor.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(rspec.get("shading_mode", ""))
		if smode.is_empty():
			smode = str(ctx.rules.get("default_material_mode", "pbr"))
		ac.shading_mode = smode
		ac.root_scale = Vector3.ONE
		if ctx.loaded_cutscene_libs.has(rig_kind):
			ac.cutscene_library = ctx.loaded_cutscene_libs[rig_kind] as AnimationLibrary

		if role == "hero":
			var init_form := str(cfg.get("initial_form", "Base"))
			ac.initial_form = init_form
			ac.energy_aura_boost = float(cfg.get("energy_aura_boost", mf_actor.get("energy_aura_boost", 1.0)))
			ac.body_textures = (rspec.get("body_textures", {}) as Dictionary).duplicate()
			ac.face_textures = (rspec.get("face_textures", {}) as Dictionary).duplicate()
			ac.form_mesh_suffixes = (rspec.get("form_mesh_suffixes", {}) as Dictionary).duplicate()
			ac.form_max_shadow_mix = (rspec.get("form_max_shadow_mix", {}) as Dictionary).duplicate()

			var alias_arr := PackedStringArray()
			for af in rspec.get("base_alias_forms", ["Base"]):
				alias_arr.append(str(af))
			ac.base_alias_forms = alias_arr

			var vis_kws := PackedStringArray()
			for vk in rspec.get("body_mesh_keywords", []):
				vis_kws.append(str(vk))
			ac.visible_mesh_keywords = vis_kws

			var en_kws := PackedStringArray()
			for ek_w in rspec.get("energy_mesh_keywords", []):
				en_kws.append(str(ek_w))
			ac.energy_mesh_keywords = en_kws

			ac.unshaded_iris = bool(rspec.get("unshaded_iris", false))
			var recolor_arr := PackedStringArray()
			for rf in rspec.get("iris_recolor_forms", []):
				recolor_arr.append(str(rf))
			ac.iris_recolor_forms = recolor_arr

			var rim_dict: Dictionary = {}
			var raw_rims: Dictionary = rspec.get("form_rim_colors", {})
			for rk_f in raw_rims.keys():
				rim_dict[str(rk_f)] = CutsceneMaterialCompiler.color_from_arr(raw_rims[rk_f] as Array, CutsceneShadingScript.DEFAULT_RIM_COLOR)
			ac.form_rim_colors = rim_dict

			ac.unshaded_override_mesh = str(cfg.get("unshaded_override_mesh", mf_actor.get("unshaded_override_mesh", "")))
			if ac.unshaded_override_mesh.is_empty() and bool(cfg.get("unshaded_override", mf_actor.get("unshaded_override", false))):
				ac.unshaded_override_mesh = str(rspec.get("unshaded_override_mesh", ""))

			var cands_by_slot: Dictionary = (rspec.get("material_candidates", {}) as Dictionary).duplicate()
			var by_init: Dictionary = rspec.get("by_initial_form", {})
			if by_init.has(init_form) and (by_init[init_form] is Dictionary):
				var ov_slots: Dictionary = by_init[init_form]
				for ov_k in ov_slots.keys():
					cands_by_slot[ov_k] = ov_slots[ov_k]
			var built_profiles: Array[CutsceneShadingProfile] = []
			for slot_k in cands_by_slot.keys():
				var slot_s := str(slot_k)
				var def_thr := 0.418 if ("Face" in slot_s) else 0.523
				built_profiles.append(CutsceneMaterialCompiler.extract_shading_profile(ctx.mats_meta, cands_by_slot[slot_k] as Array, slot_s, def_thr))
			ac.shading_profiles = built_profiles
		else:
			var sp_spec: Dictionary = enemy_catalog.get(actor_kind, {})
			var v := str(cfg.get("variant", sp_spec.get("default_variant", "")))
			var det_en := CutsceneMaterialCompiler.detect_enemy_species_and_texture(actor_kind, v, ctx.rules)
			var en_cands: Array = []
			for tmpl in sp_spec.get("material_candidates", []):
				en_cands.append(str(tmpl).replace("{variant}", v))
			ac.variant = v
			ac.texture_path = str(det_en.get("texture_path", ""))
			ac.shading_profiles = [CutsceneMaterialCompiler.extract_shading_profile(ctx.mats_meta, en_cands, "Base", 0.523)]

		ctx.cfg_res.actor_configs.append(ac)
		ctx.actor_cfgs_by_clean[clean] = ac
		ctx.actor_cfgs_by_raw[str(raw_name)] = ac

	var raw_clip_tracks: Array = ctx.tl.get("actor_clip_tracks", [])
	for ct in raw_clip_tracks:
		if not (ct is Dictionary):
			continue
		var ctd := ct as Dictionary
		var track := CutsceneClipTrack.new()
		track.actor = str(ctd.get("actor", ""))
		track.library = StringName(str(ctd.get("library", "cutscene")))
		track.clip = StringName(str(ctd.get("clip", "")))
		track.start = float(ctd.get("start", 0.0))
		track.end = float(ctd.get("end", ctx.duration))
		track.rate = float(ctd.get("rate", 1.0))
		track.offset = float(ctd.get("offset", 0.0))
		track.loop = bool(ctd.get("loop", false))
		ctx.cfg_res.actor_clip_tracks.append(track)
	return true


func _build_auto_actors(ctx: _CompileContext) -> bool:
	var autos: Array = ctx.tl.get("auto_actors", [])
	if autos.is_empty():
		return true
	var aa_mesh_counter := 0
	for ent_v in autos:
		if not (ent_v is Dictionary):
			continue
		var ent := ent_v as Dictionary
		var clean := CutsceneTrackCompiler.clean_name(str(ent.get("name", ent.get("raw_name", "AutoActor"))))
		var glb_path := str(ent.get("glb", ""))
		if glb_path.is_empty():
			continue
		if not glb_path.is_absolute_path() and not glb_path.begins_with("res://") and not glb_path.begins_with("user://") and not ctx.staging_root.is_empty():
			glb_path = ctx.staging_root.path_join(glb_path)
		var loaded_root := _load_glb(ctx, glb_path)
		if loaded_root == null:
			return false
		ctx.track_temp(loaded_root)

		var actor_root := Node3D.new()
		actor_root.name = clean
		ctx.actors_dir.add_child(actor_root)
		actor_root.owner = ctx.root

		var src_ap := loaded_root.find_child("AnimationPlayer", true, false) as AnimationPlayer
		var top_children: Array[Node] = []
		for ch in loaded_root.get_children():
			if ch == src_ap:
				continue
			top_children.append(ch)
		for ch in top_children:
			loaded_root.remove_child(ch)
			_clear_owner_recursive(ch)
			actor_root.add_child(ch)
			_set_owner_recursive(ch, ctx.root)

		# Save every mesh inside the Auto-Actor externally so .tscn stays inline-ArrayMesh-free
		var walk_stack: Array[Node] = [actor_root]
		while not walk_stack.is_empty():
			var cur := walk_stack.pop_back() as Node
			if cur is MeshInstance3D:
				var mi := cur as MeshInstance3D
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.extra_cull_margin = 8.0
				if mi.mesh != null:
					aa_mesh_counter += 1
					var m_path := "%s/%s_aa_%s_m%03d.res" % [ctx.props_dir, ctx.cid, clean, aa_mesh_counter]
					var saved_m := _save_and_reload_res(ctx, mi.mesh, m_path) as Mesh
					if saved_m != null:
						mi.mesh = saved_m
			for c in cur.get_children():
				walk_stack.append(c)

		# Ensure AnimationPlayer sits directly under actor_root for CutsceneController & validator
		var ap := AnimationPlayer.new()
		ap.name = "AnimationPlayer"
		ap.root_node = NodePath("..")
		actor_root.add_child(ap)
		ap.owner = ctx.root

		var clip_anim: Animation = null
		if src_ap != null:
			var time_shift := float(ent.get("frame_start", 1)) / maxf(float(ent.get("fps", 30.0)), 1.0)
			var anim_list := src_ap.get_animation_list()
			for an in anim_list:
				var src_a := src_ap.get_animation(an)
				if src_a == null or src_a.get_track_count() == 0:
					continue
				if clip_anim == null:
					clip_anim = Animation.new()
					clip_anim.length = ctx.duration
					clip_anim.step = 1.0 / 60.0
					clip_anim.loop_mode = Animation.LOOP_NONE
				for ti in src_a.get_track_count():
					var ttype := src_a.track_get_type(ti)
					if ttype == Animation.TYPE_SCALE_3D and CutsceneTrackCompiler.is_identity_scale_track(src_a, ti):
						continue
					var orig_np := src_a.track_get_path(ti)
					var node_names := orig_np.get_concatenated_names()
					var sub_names := orig_np.get_concatenated_subnames()
					if actor_root.get_node_or_null(NodePath(node_names)) == null:
						continue
					var dst_np := NodePath("%s:%s" % [node_names, sub_names]) if not sub_names.is_empty() else NodePath(node_names)
					CutsceneTrackCompiler.clone_track(src_a, ti, clip_anim, dst_np, time_shift, true)

		var saved_lib: AnimationLibrary = null
		if clip_anim != null and clip_anim.get_track_count() > 0:
			CutsceneTrackCompiler.strip_identity_tracks(clip_anim)
			clip_anim.optimize(0.001, 0.001, 3)
			clip_anim.compress(32768, 120, 4.0)
			var lib := AnimationLibrary.new()
			lib.add_animation(&"auto_clip", clip_anim)
			var lib_path := "%s/%s_aa_%s_lib.res" % [ctx.data_dir, ctx.cid, clean]
			saved_lib = _save_and_reload_res(ctx, lib, lib_path) as AnimationLibrary

		ctx.actor_nodes[clean] = actor_root
		var ac := CutsceneActorConfig.new()
		ac.actor_name = clean
		ac.kind = "auto"
		ac.rig_role = "auto"
		ac.shading_mode = "pbr"
		ac.root_scale = Vector3.ONE
		ac.cutscene_library = saved_lib
		ctx.cfg_res.actor_configs.append(ac)
		ctx.actor_cfgs_by_clean[clean] = ac
		ctx.actor_cfgs_by_raw[str(ent.get("raw_name", clean))] = ac

		if saved_lib != null:
			var ct := CutsceneClipTrack.new()
			ct.actor = clean
			ct.library = &"cutscene"
			ct.clip = &"auto_clip"
			ct.start = 0.0
			ct.end = ctx.duration
			ct.rate = 1.0
			ct.offset = 0.0
			ct.loop = false
			ctx.cfg_res.actor_clip_tracks.append(ct)
	return true


func _build_events(raw_events: Array) -> Array[CutsceneEvent]:
	var out: Array[CutsceneEvent] = []
	for ev_v in raw_events:
		if not (ev_v is Dictionary):
			continue
		var d := ev_v as Dictionary
		var ev := CutsceneEvent.new()
		ev.time = maxf(0.0, float(d.get("time", 0.0)))
		ev.name = str(d.get("name", ""))
		ev.kind = str(d.get("kind", "marker"))
		var p_v = d.get("payload", {})
		ev.payload = (p_v as Dictionary).duplicate(true) if p_v is Dictionary else {}
		out.append(ev)
	out.sort_custom(func(a: CutsceneEvent, b: CutsceneEvent) -> bool:
		if not is_equal_approx(a.time, b.time):
			return a.time < b.time
		return a.name < b.name
	)
	return out


func _find_repo_glb_replacement(ctx: _CompileContext, node: Node) -> Dictionary:
	if not (node is MeshInstance3D) or node.get_child_count() > 0:
		return {}
	var mi := node as MeshInstance3D
	if mi.mesh == null:
		return {}
	var nname := String(mi.name)
	for rule_var in ctx.rules.get("repo_mesh_replacements", []):
		if not (rule_var is Dictionary):
			continue
		var r: Dictionary = rule_var
		var pat := str(r.get("pattern", ""))
		if pat.is_empty():
			continue
		var mtype := str(r.get("match", "equals"))
		var matched := false
		if mtype == "equals":
			matched = (nname == pat)
		elif mtype == "startswith":
			matched = nname.begins_with(pat)
		elif mtype == "equals_or_prefix":
			matched = (nname == pat or nname.begins_with(pat + "_"))
		elif mtype == "contains":
			matched = (pat in nname)
		if matched:
			return r
	return {}


func _capture_opacity_target(
	ctx: _CompileContext,
	mat: Material,
	saved_mesh: Mesh,
	mi: MeshInstance3D,
	rel_path: String,
	surf_idx: int,
	mname: String
) -> void:
	if not ctx.mats_meta.has(mname) or ctx.opacity_anim_targets.has(mname):
		return
	var ot: Array = ctx.mats_meta[mname].get("opacity_track", [])
	var dt: Array = ctx.mats_meta[mname].get("dissolve_track", [])
	if mat is ShaderMaterial:
		if ot.size() > 1 or dt.size() > 1:
			ctx.opacity_anim_targets[mname] = "%s:surface_material_override/%d" % [rel_path, surf_idx]
	elif mat == null and ot.size() > 1 and saved_mesh != null:
		var emb_mat := saved_mesh.surface_get_material(surf_idx) as BaseMaterial3D
		if emb_mat != null:
			var pbr_mat := emb_mat.duplicate() as BaseMaterial3D
			pbr_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			mi.set_surface_override_material(surf_idx, pbr_mat)
			ctx.opacity_anim_targets[mname] = "%s:surface_material_override/%d" % [rel_path, surf_idx]


func _ingest_props(ctx: _CompileContext, working_props: Node3D) -> void:
	var prop_parents: Dictionary = ctx.tl.get("prop_parents", {})
	var prop_cam_parents: Dictionary = ctx.tl.get("prop_cam_parents", {})
	var prop_bone_parents: Dictionary = ctx.tl.get("prop_bone_parents", {})

	var top_children: Array[Node] = []
	for ch in working_props.get_children():
		if ch is AnimationPlayer:
			continue
		top_children.append(ch)

	for ch in top_children:
		working_props.remove_child(ch)
		_clear_owner_recursive(ch)
		var ch_raw := str(ctx.clean_to_raw.get(ch.name, ch.name))
		var target_parent: Node = ctx.props_dir_node
		if prop_parents.has(ch_raw) or prop_parents.has(ch.name):
			var p_actor := str(prop_parents.get(ch_raw, prop_parents.get(ch.name, "")))
			var ac := CutsceneTrackCompiler.clean_name(p_actor)
			if ctx.actor_nodes.has(ac):
				target_parent = ctx.actor_nodes[ac]
		elif prop_cam_parents.has(ch_raw) or prop_cam_parents.has(ch.name):
			# props_vfx GLB is exported with cameras excluded, so camera-parented props already
			# carry world-space transforms and animation tracks; reparenting under Camera3D
			# would double-transform them. Keep them under props_dir_node.
			target_parent = ctx.props_dir_node

		var final_node: Node = ch
		var rep := _find_repo_glb_replacement(ctx, ch)
		if not rep.is_empty() and ResourceLoader.exists(str(rep["path"])):
			var orig_mi := ch as MeshInstance3D
			var surf_names: Array[String] = []
			for s in orig_mi.mesh.get_surface_count():
				var om := orig_mi.mesh.surface_get_material(s)
				surf_names.append(om.resource_name if om != null else "")
			var repo_ps := load(str(rep["path"])) as PackedScene
			var inst := repo_ps.instantiate() as Node3D
			inst.name = orig_mi.name
			inst.position = orig_mi.position
			inst.quaternion = orig_mi.quaternion
			var child_mi := CutsceneMeshGeometry.find_first_mesh_instance(inst)
			var mode := str(rep.get("mode", "exact"))
			if mode == "sky_neg_radius":
				inst.scale = -orig_mi.scale / float(rep.get("repo_radius", 23.31))
				ctx.sky_uses_repo_glb = true
			elif mode == "aabb_scale" and child_mi != null and child_mi.mesh != null:
				var orig_sz := orig_mi.mesh.get_aabb().size
				var repo_sz := child_mi.mesh.get_aabb().size
				var rx := orig_sz.x / maxf(repo_sz.x, 0.0001)
				var ry := orig_sz.y / maxf(repo_sz.y, 0.0001)
				var rz := orig_sz.z / maxf(repo_sz.z, 0.0001)
				inst.scale = Vector3(orig_mi.scale.x * rx, orig_mi.scale.y * ry, orig_mi.scale.z * rz)
			else:
				inst.scale = orig_mi.scale
			target_parent.add_child(inst)
			inst.owner = ctx.root
			var inst_rel := str(ctx.root.get_path_to(inst))
			ctx.prop_node_map[inst.name] = inst_rel
			if child_mi != null and child_mi.mesh != null:
				var surf_mats: Array = []
				var child_rel := str(ctx.root.get_path_to(child_mi))
				for s in child_mi.mesh.get_surface_count():
					var mname := surf_names[s] if s < surf_names.size() else ""
					if mname.is_empty():
						var rmat := child_mi.mesh.surface_get_material(s)
						if rmat != null:
							mname = rmat.resource_name
					var ch_aabb := child_mi.mesh.get_aabb()
					var ch_ext := maxf(ch_aabb.size.x * absf(inst.scale.x * child_mi.scale.x), ch_aabb.size.z * absf(inst.scale.z * child_mi.scale.z))
					var mat: Material = ctx.mat_compiler.get_or_build_prop_material(
						inst.name, mname, ctx.tl, ctx.mats_meta, ctx.sky_tex_path,
						ctx.mat_cache, ch_ext, ctx.cid, ctx.sky_uses_repo_glb, ctx.vfx_opacity_scales
					)
					surf_mats.append(mat)
					_capture_opacity_target(ctx, mat, child_mi.mesh, child_mi, child_rel, s, mname)
				var po := CutscenePropOverride.new()
				po.node_path = NodePath(inst_rel)
				for sm_item in surf_mats:
					po.materials.append(sm_item as Material)
				ctx.cfg_res.prop_material_overrides.append(po)
			ch.free()
			final_node = inst
		else:
			target_parent.add_child(ch)
			_set_owner_recursive(ch, ctx.root)
			_process_prop_subtree(ctx, ch)

		var bkey: String = ch_raw if prop_bone_parents.has(ch_raw) else (String(final_node.name) if prop_bone_parents.has(String(final_node.name)) else "")
		if not bkey.is_empty():
			var binfo: Dictionary = prop_bone_parents[bkey]
			var batt := {
				"node": str(ctx.root.get_path_to(final_node)),
				"actor": CutsceneTrackCompiler.clean_name(str(binfo["actor"])),
				"bone": str(binfo["bone"]),
				"local_pos": binfo.get("local_pos", [0.0, 0.0, 0.0]),
				"local_rot": binfo.get("local_rot", [0.0, 0.0, 0.0, 1.0]),
				"local_scale": binfo.get("local_scale", [1.0, 1.0, 1.0]),
			}
			if binfo.has("local_track"):
				batt["local_track"] = binfo["local_track"]
			ctx.bone_att_list.append(batt)

	ctx.cfg_res.bone_attachments.clear()
	for batt_entry in ctx.bone_att_list:
		ctx.cfg_res.bone_attachments.append(CutsceneBoneAttachment.from_dict(batt_entry))


func _process_prop_subtree(ctx: _CompileContext, node: Node) -> void:
	var rel := str(ctx.root.get_path_to(node))
	ctx.prop_node_map[node.name] = rel
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if mi.mesh != null:
			var surf_names: Array[String] = []
			for s in mi.mesh.get_surface_count():
				var om := mi.mesh.surface_get_material(s)
				surf_names.append(om.resource_name if om != null else "")
			var fixed_mesh := CutsceneMeshGeometry.fix_negative_volume_mesh(mi.mesh, mi.name, false)
			var m_key := CutsceneMeshGeometry.mesh_fingerprint(fixed_mesh)
			if not ctx.mesh_res_cache.has(m_key):
				ctx.mesh_counter += 1
				var m_path := "%s/%s_m%03d.res" % [ctx.props_dir, ctx.cid, ctx.mesh_counter]
				var reloaded := _save_and_reload_res(ctx, fixed_mesh, m_path) as Mesh
				ctx.mesh_res_cache[m_key] = reloaded if reloaded != null else fixed_mesh
			var saved_mesh: Mesh = ctx.mesh_res_cache[m_key]
			mi.mesh = saved_mesh
			var m_aabb := saved_mesh.get_aabb()
			var mesh_ext := maxf(m_aabb.size.x * absf(mi.scale.x), m_aabb.size.z * absf(mi.scale.z))
			for s in saved_mesh.get_surface_count():
				var mname := surf_names[s] if s < surf_names.size() else ""
				var mat: Material = ctx.mat_compiler.get_or_build_prop_material(
					mi.name, mname, ctx.tl, ctx.mats_meta, ctx.sky_tex_path,
					ctx.mat_cache, mesh_ext, ctx.cid, ctx.sky_uses_repo_glb, ctx.vfx_opacity_scales
				)
				if mat != null:
					mi.set_surface_override_material(s, mat)
				_capture_opacity_target(ctx, mat, saved_mesh, mi, rel, s, mname)

	for ch in node.get_children():
		_process_prop_subtree(ctx, ch)


func _build_form_swaps(ctx: _CompileContext) -> void:
	var form_swaps: Array = ctx.tl.get("form_swaps", [])
	if form_swaps.is_empty():
		form_swaps = ctx.manifests.get(ctx.cid, {}).get("form_swaps", [])
	if form_swaps.is_empty():
		form_swaps = ctx.tl.get("material_swaps", [])
	var rig_cat_sw: Dictionary = CutsceneMaterialCompiler.get_rig_catalog(ctx.rules)
	for fs in form_swaps:
		if not (fs is Dictionary):
			continue
		var fsd := fs as Dictionary
		var ac_raw := str(fsd.get("actor", ""))
		if ac_raw.is_empty():
			continue
		var ac_clean := CutsceneTrackCompiler.clean_name(ac_raw)
		var actor_inst := ctx.actor_nodes.get(ac_clean) as Node3D
		var ac_cfg := ctx.actor_cfgs_by_raw.get(ac_raw, ctx.actor_cfgs_by_clean.get(ac_clean)) as CutsceneActorConfig
		if actor_inst != null and ac_cfg != null:
			var swap_meshes: Array = (rig_cat_sw.get(ac_cfg.kind, {}) as Dictionary).get("swap_mesh_names", [])
			if swap_meshes.is_empty() and not str(fsd.get("mesh", "")).is_empty():
				swap_meshes = [str(fsd["mesh"])]
			var built_swaps: Array[CutsceneMaterialSwap] = ctx.mat_compiler.build_actor_form_swaps(
				ctx.root,
				actor_inst,
				ac_cfg.initial_form,
				str(fsd.get("to_form", fsd.get("form_after", "Alternate"))),
				float(fsd.get("time", -1.0)),
				ac_cfg,
				ctx.mat_cache,
				swap_meshes
			)
			for sw in built_swaps:
				ctx.cfg_res.material_swaps.append(sw)


func _get_enemy_mesh_and_tex(ctx: _CompileContext, src_name: String, mat_name: String) -> Array:
	var ckey := "%s|%s" % [src_name, mat_name]
	if ctx.enemy_mesh_cache.has(ckey):
		return ctx.enemy_mesh_cache[ckey]
	var detected := CutsceneMaterialCompiler.detect_enemy_species_and_texture(src_name, mat_name, ctx.rules)
	if detected.is_empty():
		var empty_res := [null, "", {}]
		ctx.enemy_mesh_cache[ckey] = empty_res
		return empty_res
	var kind := str(detected["kind"])
	var mesh_scene_path := str(detected["scene_path"])
	var tex_path := str(detected["texture_path"])

	var am_path := "%s/%s_crowd.res" % [ctx.actor_meshes_dir, kind]
	if not FileAccess.file_exists(am_path):
		_ensure_dir(ctx.actor_meshes_dir)
		var lod_glb := "%s/crowd_lods/%s_lod.glb" % [ctx.staging_root, kind] if not ctx.staging_root.is_empty() else ""
		var src_mesh: Mesh = null
		var tmp_owner: Node = null
		if not lod_glb.is_empty() and FileAccess.file_exists(lod_glb):
			var lod_root := _load_glb(ctx, lod_glb)
			if lod_root != null:
				tmp_owner = lod_root
				var lmi := CutsceneMeshGeometry.find_first_mesh_instance(lod_root)
				if lmi != null:
					src_mesh = lmi.mesh
		if src_mesh == null and not mesh_scene_path.is_empty() and ResourceLoader.exists(mesh_scene_path):
			var ps := load(mesh_scene_path) as PackedScene
			if ps != null:
				var tmp := ps.instantiate()
				tmp_owner = tmp
				var mi := tmp.find_child("*MESH*", true, false) as MeshInstance3D
				if mi != null:
					src_mesh = mi.mesh
		if src_mesh != null:
			var clean_mesh := ArrayMesh.new()
			for s in src_mesh.get_surface_count():
				clean_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, src_mesh.surface_get_arrays(s))
			_save_and_reload_res(ctx, clean_mesh, am_path)
		if tmp_owner != null:
			tmp_owner.free()
	var mesh_res := ResourceLoader.load(am_path, "", ResourceLoader.CACHE_MODE_REPLACE) as Mesh if FileAccess.file_exists(am_path) else null
	var pair := [mesh_res, tex_path, detected]
	ctx.enemy_mesh_cache[ckey] = pair
	return pair


func _save_and_verify_multimesh(ctx: _CompileContext, mm: MultiMesh, mm_path: String) -> MultiMesh:
	var loaded := _save_and_reload_res(ctx, mm, mm_path) as MultiMesh
	if loaded == null:
		return mm
	if loaded.buffer.is_empty():
		ctx.add_error(&"crowds", &"MULTIMESH_INVALID", "MultiMesh saved with empty buffer (run with --rendering-driver opengl3): %s" % mm_path, mm_path)
		return mm
	if loaded.instance_count > 0:
		var bx_len := loaded.get_instance_transform(0).basis.x.length()
		if bx_len <= 0.00001:
			ctx.add_error(&"crowds", &"MULTIMESH_INVALID", "MultiMesh instance 0 basis is degenerate at %s" % mm_path, mm_path)
	return loaded


static func _compute_panim_delta_sig(panim: Dictionary, vt: Array) -> String:
	var ps: Array = panim.get("pos", [])
	var rs: Array = panim.get("rot", [])
	var ss: Array = panim.get("scale", [])
	var ts: Array = panim.get("times", [])
	if ps.size() <= 1:
		return ""
	var r0_a: Array = rs[0] if rs.size() > 0 else [0.0, 0.0, 0.0, 1.0]
	var r0 := Quaternion(float(r0_a[0]), float(r0_a[1]), float(r0_a[2]), float(r0_a[3])).normalized()
	for rk_v in rs:
		var rk_a: Array = rk_v
		var rk := Quaternion(float(rk_a[0]), float(rk_a[1]), float(rk_a[2]), float(rk_a[3])).normalized()
		if absf(r0.dot(rk)) < 0.99995:
			return ""
	var s0_a: Array = ss[0] if ss.size() > 0 else [1.0, 1.0, 1.0]
	var s0 := Vector3(float(s0_a[0]), float(s0_a[1]), float(s0_a[2]))
	for sk_v in ss:
		var sk_a: Array = sk_v
		var sk := Vector3(float(sk_a[0]), float(sk_a[1]), float(sk_a[2]))
		if s0.distance_to(sk) > 0.001:
			return ""
	var p0: Array = ps[0]
	var n := ps.size()
	var sample_idxs: Array[int] = [0, n >> 2, n >> 1, (n * 3) >> 2, n - 1]
	var parts := PackedStringArray([str(vt), "%.3f" % float(ts[0]), "%.3f" % float(ts[n - 1])])
	for si in sample_idxs:
		var pk: Array = ps[si]
		parts.append("%d,%d,%d" % [
			roundi((float(pk[0]) - float(p0[0])) * 50.0),
			roundi((float(pk[1]) - float(p0[1])) * 50.0),
			roundi((float(pk[2]) - float(p0[2])) * 50.0),
		])
	return "delta__" + "|".join(parts)


static func _rebase_xform_3x4(rel: Transform3D, raw: Array) -> Array:
	var xf := rel * CutsceneMeshGeometry.xform_from_3x4(raw)
	return [
		xf.basis.x.x, xf.basis.y.x, xf.basis.z.x, xf.origin.x,
		xf.basis.x.y, xf.basis.y.y, xf.basis.z.y, xf.origin.y,
		xf.basis.x.z, xf.basis.y.z, xf.basis.z.z, xf.origin.z,
	]


func _build_geonodes(ctx: _CompileContext, geonodes: Array, vis_map: Dictionary, cam_meta: Dictionary) -> void:
	if geonodes.is_empty():
		return
	var cam_samples := CutsceneTrackCompiler.build_cam_samples_for_geonodes(cam_meta)
	var imp_quad: Mesh = ctx.mat_compiler.impostor_quad
	var use_impostors := imp_quad != null and ResourceLoader.exists(CutsceneShadingScript.IMPOSTOR_ATLAS_PATH)

	var buckets: Dictionary = {}
	for g in geonodes:
		var xforms: Array = g.get("transforms", [])
		if xforms.is_empty():
			continue
		var parent_raw := str(g.get("parent", "GeoNodes"))
		var panim_v = g.get("parent_anim", null)
		var panim: Dictionary = (panim_v as Dictionary) if panim_v is Dictionary else {}
		var has_panim := not panim.is_empty()
		var vt: Array = vis_map.get(parent_raw, [])
		var bkey := ""
		if has_panim:
			var dsig := _compute_panim_delta_sig(panim, vt)
			bkey = dsig if not dsig.is_empty() else ("anim__" + parent_raw)
		else:
			bkey = "static__" + str(vt)
		if not buckets.has(bkey):
			buckets[bkey] = {
				"parent_raw": parent_raw,
				"panim": panim,
				"leader_xf0": CutsceneTrackCompiler.eval_panim_xform(panim, 0.0) if has_panim else Transform3D.IDENTITY,
				"vis_track": vt,
				"groups": [],
			}
		var b_ent: Dictionary = buckets[bkey]
		var g_to_add: Dictionary = g
		if has_panim and parent_raw != str(b_ent["parent_raw"]):
			var leader_xf0: Transform3D = b_ent["leader_xf0"]
			var parent_xf0 := CutsceneTrackCompiler.eval_panim_xform(panim, 0.0)
			var rel := leader_xf0.affine_inverse() * parent_xf0
			var new_xforms: Array = []
			new_xforms.resize(xforms.size())
			for xi in xforms.size():
				new_xforms[xi] = _rebase_xform_3x4(rel, xforms[xi])
			g_to_add = g.duplicate()
			g_to_add["transforms"] = new_xforms
		(b_ent["groups"] as Array).append(g_to_add)

	var mm_idx := 0
	var bucket_idx := 0
	for bkey in buckets.keys():
		bucket_idx += 1
		var b: Dictionary = buckets[bkey]
		var parent_raw: String = str(b["parent_raw"])
		var panim: Dictionary = b["panim"]
		var vt: Array = b["vis_track"]
		var has_panim := not panim.is_empty()

		var active_cam_ctx: Array = []
		for cs in cam_samples:
			var t_s := float(cs["t"])
			if not CutsceneTrackCompiler.is_visible_at(vt, t_s):
				continue
			active_cam_ctx.append({
				"cpos": cs["cpos"],
				"tan_half": cs["tan_half"],
				"pxf": CutsceneTrackCompiler.eval_panim_xform(panim, t_s),
			})

		var groups_arr: Array = b["groups"]
		var resolved_groups: Array = []
		for g in groups_arr:
			resolved_groups.append(_get_enemy_mesh_and_tex(ctx, str(g.get("source_mesh", "")), str(g.get("material", ""))))

		var part := CutsceneMeshGeometry.partition_geonodes_bucket(
			groups_arr,
			active_cam_ctx,
			use_impostors,
			ctx.rules,
			resolved_groups
		)
		var mesh_subgroups: Dictionary = part["mesh_subgroups"]
		var imp_xforms: Array[Transform3D] = part["imp_xforms"]
		var imp_customs: Array[Color] = part["imp_customs"]

		var holder_name := CutsceneTrackCompiler.clean_name(parent_raw) if has_panim else ("GeoStatic_%02d" % bucket_idx)
		var holder := Node3D.new()
		holder.name = holder_name
		ctx.crowds_dir.add_child(holder)
		holder.owner = ctx.root

		if not vt.is_empty():
			holder.visible = bool(vt[0][1])
			var ti_v := ctx.anim.add_track(Animation.TYPE_VALUE)
			ctx.anim.track_set_path(ti_v, NodePath("Crowds/" + holder.name + ":visible"))
			ctx.anim.value_track_set_update_mode(ti_v, Animation.UPDATE_DISCRETE)
			for kv in vt:
				ctx.anim.track_insert_key(ti_v, float(kv[0]), bool(kv[1]))

		if has_panim:
			var p_arr: Array = panim.get("pos", [])
			var r_arr: Array = panim.get("rot", [])
			var s_arr: Array = panim.get("scale", [])
			if p_arr.size() > 0:
				var p0: Array = p_arr[0]
				holder.position = Vector3(float(p0[0]), float(p0[1]), float(p0[2]))
			if r_arr.size() > 0:
				var r0: Array = r_arr[0]
				holder.quaternion = Quaternion(float(r0[0]), float(r0[1]), float(r0[2]), float(r0[3])).normalized()
			if s_arr.size() > 0:
				var s0: Array = s_arr[0]
				holder.scale = Vector3(float(s0[0]), float(s0[1]), float(s0[2]))
			CutsceneTrackCompiler.write_transform_tracks(ctx.anim, "Crowds/" + holder.name, panim)

		for sub_k in mesh_subgroups.keys():
			var sg: Dictionary = mesh_subgroups[sub_k]
			var sxforms: Array = sg["xforms"]
			if sxforms.is_empty():
				continue
			mm_idx += 1
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = sg["mesh"] as Mesh
			mm.instance_count = sxforms.size()
			var scustoms: Array = sg["customs"]
			for j in sxforms.size():
				mm.set_instance_transform(j, sxforms[j])
				mm.set_instance_custom_data(j, scustoms[j])
			var mm_path := "%s/%s_gn_%02d.res" % [ctx.data_dir, ctx.cid, mm_idx]
			var verified_mm := _save_and_verify_multimesh(ctx, mm, mm_path)

			var mmi := MultiMeshInstance3D.new()
			mmi.name = CutsceneTrackCompiler.clean_name("Mesh_%s_%02d" % [sub_k, mm_idx])
			mmi.multimesh = verified_mm
			mmi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_mm, sg["mesh"] as Mesh, 1.5)
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.material_override = ctx.mat_compiler.get_or_create_multimesh_material(str(sg["tex"]), ctx.cid, ctx.mm_mat_cache, bool(sg.get("use_atlas", false)))
			holder.add_child(mmi)
			mmi.owner = ctx.root

		if not imp_xforms.is_empty():
			mm_idx += 1
			var imm := MultiMesh.new()
			imm.transform_format = MultiMesh.TRANSFORM_3D
			imm.use_custom_data = true
			imm.mesh = imp_quad
			imm.instance_count = imp_xforms.size()
			for j in imp_xforms.size():
				imm.set_instance_transform(j, imp_xforms[j])
				imm.set_instance_custom_data(j, imp_customs[j])
			var imm_path := "%s/%s_gn_%02d.res" % [ctx.data_dir, ctx.cid, mm_idx]
			var verified_imm := _save_and_verify_multimesh(ctx, imm, imm_path)

			var immi := MultiMeshInstance3D.new()
			immi.name = "Impostors_%02d" % mm_idx
			immi.multimesh = verified_imm
			immi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_imm, imp_quad, 2.0)
			immi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			immi.material_override = ctx.mat_compiler.get_or_create_impostor_material(ctx.cid, ctx.mm_mat_cache)
			holder.add_child(immi)
			immi.owner = ctx.root


func _load_crowd_pose_mesh(ctx: _CompileContext, pose_key: String, mirrored: bool, cache: Dictionary) -> Mesh:
	var ckey := "%s|%d" % [pose_key, 1 if mirrored else 0]
	if cache.has(ckey):
		return cache[ckey] as Mesh
	var out_path := "%s/%s_crowd_%s%s.res" % [ctx.data_dir, ctx.cid, pose_key, "_mir" if mirrored else ""]
	var pose_glb := "%s/%s/crowd_poses/%s.glb" % [ctx.staging_root, ctx.cid, pose_key] if not ctx.staging_root.is_empty() else ""
	if not pose_glb.is_empty() and FileAccess.file_exists(pose_glb):
		var p_root := _load_glb(ctx, pose_glb)
		if p_root != null:
			var pmi := CutsceneMeshGeometry.find_first_mesh_instance(p_root)
			if pmi != null and pmi.mesh != null:
				var clean_m := ArrayMesh.new()
				for s in pmi.mesh.get_surface_count():
					clean_m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, pmi.mesh.surface_get_arrays(s))
				var to_save: Mesh = CutsceneMeshGeometry.negate_and_flip_mesh(clean_m) if mirrored else clean_m
				_save_and_reload_res(ctx, to_save, out_path)
			p_root.free()
	var loaded := ResourceLoader.load(out_path, "", ResourceLoader.CACHE_MODE_REPLACE) as Mesh if ResourceLoader.exists(out_path) else null
	cache[ckey] = loaded
	return loaded


func _build_crowds(ctx: _CompileContext, crowd_static: Array, crowd_anim: Array, cam_meta: Dictionary) -> void:
	var enemy_cat: Dictionary = ctx.rules.get("enemy_catalog", {})
	var default_species := str(enemy_cat.keys()[0]) if not enemy_cat.is_empty() else "enemy"
	var groups: Dictionary = {}
	for item in crowd_static:
		var mn := str(item.get("material", ""))
		var item_name := str(item.get("name", ""))
		var det_s := CutsceneMaterialCompiler.detect_enemy_species_and_texture(item_name, mn, ctx.rules)
		if det_s.is_empty():
			det_s = CutsceneMaterialCompiler.detect_enemy_species_and_texture(default_species, mn, ctx.rules)
		var atlas_s := str(det_s.get("variant_atlas", ""))
		var use_atlas_s := not atlas_s.is_empty() and ResourceLoader.exists(atlas_s)
		var gkey_s := str(det_s.get("kind", default_species)) if use_atlas_s else mn
		if not groups.has(gkey_s):
			groups[gkey_s] = {"items": [], "use_atlas": use_atlas_s, "tex": atlas_s if use_atlas_s else ""}
		(groups[gkey_s]["items"] as Array).append({
			"item": item,
			"variant_idx": int(det_s.get("variant_idx", 0)) if use_atlas_s else 0,
			"mn": mn,
			"item_name": item_name,
		})

	var idx := 0
	for gkey_s in groups.keys():
		var g_s: Dictionary = groups[gkey_s]
		var entries: Array = g_s["items"]
		var use_atlas_s := bool(g_s["use_atlas"])
		idx += 1
		var ent0 := entries[0] as Dictionary
		var mn0 := str(ent0["mn"])
		var name0 := str(ent0["item_name"])
		var pair := _get_enemy_mesh_and_tex(ctx, name0 if not name0.is_empty() else default_species, mn0)
		var mesh_res: Mesh = pair[0]
		var tex_path: String = str(g_s["tex"]) if use_atlas_s else str(pair[1])
		if mesh_res == null:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh_res
		mm.instance_count = entries.size()
		var gd_sz_s := mesh_res.get_aabb().size
		var gd_max_s := maxf(gd_sz_s.x, maxf(gd_sz_s.y, gd_sz_s.z))
		for j in entries.size():
			var ent_s: Dictionary = entries[j]
			var item: Dictionary = ent_s["item"]
			var xf_s := CutsceneMeshGeometry.xform_from_3x4(item["xform_3x4"])
			var src_h_s := float(item.get("src_height", 0.0))
			var src_max_s := float(item.get("src_max_extent", 0.0))
			if src_h_s > 0.0 and gd_sz_s.y > 0.001:
				xf_s.basis = xf_s.basis.scaled(Vector3.ONE * (src_h_s / gd_sz_s.y))
			elif src_max_s > 0.0 and gd_max_s > 0.001:
				xf_s.basis = xf_s.basis.scaled(Vector3.ONE * (src_max_s / gd_max_s))
			mm.set_instance_transform(j, xf_s)
			var ca_w := float(ent_s["variant_idx"]) if use_atlas_s else 0.0
			mm.set_instance_custom_data(j, Color(float(j % 13) * 0.48, 0.5, 1.0, ca_w))
		var mm_path := "%s/%s_crowd_%02d.res" % [ctx.data_dir, ctx.cid, idx]
		var verified_crowd := _save_and_verify_multimesh(ctx, mm, mm_path)

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "CrowdStatic_%02d" % idx
		mmi.multimesh = verified_crowd
		mmi.custom_aabb = CutsceneMeshGeometry.compute_multimesh_aabb(verified_crowd, mesh_res, 1.5)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.material_override = ctx.mat_compiler.get_or_create_multimesh_material(tex_path, ctx.cid, ctx.mm_mat_cache, use_atlas_s)
		ctx.crowds_dir.add_child(mmi)
		mmi.owner = ctx.root

	if crowd_anim.size() > 0:
		var anim_groups: Dictionary = {}
		var pose_mesh_cache: Dictionary = {}
		for item in crowd_anim:
			var mn := str(item.get("material", ""))
			var item_name := str(item.get("name", ""))
			var det_a := CutsceneMaterialCompiler.detect_enemy_species_and_texture(item_name, mn, ctx.rules)
			if det_a.is_empty():
				det_a = CutsceneMaterialCompiler.detect_enemy_species_and_texture(default_species, mn, ctx.rules)
			var kind_a := str(det_a.get("kind", default_species))
			var atlas_a := str(det_a.get("variant_atlas", ""))
			var use_atlas_a := not atlas_a.is_empty() and ResourceLoader.exists(atlas_a)
			var pkey := str(item.get("pose_mesh", ""))
			var mir := bool(item.get("mirrored", false))
			var gkey := ("%s|%s|%d" % [pkey, kind_a, 1 if mir else 0]) if use_atlas_a else ("%s|%s|%d" % [pkey, mn, 1 if mir else 0])
			if not anim_groups.has(gkey):
				anim_groups[gkey] = {"items": [], "variants": [], "use_atlas": use_atlas_a, "atlas": atlas_a, "kind": kind_a}
			(anim_groups[gkey]["items"] as Array).append(item)
			(anim_groups[gkey]["variants"] as Array).append(int(det_a.get("variant_idx", 0)))

		var a_idx := 0
		for gkey in anim_groups.keys():
			a_idx += 1
			var ag: Dictionary = anim_groups[gkey]
			var g_items: Array = ag["items"]
			var use_atlas_a := bool(ag["use_atlas"])
			var item0: Dictionary = g_items[0]
			var mn := str(item0.get("material", ""))
			var item0_name := str(item0.get("name", default_species))
			var pkey := str(item0.get("pose_mesh", ""))
			var mir := bool(item0.get("mirrored", false))
			var pair := _get_enemy_mesh_and_tex(ctx, item0_name, mn)
			var tex_path: String = str(ag["atlas"]) if use_atlas_a else str(pair[1])
			var shared_mesh: Mesh = _load_crowd_pose_mesh(ctx, pkey, mir, pose_mesh_cache) if not pkey.is_empty() else pair[0]
			if not pkey.is_empty() and shared_mesh == null:
				shared_mesh = pair[0]
			if shared_mesh == null or g_items.is_empty():
				continue

			var var_indices: Array[int] = []
			if use_atlas_a:
				for v in ag["variants"]:
					var_indices.append(int(v))

			var gm_sz := shared_mesh.get_aabb().size
			var gm_max := maxf(gm_sz.x, maxf(gm_sz.y, gm_sz.z))
			var m_rad := gm_sz.length() * 0.5
			var m_ctr := shared_mesh.get_aabb().get_center()
			var packed_res := CutsceneMeshGeometry.pack_crowd_anim_frames(g_items, pkey, gm_sz, gm_max, m_rad, m_ctr, var_indices)
			var first_xforms: Array[Transform3D] = packed_res["first_xforms"]

			var mm_anim := MultiMesh.new()
			mm_anim.transform_format = MultiMesh.TRANSFORM_3D
			mm_anim.use_custom_data = use_atlas_a
			mm_anim.mesh = shared_mesh
			mm_anim.instance_count = g_items.size()
			for j in first_xforms.size():
				mm_anim.set_instance_transform(j, first_xforms[j])
				if use_atlas_a:
					mm_anim.set_instance_custom_data(j, Color(0.0, 0.0, 0.0, float(var_indices[j])))

			var c_track := CutsceneCrowdTrack.new()
			c_track.instance_count = g_items.size()
			c_track.has_custom_data = use_atlas_a
			c_track.times = packed_res["kept_ts"]
			c_track.transforms_3x4 = packed_res["packed_3x4"]
			var mm_a_path := "%s/%s_crowd_anim_%02d.res" % [ctx.data_dir, ctx.cid, a_idx]
			var verified_anim_mm := _save_and_verify_multimesh(ctx, mm_anim, mm_a_path)

			var mmi := MultiMeshInstance3D.new()
			mmi.name = "CrowdAnimated_%02d" % a_idx
			mmi.multimesh = verified_anim_mm
			mmi.custom_aabb = packed_res["bounds"]
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var mat_k := "toon_crowd|%s|%d" % [tex_path, 1 if use_atlas_a else 0]
			if not ctx.mm_mat_cache.has(mat_k):
				var tmat: ShaderMaterial = ctx.mat_compiler.make_toon_material(tex_path, null, CutsceneShadingScript.DEFAULT_RIM_COLOR, false)
				if use_atlas_a:
					tmat.set_shader_parameter(&"variant_atlas", 1.0)
				ctx.mm_mat_cache[mat_k] = tmat
			mmi.material_override = ctx.mm_mat_cache[mat_k] as Material
			ctx.crowds_dir.add_child(mmi)
			mmi.owner = ctx.root
			CutsceneTrackCompiler.add_crowd_frustum_vis_track(mmi, g_items, cam_meta, m_rad, ctx.anim)
			c_track.node_path = ctx.root.get_path_to(mmi)
			ctx.cfg_res.crowd_tracks.append(c_track)


func _build_rain(ctx: _CompileContext) -> void:
	var qm := QuadMesh.new()
	qm.size = Vector2(0.035, 0.85)
	var qm_path := "%s/%s_rain_quad.res" % [ctx.data_dir, ctx.cid]
	var saved_qm := _save_and_reload_res(ctx, qm, qm_path) as Mesh
	if saved_qm == null:
		return

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = saved_qm
	mm.instance_count = 600
	var rng := RandomNumberGenerator.new()
	rng.seed = 30401
	for i in 600:
		var x := rng.randf_range(-16.0, 16.0)
		var z := rng.randf_range(-18.0, 4.0)
		mm.set_instance_transform(i, Transform3D(Basis(), Vector3(x, 0.0, z)))
		mm.set_instance_custom_data(i, Color(rng.randf(), rng.randf_range(0.75, 1.35), 0.0, 0.0))

	var mm_path := "%s/%s_rain_mm.res" % [ctx.data_dir, ctx.cid]
	var verified_rain := _save_and_verify_multimesh(ctx, mm, mm_path)

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "RainVolume"
	mmi.multimesh = verified_rain
	mmi.custom_aabb = AABB(Vector3(-25, -25, -25), Vector3(50, 50, 50))
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sm := ShaderMaterial.new()
	sm.shader = ctx.mat_compiler.get_shader("vfx")
	sm.set_shader_parameter(&"color_a", Color(0.72, 0.82, 0.95, 1.0))
	sm.set_shader_parameter(&"color_b", Color(0.72, 0.82, 0.95, 1.0))
	sm.set_shader_parameter(&"opacity", 0.38)
	sm.set_shader_parameter(&"additive_mix", 0.6)
	sm.set_shader_parameter(&"rain_speed", 28.0)
	sm.set_shader_parameter(&"rain_box_height", 24.0)
	mmi.material_override = sm
	ctx.vfx_dir.add_child(mmi)
	mmi.owner = ctx.root


func _build_audio_cues(ctx: _CompileContext, cues: Array) -> Array[CutsceneAudioCue]:
	var out: Array[CutsceneAudioCue] = []
	var player_map: Dictionary = {}
	for i in cues.size():
		var c: Dictionary = cues[i]
		var rp := str(c.get("res_path", ""))
		if rp.is_empty() or not ResourceLoader.exists(rp):
			continue
		var pname := "SFX_%02d" % i
		if not player_map.has(rp):
			var asp := AudioStreamPlayer.new()
			asp.name = pname
			asp.stream = load(rp) as AudioStream
			var desired_bus := str(ctx.rules.get("audio_bus", "Master"))
			asp.bus = StringName(desired_bus) if AudioServer.get_bus_index(StringName(desired_bus)) != -1 else &"Master"
			ctx.audio_dir.add_child(asp)
			asp.owner = ctx.root
			player_map[rp] = "Audio/" + pname
		var cue := CutsceneAudioCue.new()
		cue.start = float(c.get("start", 0.0))
		cue.end = float(c.get("end", 10.0))
		cue.volume_db = float(c.get("volume_db", 0.0))
		cue.player_path = NodePath(str(player_map[rp]))
		out.append(cue)
	return out


func _build_prewarm_rig(all_mats: Dictionary, root: Node3D) -> void:
	var rig := Node3D.new()
	rig.name = "ShaderPrewarmRig"
	rig.visible = false
	root.add_child(rig)
	rig.owner = root

	var idx := 0
	var used_shaders := {}
	var warm_quad: QuadMesh = null
	for mk in all_mats.keys():
		var mat = all_mats[mk]
		var mk_s := str(mk)
		var is_mm := mk_s.begins_with("__mm__")
		var key := ("mm_" if is_mm else "") + str(mat.get_class())
		if mat is ShaderMaterial and mat.shader != null:
			key = ("mm_" if is_mm else "") + mat.shader.resource_path + "_" + str(mat.get_shader_parameter(&"additive_mix"))
		if used_shaders.has(key):
			continue
		used_shaders[key] = true
		idx += 1
		if warm_quad == null:
			warm_quad = QuadMesh.new()
			warm_quad.size = Vector2(0.01, 0.01)
		if is_mm:
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "WarmMM_%02d" % idx
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = warm_quad
			mm.instance_count = 1
			mm.set_instance_transform(0, Transform3D.IDENTITY)
			mm.set_instance_custom_data(0, Color.BLACK)
			mmi.multimesh = mm
			mmi.material_override = mat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rig.add_child(mmi)
			mmi.owner = root
		else:
			var mi := MeshInstance3D.new()
			mi.name = "Warm_%02d" % idx
			mi.mesh = warm_quad
			mi.material_override = mat
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rig.add_child(mi)
			mi.owner = root


func _sum_imported_animlib_bytes(anim_libs_meta: Dictionary) -> int:
	var total := 0
	for lib_path_val in anim_libs_meta.values():
		var imp_cfg_path := str(lib_path_val) + ".import"
		if not FileAccess.file_exists(imp_cfg_path):
			continue
		var cfg := ConfigFile.new()
		if cfg.load(imp_cfg_path) != OK:
			continue
		var res_path := str(cfg.get_value("remap", "path", ""))
		if not res_path.is_empty() and FileAccess.file_exists(res_path):
			total += FileAccess.get_file_as_bytes(res_path).size()
	return total


func _clear_owner_recursive(n: Node) -> void:
	n.owner = null
	for c in n.get_children():
		_clear_owner_recursive(c)


func _set_owner_recursive(n: Node, root: Node) -> void:
	n.owner = root
	for c in n.get_children():
		_set_owner_recursive(c, root)
