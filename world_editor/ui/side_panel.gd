class_name EdSidePanel
extends Panel

# The right side panel: toolbar (world file, unsaved marker, mode, quick
# actions), page navigation (File and Terrain, then a dropdown of the Place pages),
# the page title + description, and the pages, each in its own
# ScrollContainer. The left edge drags to resize; Esc shows / hides it.
#
# It follows the editor state every frame (sync), however that changed (nav,
# Tab, number keys, Esc), so nothing else has to keep it in step. Pages come
# from main.gd's _page_defs().
#
# Key-focus rule: nothing in here but text fields takes the keyboard, so
# WASD / Space / number keys over the panel still reach the 3D view (a
# focused ItemList/OptionButton would jump to the item starting with a typed
# letter, and Space would press a focused button).

const MIN_WIDTH := 300.0

var ed: WorldEditor
var width := 380.0          # dragged by the left edge
var user_visible := true    # Esc toggles; Tab and the File page's Hide button set it
var menu_open := false      # the File page is showing (the mode is kept underneath)

var _pages: Array = []      # _page_defs() entries + "scroll", "nav" (Button) or "item" (Place dropdown index) once built
var _page_shown := -1       # index into _pages currently visible
var _page_title: Label
var _page_desc: Label
var _toolbar_label: Label
var _place_pick: OptionButton  # the Place pages; item id = page index


func _init(editor: WorldEditor) -> void:
	ed = editor


# Builds the panel under `ui` (it must be in the tree first: the focus rule
# applies to controls as they enter it).
func build(ui: CanvasLayer) -> void:
	set_meta("no_key_focus", true)
	ui.add_child(self)
	get_tree().node_added.connect(_no_key_focus)
	get_viewport().gui_focus_changed.connect(_on_gui_focus_changed)
	anchor_left = 1.0; anchor_right = 1.0
	anchor_top = 0.0; anchor_bottom = 1.0
	offset_left = -width; offset_right = 0
	offset_top = 0; offset_bottom = 0
	visible = false

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	add_child(margin)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	margin.add_child(root)

	_build_toolbar(root)
	EdUi.separator(root)
	_pages = ed._page_defs()
	_build_nav(root)
	EdUi.separator(root)
	_page_title = Label.new()
	_page_title.theme_type_variation = "EdTitle"
	root.add_child(_page_title)
	_page_desc = EdUi.hint(root, "")
	_build_pages(root)
	_build_grip()


func _build_toolbar(root: VBoxContainer) -> void:
	var bar := HBoxContainer.new()
	root.add_child(bar)
	_toolbar_label = Label.new()
	_toolbar_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_toolbar_label.clip_text = true
	_toolbar_label.theme_type_variation = "EdHint"
	bar.add_child(_toolbar_label)
	for b in [["Save", ed._files.save_or_prompt, "Save (Ctrl+S)"],
			["↶", func() -> void: ed._undo.undo_redo(false), "Undo (Ctrl+Z)"],
			["↷", func() -> void: ed._undo.undo_redo(true), "Redo (Ctrl+Shift+Z / Ctrl+Y)"],
			["#", ed.toggle_grid, "Show / hide the grid (F2)"],
			["?", ed._help.toggle, "Shortcuts (F1)"]]:
		var btn := EdUi.button(bar, b[0] as String, b[1] as Callable, b[2] as String)
		btn.size_flags_horizontal = Control.SIZE_FILL


