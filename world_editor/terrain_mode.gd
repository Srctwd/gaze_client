class_name EdTerrainMode
extends Node3D

# Terrain mode ([Tab]): sculpting brushes, vertex selection, cave / ocean
# chunks, terrain undo strokes, the brush cursor and the Terrain page.
# main.gd routes input here (on_lmb_press, on_scroll, on_key, cancel) and
# calls process() / update_cursor() every frame; everything else about the
# terrain (the data, streaming) lives in EditorWorldData.
#
# Keys, polled while held over the 3D view or the panel (not while typing):
#   [E]/[Q] raise/lower (Ctrl: 5%)  [F] smooth  [X] hole (Ctrl: one vertex,
#   Alt: a cell)  [G] fill  [N] snap layers  [Alt+N]/[Ctrl+Alt+N] glue/unglue
# Pressed: [C] cave chunk  [O] ocean chunk  [P]/[H] cycle layer.

var ed: WorldEditor

var brush_r := 1.0
var brush_str := 30.0
var layer := "h1"
var water_height := 0.0      # Y of the water sheet [O] puts on an ocean chunk (also on the Water page)
var last_hit := Vector3.ZERO # ground point last under the cursor in the 3D view (the page's Chunk section acts on it)
var last_hit_valid := false

var hold_stroke := false     # the cave page is mid-stroke: keep the open undo stroke (EdCaveMode)
var _snap_key_done := false  # one snap per N press — re-armed when N is released
# Vertex selection: LMB picks the nearest vertex of the current layer,
# Ctrl+LMB (click or drag) adds every vertex under the brush. The page's
# Height field then sets all of them to an exact value. Keyed by
# Vector2(x, z) world position; cleared on Esc or a layer change.
var _sel_verts: Dictionary = {}
# Ctrl+LMB stroke mode, decided on press: true when the press landed on an
# already-selected vertex, so the stroke removes instead of adds.
var _sel_removing := false
# Open undo stroke: {"chunks": {grid key: state before}}, null between strokes.
var _stroke: Variant = null

# Cursor: the brush ring (both modes) and markers on the vertices it touches.
var _ring: ImmediateMesh
var _ring_mat: StandardMaterial3D
var _brush_verts: MultiMeshInstance3D  # white: what the brush will touch
var _sel_markers: MultiMeshInstance3D  # red: the selection

# Page widgets (null until build_page).
var _radius_edit: LineEdit
var _strength_edit: LineEdit
var _water_y_edit: LineEdit
var _layer_label: Label
var _sel_label: Label
var _sel_height: LineEdit
var _sel_buttons: Array[Button] = []
var _chunk_info: Label

const RING_TERRAIN := Color(1.0, 0.9, 0.1)
const RING_PLACE := Color(0.2, 1.0, 0.3)

# "h3 — level 1 floor": a sheet name and what it is.
static func describe_sheet(layer: String) -> String:
	var k := EditorWorldData.sheet_index(layer)
	if k <= 0: return "h1 — surface"
	var level := (k + 1) / 2
	return "%s — level %d %s" % [layer, level, "ceiling" if EditorWorldData.is_ceiling_sheet(k) else "floor"]


# What N snaps `layer` onto (see EditorWorldData._snap_value).
static func snap_target(layer: String) -> String:
	var k := EditorWorldData.sheet_index(layer)
	if k == 0: return "h2"
	if EditorWorldData.is_ceiling_sheet(k): return EditorWorldData.sheet_name(k - 1)
	return "%s/%s" % [EditorWorldData.sheet_name(k - 1), EditorWorldData.sheet_name(k - 2)]


func _init(editor: WorldEditor) -> void:
	ed = editor


func _ready() -> void:
	_ring = ImmediateMesh.new()
	_ring_mat = PlaceTool.flat_mat(RING_TERRAIN, true, false)
	var ring := MeshInstance3D.new()
	ring.mesh = _ring
	ring.material_override = _ring_mat
	add_child(ring)
	# Cave sheets sit under h1 — the markers still show which ones are hit.
	_brush_verts = _vertex_markers(Color(1.0, 1.0, 1.0))
	_sel_markers = _vertex_markers(Color(1.0, 0.2, 0.2))


