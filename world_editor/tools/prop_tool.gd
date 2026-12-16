extends "res://world_editor/tools/place_tool.gd"

# Props page: prop scatter / single placement and the prop type list.
# Reaches the editor (world, camera, shared type tables, status line, undo
# history) through `ed`; see tools/place_tool.gd for the hooks main.gd calls.

var _ghost: Node3D  # this tool's own placement preview

# The selected prop's path. It survives world loads and only joins the world's
# _prop_types (ensure_prop_type) when a prop is actually placed with it.
var _prop_paint_path:   String  = ""
const MIN_PROP_SCALE := 0.01  # a 0 scale makes a node's transform non-invertible ("det == 0" errors)
const BRUSH_MIN := 0.5        # scatter / erase brush radius range ([Scroll] ±0.5)
const BRUSH_MAX := 30.0
var _prop_scale_min:    float   = 0.8
var _prop_scale_max:    float   = 1.4
var _prop_density:      float   = 1.0     # props per scatter dab = max(1, int(radius * 0.6 * density))
var _prop_place_rot_deg: float  = 0.0  # Alt+LMB single placement: exact rotation/scale (not randomized like scatter)
var _prop_place_scale:   float  = 1.0
var _prop_place_y_offset: float = 0.0  # height above the raycast hit — lets a prop sit above terrain (e.g. a torch mounted on a wall)
var _props_aoi:             AoiSet  # prop nodes exist only near the camera
var _prop_last_scatter_pos: Vector3    = Vector3(INF, 0.0, INF)

# Page widgets (built in build_page; null before).
var _browser:        EdAssetBrowser  # every placeable asset + the world's own types
var _used_list:      ItemList        # this world's prop types, with instance counts
var _used_paths:     PackedStringArray  # _used_list row -> path
var _selected_label: Label
var _brush_field:    LineEdit
var _density_info:   Label
var _rot_field:      LineEdit
var _pscale_field:   LineEdit
var _yoff_field:     LineEdit
var _total_label:    Label
var _shown_instances := -1  # instance count the "used" list was last filled for


# Previews the currently selected prop at its Alt+LMB single-placement
# rotation/scale (see _place_single_prop) — scatter placement still randomizes
# per-instance, but this gives a stable reference to line up e.g. a torch.
func _update_prop_ghost(hit: Vector3) -> void:
	if ed._wd == null or _prop_paint_path.is_empty():
		if _ghost: _ghost.visible = false
		return
	var path := _prop_paint_path
	if _ghost == null or _ghost.get_meta("type", null) != ed.MODE_PROP or _ghost.get_meta("prop_path", "") != path:
		if _ghost: _ghost.queue_free()
		var node := EdFiles.instantiate_model(path)
		if node == null:
			_ghost = null
			return
		node.set_meta("type", ed.MODE_PROP)
		node.set_meta("prop_path", path)
		ghostify(node)
		_ghost = node
		add_child(_ghost)
	_ghost.position   = Vector3(hit.x, hit.y + _prop_place_y_offset, hit.z)
	_ghost.scale      = Vector3.ONE * maxf(_prop_place_scale, MIN_PROP_SCALE)
	_ghost.rotation.y = deg_to_rad(_prop_place_rot_deg)
	_ghost.visible    = true


func _scatter_props(center: Vector3) -> void:
	if ed._wd == null or _prop_paint_path.is_empty(): return
	var type_idx := ed._wd.ensure_prop_type(_prop_paint_path)
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var count := _scatter_count()
	for _i in range(count):
		var angle := rng.randf() * TAU
		var dist  := sqrt(rng.randf()) * ed._obj_radius
		var px    := center.x + cos(angle) * dist
		var pz    := center.z + sin(angle) * dist
		var py    := ed._wd._get_height_at(px, pz)
		var rot_y := rng.randf() * TAU
		var gsc   := rng.randf_range(_prop_scale_min, _prop_scale_max)
		var sx    := gsc * rng.randf_range(0.75, 1.25)
		var sy    := gsc * rng.randf_range(0.75, 1.25)
		var sz    := gsc * rng.randf_range(0.75, 1.25)
		ed._wd.add_prop_instance(type_idx, px, py, pz, rot_y, sx, sy, sz)
		_props_aoi.add_item(ed._wd._prop_instances.size() - 1)
	ed._set_status("Scattered %d props  (total: %d)" % [count, ed._wd._prop_instances.size()])


