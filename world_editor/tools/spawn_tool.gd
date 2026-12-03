extends "res://world_editor/tools/place_tool.gd"

# Hand-placed spawn areas — the editor side of the server's spawns.json (see
# load_spawn_areas in src/systems/spawn.cpp). Each opened world keeps its own
# list next to it: world.bin <-> world.spawns.json; deploy copies that file to
# ~/stone_gaze/spawns.json. Each spawner is drawn with gaze_client's spawn
# portal (assets/effects/portal.tscn), looping, at its y.
#
# The server puts each monster at exactly the spawner's y and gravity takes it
# from there (below the terrain it's put back on top).
#
# Entry shape (same as the server reads):
#   {"name", "monster", "y",
#    "area": {"x","z","radius"} | {"x0","z0","x1","z1"},
#    "max", "interval", "prob", "level"}

const PORTAL_SCENE := preload("res://assets/effects/portal.tscn")
const LINE_COLOR   := Color(1.0, 0.35, 0.2, 0.9)
const SEL_COLOR    := Color(1.0, 0.9, 0.2, 1.0)
const GHOST_COLOR  := Color(0.4, 1.0, 0.4, 0.6)

var wd: EditorWorldData
var spawns: Array = []        # Array[Dictionary], entries as above
var selected: int = -1
var monsters: PackedStringArray = []

# Settings for the next placed spawner — also what the panel edits on the
# selected one.
var monster: String = "Rat"
var max_count: int = 3
var interval: float = 5.0
var prob: float = 1.0
var level: int = 1
var spawn_y: float = 0.0   # height of the next spawner and of the selected one; the scroll wheel steps it by 0.1
var radius: float = 4.0
var shape: String = "circle"   # what a click places: "circle" (radius) or "square" (side = radius)

var _markers: AoiSet   # spawn markers exist only near the camera
var _ghost: Node3D
var _ghost_ring: MeshInstance3D
var _ghost_rect: Array = []   # 4 edge MeshInstance3D
var _ghost_label: Label3D
var _list: ItemList
var _fields: Dictionary = {}  # field name -> Control
var _syncing := false         # true while _sync_fields writes to the widgets
var _dragging := false        # LMB went down on empty ground: a click places a circle, a drag a rectangle
var _drag_start := Vector3.ZERO


func _ready() -> void:
	_markers = AoiSet.new()
	add_child(_markers)
	_markers.setup(func(): return spawns, _footprint, _build_marker)
	_build_ghost()
	_load_monster_names()


# ── data ─────────────────────────────────────────────────────────────────────

func _load_monster_names() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../stone_gaze/monster_types.json")
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("SpawnTool: cannot open " + path)
		return
	var data = JSON.parse_string(f.get_as_text())
	if data is Array:
		for m in data:
			if m is Dictionary and (m as Dictionary).has("type"):
				monsters.append((m as Dictionary)["type"] as String)
	if not monsters.is_empty() and not monster in monsters:
		monster = monsters[0]


static func path_for(world_path: String) -> String:
	return world_path.get_basename() + ".spawns.json"


func setup(world: EditorWorldData) -> void:
	wd = world
	spawns.clear()
	selected = -1
	rebuild()


func load_for(world_path: String) -> int:
	spawns.clear()
	selected = -1
	var f := FileAccess.open(path_for(world_path), FileAccess.READ)
	if f != null:
		var data = JSON.parse_string(f.get_as_text())
		if data is Array:
			for e in data:
				if e is Dictionary: spawns.append(_normalized(e as Dictionary))
	rebuild()
	return spawns.size()


func save_for(world_path: String) -> bool:
	var f := FileAccess.open(path_for(world_path), FileAccess.WRITE)
	if f == null:
		push_error("SpawnTool: cannot write " + path_for(world_path))
		return false
	f.store_string(JSON.stringify(spawns, "  ", false) + "\n")
	return true


