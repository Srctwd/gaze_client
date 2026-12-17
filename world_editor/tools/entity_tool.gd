extends "res://world_editor/tools/place_tool.gd"

# Hand-placed entities — the editor side of the server's entities.json (see
# entities_load in src/systems/entities.cpp): chests and berry bushes. Each
# opened world keeps its own list next to it: world.bin <-> world.entities.json;
# deploy copies that file to ~/stone_gaze/entities.json.
#
# Entry shapes (same as the server reads; keys this tool doesn't know are kept):
#   {"type": "Chest", "id", "x", "z", "y"?, "rot_y", "items": [{"item", "quantity"?}]}
#   {"type": "BerryBush", "x", "z", "y"?, "rot_y", "max", "regrow"}
# "y" is written only when the entity stands off the terrain (a floor, a cave),
# like the hand-written chests — the server uses the terrain height otherwise.


const TYPES        := ["Chest", "BerryBush"]
const PICK_RADIUS  := 1.2
const CHEST_COLOR  := Color(0.65, 0.4, 0.15)
const BUSH_COLOR   := Color(0.2, 0.7, 0.25)
const SEL_COLOR    := Color(1.0, 0.9, 0.2)
const GHOST_ALPHA  := 0.45
const ROT_STEP     := PI / 12.0  # 15° per scroll notch

var wd: EditorWorldData
var entities: Array = []   # Array[Dictionary], entries as above
var selected: int = -1
var item_names: PackedStringArray = []

# Settings for the next placed entity — also what the panel edits on the selected one.
var type: String = "BerryBush"
var rot_y: float = 0.0
var items_text: String = "Torch"   # chest contents: "Torch, Arrow x5"
var bush_max: int = 12
var bush_regrow: float = 60.0

var _markers: AoiSet   # entity markers exist only near the camera
var _ghost: MeshInstance3D
var _ui: Dictionary = {}       # page widgets by name (empty until build_page)
var _rows: PackedInt32Array = []  # list row -> index in entities (the list can be filtered)
var _content_row := -1        # selected row of the chest contents list
var _syncing := false
var _moving := false          # LMB went down on an entity: dragging moves it


func _ready() -> void:
	_markers = make_aoi(self, func(): return entities, point_footprint, _build_marker)
	_ghost = MeshInstance3D.new()
	add_child(_ghost)
	_ghost.visible = false
	_load_item_names()


# ── data ─────────────────────────────────────────────────────────────────────

func _load_item_names() -> void:
	for it in EdFiles.stone_gaze_json("item_types.json"):
		if (it as Dictionary).has("name"): item_names.append(str((it as Dictionary)["name"]))


# The item's prefab under res://assets/items ("Wooden Bow" -> WoodenBow.tscn),
# for the picker's thumbnail; "" when there is none.
static func _item_scene(n: String) -> String:
	return EdAssetCatalog.resolve(n.replace(" ", "") + ".tscn", "items")


static func path_for(world_path: String) -> String:
	return EdFiles.sidecar_path(world_path, ".entities.json")


func setup(world: EditorWorldData) -> void:
	wd = world
	entities.clear()
	selected = -1
	rebuild()


func load_for(world_path: String) -> int:
	entities.clear()
	selected = -1
	for e in EdFiles.read_json_array(path_for(world_path)):
		entities.append(_normalized(e as Dictionary))
	rebuild()
	return entities.size()


# One entry per line, keys in a fixed order — easy to read and diff.
func save_for(world_path: String) -> bool:
	var lines := PackedStringArray()
	for e in entities:
		lines.append("  " + _entry_json(e as Dictionary))
	return EdFiles.write_text(path_for(world_path), "[\n" + ",\n".join(lines) + "\n]\n")


func _entry_json(e: Dictionary) -> String:
	var order := ["type", "id", "x", "y", "z", "rot_y", "max", "regrow", "items"]
	var parts := PackedStringArray()
	for k in order:
		if e.has(k): parts.append("%s: %s" % [JSON.stringify(k), JSON.stringify(e[k])])
	for k in e:
		if not k in order: parts.append("%s: %s" % [JSON.stringify(k), JSON.stringify(e[k])])
	return "{ " + ", ".join(parts) + " }"


