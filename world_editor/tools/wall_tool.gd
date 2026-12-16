extends "res://world_editor/tools/place_tool.gd"

# Walls page: OBB walls, slabs, stairs, ramps, rooms and carved openings.
# Reaches the editor (world, camera, shared type tables, status line, undo
# history) through `ed`; see tools/place_tool.gd for the hooks main.gd calls.
#
# Layout of this file:
#   State and constants
#   Wall geometry        frame of a stored wall (axes, local <-> world, ray pick)
#   Cursor and snapping  where the mouse lands at the wall Y, Ctrl grid snap
#   Selection            click-select, red highlight, Delete / G / Y / Alt copy
#   Shapes as parts      every shape is a list of boxes ("parts") built by ONE
#                        function that both the ghost and the placement use,
#                        so the preview IS the result
#   Preview              ghost boxes + live status line
#   Negative + Alt       cut locked to the selected wall's own frame
#   Placement            LMB release -> walls added / carved
#   Panel page           type list, shape, dimensions, selection, openings
#   place_tool hooks

const RampMesh := preload("res://world/ramp_mesh.gd")


# ── State and constants ──────────────────────────────────────────────────────

# Shapes, in panel order: [id, button label, one-line help shown under them].
const SHAPES := [
	["line", "Line", "Drag a single wall from start to end, any angle. A click places a post."],
	["square", "Square", "Drag opposite corners: 4 walls around the rectangle."],
	["slab", "Slab", "Same corners as Square: one floor/ceiling slab covering that square's outer faces (vertical size = Height)."],
	["stairs", "Stairs", "Drag the flight's footprint corner to corner. [R] cycles the climb direction; Height = total climb, Step = max rise."],
	["ramp", "Ramp", "Same drag and [R] as Stairs: one sloped wedge from Y up to Y + Height at the far end (walkable up to 45°; can't be carved)."],
	["room", "Room", "Same corners as Square: 4 walls + a roof slab (slab thickness = Thickness). Stack the next room at Y + Height + Thickness."],
	["negative", "Negative", "Cuts only the selected wall: drag like Slab to carve that box (Y..Y+Height) out of it. Hold Alt to lock the cut to the wall (door/window, or a floor hole in a slab)."],
]
const SHAPES_PER_ROW := 4
const STAIR_DIR_NAMES := ["+X", "+Z", "-X", "-Z"]

# Before the drag starts, every shape previews as a zero-thickness post (Height
# tall, from Y) on the exact point the drag will start from — the snapped
# corner for Square/Slab/Room/Stairs/Negative, the wall's end point for Line.
const ANCHOR_POST_SIZE := 0.03
# Line shape: a drag shorter than this is a click, which places a post.
const POST_CLICK_DIST := 0.05
# LMB press-to-release movement (pixels) under which it counts as a click,
# which selects the wall under the crosshair instead of building.
const SELECT_CLICK_PX := 4.0
# Rectangle shapes (Square, Slab, Room) need at least this on both sides.
const MIN_RECT := 0.5
const STAIR_MAX_STEPS  := 200
const PLAYER_CLEARANCE := 1.5   # server player capsule is 1.4 tall (radius 0.4 + height 1.0)
const MSG_NO_SELECTION := "No wall selected — click a wall first"
const MSG_SELECTED     := "Wall selected — [Del] remove  [G] clear openings  [Esc] deselect"

# Build settings (panel + keys).
var _wall_paint_type:     int    = 0
var _wall_shape:          String = "line"  # one of SHAPES' ids
var _wall_height:         float  = 3.0
var _wall_half_thickness: float  = 0.1
var _wall_y:              float  = 0.0     # absolute world Y of the wall's base — terrain height is ignored
var _stair_step:          float  = 0.2     # max rise per step — the step count rounds up so every step is <= this (server max_climb is 0.2)
var _stair_cut_slabs:     bool   = true    # carve a stairwell into floor/ceiling slabs the flight would bonk a player's head on
var _stair_dir:           int    = 0       # Stairs/Ramp climb direction, cycled with R: 0 +X, 1 +Z, 2 -X, 3 -Z
var _room_floor:          bool   = false   # Room shape also places a floor slab under its walls
var _wall_negative: bool:                  # the "negative" shape: drag carves the dragged rect (Y..Y+Height) out of walls
	get: return _wall_shape == "negative"

# Drag state.
var _wall_dragging:    bool       = false
var _wall_drag_start:  Vector3    = Vector3.ZERO
var _wall_press_mouse: Vector2    = Vector2.ZERO  # screen position of the LMB press, to tell a click from a drag
var _wall_snap_drag:   bool       = false   # Ctrl state latched at drag start — the whole drag (preview and placement) snaps or doesn't
var _wall_alt_latched: bool       = false   # Alt was held at some point during this drag — its snap/lock has been applied
var _neg_wall:         Dictionary = {}      # Negative + Alt: the wall this drag's cut is locked to ({} = free, slab-like rect)
var _neg_start_local:  Vector2    = Vector2.ZERO  # drag start in _neg_wall's local (x, z) frame

# Selection: the clicked wall (same Dictionary as in _wd._walls) — what
# Delete / G / Y / Alt / Negative act on; {} = none.
var _wall_selected: Dictionary = {}

# 3D previews.
var _ghost: Node3D                   # this tool's placement preview: one box child per part
var _wall_hover_mesh: MeshInstance3D # red highlight over the selected wall

# Panel widgets (null until build_page).
var _type_list:        ItemList
var _shape_btns:       Dictionary = {}   # shape id -> Button
var _shape_help:       Label
var _stairs_opts:      Control           # Step field — Stairs only
var _climb_opts:       Control           # direction + stairwell — Stairs and Ramp
var _room_opts:        Control           # floor slab — Room only
var _dir_btns:         Dictionary = {}   # STAIR_DIR_NAMES -> Button
var _wall_height_edit: LineEdit          # refreshed by Scroll
var _wall_thick_edit:  LineEdit          # refreshed when Alt copies a wall's thickness
var _wall_y_edit:      LineEdit          # refreshed by Shift+Scroll and [Y]
var _step_edit:        LineEdit
var _sel_info:         Label
var _sel_buttons:      Array[Button] = []  # disabled while nothing is selected
var _openings_info:    Label
var _sel_info_key := ""                     # what _sel_info shows, to skip redundant updates


func _shape_label(shape: String) -> String:
	for s in SHAPES:
		if (s as Array)[0] == shape: return (s as Array)[1] as String
	return shape.capitalize()


# ── Wall geometry ────────────────────────────────────────────────────────────

# Wall rotation convention: rot_y such that the wall's local +X axis (its
# length, half_x) points toward the drag end point. This must match the
# server's box-vs-capsule rotation convention (Matrix4::rotateY in scmath.h) —
# local→world is (x*cos+z*sin, -x*sin+z*cos), which is exactly Godot's own
# rotation.y convention, so no extra sign-flip is needed here.
func _wall_rot_from_drag(dx: float, dz: float) -> float:
	return atan2(-dz, dx)

# Walls are stored either way round: the Line/Square tools put the length on
# local X (half_x) and the thickness on Z, but generated walls (make_village.py)
# also run along local Z (half_x = thickness, rot_y 0). The long axis as a
# Vector2 index into the wall's local (x, z): 0 = X, 1 = Z.
func _wall_long_axis(w: Dictionary) -> int:
	return 1 if (w.half_z as float) > (w.half_x as float) else 0

func _wall_half_len(w: Dictionary) -> float:
	return maxf(w.half_x as float, w.half_z as float)

func _wall_half_thick(w: Dictionary) -> float:
	return minf(w.half_x as float, w.half_z as float)

