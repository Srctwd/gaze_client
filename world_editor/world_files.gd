class_name EdWorldFiles
extends Node

# Everything about world files: open / save / save as / new, recent worlds,
# fragment import (dialog + "pick a chunk" mode), Update World, and the File
# page of the side panel. main.gd owns the open world (ed._wd,
# ed._world_path) and shows it (ed._set_world); this node reads and writes it.
#
# A world .bin has sidecars next to it, saved and loaded with it:
# <world>.spawns.json (SpawnTool), <world>.entities.json (EntityTool),
# <world>.cells.bin (painted cells).

const RECENT_CFG := "user://world_editor_recent.cfg"  # outside the project
const RECENT_MAX := 8
const BIN_FILTER := "*.bin ; World Binary"

var ed: WorldEditor
# Where the world .bin files (village.bin, rats.bin, ...) live; the file
# dialogs start here rather than in the project root (res://, the game).
var _worlds_dir := ProjectSettings.globalize_path("res://world_editor")

var _open_dialog: FileDialog
var _save_dialog: FileDialog
var _import_file_dialog: FileDialog
var _confirm: ConfirmationDialog  # "Discard unsaved changes?" before opening a recent world
var new_dialog: Panel
var import_dialog: Panel
var _new_fields: Array = []       # [chunks_x, chunks_z, chunk_cells, cell_size, base_h]
var _new_summary: Label
var _import_fields: Array = []    # [offset_x, offset_z]
var _import_layer_checks: Dictionary = {}  # layer name -> CheckBox
var _import_info: Label
var _pending_import_path := ""
var _pending_import_frag: EditorWorldData = null  # already turned by _import_turns
var _import_turns := 0             # clockwise quarter turns, seen from above
var _import_foot := Rect2()        # the fragment's footprint before turning (for its sidecars)
var picking := false              # "Pick Chunk in Viewport": the next LMB in the 3D view picks

# File page widgets.
var _world_info: Label
var _world_stats: Label
var _recent_box: VBoxContainer


func _init(editor: WorldEditor) -> void:
	ed = editor


# The file dialogs and the confirm are windows of this node; the New World
# and Import panels go on `ui`. All take the editor theme.
func build(ui: CanvasLayer) -> void:
	_open_dialog = _file_dialog(FileDialog.FILE_MODE_OPEN_FILE, load_world)
	_open_dialog.canceled.connect(func() -> void: ed._set_status("No file loaded"))
	_save_dialog = _file_dialog(FileDialog.FILE_MODE_SAVE_FILE, func(p: String) -> void:
		ed._world_path = p
		save())
	_import_file_dialog = _file_dialog(FileDialog.FILE_MODE_OPEN_FILE, _on_fragment_chosen)
	_confirm = ConfirmationDialog.new()
	_confirm.title = "Unsaved changes"
	_confirm.ok_button_text = "Discard and open"
	_confirm.theme = EdUi.theme()
	add_child(_confirm)
	new_dialog = _build_new_dialog(ui)
	import_dialog = _build_import_dialog(ui)


func _file_dialog(mode: FileDialog.FileMode, on_selected: Callable) -> FileDialog:
	var d := FileDialog.new()
	d.file_mode = mode
	d.access = FileDialog.ACCESS_FILESYSTEM
	d.current_dir = _worlds_dir
	d.filters = PackedStringArray([BIN_FILTER])
	d.file_selected.connect(on_selected)
	d.theme = EdUi.theme()
	add_child(d)
	return d


# ── Open / new / save ────────────────────────────────────────────────────────

func open_dialog() -> void:
	_open_dialog.popup_centered_ratio(0.5)


func save_as_dialog() -> void:
	_save_dialog.popup_centered_ratio(0.4)


func show_new_dialog() -> void:
	new_dialog.visible = true


# Loads `path` with its cells; the open world stays as it is when it fails.
func load_world(path: String) -> void:
	var wd := EditorWorldData.new()
	if not wd.load(path):
		ed._set_status("ERROR loading " + path)
		return
	wd.load_cells(EditorWorldData.cells_path_for(path))
	ed._set_world(wd, path)
	remember_recent(path)
	ed._set_status("Loaded %s (%dx%d chunks) — %d spawner(s), %d entities" % [path.get_file(), wd.chunks_x, wd.chunks_z,
		ed._spawn_tool.spawns.size(), ed._entity_tool.entities.size()])


func save_or_prompt() -> void:
	if ed._world_path.is_empty():
		save_as_dialog()
	else:
		save()


