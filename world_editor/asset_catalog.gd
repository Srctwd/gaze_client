class_name EdAssetCatalog
extends RefCounted

# Automatic resource pathing for the world editor: everything under
# res://assets, scanned once (cached; rescan()) and sorted into categories,
# so pages list what exists instead of asking for typed paths, and a stale
# path stored in data can be found again by its file name (resolve()).
#
# Categories (all values are sorted res:// paths):
#   "props", "nature", "items", "monsters", "effects", "projectiles",
#   "characters", "misc", ...  — one per top folder: its placeable scenes
#                                (.tscn, plus .glb/.obj models no scene in
#                                their folder wraps — see scan_dir)
#   "placeable"                — props + nature (what Props / Biomes place)
#   "textures"                 — images usable as surface textures (no
#                                normal/roughness/AO/... maps, nothing in ui/)
#   "texture_maps"             — the auxiliary PBR maps left out above
#   "materials"                — .tres/.res/.material files holding a Material
#   "scenes"                   — every placeable scene/model of any folder

const ROOT := "res://assets"
const PLACEABLE_DIRS: PackedStringArray = ["res://assets/props", "res://assets/nature"]
const SCENE_EXTS: PackedStringArray = ["tscn", "scn", "glb", "gltf", "obj"]
const MODEL_EXTS: PackedStringArray = ["glb", "gltf", "obj"]
const IMAGE_EXTS: PackedStringArray = ["png", "jpg", "jpeg", "webp", "tga", "bmp"]
const MATERIAL_EXTS: PackedStringArray = ["tres", "res", "material"]
# Folders under ROOT whose images are never surface textures.
const NON_TEXTURE_DIRS: PackedStringArray = ["ui"]
# File-name endings of PBR helper maps (not something to paint with).
const AUX_MAP_SUFFIXES: PackedStringArray = ["_normal", "_normal-ogl", "_normal-dx", "_nrm", "_n",
	"_roughness", "_rough", "_ao", "_metallic", "_metal", "_height", "_disp", "_displacement",
	"_specular", "_spec", "_orm", "_mask", "_emission"]

static var _scanned := false
static var _by_cat: Dictionary = {}     # category -> PackedStringArray
static var _all: PackedStringArray = []  # every catalogued path, any category
static var _cat_of: Dictionary = {}     # path -> its primary category


# ── Scanning ─────────────────────────────────────────────────────────────────

static func ensure_scanned() -> void:
	if not _scanned: rescan()


# Re-reads res://assets (new files dropped in while the editor runs).
static func rescan() -> void:
	_scanned = true
	_by_cat = {}
	_all = PackedStringArray()
	_cat_of = {}
	var scenes := PackedStringArray()
	var images := PackedStringArray()
	var materials := PackedStringArray()
	_walk(ROOT, scenes, images, materials)
	for p in scenes:
		var cat := top_folder(p)
		if cat.is_empty(): cat = "misc"
		_add(cat, p)
		_add("scenes", p)
		if _under_any(p, PLACEABLE_DIRS): _add("placeable", p)
	for p in images:
		if top_folder(p) in NON_TEXTURE_DIRS: continue
		_add("texture_maps" if is_aux_map(p) else "textures", p)
	for p in materials:
		_add("materials", p)
	for cat in _by_cat.keys():
		var arr: PackedStringArray = _by_cat[cat]  # packed arrays are values: sort, then store back
		arr.sort()
		_by_cat[cat] = arr
	_all.sort()


static func _add(cat: String, path: String) -> void:
	if not _by_cat.has(cat): _by_cat[cat] = PackedStringArray()
	var arr: PackedStringArray = _by_cat[cat]
	arr.append(path)
	_by_cat[cat] = arr
	if not _cat_of.has(path):
		_cat_of[path] = cat
		_all.append(path)


static func _walk(dir: String, scenes: PackedStringArray, images: PackedStringArray, materials: PackedStringArray) -> void:
	var da := DirAccess.open(dir)
	if da == null: return
	if da.file_exists(".gdignore"): return
	for sub in da.get_directories():
		if sub.begins_with("."): continue
		_walk(dir.path_join(sub), scenes, images, materials)
	# Folders named "test" (e.g. nature/trees/test) are hidden from the picker;
	# placed instances still load by path, so existing worlds are unaffected.
	if dir.get_file() != "test":
		scenes.append_array(_scenes_in(dir, da))
	for f in _resource_files(da):
		var ext := f.get_extension().to_lower()
		var path := dir.path_join(f)
		if ext in IMAGE_EXTS:
			images.append(path)
		elif ext in MATERIAL_EXTS and _is_material_file(path):
			materials.append(path)


# The files of a folder by their source names. In an exported build only
# <file>.import / <file>.remap stubs are listed — map those back.
static func _resource_files(da: DirAccess) -> PackedStringArray:
	var out := PackedStringArray()
	var seen := {}
	for f in da.get_files():
		var name := f
		if f.ends_with(".import") or f.ends_with(".remap"):
			name = f.get_basename()
		if name.ends_with(".uid") or seen.has(name): continue
		seen[name] = true
		out.append(name)
	return out


