extends Node3D
class_name WorldEditor

# World editor root (main.tscn). Owns the open world (_wd, _world_path), the
# mode ("terrain" / "cave" / "place") and the place tools, and routes input and the
# frame to the parts that do the work:
#   EdTerrainMode (terrain_mode.gd)   terrain brushes, vertex selection, Terrain page
#   EdCaveMode (cave_mode.gd)         the cave brush (round tunnels on any level), Cave page
#   tools/*.gd                        one place tool per side-panel page
#   EdWorldFiles (world_files.gd)     open / save / new / recent / import, File page
#   EdUndo (editor_undo.gd)           per-feature undo and the unsaved marker
#   EdSidePanel, EdStatusBar, EdHelpOverlay (ui/)
#   EdCamera (editor_camera.gd)       free-fly camera and mouse rays

const ObjectTool := preload("res://world_editor/tools/object_tool.gd")
const WaterTool  := preload("res://world_editor/tools/water_tool.gd")
const ChunkTool  := preload("res://world_editor/tools/chunk_tool.gd")
const PropTool   := preload("res://world_editor/tools/prop_tool.gd")
const BiomeTool  := preload("res://world_editor/tools/biome_tool.gd")
const WallTool   := preload("res://world_editor/tools/wall_tool.gd")
const SpawnTool  := preload("res://world_editor/tools/spawn_tool.gd")
const CellTool   := preload("res://world_editor/tools/cell_tool.gd")
const EntityTool := preload("res://world_editor/tools/entity_tool.gd")

# _place_type is either an object-type id from the `object_types` file (see
# _types.objects), or one of the MODE_* sentinels below for placement
# modes that aren't a static object (they live in a disjoint numeric range
# so they can never collide with a real/future object-type id).
const MODE_CHUNK  := 100
const MODE_WATER  := 101
const MODE_BIOME  := 102
const MODE_PROP   := 103
const MODE_WALL   := 104
const MODE_SPAWN  := 105
const MODE_CELLS  := 106
const MODE_ENTITY := 107

# Terrain chunks within this many metres of the camera are built (meshes,
# collision, vertex markers); the rest stay data only. See update_streaming.
const TERRAIN_STREAM_RADIUS := 160.0

var _wd: EditorWorldData
var _world_path := ""
var _terrain: Node3D            # the world's terrain chunks + the grid overlay
var _grid_mi: MeshInstance3D    # the grid overlay (F2 shows / hides it)
var grid_visible := _load_grid_visible()
const VIEW_CFG := "user://world_editor_view.cfg"  # outside the project
var _cam: EdCamera
var _types := EdTypeTables.new()  # object_types.json / wall_types.json

var _mode := "terrain"          # "terrain" | "cave" | "place"
var _place_type := 0            # default: object-type id 0 (Tree)
var _obj_radius := 1.5
var _rmb := false
var _lmb := false

var _terrain_mode: EdTerrainMode
var _cave_mode: EdCaveMode
var _undo: EdUndo
var _files: EdWorldFiles
var _panel: EdSidePanel
var _help: EdHelpOverlay
var _status: EdStatusBar        # top-left over the 3D view: the message, then mode + tool settings
var _status_msg := ""

# Place-mode tools, one per page of the side panel (tools/*.gd, all built on
# tools/place_tool.gd). Input goes to _active_tool(); each tool owns its own
# state, preview and panel page.
var _object_tool: ObjectTool    # static objects (object-type ids)
var _water_tool:  WaterTool
var _chunk_tool:  ChunkTool
var _prop_tool:   PropTool
var _biome_tool:  BiomeTool
var _wall_tool:   WallTool
var _spawn_tool:  SpawnTool
var _cell_tool:   CellTool
var _entity_tool: EntityTool
var _current_tool: PlaceTool    # the tool that got update() last frame — deactivated when it changes
var _mode_tools: Dictionary = {}  # MODE_* sentinel -> its tool; any other _place_type is an object type (_object_tool)

# Walls, water and static objects are built only near the camera (AoiSet);
# props, spawns and chests have their own sets in their tools.
var _walls_aoi:   AoiSet
var _water_aoi:   AoiSet
var _objects_aoi: AoiSet