func _wall_is_upright(w: Dictionary) -> bool:
	return _wall_half_thick(w) * 2.0 <= (w.height as float)

# Absolute Y of a stored wall's base: terrain under its centre + its y_offset.
func _wall_bottom(w: Dictionary) -> float:
	return ed._wd._get_height_at(w.x as float, w.z as float) + (w.get("y_offset", 0.0) as float)

func _wall_to_local(w: Dictionary, p: Vector3) -> Vector2:
	var r := w.rot_y as float
	var c := cos(r); var s := sin(r)
	var dx := p.x - (w.x as float); var dz := p.z - (w.z as float)
	return Vector2(dx * c - dz * s, dx * s + dz * c)

func _wall_to_world(w: Dictionary, l: Vector2) -> Vector2:
	var r := w.rot_y as float
	var c := cos(r); var s := sin(r)
	return Vector2((w.x as float) + l.x * c + l.y * s, (w.z as float) - l.x * s + l.y * c)

# Ray-vs-OBB intersection test for one wall entry ({x,z,half_x,half_z,rot_y,
# height,y_offset}), in the same local frame the ghost/placement code uses
# (slab test per local axis). Returns the ray parameter t of the nearest
# intersection, or null.
func _ray_wall_intersect(origin: Vector3, dir: Vector3, w: Dictionary) -> Variant:
	var height := w.height as float
	var rot_y := w.rot_y as float
	var cr := cos(rot_y)
	var sr := sin(rot_y)
	var rel := origin - Vector3(w.x as float, _wall_bottom(w) + height * 0.5, w.z as float)
	var lo := PackedFloat64Array([cr * rel.x - sr * rel.z, rel.y, sr * rel.x + cr * rel.z])
	var ld := PackedFloat64Array([cr * dir.x - sr * dir.z, dir.y, sr * dir.x + cr * dir.z])
	var half := PackedFloat64Array([w.half_x as float, height * 0.5, w.half_z as float])
	var tmin := -INF
	var tmax := INF
	for a in range(3):
		if absf(ld[a]) < 1e-8:
			if lo[a] < -half[a] or lo[a] > half[a]: return null
			continue
		var t1 := (-half[a] - lo[a]) / ld[a]
		var t2 := (half[a] - lo[a]) / ld[a]
		tmin = maxf(tmin, minf(t1, t2))
		tmax = minf(tmax, maxf(t1, t2))
		if tmin > tmax: return null
	if tmax < 0.0: return null
	return maxf(tmin, 0.0)


# ── Cursor and snapping ──────────────────────────────────────────────────────

# Where the mouse ray meets the horizontal plane at the wall Y — the height the
# wall's base is actually built at. Aiming at terrain instead would put the
# drag points under the cursor only when the terrain happens to be at that Y;
# anywhere else the ghost (drawn at the wall Y) drifts away from the cursor
# and the snapped grid points look shifted.
func _wall_cursor(mouse_pos: Vector2) -> Vector3:
	var p = ed._cam.ray_at_y(mouse_pos, _wall_y)
	if p != null: return p as Vector3
	return ed._cam.raycast_or_plane(mouse_pos)

# Ctrl snaps to the grid: latched at the press for the whole drag, live before.
func _snapping() -> bool:
	return _wall_snap_drag if _wall_dragging else Input.is_key_pressed(KEY_CTRL)

func _grid_snap(p: Vector3) -> Vector3:
	var cs := ed._wd.cell_size
	return Vector3(roundf(p.x / cs) * cs, p.y, roundf(p.z / cs) * cs)

func _snap_wall_point(p: Vector3) -> Vector3:
	return _grid_snap(p) if _snapping() else p

# Absolute Y of a new wall's base — exactly the editor's Y value, never the
# terrain (height is always exactly _wall_height). Servers/clients re-derive
# the base from terrain under the wall's CENTER, so callers store y_offset
# relative to that — see _wall_stored_y_offset.
func _wall_base_y() -> float:
	return _wall_y

func _wall_stored_y_offset(base_y: float, cx: float, cz: float) -> float:
	return base_y - ed._wd._get_height_at(cx, cz)

# The drag's first corner: its start while dragging, the cursor itself before.
func _drag_anchor(hit: Vector3) -> Vector2:
	return Vector2(_wall_drag_start.x, _wall_drag_start.z) if _wall_dragging else Vector2(hit.x, hit.z)


# ── Selection ────────────────────────────────────────────────────────────────

# Finds the wall the crosshair is actually aiming at (nearest ray-vs-OBB hit),
# -1 when the ray lands on no wall — clicking empty ground selects nothing.
func _pick_wall_under_cursor() -> int:
	if ed._wd == null: return -1
	var mouse  := get_viewport().get_mouse_position()
	var origin := ed._cam.project_ray_origin(mouse)
	var dir    := ed._cam.project_ray_normal(mouse)
	var best_i := -1
	var best_t := INF
	for i in range(ed._wd._walls.size()):
		var t = _ray_wall_intersect(origin, dir, ed._wd._walls[i] as Dictionary)
		if t != null and (t as float) < best_t:
			best_t = t as float
			best_i = i
	return best_i

# Index of _wall_selected in _wd._walls (by identity), -1 when nothing is
# selected or the wall is gone (removed by a carve, undo, load...).
func _selected_wall_index() -> int:
	if _wall_selected.is_empty() or ed._wd == null: return -1
	for i in range(ed._wd._walls.size()):
		if is_same(ed._wd._walls[i], _wall_selected): return i
	_wall_selected = {}
	return -1

# Index of the selection, or -1 after telling the user to click a wall first.
func _require_selection() -> int:
	var i := _selected_wall_index()
	if i < 0: ed._set_status(MSG_NO_SELECTION)
	return i

func _select_wall(index: int) -> void:
	if index < 0:
		if not _wall_selected.is_empty(): ed._set_status("Wall selection cleared")
		_wall_selected = {}
	else:
		_wall_selected = ed._wd._walls[index] as Dictionary
		ed._set_status(MSG_SELECTED)
	_sync_selection_ui()

func _ensure_wall_hover_mesh() -> void:
	if _wall_hover_mesh != null: return
	_wall_hover_mesh = MeshInstance3D.new()
	_wall_hover_mesh.mesh = BoxMesh.new()
	_wall_hover_mesh.material_override = flat_mat(Color(1.0, 0.1, 0.1, 0.01), true)  # steady, faint red tint
	_wall_hover_mesh.visible = false
	add_child(_wall_hover_mesh)

func _hide_wall_hover() -> void:
	if _wall_hover_mesh: _wall_hover_mesh.visible = false

# Tints the selected wall red — the one Delete/G, Negative and every Alt
# action (corner snap, thickness copy, locked cut) work on. Hidden while
# dragging (unless Alt), since the drag ghost is the indicator then.
func _update_wall_hover() -> void:
	_ensure_wall_hover_mesh()
	var shown := _selected_wall_index()
	if shown < 0 or (_wall_dragging and not Input.is_key_pressed(KEY_ALT)):
		_wall_hover_mesh.visible = false
		return
	var w      := ed._wd._walls[shown] as Dictionary
	var height := w.height as float
	(_wall_hover_mesh.mesh as BoxMesh).size = Vector3((w.half_x as float) * 2.0, height, (w.half_z as float) * 2.0)
	_wall_hover_mesh.position = Vector3(w.x as float, _wall_bottom(w) + height * 0.5, w.z as float)
	_wall_hover_mesh.rotation = Vector3(0.0, w.rot_y as float, 0.0)
	_wall_hover_mesh.visible = true

# Deletes the selected (clicked) wall — the Delete key.
func _delete_selected_wall() -> void:
	var i := _require_selection()
	if i < 0: return
	if ed._wd.remove_wall_at(i):
		ed._set_status("Wall removed")
	_wall_selected = {}
	ed._rebuild_walls()
	_sync_selection_ui()