# Writes the .bin and its sidecars to ed._world_path.
func save() -> void:
	var path := ed._world_path
	if ed._wd == null or path.is_empty(): return
	if not ed._wd.save(path, ed._types.objects, ed._types.walls):
		ed._set_status("ERROR: save failed")
		return
	var spawns_file := ed._spawn_tool.path_for(path).get_file()
	var entities_file := ed._entity_tool.path_for(path).get_file()
	var cells_file := EditorWorldData.cells_path_for(path).get_file()
	if not ed._spawn_tool.save_for(path):
		ed._set_status("Saved %s — ERROR writing %s" % [path.get_file(), spawns_file])
	elif not ed._entity_tool.save_for(path):
		ed._set_status("Saved %s — ERROR writing %s" % [path.get_file(), entities_file])
	elif not ed._wd.save_cells(EditorWorldData.cells_path_for(path)):
		ed._set_status("Saved %s — ERROR writing %s" % [path.get_file(), cells_file])
	else:
		ed._undo.mark_saved()
		remember_recent(path)
		ed._set_status("Saved: %s + %s + %s + %s" % [path.get_file(), spawns_file, entities_file, cells_file])


# Saves, then runs stone_gaze/update_world.py to publish the world to the
# server build and gaze_client.
func update_world() -> void:
	if ed._wd == null or ed._world_path.is_empty():
		ed._set_status("Nothing to update — open and save a world first")
		return
	save()
	var exit_code := OS.execute("python3", [EdFiles.stone_gaze_path("update_world.py"), ed._world_path])
	if exit_code == 0:
		ed._set_status("World updated → build/ and gaze_client/")
	else:
		ed._set_status("Update failed (exit %d) — check that python3 is on PATH" % exit_code)


func _build_new_dialog(ui: CanvasLayer) -> Panel:
	var vbox := EdUi.dialog_panel(ui, "New World", Vector2(380, 370))
	var panel := EdUi.dialog_of(vbox)
	var upd := func(_v: Variant) -> void: _update_new_summary()
	_new_fields = [
		EdUi.int_field(vbox, "Chunks X", 3, upd, 1, 32, "1–32"),
		EdUi.int_field(vbox, "Chunks Z", 3, upd, 1, 32, "1–32"),
		EdUi.int_field(vbox, "Cells/Chunk", 128, upd, 4, 4096, "Cells along one chunk side (4 or more)"),
		EdUi.float_field(vbox, "Cell Size", 0.5, upd, 0.5, 16.0, "Metres per cell, 0.5–16"),
		EdUi.float_field(vbox, "Base Height", 0.0, upd, -INF, INF, "Starting ground height of every vertex"),
	]
	_new_summary = EdUi.hint(vbox, "")
	_update_new_summary()
	EdUi.dialog_buttons(vbox, "Create", create_new_world, func() -> void: panel.visible = false)
	return panel


# Values the New World dialog creates with (clamped).
func _new_world_params() -> Dictionary:
	var f := func(i: int, fallback: float) -> float: return EdUi.parse_float((_new_fields[i] as LineEdit).text, fallback)
	return {
		"cx": clampi(int(f.call(0, 3)), 1, 32),
		"cz": clampi(int(f.call(1, 3)), 1, 32),
		"cells": maxi(int(f.call(2, 128)), 4),
		"csize": clampf(f.call(3, 0.5), 0.5, 16.0),
		"base": f.call(4, 0.0),
	}


func _update_new_summary() -> void:
	if _new_summary == null or _new_fields.size() < 5: return
	var p := _new_world_params()
	var chunk_m: float = (p.cells as int) * (p.csize as float)
	_new_summary.text = "%dx%d chunks of %.0f m = %.0f x %.0f m, ground at y %s.\nThe new world is unsaved: Ctrl+Shift+S to pick a file." % [
		p.cx, p.cz, chunk_m, (p.cx as int) * chunk_m, (p.cz as int) * chunk_m, EdUi.fmt(p.base as float)]


func create_new_world() -> void:
	var p := _new_world_params()
	var wd := EditorWorldData.new()
	wd.create_new(p.cx as int, p.cz as int, p.cells as int, p.csize as float, p.base as float)
	ed._set_world(wd, "")
	new_dialog.visible = false
	ed._set_status("New world %dx%d — Ctrl+Shift+S to save" % [p.cx, p.cz])


# ── Recent worlds ────────────────────────────────────────────────────────────