# Panel -> [confirm Callable (or invalid), cancel Callable]: what Enter and
# Esc do while that dialog is up (see _dialog_key).
var _dialog_keys: Dictionary = {}
var _mode_select: Panel
var _talent_tree_view: CanvasLayer = null
var _world_editor_entered := false  # true only after "World Editor" / "New World" on the startup screen


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		# Closing the window must never silently save — use Save/Save As
		# (Ctrl+S / Ctrl+Shift+S) or the File page if you want to persist.
		get_tree().quit()


func _ready() -> void:
	get_tree().auto_accept_quit = false
	# Space is camera-up here. Godot binds it to ui_accept / ui_select by
	# default, so a focused button, ItemList or open dropdown popup would
	# activate on it. Unbind it from the UI actions (Enter still confirms;
	# text fields still type spaces, which come from unicode, not actions).
	for action in ["ui_accept", "ui_select"]:
		for ev in InputMap.action_get_events(action):
			if ev is InputEventKey and (ev.keycode == KEY_SPACE or ev.physical_keycode == KEY_SPACE):
				InputMap.action_erase_event(action, ev)
	_cam = EdCamera.new()
	add_child(_cam)

	var sun := DirectionalLight3D.new()
	sun.rotation      = Vector3(-0.8, 0.5, 0.0)
	sun.light_energy  = 1.5
	sun.shadow_enabled = true
	add_child(sun)

	_types.load_all()
	_make_tools()
	_terrain_mode = EdTerrainMode.new(self)
	add_child(_terrain_mode)
	_cave_mode = EdCaveMode.new(self)
	add_child(_cave_mode)
	_undo = EdUndo.new(self)

	_terrain = Node3D.new()
	add_child(_terrain)
	AoiSet.radius = TERRAIN_STREAM_RADIUS
	_walls_aoi = PlaceTool.make_aoi(self,
		func(): return _wd._walls if _wd != null else [],
		EditorWorldData.wall_footprint,
		func(d, _i, holder): _wd.build_wall(d, holder))
	_water_aoi = PlaceTool.make_aoi(self,
		func(): return _wd._water_rects if _wd != null else [],
		EditorWorldData.water_rect_footprint,
		func(d, _i, holder): _wd.build_water_rect(d, holder))
	_objects_aoi = PlaceTool.make_aoi(self,
		func(): return _wd._static_objects if _wd != null else [],
		func(d): return Rect2((d.x as float) - (d.radius as float), (d.z as float) - (d.radius as float), (d.radius as float) * 2.0, (d.radius as float) * 2.0),
		_build_object)

	var ui := CanvasLayer.new()
	add_child(ui)
	_status = EdStatusBar.new()
	ui.add_child(_status)
	_set_status("Open a world.bin to begin")

	_files = EdWorldFiles.new(self)
	add_child(_files)
	_files.build(ui)
	_help = EdHelpOverlay.new(self)
	_help.build(ui)  # before the side panel: its buttons bind _help.toggle
	_panel = EdSidePanel.new(self)
	_panel.build(ui)
	_cave_mode.build_overlay(ui)
	ui.move_child(_help, -1)  # but drawn over it
	_dialog_keys = {
		_help:                [Callable(), func(): _help.visible = false],
		_files.import_dialog: [_files.confirm_import, func(): _files.import_dialog.visible = false],
		_files.new_dialog:    [_files.create_new_world, func(): _files.new_dialog.visible = false],
	}
	# A form dialog opens with its first field focused and selected, so it
	# can be typed into and submitted with Enter without touching the mouse.
	for dlg in [_files.new_dialog, _files.import_dialog]:
		var d: Panel = dlg
		d.visibility_changed.connect(func():
			if not d.visible: return
			var fields := d.find_children("*", "LineEdit", true, false)
			if not fields.is_empty():
				(fields[0] as LineEdit).grab_focus()
				(fields[0] as LineEdit).select_all()
		)

	_mode_select = _build_mode_select(ui)
	for c in [_files.new_dialog, _files.import_dialog, _panel, _help, _mode_select, _status]:
		EdUi.apply_theme(c as Control)