# Removes every carved opening from the selected wall — back to its plain box.
func _clear_selected_wall_openings() -> void:
	var i := _require_selection()
	if i < 0: return
	var n := ed._wd.clear_wall_openings(i)
	ed._set_status("Removed %d opening(s) from wall" % n if n > 0 else "Wall has no openings")
	if n > 0: ed._rebuild_walls()
	_sync_selection_ui()

# Y: the selected wall's base Y (terrain under its centre + its y_offset)
# becomes the panel's Y, so the next wall/cut starts at the same height.
func _copy_selected_wall_y() -> void:
	if _require_selection() < 0: return
	_wall_y = _wall_bottom(_wall_selected)
	_refresh_wall_y_edit()
	ed._set_status("Y copied from selected wall: %.3f" % _wall_y)

# Alt-press with a wall selected: its thickness becomes the Thickness setting,
# so what gets built from its corner matches it.
func _copy_selected_wall_thickness() -> void:
	_wall_half_thickness = _wall_half_thick(_wall_selected)
	_show_field(_wall_thick_edit, _wall_half_thickness * 2.0)
	ed._set_status("Alt: snapped to wall corner, thickness %.2f" % (_wall_half_thickness * 2.0))

# Alt with a placing shape: the nearest corner (to the cursor) of the selected
# upright wall — an end of its centre line, i.e. the grid point walls meet at
# (every wall is padded past its corner by half its thickness). null when Alt
# isn't held or no upright wall is selected; slabs have no such corner.
# Only ever applied to a drag's START (see _apply_alt_latch).
func _alt_corner(mouse_pos: Vector2) -> Variant:
	if not Input.is_key_pressed(KEY_ALT) or _selected_wall_index() < 0:
		return null
	var w := _wall_selected
	if not _wall_is_upright(w):
		return null
	var axis := _wall_long_axis(w)
	var e := maxf(_wall_half_len(w) - _wall_half_thick(w), 0.0)
	var l := _neg_cursor_local(w, mouse_pos)
	var corner := Vector2.ZERO
	corner[axis] = e if l[axis] >= 0.0 else -e
	var c := _wall_to_world(w, corner)
	return Vector3(c.x, _wall_base_y(), c.y)

# Alt can be held at the press or pressed during the drag. The first frame
# Alt is seen while dragging, the start is anchored as if Alt had been held
# at the press: placing shapes snap the start to the selected wall's nearest
# corner (to the press point) and copy its thickness; Negative locks the cut
# to the selected wall. Latched — releasing Alt afterwards changes nothing.
func _apply_alt_latch() -> void:
	if _wall_alt_latched or not _wall_dragging or not Input.is_key_pressed(KEY_ALT): return
	if _selected_wall_index() < 0: return
	_wall_alt_latched = true
	if _wall_negative:
		_neg_wall = _wall_selected
		_neg_start_local = _neg_cursor_local(_neg_wall, _wall_press_mouse)
	else:
		var corner = _alt_corner(_wall_press_mouse)
		if corner != null:
			_wall_drag_start = corner
			_copy_selected_wall_thickness()


# ── Shapes as parts ──────────────────────────────────────────────────────────
# A part is one box: {cx, cz, half_x, half_z, rot_y, base, height} with base =
# absolute Y of its bottom; a ramp wedge also has "low_height". The preview
# draws exactly these boxes and placement adds exactly these walls.

func _part(cx: float, cz: float, half_x: float, half_z: float, rot_y: float, base: float, height: float) -> Dictionary:
	return { "cx": cx, "cz": cz, "half_x": half_x, "half_z": half_z, "rot_y": rot_y, "base": base, "height": height }

# One upright wall from a to b at the wall Y, Height tall, Thickness thick.
# Each end is extended by half the thickness — keeps perpendicular walls
# meeting at a grid corner sealed, with no gap. Shorter than POST_CLICK_DIST,
# it is a square post (thickness x thickness) on a.
func _edge_part(ax: float, az: float, bx: float, bz: float) -> Dictionary:
	var dx := bx - ax
	var dz := bz - az
	var length := Vector2(dx, dz).length()
	if length < POST_CLICK_DIST:
		return _part(ax, az, _wall_half_thickness, _wall_half_thickness, 0.0, _wall_base_y(), _wall_height)
	return _part((ax + bx) * 0.5, (az + bz) * 0.5, length * 0.5 + _wall_half_thickness, _wall_half_thickness,
		_wall_rot_from_drag(dx, dz), _wall_base_y(), _wall_height)

# Length of an _edge_part's centre line (0 for a post).
func _edge_length(pt: Dictionary) -> float:
	return maxf((pt.half_x as float) - _wall_half_thickness, 0.0) * 2.0

# The 4 walls around a rectangle, each running toward the next corner (the
# line wall's rotation convention, so corners seal the same way).
func _perimeter_parts(x0: float, z0: float, x1: float, z1: float) -> Array:
	var parts: Array = []
	for e in [[x0, z0, x1, z0], [x1, z0, x1, z1], [x1, z1, x0, z1], [x0, z1, x0, z0]]:
		parts.append(_edge_part(e[0] as float, e[1] as float, e[2] as float, e[3] as float))
	return parts

# Square: the perimeter between the dragged corners. The preview grows a
# too-small rectangle to MIN_RECT; placement refuses it ([] = too small).
func _square_parts(a: Vector2, b: Vector2, preview: bool) -> Array:
	var x0 := minf(a.x, b.x); var z0 := minf(a.y, b.y)
	var w := maxf(a.x, b.x) - x0; var d := maxf(a.y, b.y) - z0
	if preview:
		w = maxf(w, MIN_RECT); d = maxf(d, MIN_RECT)
	elif w < MIN_RECT or d < MIN_RECT:
		return []
	return _perimeter_parts(x0, z0, x0 + w, z0 + d)

# Slab: one floor/ceiling box over the dragged rectangle. Placed, it covers the
# OUTER faces of a Square wall dragged between the same corners (each side
# padded by half the wall thickness), so a roof fits that square exactly.
# Vertical size is the Height value, base at the wall Y. The Negative shape
# reuses it unchanged (same preview, same padding): it cuts exactly the box a
# Slab over the same corners would occupy.
func _slab_rect(hit: Vector3) -> Dictionary:
	var a := _drag_anchor(hit)
	var x0 := minf(a.x, hit.x); var x1 := maxf(a.x, hit.x)
	var z0 := minf(a.y, hit.z); var z1 := maxf(a.y, hit.z)
	var pad := _wall_half_thickness
	return { "cx": (x0 + x1) * 0.5, "cz": (z0 + z1) * 0.5, "w": x1 - x0, "d": z1 - z0,
		"half_x": (x1 - x0) * 0.5 + pad, "half_z": (z1 - z0) * 0.5 + pad }

# Stair/Ramp footprint: exactly the rectangle between the dragged corners —
# the drag start and the cursor are the flight's corners, no inset or padding,
# so the ghost stays under the mouse. The drag only sets the footprint; the
# climb direction is _stair_dir (R cycles it).
func _stair_rect(ax: float, az: float, bx: float, bz: float) -> Dictionary:
	var x0 := minf(ax, bx); var x1 := maxf(ax, bx)
	var z0 := minf(az, bz); var z1 := maxf(az, bz)
	var along_x := _stair_dir % 2 == 0
	var sgn := 1.0 if _stair_dir < 2 else -1.0
	return { "x0": x0, "x1": x1, "z0": z0, "z1": z1, "along_x": along_x, "sign": sgn,
		"run": (x1 - x0) if along_x else (z1 - z0), "width": (z1 - z0) if along_x else (x1 - x0) }

