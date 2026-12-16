extends "res://world_editor/tools/place_tool.gd"

# Biomes page: define biomes and paint them onto chunks. A biome is visual
# only — a name and a weighted prop scatter list (the client scatters the
# props on every chunk painted with it); the server never reads them.
# Definitions are shared by every world through res://world_editor/biomes.json
# (written on each edit) and are also saved into world.bin.
#
# The selected biome IS the paint biome: clicking a row, [Scroll] in the 3D
# view and the "Selected biome" section all work on the same one.
#
# Undo ("biomes"): chunk painting AND definition edits (add / duplicate /
# delete / rename / prop list / weights) are one snapshot, so every page
# action is confirm-free and Ctrl+Z takes it back.
#
# Reaches the editor (world, camera, status line, undo) through `ed`; see
# tools/place_tool.gd for the hooks main.gd calls.

const BIOMES_JSON := "res://world_editor/biomes.json"
const BRUSH_SPANS: Array[int] = [1, 3, 5]   # chunks per side of the paint brush
const MISSING_COLOR := Color(1.0, 0.45, 0.4)

var _paint_id := 0          # selected biome = the one LMB paints
var _hover_id := -1         # biome of the chunk under the cursor (-1 = none)
var _brush_span := 1        # 1 = a single chunk (the original behaviour)
var _drag_paint := false    # keep painting while LMB is held and moved
var _painting := false      # LMB held in the 3D view with drag painting on
var _last_paint_key := Vector2i(1 << 30, 1 << 30)  # chunk last painted by a drag

var _ghost: Node3D          # chunk footprint preview, tinted with the paint biome
var _swatches: Dictionary = {}  # biome id -> ImageTexture

# ── Page widgets ──
var _summary: Label         # "Painting: X  ·  Hover: Y"
var _list: ItemList         # biome rows, in _biomes order
var _list_empty: Label
var _dup_btn: Button
var _del_btn: Button
var _sel_box: VBoxContainer # "Selected biome" body (hidden when nothing is selected)
var _sel_none: Label
var _sel_swatch: TextureRect
var _sel_title: Label
var _name_edit: LineEdit
var _sel_info: Label
var _props_rows: VBoxContainer
var _props_empty: Label
var _relink_btn: Button
var _share_labels: Array[Label] = []   # one per prop row, "% of scatter"
var _browser: EdAssetBrowser
var _add_weight: LineEdit
var _add_weight_v := 1.0
var _add_btn: Button
var _brush_buttons: Dictionary = {}
var _counts: Dictionary = {}  # biome id -> chunks painted with it (refreshed with the list)


# ── Data helpers ─────────────────────────────────────────────────────────────

func _biomes() -> Array:
	return ed._wd._biomes if ed._wd != null else []


func _index_of(id_: int) -> int:
	var bs := _biomes()
	for i in range(bs.size()):
		if ((bs[i] as Dictionary).get("id", -1) as int) == id_: return i
	return -1


# The selected (paint) biome's definition, or {} when there is none.
func _selected() -> Dictionary:
	var i := _index_of(_paint_id)
	return _biomes()[i] as Dictionary if i >= 0 else {}


func _selected_props() -> Array:
	var bd := _selected()
	if bd.is_empty(): return []
	if not bd.has("props"): bd["props"] = []
	return bd["props"] as Array


func _biome_label(id_: int) -> String:
	if id_ < 0 or ed._wd == null: return "—"
	return ed._wd.get_biome_name(id_)


# Keeps the paint biome pointing at an existing biome (first one otherwise).
func _ensure_paint_valid() -> void:
	var bs := _biomes()
	if bs.is_empty() or _index_of(_paint_id) >= 0: return
	_paint_id = (bs[0] as Dictionary).get("id", 0) as int


func _unique_name(base: String) -> String:
	var taken := {}
	for b in _biomes(): taken[(b as Dictionary).get("name", "") as String] = true
	if not taken.has(base): return base
	var n := 2
	while taken.has("%s %d" % [base, n]): n += 1
	return "%s %d" % [base, n]