# The placeable scenes of ONE folder: every .tscn, plus models (.glb, ...)
# that no .tscn of the same folder wraps — the wrapping scene (e.g. a torch
# model with its light) is what gets placed.
static func _scenes_in(dir: String, da: DirAccess) -> PackedStringArray:
	var files := _resource_files(da)
	var wrapped := {}
	var re := RegEx.create_from_string('path="([^"]+\\.(?:glb|gltf|obj))"')
	for f in files:
		if f.get_extension().to_lower() != "tscn": continue
		var text := FileAccess.get_file_as_string(dir.path_join(f))
		for m in re.search_all(text):
			wrapped[m.get_string(1)] = true
	var out := PackedStringArray()
	for f in files:
		var ext := f.get_extension().to_lower()
		var path := dir.path_join(f)
		if ext == "tscn" or ext == "scn" or (ext in MODEL_EXTS and not wrapped.has(path)):
			out.append(path)
	return out


static func _is_material_file(path: String) -> bool:
	if path.get_extension().to_lower() == "material": return true
	if path.get_extension().to_lower() == "res":
		return ResourceLoader.exists(path, "Material")
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null: return false
	var head := f.get_line()
	f.close()
	# [gd_resource type="StandardMaterial3D" ...] / ShaderMaterial / ORMMaterial3D ...
	var m := RegEx.create_from_string('type="([A-Za-z0-9_]+)"').search(head)
	if m == null: return false
	var t := m.get_string(1)
	return t.ends_with("Material") or t.ends_with("Material3D")


# ── Lookups ──────────────────────────────────────────────────────────────────

# Every path of `category` (see the list at the top), sorted. Unknown -> empty.
static func paths(category: String) -> PackedStringArray:
	ensure_scanned()
	return PackedStringArray(_by_cat.get(category, PackedStringArray()))


# Category names that have at least one path, sorted.
static func categories() -> PackedStringArray:
	ensure_scanned()
	var out := PackedStringArray(_by_cat.keys())
	out.sort()
	return out


# Props + nature scenes — the list Props and Biomes place from.
static func placeable() -> PackedStringArray:
	return paths("placeable")


static func textures() -> PackedStringArray:
	return paths("textures")


static func materials() -> PackedStringArray:
	return paths("materials")


# The category `path` was filed under ("" when it isn't catalogued).
static func category_of(path: String) -> String:
	ensure_scanned()
	return _cat_of.get(path, "") as String


# Paths whose file name or folder contains every word of `query` (case
# insensitive), optionally limited to one category. Empty query = all.
static func search(query: String, category: String = "") -> PackedStringArray:
	var pool := paths(category) if not category.is_empty() else all_paths()
	return filter_paths(pool, query)


static func all_paths() -> PackedStringArray:
	ensure_scanned()
	return PackedStringArray(_all)


# Keeps the paths of `pool` matching every whitespace-separated word of
# `query` against "folder/name" (case insensitive).
static func filter_paths(pool: PackedStringArray, query: String) -> PackedStringArray:
	var words := query.strip_edges().to_lower().split(" ", false)
	if words.is_empty(): return PackedStringArray(pool)
	var out := PackedStringArray()
	for p in pool:
		var hay := p.trim_prefix(ROOT + "/").to_lower()
		var ok := true
		for w in words:
			if not hay.contains(w):
				ok = false
				break
		if ok: out.append(p)
	return out


# Finds the res:// path for `name_or_path`: the path itself when it exists;
# otherwise a catalogued file with the same file name (a moved asset), then
# the same name with another extension (.png <-> .jpg, .glb <-> .tscn), then
# a path ending with the given partial path. `category` narrows the search.
# Returns "" when nothing matches.
static func resolve(name_or_path: String, category: String = "") -> String:
	var q := name_or_path.strip_edges()
	if q.is_empty(): return ""
	if q.begins_with("res://") and ResourceLoader.exists(q): return q
	var pool := paths(category) if not category.is_empty() else all_paths()
	var file := q.get_file().to_lower()
	var stem := file.get_basename()
	var tail := q.trim_prefix("res://").trim_prefix("assets/").to_lower()
	var by_stem := ""
	var by_tail := ""
	for p in pool:
		var pf := p.get_file().to_lower()
		if pf == file: return p
		if by_stem.is_empty() and pf.get_basename() == stem: by_stem = p
		if by_tail.is_empty() and tail.contains("/") and p.to_lower().ends_with(tail): by_tail = p
	if not by_stem.is_empty(): return by_stem
	return by_tail


# ── Naming ───────────────────────────────────────────────────────────────────

# Short display name: the file name without extension.
static func display_name(path: String) -> String:
	return path.get_file().get_basename()


# The grouping folder of a path: its first two folders under res://assets
# ("nature/trees", "props/torches", "items"). Paths outside -> their dir.
static func group_of(path: String) -> String:
	if not path.begins_with(ROOT + "/"): return path.get_base_dir().trim_prefix("res://")
	var parts := path.trim_prefix(ROOT + "/").get_base_dir().split("/", false)
	if parts.is_empty(): return "(assets)"
	if parts.size() == 1: return parts[0]
	return parts[0] + "/" + parts[1]


# First folder under res://assets ("props", "nature", ...), "" outside it.
static func top_folder(path: String) -> String:
	if not path.begins_with(ROOT + "/"): return ""
	var rel := path.trim_prefix(ROOT + "/")
	var i := rel.find("/")
	return "" if i < 0 else rel.substr(0, i)


static func is_aux_map(path: String) -> bool:
	var stem := path.get_file().get_basename().to_lower()
	for s in AUX_MAP_SUFFIXES:
		if stem.ends_with(s): return true
	return false


static func _under_any(path: String, dirs: PackedStringArray) -> bool:
	for d in dirs:
		if path.begins_with(d + "/"): return true
	return false
