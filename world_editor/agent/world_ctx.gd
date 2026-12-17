extends RefCounted

# A world as the agent tools see it: the editor's own EditorWorldData (the one
# up-to-date reader/writer of the format) plus its sidecars — <world>.cells.bin,
# <world>.spawns.json, <world>.entities.json — and the type tables that give
# things names. Loaded and saved together, like the editor's File > Save, and
# always saved WITH the type tables (without them EditorWorldData.save drops
# the static-object type table and only prints an error).

# Terrain sheets: h1 the surface, then per cave level its ceiling and floor.
const SHEETS := ["h1", "h2", "h3", "h4", "h5", "h6", "h7", "h8", "h9", "h10", "h11", "h12", "h13", "h14", "h15",
	"h16", "h17", "h18", "h19", "h20", "h21", "h22", "h23", "h24", "h25", "h26", "h27", "h28", "h29", "h30", "h31"]
# Object layer names: 0 surface, 1/2 the first level's ceiling top and floor
# (also "h2"/"h3"); deeper sheets go by their sheet name, "h4" on.
const LAYERS := ["surface", "cave_ceiling", "cave_floor"]

static func layer_name(k: int) -> String:
	return LAYERS[k] if k < LAYERS.size() else SHEETS[k]
const CHUNK_TYPES := {1: "terrain", 2: "cave", 3: "ocean", 4: "ocean_cave"}
const ENTITY_TYPES := ["Chest", "BerryBush"]
const HISTORY_DIR := "res://world_editor/agent/.history"

var path := ""
var wd: EditorWorldData
var types := EdTypeTables.new()
var spawns: Array = []
var entities: Array = []
var monsters: PackedStringArray = []
var items: PackedStringArray = []


# A path as given on the command line: relative ones are taken from the
# directory the `world` wrapper was run in (WORLD_CWD).
static func abs_path(p: String) -> String:
	if p.is_empty() or p.begins_with("res://") or p.begins_with("user://") or p.is_absolute_path():
		return p
	var cwd := OS.get_environment("WORLD_CWD")
	if cwd.is_empty(): cwd = ProjectSettings.globalize_path("res://")
	return cwd.path_join(p).simplify_path()


static func spawns_path(world_path: String) -> String:
	return EdFiles.sidecar_path(world_path, ".spawns.json")


static func entities_path(world_path: String) -> String:
	return EdFiles.sidecar_path(world_path, ".entities.json")


func load_tables() -> void:
	types._load_objects()
	types._load_walls()
	monsters.clear()
	for m in EdFiles.stone_gaze_json("monster_types.json"):
		if (m as Dictionary).has("type"): monsters.append(str(m["type"]))
	items.clear()
	for it in EdFiles.stone_gaze_json("item_types.json"):
		if (it as Dictionary).has("name"): items.append(str(it["name"]))


# "" on success, else the error.
func load_world(p: String) -> String:
	path = abs_path(p)
	if not FileAccess.file_exists(path):
		return "no such world: " + path
	wd = EditorWorldData.new()
	if not wd.load(path):
		return "cannot read world: " + path
	wd.load_cells(EditorWorldData.cells_path_for(path))
	spawns = EdFiles.read_json_array(spawns_path(path))
	entities = EdFiles.read_json_array(entities_path(path))
	return ""


# A new flat world, nothing in it.
func new_world(p: String, cx: int, cz: int, cells: int, cell_size: float, base_h: float) -> void:
	path = abs_path(p)
	wd = EditorWorldData.new()
	wd.create_new(cx, cz, cells, cell_size, base_h)
	wd.load_cells("")
	spawns = []
	entities = []


