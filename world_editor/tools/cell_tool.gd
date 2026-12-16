extends "res://world_editor/tools/place_tool.gd"

# Paint page: per-cell terrain textures (EditorWorldData.paint_cells, saved to
# <world>.cells.bin for the client only). The palette's first row erases back
# to the chunk's own texture; the rest is the world's texture palette — every
# image in EditorWorldData.TEXTURE_DIR, added on world load and whenever this
# page opens (EditorWorldData.sync_cell_palette), plus any texture picked from
# the asset browser under "Add texture".
# Reaches the editor through `ed`; see tools/place_tool.gd for the hooks.

const BRUSH_MIN := 0.25
const BRUSH_MAX := 10.0
const ICON_PX := 32

# Tool state.
var _radius := 1.0
var _paint_value := 1          # 0 = erase, k = palette entry k - 1
var _painting := false
var _stroke_before: Variant    # cells snapshot when the stroke started (undo)
var _ghost: MeshInstance3D     # brush disc under the cursor

# Panel widgets (null until build_page).
var _filter: LineEdit
var _list: ItemList            # rows carry their paint value as metadata
var _row_of: Dictionary = {}   # paint value -> row, for the current filter
var _sel_label: Label
var _tile_edit: LineEdit
var _remove_btn: Button
var _tile_btn: Button
var _radius_label: Label
var _radius_slider: HSlider
var _browser: EdAssetBrowser


# ── Palette ──────────────────────────────────────────────────────────────────

func _palette() -> Array:
	return ed._wd.cell_palette if ed._wd != null else []


# How many paint values there are: erase + every palette entry.
func _value_count() -> int:
	return _palette().size() + 1


func _value_name(v: int) -> String:
	if v == 0 or ed._wd == null or v > ed._wd.cell_palette.size():
		return "(erase)"
	return (ed._wd.cell_palette[v - 1]["path"] as String).get_file()


# Palette index of the entry that loads the same file as `path`, -1 if none.
func _palette_index_of(path: String) -> int:
	var want := EditorWorldData.resolve_texture_path(path)
	var pal := _palette()
	for k in range(pal.size()):
		if EditorWorldData.resolve_texture_path((pal[k] as Dictionary)["path"] as String) == want: return k
	return -1


# Puts every image of TEXTURE_DIR in the palette (new ones are appended, so
# painted cells keep their numbers).
func _sync() -> void:
	if ed._wd == null: return
	var added: int = ed._wd.sync_cell_palette()
	_refresh_list()
	if added > 0:
		ed._set_status("Added %d texture(s) from %s" % [added, EditorWorldData.TEXTURE_DIR.trim_prefix("res://")])


func _set_tile() -> void:
	if ed._wd == null or _paint_value == 0 or _tile_edit == null: return
	var tile := EdUi.parse_float(_tile_edit.text, NAN)
	if is_nan(tile): return
	ed._wd.set_cell_tile(_paint_value - 1, maxf(tile, 0.1))
	ed._undo.mark_dirty()
	_refresh_list()


func _remove_texture() -> void:
	if ed._wd == null or _paint_value == 0: return
	var gone := _value_name(_paint_value)
	ed._wd.remove_cell_texture(_paint_value - 1)
	ed._undo.history_for("cells").clear()   # old snapshots hold the old numbering
	ed._undo.mark_dirty()
	_refresh_list()
	ed._set_status("Removed %s — its cells show the chunk's own texture again" % gone)


# Adds a texture picked in the asset browser (or selects it when the palette
# already has it).
func _add_texture(path: String) -> void:
	if ed._wd == null or path.is_empty(): return
	var have := _palette_index_of(path)
	if have >= 0:
		_pick(have + 1)
		ed._set_status("%s is already in the palette" % path.get_file())
		return
	var tile := EdUi.parse_float(_tile_edit.text, EditorWorldData.DEFAULT_CELL_TILE) if _tile_edit != null \
		else EditorWorldData.DEFAULT_CELL_TILE
	if not ed._wd.add_cell_texture(path, maxf(tile, 0.1)):
		ed._set_status("Palette full (%d textures) — remove one first" % EditorWorldData.CELL_TEX_MAX)
		return
	ed._undo.mark_dirty()
	_refresh_list()
	_pick(_palette().size())
	ed._set_status("Added %s to the palette" % path.get_file())


