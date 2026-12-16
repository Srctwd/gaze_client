extends "res://world_editor/tools/place_tool.gd"

# Objects page (keys 1 / 2 = object types 0 / 1): static objects from
# object_types.json (trees, rocks, ...), placed on whichever sheet the ray
# hits. Water lives in water_tool.gd, chunk add in chunk_tool.gd.
# Reaches the editor (world, camera, shared type tables, status line, undo
# history) through `ed`; see tools/place_tool.gd for the hooks main.gd calls.

var _ghost: Node3D  # this tool's own placement preview

const LAYER_NAMES := ["surface", "cave ceiling", "cave floor"]  # a static object's layer


func page_description() -> String:
	return "Static objects from object_types.json (trees, rocks, …)."


func _place_object() -> void:
	var hit := ed._cam.cursor_hit()
	if not ed._types.objects.has(ed._place_type):
		ed._set_status("Unknown object type %d" % ed._place_type)
		return
	var def := ed._types.objects[ed._place_type] as Dictionary
	var height := ed._types.object_height(ed._place_type, ed._obj_radius)
	# The sheet the ray hit — surface, top of a cave ceiling or cave floor.
	var layer := ed._wd.sheet_at(hit.x, hit.y, hit.z)
	ed._wd.add_static_object(ed._place_type, hit.x, hit.z, ed._obj_radius, height, layer)
	ed._rebuild_objects()
	ed._set_status("Placed %s at (%.0f, %.0f) on %s" % [def.get("name", "?"), hit.x, hit.z, LAYER_NAMES[layer]])


# ── Objects page ─────────────────────────────────────────────────────────────
# A list of every object_types.json row (built from the table, so a new object
# type needs no code here), the shared radius, and what the keys do. The page
# follows the editor state (keys 1 / 2, scroll) while it is visible.

const RADIUS_MIN := 0.10
const RADIUS_MAX := 15.0

var _type_list: ItemList
var _type_ids: Array[int] = []       # list row -> object type id
var _radius_field: LineEdit
var _info: Label                     # selected type + derived size
var _count_label: Label              # objects in the world, per type
var _shown_place_type := -1          # what _type_list / _info currently show
var _shown_radius := NAN
var _shown_obj_count := -1


func build_page(vbox: VBoxContainer) -> void:
	var types := EdUi.section(vbox, "Object type")
	_type_list = EdUi.item_list(types, 220.0)
	_type_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	if EdThumbnails.enabled():
		_type_list.fixed_icon_size = Vector2i(36, 36)
		_type_list.icon_mode = ItemList.ICON_MODE_LEFT
	_type_list.item_selected.connect(func(i: int) -> void: _pick_type(_type_ids[i]))
	_fill_type_list()
	_info = EdUi.label(types)

	var size := EdUi.section(vbox, "Size")
	_radius_field = EdUi.float_field(size, "Radius", ed._obj_radius,
		func(v: float) -> void: ed._obj_radius = v,
		RADIUS_MIN, RADIUS_MAX, "Collider radius of the next object (%.1f – %.0f). [Scroll] changes it by 0.1." % [RADIUS_MIN, RADIUS_MAX])
	EdUi.button_row(size, [
		["− 0.5", func() -> void: _nudge_radius(-0.5), "Smaller"],
		["+ 0.5", func() -> void: _nudge_radius(0.5), "Larger"],
	])
	EdUi.hint(size, "The model scales with its collider; the height follows the type's height ratio.")

	var world := EdUi.section(vbox, "In this world")
	_count_label = EdUi.label(world)

	var keys := EdUi.section(vbox, "Keys")
	EdUi.hint(keys, "[1] %s   [2] %s\n[LMB] place on the sheet under the cursor (surface, cave ceiling or cave floor)\n[Scroll] radius ±0.1\n[Delete] remove the nearest object (within 20 m)\n[Ctrl+Z] / [Ctrl+Y] undo / redo objects" %
		[ed._types.object_name(0), ed._types.object_name(1)])
	_sync_page(true)


func on_page_shown() -> void:
	_sync_page(true)


# One row per object type, sorted by id: "name  (id)", thumbnail of its mesh.
func _fill_type_list() -> void:
	_type_list.clear()
	_type_ids.clear()
	for id in ed._types.object_ids():
		var def := ed._types.objects[id] as Dictionary
		var mesh := def.get("mesh", "") as String
		var i := _type_list.add_item("%s   (%d)" % [def.get("name", str(id)), id])
		_type_list.set_item_tooltip(i, "Object type %d\n%s" % [id, mesh])
		_type_ids.append(id as int)
		if not mesh.is_empty():
			var tex := EdThumbnails.request(mesh, _on_thumbnail)
			if tex != null: _type_list.set_item_icon(i, tex)


func _on_thumbnail(path: String, tex: Texture2D) -> void:
	if not is_instance_valid(_type_list) or tex == null: return
	for i in range(_type_ids.size()):
		var def := ed._types.objects.get(_type_ids[i], {}) as Dictionary
		if def.get("mesh", "") == path and i < _type_list.item_count:
			_type_list.set_item_icon(i, tex)