# Fragment import: merges the spawners saved next to `fragment_path`, shifted
# by (offset_x, offset_z). An existing spawner centred on the same spot as an
# incoming one is replaced, so importing the same fragment twice doesn't
# duplicate it. Names stay as they are, as when a spawner is moved by hand.
# Returns how many were imported.
func import_from(fragment_path: String, offset_x: float, offset_z: float) -> int:
	var f := FileAccess.open(path_for(fragment_path), FileAccess.READ)
	if f == null: return 0
	var data = JSON.parse_string(f.get_as_text())
	if not data is Array: return 0
	var incoming: Array = []
	for e in data:
		if not (e is Dictionary and (e as Dictionary).has("area")): continue
		var d := _normalized(e as Dictionary)
		var a := d["area"] as Dictionary
		for k in ["x", "x0", "x1"]:
			if a.has(k): a[k] = snappedf(float(a[k]) + offset_x, 0.01)
		for k in ["z", "z0", "z1"]:
			if a.has(k): a[k] = snappedf(float(a[k]) + offset_z, 0.01)
		incoming.append(d)
	for d in incoming:
		var c := center_of(d)
		var i := spawns.size() - 1
		while i >= 0:
			if center_of(spawns[i] as Dictionary).distance_to(c) < 0.1: spawns.remove_at(i)
			i -= 1
	spawns.append_array(incoming)
	selected = -1
	rebuild()
	return incoming.size()


# JSON numbers load as floats — keep counts as ints so the file round-trips cleanly.
func _normalized(e: Dictionary) -> Dictionary:
	var out := e.duplicate(true)
	out["max"] = int(out.get("max", 1))
	out["level"] = int(out.get("level", 1))
	out["interval"] = float(out.get("interval", 5.0))
	out["prob"] = float(out.get("prob", 1.0))
	if not out.has("y"):
		out["y"] = _legacy_layer_y(out)
	out["y"] = float(out["y"])
	out.erase("layer")
	return out


# Files from before "y" kept "layer": "upper"|"lower" and the server put the
# monster on h1 / h3. Turn that into the floor height under the spawner's
# centre so old spawners load where they used to be.
func _legacy_layer_y(e: Dictionary) -> float:
	if wd == null or not e.has("area"): return 0.0
	var c := center_of(e)
	var y := wd.get_layer_height_at(c.x, c.y, "h3" if str(e.get("layer", "upper")) == "lower" else "h1")
	return 0.0 if is_nan(y) else snappedf(y, 0.01)


static func center_of(e: Dictionary) -> Vector2:
	var a := e["area"] as Dictionary
	if a.has("radius"): return Vector2(a["x"], a["z"])
	return Vector2((float(a["x0"]) + float(a["x1"])) * 0.5, (float(a["z0"]) + float(a["z1"])) * 0.5)


# ── editing ──────────────────────────────────────────────────────────────────

func _new_entry(area: Dictionary, c: Vector2, y: float) -> Dictionary:
	return {
		"name": "%s_%d_%d" % [monster, roundi(c.x), roundi(c.y)],
		"monster": monster, "y": snappedf(y, 0.01), "area": area,
		"max": max_count, "interval": interval, "prob": prob, "level": level,
	}


# A click: a circle of `radius`, or a square of side `radius`, centred on hit.
func add_at(hit: Vector3) -> void:
	var c := Vector2(snappedf(hit.x, 0.01), snappedf(hit.z, 0.01))
	spawns.append(_new_entry(_area_of_shape(shape, c, radius), c, spawn_y))
	select(spawns.size() - 1)


static func _area_of_shape(shp: String, c: Vector2, size: float) -> Dictionary:
	if shp == "square":
		var h := size * 0.5
		return { "x0": snappedf(c.x - h, 0.01), "z0": snappedf(c.y - h, 0.01),
			"x1": snappedf(c.x + h, 0.01), "z1": snappedf(c.y + h, 0.01) }
	return { "x": c.x, "z": c.y, "radius": size }


# A rectangle whose sides are equal — what the Square shape makes. Its side
# is shown/edited as the radius.
static func _is_square(a: Dictionary) -> bool:
	return not a.has("radius") and absf((float(a["x1"]) - float(a["x0"])) - (float(a["z1"]) - float(a["z0"]))) < 0.01