func recent_paths() -> PackedStringArray:
	var cfg := ConfigFile.new()
	var out := PackedStringArray()
	if cfg.load(RECENT_CFG) != OK: return out
	for p in PackedStringArray(cfg.get_value("recent", "paths", PackedStringArray())):
		var abs_path := ProjectSettings.globalize_path(p)  # res:// and absolute spellings are one entry
		if not out.has(abs_path): out.append(abs_path)
	return out


func remember_recent(path: String) -> void:
	if path.is_empty(): return
	path = ProjectSettings.globalize_path(path)
	var paths := recent_paths()
	var i := paths.find(path)
	if i >= 0: paths.remove_at(i)
	paths.insert(0, path)
	if paths.size() > RECENT_MAX: paths.resize(RECENT_MAX)
	var cfg := ConfigFile.new()
	cfg.set_value("recent", "paths", paths)
	cfg.save(RECENT_CFG)
	_refresh_recent()


func _refresh_recent() -> void:
	if _recent_box == null: return
	for c in _recent_box.get_children(): c.queue_free()
	var shown := 0
	for p in recent_paths():
		if not FileAccess.file_exists(p): continue
		var path := p
		var b := EdUi.button(_recent_box, "%s   %s" % [path.get_file(), path.get_base_dir().get_file() + "/"],
			func() -> void: open_recent(path), path)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.clip_text = true
		if path == ProjectSettings.globalize_path(ed._world_path): b.disabled = true
		shown += 1
	if shown == 0: EdUi.hint(_recent_box, "Worlds you open or save show up here.")


# Opens `path`, asking first when the open world has unsaved changes.
func open_recent(path: String) -> void:
	if not ed._undo.is_dirty():
		load_world(path)
		return
	_confirm.dialog_text = "The open world has unsaved changes.\nDiscard them and open %s?" % path.get_file()
	for c in _confirm.confirmed.get_connections(): _confirm.confirmed.disconnect(c["callable"] as Callable)
	_confirm.confirmed.connect(func() -> void: load_world(path), CONNECT_ONE_SHOT)
	_confirm.popup_centered()


# ── Fragment import ──────────────────────────────────────────────────────────

func _on_fragment_chosen(p: String) -> void:
	var frag := _load_fragment(p, _import_turns)
	if frag == null:
		ed._set_status("ERROR: cannot read fragment " + p.get_file())
		return
	_pending_import_path = p
	_pending_import_frag = frag
	import_dialog.visible = true


# The fragment at `p` with its painted cells, turned `turns` clockwise
# quarter turns in its own footprint (null if unreadable).
func _load_fragment(p: String, turns: int) -> EditorWorldData:
	var frag := EditorWorldData.new()
	if not frag.load(p): return null
	frag.attach_cells(EditorWorldData.cells_path_for(p))
	_import_foot = frag.footprint()
	frag.rotate_quarter_turns(turns)
	return frag


func _set_import_turns(turns: int) -> void:
	_import_turns = turns
	if _pending_import_path.is_empty(): return
	var frag := _load_fragment(_pending_import_path, turns)
	if frag == null:
		ed._set_status("ERROR: cannot read fragment " + _pending_import_path.get_file())
		return
	_pending_import_frag = frag
	_update_import_info()


func _build_import_dialog(ui: CanvasLayer) -> Panel:
	var vbox := EdUi.dialog_panel(ui, "Import World Fragment", Vector2(400, 600))
	var panel := EdUi.dialog_of(vbox)
	_import_info = EdUi.label(vbox, "")
	EdUi.hint(vbox, "Merges another world .bin (and its spawns / entities sidecars) into the open world. Import can't be undone; save first if unsure.")

	var where := EdUi.section(vbox, "Where")
	_import_fields = [
		EdUi.float_field(where, "Offset X", 0.0, func(_v: float) -> void: pass, -INF, INF, "World metres added to the fragment's X"),
		EdUi.float_field(where, "Offset Z", 0.0, func(_v: float) -> void: pass, -INF, INF, "World metres added to the fragment's Z"),
	]
	EdUi.option(where, "Rotation", ["None", "90° clockwise", "180°", "90° counter-clockwise"], _import_turns,
		func(i: int) -> void: _set_import_turns(i))
	EdUi.hint(where, "Seen from above, north up: 90° clockwise turns what faces north to face east. Turns in the fragment's own footprint, before the offset.")
	EdUi.button(where, "Pick Chunk in Viewport…", _start_picking,
		"Click a chunk of the open world: the fragment's middle chunk lands there (Esc cancels the pick)")

	var what := EdUi.section(vbox, "Layers")
	_import_layer_checks = {}
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 16)
	what.add_child(grid)
	for pair in [
		["terrain", "Terrain"], ["objects", "Static Objects"],
		["walls", "Walls"], ["water", "Water"], ["props", "Props"],
		["spawns", "Spawners"], ["entities", "Entities"],
	]:
		_import_layer_checks[pair[0]] = EdUi.check(grid, pair[1] as String, true, func(_on: bool) -> void: pass)
	EdUi.button_row(what, [
		["All", func() -> void: _set_all_layers(true)],
		["None", func() -> void: _set_all_layers(false)],
	])
	EdUi.dialog_buttons(vbox, "Import", confirm_import, func() -> void: panel.visible = false)
	panel.visibility_changed.connect(_update_import_info)
	return panel