func _make_tools() -> void:
	_object_tool = ObjectTool.new()
	_water_tool  = WaterTool.new()
	_chunk_tool  = ChunkTool.new()
	_prop_tool   = PropTool.new()
	_biome_tool  = BiomeTool.new()
	_wall_tool   = WallTool.new()
	_spawn_tool  = SpawnTool.new()
	_cell_tool   = CellTool.new()
	_entity_tool = EntityTool.new()
	_mode_tools = {
		MODE_CHUNK: _chunk_tool, MODE_WATER: _water_tool, MODE_BIOME: _biome_tool,
		MODE_PROP: _prop_tool, MODE_WALL: _wall_tool, MODE_SPAWN: _spawn_tool,
		MODE_CELLS: _cell_tool, MODE_ENTITY: _entity_tool,
	}
	for t in _tools():
		t.ed = self
		add_child(t)


func _tools() -> Array:
	return [_object_tool, _water_tool, _chunk_tool, _prop_tool, _biome_tool, _wall_tool, _spawn_tool, _cell_tool, _entity_tool]


# The tool that owns `place_type`: a MODE_* sentinel's tool, or the object
# tool for an object-type id.
func _tool_for(place_type: int) -> PlaceTool:
	return _mode_tools.get(place_type, _object_tool) as PlaceTool


func _active_tool() -> PlaceTool:
	return _tool_for(_place_type)


# First thing shown on launch: choose between the terrain/object editor and
# the read-only talent tree graph viewer.
func _build_mode_select(ui: CanvasLayer) -> Panel:
	var vbox := EdUi.dialog_panel(ui, "What do you want to open?", Vector2(300, 250), 14)
	var panel := EdUi.dialog_of(vbox)
	vbox.add_theme_constant_override("separation", 16)
	var buttons := [
		["World Editor", func():
			panel.visible = false
			_world_editor_entered = true
			_files.open_dialog()],
		["New World", func():
			panel.visible = false
			_world_editor_entered = true
			_files.show_new_dialog()],
		["Talent Tree", _open_talent_tree],
	]
	for b in buttons:
		var btn := EdUi.button(vbox, b[0] as String, b[1] as Callable)
		btn.custom_minimum_size = Vector2(0, 40)
	panel.visible = true
	return panel


func _open_talent_tree() -> void:
	_mode_select.visible = false
	if _talent_tree_view == null:
		_talent_tree_view = load("res://world_editor/talent_tree_view.gd").new()
		add_child(_talent_tree_view)
		_talent_tree_view.closed.connect(func():
			_mode_select.visible = true
		)
		_talent_tree_view.open(EdFiles.stone_gaze_path("build/talents.json"))
	else:
		_talent_tree_view.visible = true


# ── The open world ───────────────────────────────────────────────────────────

# Makes `wd` (just loaded from `path`, or new with path "") the open world:
# every part rebuilds what it derives from it, undo starts empty and the
# world counts as saved.
func _set_world(wd: EditorWorldData, path: String) -> void:
	_wd = wd
	_world_path = path
	_respawn_world()
	for t in _tools():
		t.on_world_loaded()
	_terrain_mode.on_world_loaded()
	_cave_mode.on_world_loaded()
	_panel.menu_open = false  # opened from the File page: go back to the tool page
	# After the tools: on_world_loaded may tidy data (e.g. re-point moved prop
	# paths), which is part of the loaded state, not an edit.
	_undo.clear()
	_undo.mark_saved()
	frame_world()


# The open world was rewritten in place (fragment import): rebuild what it
# shows; old undo steps no longer apply and the change has no undo itself.
func _world_rewritten() -> void:
	_respawn_world()
	for t in _tools():
		t.on_world_changed()
	_undo.clear()
	_undo.mark_dirty()


# (Re)builds everything the world shows: the terrain's streaming state, the
# grid overlay and the walls/water/objects sets.
func _respawn_world() -> void:
	for child in _terrain.get_children():
		child.queue_free()
	_wd.spawn_into(_terrain)
	_build_grid()
	_rebuild_walls()
	_rebuild_water()
	_rebuild_objects()


func frame_world() -> void:
	_cam.frame_world(_wd)


func _rebuild_water() -> void:
	_water_aoi.invalidate()


func _rebuild_walls() -> void:
	_walls_aoi.invalidate()