# One solid block per step, from the wall Y up to that step's top. Step count
# rounds up so every rise is < _stair_step and all rises are equal; the
# flight climbs exactly _wall_height over the rectangle's run.
func _stair_parts(ax: float, az: float, bx: float, bz: float) -> Array:
	var r := _stair_rect(ax, az, bx, bz)
	var run := r.run as float; var width := r.width as float
	if run < 0.5 or width < 0.3 or _wall_height <= 0.0: return []
	# 1 mm margin: a rise of exactly the server's max_climb (0.2) could land a
	# float hair above it and block the step.
	var n := clampi(ceili(_wall_height / maxf(_stair_step - 0.001, 0.01)), 1, STAIR_MAX_STEPS)
	var rise := _wall_height / n
	var tread := run / n
	var along_x := r.along_x as bool
	var sgn := r.sign as float
	var cx := ((r.x0 as float) + (r.x1 as float)) * 0.5
	var cz := ((r.z0 as float) + (r.z1 as float)) * 0.5
	var parts: Array = []
	for i in range(n):
		var off := sgn * (-run * 0.5 + (i + 0.5) * tread)  # step centre along the run, from the low end
		parts.append(_part(cx + (off if along_x else 0.0), cz + (0.0 if along_x else off),
			(tread if along_x else width) * 0.5, (width if along_x else tread) * 0.5,
			0.0, _wall_base_y(), rise * (i + 1)))
	return parts

# One wedge over the same rectangle as Stairs, from the wall Y at the low end
# up to Y + Height at the far end. Its local +X points up the slope.
func _ramp_parts(ax: float, az: float, bx: float, bz: float) -> Array:
	var r := _stair_rect(ax, az, bx, bz)
	var run := r.run as float; var width := r.width as float
	if run < 0.5 or width < 0.3 or _wall_height <= 0.0: return []
	var sgn := r.sign as float
	var rot_y := _wall_rot_from_drag(sgn, 0.0) if (r.along_x as bool) else _wall_rot_from_drag(0.0, sgn)
	var ramp := _part(((r.x0 as float) + (r.x1 as float)) * 0.5, ((r.z0 as float) + (r.z1 as float)) * 0.5,
		run * 0.5, width * 0.5, rot_y, _wall_base_y(), _wall_height)
	ramp["low_height"] = 0.0
	return [ramp]

# Square walls between the dragged corners + a roof slab on top of them
# (covering the walls' outer faces, like Slab), optionally a floor slab under
# them. Slabs are one wall-thickness thick.
func _room_parts(ax: float, az: float, bx: float, bz: float) -> Array:
	var x0 := minf(ax, bx); var x1 := maxf(ax, bx)
	var z0 := minf(az, bz); var z1 := maxf(az, bz)
	if x1 - x0 < MIN_RECT or z1 - z0 < MIN_RECT: return []
	var t := _wall_half_thickness
	var y := _wall_base_y()
	var parts := _perimeter_parts(x0, z0, x1, z1)
	var slab := _part((x0 + x1) * 0.5, (z0 + z1) * 0.5, (x1 - x0) * 0.5 + t, (z1 - z0) * 0.5 + t, 0.0, y + _wall_height, t * 2.0)
	parts.append(slab)   # roof
	if _room_floor:
		var floor_slab := slab.duplicate(); floor_slab["base"] = y - t * 2.0
		parts.append(floor_slab)
	return parts

func _is_flight_shape() -> bool:
	return _wall_shape == "stairs" or _wall_shape == "ramp"

func _is_rect_shape() -> bool:   # Slab and Negative: one box over the dragged rectangle
	return _wall_shape == "slab" or _wall_shape == "negative"

# Stairs / Ramp / Room parts for the drag from its anchor to `hit`.
func _shape_parts(hit: Vector3) -> Array:
	var a := _drag_anchor(hit)
	if _wall_shape == "stairs":
		return _stair_parts(a.x, a.y, hit.x, hit.z)
	if _wall_shape == "ramp":
		return _ramp_parts(a.x, a.y, hit.x, hit.z)
	return _room_parts(a.x, a.y, hit.x, hit.z)


# ── Preview ──────────────────────────────────────────────────────────────────

func _wall_ghost_color() -> Color:
	return Color(0.95, 0.15, 0.15, 0.5) if _wall_negative else Color(0.9, 0.7, 0.1, 0.5)

# Keeps _ghost's child MeshInstance3Ds count equal to `count` and re-tints them
# for the current negative state. Children are positioned/rotated directly in
# world space since this node and its parent are both at the origin.
func _ensure_wall_ghost_boxes(count: int) -> void:
	if _ghost == null:
		_ghost = Node3D.new()
		add_child(_ghost)
	while _ghost.get_child_count() < count:
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new()
		mi.material_override = flat_mat(Color.WHITE)
		_ghost.add_child(mi)
	while _ghost.get_child_count() > count:
		var extra := _ghost.get_child(_ghost.get_child_count() - 1)
		_ghost.remove_child(extra)
		extra.queue_free()
	var col := _wall_ghost_color()
	for i in range(count):
		var mi := _ghost.get_child(i) as MeshInstance3D
		if not mi.mesh is BoxMesh: mi.mesh = BoxMesh.new()  # the Ramp ghost swaps in a wedge
		(mi.material_override as StandardMaterial3D).albedo_color = col

# Draws `parts` as the ghost (hidden when there are none).
func _show_parts(parts: Array) -> void:
	_ensure_wall_ghost_boxes(parts.size())
	for i in range(parts.size()):
		var pt := parts[i] as Dictionary
		var mi := _ghost.get_child(i) as MeshInstance3D
		mi.rotation = Vector3(0.0, pt.rot_y as float, 0.0)
		if pt.has("low_height"):
			mi.mesh     = RampMesh.mesh(pt)  # base at the mesh origin
			mi.position = Vector3(pt.cx as float, pt.base as float, pt.cz as float)
			continue
		(mi.mesh as BoxMesh).size = Vector3((pt.half_x as float) * 2.0, pt.height as float, (pt.half_z as float) * 2.0)
		mi.position = Vector3(pt.cx as float, (pt.base as float) + (pt.height as float) * 0.5, pt.cz as float)
	_ghost.visible = parts.size() > 0

func _update_wall_ghost(hit_in: Vector3) -> void:
	_update_wall_hover()
	if _wall_negative:
		var w := _neg_target()
		if not w.is_empty():
			_update_neg_wall_ghost(w)
			return
	var hit := _snap_wall_point(hit_in)
	if not _wall_dragging:
		# Alt previews the start snap; the drag's end is never Alt-snapped,
		# so a new wall can be dragged away from the selected one.
		var corner = _alt_corner(get_viewport().get_mouse_position())
		if corner != null and not _wall_negative:
			hit = corner
		var h := maxf(_wall_height, 0.05)
		_show_parts([_part(hit.x, hit.z, ANCHOR_POST_SIZE * 0.5, ANCHOR_POST_SIZE * 0.5, 0.0, _wall_base_y(), h)])
		return
	var parts := _preview_parts(hit)
	_show_parts(parts)
	_drag_status(hit, parts)

# What the drag would build right now (a too-small Square/Slab still shows).
func _preview_parts(hit: Vector3) -> Array:
	var a := _drag_anchor(hit)
	match _wall_shape:
		"line":
			return [_edge_part(a.x, a.y, hit.x, hit.z)]
		"square":
			return _square_parts(a, Vector2(hit.x, hit.z), true)
		"slab", "negative":
			var r := _slab_rect(hit)
			return [_part(r.cx as float, r.cz as float, maxf(r.half_x as float, 0.25), maxf(r.half_z as float, 0.25),
				0.0, _wall_base_y(), _wall_height)]
	return _shape_parts(hit)