# Places exactly one instance at `hit` using the exact rotation/scale set in
# the Props panel, instead of _scatter_props' randomized brush — for props
# that need a deliberate placement (e.g. a torch mounted on a wall).
func _place_single_prop(hit: Vector3) -> void:
	if ed._wd == null or _prop_paint_path.is_empty(): return
	var path := _prop_paint_path
	var type_idx := ed._wd.ensure_prop_type(path)
	var rot_y := deg_to_rad(_prop_place_rot_deg)
	var s := _prop_place_scale
	var pos := Vector3(hit.x, hit.y + _prop_place_y_offset, hit.z)
	ed._wd.add_prop_instance(type_idx, pos.x, pos.y, pos.z, rot_y, s, s, s)
	_props_aoi.add_item(ed._wd._prop_instances.size() - 1)
	ed._set_status("Placed %s at (%.1f, %.1f, %.1f) rot=%.0f° scale=%.2f  (total: %d)" %
		[path.get_file(), pos.x, pos.y, pos.z, _prop_place_rot_deg, s, ed._wd._prop_instances.size()])


func _rebuild_props() -> void:
	if _props_aoi != null: _props_aoi.invalidate()


func _build_prop(pd: Dictionary, _i: int, holder: Node3D) -> void:
	var tidx := pd["type_idx"] as int
	if tidx < 0 or tidx >= ed._wd._prop_types.size(): return
	var path := ed._wd._prop_types[tidx] as String
	var inst := EdFiles.instantiate_model(path)
	if inst == null: return
	inst.position   = Vector3(pd["x"] as float, pd["y"] as float, pd["z"] as float)
	inst.rotation.y = pd["rot_y"] as float
	# Clamped: a prop saved with a 0 scale (e.g. placed mid-typing before the
	# scale fields rejected 0) would otherwise error every frame.
	inst.scale      = Vector3(maxf(pd["sx"] as float, MIN_PROP_SCALE), maxf(pd["sy"] as float, MIN_PROP_SCALE),
		maxf(pd["sz"] as float, MIN_PROP_SCALE))
	disable_collision(inst)
	holder.add_child(inst)


# Props per scatter dab at the current brush radius and density.
func _scatter_count() -> int:
	return maxi(1, int(ed._obj_radius * 0.6 * _prop_density))


# The world's prop types that are not in the asset catalog (e.g. a model
# outside res://assets) are still offered in the browser so they can be picked.
func _refresh_prop_list() -> void:
	if ed._wd != null and _prop_paint_path.is_empty() and not ed._wd._prop_types.is_empty():
		_prop_paint_path = ed._wd._prop_types[0] as String
	if _browser == null: return
	var extra := PackedStringArray()
	if ed._wd != null:
		for pt in ed._wd._prop_types: extra.append(pt as String)
	_browser.set_extra_paths(extra)
	_browser.select_path(_prop_paint_path)
	_refresh_used_list()


# Picks the prop to paint with. The world's prop types only gain it once a
# prop is placed, so browsing never adds unused types to the world file.
func _pick_prop(path: String) -> void:
	if path.is_empty(): return
	_prop_paint_path = path
	_refresh_used_list()
	if _browser != null and _browser.get_selected_path() != path: _browser.select_path(path)
	ed._set_status("Prop: %s" % path.get_file())


