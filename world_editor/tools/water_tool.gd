extends "res://world_editor/tools/place_tool.gd"

# Water page (key 4): water rects drawn by LMB drag, the list of the world's
# rects with their exact fields, and the Water Y that terrain mode's [O] puts
# an ocean sheet at (ed._terrain_mode.water_height, shared with the Terrain page).
#
# Ocean sheets (chunk-sized rects made by [O]) belong to terrain: they are
# left out of the list and of this tool's undo, so the two histories never
# fight over the same rect.

var _ghost: Node3D
var _drag_start := Vector3.ZERO
var _dragging := false
var _y_offset := 0.0          # [Scroll]: added to the drag start's height
var _is_waterfall := false

var _y_offset_field: LineEdit
var _ocean_y_field: LineEdit
var _waterfall_check: CheckBox
var _list: ItemList
var _rows: Array[int] = []    # list row -> index into _wd._water_rects
var _sel := -1                # selected index into _wd._water_rects, -1 = none
var _edit_box: VBoxContainer
var _f_x: LineEdit
var _f_z: LineEdit
var _f_w: LineEdit
var _f_d: LineEdit
var _f_y: LineEdit
var _f_wf: CheckBox
var _count_label: Label
var _sel_label: Label         # header of the selected rect's fields

const COLOR_WATER := Color(0.1, 0.5, 0.9, 0.5)
const COLOR_FALL  := Color(1.0, 1.0, 1.0, 0.55)


# ── Page ─────────────────────────────────────────────────────────────────────

func page_description() -> String:
	return "Lakes, rivers and waterfalls: drag a rectangle on the ground."


func build_page(vbox: VBoxContainer) -> void:
	var draw := EdUi.section(vbox, "Draw")
	# A waterfall is not a separate data type: the same WaterRect the server
	# treats as flat water (WaterRect.is_waterfall in world.h), drawn white
	# here; the game client renders the cascade down the terrain under it.
	_waterfall_check = EdUi.check(draw, "Waterfall", _is_waterfall, func(on: bool) -> void:
		_is_waterfall = on
		ed._set_status("Waterfall: " + ("ON" if on else "off")),
		"Same data as water; the game renders a cascade down the terrain under it")
	_y_offset_field = EdUi.float_field(draw, "Y offset", _y_offset, func(v: float) -> void: _y_offset = v,
		-INF, INF, "Added to the height where the drag starts ([Scroll] ±0.1)")
	EdUi.hint(draw, "[LMB drag] draw a rect   [Scroll] Y offset   [Esc] cancel\n[Delete] remove the rect nearest the cursor   [Ctrl+Z] undo")

	var rects := EdUi.section(vbox, "Water rects")
	_count_label = EdUi.hint(rects, "")
	_list = EdUi.item_list(rects, 150)
	_list.item_selected.connect(func(row: int) -> void: _select(_rows[row] if row < _rows.size() else -1))
	_list.item_activated.connect(func(row: int) -> void:
		_select(_rows[row] if row < _rows.size() else -1)
		_go_to_selected())
	EdUi.hint(rects, "Click a rect to edit it, double-click to fly there. A newly drawn rect is selected.")
	_edit_box = VBoxContainer.new()
	rects.add_child(_edit_box)
	_sel_label = EdUi.header(_edit_box, "")
	_f_x = EdUi.float_field(_edit_box, "X", 0.0, func(v: float) -> void: _set_field("x", v))
	_f_z = EdUi.float_field(_edit_box, "Z", 0.0, func(v: float) -> void: _set_field("z", v))
	_f_w = EdUi.float_field(_edit_box, "Width", 1.0, func(v: float) -> void: _set_field("width", v), 0.1)
	_f_d = EdUi.float_field(_edit_box, "Depth", 1.0, func(v: float) -> void: _set_field("depth", v), 0.1)
	_f_y = EdUi.float_field(_edit_box, "Y", 0.0, func(v: float) -> void: _set_field("y", v))
	_f_wf = EdUi.check(_edit_box, "Waterfall", false, func(on: bool) -> void: _set_field("is_waterfall", on))
	EdUi.button_row(_edit_box, [
		["Go to", _go_to_selected, "Fly the camera to this rect"],
		["Deselect", _deselect, "Close these fields"],
		["Delete", _delete_selected, "Remove this rect (Ctrl+Z restores it)"],
	])

	var ocean := EdUi.section(vbox, "Ocean (terrain [O])")
	_ocean_y_field = EdUi.float_field(ocean, "Water Y", ed._terrain_mode.water_height,
		func(v: float) -> void: ed._terrain_mode.water_height = v, -INF, INF,
		"Height of the sheet [O] puts on an ocean chunk in terrain mode")
	EdUi.hint(ocean, "In terrain mode, [O] toggles the chunk under the cursor as ocean, with its water sheet at this Y (the Terrain page has a button for it too). Ocean sheets are undone with terrain.")

	_refresh_list()