# Stable per-id colour: list swatch, selected header, paint preview.
static func biome_color(id_: int) -> Color:
	return Color.from_hsv(fmod(0.08 + id_ * 0.381966, 1.0), 0.6, 0.9)


func _swatch(id_: int) -> Texture2D:
	if _swatches.has(id_): return _swatches[id_] as Texture2D
	var img := Image.create(14, 14, false, Image.FORMAT_RGBA8)
	img.fill(biome_color(id_).darkened(0.45))
	img.fill_rect(Rect2i(1, 1, 12, 12), biome_color(id_))
	var tex := ImageTexture.create_from_image(img)
	_swatches[id_] = tex
	return tex


func _count_chunks() -> void:
	_counts = {}
	if ed._wd == null: return
	for c in ed._wd._chunks:
		var id_ := (c as Dictionary).get("biome", 0) as int
		_counts[id_] = (_counts.get(id_, 0) as int) + 1


# ── biomes.json ──────────────────────────────────────────────────────────────

func _save_biomes() -> void:
	if ed._wd == null: return
	if not EdFiles.write_text(BIOMES_JSON, JSON.stringify(ed._wd._biomes, "\t")):
		ed._set_status("ERROR: cannot write biomes.json")


# Replaces the world's biome definitions with biomes.json (when it has any),
# normalised: int ids, {path, weight} props, legacy fields dropped.
func _load_biomes() -> void:
	if ed._wd == null: return
	var parsed: Variant = EdFiles.read_json(BIOMES_JSON)
	if not (parsed is Array) or (parsed as Array).is_empty(): return
	var out: Array = []
	for b in parsed as Array:
		if not (b is Dictionary): continue
		var bd := b as Dictionary
		var props_: Array = []
		for p in bd.get("props", []) as Array:
			if p is Dictionary:
				props_.append({ "path": str((p as Dictionary).get("path", "")),
					"weight": float((p as Dictionary).get("weight", 1.0)) })
			else:
				props_.append({ "path": str(p), "weight": 1.0 })
		out.append({ "id": int(bd.get("id", 0)), "name": str(bd.get("name", "?")), "props": props_ })
	if not out.is_empty(): ed._wd._biomes = out


# A definition changed: persist it and refresh what shows it.
func _defs_changed(rebuild_props: bool = true) -> void:
	_save_biomes()
	_refresh_list()
	_refresh_selected(rebuild_props)


# ── Page ─────────────────────────────────────────────────────────────────────

func page_description() -> String:
	return "Pick a biome, give it scatter props, paint it onto chunks."