# Live measurements on the status line while dragging.
func _drag_status(hit: Vector3, parts: Array) -> void:
	var t2 := _wall_half_thickness * 2.0
	match _wall_shape:
		"line":
			var pt := parts[0] as Dictionary
			ed._set_status("Wall: %.2fm  rot=%.0f°  h=%.2f  t=%.2f  y=%.2f  [Scroll] height  [Shift+Scroll] Y  [Esc] cancel" %
				[_edge_length(pt), rad_to_deg(pt.rot_y as float), _wall_height, t2, _wall_y])
		"square":
			var a := _drag_anchor(hit)
			ed._set_status("Square: %.2f x %.2f  h=%.2f  t=%.2f  y=%.2f  [Esc] cancel" %
				[maxf(absf(hit.x - a.x), MIN_RECT), maxf(absf(hit.z - a.y), MIN_RECT), _wall_height, t2, _wall_y])
		"slab", "negative":
			var pt := parts[0] as Dictionary
			ed._set_status("%s: %.2f x %.2f  h=%.2f  y=%.2f  [Esc] cancel" %
				["Carve" if _wall_negative else "Slab", (pt.half_x as float) * 2.0, (pt.half_z as float) * 2.0, _wall_height, _wall_y])
		"stairs":
			if parts.is_empty(): return
			var n := parts.size()
			var r := _stair_rect(_wall_drag_start.x, _wall_drag_start.z, hit.x, hit.z)
			var tread := (r.run as float) / n
			ed._set_status("Stairs: %d steps  rise=%.3f  tread=%.2f  width=%.2f  climbs %s  climb=%.2f  y=%.2f%s  [R] direction  [Esc] cancel" %
				[n, _wall_height / n, tread, r.width, STAIR_DIR_NAMES[_stair_dir], _wall_height, _wall_y,
				"  (tread < 0.4: steep)" if tread < 0.4 else ""])
		"ramp":
			if parts.is_empty(): return
			var ramp := parts[0] as Dictionary
			var run := (ramp.half_x as float) * 2.0
			var slope := _wall_height / run
			ed._set_status("Ramp: run=%.2f  width=%.2f  climbs %s  climb=%.2f  slope=%.0f°  y=%.2f%s  [R] direction  [Esc] cancel" %
				[run, (ramp.half_z as float) * 2.0, STAIR_DIR_NAMES[_stair_dir], _wall_height, rad_to_deg(atan(slope)), _wall_y,
				"  (over 45°: too steep to walk up)" if slope > 1.0 else ""])
		"room":
			if parts.is_empty(): return
			var roof := parts[4] as Dictionary
			ed._set_status("Room: %.2f x %.2f outer  h=%.2f  t=%.2f  y=%.2f%s  [Esc] cancel" %
				[(roof.half_x as float) * 2.0, (roof.half_z as float) * 2.0, _wall_height, t2, _wall_y,
				"  +floor" if _room_floor else ""])


# ── Negative + Alt: cut aligned to one wall ───────────────────────────────────
# Holding Alt locks the cut to the selected wall's own frame, so it follows
# that wall's rotation (diagonal walls too) and only affects that wall. Upright
# walls: the drag sets the span along the wall, Y..Y+Height the vertical span,
# and the cut always goes through the full thickness — a door/window. Slabs:
# the drag sets both horizontal spans and the cut goes through the full
# height — a floor hole. Same split as EditorWorldData._compute_wall_carve.

func _neg_target() -> Dictionary:
	if _wall_dragging: return _neg_wall
	if Input.is_key_pressed(KEY_ALT) and _selected_wall_index() >= 0:
		return _wall_selected
	return {}

# Mouse ray onto the wall itself — its vertical mid-plane for an upright wall,
# its top face for a slab — in the wall's local (x, z). Ctrl snaps: along an
# upright wall in grid steps from its corner (its end minus the half-thickness
# padding every wall gets); a slab snaps to the world grid.
func _neg_cursor_local(w: Dictionary, mouse_pos: Vector2) -> Vector2:
	var origin := ed._cam.project_ray_origin(mouse_pos)
	var dir    := ed._cam.project_ray_normal(mouse_pos)
	var hit    := _wall_cursor(mouse_pos)
	var upright := _wall_is_upright(w)
	if upright:
		var r := w.rot_y as float
		# The wall's thin axis in world space: local +Z for an X-long wall,
		# local +X for a Z-long one (see _wall_to_world).
		var n := Vector3(sin(r), 0.0, cos(r)) if _wall_long_axis(w) == 0 else Vector3(cos(r), 0.0, -sin(r))
		var denom := dir.dot(n)
		if absf(denom) > 0.0001:
			var t := (Vector3(w.x as float, 0.0, w.z as float) - origin).dot(n) / denom
			if t > 0.0: hit = origin + dir * t
	else:
		var top = EdCamera.ray_plane_y(origin, dir, _wall_bottom(w) + (w.height as float))
		if top != null: hit = top as Vector3
	var snap := _snapping()
	if snap and not upright:
		hit = _grid_snap(hit)
	var l := _wall_to_local(w, hit)
	if snap and upright:
		var axis := _wall_long_axis(w)
		var o := -_wall_half_len(w) + _wall_half_thick(w)
		l[axis] = o + roundf((l[axis] - o) / ed._wd.cell_size) * ed._wd.cell_size
	return l

# The opening (wall-local, y from the wall's bottom) the current drag cuts
# into `w` — zero-width at the cursor before the drag starts.
func _neg_wall_opening(w: Dictionary) -> Dictionary:
	var hx := w.half_x as float; var hz := w.half_z as float; var h := w.height as float
	var cur := _neg_cursor_local(w, get_viewport().get_mouse_position())
	var a := _neg_start_local if _wall_dragging else cur  # pre-drag: zero-width marker at the start point
	var b := cur
	var op := { "x_min": clampf(minf(a.x, b.x), -hx, hx), "x_max": clampf(maxf(a.x, b.x), -hx, hx),
		"y_min": 0.0, "y_max": h,
		"z_min": clampf(minf(a.y, b.y), -hz, hz), "z_max": clampf(maxf(a.y, b.y), -hz, hz) }
	if _wall_is_upright(w):
		# Span along the wall from the drag, full thickness across it.
		if _wall_long_axis(w) == 0:
			op.z_min = -hz; op.z_max = hz
		else:
			op.x_min = -hx; op.x_max = hx
		var bottom := _wall_bottom(w)
		op.y_min = clampf(_wall_base_y() - bottom, 0.0, h)
		op.y_max = clampf(_wall_base_y() + _wall_height - bottom, 0.0, h)
	return op

func _update_neg_wall_ghost(w: Dictionary) -> void:
	var op := _neg_wall_opening(w)
	var sx := (op.x_max as float) - (op.x_min as float)
	var sy := (op.y_max as float) - (op.y_min as float)
	var sz := (op.z_max as float) - (op.z_min as float)
	var c := _wall_to_world(w, Vector2(((op.x_min as float) + (op.x_max as float)) * 0.5,
		((op.z_min as float) + (op.z_max as float)) * 0.5))
	var hy := maxf(sy, ANCHOR_POST_SIZE)
	var mid_y := _wall_bottom(w) + ((op.y_min as float) + (op.y_max as float)) * 0.5
	# A hair thicker than the wall so the red cut shows on both faces.
	_show_parts([_part(c.x, c.y, maxf(sx, ANCHOR_POST_SIZE) * 0.5, (maxf(sz, ANCHOR_POST_SIZE) + 0.04) * 0.5,
		w.rot_y as float, mid_y - hy * 0.5, hy)])
	if not _wall_dragging: return
	if sy <= 0.0:
		ed._set_status("Carve (wall): Y..Y+Height is outside this wall — adjust Y/Height  [Esc] cancel")
	else:
		ed._set_status("Carve (wall): %.2f x %.2f x %.2f  from wall end %.2f  [Esc] cancel" %
			[sx, sy, sz, ((op.x_min as float) + (w.half_x as float)) if _wall_long_axis(w) == 0
				else ((op.z_min as float) + (w.half_z as float))])