# One row: File and Terrain buttons, then a dropdown of the Place pages
# ("Props  6"). The dropdown lights up like a pressed button while a Place
# page is showing; outside place mode it keeps the last place page picked.
func _build_nav(root: VBoxContainer) -> void:
	var group := ButtonGroup.new()
	group.allow_unpress = false
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	root.add_child(row)
	_place_pick = OptionButton.new()
	_place_pick.theme_type_variation = "EdNav"
	_place_pick.focus_mode = Control.FOCUS_NONE
	_place_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_place_pick.size_flags_stretch_ratio = 1.6
	_place_pick.clip_text = true
	_place_pick.tooltip_text = "Place tools — or use their number keys"
	# id_pressed fires even when the item already shown is picked again
	# (item_selected does not), so it also switches back from terrain.
	_place_pick.get_popup().id_pressed.connect(func(id: int) -> void: _pick(id))
	for i in range(_pages.size()):
		var p := _pages[i] as Dictionary
		var keys := _page_keys(p)
		var label := (p["title"] as String) + ("   " + keys if not keys.is_empty() else "")
		if (p["group"] as String) == "Place":
			_place_pick.add_item(label, i)  # id = page index
			var item := _place_pick.item_count - 1
			_place_pick.set_item_tooltip(item, p["desc"] as String)
			p["item"] = item
			continue
		var nav := Button.new()
		nav.theme_type_variation = "EdNav"
		nav.toggle_mode = true
		nav.button_group = group
		nav.focus_mode = Control.FOCUS_NONE
		nav.text = label
		nav.tooltip_text = "%s — %s%s" % [p["title"], p["desc"], ("  [%s]" % keys) if not keys.is_empty() else ""]
		nav.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nav.clip_text = true
		var idx := i
		nav.pressed.connect(func() -> void: _pick(idx))
		row.add_child(nav)
		p["nav"] = nav
	row.add_child(_place_pick)


# Dropdown look: pressed (accent border) while a Place page is showing.
func _sync_place_pick(page: int) -> void:
	var p := _pages[page] as Dictionary
	var active := p.has("item")
	if active and _place_pick.selected != (p["item"] as int): _place_pick.select(p["item"] as int)
	if _place_pick.disabled != (ed._wd == null): _place_pick.disabled = ed._wd == null
	if active == _place_pick.has_theme_stylebox_override("normal"): return
	for st in ["normal", "hover"]:
		if active:
			_place_pick.add_theme_stylebox_override(st, _place_pick.get_theme_stylebox("pressed", "EdNav"))
		else:
			_place_pick.remove_theme_stylebox_override(st)


func _build_pages(root: VBoxContainer) -> void:
	var holder := Control.new()
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(holder)
	for page in _pages:
		var p := page as Dictionary
		var sc := ScrollContainer.new()
		sc.set_anchors_preset(Control.PRESET_FULL_RECT)
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.visible = false
		holder.add_child(sc)
		var pad := MarginContainer.new()  # room for the scrollbar
		pad.add_theme_constant_override("margin_right", 10)
		pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pad.size_flags_vertical = Control.SIZE_EXPAND_FILL  # short pages: fill, so EXPAND_FILL lists get the rest
		sc.add_child(pad)
		var vbox := VBoxContainer.new()
		vbox.add_theme_constant_override("separation", 6)
		pad.add_child(vbox)
		p["scroll"] = sc
		(p["build"] as Callable).call(vbox)


# Resize handle on the left edge.
func _build_grip() -> void:
	var grip := Control.new()
	grip.anchor_top = 0.0; grip.anchor_bottom = 1.0
	grip.offset_left = -3; grip.offset_right = 4
	grip.mouse_default_cursor_shape = Control.CURSOR_HSIZE
	grip.tooltip_text = "Drag to resize the panel"
	grip.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseMotion and ((ev as InputEventMouseMotion).button_mask & MOUSE_BUTTON_MASK_LEFT) != 0:
			var vw := get_viewport().get_visible_rect().size.x
			width = clampf(vw - (ev as InputEventMouseMotion).global_position.x, MIN_WIDTH, maxf(MIN_WIDTH, vw * 0.6)))
	add_child(grip)


# ── Pages ────────────────────────────────────────────────────────────────────

func page_index(id: String) -> int:
	for i in range(_pages.size()):
		if (_pages[i] as Dictionary)["id"] == id: return i
	return -1


# Title of the page the current state shows ("" before the panel is built).
func current_title() -> String:
	var i := _page_for_state()
	return (_pages[i] as Dictionary)["title"] as String if i >= 0 else ""


# The page the current state calls for: File while it's open (or no world
# is), else Terrain or the active place tool's page.
func _page_for_state() -> int:
	if menu_open or ed._wd == null: return page_index("file")
	if ed._mode == "terrain": return page_index("terrain")
	if ed._mode == "cave": return page_index("cave")
	var tool := ed._active_tool()
	for i in range(_pages.size()):
		if (_pages[i] as Dictionary).get("tool") == tool: return i
	return page_index("file")