func _vertex_markers(color: Color) -> MultiMeshInstance3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = color
	mat.no_depth_test = true
	var sp := SphereMesh.new()
	sp.radial_segments = 6
	sp.rings = 3
	sp.surface_set_material(0, mat)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = sp
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	add_child(mmi)
	return mmi


# ── Per frame ────────────────────────────────────────────────────────────────

func _wd() -> EditorWorldData:
	return ed._wd


# Held keys apply the brushes; the open stroke ends once none is held (or
# typing, a dialog or place mode took over). Runs only with a world open.
func process(delta: float, mouse: Vector2, over_ui: bool, dialogs_open: bool, typing: bool) -> void:
	var active := ed._mode == "terrain"
	if active and not over_ui:
		last_hit = ed._cam.raycast_or_plane(mouse)
		last_hit_valid = true
	var keys := active and not dialogs_open and not typing
	if keys:
		_apply_held_keys(delta, mouse)
	var stroke_keys := keys and (Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_Q)
		or Input.is_key_pressed(KEY_F) or Input.is_key_pressed(KEY_X)
		or Input.is_key_pressed(KEY_G) or Input.is_key_pressed(KEY_N))
	if not stroke_keys and not hold_stroke:
		end_stroke()
	_update_selection_markers()


func _apply_held_keys(delta: float, mouse: Vector2) -> void:
	var fine := Input.is_key_pressed(KEY_CTRL)
	# LMB selects vertices (select_vertices); painting is on the keys.
	# Ctrl+LMB drag keeps adding whatever the brush passes over.
	if not Input.is_key_pressed(KEY_N): _snap_key_done = false
	if ed._lmb and not ed._rmb and Input.is_key_pressed(KEY_CTRL):
		_select_vertices(mouse, true)
	# With a vertex selection, E/Q move only the selected vertices (all by
	# the same amount); otherwise they paint under the brush. The other
	# brushes (F/X/G/N) stay brush-driven but only touch selected vertices —
	# see EditorWorldData.vertex_mask.
	var eq := 1.0 if Input.is_key_pressed(KEY_E) else (-1.0 if Input.is_key_pressed(KEY_Q) else 0.0)
	if eq != 0.0 and not _sel_verts.is_empty():
		_raise_selection(eq * brush_str * (0.05 if fine else 1.0) * delta)
	elif eq != 0.0:
		_raise_brush(mouse, eq * brush_str * (0.05 if fine else 1.0) * delta)
	if Input.is_key_pressed(KEY_F):
		_smooth(mouse, delta)
	if Input.is_key_pressed(KEY_X):
		_hole(mouse)
	if Input.is_key_pressed(KEY_G):
		_fill(mouse)
	if Input.is_key_pressed(KEY_N) and Input.is_key_pressed(KEY_ALT):
		_glue(ed._cam.raycast_or_plane(mouse), not fine)
	elif Input.is_key_pressed(KEY_N) and not _snap_key_done:
		_snap_key_done = true
		_snap()


# The ring under the cursor (terrain: the brush; place mode: the active
# tool's brush_radius(), none when its preview shows the footprint) and, in
# terrain mode, markers on the vertices the brush would touch.
func update_cursor(mouse: Vector2, over_ui: bool) -> void:
	_ring.clear_surfaces()
	var mm := _brush_verts.multimesh
	if over_ui or ed._mode == "cave":  # the cave page draws its own brush
		mm.instance_count = 0
		return
	var hit := ed._cam.raycast_or_plane(mouse)
	var terrain := ed._mode == "terrain"
	var radius := brush_r if terrain else ed._active_tool().brush_radius()
	_ring_mat.albedo_color = RING_TERRAIN if terrain else RING_PLACE
	if radius > 0.0:
		_ring.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _ring_mat)
		const SEGS := 48
		for i in range(SEGS + 1):
			var a := float(i) / SEGS * TAU
			var px := hit.x + cos(a) * radius
			var pz := hit.z + sin(a) * radius
			_ring.surface_add_vertex(Vector3(px, _wd()._get_height_at(px, pz) + 0.15, pz))
		_ring.surface_end()
	if not terrain or ed._any_dialog_open():
		mm.instance_count = 0
		return
	var t := _brush_target(hit)
	_place_markers(_brush_verts, _wd().brush_vertex_positions(t.x, t.z, t.y, layer), minf(_wd().cell_size * 0.06, 0.2))