func _rebuild_objects() -> void:
	_objects_aoi.invalidate()


# A static object (types from EdTypeTables).
func _build_object(d: Dictionary, _i: int, holder: Node3D) -> void:
	var id   := d.type as int
	var node := _types.instantiate_object(id)
	if node == null: return
	node.position = Vector3(d.x, _wd.object_base(d), d.z)
	# Same as gaze_client: the model scales with its collider
	node.scale    = node.scale * _types.object_scale(id, d.radius as float)
	PlaceTool.disable_collision(node)
	holder.add_child(node)


func _build_grid() -> void:
	var size  := _wd.world_size()
	var plane := PlaneMesh.new()
	plane.size = size

	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix;
uniform float cell_size;
uniform float chunk_size;
varying vec3 world_pos;
void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	vec2 p = world_pos.xz;
	vec2 cell_f  = abs(fract(p / cell_size  - 0.5) - 0.5) / fwidth(p / cell_size);
	vec2 chunk_f = abs(fract(p / chunk_size - 0.5) - 0.5) / fwidth(p / chunk_size);
	float cell_line  = 1.0 - clamp(min(cell_f.x,  cell_f.y),  0.0, 1.0);
	float chunk_line = 1.0 - clamp(min(chunk_f.x, chunk_f.y), 0.0, 1.0);
	float a = max(cell_line * 0.35, chunk_line * 0.85);
	if (a < 0.01) discard;
	ALBEDO = mix(vec3(0.55), vec3(1.0, 0.8, 0.2), chunk_line);
	ALPHA  = a;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("cell_size",  _wd.cell_size)
	mat.set_shader_parameter("chunk_size", _wd.chunk_span())

	var mi := MeshInstance3D.new()
	mi.mesh              = plane
	mi.material_override = mat
	mi.position          = Vector3(_wd.world_ox + size.x * 0.5, 0.05, _wd.world_oz + size.y * 0.5)
	mi.visible           = grid_visible
	_terrain.add_child(mi)
	_grid_mi = mi


# F2 / the toolbar's # button: shows or hides the grid overlay; remembered
# between sessions.
func toggle_grid() -> void:
	grid_visible = not grid_visible
	if is_instance_valid(_grid_mi):
		_grid_mi.visible = grid_visible
	var cfg := ConfigFile.new()
	cfg.load(VIEW_CFG)
	cfg.set_value("view", "grid", grid_visible)
	cfg.save(VIEW_CFG)
	_set_status("Grid " + ("on" if grid_visible else "off"))


static func _load_grid_visible() -> bool:
	var cfg := ConfigFile.new()
	if cfg.load(VIEW_CFG) != OK: return true
	return cfg.get_value("view", "grid", true) as bool


# ── Input routing ────────────────────────────────────────────────────────────
# Keyboard: commands are polled (camera, terrain brushes) or read from
# _unhandled_input, so they work wherever the cursor is; only a focused text
# field keeps keys (see _typing), and nothing else in the side panel can take
# focus (EdSidePanel's key-focus rule). Space is not a UI accept key (see
# _ready).
# Mouse: the GUI gets first pick, so clicks/wheel over the panel or a dialog
# never reach _unhandled_input; _process stops tools' per-frame work
# (preview, held-LMB painting) while mouse_over_ui(), and a press that slides
# onto the UI is ended there (_release_lmb_to_ui).

# True while a text field (LineEdit, TextEdit, or a SpinBox's inner LineEdit)
# has keyboard focus. Keys typed there belong to the field, so everything
# that polls the keyboard directly (camera WASD/Space/Shift, terrain
# E/Q/F/X/G/N, Tab, the prop tool's held Delete) must stand down.
func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit


# True while the cursor is over editor UI (side panel, dialogs, help, an
# open dropdown or file dialog) rather than the 3D view. Never true while
# RMB-looking (the cursor is captured).
func mouse_over_ui() -> bool:
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED: return false
	var vp := get_viewport()
	if vp.gui_get_hovered_control() != null: return true
	var m := vp.get_mouse_position()
	for w in vp.get_embedded_subwindows():
		if w.visible and Rect2(Vector2(w.position), Vector2(w.size)).has_point(m): return true
	return false