func sync() -> void:
	visible = ed._world_editor_entered and user_visible and not ed._mode_select.visible
	if not visible: return
	offset_left = -width
	var page := _page_for_state()
	for i in range(_pages.size()):
		var p := _pages[i] as Dictionary
		if not p.has("nav"): continue
		var nav := p["nav"] as Button
		if nav.button_pressed != (i == page): nav.set_pressed_no_signal(i == page)
		var off: bool = p["id"] != "file" and ed._wd == null
		if nav.disabled != off: nav.disabled = off
	_sync_place_pick(page)
	if page != _page_shown:
		_show_page(page)
	_sync_toolbar()
	var sync_page := (_pages[page] as Dictionary).get("sync", Callable()) as Callable
	if sync_page.is_valid(): sync_page.call()


func _show_page(page: int) -> void:
	_page_shown = page
	for i in range(_pages.size()):
		var sc := (_pages[i] as Dictionary)["scroll"] as ScrollContainer
		if sc.visible != (i == page): sc.visible = i == page
	var p := _pages[page] as Dictionary
	var tool := p.get("tool") as PlaceTool
	var desc := tool.page_description() if tool != null else ""
	_page_title.text = p["title"] as String
	_page_desc.text = desc if not desc.is_empty() else p["desc"] as String
	if tool != null: tool.on_page_shown()


# Switches to page `id`'s mode / tool, as its nav button does.
func pick_page(id: String) -> void:
	_pick(page_index(id))


# Nav button clicked: switch to that page's mode / tool, as the number keys do.
func _pick(idx: int) -> void:
	var p := _pages[idx] as Dictionary
	menu_open = p["id"] == "file"
	if p["id"] == "terrain" or p["id"] == "cave":
		ed._mode = p["id"]
	elif p.has("tool"):
		ed._mode = "place"
		if p["tool"] == ed._object_tool:
			# Keep the object type already picked (1 / 2 / an Objects row).
			if not ed._types.has_object(ed._place_type): ed._place_type = p["place"] as int
		else:
			ed._place_type = p["place"] as int
	if not menu_open: ed._set_status(p["title"] as String)


# Key label of a page's nav button ("1/2", "5/B"), from _place_picks. Terrain and
# Cave show none: Tab cycles them, and four buttons leave no room for it.
func _page_keys(p: Dictionary) -> String:
	if not p.has("tool"): return ""
	var keys := PackedStringArray()
	for row in ed._place_picks():
		if ed._tool_for(row[1] as int) != p["tool"]: continue
		for k in row[0]: keys.append(OS.get_keycode_string(k))
	return "/".join(keys)


# Toolbar: world file (• = unsaved changes), mode and what's being edited.
func _sync_toolbar() -> void:
	var t := "No world open"
	var dirty := ed._undo.is_dirty()
	if ed._wd != null:
		var name := ed._world_path.get_file() if not ed._world_path.is_empty() else "(new world)"
		var where := "Terrain · %s" % ed._terrain_mode.layer if ed._mode == "terrain" \
			else "Cave · level %d" % ed._cave_mode.level if ed._mode == "cave" else "Place · %s" % current_title()
		t = "%s%s   %s" % [name, " •" if dirty else "", where]
	if _toolbar_label.text != t:
		_toolbar_label.text = t
		_toolbar_label.tooltip_text = (ed._world_path if not ed._world_path.is_empty() else t) + ("\nUnsaved changes" if dirty else "")


# ── Key focus ────────────────────────────────────────────────────────────────

# Controls entering the panel (buttons, lists, dropdowns) never take the
# keyboard; text fields do.
func _no_key_focus(node: Node) -> void:
	if not node is Control or node is LineEdit or node is TextEdit: return
	var p := node
	while p != null:
		if p.has_meta("no_key_focus"):
			(node as Control).focus_mode = Control.FOCUS_NONE
			return
		p = p.get_parent()


# Focus that still lands on a non-text control of the panel (set by code) is dropped.
func _on_gui_focus_changed(c: Control) -> void:
	if c == null or c is LineEdit or c is TextEdit: return
	if is_ancestor_of(c): c.release_focus()
