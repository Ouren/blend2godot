class_name CutscenePipelinePaths
extends RefCounted

const LOCAL_CONFIG_PATH := "res://Tools/CutscenePipeline/pipeline.local.json"


static func _load_local_config() -> Dictionary:
	if not FileAccess.file_exists(LOCAL_CONFIG_PATH):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(LOCAL_CONFIG_PATH))
	return parsed if parsed is Dictionary else {}


static func _norm_path(raw: String) -> String:
	return raw.replace("\\", "/").strip_edges().trim_suffix("/")


static func get_staging_root() -> String:
	var env_staging := OS.get_environment("CUTSCENE_STAGING_DIR")
	if not env_staging.is_empty():
		return _norm_path(env_staging)
	var env_data := OS.get_environment("CUTSCENE_DATA_DIR")
	if not env_data.is_empty():
		return _norm_path(env_data).path_join("_staging")

	var local_cfg := _load_local_config()
	var cfg_staging := str(local_cfg.get("staging_dir", ""))
	if not cfg_staging.is_empty():
		return _norm_path(cfg_staging)
	var cfg_data := str(local_cfg.get("data_dir", ""))
	if not cfg_data.is_empty():
		return _norm_path(cfg_data).path_join("_staging")

	var home := OS.get_environment("USERPROFILE")
	if home.is_empty():
		home = OS.get_environment("HOME")
	return _norm_path(ProjectSettings.globalize_path("res://CutsceneData/_staging"))


static func timeline_path(cid: String) -> String:
	return "%s/%s/timeline_%s.json" % [get_staging_root(), cid, cid]


static func props_glb_path(cid: String) -> String:
	return "%s/%s/props_vfx_%s.glb" % [get_staging_root(), cid, cid]


static func ref_index_path(cid: String) -> String:
	return "%s/ref_frames/%s/index.json" % [get_staging_root(), cid]


static func godot_frames_dir(cid: String) -> String:
	return "%s/godot_frames/%s" % [get_staging_root(), cid]


static func load_json_dict(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


static func load_json_array(path: String) -> Array:
	if not FileAccess.file_exists(path):
		return []
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Array else []