# LMB went down over the 3D view and the cursor has now slid onto the UI:
# end the press there. An open drag (wall, water, spawner rect, entity move)
# is cancelled rather than finished under the panel; strokes (cell paint,
# prop scatter) just stop. The real release, over the UI, never reaches
# _unhandled_input.
func _release_lmb_to_ui() -> void:
	_lmb = false
	_undo.note_release()
	if _mode != "place" or _wd == null: return
	var t := _active_tool()
	var msg := t.cancel() if t.is_dragging() else ""
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = false
	ev.position = get_viewport().get_mouse_position()
	t.on_lmb(false, ev)
	if msg != "": _set_status(msg)


func _input(event: InputEvent) -> void:
	# Any release may end an edit (click, drag, held key, field edit) — let
	# _process commit snapshot-diff undo steps once nothing is held.
	if (event is InputEventMouseButton or event is InputEventKey) and not event.pressed:
		_undo.note_release()
	# Clicking any other control (a button, a list, ...) hands the keyboard
	# back from a text field, same as clicking the 3D view does.
	if event is InputEventMouseButton and event.pressed and _typing() \
			and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		var f := get_viewport().gui_get_focus_owner()
		var h := get_viewport().gui_get_hovered_control()
		if h != null and h != f and not f.is_ancestor_of(h) and not h.is_ancestor_of(f):
			get_viewport().gui_release_focus()
	if event is InputEventKey and event.pressed and not event.echo and _dialog_key(event):
		get_viewport().set_input_as_handled()
		return
	# Esc while typing just leaves the field — it must not also open the menu
	# or cancel a tool action.
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE and _typing():
		get_viewport().gui_release_focus()
		get_viewport().set_input_as_handled()
		return
	# Intercept Tab before Godot's GUI focus navigation (ui_focus_next/prev) can
	# consume it, otherwise clicking a focusable control in a side panel steals
	# Tab for focus-cycling instead of toggling terrain/place mode. While typing,
	# Tab is left to the field.
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_TAB and not _any_dialog_open() and not _typing():
		_mode = { "terrain": "cave", "cave": "place" }.get(_mode, "terrain")
		_panel.menu_open = false
		_panel.user_visible = true
		_set_status("Mode: " + _mode)
		get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	# Not every control consumes every button (a Button lets the wheel
	# through, so over a page that doesn't scroll it resized the brush):
	# presses over the UI never reach the 3D view, whatever the control.
	if event is InputEventMouseButton and event.pressed and mouse_over_ui():
		return
	if _files.picking and event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		_files.pick_chunk(_cam.raycast(event.position).get("collider"))
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseButton:
		if not event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			return
		# A click in the 3D view hands the keyboard back from any panel field,
		# otherwise the shortcuts stay dead until the field is clicked away.
		if event.pressed and _typing():
			get_viewport().gui_release_focus()
		match event.button_index:
			MOUSE_BUTTON_RIGHT:
				_rmb = event.pressed
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _rmb else Input.MOUSE_MODE_VISIBLE
			MOUSE_BUTTON_LEFT:
				_lmb = event.pressed
				if _mode == "place" and _wd != null and not _rmb and not _any_dialog_open():
					_active_tool().on_lmb(event.pressed, event)
				elif _mode == "terrain" and _wd != null and event.pressed and not _rmb and not _any_dialog_open():
					_terrain_mode.on_lmb_press(event)
				elif _mode == "cave" and _wd != null and event.pressed and not _rmb and not _any_dialog_open():
					_cave_mode.on_lmb_press(event)
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				var dir := 1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1
				if _mode == "place":
					_active_tool().on_scroll(dir)
				elif _mode == "cave":
					_cave_mode.on_scroll(dir)
				else:
					_terrain_mode.step_brush_radius(dir)

	if event is InputEventMouseMotion and _rmb:
		_cam.look(event.relative)

	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			var cancelled: String = _active_tool().cancel() if _mode == "place" else _cave_mode.cancel() if _mode == "cave" else _terrain_mode.cancel()
			if _files.picking:
				_files.cancel_picking()
			elif cancelled != "":
				_set_status(cancelled)
			else:
				_panel.user_visible = not _panel.user_visible
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_F1:
			_help.toggle()
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_F2:
			toggle_grid()
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_N and event.ctrl_pressed:
			_files.show_new_dialog()
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_S and event.ctrl_pressed and event.shift_pressed:
			_files.save_as_dialog()
			get_viewport().set_input_as_handled()
		elif event.keycode == KEY_S and event.ctrl_pressed:
			_files.save_or_prompt()
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_Z and event.ctrl_pressed:
			_undo.undo_redo(event.shift_pressed)
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_Y and event.ctrl_pressed:
			_undo.undo_redo(true)
			get_viewport().set_input_as_handled()
		if event.keycode == KEY_O and event.ctrl_pressed:
			_files.open_dialog()
			get_viewport().set_input_as_handled()
		if _mode == "place":
			# Number keys pick a place mode; the status line's hint then shows
			# that tool's current settings.
			var pick: Array = []
			for row in _place_picks():
				if (row[0] as Array).has(event.keycode): pick = row
			if not pick.is_empty():
				_place_type = pick[1]
				_panel.menu_open = false
				_set_status(pick[2])
			elif event.keycode == KEY_DELETE and _wd != null:
				_active_tool().on_delete(event, _cam.cursor_hit())
			elif _wd != null and _active_tool().on_key(event):
				get_viewport().set_input_as_handled()
		elif _mode == "cave":
			_cave_mode.on_key(event)
		else:
			_terrain_mode.on_key(event)