# Fragment import: merges the entities saved next to `fragment_path`, shifted
# by (offset_x, offset_z). An existing entity of the same type on the same spot
# is replaced, so importing the same fragment twice doesn't duplicate it.
# Incoming chests always get fresh ids: the fragment numbered its own, and
# an id must never be reused (it keys who has looted the chest).
# Returns how many were imported.
# `turns` clockwise quarter turns in `foot`, the fragment's footprint, first
# (see EditorWorldData.rotate_quarter_turns), then the offset.
func import_from(fragment_path: String, offset_x: float, offset_z: float, turns: int = 0, foot: Rect2 = Rect2()) -> int:
	var data := EdFiles.read_json_array(path_for(fragment_path))
	if data.is_empty(): return 0
	var incoming: Array = []
	for e in data:
		if not ((e as Dictionary).has("x") and (e as Dictionary).has("z")): continue
		var d := _normalized(e as Dictionary)
		turn_entity(d, turns, foot)
		d["x"] = snappedf(float(d["x"]) + offset_x, 0.1)
		d["z"] = snappedf(float(d["z"]) + offset_z, 0.1)
		incoming.append(d)
	var next_id := _next_chest_id()  # before any removal, so a replaced chest's id isn't handed out again
	for d in incoming:
		var p := Vector2(float(d["x"]), float(d["z"]))
		var i := entities.size() - 1
		while i >= 0:
			var o := entities[i] as Dictionary
			if o["type"] == d["type"] and Vector2(float(o["x"]), float(o["z"])).distance_to(p) < 0.15:
				entities.remove_at(i)
			i -= 1
	for d in incoming:
		if d["type"] == "Chest":
			d["id"] = next_id
			next_id += 1
		entities.append(d)
	selected = -1
	rebuild()
	return incoming.size()


# Turns an entity's place and facing like EditorWorldData.rotate_quarter_turns.
static func turn_entity(d: Dictionary, turns: int, foot: Rect2) -> void:
	if posmod(turns, 4) == 0: return
	var p := EditorWorldData.turn_point(Vector2(float(d["x"]), float(d["z"])), turns, foot)
	d["x"] = snappedf(p.x, 0.1)
	d["z"] = snappedf(p.y, 0.1)
	d["rot_y"] = snappedf(EditorWorldData.turn_angle(float(d.get("rot_y", 0.0)), turns), 0.01)


# JSON numbers load as floats — keep counts and ids as ints so the file round-trips cleanly.
func _normalized(e: Dictionary) -> Dictionary:
	var out := e.duplicate(true)
	out["type"] = str(out.get("type", "Chest"))
	if out.has("id"): out["id"] = int(out["id"])
	if out.has("max"): out["max"] = int(out["max"])
	if out.has("items"):
		for it in out["items"]:
			if it is Dictionary and (it as Dictionary).has("quantity"):
				(it as Dictionary)["quantity"] = int((it as Dictionary)["quantity"])
	return out


func _next_chest_id() -> int:
	var top := 0
	for e in entities:
		if (e as Dictionary).get("type") == "Chest": top = maxi(top, int((e as Dictionary).get("id", 0)))
	return top + 1


# "Torch, Arrow x5" <-> [{"item": "Torch"}, {"item": "Arrow", "quantity": 5}]
func _parse_items(text: String) -> Array:
	var out := []
	for part in text.split(",", false):
		var p := part.strip_edges()
		if p.is_empty(): continue
		var qty := 1
		var m := RegEx.create_from_string("^(.*?)\\s+x(\\d+)$").search(p)
		if m:
			p = m.get_string(1).strip_edges()
			qty = maxi(int(m.get_string(2)), 1)
		out.append({ "item": p } if qty == 1 else { "item": p, "quantity": qty })
	return out


static func _items_text(items: Array) -> String:
	var parts := PackedStringArray()
	for it in items:
		var d := it as Dictionary
		var q := int(d.get("quantity", 1))
		parts.append(str(d.get("item", "")) + ("" if q == 1 else " x%d" % q))
	return ", ".join(parts)