# Red markers on the selected vertices, at their current heights (so they
# follow E/Q edits too). Hidden outside terrain mode.
func _update_selection_markers() -> void:
	if ed._mode != "terrain" or _sel_verts.is_empty():
		if _sel_markers.multimesh.instance_count != 0: _sel_markers.multimesh.instance_count = 0
		return
	var pts := PackedVector3Array()
	for k in _sel_verts:
		var v := _wd().nearest_vertex((k as Vector2).x, (k as Vector2).y, layer)
		if is_nan(v.y): v.y = -10000.0  # holed since it was picked — park the marker out of sight
		pts.append(v)
	_place_markers(_sel_markers, pts, minf(_wd().cell_size * 0.08, 0.25))


func _place_markers(mmi: MultiMeshInstance3D, pts: PackedVector3Array, radius: float) -> void:
	var mm := mmi.multimesh
	var sp := mm.mesh as SphereMesh
	if not is_equal_approx(sp.radius, radius):
		sp.radius = radius
		sp.height = radius * 2.0
	# Resizing reallocates the buffer — only when the count really changes.
	if mm.instance_count != pts.size(): mm.instance_count = pts.size()
	for j in range(pts.size()):
		mm.set_instance_transform(j, Transform3D(Basis.IDENTITY, pts[j]))


# ── Input (routed by main.gd) ────────────────────────────────────────────────

# LMB pressed over the 3D view: pick / toggle a vertex (Ctrl: add under the brush).
func on_lmb_press(event: InputEventMouseButton) -> void:
	_select_vertices(event.position, event.ctrl_pressed, true)


# Same steps as the mouse wheel (and the page's −/+ buttons).
func step_brush_radius(dir: int) -> void:
	if dir > 0:
		brush_r = clampf(brush_r + (0.1 if brush_r < 0.95 else 0.5), 0.1, 30.0)
	else:
		brush_r = clampf(brush_r - (0.1 if brush_r < 1.05 else 0.5), 0.1, 30.0)
	ed._set_status("Brush radius: %.1f" % brush_r)


# [C], [O] (not Ctrl+O), [L] / [Shift+L] and [P]/[H] (Shift: back), pressed in terrain mode.
func on_key(event: InputEventKey) -> void:
	if event.keycode == KEY_C and _wd() != null:
		toggle_cave_at(ed._cam.cursor_hit())
	if event.keycode == KEY_O and not event.ctrl_pressed and _wd() != null:
		toggle_ocean_at(ed._cam.cursor_hit())
	if event.keycode == KEY_L and _wd() != null:
		if event.shift_pressed: remove_level_at(ed._cam.cursor_hit())
		else: add_level_at(ed._cam.cursor_hit())
	if event.keycode == KEY_P or event.keycode == KEY_H:
		step_layer(-1 if event.shift_pressed else 1)


# Next (dir 1) or previous sheet, wrapping over every sheet the world has.
func step_layer(dir: int) -> void:
	var n := _wd().most_sheets() if _wd() != null else 1
	set_layer(EditorWorldData.sheet_name(posmod(EditorWorldData.sheet_index(layer) + dir, n)))


func set_layer(l: String) -> void:
	layer = l
	clear_vertex_selection()
	ed._set_status("Layer: " + describe_sheet(layer))


# Esc: drops the vertex selection. Returns a status message, "" when there
# was nothing to cancel.
func cancel() -> String:
	if _sel_verts.is_empty(): return ""
	clear_vertex_selection()
	return "Vertex selection cleared"


func status_hint() -> String:
	return "layer %s  brush %.2f  strength %.0f  —  [E/Q] raise/lower  [F] smooth  [X] hole  [Scroll] brush" % [layer, brush_r, brush_str]


func on_world_loaded() -> void:
	clear_vertex_selection()
	last_hit_valid = false
	if _wd() != null and EditorWorldData.sheet_index(layer) >= _wd().most_sheets(): layer = "h1"


# ── Brushes ──────────────────────────────────────────────────────────────────