func on_page_shown() -> void:
	_sync_fields()
	_refresh_list()


func sync_page() -> void:
	_sync_fields()


# Keeps the shared fields showing values changed elsewhere (scroll, Terrain page).
func _sync_fields() -> void:
	EdUi.set_value(_y_offset_field, _y_offset)
	EdUi.set_value(_ocean_y_field, ed._terrain_mode.water_height)
	if _waterfall_check != null and _waterfall_check.button_pressed != _is_waterfall:
		_waterfall_check.set_pressed_no_signal(_is_waterfall)


func _rect_text(i: int, d: Dictionary) -> String:
	return "#%d  %s  %.1f × %.1f  at (%.1f, %.1f)  y %.2f" % [i, "Waterfall" if d.get("is_waterfall", false) else "Water",
		d.width as float, d.depth as float, d.x as float, d.z as float, d.y as float]


func _refresh_list() -> void:
	if _list == null: return
	_list.clear()
	_rows.clear()
	var oceans := 0
	if ed._wd != null:
		for i in range(ed._wd._water_rects.size()):
			var d := ed._wd._water_rects[i] as Dictionary
			if ed._wd.is_ocean_sheet(d):
				oceans += 1
				continue
			_rows.append(i)
			_list.add_item(_rect_text(i, d))
	if _sel >= 0 and (ed._wd == null or not _rows.has(_sel)): _sel = -1
	if _sel >= 0:
		_list.select(_rows.find(_sel))
		_list.ensure_current_is_visible()
	_count_label.text = "%d rect(s), plus %d ocean sheet(s) from terrain [O]" % [_rows.size(), oceans] if ed._wd != null else "No world open"
	_fill_edit_fields()


func _select(i: int) -> void:
	_sel = i
	_fill_edit_fields()


func _deselect() -> void:
	_select(-1)
	_list.deselect_all()


func _fill_edit_fields() -> void:
	if _edit_box == null: return
	var ok := ed._wd != null and _sel >= 0 and _sel < ed._wd._water_rects.size()
	_edit_box.visible = ok
	if not ok: return
	var d := ed._wd._water_rects[_sel] as Dictionary
	_sel_label.text = "Rect #%d" % _sel
	EdUi.set_value(_f_x, d.x as float)
	EdUi.set_value(_f_z, d.z as float)
	EdUi.set_value(_f_w, d.width as float)
	EdUi.set_value(_f_d, d.depth as float)
	EdUi.set_value(_f_y, d.y as float)
	_f_wf.set_pressed_no_signal(d.get("is_waterfall", false) as bool)


func _set_field(key: String, value: Variant) -> void:
	if ed._wd == null or _sel < 0 or _sel >= ed._wd._water_rects.size(): return
	var d := ed._wd._water_rects[_sel] as Dictionary
	d[key] = value
	ed._rebuild_water()
	var row := _rows.find(_sel)
	if row >= 0: _list.set_item_text(row, _rect_text(_sel, d))


func _go_to_selected() -> void:
	if ed._wd == null or _sel < 0 or _sel >= ed._wd._water_rects.size(): return
	var d := ed._wd._water_rects[_sel] as Dictionary
	ed._cam.focus_on(Vector3(d.x as float, d.y as float, d.z as float), maxf(d.width as float, d.depth as float))