# "This world" list: each prop type the world uses, with how many instances.
func _refresh_used_list() -> void:
	if _used_list == null: return
	_used_list.clear()
	_used_paths = PackedStringArray()
	if ed._wd != null:
		var counts := {}
		for inst in ed._wd._prop_instances:
			var t := (inst as Dictionary)["type_idx"] as int
			counts[t] = (counts.get(t, 0) as int) + 1
		for i in range(ed._wd._prop_types.size()):
			var path := ed._wd._prop_types[i] as String
			var missing := not ResourceLoader.exists(path)
			var row := _used_list.add_item("%s%s   ×%d" % [EdAssetCatalog.display_name(path), "  (missing)" if missing else "", counts.get(i, 0)])
			_used_list.set_item_tooltip(row, path)
			if missing: _used_list.set_item_custom_fg_color(row, Color(1.0, 0.45, 0.4))
			_used_paths.append(path)
			if path == _prop_paint_path: _used_list.select(row)
		_shown_instances = ed._wd._prop_instances.size()
	_sync_labels()


func _remove_selected_prop_type() -> void:
	if ed._wd == null: return
	var idx := ed._wd._prop_types.find(_prop_paint_path)
	if idx < 0:
		ed._set_status("Pick a prop type of this world to remove")
		return
	var removed := 0
	ed._wd._prop_types.remove_at(idx)
	for i in range(ed._wd._prop_instances.size() - 1, -1, -1):
		var inst := ed._wd._prop_instances[i] as Dictionary
		if inst["type_idx"] == idx:
			ed._wd._prop_instances.remove_at(i)
			removed += 1
		elif (inst["type_idx"] as int) > idx:
			inst["type_idx"] = (inst["type_idx"] as int) - 1  # later types shifted down one slot
	_prop_paint_path = ""
	_refresh_prop_list()
	_rebuild_props()
	ed._set_status("Prop type removed (%d instance%s erased) — Ctrl+Z restores" % [removed, "" if removed == 1 else "s"])


# A world saved before assets moved into per-asset folders names props by
# their old paths (e.g. res://assets/props/TorchSconce.tscn): find each
# missing one in the catalog by file name and rewrite the world's type list,
# so the editor, the saved file and the game all use the real path again.
func _resolve_stale_prop_types() -> void:
	if ed._wd == null: return
	var fixed := PackedStringArray()
	for i in range(ed._wd._prop_types.size()):
		var path := ed._wd._prop_types[i] as String
		if ResourceLoader.exists(path): continue
		var found := EdAssetCatalog.resolve(path, "placeable")
		if found.is_empty() or found == path: continue
		ed._wd._prop_types[i] = found
		fixed.append("%s -> %s" % [path, found])
	if fixed.is_empty(): return
	for f in fixed: print("[props] moved prop type re-pointed: ", f)
	# Not an edit: opening the world doesn't make it unsaved. The fixed paths
	# are in the world's type list, so the next save writes them.
	ed._set_status("Re-pointed %d moved prop type(s) to their new paths — saved with the next save" % fixed.size())


# ── Props page ───────────────────────────────────────────────────────────────

func page_description() -> String:
	return "Scatter (LMB) or place one (Alt+LMB) prop or nature model."


