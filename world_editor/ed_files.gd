class_name EdFiles
extends RefCounted

# File helpers shared by the world editor: JSON in/out, the server's type
# tables next to gaze_client (../stone_gaze), the sidecar files saved next to
# a world .bin (<world>.spawns.json, ...) and model loading for objects/props.


# ── JSON ─────────────────────────────────────────────────────────────────────

# Parsed contents of a JSON file, or null when it is missing or malformed
# (`report` pushes an error naming the file).
static func read_json(path: String, report: bool = false) -> Variant:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		if report: push_error("World editor: cannot open " + path)
		return null
	var data: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if data == null and report: push_error("World editor: cannot parse " + path)
	return data


# The Dictionary entries of a JSON array file; [] when the file is missing,
# malformed or not an array (`report` pushes an error then).
static func read_json_array(path: String, report: bool = false) -> Array:
	var data: Variant = read_json(path, report)
	var out: Array = []
	if not data is Array:
		if report and data != null: push_error("World editor: %s is not a JSON array" % path)
		return out
	for d in data:
		if d is Dictionary: out.append(d)
	return out


# Writes `text` to `path`; false (and an error naming the file) on failure.
static func write_text(path: String, text: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("World editor: cannot write " + path)
		return false
	f.store_string(text)
	f.close()
	return true


# ── Server data (../stone_gaze, next to gaze_client) ─────────────────────────

# Absolute path of `file` inside the server checkout.
static func stone_gaze_path(file: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("../stone_gaze").path_join(file)


# A server type table (monster_types.json, item_types.json, object_types.json)
# as an Array of Dictionaries; [] and an error when missing or malformed.
static func stone_gaze_json(file: String) -> Array:
	return read_json_array(stone_gaze_path(file), true)


# ── World sidecars ───────────────────────────────────────────────────────────

# The file saved next to a world .bin: sidecar_path("a/village.bin",
# ".spawns.json") -> "a/village.spawns.json".
static func sidecar_path(world_path: String, suffix: String) -> String:
	return world_path.get_basename() + suffix


# ── Models ───────────────────────────────────────────────────────────────────

static var _models: Dictionary = {}  # path -> Resource (null when it failed to load)


# The model resource at `path`, loaded once and cached ("" -> null).
static func model(path: String) -> Resource:
	if path.is_empty(): return null
	if not _models.has(path):
		_models[path] = load(path) if ResourceLoader.exists(path) else null
	return _models[path] as Resource


# A fresh node of the model at `path`, or null. Models (.glb) import as a
# PackedScene; some assets (e.g. an .obj) import as a bare Mesh — both work.
static func instantiate_model(path: String) -> Node3D:
	var res := model(path)
	if res is PackedScene:
		return (res as PackedScene).instantiate() as Node3D
	if res is Mesh:
		var mi := MeshInstance3D.new()
		mi.mesh = res as Mesh
		return mi
	return null


# Forget cached models (files added or replaced while the editor runs).
static func clear_models() -> void:
	_models.clear()