func build_page(vbox: VBoxContainer) -> void:
	_summary = EdUi.label(vbox)

	# ── Biome list ──
	var lst := EdUi.section(vbox, "Biomes")
	_list = EdUi.item_list(lst, 150)
	_list.fixed_icon_size = Vector2i(14, 14)
	_list.item_selected.connect(_on_row_selected)
	_list_empty = EdUi.hint(lst, "No biomes yet. Press \"New\" to add one.")
	var btns := EdUi.button_row(lst, [
		["New", _on_new, "Add a biome and select it"],
		["Duplicate", _on_duplicate, "Copy the selected biome, props included"],
		["Delete", _on_delete_biome, "Delete the selected biome (Ctrl+Z restores it). Chunks painted with it keep its id."],
	])
	_dup_btn = btns[1]
	_del_btn = btns[2]
	EdUi.hint(lst, "The selected biome is the one LMB paints. [Scroll] in the 3D view cycles it.")

	# ── Selected biome ──
	var sel := EdUi.section(vbox, "Selected biome")
	_sel_none = EdUi.hint(sel, "No biome selected.")
	_sel_box = VBoxContainer.new()
	sel.add_child(_sel_box)
	var head := HBoxContainer.new()
	_sel_box.add_child(head)
	_sel_swatch = TextureRect.new()
	_sel_swatch.custom_minimum_size = Vector2(18, 18)
	_sel_swatch.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sel_swatch.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	head.add_child(_sel_swatch)
	_sel_title = EdUi.header(head, "")
	_name_edit = EdUi.text_field(_sel_box, "Name", "", _on_name_submitted, "biome name", _on_name_changed)
	_sel_info = EdUi.hint(_sel_box, "")

	# ── Scatter props ──
	var props := EdUi.section(_sel_box, "Scatter props")
	_props_empty = EdUi.hint(props, "No props: chunks of this biome stay bare. Pick an asset below and press Add.")
	_props_rows = VBoxContainer.new()
	_props_rows.add_theme_constant_override("separation", 3)
	props.add_child(_props_rows)
	_relink_btn = EdUi.button(props, "Relink missing props", _on_relink_all,
		"Find moved assets by file name in res://assets and update their paths")
	EdUi.hint(props, "Weight = relative chance against this biome's other props.")

	EdUi.header(props, "Add prop")
	_browser = EdUi.asset_browser(props, "placeable", 200)
	_browser.asset_selected.connect(func(_p: String) -> void: _sync_add_button())
	_browser.asset_activated.connect(func(p: String) -> void: _add_prop(p))
	var add_row := HBoxContainer.new()
	props.add_child(add_row)
	var wl := Label.new()
	wl.text = "Weight"
	add_row.add_child(wl)
	_add_weight = EdUi.float_field(add_row, "", _add_weight_v,
		func(v: float) -> void: _add_weight_v = v, 0.0, 1000.0, "Weight of the prop to add")
	_add_weight.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_add_weight.custom_minimum_size = Vector2(54, 0)
	_add_btn = EdUi.button(add_row, "Add to biome", func() -> void: _add_prop(_browser.get_selected_path()),
		"Add the asset selected above (or double-click it)")

	# ── Brush ──
	var brush := EdUi.section(vbox, "Brush")
	var names: Array = []
	for s in BRUSH_SPANS: names.append("%d×%d" % [s, s])
	EdUi.hint(brush, "Size, in chunks per side:")
	_brush_buttons = EdUi.toggle_row(brush, names, "%d×%d" % [_brush_span, _brush_span], _on_brush_picked)
	EdUi.check(brush, "Paint while dragging", _drag_paint, func(on: bool) -> void: _drag_paint = on,
		"Hold LMB and move to keep painting (one undo step per stroke)")
	EdUi.hint(brush, "[LMB] paint chunk   [Scroll] cycle paint biome   [5]/[B] this page")

	_refresh_all()


func on_page_shown() -> void:
	_refresh_all()


func _refresh_all() -> void:
	_ensure_paint_valid()
	_refresh_list()
	_refresh_selected(true)
	_refresh_summary()


func _refresh_summary() -> void:
	if _summary == null: return
	_summary.text = "Painting: %s   ·   Hover: %s" % [_biome_label(_paint_id), _biome_label(_hover_id)]


func _refresh_list() -> void:
	if _list == null: return
	_count_chunks()
	_list.clear()
	var bs := _biomes()
	for b in bs:
		var bd := b as Dictionary
		var id_ := bd.get("id", 0) as int
		var n := _counts.get(id_, 0) as int
		var i := _list.add_item("%s   (%d chunk%s)" % [bd.get("name", "?"), n, "" if n == 1 else "s"], _swatch(id_))
		_list.set_item_tooltip(i, "id %d · %d scatter prop(s) · painted on %d chunk(s)" % [id_, (bd.get("props", []) as Array).size(), n])
	var sel := _index_of(_paint_id)
	if sel >= 0:
		_list.select(sel)
		_list.ensure_current_is_visible()
	_list.visible = not bs.is_empty()
	_list_empty.visible = bs.is_empty()
	_dup_btn.disabled = sel < 0
	_del_btn.disabled = sel < 0 or bs.size() <= 1
	_del_btn.tooltip_text = "The last biome can't be deleted" if bs.size() <= 1 \
		else "Delete the selected biome (Ctrl+Z restores it). Chunks painted with it keep its id."