func _unknown_items(items: Array) -> PackedStringArray:
	var bad := PackedStringArray()
	for it in items:
		var n := str((it as Dictionary).get("item", ""))
		if not item_names.is_empty() and not n in item_names: bad.append(n)
	return bad


# ── editing ──────────────────────────────────────────────────────────────────

func _terrain_y(x: float, z: float) -> float:
	if wd == null: return 0.0
	var y := wd.get_layer_height_at(x, z, "h1")
	return 0.0 if is_nan(y) else y


func _entity_y(e: Dictionary) -> float:
	return float(e["y"]) if e.has("y") else _terrain_y(float(e["x"]), float(e["z"]))


# Writes the position; "y" only when the point is off the terrain.
func _set_pos(e: Dictionary, hit: Vector3) -> void:
	e["x"] = snappedf(hit.x, 0.1)
	e["z"] = snappedf(hit.z, 0.1)
	if absf(hit.y - _terrain_y(hit.x, hit.z)) > 0.05: e["y"] = snappedf(hit.y, 0.01)
	else: e.erase("y")


func add_at(hit: Vector3) -> void:
	var e := { "type": type, "rot_y": snappedf(rot_y, 0.01) }
	if type == "Chest":
		e["id"] = _next_chest_id()
		e["items"] = _parse_items(items_text)
	else:
		e["max"] = bush_max
		e["regrow"] = bush_regrow
	_set_pos(e, hit)
	entities.append(e)
	select(entities.size() - 1)


# Index of the entity nearest `hit` within PICK_RADIUS (planar), -1 if none.
func pick(hit: Vector3) -> int:
	var best := -1
	var best_d := PICK_RADIUS
	for i in entities.size():
		var e := entities[i] as Dictionary
		var d := Vector2(hit.x - float(e["x"]), hit.z - float(e["z"])).length()
		if d < best_d:
			best_d = d
			best = i
	return best


func remove(i: int) -> void:
	if i < 0 or i >= entities.size(): return
	entities.remove_at(i)
	selected = -1
	rebuild()


func select(i: int) -> void:
	selected = i
	if i >= 0 and i < entities.size():
		var e := entities[i] as Dictionary
		type = e["type"]
		rot_y = float(e.get("rot_y", 0.0))
		if type == "Chest":
			items_text = _items_text(e.get("items", []))
		else:
			bush_max = int(e.get("max", 1))
			bush_regrow = float(e.get("regrow", 60.0))
	_sync_fields()
	rebuild()


# Panel edits go to the selected entity (as well as becoming the settings for
# the next placement). The type of a placed entity doesn't change.
func _apply_to_selected() -> void:
	if _syncing or selected < 0 or selected >= entities.size(): return
	var e := entities[selected] as Dictionary
	e["rot_y"] = snappedf(rot_y, 0.01)
	if e["type"] == "Chest":
		e["items"] = _parse_items(items_text)
	elif e["type"] == "BerryBush":
		e["max"] = bush_max
		e["regrow"] = bush_regrow
	rebuild()


# ── visuals ──────────────────────────────────────────────────────────────────