func _set_all_layers(on: bool) -> void:
	for k in _import_layer_checks: (_import_layer_checks[k] as CheckBox).button_pressed = on


func _update_import_info() -> void:
	var f := _pending_import_frag
	if f == null:
		_import_info.text = "No fragment loaded"
		return
	var size := f.world_size()
	_import_info.text = "%s\n%dx%d chunks (%.0f x %.0f m) at chunk (%d, %d)%s" % [
		_pending_import_path.get_file(), f.chunks_x, f.chunks_z, size.x, size.y, f.origin_cx, f.origin_cz,
		"" if _import_turns == 0 else ", turned %d°" % (_import_turns * 90)]


func show_import_file_dialog() -> void:
	_import_file_dialog.popup_centered_ratio(0.5)


func confirm_import() -> void:
	import_dialog.visible = false
	_do_import(EdUi.parse_float((_import_fields[0] as LineEdit).text), EdUi.parse_float((_import_fields[1] as LineEdit).text))


func _start_picking() -> void:
	if ed._wd == null:
		ed._set_status("Import failed: no world is currently open")
		return
	import_dialog.visible = false
	picking = true
	ed._set_status("Click a chunk to center the fragment there — Esc to cancel")


func cancel_picking() -> void:
	picking = false
	import_dialog.visible = true
	ed._set_status("Import pick cancelled")


# Anchors the fragment's middle chunk on whichever destination chunk was
# clicked, so the rest of the fragment's footprint extends symmetrically
# around it rather than starting from its own (sx=0, sz=0) corner there.
func pick_chunk(hit_collider: Object) -> void:
	picking = false
	if hit_collider == null or not hit_collider.has_meta("chunk_index"):
		ed._set_status("Pick failed: no chunk under cursor")
		import_dialog.visible = true
		return
	var frag := _pending_import_frag
	var wd := ed._wd
	var i: int = hit_collider.get_meta("chunk_index")
	var target_gcx := wd.origin_cx + i % wd.chunks_x
	var target_gcz := wd.origin_cz + i / wd.chunks_x
	var chunk_off_x := target_gcx - frag.origin_cx - frag.chunks_x / 2
	var chunk_off_z := target_gcz - frag.origin_cz - frag.chunks_z / 2
	_do_import(chunk_off_x * frag.chunk_span(), chunk_off_z * frag.chunk_span())


func _do_import(offset_x: float, offset_z: float) -> void:
	if ed._wd == null:
		ed._set_status("Import failed: no world is currently open")
		return
	var frag := _pending_import_frag
	if frag == null:
		ed._set_status("ERROR: no fragment loaded")
		return
	var layers := {}
	for key in _import_layer_checks.keys():
		layers[key] = (_import_layer_checks[key] as CheckBox).button_pressed

	var result := ed._wd.import_from(frag, offset_x, offset_z, layers)
	var imported := result.imported as Dictionary
	var warnings := result.warnings as Array
	# Spawners and entities aren't in the .bin — they live in the fragment's
	# sidecar files, which the tools that own them merge in.
	imported["spawns"] = ed._spawn_tool.import_from(_pending_import_path, offset_x, offset_z, _import_turns, _import_foot) \
		if layers.get("spawns", false) else 0
	imported["entities"] = ed._entity_tool.import_from(_pending_import_path, offset_x, offset_z, _import_turns, _import_foot) \
		if layers.get("entities", false) else 0
	ed._world_rewritten()  # import can't be undone: old steps no longer apply

	var summary := "Imported %s: %d chunks, %d objects, %d walls, %d water, %d props, %d spawners, %d entities" % [
		_pending_import_path.get_file(), imported.terrain as int, imported.objects as int,
		imported.walls as int, imported.water as int, imported.props as int,
		imported.spawns as int, imported.entities as int,
	]
	if not warnings.is_empty():
		summary += " (%s — see console)" % EdUi.count(warnings.size(), "warning")
		for w in warnings:
			push_warning("Import: " + (w as String))
	ed._set_status(summary)