func _refresh_selected(rebuild_props: bool) -> void:
	if _sel_box == null: return
	var bd := _selected()
	_sel_box.visible = not bd.is_empty()
	_sel_none.visible = bd.is_empty()
	if bd.is_empty(): return
	var id_ := bd.get("id", 0) as int
	_sel_swatch.texture = _swatch(id_)
	_sel_title.text = bd.get("name", "?") as String
	EdUi.set_text(_name_edit, bd.get("name", "") as String)
	var n := _counts.get(id_, 0) as int
	_sel_info.text = "id %d  ·  painted on %d chunk%s" % [id_, n, "" if n == 1 else "s"]
	if rebuild_props: _rebuild_prop_rows()
	_sync_add_button()


func _sync_add_button() -> void:
	if _add_btn == null: return
	var p := _browser.get_selected_path()
	_add_btn.disabled = p.is_empty() or _selected().is_empty()
	_add_btn.text = "Add to biome" if p.is_empty() else "Add %s" % EdAssetCatalog.display_name(p)


# One row per scatter prop: thumbnail, name, weight field, share, remove.
func _rebuild_prop_rows() -> void:
	for c in _props_rows.get_children():
		_props_rows.remove_child(c)
		c.queue_free()
	_share_labels.clear()
	var props_ := _selected_props()
	var any_missing := false
	for i in range(props_.size()):
		var pd := props_[i] as Dictionary
		var path := pd.get("path", "") as String
		var missing := not ResourceLoader.exists(path)
		any_missing = any_missing or missing
		var r := HBoxContainer.new()
		_props_rows.add_child(r)
		if EdThumbnails.enabled():
			var thumb := TextureRect.new()
			thumb.custom_minimum_size = Vector2(28, 28)
			thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			r.add_child(thumb)
			if not missing:
				thumb.texture = EdThumbnails.request(path, func(_p: String, tex: Texture2D) -> void:
					if is_instance_valid(thumb): thumb.texture = tex)
		var name_l := Label.new()
		name_l.text = EdAssetCatalog.display_name(path) + ("  (missing)" if missing else "")
		name_l.tooltip_text = path
		name_l.mouse_filter = Control.MOUSE_FILTER_PASS
		name_l.clip_text = true
		name_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_l.custom_minimum_size = Vector2(40, 0)
		if missing: name_l.add_theme_color_override("font_color", MISSING_COLOR)
		r.add_child(name_l)
		var w := EdUi.float_field(r, "", pd.get("weight", 1.0) as float,
			func(v: float) -> void: _set_prop_weight(i, v), 0.0, 1000.0, "Weight")
		w.size_flags_horizontal = Control.SIZE_SHRINK_END
		w.custom_minimum_size = Vector2(54, 0)
		var share := Label.new()
		share.theme_type_variation = "EdHint"
		share.custom_minimum_size = Vector2(38, 0)
		share.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		share.tooltip_text = "Share of this biome's scatter"
		r.add_child(share)
		_share_labels.append(share)
		var del := EdUi.button(r, "×", func() -> void: _remove_prop(i), "Remove this prop (Ctrl+Z restores it)")
		del.size_flags_horizontal = Control.SIZE_SHRINK_END
	_props_empty.visible = props_.is_empty()
	_relink_btn.visible = any_missing
	_refresh_shares()


func _refresh_shares() -> void:
	var props_ := _selected_props()
	var total := 0.0
	for p in props_: total += maxf((p as Dictionary).get("weight", 1.0) as float, 0.0)
	for i in range(mini(props_.size(), _share_labels.size())):
		var w := maxf((props_[i] as Dictionary).get("weight", 1.0) as float, 0.0)
		_share_labels[i].text = "%d%%" % roundi(100.0 * w / total) if total > 0.0 else "—"


# ── Page actions (all undoable through the "biomes" snapshot) ────────────────

func _select_id(id_: int) -> void:
	_paint_id = id_
	_refresh_list()
	_refresh_selected(true)
	_refresh_summary()
	ed._set_status("Paint biome: %s" % _biome_label(_paint_id))