# Where the terrain brush actually lands, as (x, radius, z). A radius under
# half a cell snaps to the nearest vertex — single-vertex mode. The hole tool
# also has Ctrl = nearest vertex and Alt = the cell's 4 corners (the mesh drops
# every quad touching a removed vertex, so those open 2x2 and 3x3 cells), and
# Alt+N glue never goes below the half-diagonal so it always catches a vertex.
func _brush_target(hit: Vector3) -> Vector3:
	var wd := _wd()
	var cs := wd.cell_size
	var vx := wd.world_ox + roundf((hit.x - wd.world_ox) / cs) * cs
	var vz := wd.world_oz + roundf((hit.z - wd.world_oz) / cs) * cs
	var holing := Input.is_key_pressed(KEY_X)
	if holing and Input.is_key_pressed(KEY_CTRL):
		return Vector3(vx, cs * 0.25, vz)
	if holing and Input.is_key_pressed(KEY_ALT):
		var mx := wd.world_ox + (floorf((hit.x - wd.world_ox) / cs) + 0.5) * cs
		var mz := wd.world_oz + (floorf((hit.z - wd.world_oz) / cs) + 0.5) * cs
		return Vector3(mx, cs * 0.75, mz)
	var r := brush_r
	if r < cs * 0.5:
		return Vector3(vx, r, vz)
	if Input.is_key_pressed(KEY_N) and Input.is_key_pressed(KEY_ALT):
		r = maxf(r, cs * 0.75)
	return Vector3(hit.x, r, hit.z)


# The brush target on the terrain under `mouse` (a physics hit only — the
# y = 0 plane doesn't count), backed up for undo; null when nothing is hit.
func _target_on_terrain(mouse: Vector2) -> Variant:
	var hit := ed._cam.raycast(mouse)
	if hit.is_empty(): return null
	var t := _brush_target(hit.position as Vector3)
	touch(t.x, t.z, t.y)
	return t


func _raise_brush(mouse: Vector2, amount: float) -> void:
	var t: Variant = _target_on_terrain(mouse)
	if t == null: return
	_wd().raise_brush((t as Vector3).x, (t as Vector3).z, (t as Vector3).y, amount, layer)


func _smooth(mouse: Vector2, delta: float) -> void:
	var t: Variant = _target_on_terrain(mouse)
	if t == null: return
	_wd().smooth_brush((t as Vector3).x, (t as Vector3).z, (t as Vector3).y, delta * 15.0, layer)


func _hole(mouse: Vector2) -> void:
	var t: Variant = _target_on_terrain(mouse)
	if t == null: return
	_wd().hole_brush((t as Vector3).x, (t as Vector3).z, (t as Vector3).y, layer)


# Fill also works over a hole (nothing to hit there): the y = 0 plane counts.
func _fill(mouse: Vector2) -> void:
	var t := _brush_target(ed._cam.raycast_or_plane(mouse))
	touch(t.x, t.z, t.y)
	_wd().fill_brush(t.x, t.z, t.y, layer)


# Alt+N: glue the pairs under the brush that the layer belongs to (h1/h2,
# h3/h4, ...: a surface or floor and the ceiling under it) so they move
# together (cave entrances); + Ctrl unglues. In memory only — gone on restart.
func _glue(hit: Vector3, on: bool) -> void:
	var k := EditorWorldData.sheet_index(layer)
	var upper := k - 1 if EditorWorldData.is_ceiling_sheet(k) else k
	var t := _brush_target(hit)
	touch(t.x, t.z, maxf(t.y, _wd().cell_size * 0.75))
	var n := _wd().glue_brush(t.x, t.z, t.y, layer, on)
	if n > 0:
		ed._set_status("%s %d %s/%s pair(s)" % ["Glued" if on else "Unglued", n,
			EditorWorldData.sheet_name(upper), EditorWorldData.sheet_name(upper + 1)])


# N: snap the current layer onto the one it pairs with (h1 <-> h2, a ceiling
# onto the sheet over it, a floor onto the first solid sheet over it). With a vertex selection it snaps every selected
# vertex, wherever the cursor is (like E/Q); otherwise the vertices under the
# brush. Only cave chunks have layers to snap between.
func _snap() -> void:
	if _sel_verts.is_empty():
		var t := _brush_target(ed._cam.cursor_hit())
		touch(t.x, t.z, t.y)
		_wd().snap_brush(t.x, t.z, t.y, layer)
		return
	var pts := _touch_selection()
	var n := _wd().snap_vertices(pts, layer)
	end_stroke()
	if n == 0:
		ed._set_status("Snap: nothing to snap (%s) — only cave chunks have layers to snap between" % layer)
		return
	ed._set_status("Snapped %d of %d selected vertices (%s → %s)" % [n, pts.size(), layer, snap_target(layer)])
	_show_selection_height()