func _place_neg_wall_cut() -> void:
	var w := _neg_wall
	if RampMesh.is_ramp(w):
		ed._set_status("Ramps can't be carved — [Del] removes it whole")
		return
	var op := _neg_wall_opening(w)
	if (op.x_max as float) - (op.x_min as float) < 0.05 or (op.y_max as float) - (op.y_min as float) < 0.05 \
			or (op.z_max as float) - (op.z_min as float) < 0.05:
		ed._set_status("Carve too small (or outside the wall's height) — nothing cut")
		return
	var removed := ed._wd.carve_wall_opening(w, op)
	ed._set_status("Wall removed (cut covered all of it)" if removed else "Carved opening into wall")
	ed._rebuild_walls()


# ── Placement ────────────────────────────────────────────────────────────────

# Adds one part as a wall of the current type.
func _add_part(pt: Dictionary) -> void:
	var cx := pt.cx as float; var cz := pt.cz as float
	ed._wd.add_wall(_wall_paint_type, cx, cz, pt.half_x as float, pt.half_z as float, pt.rot_y as float,
		pt.height as float, _wall_stored_y_offset(pt.base as float, cx, cz), [], pt.get("low_height", -1.0) as float)

# LMB released after a drag (inside ed._undo.with_history("walls")).
func _place_wall_drag(mouse: Vector2) -> void:
	var hit := _snap_wall_point(_wall_cursor(mouse))
	if _wall_negative and not _neg_wall.is_empty():
		# Alt cut: measured along the wall, so narrow windows aren't mistaken
		# for a click; a real click (no movement) just selects that wall.
		if (_neg_cursor_local(_neg_wall, mouse) - _neg_start_local).length() < 0.05:
			_wall_selected = _neg_wall
			ed._set_status(MSG_SELECTED)
		else:
			_place_neg_wall_cut()
		return
	if _wall_negative:
		var drag_dist := Vector2(hit.x - _wall_drag_start.x, hit.z - _wall_drag_start.z).length()
		if drag_dist < 1.0:
			# Barely dragged — treat it as a click and select the wall under
			# the crosshair, instead of the tiny-rect erase below.
			_select_wall(_pick_wall_under_cursor())
			return
		if _selected_wall_index() < 0:
			ed._set_status("Negative only cuts the selected wall — click a wall first")
			return
	match _wall_shape:
		"line": _place_wall_line(hit)
		"square": _place_wall_square(hit)
		"slab", "negative": _place_wall_slab(hit)
		_: _place_wall_parts(hit)

func _place_wall_line(hit: Vector3) -> void:
	var pt := _edge_part(_wall_drag_start.x, _wall_drag_start.z, hit.x, hit.z)
	_add_part(pt)
	ed._set_status("Wall placed: %.2fm long at (%.2f, %.2f) rot=%.0f° y=%.2f" %
		[_edge_length(pt), pt.cx, pt.cz, rad_to_deg(pt.rot_y as float), _wall_y])
	ed._rebuild_walls()

func _place_wall_square(hit: Vector3) -> void:
	var a := Vector2(_wall_drag_start.x, _wall_drag_start.z)
	var b := Vector2(hit.x, hit.z)
	var parts := _square_parts(a, b, false)
	if parts.is_empty():
		ed._set_status("Square wall too small — drag further before releasing")
		return
	for p in parts: _add_part(p as Dictionary)
	ed._rebuild_walls()
	var lo := a.min(b); var size := (a - b).abs()
	ed._set_status("Square wall placed: %.2f x %.2f at (%.2f, %.2f)" % [size.x, size.y, lo.x + size.x * 0.5, lo.y + size.y * 0.5])

func _place_wall_slab(hit: Vector3) -> void:
	var r := _slab_rect(hit)
	if (r.w as float) < MIN_RECT or (r.d as float) < MIN_RECT:
		ed._set_status("%s too small — drag further before releasing" % ("Carve" if _wall_negative else "Slab"))
		return
	var cx := r.cx as float; var cz := r.cz as float
	if _wall_negative:
		var count := ed._wd.carve_walls_in_rect(cx, cz, r.half_x as float, r.half_z as float,
			_wall_base_y(), _wall_base_y() + _wall_height, false, _wall_selected)
		ed._set_status("Carved selected wall (%.2f x %.2f rect)" % [r.w, r.d] if count > 0
			else "Carve doesn't overlap the selected wall — nothing cut")
	else:
		_add_part(_part(cx, cz, r.half_x as float, r.half_z as float, 0.0, _wall_base_y(), _wall_height))
		ed._set_status("Slab placed: %.2f x %.2f at (%.2f, %.2f) y=%.2f" %
			[(r.half_x as float) * 2.0, (r.half_z as float) * 2.0, cx, cz, _wall_y])
	ed._rebuild_walls()

func _place_wall_parts(hit: Vector3) -> void:
	var parts := _shape_parts(hit)
	if parts.is_empty():
		ed._set_status("%s too small — drag further before releasing" % _wall_shape.capitalize())
		return
	var msg := "%s placed (%d boxes)" % [_wall_shape.capitalize(), parts.size()]
	if _is_flight_shape() and _stair_cut_slabs:
		# Stairwell: cut every floor/ceiling slab over the flight's footprint
		# between the first step's top and head height above the last step.
		# Upright walls are left alone. Runs BEFORE the steps are added — low
		# steps are wider than tall, so they'd pass the slab test themselves.
		var r := _stair_rect(_wall_drag_start.x, _wall_drag_start.z, hit.x, hit.z)
		# The cut starts one step up (a ramp has no steps: one Step of rise).
		var rise := _wall_height / parts.size() if _wall_shape == "stairs" else minf(_stair_step, _wall_height)
		var cut := ed._wd.carve_walls_in_rect(
			((r.x0 as float) + (r.x1 as float)) * 0.5, ((r.z0 as float) + (r.z1 as float)) * 0.5,
			((r.x1 as float) - (r.x0 as float)) * 0.5, ((r.z1 as float) - (r.z0 as float)) * 0.5,
			_wall_base_y() + rise, _wall_base_y() + _wall_height + PLAYER_CLEARANCE, true)
		if cut > 0: msg += ", stairwell cut in %d slab(s)" % cut
	for p in parts: _add_part(p as Dictionary)
	ed._set_status(msg)
	ed._rebuild_walls()


# ── Panel page ───────────────────────────────────────────────────────────────

func page_description() -> String:
	return "Walls, slabs, stairs, ramps, rooms and carved openings. Click a wall to select it."


func build_page(vbox: VBoxContainer) -> void:
	_build_type_section(EdUi.section(vbox, "Wall type"))
	_build_shape_section(EdUi.section(vbox, "Shape"))
	_build_dimension_section(EdUi.section(vbox, "Dimensions"))
	_build_selection_section(EdUi.section(vbox, "Selected wall"))
	_build_openings_section(EdUi.section(vbox, "Openings"))
	_build_snapping_section(EdUi.section(vbox, "Snapping"))
	_build_keys_section(EdUi.section(vbox, "All wall keys", true))
	_sync_page()