func _on_row_selected(idx: int) -> void:
	var bs := _biomes()
	if idx < 0 or idx >= bs.size(): return
	_select_id((bs[idx] as Dictionary).get("id", 0) as int)


func _on_new() -> void:
	if ed._wd == null: return
	var id_ := ed._wd.add_biome(_unique_name("new biome"), [])
	_save_biomes()
	_select_id(id_)
	_name_edit.grab_focus()
	_name_edit.select_all()
	ed._set_status("Biome added: %s — type a name, Enter to finish" % _biome_label(id_))


func _on_duplicate() -> void:
	var bd := _selected()
	if bd.is_empty() or ed._wd == null: return
	var id_ := ed._wd.add_biome(_unique_name("%s copy" % bd.get("name", "biome")),
		(bd.get("props", []) as Array).duplicate(true))
	_save_biomes()
	_select_id(id_)
	ed._set_status("Biome duplicated: %s" % _biome_label(id_))


func _on_delete_biome() -> void:
	var bs := _biomes()
	var idx := _index_of(_paint_id)
	if idx < 0: return
	if bs.size() <= 1:
		ed._set_status("Cannot delete the last biome")
		return
	var gone := (bs[idx] as Dictionary).get("name", "?") as String
	bs.remove_at(idx)
	_paint_id = (bs[mini(idx, bs.size() - 1)] as Dictionary).get("id", 0) as int
	_save_biomes()
	_select_id(_paint_id)
	ed._set_status("Biome deleted: %s  (Ctrl+Z to restore)" % gone)


func _on_name_changed(text: String) -> void:
	var bd := _selected()
	var n := text.strip_edges()
	if bd.is_empty() or n.is_empty() or n == bd.get("name", ""): return
	bd["name"] = n
	_save_biomes()
	_refresh_list()
	_sel_title.text = n
	_refresh_summary()


func _on_name_submitted(text: String) -> void:
	_on_name_changed(text)
	_name_edit.release_focus()
	EdUi.set_text(_name_edit, _selected().get("name", "") as String)  # an empty name reverts


func _add_prop(path: String) -> void:
	var bd := _selected()
	if bd.is_empty():
		ed._set_status("Select a biome first")
		return
	if path.is_empty():
		ed._set_status("Pick a prop asset in the list first")
		return
	_selected_props().append({ "path": path, "weight": _add_weight_v })
	_defs_changed()
	ed._set_status("Prop added to %s: %s (w %s)" % [bd.get("name", "?"), EdAssetCatalog.display_name(path), EdUi.fmt(_add_weight_v)])


func _remove_prop(i: int) -> void:
	var props_ := _selected_props()
	if i < 0 or i >= props_.size(): return
	var path := (props_[i] as Dictionary).get("path", "") as String
	props_.remove_at(i)
	_defs_changed()
	ed._set_status("Prop removed: %s  (Ctrl+Z to restore)" % EdAssetCatalog.display_name(path))


# Inline weight edit: no row rebuild (the field being typed in must survive).
func _set_prop_weight(i: int, v: float) -> void:
	var props_ := _selected_props()
	if i < 0 or i >= props_.size(): return
	(props_[i] as Dictionary)["weight"] = v
	_save_biomes()
	_refresh_shares()


func _on_relink_all() -> void:
	var fixed := 0
	var left := 0
	for p in _selected_props():
		var pd := p as Dictionary
		var path := pd.get("path", "") as String
		if ResourceLoader.exists(path): continue
		var found := EdAssetCatalog.resolve(path, "placeable")
		if found.is_empty():
			left += 1
		else:
			pd["path"] = found
			fixed += 1
	if fixed > 0: _defs_changed()
	ed._set_status("Relinked %d prop(s)%s" % [fixed, "" if left == 0 else ", %d not found" % left])


func _on_brush_picked(label: String) -> void:
	_brush_span = label.get_slice("×", 0).to_int()


# ── Painting ─────────────────────────────────────────────────────────────────