# ── Stroke ───────────────────────────────────────────────────────────────────

func _end_stroke() -> void:
	if not _painting: return
	_painting = false
	if _stroke_before != null and _stroke_before != ed._undo.snapshot("cells"):
		ed._undo.history_for("cells").record(_stroke_before)
	_stroke_before = null


func _ensure_ghost() -> void:
	if _ghost != null: return
	var disc := CylinderMesh.new()
	disc.top_radius = 1.0; disc.bottom_radius = 1.0; disc.height = 0.05
	disc.surface_set_material(0, flat_mat(Color(0.2, 0.8, 1.0, 0.35), true, false))
	_ghost = MeshInstance3D.new()
	_ghost.mesh = disc
	add_child(_ghost)


# ── Panel page ───────────────────────────────────────────────────────────────

func page_description() -> String:
	return "Per-cell terrain textures (client only, saved to <world>.cells.bin)."


func build_page(vbox: VBoxContainer) -> void:
	var pal := EdUi.section(vbox, "Palette")
	_filter = EdUi.text_field(pal, "", "", Callable(), "Filter textures…",
		func(_t: String) -> void: _refresh_list())
	_filter.clear_button_enabled = true
	_list = EdUi.item_list(pal, 260.0)
	_list.fixed_icon_size = Vector2i(ICON_PX, ICON_PX)
	_list.item_selected.connect(func(row: int) -> void: _pick(_list.get_item_metadata(row) as int))
	EdUi.hint(pal, "[Scroll] in the 3D view cycles the texture. Every image in %s is listed automatically." %
		EditorWorldData.TEXTURE_DIR.trim_prefix("res://"))

	var sel := EdUi.section(vbox, "Selected texture")
	_sel_label = EdUi.label(sel, "")
	var tile_box := HBoxContainer.new()
	_tile_edit = EdUi.text_field(tile_box, "", str(EditorWorldData.DEFAULT_CELL_TILE),
		func(_t: String) -> void: _set_tile())
	_tile_edit.custom_minimum_size = Vector2(EdUi.FIELD_W, 0)
	_tile_edit.tooltip_text = "Tile — metres per texture repeat. [Enter] or Set applies it"
	_tile_btn = EdUi.button(tile_box, "Set", _set_tile, "Apply the tile size to the selected texture")
	_tile_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
	EdUi.row(sel, "Tile (m)", tile_box)
	_remove_btn = EdUi.button(sel, "Remove from palette", _remove_texture,
		"Drops a texture whose file is gone; one still in the textures folder comes back next time")

	var brush := EdUi.section(vbox, "Brush")
	_radius_slider = EdUi.slider_row(brush, BRUSH_MIN, BRUSH_MAX, 0.25, _radius, func(v: float) -> void:
		_radius = v
		_sync_radius_label())
	_radius_label = EdUi.slider_label(_radius_slider)
	_sync_radius_label()
	EdUi.hint(brush, "[LMB] paint cells (drag)   [Ctrl+Z] undo a stroke")

	var add := EdUi.section(vbox, "Add texture", true)
	_browser = EdUi.asset_browser(add, "textures", 200.0)
	_browser.asset_activated.connect(_add_texture)
	EdUi.button_row(add, [
		["Add to palette", func() -> void: _add_texture(_browser.get_selected_path()),
			"Adds the selected image (double-click does the same)"],
		["Rescan", _rescan, "Re-read the asset folders and the textures folder"],
	])
	EdUi.hint(add, "Any image under res://assets. Normal/roughness/AO maps are left out.")
	_refresh_list()


func _rescan() -> void:
	_browser.rescan()
	_sync()


func _sync_radius_label() -> void:
	if _radius_label: _radius_label.text = "%.2f m" % _radius