func _any_dialog_open() -> bool:
	return (_help != null and _help.visible) or \
		   (_files != null and (_files.new_dialog.visible or _files.import_dialog.visible)) or \
		   (_mode_select != null and _mode_select.visible) or \
		   (_talent_tree_view != null and _talent_tree_view.visible)


func _process(delta: float) -> void:
	if _wd != null:
		_wd.update_streaming(_cam.pos, TERRAIN_STREAM_RADIUS, 1)
		get_tree().call_group(AoiSet.GROUP, "update_center", _cam.pos)
	_panel.sync()
	var dialogs_open := _any_dialog_open()
	var typing := _typing()
	if not dialogs_open and not typing:
		_cam.fly(delta)
	_cam.apply()
	var mouse := get_viewport().get_mouse_position()
	var over_ui := mouse_over_ui()
	if over_ui and _lmb and not _rmb:
		_release_lmb_to_ui()
	_sync_status()
	if _wd == null: return
	_terrain_mode.update_cursor(mouse, over_ui)
	# Over the UI no tool runs: the switch to null deactivates the current
	# one (preview hidden, stroke ended); update() resumes back in 3D.
	var tool: PlaceTool = _active_tool() if _mode == "place" and not over_ui else null
	if tool != _current_tool:
		if _current_tool: _current_tool.deactivate()
		_current_tool = tool
	if _mode == "place":
		var hit := _cam.raycast_or_plane(mouse)
		if tool:
			tool.update(delta, mouse, hit)
		_active_tool().held_keys(delta, hit)
	_undo.commit_when_idle(_lmb or typing or Input.is_key_pressed(KEY_DELETE)
		or (tool != null and tool.is_dragging()))
	_cave_mode.process(delta, mouse, over_ui, dialogs_open, typing)  # before terrain: it holds the shared undo stroke
	_terrain_mode.process(delta, mouse, over_ui, dialogs_open, typing)


# ── Status ───────────────────────────────────────────────────────────────────

# The status message. The dimmed line under it (mode + the current tool's
# settings) is derived state, refreshed every frame by _sync_status, so it
# follows any switch (panel, Tab, number keys) and any setting change.
func _set_status(text: String) -> void:
	_status_msg = text
	_sync_status()


func _status_hint() -> String:
	if _wd == null: return ""
	var hint := "%s mode  —  [F1] shortcuts  [Esc] panel  [Tab] switch mode\n" % _mode.capitalize()
	return hint + (_terrain_mode.status_hint() if _mode == "terrain" else _cave_mode.status_hint() if _mode == "cave" else _active_tool().status_hint())


# Shows the status, as wide as its text but never under the side panel.
func _sync_status() -> void:
	if _status == null: return
	_status.show_status(_status_msg, _status_hint())
	var avail := get_viewport().get_visible_rect().size.x - 30.0
	if _panel != null and _panel.visible: avail -= _panel.width
	_status.fit(avail)