# Snaps a placement point to the cell grid (the grid drawn on the ground);
# hold Alt for free placement.
func _snap(p: Vector3) -> Vector3:
	if Input.is_key_pressed(KEY_ALT) or ed == null or ed._wd == null: return p
	var cs := ed._wd.cell_size
	return Vector3(roundf(p.x / cs) * cs, p.y, roundf(p.z / cs) * cs)


# Moves the selected spawner by (dx, dz).
func move_selected(dx: float, dz: float) -> void:
	if selected < 0 or selected >= spawns.size(): return
	var a := (spawns[selected] as Dictionary)["area"] as Dictionary
	for k in ["x", "x0", "x1"]:
		if a.has(k): a[k] = snappedf(float(a[k]) + dx, 0.01)
	for k in ["z", "z0", "z1"]:
		if a.has(k): a[k] = snappedf(float(a[k]) + dz, 0.01)
	rebuild()


# Shape dropdown: the shape of the next click, and turns the selected circle
# into a square (side = radius) or back, keeping its centre.
func set_shape(shp: String) -> void:
	shape = shp
	if selected < 0 or selected >= spawns.size(): return
	var e := spawns[selected] as Dictionary
	var a := e["area"] as Dictionary
	var is_circle := a.has("radius")
	if (shp == "circle") == is_circle: return
	if not is_circle and not _is_square(a): return  # a dragged rectangle stays as it is
	e["area"] = _area_of_shape(shp, center_of(e), radius)
	rebuild()


func add_rect(a: Vector3, b: Vector3) -> void:
	var area := {
		"x0": snappedf(minf(a.x, b.x), 0.1), "z0": snappedf(minf(a.z, b.z), 0.1),
		"x1": snappedf(maxf(a.x, b.x), 0.1), "z1": snappedf(maxf(a.z, b.z), 0.1),
	}
	spawns.append(_new_entry(area, Vector2((a.x + b.x) * 0.5, (a.z + b.z) * 0.5), spawn_y))
	select(spawns.size() - 1)


# Index of the spawner drawn under the mouse (nearest centre wins when they
# overlap), -1 if none. Each spawner is tested where the mouse ray crosses
# its own height, i.e. where its ring is drawn — not at the terrain hit,
# which for a spawner above/below the ground is somewhere else on XZ.
func pick(mouse: Vector2) -> int:
	var origin := ed._cam.project_ray_origin(mouse)
	var dir := ed._cam.project_ray_normal(mouse)
	if absf(dir.y) < 0.0001: return -1
	var best := -1
	var best_d := INF
	for i in spawns.size():
		var e := spawns[i] as Dictionary
		var t := (float(e["y"]) + 0.1 - origin.y) / dir.y
		if t <= 0.0: continue
		var hit := origin + dir * t
		var a := e["area"] as Dictionary
		var inside := false
		if a.has("radius"):
			inside = Vector2(hit.x - float(a["x"]), hit.z - float(a["z"])).length() <= float(a["radius"])
		else:
			inside = hit.x >= float(a["x0"]) and hit.x <= float(a["x1"]) and hit.z >= float(a["z0"]) and hit.z <= float(a["z1"])
		if not inside: continue
		var d := center_of(e).distance_to(Vector2(hit.x, hit.z))
		if d < best_d:
			best_d = d
			best = i
	return best


func remove(i: int) -> void:
	if i < 0 or i >= spawns.size(): return
	spawns.remove_at(i)
	selected = -1
	rebuild()


func select(i: int) -> void:
	selected = i
	if i >= 0 and i < spawns.size():
		var e := spawns[i] as Dictionary
		monster = e["monster"]
		max_count = e["max"]
		interval = e["interval"]
		prob = e["prob"]
		level = e["level"]
		spawn_y = e["y"]
		var a := e["area"] as Dictionary
		if a.has("radius"):
			radius = float(a["radius"])
			shape = "circle"
		elif _is_square(a):
			radius = float(a["x1"]) - float(a["x0"])
			shape = "square"
	_sync_fields()
	rebuild()


# Scroll wheel: brush radius for the next circle, and resizes the selected one.
func set_radius(r: float) -> void:
	radius = clampf(r, 0.5, 60.0)
	_sync_fields()
	_apply_to_selected()


# Scroll wheel / Y field: height of the next spawner, and moves the selected one.
func set_y(v: float) -> void:
	spawn_y = snappedf(v, 0.01)
	_sync_fields()
	_apply_to_selected()