func _mat(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	if color.a < 1.0: m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m


# A chest-sized box, or a bush-sized sphere — the game's models live in gaze_client.
func _shape(t: String) -> Mesh:
	if t == "Chest":
		var b := BoxMesh.new()
		b.size = Vector3(1.25, 0.77, 0.74)
		return b
	var s := SphereMesh.new()
	s.radius = 0.7
	s.height = 1.3
	return s


func _shape_offset(t: String) -> Vector3:
	return Vector3(0, 0.385, 0) if t == "Chest" else Vector3(0, 0.65, 0)


func _label(text: String, color: Color) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.modulate = color
	l.outline_size = 8
	l.font_size = 40
	l.pixel_size = 0.01
	return l


func _describe(e: Dictionary) -> String:
	if e["type"] == "Chest":
		return "Chest #%d: %s" % [int(e.get("id", 0)), _items_text(e.get("items", []))]
	return "BerryBush ×%d / %ds" % [int(e.get("max", 1)), int(float(e.get("regrow", 60.0)))]


func rebuild() -> void:
	if _markers == null: return
	_markers.invalidate()
	_refresh_list()


func _build_marker(e: Dictionary, i: int, holder: Node3D) -> void:
	var t := e["type"] as String
	var base := CHEST_COLOR if t == "Chest" else BUSH_COLOR
	var pos := Vector3(float(e["x"]), _entity_y(e), float(e["z"]))
	var root := Node3D.new()
	holder.add_child(root)
	root.position = pos
	root.rotation.y = float(e.get("rot_y", 0.0))
	var mi := MeshInstance3D.new()
	mi.mesh = _shape(t)
	mi.position = _shape_offset(t)
	mi.material_override = _mat(SEL_COLOR if i == selected else base)
	root.add_child(mi)
	var lbl := _label(_describe(e), SEL_COLOR if i == selected else Color.WHITE)
	lbl.position = Vector3(0, 2.0, 0)
	root.add_child(lbl)


func _update_ghost(hit: Vector3) -> void:
	_ghost.visible = true
	_ghost.mesh = _shape(type)
	var c := CHEST_COLOR if type == "Chest" else BUSH_COLOR
	_ghost.material_override = _mat(Color(c.r, c.g, c.b, GHOST_ALPHA))
	_ghost.position = hit + _shape_offset(type).rotated(Vector3.UP, rot_y)
	_ghost.rotation.y = rot_y


# ── panel page ───────────────────────────────────────────────────────────────
#
#   Place           type (Chest / BerryBush) and rotation
#   Chest contents  item list + quantity, searchable item picker, text form
#   Berry bush      berries and regrow time
#   Selected        position, Go to / Deselect / Delete; empty state
#   Entities        filterable list of every entity in the world
#   Controls        key/mouse reference (collapsed)
# Place / Chest / Bush are the next entity's settings, and the selected
# one's while one is selected (same as the scroll wheel).

func page_description() -> String:
	return "Chests and berry bushes, saved next to the world as <world>.entities.json"


func build_page(vbox: VBoxContainer) -> void:
	_ui.clear()

	var place := EdUi.section(vbox, "Place")
	_ui["target"] = EdUi.hint(place, "")
	var type_box := HBoxContainer.new()
	EdUi.row(place, "Type", type_box)
	_ui["type"] = EdUi.toggle_row(type_box, TYPES, type, _pick_type)
	(type_box.get_child(0) as Control).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ui["rot"] = EdUi.float_field(place, "Rotation °", rad_to_deg(rot_y), func(v: float) -> void:
		rot_y = deg_to_rad(v)
		_apply_to_selected(), -INF, INF, "Facing, in degrees — [Scroll] ±15°")

	# Chest contents. items_text stays the single source of truth; the list,
	# the picker and the text field all edit it.
	var chest_holder := VBoxContainer.new()
	vbox.add_child(chest_holder)
	_ui["chest"] = chest_holder
	var chest := EdUi.section(chest_holder, "Chest contents")
	var contents := EdUi.item_list(chest, 110.0)
	contents.item_selected.connect(func(r: int) -> void:
		_content_row = r
		_sync_contents())
	_ui["contents"] = contents
	var qty_row := HBoxContainer.new()
	chest.add_child(qty_row)
	_ui["qty"] = EdUi.int_field(qty_row, "Quantity", 1, _set_content_qty, 1, 9999)
	(qty_row.get_child(0) as Control).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ui["remove_item"] = EdUi.button(qty_row, "Remove", _remove_content, "Take the selected item out of the chest")
	(_ui["remove_item"] as Button).size_flags_horizontal = Control.SIZE_SHRINK_END
	_ui["unknown"] = EdUi.hint(chest, "")
	(_ui["unknown"] as Label).add_theme_color_override("font_color", Color(1.0, 0.5, 0.4))
	EdUi.header(chest, "Add item")
	var picker := EdNamePicker.new(140.0, _item_scene)
	chest.add_child(picker)
	picker.set_names(item_names)
	picker.activated.connect(_add_content)
	_ui["picker"] = picker
	EdUi.button(chest, "Add to chest", func() -> void: _add_content(picker.get_selected()),
		"Adds the item picked above (double-click an item does the same)")
	if item_names.is_empty():
		EdUi.hint(chest, "No item names: ../stone_gaze/item_types.json is missing or empty.")
	_ui["items"] = EdUi.text_field(chest, "As text", items_text, Callable(), "Torch, Arrow x5",
		func(v: String) -> void:
			items_text = v
			var bad := _unknown_items(_parse_items(v))
			if not bad.is_empty(): ed._set_status("Unknown item(s): " + ", ".join(bad))
			_apply_to_selected()
			_sync_contents())

	var bush_holder := VBoxContainer.new()
	vbox.add_child(bush_holder)
	_ui["bush"] = bush_holder
	var bush := EdUi.section(bush_holder, "Berry bush")
	_ui["max"] = EdUi.int_field(bush, "Berries", bush_max, func(v: int) -> void:
		bush_max = v
		_apply_to_selected(), 1, 12, "Berries the bush holds when fully grown (1–12)")
	_ui["regrow"] = EdUi.float_field(bush, "Regrow s", bush_regrow, func(v: float) -> void:
		bush_regrow = v
		_apply_to_selected(), 1.0, INF, "Seconds for one berry to grow back")

	var sel := EdUi.section(vbox, "Selected entity")
	_ui["sel_empty"] = EdUi.hint(sel, "Nothing selected. Click an entity in the 3D view or in the list below; the settings above then edit it.")
	var box := VBoxContainer.new()
	sel.add_child(box)
	_ui["sel_box"] = box
	_ui["sel_title"] = EdUi.label(box, "")
	_ui["pos"] = EdUi.float_fields_row(box, "Position X / Z", [
		[0.0, func(v: float) -> void: _set_selected_xz(v, NAN), -INF, INF, "X"],
		[0.0, func(v: float) -> void: _set_selected_xz(NAN, v), -INF, INF, "Z"],
	])
	_ui["sel_y"] = EdUi.hint(box, "")
	EdUi.button_row(box, [
		["Go to", _go_to_selected, "Fly the camera to this entity"],
		["Deselect", func() -> void: select(-1), "Settings then apply to new entities only"],
		["Delete", _delete_selected, "Remove this entity"],
	])

	var lst := EdUi.section(vbox, "Entities")
	var filter := EdUi.text_field(lst, "", "", Callable(), "Filter by type, id or item…",
		func(_t: String) -> void: _refresh_list())
	filter.clear_button_enabled = true
	_ui["filter"] = filter
	_ui["count"] = EdUi.hint(lst, "")
	var list := EdUi.item_list(lst, 180.0)
	list.item_selected.connect(func(r: int) -> void:
		if r < _rows.size(): select(_rows[r]))
	list.item_activated.connect(func(r: int) -> void:
		if r < _rows.size():
			select(_rows[r])
			_go_to_selected())
	_ui["list"] = list

	var keys := EdUi.section(vbox, "Controls", true)
	EdUi.hint(keys, "[LMB] place the chosen type\n" +
		"[LMB] on one: select it; drag to move it\n" +
		"[Scroll] rotate ±15° (the selected one too)\n" +
		"[Del] remove the one under the cursor\n" +
		"Chest ids are assigned automatically and must never be reused (they key who has looted the chest).\n" +
		"Saved with the world as <world>.entities.json; deploy it as entities.json.")
	_sync_fields()
	_refresh_list()


func on_page_shown() -> void:
	_sync_fields()
	_refresh_list()


func _has_selection() -> bool:
	return selected >= 0 and selected < entities.size()


# Type toggle: what [LMB] places. A placed entity keeps its type, so picking
# the other type drops the selection rather than showing fields that could
# not apply to it.
func _pick_type(t: String) -> void:
	type = t
	if _has_selection() and (entities[selected] as Dictionary)["type"] != t:
		selected = -1
		rebuild()
	_sync_fields()
	ed._set_status("Entity type: " + type)


# ── chest contents (all edits go through items_text) ──

func _set_items(items: Array) -> void:
	items_text = _items_text(items)
	_apply_to_selected()
	_sync_fields()


func _add_content(n: String) -> void:
	if n.is_empty(): return
	var items := _parse_items(items_text)
	_content_row = -1
	for i in items.size():
		var d := items[i] as Dictionary
		if str(d.get("item", "")) == n:
			d["quantity"] = int(d.get("quantity", 1)) + 1
			_content_row = i
	if _content_row < 0:
		items.append({ "item": n })
		_content_row = items.size() - 1
	_set_items(items)
	ed._set_status("Chest: added " + n)


func _remove_content() -> void:
	var items := _parse_items(items_text)
	if _content_row < 0 or _content_row >= items.size(): return
	items.remove_at(_content_row)
	_content_row = mini(_content_row, items.size() - 1)
	_set_items(items)


func _set_content_qty(q: int) -> void:
	if _syncing: return
	var items := _parse_items(items_text)
	if _content_row < 0 or _content_row >= items.size(): return
	var d := items[_content_row] as Dictionary
	if q == 1: d.erase("quantity")
	else: d["quantity"] = q
	_set_items(items)


func _sync_contents() -> void:
	var list := _ui.get("contents") as ItemList
	if list == null: return
	var items := _parse_items(items_text)
	list.clear()
	for it in items:
		var d := it as Dictionary
		var q := int(d.get("quantity", 1))
		list.add_item(str(d.get("item", "")) + ("" if q == 1 else "  ×%d" % q))
	if items.is_empty():
		var r := list.add_item("Empty chest: add items below")
		list.set_item_disabled(r, true)
		list.set_item_selectable(r, false)
		_content_row = -1
	_content_row = mini(_content_row, items.size() - 1)
	var has_row := _content_row >= 0
	if has_row: list.select(_content_row)
	var qty := _ui["qty"] as LineEdit
	qty.editable = has_row
	_syncing = true
	EdUi.set_value(qty, int((items[_content_row] as Dictionary).get("quantity", 1)) if has_row else 1)
	_syncing = false
	(_ui["remove_item"] as Button).disabled = not has_row
	var bad := _unknown_items(items)
	(_ui["unknown"] as Label).text = "" if bad.is_empty() else "Not in item_types.json: " + ", ".join(bad)
	(_ui["unknown"] as Label).visible = not bad.is_empty()
	EdUi.set_text(_ui["items"] as LineEdit, items_text)


# ── selection inspector ──

# Position field edits; NAN keeps that axis. A set "y" (an entity on a floor
# or in a cave) is kept.
func _set_selected_xz(x: float, z: float) -> void:
	if _syncing or not _has_selection(): return
	var e := entities[selected] as Dictionary
	if not is_nan(x): e["x"] = snappedf(x, 0.1)
	if not is_nan(z): e["z"] = snappedf(z, 0.1)
	rebuild()


func _go_to_selected() -> void:
	if not _has_selection(): return
	var e := entities[selected] as Dictionary
	ed._cam.focus_on(Vector3(float(e["x"]), _entity_y(e), float(e["z"])), 6.0)


func _delete_selected() -> void:
	if not _has_selection(): return
	var removed := _describe(entities[selected] as Dictionary)
	remove(selected)
	ed._set_status("Removed " + removed)


func _refresh_list() -> void:
	var list := _ui.get("list") as ItemList
	if list == null: return
	list.clear()
	_rows.clear()
	var q := (_ui["filter"] as LineEdit).text.strip_edges().to_lower()
	for i in entities.size():
		var text := _describe(entities[i] as Dictionary)
		if not q.is_empty() and not text.to_lower().contains(q): continue
		_rows.append(i)
		list.add_item(text)
	var row := _rows.find(selected) if _has_selection() else -1
	if row >= 0:
		list.select(row)
		list.ensure_current_is_visible()
	var count := _ui["count"] as Label
	if entities.is_empty():
		count.text = "No entities yet. Click the ground in the 3D view to place one."
	elif _rows.size() == entities.size():
		count.text = "%d entities" % entities.size() if entities.size() != 1 else "1 entity"
	else:
		count.text = "%d of %d entities match" % [_rows.size(), entities.size()]
	_sync_selection()


# The Selected section: the selected entity's own fields, or the empty state.
func _sync_selection() -> void:
	if _ui.is_empty(): return
	var has := _has_selection()
	(_ui["sel_empty"] as Control).visible = not has
	(_ui["sel_box"] as Control).visible = has
	(_ui["target"] as Label).text = \
		"Editing the selected entity, and used for the next one you place." if has else \
		"Used for the next entity you place. Select one to edit it."
	if not has: return
	var e := entities[selected] as Dictionary
	(_ui["sel_title"] as Label).text = _describe(e)
	_syncing = true
	var pos: Array = _ui["pos"]
	EdUi.set_value(pos[0] as LineEdit, float(e["x"]))
	EdUi.set_value(pos[1] as LineEdit, float(e["z"]))
	_syncing = false
	(_ui["sel_y"] as Label).text = "Y %s (off the terrain: kept as set)" % EdUi.fmt(float(e["y"])) if e.has("y") \
		else "Y %s (on the terrain)" % EdUi.fmt(_entity_y(e))


# The Place / Chest / Bush widgets show the current settings (changed by the
# scroll wheel, selection, or the fields themselves).
func _sync_fields() -> void:
	if _ui.is_empty(): return
	_syncing = true
	EdUi.set_toggle(_ui["type"] as Dictionary, type)
	EdUi.set_value(_ui["rot"] as LineEdit, roundf(rad_to_deg(rot_y)))
	EdUi.set_value(_ui["max"] as LineEdit, bush_max)
	EdUi.set_value(_ui["regrow"] as LineEdit, bush_regrow)
	(_ui["chest"] as Control).visible = type == "Chest"
	(_ui["bush"] as Control).visible = type == "BerryBush"
	_syncing = false
	_sync_contents()
	_sync_selection()


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	setup(ed._wd)
	if not ed._world_path.is_empty():
		load_for(ed._world_path)


# Import reshapes terrain under the entities — re-seat their markers.
func on_world_changed() -> void:
	rebuild()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	var hit := ed._cam.cursor_hit()
	if pressed:
		var picked := pick(hit)
		if picked >= 0:
			select(picked)
			_moving = true
			ed._set_status("Selected " + _describe(entities[picked] as Dictionary))
		else:
			add_at(hit)
			ed._set_status("Placed " + _describe(entities[selected] as Dictionary))
	elif _moving:
		_moving = false


func on_scroll(dir: int) -> void:
	rot_y = wrapf(rot_y + ROT_STEP * dir, -PI, PI)
	_sync_fields()
	_apply_to_selected()
	ed._set_status("Rotation: %d°" % roundi(rad_to_deg(rot_y)))


func on_delete(_event: InputEventKey, hit: Vector3) -> void:
	var i := pick(hit)
	if i < 0: return
	var removed := _describe(entities[i] as Dictionary)
	remove(i)
	ed._set_status("Removed " + removed)


func cancel() -> String:
	if not _moving: return ""
	_moving = false
	return "Entity move stopped"


func is_dragging() -> bool:
	return _moving


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	if _moving and selected >= 0 and selected < entities.size():
		_ghost.visible = false
		_set_pos(entities[selected] as Dictionary, hit)
		rebuild()
		return
	_update_ghost(hit)


func deactivate() -> void:
	_moving = false
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB] place  [LMB on one] select/drag to move  [Scroll] rotate  [Del] remove  — %s rot %d°  (%d entities)" % \
		[type, roundi(rad_to_deg(rot_y)), entities.size()]


# ── Undo ─────────────────────────────────────────────────────────────────────

func undo_feature() -> String:
	return "entities"


func undo_snapshot() -> Variant:
	return entities.duplicate(true)


func undo_restore(snap: Variant) -> void:
	entities = (snap as Array).duplicate(true)
	selected = -1
	rebuild()
	_sync_fields()
	_refresh_list()