# Writes the .bin and every sidecar to `p` ("" = where it was loaded from).
# "" on success, else the error.
func save_world(p: String = "") -> String:
	var out := path if p.is_empty() else abs_path(p)
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	if not wd.save(out, types.objects, types.walls):
		return "cannot write " + out
	if not wd.save_cells(EditorWorldData.cells_path_for(out)):
		return "cannot write " + EditorWorldData.cells_path_for(out)
	# A sidecar is written when it has entries or already exists there — never
	# an empty one out of nothing (gaze_client/world.bin's live in world_editor/).
	if not spawns.is_empty() or FileAccess.file_exists(spawns_path(out)):
		if not EdFiles.write_text(spawns_path(out), JSON.stringify(ints(spawns), "  ", false) + "\n"):
			return "cannot write " + spawns_path(out)
	if entities.is_empty() and not FileAccess.file_exists(entities_path(out)):
		return ""
	var lines := PackedStringArray()
	for e in entities:
		lines.append("  " + _entity_json(ints(e) as Dictionary))
	var text := "[\n" + ",\n".join(lines) + "\n]\n" if not lines.is_empty() else "[]\n"
	if not EdFiles.write_text(entities_path(out), text):
		return "cannot write " + entities_path(out)
	return ""


# Godot reads every JSON number as a float; the server reads these keys as
# ints, so whole numbers under them are written back as ints ("max": 4, not 4.0).
const INT_KEYS := ["max", "level", "id", "quantity"]

static func ints(v: Variant) -> Variant:
	if v is Array:
		var out := []
		for e in v: out.append(ints(e))
		return out
	if v is Dictionary:
		var out := {}
		for k in v:
			var x: Variant = v[k]
			if k in INT_KEYS and x is float and x == floorf(x): out[k] = int(x)
			else: out[k] = ints(x)
		return out
	return v


# One entity per line, keys in the entity tool's order (easy to read and diff).
static func _entity_json(e: Dictionary) -> String:
	var order := ["type", "id", "x", "y", "z", "rot_y", "max", "regrow", "items"]
	var parts := PackedStringArray()
	for k in order:
		if e.has(k): parts.append("%s: %s" % [JSON.stringify(k), JSON.stringify(e[k])])
	for k in e:
		if not k in order: parts.append("%s: %s" % [JSON.stringify(k), JSON.stringify(e[k])])
	return "{ " + ", ".join(parts) + " }"


# Copies the world's files (those that exist) and `note` into
# .history/<world name>/<timestamp>/ before they are overwritten, so any
# agent edit can be undone (world.bin is not in git). Returns that folder.
func backup(world_path: String, note: String) -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var root := ProjectSettings.globalize_path(HISTORY_DIR)
	var dir := root.path_join(world_path.get_file().get_basename()).path_join(stamp)
	DirAccess.make_dir_recursive_absolute(dir)
	if not FileAccess.file_exists(root.path_join(".gdignore")):
		EdFiles.write_text(root.path_join(".gdignore"), "")   # keep backups out of Godot's import scan
	for f in [world_path, EditorWorldData.cells_path_for(world_path), spawns_path(world_path), entities_path(world_path)]:
		if FileAccess.file_exists(f):
			DirAccess.copy_absolute(f, dir.path_join((f as String).get_file()))
	EdFiles.write_text(dir.path_join("edits.json"), note)
	return dir


# ── heights ────────────────────────────────────────────────────────────────────

# Height of sheet `layer` (0 h1 surface, 1 h2, 2 h3, ...) at (x, z): NAN outside
# the world, over a hole, or on a cave sheet the chunk lacks.
func ground(x: float, z: float, layer: int = 0) -> float:
	return wd.get_layer_height_at(x, z, SHEETS[clampi(layer, 0, SHEETS.size() - 1)])


# What a wall's y_offset is relative to: the surface under its centre, or 0
# over a hole — exactly as the client and server place walls.
func wall_ground(x: float, z: float) -> float:
	var g := ground(x, z, 0)
	return 0.0 if is_nan(g) else g


func bounds() -> Rect2:
	var span := wd.chunk_cells * wd.cell_size
	return Rect2(wd.world_ox, wd.world_oz, wd.chunks_x * span, wd.chunks_z * span)


func inside(x: float, z: float) -> bool:
	return bounds().has_point(Vector2(x, z))


# ── names ──────────────────────────────────────────────────────────────────────

static func _key(s: String) -> String:
	return s.to_lower().replace(" ", "").replace("_", "")