# Panel edits go to the selected spawner (as well as becoming the settings
# for the next placement).
func _apply_to_selected() -> void:
	if _syncing or selected < 0 or selected >= spawns.size(): return
	var e := spawns[selected] as Dictionary
	var old_monster := e["monster"] as String
	e["monster"] = monster
	e["max"] = max_count
	e["interval"] = interval
	e["prob"] = prob
	e["level"] = level
	e["y"] = spawn_y
	var a := e["area"] as Dictionary
	if a.has("radius"): a["radius"] = radius
	elif _is_square(a): e["area"] = _area_of_shape("square", center_of(e), radius)
	# Keep auto-generated names in step with the monster; custom names are left alone.
	if (e["name"] as String).begins_with(old_monster + "_"):
		e["name"] = monster + (e["name"] as String).substr(old_monster.length())
	rebuild()


# ── visuals ──────────────────────────────────────────────────────────────────

func _line_mat(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = true  # spawners stay visible through terrain and walls
	return m


# A torus, not a flat ring — a zero-height mesh gets culled by Forward+.
func _ring(r: float, color: Color) -> MeshInstance3D:
	var t := TorusMesh.new()
	t.inner_radius = maxf(r - 0.08, 0.01)
	t.outer_radius = r + 0.08
	t.rings = 48
	t.ring_segments = 4
	var mi := MeshInstance3D.new()
	mi.mesh = t
	mi.material_override = _line_mat(color)
	return mi


func _edge(color: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = BoxMesh.new()
	mi.material_override = _line_mat(color)
	return mi


func _place_rect_edges(edges: Array, x0: float, z0: float, x1: float, z1: float, y: float) -> void:
	var w := x1 - x0
	var d := z1 - z0
	var specs := [
		[Vector3((x0 + x1) * 0.5, y, z0), Vector3(w, 0.1, 0.12)],
		[Vector3((x0 + x1) * 0.5, y, z1), Vector3(w, 0.1, 0.12)],
		[Vector3(x0, y, (z0 + z1) * 0.5), Vector3(0.12, 0.1, d)],
		[Vector3(x1, y, (z0 + z1) * 0.5), Vector3(0.12, 0.1, d)],
	]
	for k in 4:
		var mi := edges[k] as MeshInstance3D
		mi.position = specs[k][0]
		(mi.mesh as BoxMesh).size = specs[k][1]


func _label(text: String, color: Color) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.modulate = color
	l.outline_size = 8
	l.font_size = 48
	l.pixel_size = 0.01
	return l


# The game's spawn portal, looping instead of one-shot. Same transparency
# fix as gaze_client effects.gd (_fix_portal_transparency).
func _portal() -> Node3D:
	var p := PORTAL_SCENE.instantiate() as Node3D
	for mi: MeshInstance3D in p.find_children("*", "MeshInstance3D", true, false):
		for s in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(s) as BaseMaterial3D
			if mat == null or mat.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA: continue
			var dup := mat.duplicate() as BaseMaterial3D
			dup.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_HASH
			mi.set_surface_override_material(s, dup)
	for ap in p.find_children("*", "AnimationPlayer", true, false):
		var player := ap as AnimationPlayer
		var anims := player.get_animation_list()
		if anims.is_empty(): continue
		var anim := player.get_animation(anims[0])
		if anim: anim.loop_mode = Animation.LOOP_LINEAR
		player.play(anims[0])
	return p


func rebuild() -> void:
	if _markers == null: return
	_markers.invalidate()
	_refresh_list()


static func _footprint(e: Dictionary) -> Rect2:
	var a := e["area"] as Dictionary
	if a.has("radius"):
		var r := float(a["radius"])
		return Rect2(float(a["x"]) - r, float(a["z"]) - r, r * 2.0, r * 2.0)
	return Rect2(float(a["x0"]), float(a["z0"]), float(a["x1"]) - float(a["x0"]), float(a["z1"]) - float(a["z0"])).abs()


func _build_marker(e: Dictionary, i: int, holder: Node3D) -> void:
	var color := SEL_COLOR if i == selected else LINE_COLOR
	var c := center_of(e)
	var y := float(e["y"])
	var root := Node3D.new()
	holder.add_child(root)

	var portal := _portal()
	root.add_child(portal)
	# portal.tscn's Marker3D is its centre/ground point — line it up with the
	# floor, as effects.gd does with the spawning monster.
	portal.global_position = Vector3(c.x, y, c.y)
	var markers := portal.find_children("*", "Marker3D", true, false)
	if not markers.is_empty():
		portal.global_position += Vector3(c.x, y + 1.0, c.y) - (markers[0] as Node3D).global_position

	var a := e["area"] as Dictionary
	if a.has("radius"):
		var ring := _ring(float(a["radius"]), color)
		ring.position = Vector3(c.x, y + 0.1, c.y)
		root.add_child(ring)
	else:
		var edges := []
		for k in 4:
			var ed := _edge(color)
			root.add_child(ed)
			edges.append(ed)
		_place_rect_edges(edges, float(a["x0"]), float(a["z0"]), float(a["x1"]), float(a["z1"]), y + 0.1)

	var lbl := _label("%s ×%d  L%d  y=%.1f" % [e["monster"], e["max"], e["level"], y], color)
	lbl.position = Vector3(c.x, y + 3.2, c.y)
	root.add_child(lbl)


func _build_ghost() -> void:
	_ghost = Node3D.new()
	add_child(_ghost)
	_ghost_ring = _ring(1.0, GHOST_COLOR)
	_ghost.add_child(_ghost_ring)
	for k in 4:
		var ed := _edge(GHOST_COLOR)
		_ghost.add_child(ed)
		_ghost_rect.append(ed)
	_ghost_label = _label("", GHOST_COLOR)
	_ghost.add_child(_ghost_label)
	_ghost.visible = false


# Preview at the cursor: the circle a click would place, or the rectangle a
# drag (from drag_start) would.
func update_ghost(hit: Vector3, dragging: bool, drag_start: Vector3) -> void:
	_ghost.visible = true
	var is_drag := dragging and Vector2(hit.x - drag_start.x, hit.z - drag_start.z).length() > 0.5
	var is_rect := is_drag or shape == "square"
	var y := spawn_y
	_ghost_ring.visible = not is_rect
	for ed in _ghost_rect: (ed as Node3D).visible = is_rect
	if is_drag:
		_place_rect_edges(_ghost_rect, minf(drag_start.x, hit.x), minf(drag_start.z, hit.z),
			maxf(drag_start.x, hit.x), maxf(drag_start.z, hit.z), y + 0.1)
		_ghost_label.position = Vector3((drag_start.x + hit.x) * 0.5, y + 2.0, (drag_start.z + hit.z) * 0.5)
	elif is_rect:
		var h := radius * 0.5
		_place_rect_edges(_ghost_rect, hit.x - h, hit.z - h, hit.x + h, hit.z + h, y + 0.1)
		_ghost_label.position = Vector3(hit.x, y + 2.0, hit.z)
	else:
		var t := _ghost_ring.mesh as TorusMesh
		t.inner_radius = maxf(radius - 0.08, 0.01)
		t.outer_radius = radius + 0.08
		_ghost_ring.position = Vector3(hit.x, y + 0.1, hit.z)
		_ghost_label.position = Vector3(hit.x, y + 2.0, hit.z)
	_ghost_label.text = "%s ×%d  y=%.1f" % [monster, max_count, y]


func hide_ghost() -> void:
	if _ghost: _ghost.visible = false


# ── panel page ───────────────────────────────────────────────────────────────

func _row(vbox: VBoxContainer, label: String, ctrl: Control) -> void:
	var row := HBoxContainer.new()
	var l := Label.new()
	l.text = label
	l.custom_minimum_size = Vector2(70, 0)
	row.add_child(l)
	ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(ctrl)
	vbox.add_child(row)


func _num_edit(key: String, value: Variant, on_change: Callable) -> LineEdit:
	var e := LineEdit.new()
	e.text = str(value)
	e.text_changed.connect(func(v: String):
		if v.is_valid_float():
			on_change.call(v)
			_apply_to_selected()
	)
	_fields[key] = e
	return e


func build_page(vbox: VBoxContainer) -> void:
	var mon := OptionButton.new()
	for m in monsters: mon.add_item(m)
	mon.selected = maxi(monsters.find(monster), 0)
	mon.item_selected.connect(func(i: int):
		monster = monsters[i]
		_apply_to_selected()
		ed._set_status("Spawn monster: " + monster)
	)
	_fields["monster"] = mon
	_row(vbox, "Monster", mon)

	var shp := OptionButton.new()
	for sname in ["circle", "square"]: shp.add_item(sname)
	shp.item_selected.connect(func(i: int): set_shape(["circle", "square"][i]))
	_fields["shape"] = shp
	_row(vbox, "Shape", shp)

	_row(vbox, "Y", _num_edit("y", spawn_y, func(v: String): spawn_y = float(v)))
	_row(vbox, "Max", _num_edit("max", max_count, func(v: String): max_count = maxi(int(v), 1)))
	_row(vbox, "Interval", _num_edit("interval", interval, func(v: String): interval = maxf(float(v), 0.1)))
	_row(vbox, "Prob", _num_edit("prob", prob, func(v: String): prob = clampf(float(v), 0.0, 1.0)))
	_row(vbox, "Level", _num_edit("level", level, func(v: String): level = maxi(int(v), 1)))
	_row(vbox, "Radius/side", _num_edit("radius", radius, func(v: String): radius = clampf(float(v), 0.5, 60.0)))

	vbox.add_child(HSeparator.new())
	_list = ItemList.new()
	_list.custom_minimum_size = Vector2(0, 180)
	_list.item_selected.connect(func(i: int): select(i))
	vbox.add_child(_list)

	var btns := HBoxContainer.new()
	var del := Button.new()
	del.text = "Delete selected"
	del.pressed.connect(func(): remove(selected))
	btns.add_child(del)
	var desel := Button.new()
	desel.text = "Deselect"
	desel.pressed.connect(func(): select(-1))
	btns.add_child(desel)
	vbox.add_child(btns)

	vbox.add_child(HSeparator.new())
	var hint := Label.new()
	hint.text = "[LMB] click: circle (radius) or square (side = radius) spawner, per Shape  ·  drag: rectangle\nPlacement snaps to the grid — hold [Alt] to place freely\n[Arrows] move the selected one a grid cell ([Alt]: 0.1)\n[LMB] inside an existing one: select it — the fields above then edit it\n[Scroll] Y ±0.2 (also moves the selected one)   [Shift+Scroll] radius (also resizes the selected one)\n[Del] remove the one under the cursor\nThe preview sits at Y, under the cursor. Monsters spawn at exactly Y and fall with gravity; below the terrain they're put on top of it\nSaved with the world as <world>.spawns.json — deploy it as spawns.json"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(hint)
	_refresh_list()


func _refresh_list() -> void:
	if _list == null: return
	_list.clear()
	for e in spawns:
		var d := e as Dictionary
		_list.add_item("%s  (%s ×%d, y=%.1f)" % [d["name"], d["monster"], d["max"], d["y"]])
	if selected >= 0 and selected < _list.item_count:
		_list.select(selected)


func _sync_fields() -> void:
	if _fields.is_empty(): return
	_syncing = true
	(_fields["monster"] as OptionButton).selected = maxi(monsters.find(monster), 0)
	(_fields["shape"] as OptionButton).selected = 1 if shape == "square" else 0
	(_fields["y"] as LineEdit).text = str(spawn_y)
	(_fields["max"] as LineEdit).text = str(max_count)
	(_fields["interval"] as LineEdit).text = str(interval)
	(_fields["prob"] as LineEdit).text = str(prob)
	(_fields["level"] as LineEdit).text = str(level)
	(_fields["radius"] as LineEdit).text = str(radius)
	_syncing = false


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	setup(ed._wd)
	if not ed._world_path.is_empty():
		load_for(ed._world_path)


# Import reshapes terrain under the spawners — re-seat their markers.
func on_world_changed() -> void:
	rebuild()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	var mouse := get_viewport().get_mouse_position()
	var hit := _snap(_at_spawn_y(mouse))
	if pressed:
		var picked := pick(mouse)
		if picked >= 0:
			select(picked)
			ed._set_status("Spawner selected: " + (spawns[picked] as Dictionary)["name"])
		else:
			_drag_start = hit
			_dragging   = true
	elif _dragging:
		_dragging = false
		if Vector2(hit.x - _drag_start.x, hit.z - _drag_start.z).length() > 0.5:
			add_rect(_drag_start, hit)
		else:
			add_at(_drag_start)
		var placed := spawns[selected] as Dictionary
		ed._set_status("Spawner placed: %s (y=%.1f)" % [placed["name"], placed["y"]])


func on_scroll(dir: int) -> void:
	if Input.is_key_pressed(KEY_SHIFT):
		set_radius(radius + 0.5 * dir)
		ed._set_status("Spawn radius: %.1f" % radius)
	else:
		set_y(spawn_y + 0.2 * dir)
		ed._set_status("Spawn Y: %.1f" % spawn_y)


# Where the mouse ray crosses the plane y = spawn_y: the spawner is placed and
# previewed there, so the ring stays under the cursor whatever the terrain
# height (the terrain hit is somewhere else on XZ when Y is above/below it).
func _at_spawn_y(mouse: Vector2) -> Vector3:
	var origin := ed._cam.project_ray_origin(mouse)
	var dir := ed._cam.project_ray_normal(mouse)
	var t := (spawn_y - origin.y) / dir.y if absf(dir.y) > 0.0001 else -1.0
	if t <= 0.0: return ed._raycast_or_plane(mouse)  # looking away from the plane
	return origin + dir * t


func on_delete(_event: InputEventKey, _hit: Vector3) -> void:
	var i := pick(get_viewport().get_mouse_position())
	if i < 0: return
	var removed := (spawns[i] as Dictionary)["name"] as String
	remove(i)
	ed._set_status("Spawner removed: " + removed)


func cancel() -> String:
	if not _dragging: return ""
	_dragging = false
	return "Spawner drag cancelled"


func is_dragging() -> bool:
	return _dragging


func update(_delta: float, mouse: Vector2, _hit: Vector3) -> void:
	update_ghost(_snap(_at_spawn_y(mouse)), _dragging, _drag_start)


# Arrow keys move the selected spawner one grid cell (Alt: 0.1), along the
# world axis nearest to the camera's view, so Up is always "away".
func on_key(event: InputEventKey) -> bool:
	var step := Vector2.ZERO
	match event.keycode:
		KEY_UP:    step = Vector2(0, -1)
		KEY_DOWN:  step = Vector2(0, 1)
		KEY_LEFT:  step = Vector2(-1, 0)
		KEY_RIGHT: step = Vector2(1, 0)
		_: return false
	if ed._typing() or selected < 0: return false
	var fwd := -ed._cam.global_transform.basis.z
	var f := Vector2(fwd.x, fwd.z)
	f = Vector2(signf(f.x), 0) if absf(f.x) > absf(f.y) else Vector2(0, signf(f.y))
	var right := Vector2(-f.y, f.x)
	var d := right * step.x - f * step.y
	var cs := 0.1 if event.alt_pressed else ed._wd.cell_size
	move_selected(d.x * cs, d.y * cs)
	var c := center_of(spawns[selected] as Dictionary)
	ed._set_status("Spawner moved to (%.1f, %.1f)" % [c.x, c.y])
	return true


func deactivate() -> void:
	hide_ghost()


func status_hint() -> String:
	return "[LMB] circle spawner  [LMB drag] rectangle  [LMB on one] select  [Scroll] Y ±0.2  [Shift+Scroll] radius  [Arrows] move  [Alt] no snap  [Del] remove  — %s ×%d r=%.1f y=%.1f  (%d spawners)" % \
		[monster, max_count, radius, spawn_y, spawns.size()]  # r = side for squares


# ── Undo ─────────────────────────────────────────────────────────────────────

func undo_feature() -> String:
	return "spawns"


func undo_snapshot() -> Variant:
	return spawns.duplicate(true)


func undo_restore(snap: Variant) -> void:
	spawns = (snap as Array).duplicate(true)
	selected = -1
	rebuild()
	_refresh_list()