func _pick_type(id: int) -> void:
	ed._place_type = id
	ed._set_status(ed._types.object_name(id) + " selected")


func _nudge_radius(d: float) -> void:
	ed._obj_radius = clampf(ed._obj_radius + d, RADIUS_MIN, RADIUS_MAX)
	ed._set_status("Object radius: %.2f" % ed._obj_radius)


# Keeps the page in step with state changed elsewhere (keys 1 / 2, scroll,
# undo, other pages sharing _obj_radius). Cheap: only touches widgets whose
# value changed.
func sync_page() -> void:
	_sync_page(false)


func _sync_page(force: bool) -> void:
	if _type_list == null: return
	var is_object := ed._types.objects.has(ed._place_type)
	if force or ed._place_type != _shown_place_type or not is_equal_approx(ed._obj_radius, _shown_radius):
		_shown_place_type = ed._place_type
		_shown_radius = ed._obj_radius
		var row := _type_ids.find(ed._place_type) if is_object else -1
		if row >= 0:
			if not _type_list.is_selected(row):
				_type_list.select(row)
				_type_list.ensure_current_is_visible()
		else:
			_type_list.deselect_all()
		EdUi.set_value(_radius_field, ed._obj_radius)
		if is_object:
			var def := ed._types.objects[ed._place_type] as Dictionary
			_info.text = "Placing: %s  —  radius %.2f, height %.2f" % [def.get("name", "?"), ed._obj_radius,
				ed._types.object_height(ed._place_type, ed._obj_radius)]
		else:
			_info.text = "Pick a type to place."
	var objs: Array = ed._wd._static_objects if ed._wd != null else []
	if force or objs.size() != _shown_obj_count:
		_shown_obj_count = objs.size()
		_count_label.text = _count_text(objs)


# "12 objects: Tree 8, Rock 4".
func _count_text(objs: Array) -> String:
	if ed._wd == null: return "No world open."
	if objs.is_empty(): return "No static objects yet."
	var per := {}
	for o in objs:
		var t := (o as Dictionary)["type"] as int
		per[t] = (per.get(t, 0) as int) + 1
	var ids := per.keys()
	ids.sort()
	var parts := PackedStringArray()
	for id in ids: parts.append("%s %d" % [ed._types.object_name(id), per[id]])
	return "%d object%s: %s" % [objs.size(), "" if objs.size() == 1 else "s", ", ".join(parts)]


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	if pressed:
		_place_object()


func on_scroll(dir: int) -> void:
	ed._obj_radius = clampf(ed._obj_radius + 0.10 * dir, RADIUS_MIN, RADIUS_MAX)
	ed._set_status("Object radius: %.2f" % ed._obj_radius)


func on_delete(_event: InputEventKey, hit: Vector3) -> void:
	if ed._wd.remove_nearest_object(hit.x, hit.y, hit.z, 20.0):
		ed._rebuild_objects()
		ed._set_status("Object removed")


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	_update_object_ghost(hit)


func deactivate() -> void:
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB] place  [Delete] remove nearest  [1] %s  [2] %s  [3] chunk  [4] water  [Scroll] size  — current: %s r=%.2f" % \
		[ed._types.object_name(0).to_lower(), ed._types.object_name(1).to_lower(), ed._types.object_name(ed._place_type), ed._obj_radius]


# Preview of the selected static object, scaled to the placement radius.
func _update_object_ghost(hit: Vector3) -> void:
	if not ed._types.objects.has(ed._place_type):
		if _ghost: _ghost.visible = false
		return
	if _ghost == null or _ghost.get_meta("type") != ed._place_type:
		if _ghost: _ghost.queue_free()
		var node := ed._types.instantiate_object(ed._place_type)
		if node == null:
			return
		node.set_meta("type", ed._place_type)
		node.set_meta("base_scale", node.scale)  # the scene's own root scale, kept under ours
		ghostify(node)
		_ghost = node
		add_child(_ghost)
	var wy := ed._wd.sheet_floor_at(hit.x, hit.z, ed._wd.sheet_at(hit.x, hit.y, hit.z))
	_ghost.position = Vector3(hit.x, wy, hit.z)
	_ghost.scale    = (_ghost.get_meta("base_scale") as Vector3) * ed._types.object_scale(ed._place_type, ed._obj_radius)
	_ghost.visible  = true


# ── Undo ─────────────────────────────────────────────────────────────────────
# Static objects only (water has its own history in water_tool.gd).

func undo_feature() -> String:
	return "objects"


func undo_snapshot() -> Variant:
	if ed._wd == null: return null
	return ed._wd._static_objects.duplicate(true)


func undo_restore(snap: Variant) -> void:
	ed._wd._static_objects = (snap as Array).duplicate(true)
	ed._rebuild_objects()


# The collider radius.
func brush_radius() -> float:
	return ed._obj_radius