# Id of the entry of `table` ({id: {name}}) called `v` (or `v` itself when
# it is a number that is an id); -1 when there is none.
static func _lookup(table: Dictionary, v: Variant) -> int:
	if v is float or v is int:
		return int(v) if table.has(int(v)) else -1
	var k := _key(str(v))
	if k.is_valid_int() and table.has(int(k)): return int(k)
	for id in table:
		if _key(str((table[id] as Dictionary).get("name", ""))) == k: return int(id)
	return -1


func object_id(v: Variant) -> int:
	return _lookup(types.objects, v)


func wall_id(v: Variant) -> int:
	return _lookup(types.walls, v)


func object_name(id: int) -> String:
	return types.object_name(id)


func wall_name(id: int) -> String:
	return types.wall_name(id)


func names_of(table: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for id in table: out.append(str((table[id] as Dictionary).get("name", id)))
	return out


func biome_id(v: Variant) -> int:
	if v is float or v is int: return int(v)
	for b in wd._biomes:
		if _key(str((b as Dictionary).get("name", ""))) == _key(str(v)): return int(b["id"])
	return -1


func biome_name(id: int) -> String:
	for b in wd._biomes:
		if int((b as Dictionary)["id"]) == id: return str(b.get("name", id))
	return str(id)


static func layer_index(v: Variant) -> int:
	if v == null: return 0
	if v is float or v is int: return int(v) if int(v) >= 0 and int(v) < SHEETS.size() else -1
	var s := str(v).to_lower()
	match s:
		"surface", "upper": return 0
		"cave_ceiling", "ceiling": return 1
		"cave_floor", "floor", "cave", "lower": return 2
	return EditorWorldData.sheet_index(s)


static func _known(list: PackedStringArray, v: String) -> String:
	for s in list:
		if _key(s) == _key(v): return s
	return ""


func monster_name(v: String) -> String:
	return _known(monsters, v)


func item_name(v: String) -> String:
	return _known(items, v)


# The cell-palette value (1-based; 0 = the chunk's own ground) of texture
# `v` (name, file or res:// path), added to the palette when missing; -1 when
# no such texture exists.
func cell_value(v: String, tile: float) -> int:
	if _key(v) in ["none", "default", ""]: return 0
	var want := EditorWorldData.resolve_texture_path(v)
	if want.is_empty():
		var hit := EdAssetCatalog.resolve(v, "textures")
		if hit.is_empty(): return -1
		want = EditorWorldData.resolve_texture_path(hit)
		if want.is_empty(): want = hit
	for k in range(wd.cell_palette.size()):
		if EditorWorldData.resolve_texture_path(str(wd.cell_palette[k]["path"])) == want:
			return k + 1
	if not wd.add_cell_texture(want, tile): return -1
	return wd.cell_palette.size()


# ── geometry ───────────────────────────────────────────────────────────────────

# A wall's long-axis view: from/to (its length's end points), thickness. Walls
# are stored either way round (length on half_x OR half_z).
static func wall_line(w: Dictionary) -> Dictionary:
	var c := cos(w.rot_y as float); var s := sin(w.rot_y as float)
	var ax := Vector2(c, -s)   # local +x in world xz
	var az := Vector2(s, c)    # local +z
	var ctr := Vector2(w.x as float, w.z as float)
	var hx := w.half_x as float; var hz := w.half_z as float
	var along := ax * hx if hx >= hz else az * hz
	return { "from": ctr - along, "to": ctr + along, "thickness": 2.0 * minf(hx, hz), "length": 2.0 * maxf(hx, hz) }


# Whether world (x, z) is inside wall `w`'s footprint (+ margin).
static func in_wall(w: Dictionary, x: float, z: float, margin: float = 0.0) -> bool:
	var dx := x - (w.x as float); var dz := z - (w.z as float)
	var c := cos(w.rot_y as float); var s := sin(w.rot_y as float)
	var lx := dx * c - dz * s
	var lz := dx * s + dz * c
	return absf(lx) <= (w.half_x as float) + margin and absf(lz) <= (w.half_z as float) + margin


static func r2(v: float) -> float:
	return snappedf(v, 0.01)


static func v2(a: Variant) -> Vector2:
	var arr := a as Array
	return Vector2(float(arr[0]), float(arr[1]))