# One row per entry of res://wall_types.json, with the type's mesh (or
# material) as its thumbnail — a new wall type needs zero code changes here.
func _build_type_section(box: VBoxContainer) -> void:
	_type_list = EdUi.item_list(box, 150.0)
	_type_list.fixed_icon_size = Vector2i(28, 28)
	for id in ed._types.wall_ids():
		var def := ed._types.walls[id] as Dictionary
		var row := _type_list.add_item(def.get("name", str(id)) as String)
		_type_list.set_item_metadata(row, id as int)
		var mesh_path := def.get("mesh", "") as String
		var mat_path := def.get("material", "") as String
		var look := mesh_path if not mesh_path.is_empty() else mat_path
		var tip := "id %d" % id
		for p in [mesh_path, mat_path]:
			if not (p as String).is_empty(): tip += "\n" + (p as String)
		_type_list.set_item_tooltip(row, tip)
		if not look.is_empty():
			var tex := EdThumbnails.request(look, _on_type_thumbnail.bind(row))
			if tex != null: _type_list.set_item_icon(row, tex)
	_type_list.item_selected.connect(func(row: int) -> void:
		_wall_paint_type = _type_list.get_item_metadata(row) as int
		ed._set_status("Wall type: " + ed._types.wall_name(_wall_paint_type)))
	EdUi.hint(box, "From wall_types.json. New walls get this type.")


func _on_type_thumbnail(_path: String, tex: Texture2D, row: int) -> void:
	if is_instance_valid(_type_list) and tex != null and row < _type_list.item_count:
		_type_list.set_item_icon(row, tex)


func _build_shape_section(box: VBoxContainer) -> void:
	var row: HBoxContainer
	for i in range(SHAPES.size()):
		if i % SHAPES_PER_ROW == 0:
			row = HBoxContainer.new()
			box.add_child(row)
		var id := (SHAPES[i] as Array)[0] as String
		var b := EdUi.button(row, (SHAPES[i] as Array)[1] as String, _set_shape.bind(id), (SHAPES[i] as Array)[2] as String)
		b.toggle_mode = true
		_shape_btns[id] = b
	_shape_help = EdUi.hint(box, "")

	_stairs_opts = VBoxContainer.new()
	box.add_child(_stairs_opts)
	_step_edit = EdUi.float_field(_stairs_opts, "Step", _stair_step, func(v: float) -> void: _stair_step = v,
		0.01, INF, "Max rise per step; the step count rounds up so every step is <= this (server max climb 0.2)")

	_climb_opts = VBoxContainer.new()
	box.add_child(_climb_opts)
	var dir_box := HBoxContainer.new()
	_dir_btns = EdUi.toggle_row(dir_box, STAIR_DIR_NAMES, STAIR_DIR_NAMES[_stair_dir], func(n: String) -> void:
		_stair_dir = STAIR_DIR_NAMES.find(n)
		ed._set_status("%s climbs %s" % [_wall_shape.capitalize(), n]))
	dir_box.get_child(0).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	EdUi.row(_climb_opts, "Climbs", dir_box)
	EdUi.hint(_climb_opts, "[R] next direction, [Shift+R] previous.")
	EdUi.check(_climb_opts, "Cut stairwell in slabs", _stair_cut_slabs, func(on: bool) -> void: _stair_cut_slabs = on,
		"Carves floor/ceiling slabs over the flight, from one step up to head height above the top")

	_room_opts = VBoxContainer.new()
	box.add_child(_room_opts)
	EdUi.check(_room_opts, "Add floor slab", _room_floor, func(on: bool) -> void: _room_floor = on,
		"The Room also places a floor slab (one Thickness thick) under its walls")


func _build_dimension_section(box: VBoxContainer) -> void:
	_wall_height_edit = EdUi.float_field(box, "Height", _wall_height, func(v: float) -> void: _wall_height = v,
		0.01, INF, "[Scroll] ±0.25. Stairs/Ramp: total climb. Negative: height of the cut")
	_wall_thick_edit = EdUi.float_field(box, "Thickness", _wall_half_thickness * 2.0,
		func(v: float) -> void: _wall_half_thickness = v * 0.5, 0.001, INF,
		"Wall thickness; Room slabs use it too. [Alt] copies the selected wall's")
	_wall_y_edit = EdUi.float_field(box, "Y", _wall_y, func(v: float) -> void: _wall_y = v, -INF, INF,
		"Absolute world Y of the base (terrain is ignored). [Shift+Scroll] ±0.1, [Y] copies the selected wall's")
	EdUi.hint(box, "[Scroll] height   [Shift+Scroll] Y")


func _build_selection_section(box: VBoxContainer) -> void:
	_sel_info = EdUi.label(box, "")
	_sel_buttons = []
	_sel_buttons.append_array(EdUi.button_row(box, [
		["Go to", _focus_selected, "Fly the camera to the selected wall"],
		["Copy Y  [Y]", _copy_selected_wall_y, "The selected wall's base Y becomes the Y field"],
		["Deselect  [Esc]", _deselect_from_panel],
	]))
	_sel_buttons.append_array(EdUi.button_row(box, [
		["Delete  [Del]", func() -> void: ed._undo.with_history("walls", _delete_selected_wall), "Remove the selected wall (undoable)"],
	]))
	EdUi.hint(box, "[LMB click] a wall to select it (tinted red); click empty ground or [Esc] to deselect.")


func _build_openings_section(box: VBoxContainer) -> void:
	_openings_info = EdUi.label(box, "")
	_sel_buttons.append_array(EdUi.button_row(box, [
		["Clear openings  [G]", func() -> void: ed._undo.with_history("walls", _clear_selected_wall_openings),
			"Remove every carved opening from the selected wall — back to a plain box. Same as [Shift+Del]"],
	]))
	EdUi.button(box, "Carve with Negative shape", _set_shape.bind("negative"),
		"Switch to the Negative shape to cut doors, windows and floor holes")
	EdUi.hint(box, "Negative cuts only the selected wall: drag a box (Y..Y+Height) over it. Hold [Alt] while dragging to lock the cut to the wall: it follows the wall's rotation and goes through its full thickness (a door/window), or the full height of a slab (a floor hole). Ramps can't be carved.")


func _build_snapping_section(box: VBoxContainer) -> void:
	EdUi.hint(box, "[Hold Ctrl] snap drag points to the grid (one cell). Negative + Alt: snaps along the wall from its corner.")
	EdUi.hint(box, "[Hold Alt] with a wall selected (before or during the drag): the start snaps to its nearest corner and its thickness is copied.")


func _build_keys_section(box: VBoxContainer) -> void:
	EdUi.hint(box, "\n".join(PackedStringArray([
		"[LMB drag] build the current shape",
		"[LMB click] select the wall under the crosshair",
		"[Esc] cancel the drag / deselect",
		"[Del] remove selected wall",
		"[G] or [Shift+Del] remove all its openings",
		"[Y] copy the selected wall's Y into the Y field",
		"[R] / [Shift+R] Stairs/Ramp climb direction",
		"[Hold Ctrl] snap to grid",
		"[Hold Alt] snap to / lock to the selected wall",
		"[Scroll] height — also the carved opening's height",
		"[Shift+Scroll] Y — raise it to build a ceiling, or place a window/door",
		"[Ctrl+Z] undo  [Ctrl+Shift+Z / Ctrl+Y] redo — walls",
	])))


func _set_shape(shape: String) -> void:
	_wall_shape = shape
	deactivate()  # the other shape's previews
	_sync_page()
	ed._set_status("Wall shape: " + _shape_label(shape))


func _deselect_from_panel() -> void:
	var msg := cancel()
	if not msg.is_empty(): ed._set_status(msg)


func _focus_selected() -> void:
	if _require_selection() < 0: return
	var w := _wall_selected
	ed._cam.focus_on(Vector3(w.x as float, _wall_bottom(w) + (w.height as float) * 0.5, w.z as float),
		maxf(_wall_half_len(w) * 2.0, w.height as float) + 4.0)