# Paints every chunk of the brush centred on the chunk under `hit`. Uses chunk
# centres, so the painted chunks are exactly the ones the preview covers.
func _paint_at(hit: Vector3) -> void:
	if ed._wd == null or _selected().is_empty(): return
	var key := ed._wd.chunk_cell_at(hit)
	_last_paint_key = key
	var r := (_brush_span - 1) >> 1
	for dz in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var c := ed._wd.chunk_cell_center(key + Vector2i(dx, dz))
			ed._wd.set_chunk_biome(c.x, c.z, _paint_id)
	ed._set_status("Painted '%s' on %s" % [_biome_label(_paint_id),
		"chunk" if _brush_span == 1 else "%d×%d chunks" % [_brush_span, _brush_span]])


func _cycle_biome(dir: int) -> void:
	var bs := _biomes()
	if bs.is_empty(): return
	var idx := _index_of(_paint_id)
	if idx < 0: idx = 0
	idx = (idx + dir + bs.size()) % bs.size()
	_select_id((bs[idx] as Dictionary).get("id", 0) as int)
	ed._set_status("hover: %s  |  paint: %s" % [_biome_label(_hover_id), _biome_label(_paint_id)])


func _update_ghost(hit: Vector3) -> void:
	if ed._wd == null: return
	if _ghost == null:
		_ghost = plane_ghost(Color(0.9, 0.6, 0.1, 0.4))
		add_child(_ghost)
	var cs := ed._wd.chunk_span()
	var key := ed._wd.chunk_cell_at(hit)
	var mat := (_ghost.get_child(0) as MeshInstance3D).material_override as StandardMaterial3D
	var col := biome_color(_paint_id)
	col.a = 0.4
	mat.albedo_color = col
	_ghost.scale = Vector3(cs * _brush_span, 1.0, cs * _brush_span)
	_ghost.position = ed._wd.chunk_cell_center(key, 0.2)
	_ghost.visible = true
	var hover := ed._wd.get_chunk_biome(hit.x, hit.z)
	if hover != _hover_id:
		_hover_id = hover
		_refresh_summary()
	ed._set_status("hover: %s  |  paint: %s" % [_biome_label(_hover_id), _biome_label(_paint_id)])


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	_load_biomes()
	_swatches.clear()
	on_world_changed()


func on_world_changed() -> void:
	_refresh_all()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	if not pressed:
		if _painting:
			_painting = false
			_refresh_list()  # chunk counts
			_refresh_selected(false)
		return
	if ed._wd == null: return
	_paint_at(ed._cam.cursor_hit())
	if _drag_paint:
		_painting = true
	else:
		_refresh_list()
		_refresh_selected(false)


func on_scroll(dir: int) -> void:
	_cycle_biome(dir)


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	_update_ghost(hit)
	if _painting and ed._wd.chunk_cell_at(hit) != _last_paint_key:
		_paint_at(hit)


func is_dragging() -> bool:
	return _painting


func deactivate() -> void:
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB] paint  [Scroll] cycle  [B] biome tab  — hover: %s  |  paint: %s" % [_biome_label(_hover_id), _biome_label(_paint_id)]


# ── Undo ─────────────────────────────────────────────────────────────────────
# One snapshot holds the chunk painting and the biome definitions, so page
# actions (delete, prop removal, renames) are undoable without confirmations.
# Restoring definitions also rewrites biomes.json to match.

func undo_feature() -> String:
	return "biomes"


func undo_snapshot() -> Variant:
	if ed._wd == null: return null
	return { "chunks": ed._wd.chunk_biomes_snapshot(), "defs": ed._wd._biomes.duplicate(true) }


func undo_restore(snap: Variant) -> void:
	var s := snap as Dictionary
	ed._wd.chunk_biomes_restore(s["chunks"] as Dictionary)
	var defs := (s["defs"] as Array).duplicate(true)
	if defs != ed._wd._biomes:
		ed._wd._biomes = defs
		_save_biomes()
	_refresh_all()
