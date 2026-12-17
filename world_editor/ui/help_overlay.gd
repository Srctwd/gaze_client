class_name EdHelpOverlay
extends Panel

# F1: every shortcut, the current mode's first, in two balanced columns. The
# place-mode number keys come from main.gd's _place_picks(), so the list and
# the key handler can't disagree.

var ed: WorldEditor
var _cols: HBoxContainer


func _init(editor: WorldEditor) -> void:
	ed = editor


func build(ui: CanvasLayer) -> void:
	var vbox := EdUi.dialog_panel(ui, "", Vector2(940, 620), 18, self)
	var top := HBoxContainer.new()
	vbox.add_child(top)
	var title := Label.new()
	title.text = "Shortcuts"
	title.theme_type_variation = "EdTitle"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(title)
	var close := EdUi.button(top, "Close  F1 / Esc", func() -> void: visible = false)
	close.size_flags_horizontal = Control.SIZE_FILL
	EdUi.hint(vbox, "The current mode comes first. Keys work wherever the mouse is (also over the side panel), unless a text field is being typed in.")
	EdUi.separator(vbox)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)
	_cols = HBoxContainer.new()
	_cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cols.add_theme_constant_override("separation", 28)
	scroll.add_child(_cols)


func toggle() -> void:
	if visible:
		visible = false
		return
	# Fit the screen, then fill the two columns with the current sections.
	var vs := get_viewport().get_visible_rect().size
	custom_minimum_size = Vector2(minf(960.0, vs.x - 40.0), minf(660.0, vs.y - 40.0))
	EdUi.center_panel(self)
	for c in _cols.get_children(): c.queue_free()
	var sections: Array = []  # [title, [[key, what], ...]]
	for row in _rows():
		var k := row[0] as String
		if k.begins_with("#"): sections.append([k.substr(1), []])
		elif not k.is_empty() and not sections.is_empty(): (sections[-1][1] as Array).append(row)
	var cols: Array[VBoxContainer] = []
	var heights := [0, 0]
	for i in 2:
		var col := VBoxContainer.new()
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col.add_theme_constant_override("separation", 4)
		_cols.add_child(col)
		cols.append(col)
	# In order, each section to the shorter column, so the current mode's
	# sections start top-left and the columns come out about even.
	for s in sections:
		var rows := s[1] as Array
		if rows.is_empty(): continue
		var ci := 0 if heights[0] <= heights[1] else 1
		heights[ci] += rows.size() + 2
		var col := cols[ci]
		if col.get_child_count() > 0:
			var gap := Control.new()
			gap.custom_minimum_size.y = 8
			col.add_child(gap)
		EdUi.header(col, s[0] as String)
		var grid := GridContainer.new()
		grid.columns = 2
		grid.add_theme_constant_override("h_separation", 12)
		grid.add_theme_constant_override("v_separation", 3)
		col.add_child(grid)
		for r in rows:
			var key := Label.new()
			key.text = r[0]
			key.custom_minimum_size.x = 150
			key.vertical_alignment = VERTICAL_ALIGNMENT_TOP
			key.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			key.add_theme_color_override("font_color", EdUi.ACCENT.lightened(0.25))
			grid.add_child(key)
			EdUi.label(grid, r[1] as String)
	visible = true


# [key, action] rows; "#Title" starts a section. The current mode's sections
# come first, and place mode adds the active tool's own controls.
func _rows() -> Array:
	var camera := [
		["#Camera", ""],
		["RMB drag", "Look around"],
		["W A S D", "Move"],
		["Space / Shift", "Move up / down"],
		["Tab", "Switch mode: terrain → cave → place"],
	]
	var general := [
		["#File & editing", ""],
		["Ctrl+S / Ctrl+Shift+S", "Save / Save as"],
		["Ctrl+O / Ctrl+N", "Open / New world"],
		["Ctrl+Z", "Undo (only the feature being edited)"],
		["Ctrl+Shift+Z, Ctrl+Y", "Redo"],
		["#Editor", ""],
		["F1", "Show / hide this list"],
		["F2", "Show / hide the grid"],
		["Esc", "Cancel the current action, leave a text field, or show / hide the side panel"],
		["Side panel", "File, Terrain, or a place page; drag its left edge to resize"],
		["Click the 3D view / a button", "Hand the keyboard back from a text field"],
	]
	var terrain := [
		["#Terrain mode: sculpt", ""],
		["E / Q", "Raise / lower (only the selection, if there is one)"],
		["Ctrl + E / Q", "Fine raise / lower"],
		["F", "Smooth"],
		["G", "Fill holes"],
		["X", "Hole (an h1 hole becomes a cave entrance)"],
		["Ctrl+X / Alt+X", "Hole a single vertex / a cell's 4 corners"],
		["N", "Snap layers together"],
		["Alt+N / Ctrl+Alt+N", "Glue / unglue the layer's pair (h1/h2, h3/h4, ...) so they move together"],
		["Scroll", "Brush radius"],
		["#Terrain mode: select, chunks, layers", ""],
		["LMB", "Select the nearest vertex of the current layer (click a selected one to clear the selection)"],
		["Ctrl+LMB (drag)", "Add every vertex under the brush to the selection; starting on a selected vertex removes instead"],
		["Height + Enter", "Set the selected vertices to that height"],
		["C", "Toggle cave chunk"],
		["O", "Toggle ocean chunk (water at Water Y)"],
		["P / H  (Shift: back)", "Cycle layer h1 → h2 → h3 → ... over every sheet"],
		["L / Shift+L", "Add / remove a cave level under the chunk"],
	]
	var place := [["#Place mode", ""]]
	for row in ed._place_picks():
		var keys := PackedStringArray()
		for k in row[0]: keys.append(OS.get_keycode_string(k))
		place.append([" / ".join(keys), row[2]])
	place.append(["Delete", "Remove what's under the cursor (per tool)"])
	var cave := [
		["#Cave mode", ""],
		["LMB drag", "Dig a tunnel under the ground you point at, Depth metres down"],
		["R + LMB drag", "Entrance ramp: from the surface at the press down to Depth"],
		["Ctrl+LMB drag", "Fill tunnels back in"],
		["E / Q  (Ctrl: fine)", "Shallower / deeper — hold while digging to slope the tunnel"],
		["Scroll / Alt+Scroll", "Tunnel width / height"],
		["Ctrl+Scroll", "Depth in 0.25 m steps"],
		["[ / ]", "Cave level: 1 is under the ground, 2 under level 1's tunnels..."],
		["B", "Open up: a tunnel that reaches the ground breaks out there"],
		["V", "Ground over the cave: solid / see-through / hidden"],
	]
	if ed._mode == "cave":
		return cave + terrain + place + camera + general
	if ed._mode != "place":
		return terrain + cave + place + camera + general
	var title := ed._panel.current_title()
	var tool := [["#Current tool: " + (title if not title.is_empty() else "Tool"), ""],
		["Controls", ed._active_tool().status_hint()]]
	return tool + place + terrain + cave + camera + general