func build_page(vbox: VBoxContainer) -> void:
	var pick := EdUi.section(vbox, "Prop")
	_selected_label = EdUi.label(pick)
	_browser = EdUi.asset_browser(pick, "placeable", 240.0)
	_browser.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_browser.asset_selected.connect(_pick_prop)
	EdUi.button_row(pick, [
		["Rescan assets", _rescan_assets, "Re-read res://assets/props and res://assets/nature"],
	])
	EdUi.hint(pick, "Click a model to paint with it; it joins this world's prop list on first use.")

	var used := EdUi.section(vbox, "Used by this world")
	_used_list = EdUi.item_list(used, 120.0)
	_used_list.item_selected.connect(func(i: int) -> void: _pick_prop(_used_paths[i]))
	EdUi.button_row(used, [
		["Remove type", _remove_selected_prop_type, "Remove the selected type from this world and erase all its instances (undoable)"],
	])
	_total_label = EdUi.hint(used, "")

	var scatter := EdUi.section(vbox, "Scatter brush  (LMB drag)")
	_brush_field = EdUi.float_field(scatter, "Radius", ed._obj_radius,
		_set_brush_radius,
		BRUSH_MIN, BRUSH_MAX, "Scatter / erase radius. [Scroll] changes it by 0.5.")
	EdUi.float_fields_row(scatter, "Scale", [
		[_prop_scale_min, func(v: float) -> void: _prop_scale_min = v, MIN_PROP_SCALE, 100.0, "Smallest random scale"],
		[_prop_scale_max, func(v: float) -> void: _prop_scale_max = v, MIN_PROP_SCALE, 100.0, "Largest random scale"],
	])
	EdUi.float_field(scatter, "Density", _prop_density,
		_set_density,
		0.05, 20.0, "Multiplier on props per dab (1 = default)")
	_density_info = EdUi.hint(scatter, "")
	EdUi.hint(scatter, "Each dab drops props at random positions, rotations and scales (each axis ±25%). A new dab starts every 0.6 × radius of drag.")

	var single := EdUi.section(vbox, "Single placement  (Alt+LMB)")
	_rot_field = EdUi.float_field(single, "Rotation °", _prop_place_rot_deg,
		func(v: float) -> void: _prop_place_rot_deg = v)
	_pscale_field = EdUi.float_field(single, "Scale", _prop_place_scale,
		func(v: float) -> void: _prop_place_scale = v, MIN_PROP_SCALE, 1000.0)
	_yoff_field = EdUi.float_field(single, "Y offset", _prop_place_y_offset,
		func(v: float) -> void: _prop_place_y_offset = v, -INF, INF, "Height above the point under the cursor. [Alt+Scroll] changes it by 0.1.")
	EdUi.button_row(single, [
		["Reset", _reset_single, "Rotation 0, scale 1, Y offset 0"],
	])
	EdUi.hint(single, "The green ghost shows exactly what Alt+LMB places.")

	var keys := EdUi.section(vbox, "Keys")
	EdUi.hint(keys, "[LMB] drag  scatter (random rotation / scale)\n[Alt+LMB]  place one (exact rotation / scale / Y)\n[Scroll]  brush radius ±0.5\n[Alt+Scroll]  Y offset ±0.1\n[Delete] hold  erase props within the radius\n[Ctrl+Z] / [Ctrl+Y]  undo / redo props")
	_refresh_prop_list()  # asset models are listed from startup, before any world is open


func _rescan_assets() -> void:
	_browser.rescan()
	_refresh_prop_list()


func _reset_single() -> void:
	_prop_place_rot_deg = 0.0
	_prop_place_scale = 1.0
	_prop_place_y_offset = 0.0
	_sync_fields(true)


func _set_brush_radius(v: float) -> void:
	ed._obj_radius = v
	_sync_labels()


func _set_density(v: float) -> void:
	_prop_density = v
	_sync_labels()


func on_page_shown() -> void:
	_refresh_prop_list()
	_sync_fields(true)


# Keeps the fields in step with scroll / Alt+Scroll and the list counts with
# scatter / erase while the page is visible.
func sync_page() -> void:
	if _browser == null: return
	_sync_fields(false)
	if ed._wd != null and ed._wd._prop_instances.size() != _shown_instances:
		_refresh_used_list()


func _sync_fields(force: bool) -> void:
	if _brush_field == null: return
	if force:
		for f in [_brush_field, _rot_field, _pscale_field, _yoff_field]: (f as LineEdit).release_focus()
	EdUi.set_value(_brush_field, ed._obj_radius)
	EdUi.set_value(_rot_field, _prop_place_rot_deg)
	EdUi.set_value(_pscale_field, _prop_place_scale)
	EdUi.set_value(_yoff_field, _prop_place_y_offset)
	_sync_labels()