func _delete_selected() -> void:
	if ed._wd == null or _sel < 0 or _sel >= ed._wd._water_rects.size(): return
	ed._wd._water_rects.remove_at(_sel)
	_sel = -1
	ed._rebuild_water()
	_refresh_list()
	ed._set_status("Water rect removed")


# ── Placement ────────────────────────────────────────────────────────────────

func _drag_rect(hit: Vector3) -> Dictionary:
	var a := _drag_start if _dragging else hit
	return {
		"x": (a.x + hit.x) * 0.5, "z": (a.z + hit.z) * 0.5,
		"width": maxf(absf(hit.x - a.x), 0.5), "depth": maxf(absf(hit.z - a.z), 0.5),
		"y": (_drag_start.y if _dragging else hit.y) + _y_offset,
	}


func _update_ghost(hit: Vector3) -> void:
	if _ghost == null:
		_ghost = plane_ghost(COLOR_WATER)
		add_child(_ghost)
	var r := _drag_rect(hit)
	var mi := _ghost.get_child(0) as MeshInstance3D
	(mi.mesh as PlaneMesh).size = Vector2(r.width as float, r.depth as float)
	(mi.material_override as StandardMaterial3D).albedo_color = COLOR_FALL if _is_waterfall else COLOR_WATER
	_ghost.transform = Transform3D(Basis(), Vector3(r.x as float, r.y as float, r.z as float))
	_ghost.visible = true
	if _dragging:
		ed._set_status("%s: %.1f x %.1f  y=%.2f  [Scroll] adjust Y  [Esc] cancel" % [_kind(), r.width as float, r.depth as float, r.y as float])


func _kind() -> String:
	return "Waterfall" if _is_waterfall else "Water"


func _place_drag(mouse: Vector2) -> void:
	var r := _drag_rect(ed._cam.raycast_or_plane(mouse))
	ed._wd.add_water_rect(r.x as float, r.z as float, r.width as float, r.depth as float, r.y as float, _is_waterfall)
	ed._rebuild_water()
	_sel = ed._wd._water_rects.size() - 1
	_refresh_list()
	ed._set_status("%s placed (%.1f x %.1f) at (%.1f, %.1f) y=%.2f" % [_kind(), r.width as float, r.depth as float, r.x as float, r.z as float, r.y as float])


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	_sel = -1
	_refresh_list()


func on_world_changed() -> void:
	_refresh_list()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	if pressed:
		_drag_start = ed._cam.cursor_hit()
		_dragging = true
	elif _dragging:
		_place_drag(get_viewport().get_mouse_position())
		_dragging = false


func on_scroll(dir: int) -> void:
	_y_offset += 0.10 * dir
	EdUi.set_value(_y_offset_field, _y_offset)
	ed._set_status("Water Y offset: %+.2f" % _y_offset)


func on_delete(_event: InputEventKey, hit: Vector3) -> void:
	if ed._wd.remove_nearest_water_rect(hit.x, hit.z, 100.0):
		_sel = -1
		ed._rebuild_water()
		_refresh_list()
		ed._set_status("Water rect removed")


func cancel() -> String:
	if not _dragging: return ""
	_dragging = false
	return "Water drag cancelled"


func is_dragging() -> bool:
	return _dragging


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	_update_ghost(hit)


func deactivate() -> void:
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB drag] define rect  [Scroll] Y level  [Delete] remove nearest  [Esc] cancel  — %s y_offset=%+.2f" % [_kind(), _y_offset]


# The ghost rectangle already shows the footprint.
func brush_radius() -> float:
	return -1.0


# ── Undo ─────────────────────────────────────────────────────────────────────

func undo_feature() -> String:
	return "water"


func undo_snapshot() -> Variant:
	if ed._wd == null: return null
	var water: Array = []
	for r in ed._wd._water_rects:
		if not ed._wd.is_ocean_sheet(r as Dictionary): water.append((r as Dictionary).duplicate(true))
	return water


func undo_restore(snap: Variant) -> void:
	var water: Array = []
	for r in ed._wd._water_rects:
		if ed._wd.is_ocean_sheet(r as Dictionary): water.append(r)
	water.append_array((snap as Array).duplicate(true))
	ed._wd._water_rects = water
	_sel = -1
	ed._rebuild_water()
	_refresh_list()