# Refills the palette list (filtered) and re-selects the current value.
func _refresh_list() -> void:
	if _list == null: return
	if ed._wd != null: _paint_value = clampi(_paint_value, 0, _value_count() - 1)
	_list.clear()
	_row_of = {}
	var query := _filter.text.strip_edges().to_lower() if _filter != null else ""
	_add_row(0, "(erase — chunk's own texture)", "", "Paints the chunk's own texture back")
	var pal := _palette()
	for k in range(pal.size()):
		var e := pal[k] as Dictionary
		var path := e["path"] as String
		if not query.is_empty() and not path.get_file().to_lower().contains(query): continue
		_add_row(k + 1, "[%d] %s  (%s m)" % [k + 1, path.get_file().get_basename(), EdUi.fmt(e["tile"] as float)],
			EditorWorldData.resolve_texture_path(path), path)
	_sync_selection()


func _add_row(value: int, text: String, icon_path: String, tooltip: String) -> void:
	var row := _list.add_item(text)
	_list.set_item_metadata(row, value)
	_list.set_item_tooltip(row, tooltip)
	_row_of[value] = row
	if not icon_path.is_empty():
		var tex := EdThumbnails.request(icon_path, _on_icon.bind(value))
		if tex != null: _list.set_item_icon(row, tex)


func _on_icon(_path: String, tex: Texture2D, value: int) -> void:
	if is_instance_valid(_list) and tex != null and _row_of.has(value):
		_list.set_item_icon(_row_of[value] as int, tex)


# Selects paint value `v` (list click, scroll).
func _pick(v: int) -> void:
	_paint_value = clampi(v, 0, _value_count() - 1)
	if _paint_value > 0 and _tile_edit != null:
		_tile_edit.text = str(_palette()[_paint_value - 1]["tile"])
	_sync_selection()
	ed._set_status("Paint: %s" % _value_name(_paint_value))


# List highlight + the "Selected texture" section for the current value.
func _sync_selection() -> void:
	if _list == null: return
	_list.deselect_all()
	if _row_of.has(_paint_value):
		_list.select(_row_of[_paint_value] as int)
		_list.ensure_current_is_visible()
	var is_tex := _paint_value > 0 and _paint_value < _value_count()
	_tile_edit.editable = is_tex
	_tile_btn.disabled = not is_tex
	_remove_btn.disabled = not is_tex
	if is_tex:
		var e := _palette()[_paint_value - 1] as Dictionary
		_sel_label.text = "[%d] %s\n%s" % [_paint_value, (e["path"] as String).get_file(), e["path"]]
	else:
		_sel_label.text = "Erase: painted cells go back to the chunk's own texture."


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	_refresh_list()   # load_cells already synced the palette


func on_world_changed() -> void:
	_refresh_list()


# The page opened: pick up images added to TEXTURE_DIR since last time.
func on_page_shown() -> void:
	_sync()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	if pressed:
		if _paint_value > 0 and ed._wd.cell_palette.is_empty(): return
		_stroke_before = ed._undo.snapshot("cells")
		_painting = true
	else:
		_end_stroke()


func on_scroll(dir: int) -> void:
	if ed._wd == null: return
	var n := _value_count()
	_pick((_paint_value - dir + n) % n)


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	_ensure_ghost()
	_ghost.visible  = true
	_ghost.position = hit + Vector3(0, 0.05, 0)
	_ghost.scale    = Vector3(_radius, 1.0, _radius)
	if _painting:
		ed._wd.paint_cells(hit.x, hit.z, _radius, _paint_value)


func is_dragging() -> bool:
	return _painting


func deactivate() -> void:
	_end_stroke()
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	var under := _value_name(ed._wd.get_cell(_ghost.position.x, _ghost.position.z)) if ed._wd != null and _ghost != null else "?"
	return "[LMB] paint  [Scroll] texture  [9] paint page  — paint: %s  |  under cursor: %s  |  brush %.2f m" % [_value_name(_paint_value), under, _radius]


func undo_feature() -> String:
	return "cells"