# ── Chunk kinds ──────────────────────────────────────────────────────────────

# [C]: the chunk at `hit` becomes a cave chunk (one level: h2/h3), or a cave
# chunk reverts to biome (every level gone). Also the Terrain page's "Toggle cave" button.
func toggle_cave_at(hit: Vector3) -> void:
	touch(hit.x, hit.z, 0.0)
	if EditorWorldData.is_cave_type(_wd().get_chunk_type(hit.x, hit.z)):
		_wd().revert_cave_chunk(hit.x, hit.z)
		layer = "h1"
		clear_vertex_selection()
		ed._set_status("Chunk reverted to biome (cave levels cleared)")
	else:
		_wd().make_cave_chunk(hit.x, hit.z)
		ed._set_status("Chunk promoted to cave (P/H to edit h3)")
	end_stroke()


# [L]: adds a cave level under the chunk's lowest one (the chunk becomes a
# cave first), 3 m and 8 m under its lowest floor. [Shift+L] removes the lowest.
func add_level_at(hit: Vector3) -> void:
	touch(hit.x, hit.z, 0.0)
	var n := _wd().add_cave_level(hit.x, hit.z)
	end_stroke()
	if n == 0:
		ed._set_status("No level added (outside the world, or already %d levels)" % EditorWorldData.MAX_CAVE_LEVELS)
		return
	ed._set_status("Chunk now has %d cave level(s): %s / %s are the new one" % [n,
		EditorWorldData.sheet_name(2 * n - 1), EditorWorldData.sheet_name(2 * n)])


func remove_level_at(hit: Vector3) -> void:
	touch(hit.x, hit.z, 0.0)
	var n := _wd().remove_cave_level(hit.x, hit.z)
	end_stroke()
	if n < 0:
		ed._set_status("Not a cave chunk: no level to remove")
		return
	if EditorWorldData.sheet_index(layer) >= _wd().most_sheets(): set_layer("h1")
	ed._set_status("Chunk has %d cave level(s) left" % n if n > 0 else "Chunk reverted to biome (last cave level removed)")


# [O]: the chunk at `hit` becomes ocean (a water sheet at water_height) or
# stops being ocean. Also the Terrain page's "Toggle ocean" button.
func toggle_ocean_at(hit: Vector3) -> void:
	touch(hit.x, hit.z, 0.0)
	if _wd().toggle_ocean_chunk(hit.x, hit.z, water_height):
		ed._set_status("Chunk is now ocean (water sheet at y=%.2f)" % water_height)
	else:
		ed._set_status("Chunk is no longer ocean (water sheet removed)")
	end_stroke()
	ed._rebuild_water()


# Runs a chunk action (toggle_cave_at / toggle_ocean_at) on the chunk last
# under the cursor in the 3D view — the page's buttons.
func _chunk_action(action: Callable) -> void:
	if _wd() == null: return
	if not last_hit_valid or not _wd().has_chunk_cell(_wd().chunk_cell_at(last_hit)):
		ed._set_status("Point at a chunk in the 3D view first")
		return
	action.call(last_hit)


func _chunk_info_text() -> String:
	if _wd() == null or not last_hit_valid: return "Point at the ground in the 3D view."
	var c := _wd().chunk_cell_at(last_hit)
	if not _wd().has_chunk_cell(c): return "Outside the world (add chunks on the Chunks page)"
	var t := _wd().get_chunk_type(last_hit.x, last_hit.z)
	var cave := EditorWorldData.is_cave_type(t)
	var ocean := EditorWorldData.is_ocean_type(t)
	var kind := "ocean cave" if cave and ocean else "cave" if cave else "ocean" if ocean else "ground"
	if cave:
		var n := _wd().cave_levels(c.y * _wd().chunks_x + c.x)
		kind += ", %d level%s (h1–h%d)" % [n, "" if n == 1 else "s", 1 + 2 * n]
	return "Chunk (%d, %d): %s" % [_wd().origin_cx + c.x, _wd().origin_cz + c.y, kind]