# ── File page ────────────────────────────────────────────────────────────────
# What's open, file actions, recent worlds, fragment import / publish,
# editor actions.

func build_page(vbox: VBoxContainer) -> void:
	var world := EdUi.section(vbox, "Open world")
	_world_info = EdUi.label(world, "")
	_world_stats = EdUi.hint(world, "")
	EdUi.button_row(world, [
		["Frame world", ed.frame_world, "Fly the camera back over the middle of the world"],
		["Terrain  Tab", func() -> void: ed._panel.pick_page("terrain"), "Go to the Terrain page"],
	])

	var file := EdUi.section(vbox, "File")
	EdUi.button_row(file, [["New…  Ctrl+N", show_new_dialog, "Create an empty world"],
		["Open…  Ctrl+O", open_dialog, "Open a world .bin"]])
	EdUi.button_row(file, [["Save  Ctrl+S", save_or_prompt, "Save the .bin and its spawns / entities / cells sidecars"],
		["Save As…  Ctrl+Shift+S", save_as_dialog]])

	var recent := EdUi.section(vbox, "Recent worlds")
	_recent_box = VBoxContainer.new()
	_recent_box.add_theme_constant_override("separation", 4)
	recent.add_child(_recent_box)
	_refresh_recent()

	var merge := EdUi.section(vbox, "Fragments & publishing")
	EdUi.button(merge, "Import World Fragment…", show_import_file_dialog,
		"Merge another .bin (and its spawns/entities) into this world")
	EdUi.button(merge, "Update World", update_world,
		"Save, then run stone_gaze/update_world.py to publish to build/ and gaze_client/")
	EdUi.hint(merge, "Update World saves first, then publishes the .bin to the server build and the game client.")

	var view := EdUi.section(vbox, "Editor")
	EdUi.button_row(view, [["Shortcuts  F1", ed._help.toggle], ["Hide Panel  Esc", func() -> void: ed._panel.user_visible = false]])
	EdUi.button(view, "Rescan Assets", _rescan_assets,
		"Pick up files added under res://assets while the editor runs (lists refresh when their page reopens)")
	EdUi.hint(view, "[Tab] terrain / place mode   [1]–[0], [B] place pages   [RMB] look   [WASD] [Space] [Shift] fly")


func _rescan_assets() -> void:
	EdAssetCatalog.rescan()
	EdFiles.clear_models()
	ed._set_status("Assets rescanned: %d placeable, %d textures, %d materials" % [
		EdAssetCatalog.placeable().size(), EdAssetCatalog.textures().size(), EdAssetCatalog.materials().size()])


# The File page's "Open world" section, every frame while it shows.
func sync_page() -> void:
	if _world_info == null: return
	var t := "No world open: New… or Open… to begin."
	var s := ""
	var wd := ed._wd
	if wd != null:
		var size := wd.world_size()
		t = "%s%s\n%dx%d chunks (%.0f x %.0f m), %d cells/chunk @ %.2f m" % [
			ed._world_path.get_file() if not ed._world_path.is_empty() else "(unsaved world)",
			"  • unsaved changes" if ed._undo.is_dirty() else "",
			wd.chunks_x, wd.chunks_z, size.x, size.y, wd.chunk_cells, wd.cell_size]
		var oceans := 0
		for r in wd._water_rects:
			if wd.is_ocean_sheet(r as Dictionary): oceans += 1
		s = "%d objects · %d props · %d walls · %d water (+%d ocean) · %d biomes · %d spawners · %d entities" % [
			wd._static_objects.size(), wd._prop_instances.size(), wd._walls.size(),
			wd._water_rects.size() - oceans, oceans, wd._biomes.size(),
			ed._spawn_tool.spawns.size(), ed._entity_tool.entities.size()]
		if not ed._world_path.is_empty(): s = ed._world_path.get_base_dir() + "\n" + s
	if _world_info.text != t: _world_info.text = t
	if _world_stats.text != s:
		_world_stats.text = s
		_world_stats.visible = not s.is_empty()