# Puts every panel widget in step with the tool state.
func _sync_page() -> void:
	if _shape_help == null: return
	for id in _shape_btns:
		var b := _shape_btns[id] as Button
		if b.button_pressed != (id == _wall_shape): b.set_pressed_no_signal(id == _wall_shape)
	for s in SHAPES:
		if (s as Array)[0] == _wall_shape: _shape_help.text = (s as Array)[2] as String
	_stairs_opts.visible = _wall_shape == "stairs"
	_climb_opts.visible = _is_flight_shape()
	_room_opts.visible = _wall_shape == "room"
	EdUi.set_toggle(_dir_btns, STAIR_DIR_NAMES[_stair_dir])
	_show_field(_wall_height_edit, _wall_height)
	_show_field(_wall_thick_edit, _wall_half_thickness * 2.0)
	_show_field(_wall_y_edit, _wall_y)
	_show_field(_step_edit, _stair_step)
	for row in range(_type_list.item_count):
		if (_type_list.get_item_metadata(row) as int) == _wall_paint_type and not _type_list.is_selected(row):
			_type_list.select(row)
	_sync_selection_ui()


# Selection summary + which selection buttons are usable. Cheap when nothing
# changed, so update() can call it every frame (selection also changes through
# undo, carves and world loads).
func _sync_selection_ui() -> void:
	if _sel_info == null: return
	var i := _selected_wall_index() if ed._wd != null else -1
	var key := "-" if i < 0 else "%d|%s" % [i, str(_wall_selected)]
	if key == _sel_info_key: return
	_sel_info_key = key
	for b in _sel_buttons: b.disabled = i < 0
	if i < 0:
		_sel_info.text = "Nothing selected."
		_openings_info.text = "Select a wall to see its openings."
		return
	var w := _wall_selected
	var ramp := RampMesh.is_ramp(w)
	var kind := "ramp" if ramp else ("wall" if _wall_is_upright(w) else "slab")
	_sel_info.text = "#%d  %s (%s)\n%.2f long × %.2f thick × %.2f tall\nbase Y %.2f at (%.2f, %.2f)" % [
		i, ed._types.wall_name(w.get("type", 0) as int), kind,
		_wall_half_len(w) * 2.0, _wall_half_thick(w) * 2.0, w.height as float,
		_wall_bottom(w), w.x as float, w.z as float]
	var n := (w.get("openings", []) as Array).size()
	_openings_info.text = "Ramps can't be carved." if ramp else ("%d opening(s) in the selected wall." % n if n > 0 else "The selected wall has no openings.")


# Shows `value` in a numeric field unless it is being typed in. Three
# decimals: Y and thickness come from walls at mm precision.
# (Local twin of EdUi.set_value, which rounds to 2 decimals.)
static func _show_field(field: LineEdit, value: float) -> void:
	if field == null or field.has_focus(): return
	if is_equal_approx(EdUi.parse_float(field.text, NAN), value): return
	var s := "%.3f" % value
	s = s.rstrip("0").rstrip(".")
	field.text = "0" if s == "-0" or s.is_empty() else s

func _refresh_wall_y_edit() -> void:
	_show_field(_wall_y_edit, _wall_y)

func _refresh_wall_height_edit() -> void:
	_show_field(_wall_height_edit, _wall_height)


# ── place_tool hooks ─────────────────────────────────────────────────────────

func on_world_loaded() -> void:
	on_walls_replaced()


# The wall list was swapped out (load, undo/redo): the selection is stale.
func on_walls_replaced() -> void:
	_wall_selected = {}
	_sync_selection_ui()


func on_page_shown() -> void:
	_sync_page()


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	var mouse := get_viewport().get_mouse_position()
	if pressed:
		_wall_press_mouse = mouse
		_wall_snap_drag = Input.is_key_pressed(KEY_CTRL)
		_neg_wall = {}
		_wall_alt_latched = false
		_wall_dragging   = true
		_wall_drag_start = _snap_wall_point(_wall_cursor(mouse))
		_apply_alt_latch()
	elif _wall_dragging:
		_apply_alt_latch()
		# A plain click (no Alt) on a wall selects it instead of building;
		# a click on empty ground clears the selection and builds as usual
		# (e.g. a Line post).
		if not _wall_alt_latched and not Input.is_key_pressed(KEY_ALT) \
				and (mouse - _wall_press_mouse).length() < SELECT_CLICK_PX:
			var picked := _pick_wall_under_cursor()
			_select_wall(picked)
			if picked >= 0:
				_wall_dragging = false
				return
		# Place while still "dragging" so the end point snaps by the latched
		# Ctrl state, same as the preview did.
		ed._undo.with_history("walls", func(): _place_wall_drag(mouse))
		_wall_dragging = false


func on_scroll(dir: int) -> void:
	if Input.is_key_pressed(KEY_SHIFT):
		_wall_y += 0.10 * dir
		_refresh_wall_y_edit()
		ed._set_status("Wall Y: %.2f" % _wall_y)
	else:
		_wall_height = clampf(_wall_height + 0.25 * dir, 0.5, 30.0)
		_refresh_wall_height_edit()
		ed._set_status("Height: %.2f" % _wall_height)


func on_delete(event: InputEventKey, _hit: Vector3) -> void:
	if event.shift_pressed:
		ed._undo.with_history("walls", _clear_selected_wall_openings)
	else:
		ed._undo.with_history("walls", _delete_selected_wall)


# R (Stairs/Ramp): cycle the climb direction, Shift+R backwards.
# Y: copy the selected wall's Y into the panel.
# G: strip every opening (negative carve) from the selected wall, back to a
# plain box — same as Shift+Delete. One undo step.
func on_key(event: InputEventKey) -> bool:
	if event.keycode == KEY_R and _is_flight_shape() and not event.ctrl_pressed and not event.alt_pressed:
		_stair_dir = (_stair_dir + (3 if event.shift_pressed else 1)) % 4
		if not _dir_btns.is_empty(): EdUi.set_toggle(_dir_btns, STAIR_DIR_NAMES[_stair_dir])
		ed._set_status("%s climbs %s" % [_wall_shape.capitalize(), STAIR_DIR_NAMES[_stair_dir]])
		return true
	if event.keycode == KEY_Y and not event.ctrl_pressed and not event.alt_pressed:
		_copy_selected_wall_y()
		return true
	if event.keycode != KEY_G or event.ctrl_pressed or event.alt_pressed: return false
	ed._undo.with_history("walls", _clear_selected_wall_openings)
	return true


func cancel() -> String:
	if not _wall_dragging:
		if _selected_wall_index() < 0: return ""
		_wall_selected = {}
		_sync_selection_ui()
		return "Wall selection cleared"
	_wall_dragging = false
	return "Wall drag cancelled"


func is_dragging() -> bool:
	return _wall_dragging


func update(_delta: float, mouse: Vector2, _hit: Vector3) -> void:
	_apply_alt_latch()
	_update_wall_ghost(_wall_cursor(mouse))
	_sync_selection_ui()


func deactivate() -> void:
	_hide_wall_hover()
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB drag] define wall  [Hold Ctrl] snap to grid  [Scroll] height  [Shift+Scroll] Y  [Click] select wall  [Delete] remove selected  [G] clear its openings  [Y] copy its Y  [Alt] snap to it  [Esc] cancel  — %s (%s) h=%.1f t=%.1f y=%.2f (%d walls)" % \
		[ed._types.wall_name(_wall_paint_type), _wall_shape, _wall_height, _wall_half_thickness * 2.0, _wall_y, (ed._wd._walls.size() if ed._wd != null else 0)]


func undo_feature() -> String:
	return "walls"