func _sync_labels() -> void:
	if _density_info == null: return
	_density_info.text = "%d prop%s per dab at radius %s" % [_scatter_count(), "" if _scatter_count() == 1 else "s", EdUi.fmt(ed._obj_radius)]
	_selected_label.text = ("Painting: " + EdAssetCatalog.display_name(_prop_paint_path)) if not _prop_paint_path.is_empty() else "Pick a prop below."
	_selected_label.tooltip_text = _prop_paint_path
	if ed._wd == null:
		_total_label.text = "No world open."
	else:
		_total_label.text = "%d prop%s placed, %d type%s." % [ed._wd._prop_instances.size(), "" if ed._wd._prop_instances.size() == 1 else "s",
			ed._wd._prop_types.size(), "" if ed._wd._prop_types.size() == 1 else "s"]


# ── place_tool hooks ─────────────────────────────────────────────────────────

func _ready() -> void:
	_props_aoi = make_aoi(self,
		func(): return ed._wd._prop_instances if ed != null and ed._wd != null else [],
		point_footprint, _build_prop)


func on_world_loaded() -> void:
	_resolve_stale_prop_types()
	EdFiles.clear_models()  # pick up files replaced since the last load
	_rebuild_props()
	_refresh_prop_list()


func on_world_changed() -> void:
	on_world_loaded()


func on_lmb(pressed: bool, event: InputEventMouseButton) -> void:
	if pressed:
		if event.alt_pressed:
			_place_single_prop(ed._cam.cursor_hit())
	else:
		_prop_last_scatter_pos = Vector3(INF, 0.0, INF)


func on_scroll(dir: int) -> void:
	if Input.is_key_pressed(KEY_ALT):
		_prop_place_y_offset += 0.10 * dir
		ed._set_status("Prop Y offset: %+.2f" % _prop_place_y_offset)
	else:
		ed._obj_radius = clampf(ed._obj_radius + 0.5 * dir, BRUSH_MIN, BRUSH_MAX)
		ed._set_status("Prop brush: %.1f" % ed._obj_radius)


# Held LMB scatters along the drag.
func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	_update_prop_ghost(hit)
	if ed._rmb or ed._any_dialog_open(): return
	if ed._lmb and not Input.is_key_pressed(KEY_ALT):
		var dx := hit.x - _prop_last_scatter_pos.x
		var dz := hit.z - _prop_last_scatter_pos.z
		if dx * dx + dz * dz >= (ed._obj_radius * 0.6) * (ed._obj_radius * 0.6):
			_scatter_props(hit)
			_prop_last_scatter_pos = hit


# Held Delete erases within the brush radius (a key: works wherever the cursor is).
func held_keys(_delta: float, hit: Vector3) -> void:
	if ed._rmb or ed._any_dialog_open(): return
	if Input.is_key_pressed(KEY_DELETE) and not ed._typing():
		var n := ed._wd.remove_props_in_radius(hit.x, hit.z, ed._obj_radius)
		if n > 0:
			_rebuild_props()  # indices shifted — the set rebuilds what's in range


func deactivate() -> void:
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	var pname := ""
	if not _prop_paint_path.is_empty():
		pname = _prop_paint_path.get_file()
	return "[LMB] scatter  [Alt+LMB] place one (rot=%.0f° scale=%.2f y=%+.2f)  [Alt+Scroll] Y offset  [Del] erase radius  — prop: %s  total: %d" % \
		[_prop_place_rot_deg, _prop_place_scale, _prop_place_y_offset, pname, (ed._wd._prop_instances.size() if ed._wd != null else 0)]


# ── Undo ─────────────────────────────────────────────────────────────────────

func undo_feature() -> String:
	return "props"


func undo_snapshot() -> Variant:
	if ed._wd == null: return null
	return { "types": ed._wd._prop_types.duplicate(), "instances": ed._wd._prop_instances.duplicate(true) }


func undo_restore(snap: Variant) -> void:
	var s := snap as Dictionary
	ed._wd._prop_types = (s["types"] as Array).duplicate()
	ed._wd._prop_instances = (s["instances"] as Array).duplicate(true)
	_rebuild_props()
	_refresh_prop_list()


# The scatter / Delete-erase radius.
func brush_radius() -> float:
	return ed._obj_radius