# ── Side panel pages ─────────────────────────────────────────────────────────

# The pages, in nav order. `build` fills the page, `sync` (optional) runs
# every frame while it shows; a place page has its `tool` (whose
# page_description() overrides `desc`) and `place`, the _place_type its nav
# button picks. The number keys come from _place_picks() and are shown on
# the nav buttons. To add a place page: a MODE_* constant, the tool in
# _make_tools, a row here and one in _place_picks().
func _page_defs() -> Array:
	var defs := [
		{ "id": "file", "title": "File", "group": "",
			"desc": "Open, save, import and update worlds.",
			"build": _files.build_page, "sync": _files.sync_page },
		{ "id": "terrain", "title": "Terrain", "group": "",
			"desc": "Sculpt the ground: heights, holes, caves, ocean chunks.",
			"build": _terrain_mode.build_page, "sync": _terrain_mode.sync_page },
		{ "id": "cave", "title": "Cave", "group": "",
			"desc": "Dig tunnels and caves under the ground.",
			"build": _cave_mode.build_page, "sync": _cave_mode.sync_page },
	]
	for p in [
		["objects", "Objects", _object_tool, 0, "Static objects from object_types.json."],
		["water", "Water", _water_tool, MODE_WATER, "Lakes, rivers and waterfalls."],
		["props", "Props", _prop_tool, MODE_PROP, "Scatter or place props and nature."],
		["biomes", "Biomes", _biome_tool, MODE_BIOME, "Define biomes and paint them onto chunks."],
		["chunks", "Chunks", _chunk_tool, MODE_CHUNK, "Add chunks around the world."],
		["walls", "Walls", _wall_tool, MODE_WALL, "Walls, ramps, ladders and openings."],
		["spawns", "Spawns", _spawn_tool, MODE_SPAWN, "Monster spawners."],
		["paint", "Paint", _cell_tool, MODE_CELLS, "Per-cell terrain textures (client only)."],
		["entities", "Entities", _entity_tool, MODE_ENTITY, "Chests and other world entities."],
	]:
		var tool := p[2] as PlaceTool
		defs.append({ "id": p[0], "title": p[1], "group": "Place", "tool": tool, "place": p[3], "desc": p[4],
			"build": tool.build_page, "sync": tool.sync_page })
	return defs


# ── Dialog keys, place picks ─────────────────────────────────────────────────

# Enter confirms and Esc cancels whichever dialog is up. Runs from _input,
# ahead of the fields, so it works while typing; Enter on a focused button
# is left to that button. Returns whether the key was used.
func _dialog_key(event: InputEventKey) -> bool:
	var enter := event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER
	if not enter and event.keycode != KEY_ESCAPE: return false
	for panel in _dialog_keys:
		if not (panel as Control).visible: continue
		var actions: Array = _dialog_keys[panel]
		if event.keycode == KEY_ESCAPE:
			get_viewport().gui_release_focus()
			(actions[1] as Callable).call()
			return true
		if get_viewport().gui_get_focus_owner() is BaseButton: return false
		if (actions[0] as Callable).is_valid():
			get_viewport().gui_release_focus()
			(actions[0] as Callable).call()
			return true
		return false
	return false


# Number keys in place mode: [[keycodes], place type, status text]. Shared by
# the key handler, the nav buttons and the help overlay so they can't
# disagree. Keys 1 and 2 are the first two object types in object_types.json.
func _place_picks() -> Array:
	return [
		[[KEY_1], 0, "Object: " + _types.object_name(0)],
		[[KEY_2], 1, "Object: " + _types.object_name(1)],
		[[KEY_3], MODE_CHUNK, "Chunk add"],
		[[KEY_4], MODE_WATER, "Water"],
		[[KEY_5, KEY_B], MODE_BIOME, "Biome paint"],
		[[KEY_6], MODE_PROP, "Prop paint"],
		[[KEY_7], MODE_WALL, "Walls"],
		[[KEY_8], MODE_SPAWN, "Spawners"],
		[[KEY_9], MODE_CELLS, "Cell texture paint"],
		[[KEY_0], MODE_ENTITY, "Entities"],
	]
