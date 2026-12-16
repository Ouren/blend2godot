extends SceneTree

func _initialize() -> void:
	var paths := _find("res://Cutscenes/Shaders", "gdshader")
	var ok := true
	for path in paths:
		print("compiling ", path)
		var shader := load(path) as Shader
		if shader == null:
			printerr("ERROR: failed to load ", path)
			ok = false
			continue
		var uniforms := shader.get_shader_uniform_list()
		print("  uniforms=", uniforms.size())
	print("Compiled %d cutscene shaders" % paths.size())
	quit(0 if ok else 1)

func _find(dir: String, ext: String) -> PackedStringArray:
	var found := PackedStringArray()
	for file in DirAccess.get_files_at(dir):
		if file.get_extension() == ext:
			found.append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			found.append_array(_find(dir.path_join(sub), ext))
	return found