# ── Vertex selection ─────────────────────────────────────────────────────────

# LMB picks the vertex nearest the cursor (replacing the selection, or
# clearing it when that vertex is already selected); add = Ctrl held, which
# instead adds every vertex the brush covers.
func _select_vertices(mouse_pos: Vector2, add: bool, press := false) -> void:
	var hit := ed._cam.raycast_or_plane(mouse_pos)
	var before := _sel_verts.size()
	if add and press:
		# Ctrl+click on a selected (red) vertex starts a removing stroke.
		var pv := _wd().nearest_vertex(hit.x, hit.z, layer)
		_sel_removing = _sel_verts.has(Vector2(pv.x, pv.z))
	if add and _sel_removing:
		# Removing stroke: drop the vertex nearest the cursor.
		var rv := _wd().nearest_vertex(hit.x, hit.z, layer)
		if not _sel_verts.erase(Vector2(rv.x, rv.z)):
			return
	elif add:
		var t := _brush_target(hit)
		for p in _wd().brush_vertex_positions(t.x, t.z, t.y, layer):
			_sel_verts[Vector2(p.x, p.z)] = true
		if _sel_verts.size() == before:
			return
	else:
		var v := _wd().nearest_vertex(hit.x, hit.z, layer)
		# Clicking a vertex that's already selected (alone or in a group)
		# drops the whole selection.
		if _sel_verts.has(Vector2(v.x, v.z)):
			clear_vertex_selection()
			ed._set_status("Vertex selection cleared")
			return
		_sel_verts.clear()
		if not is_nan(v.y):
			_sel_verts[Vector2(v.x, v.z)] = true
	_on_selection_changed()


func clear_vertex_selection() -> void:
	if _sel_verts.is_empty(): return
	_sel_verts.clear()
	_on_selection_changed()


# Terrain undo restored chunks: the selection's heights may have changed.
func on_terrain_restored() -> void:
	if not _sel_verts.is_empty(): _on_selection_changed()


# The brushes only touch the selected vertices while there is a selection;
# refreshes the page (count, Height prefilled with the first vertex's).
func _on_selection_changed() -> void:
	if _wd() != null:
		_wd().vertex_mask.clear()
		for k in _sel_verts:
			_wd().vertex_mask[_wd().vertex_key((k as Vector2).x, (k as Vector2).y)] = true
	if _sel_label == null: return
	var n := _sel_verts.size()
	_sel_height.editable = n > 0
	if n == 0:
		_sel_label.text = "No vertex selected"
		_sel_height.text = ""
		return
	var first: Vector2 = _sel_verts.keys()[0]
	_sel_label.text = "%s selected (%s)" % [EdUi.count(n, "vertex", "vertices"), layer]
	_show_selection_height(true)
	ed._set_status("Selected %d vertex(es) at x=%.1f z=%.1f" % [n, first.x, first.y] if n == 1 else "Selected %d vertices" % n)


# The Height field shows the first selected vertex's height (unless typed in,
# or `force`).
func _show_selection_height(force: bool = false) -> void:
	if _sel_height == null or _sel_verts.is_empty() or (_sel_height.has_focus() and not force): return
	var first: Vector2 = _sel_verts.keys()[0]
	var h := _wd().nearest_vertex(first.x, first.y, layer).y
	_sel_height.text = "%.2f" % h if not is_nan(h) else ""


# The selection as points (y unused), its chunks backed up for undo.
func _touch_selection() -> Array:
	var pts: Array = []
	for k in _sel_verts:
		pts.append(Vector3((k as Vector2).x, 0.0, (k as Vector2).y))
	for p in pts: touch((p as Vector3).x, (p as Vector3).z, 0.0)
	return pts


func _apply_selection_height(text: String) -> void:
	var value := EdUi.parse_float(text, NAN)
	if _sel_verts.is_empty() or is_nan(value):
		ed._set_status("Height must be a number")
		return
	var pts := _touch_selection()
	_wd().set_vertices_height(pts, value, layer)
	end_stroke()
	_sel_height.release_focus()
	ed._set_status("Set %d vertex(es) to %.2f" % [pts.size(), value])


