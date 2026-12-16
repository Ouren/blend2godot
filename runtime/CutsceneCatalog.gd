class_name CutsceneCatalog
extends RefCounted

const SCENES_DIR := "res://Cutscenes/Scenes"

const _ENTRIES: Array[Dictionary] = [
	{"id": "Intro_01", "label": "Intro 01", "scene_path": "res://Cutscenes/Scenes/Intro_01.tscn"},
]


static func get_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in _ENTRIES:
		out.append(e.duplicate())
	return out


static func get_ids() -> PackedStringArray:
	var ids := PackedStringArray()
	for e in _ENTRIES:
		ids.append(str(e["id"]))
	return ids


static func scene_path_for(cid: String) -> String:
	for e in _ENTRIES:
		if str(e["id"]) == cid:
			return str(e["scene_path"])
	return "%s/%s.tscn" % [SCENES_DIR, cid]


static func label_for(cid: String) -> String:
	for e in _ENTRIES:
		if str(e["id"]) == cid:
			return str(e["label"])
	return cid


static func has_id(cid: String) -> bool:
	for e in _ENTRIES:
		if str(e["id"]) == cid:
			return true
	return false
