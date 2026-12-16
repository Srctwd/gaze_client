class_name EdTypeTables
extends RefCounted

# The data-driven type tables the editor places from:
#   objects — ../stone_gaze/object_types.json (also read by the C++ server; a
#             new tree/rock/... there shows up in the editor with no code change)
#   walls   — res://wall_types.json (id -> material / mesh, so gaze_client
#             resolves each wall's look without a table of its own)
# main.gd owns one (ed._types); EditorWorldData.save writes the used entries.

const OBJECT_TYPES_FILE := "object_types.json"   # in ../stone_gaze
const WALL_TYPES_PATH := "res://wall_types.json"

var objects: Dictionary = {}  # id(int) -> {name, mesh, collision_ratio, height_ratio, scale_ratio}
var walls: Dictionary = {}    # id(int) -> {name, material, mesh}


func load_all() -> void:
	_load_objects()
	_load_walls()
	_build_wall_looks()


func _load_objects() -> void:
	objects.clear()
	var path := EdFiles.stone_gaze_path(OBJECT_TYPES_FILE)
	for d in EdFiles.read_json_array(path, true):
		var e := d as Dictionary
		if not e.has("id"): continue
		var id := int(e["id"])
		objects[id] = {
			"name":            e.get("name", str(id)),
			"mesh":            e.get("mesh", ""),
			"collision_ratio": float(e.get("collision_ratio", 1.0)),
			"height_ratio":    float(e.get("height_ratio", 1.0)),
			"scale_ratio":     float(e.get("scale_ratio", 1.0)),
		}
	print("[object_types] loaded %d type(s) from %s" % [objects.size(), path])


func _load_walls() -> void:
	walls.clear()
	for d in EdFiles.read_json_array(WALL_TYPES_PATH, true):
		var e := d as Dictionary
		if not e.has("id"): continue
		var id := int(e["id"])
		walls[id] = {
			"name":     e.get("name", str(id)),
			"material": e.get("material", ""),
			"mesh":     e.get("mesh", ""),
		}
	print("[wall_types] loaded %d type(s) from %s" % [walls.size(), WALL_TYPES_PATH])


# How each wall type is drawn (EditorWorldData.wall_looks): the type's
# material (a .tres on the client's res://ps2/ps2_world.gdshader), plus the
# model for mesh types (the ladder).
func _build_wall_looks() -> void:
	var looks := {}
	for id in walls:
		var def := walls[id] as Dictionary
		var look := {}
		var mat_path := def["material"] as String
		if not mat_path.is_empty():
			var mat := load(mat_path) as Material
			if mat == null:
				push_error("[wall_types] type %d material failed to load: %s" % [id, mat_path])
			else:
				look["mat"] = mat
		var mesh_path := def["mesh"] as String
		if not mesh_path.is_empty():
			var scene := load(mesh_path) as PackedScene
			if scene == null:
				push_error("[wall_types] type %d mesh failed to load: %s" % [id, mesh_path])
			else:
				var probe := scene.instantiate() as Node3D
				look["prop"] = { "scene": scene, "aabb": EditorWorldData.node_aabb(probe, Transform3D.IDENTITY) }
				probe.free()
		looks[id] = look
	EditorWorldData.wall_looks = looks


# ── Objects ──────────────────────────────────────────────────────────────────

func has_object(id: int) -> bool:
	return objects.has(id)


func object_name(id: int) -> String:
	if objects.has(id):
		return (objects[id] as Dictionary).get("name", "?") as String
	return "Unknown(%d)" % id


func object_mesh(id: int) -> String:
	return (objects.get(id, {}) as Dictionary).get("mesh", "") as String


# Object ids, sorted.
func object_ids() -> Array:
	var ids := objects.keys()
	ids.sort()
	return ids


# Height of a placed object of type `id` with collider `radius`.
func object_height(id: int, radius: float) -> float:
	return radius * ((objects.get(id, {}) as Dictionary).get("height_ratio", 1.5) as float)


# Scale factor of the model for collider `radius` — same as gaze_client: the
# model scales with its collider.
func object_scale(id: int, radius: float) -> float:
	var def := objects.get(id, {}) as Dictionary
	return radius * (def.get("collision_ratio", 1.0) as float) / (def.get("scale_ratio", 1.0) as float)


# A fresh model node for object type `id`, or null.
func instantiate_object(id: int) -> Node3D:
	return EdFiles.instantiate_model(object_mesh(id))


# ── Walls ────────────────────────────────────────────────────────────────────

func wall_name(id: int) -> String:
	if walls.has(id):
		return (walls[id] as Dictionary).get("name", "?") as String
	return "Unknown(%d)" % id


func wall_ids() -> Array:
	var ids := walls.keys()
	ids.sort()
	return ids