func _raise_selection(amount: float) -> void:
	var pts: Array = []
	for k in _sel_verts:
		pts.append(Vector3((k as Vector2).x, 0.0, (k as Vector2).y))
	# The selection can't change mid-stroke, so its chunks are backed up once.
	if _stroke == null or not (_stroke as Dictionary).has("sel"):
		_touch_selection()
		_stroke["sel"] = true
	_wd().raise_vertices(pts, amount, layer)
	_show_selection_height()


# Moves the selected vertices by `amount` as one undo step (like a tap of E/Q).
func _nudge_selection(amount: float) -> void:
	if _wd() == null or _sel_verts.is_empty(): return
	_raise_selection(amount)
	end_stroke()
	ed._set_status("Moved %d vertex(es) %+.2f" % [_sel_verts.size(), amount])


# ── Undo strokes ─────────────────────────────────────────────────────────────
# A stroke runs from the first frame a terrain edit key (E/Q/F/X/G/N) is held
# until all are released, and becomes one undo step. One-shot edits (C, O,
# Height + Enter) are a stroke each. Before every brush application, touch()
# backs up the chunks within the brush plus two cells: edits never reach
# further (hole rims add one cell; glue and border stitching only reach
# neighbours along borders that are inside that range).

func touch(x: float, z: float, r: float) -> void:
	var wd := _wd()
	if wd == null: return
	if _stroke == null:
		_stroke = { "chunks": {} }
	var chunks: Dictionary = _stroke["chunks"]
	var span := wd.chunk_span()
	var m := r + wd.cell_size * 2.0
	for i in range(wd._chunks.size()):
		var o := wd._chunk_origin(i)
		var nx := clampf(x, o.x, o.x + span)
		var nz := clampf(z, o.z, o.z + span)
		if (nx - x) * (nx - x) + (nz - z) * (nz - z) > m * m: continue
		var key := wd._chunk_grid_key(i)
		if not chunks.has(key): chunks[key] = wd.terrain_chunk_state(i)


func end_stroke() -> void:
	if _stroke == null: return
	var before: Dictionary = _stroke
	_stroke = null
	if (before["chunks"] as Dictionary).is_empty(): return
	# var_to_bytes compares NaN holes exactly, which == on floats wouldn't
	if var_to_bytes(before["chunks"]) == var_to_bytes(capture(before)["chunks"]): return
	ed._undo.history_for("terrain").record({ "chunks": before["chunks"] })


# The world was replaced or rewritten: an open stroke no longer applies.
func drop_stroke() -> void:
	_stroke = null


# The current state of the chunks a recorded step covers, for its redo/undo.
func capture(like: Dictionary) -> Dictionary:
	var chunks := {}
	var want: Dictionary = like["chunks"]
	for i in range(_wd()._chunks.size()):
		var key := _wd()._chunk_grid_key(i)
		if want.has(key): chunks[key] = _wd().terrain_chunk_state(i)
	return { "chunks": chunks }


# ── Terrain page ─────────────────────────────────────────────────────────────
# Brush, layer, vertex selection, the chunk under the cursor (cave / ocean)
# and a key reference. Every button runs the same code as its key.

func build_page(root: VBoxContainer) -> void:
	var brush := EdUi.section(root, "Brush")
	var r_row := HBoxContainer.new()
	_radius_edit = EdUi.float_field(r_row, "", brush_r, func(v: float) -> void: brush_r = v, 0.01, 100.0,
		"Brush radius in metres ([Scroll] resizes too). Under half a cell = a single vertex.")
	for b in [["−", -1, "Smaller (same step as [Scroll] down)"], ["+", 1, "Bigger (same step as [Scroll] up)"]]:
		var dir: int = b[1]
		var btn := EdUi.button(r_row, b[0] as String, func() -> void: step_brush_radius(dir), b[2] as String)
		btn.size_flags_horizontal = Control.SIZE_FILL
		btn.custom_minimum_size.x = 30
	EdUi.row(brush, "Radius", r_row)
	_strength_edit = EdUi.float_field(brush, "Strength", brush_str, func(v: float) -> void: brush_str = v, 0.0, 10000.0,
		"Raise / lower speed of [E] / [Q] (Ctrl: 5%)")
	EdUi.hint(brush, "Hold over the ground:  [E] raise  [Q] lower  [F] smooth  [G] fill holes  [X] hole  [N] snap layers")

	var lay := EdUi.section(root, "Layer")
	var l_row := HBoxContainer.new()
	for b in [["◀", -1, "Previous sheet ([Shift+P])"], ["▶", 1, "Next sheet ([P] / [H])"]]:
		var dir: int = b[1]
		var btn := EdUi.button(l_row, b[0] as String, func() -> void: step_layer(dir), b[2] as String)
		btn.size_flags_horizontal = Control.SIZE_FILL
		btn.custom_minimum_size.x = 30
	_layer_label = EdUi.label(l_row, describe_sheet(layer))
	lay.add_child(l_row)
	EdUi.hint(lay, "h1 is the ground. Each cave level adds a ceiling and a floor under it: h2 / h3, then h4 / h5, ...  [P] / [H] next, [Shift+P] previous.")

	var sel := EdUi.section(root, "Vertex selection")
	_sel_label = EdUi.label(sel, "No vertex selected")
	_sel_height = EdUi.text_field(sel, "Height", "", _apply_selection_height, "Enter to set")
	_sel_height.editable = false
	_sel_buttons.clear()
	_sel_buttons.append_array(EdUi.button_row(sel, [
		["Lower 0.25", func() -> void: _nudge_selection(-0.25), "Move every selected vertex down"],
		["Raise 0.25", func() -> void: _nudge_selection(0.25), "Move every selected vertex up"],
	]))
	_sel_buttons.append_array(EdUi.button_row(sel, [
		["Snap  N", func() -> void: if not _sel_verts.is_empty(): _snap(), "Snap the selected vertices onto the paired layer (cave chunks)"],
		["Clear  Esc", clear_vertex_selection, "Drop the selection"],
	]))
	EdUi.hint(sel, "[LMB] pick / unpick a vertex   [Ctrl+LMB] drag to add under the brush (start on a red vertex to remove)   With a selection, [E] / [Q] move only it and the brushes only touch it.")

	var chunk := EdUi.section(root, "Chunk under cursor")
	_chunk_info = EdUi.label(chunk, "")
	EdUi.button_row(chunk, [
		["Toggle cave  C", func() -> void: _chunk_action(toggle_cave_at), "Make this chunk a cave chunk (h2/h3), or revert it to biome"],
		["Toggle ocean  O", func() -> void: _chunk_action(toggle_ocean_at), "Make this chunk ocean (water sheet at Water Y), or not"],
	])
	EdUi.button_row(chunk, [
		["Add level  L", func() -> void: _chunk_action(add_level_at), "Add a cave level under this chunk's lowest floor"],
		["Remove level  Shift+L", func() -> void: _chunk_action(remove_level_at), "Remove this chunk's lowest cave level"],
	])
	_water_y_edit = EdUi.float_field(chunk, "Water Y", water_height, func(v: float) -> void: water_height = v, -INF, INF,
		"Height of the sheet [O] puts on an ocean chunk (also on the Water page)")
	EdUi.hint(chunk, "The buttons act on the chunk last under the cursor in the 3D view (shown above); [C] / [O] act on the chunk under the cursor.")

	var keys := EdUi.section(root, "Keys", true)
	EdUi.hint(keys, "[E] / [Q] raise / lower (Ctrl: fine)   [F] smooth   [G] fill holes   [X] hole (Ctrl: one vertex, Alt: a cell)\n[N] snap layers   [Alt+N] / [Ctrl+Alt+N] glue / unglue   [Scroll] brush radius\n[C] cave chunk   [L] / [Shift+L] add / remove cave level   [O] ocean chunk   [P] / [H] layer (Shift: back)\n[F1] every shortcut")


# The page follows the real state, however it changed: scroll resizes the
# brush, P/H cycles the layer, C on a cave chunk drops back to h1, the Water
# page edits Water Y.
func sync_page() -> void:
	EdUi.set_value(_radius_edit, brush_r)
	EdUi.set_value(_strength_edit, brush_str)
	EdUi.set_value(_water_y_edit, water_height)
	var lt := describe_sheet(layer)
	if _layer_label.text != lt: _layer_label.text = lt
	var none := _sel_verts.is_empty()
	for b in _sel_buttons:
		if b.disabled != none: b.disabled = none
	var info := _chunk_info_text()
	if _chunk_info.text != info: _chunk_info.text = info
