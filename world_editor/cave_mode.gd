class_name EdCaveMode
extends Node3D

# Cave mode (the Cave page, [Tab]): dig tunnels under the ground.
#
# Point at the ground and drag: a round tunnel `width` wide and `height` tall
# runs underneath, its floor `depth` metres under the ground above it (so it
# follows the ground's shape). Where it's shallower than its own height it
# breaks out into the open: that's an entrance. R+drag (hold R, drag) lays a straight
# entrance ramp, from the surface at the press down to `depth` at the release.
# Ctrl+drag fills tunnels back in.
#
# Underground there are cave levels: level 1 is right under the ground, level
# 2 under level 1, and so on. Level 1 is all most places need; level 2 is for
# a tunnel that passes under another. A level is a pair of terrain sheets
# (ceiling, floor), which the Terrain page edits directly; this page shapes
# both at once (EditorWorldData.carve_cave). The ground over the level can be
# drawn solid, see-through or hidden while the page shows (ground_view), and a cross-section of the
# ground at the cursor (EdCaveSection) shows what's under it. Edits are
# terrain undo strokes (EdTerrainMode.touch).

var ed: WorldEditor

var level := 1               # cave level being dug: floor sheet 2*level, ceiling 2*level-1
var width := 4.0             # tunnel width (m)
var height := 3.0            # tunnel height at its middle (m)
var depth := 5.0             # tunnel floor under the ground (m)
var open_up := true          # break out where the tunnel reaches the ground (or the level above)
var ground_view := SEE_THROUGH  # how the ground over the level is drawn: GROUND_VIEWS

const SOLID := "Solid"              # as on the Terrain page
const SEE_THROUGH := "See-through"  # the surface drawn faint, the tunnels show under it
const HIDDEN := "Hidden"            # the sheets over the level's floor not drawn
const GROUND_VIEWS := [SOLID, SEE_THROUGH, HIDDEN]

const MAX_WIDTH := 64.0
const MAX_HEIGHT := 32.0
const MAX_DEPTH := 200.0
const DEPTH_SPEED := 2.0     # m/s of [E] / [Q] (Ctrl: 10%)

var _stroking := false       # LMB held: digging, filling or laying a ramp
var _closing := false
var _ramp_from: Variant = null   # Vector2 where an R+drag ramp starts
var _last_stamp: Variant = null  # Vector2 where the stroke last stamped
var _last_ground := NAN          # ground height the stroke last measured (holes reuse it)
var _cursor: Variant = null      # Vector3 on the ground under the mouse, null off the world
var _cam_under := false          # the camera is under the drawn ground (the brush can't find it)

var _preview: ImmediateMesh
var _preview_mat: StandardMaterial3D
var _close_mat: StandardMaterial3D
var _ground_mat: StandardMaterial3D
var _section: EdCaveSection

# Page widgets (null until build_page).
var _level_label: Label
var _width_edit: LineEdit
var _height_edit: LineEdit
var _depth_edit: LineEdit
var _open_check: CheckBox
var _view_btns: Dictionary


func _init(editor: WorldEditor) -> void:
	ed = editor


func _ready() -> void:
	_preview = ImmediateMesh.new()
	_preview_mat = PlaceTool.flat_mat(Color(0.3, 0.9, 1.0), true)
	_close_mat = PlaceTool.flat_mat(Color(1.0, 0.45, 0.2), true)
	_ground_mat = PlaceTool.flat_mat(Color(1.0, 1.0, 1.0, 0.8), true)
	var mi := MeshInstance3D.new()
	mi.mesh = _preview
	add_child(mi)


# The cross-section overlay goes on the editor's UI layer (main.gd).
func build_overlay(ui: CanvasLayer) -> void:
	_section = EdCaveSection.new(ed)
	_section.build(ui)


func _wd() -> EditorWorldData:
	return ed._wd


func floor_sheet() -> int:
	return 2 * level


func active() -> bool:
	return ed._mode == "cave" and _wd() != null


func is_stroking() -> bool:
	return _stroking


func _filling() -> bool:
	return (_stroking and _closing) or (not _stroking and Input.is_key_pressed(KEY_CTRL))


# ── Per frame ────────────────────────────────────────────────────────────────

# Runs before EdTerrainMode.process, which would otherwise end the open
# terrain undo stroke every frame (cave edits share it).
func process(delta: float, mouse: Vector2, over_ui: bool, dialogs_open: bool, typing: bool) -> void:
	if _wd() == null:
		if _section: _section.visible = false
		return
	var looking := active() and ground_view != SOLID
	_wd().set_cave_view(floor_sheet() if looking else 0, active(), looking and ground_view == SEE_THROUGH)
	if not active():
		_end_stroke()
		_preview.clear_surfaces()
		if _section: _section.visible = false
		return
	if not dialogs_open and not typing:
		var fine := 0.1 if Input.is_key_pressed(KEY_CTRL) else 1.0
		if Input.is_key_pressed(KEY_E): set_depth(depth - DEPTH_SPEED * fine * delta, false)
		if Input.is_key_pressed(KEY_Q): set_depth(depth + DEPTH_SPEED * fine * delta, false)
	if not over_ui: _cursor = ground_hit(mouse)
	elif not _stroking: _cursor = null
	if _stroking:
		if ed._rmb:
			_ramp_from = null  # RMB while laying a ramp drops it
			_end_stroke()
		elif not ed._lmb:
			if _ramp_from != null and _cursor != null:
				_lay_ramp(_ramp_from, _flat(_cursor))
			_end_stroke()
		elif _ramp_from == null and _cursor != null:
			_stamp_to(_flat(_cursor))
	ed._terrain_mode.hold_stroke = _stroking
	_draw_preview()
	_update_section()


static func _flat(v: Vector3) -> Vector2:
	return Vector2(v.x, v.z)


# ── Input (routed by main.gd) ────────────────────────────────────────────────

func on_lmb_press(event: InputEventMouseButton) -> void:
	if _wd() == null: return
	var hit: Variant = ground_hit(event.position)
	if hit == null: return
	_cursor = hit
	_stroking = true
	_closing = event.ctrl_pressed
	_last_stamp = null
	_last_ground = NAN
	_ramp_from = _flat(hit) if Input.is_key_pressed(KEY_R) and not _closing else null
	if _ramp_from == null: _stamp_to(_flat(hit))


# Scroll: width; Alt: height; Ctrl: depth in 0.25 m steps. (Not Shift: it
# flies the camera down. And the ramp is R+drag, not a modifier + drag:
# Shift is the camera's, and KDE moves the window on Alt+drag.)
func on_scroll(dir: int) -> void:
	if Input.is_key_pressed(KEY_CTRL):
		set_depth(depth - 0.25 * dir)
	elif Input.is_key_pressed(KEY_ALT):
		height = clampf(height * (1.1 if dir > 0 else 1.0 / 1.1), 0.5, MAX_HEIGHT)
		ed._set_status("Tunnel height %.2f m" % height)
	else:
		width = clampf(width * (1.1 if dir > 0 else 1.0 / 1.1), 0.5, MAX_WIDTH)
		ed._set_status("Tunnel width %.2f m" % width)


# [ / ] level, [B] open up, [V] ground view.
func on_key(event: InputEventKey) -> void:
	match event.keycode:
		KEY_BRACKETLEFT: set_level(level - 1)
		KEY_BRACKETRIGHT: set_level(level + 1)
		KEY_B:
			open_up = not open_up
			ed._set_status("Open up: " + ("on — a tunnel that reaches the ground breaks out there" if open_up else "off — tunnels stay under a skin of rock"))
		KEY_V:
			set_ground_view(GROUND_VIEWS[(GROUND_VIEWS.find(ground_view) + 1) % GROUND_VIEWS.size()])


func set_ground_view(v: String) -> void:
	ground_view = v
	ed._set_status("Ground: " + {SOLID: "solid, as on the Terrain page",
		SEE_THROUGH: "see-through — the tunnels show under it",
		HIDDEN: "hidden over the level"}[v])


func set_level(n: int) -> void:
	level = clampi(n, 1, EditorWorldData.MAX_CAVE_LEVELS)
	ed._set_status(level_text())


func set_depth(d: float, announce: bool = true) -> void:
	depth = clampf(d, 0.0, MAX_DEPTH)
	if announce: ed._set_status("Tunnel floor %.2f m under the ground" % depth)


func level_text() -> String:
	if level == 1: return "Level 1 — right under the ground"
	return "Level %d — under level %d's tunnels" % [level, level - 1]


func cancel() -> String:
	if not _stroking: return ""
	_ramp_from = null
	_end_stroke()
	return "Stroke dropped"


func status_hint() -> String:
	return "level %d  width %.1f  height %.1f  depth %.1f%s  —  [LMB] dig  [R+LMB] entrance ramp  [Ctrl+LMB] fill  [E/Q] shallower/deeper  [Scroll] width  [Alt+Scroll] height  [ [ ] ] level" % [
		level, width, height, depth, "" if open_up else "  (stays closed)"]


func on_world_loaded() -> void:
	_end_stroke()


# ── The ground ───────────────────────────────────────────────────────────────

# Where the ray under `mouse` comes down onto the ground that's drawn: the
# surface, or with the ground Hidden the level's floor (the ground over it is
# hidden), or through a hole the first floor under it. Walls and objects
# don't count (the brush reads the terrain, never a roof). Only a crossing
# from above counts, so a camera that has sunk under the ground (Shift flies
# it down) still finds the ground ahead instead of the spot under itself.
# Null when it misses the world.
func ground_hit(mouse: Vector2) -> Variant:
	var origin := ed._cam.project_ray_origin(mouse)
	var dir := ed._cam.project_ray_normal(mouse)
	if dir.y > -0.001: return null
	const STEP := 1.0
	var prev := 0.0
	var g0 := _visible_ground(origin.x, origin.z)
	var above := is_nan(g0) or origin.y > g0
	if not above and not _cam_under:
		ed._set_status("The camera is under the ground: fly up with [Space] (Shift flies down)")
	_cam_under = not above
	for n in range(1, 3000):
		var t := n * STEP
		var p := origin + dir * t
		var g := _visible_ground(p.x, p.z)
		if is_nan(g) or p.y > g:
			above = true
		elif not above:
			pass  # still under the ground the camera started under
		else:
			var a := prev
			var b := t
			for _i in 10:  # bisect onto the surface
				var m := (a + b) * 0.5
				var q := origin + dir * m
				var gm := _visible_ground(q.x, q.z)
				if not is_nan(gm) and q.y <= gm: b = m
				else: a = m
			var hit := origin + dir * b
			var gh := _visible_ground(hit.x, hit.z)
			return Vector3(hit.x, gh if not is_nan(gh) else hit.y, hit.z)
		prev = t
		if p.y < -1000.0: break
	return null


func _visible_ground(x: float, z: float) -> float:
	var s := _wd().sheets_at(x, z)
	if s.is_empty(): return NAN
	# Hidden ground hides the sheets over the level's floor where the chunk has it
	var first := floor_sheet() if ground_view == HIDDEN and s.size() > floor_sheet() else 0
	if first == 0 and not is_nan(s[0]): return s[0]
	for k in range(maxi(first, 2), s.size(), 2):
		if not is_nan(s[k]): return s[k]
	return NAN


# The ground height the depth is measured from at (x, z): the surface; over a
# hole in it (an entrance) the surface around the hole; else the stroke's
# last measure.
func ground_at(x: float, z: float) -> float:
	var g := _wd().get_layer_height_at(x, z, "h1")
	if is_nan(g):
		var s := _wd().sheets_at(x, z)
		if not s.is_empty(): g = s[0]
	if is_nan(g):
		for rad in range(1, 13):
			var sum := 0.0
			var n := 0
			for j in 12:
				var a := j * TAU / 12.0
				var v := _wd().get_layer_height_at(x + cos(a) * rad, z + sin(a) * rad, "h1")
				if not is_nan(v):
					sum += v
					n += 1
			if n > 0:
				g = sum / n
				break
	if is_nan(g): g = _last_ground
	if not is_nan(g): _last_ground = g
	return g


# ── Digging ──────────────────────────────────────────────────────────────────

# Stamps from the last stamp to `p`, every half radius (at most a cell).
func _stamp_to(p: Vector2) -> void:
	var r := width * 0.5
	var step := minf(_wd().cell_size, r * 0.5)
	if _last_stamp == null:
		_stamp(p, depth)
		return
	var from: Vector2 = _last_stamp
	var d := from.distance_to(p)
	if d < step: return
	var n := floori(d / step)
	for j in range(1, n + 1):
		_stamp(from.lerp(p, float(j) * step / d), depth)


# R+drag released: a straight tunnel from the surface at `a` (depth 0,
# open) down to `depth` at `b`.
func _lay_ramp(a: Vector2, b: Vector2) -> void:
	var r := width * 0.5
	var step := minf(_wd().cell_size, r * 0.5)
	var n := maxi(ceili(a.distance_to(b) / step), 1)
	_last_stamp = null
	for j in range(n + 1):
		var f := float(j) / n
		_stamp(a.lerp(b, f), depth * f)
	ed._set_status("Entrance ramp: %.1f m long, down to %.1f m" % [a.distance_to(b), depth])


func _stamp(p: Vector2, d: float) -> void:
	var r := width * 0.5
	ed._terrain_mode.touch(p.x, p.y, r + _wd().cell_size)
	if _closing:
		_wd().close_cave(p.x, p.y, r, floor_sheet())
	else:
		var g := ground_at(p.x, p.y)
		if not is_nan(g):
			_wd().carve_cave(p.x, p.y, r, height, g - d, floor_sheet(), open_up)
	_last_stamp = p


func _end_stroke() -> void:
	if not _stroking: return
	_stroking = false
	_ramp_from = null
	_last_stamp = null
	ed._terrain_mode.hold_stroke = false
	ed._terrain_mode.end_stroke()


# ── Preview ──────────────────────────────────────────────────────────────────

# A white ring on the ground where the mouse is, a line down to the tunnel's
# floor, and the tunnel's outline there facing the camera. A ramp being laid
# draws its line from the surface down to the tunnel.
func _draw_preview() -> void:
	_preview.clear_surfaces()
	if _cursor == null or ed._any_dialog_open(): return
	var c: Vector3 = _cursor
	var r := width * 0.5
	_ring(Vector3(c.x, c.y + 0.05, c.z), r, _close_mat if _filling() else _ground_mat)
	if _filling(): return
	var g := ground_at(c.x, c.z)
	if is_nan(g): g = c.y
	var fy := g - depth
	_line(c, Vector3(c.x, fy, c.z), _preview_mat)
	_ellipse(Vector3(c.x, fy, c.z), r, height, _preview_mat)
	if _ramp_from != null:
		var a: Vector2 = _ramp_from
		var ga := ground_at(a.x, a.y)
		if is_nan(ga): ga = c.y
		_line(Vector3(a.x, ga, a.y), c, _ground_mat)
		_line(Vector3(a.x, ga, a.y), Vector3(c.x, fy, c.z), _preview_mat)
		_line(Vector3(a.x, ga + height, a.y), Vector3(c.x, fy + height, c.z), _preview_mat)
		_ellipse(Vector3(a.x, ga, a.y), r, height, _preview_mat)


func _ring(c: Vector3, r: float, mat: Material) -> void:
	_preview.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, mat)
	for i in range(49):
		var a := float(i) / 48.0 * TAU
		_preview.surface_add_vertex(c + Vector3(cos(a) * r, 0.0, sin(a) * r))
	_preview.surface_end()


func _line(a: Vector3, b: Vector3, mat: Material) -> void:
	_preview.surface_begin(Mesh.PRIMITIVE_LINES, mat)
	_preview.surface_add_vertex(a)
	_preview.surface_add_vertex(b)
	_preview.surface_end()


# The tunnel's cross-section with its floor's middle at `floor_c`, facing the camera.
func _ellipse(floor_c: Vector3, r: float, h: float, mat: Material) -> void:
	var right := _view_axis()
	var mid := floor_c + Vector3.UP * h * 0.5
	_preview.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, mat)
	for i in range(49):
		var a := float(i) / 48.0 * TAU
		_preview.surface_add_vertex(mid + right * cos(a) * r + Vector3.UP * sin(a) * h * 0.5)
	_preview.surface_end()


func _view_axis() -> Vector3:
	var right := ed._cam.global_transform.basis.x
	right.y = 0.0
	return right.normalized() if right.length() > 0.001 else Vector3.RIGHT


func _update_section() -> void:
	if _section == null: return
	if _cursor == null or ed._any_dialog_open():
		_section.visible = false
		return
	var c: Vector3 = _cursor
	var g := ground_at(c.x, c.z)
	if is_nan(g): g = c.y
	var fy := g - depth
	_section.show_at(c, _view_axis(), {
		"r": width * 0.5, "height": height, "floor_y": fy, "ground": g,
		"level": level, "fill": _filling(),
		"opens": open_up and level == 1 and fy + height > g - EditorWorldData.CAVE_MIN_ROCK,
	})


# ── Cave page ────────────────────────────────────────────────────────────────

func build_page(root: VBoxContainer) -> void:
	EdUi.hint(root, "Point at the ground and drag to dig a tunnel under it. The tunnel follows the ground, Depth metres down. Where it's shallower than its own height it breaks out into the open: that's an entrance. The box at the bottom left shows a slice of the ground at the cursor.")

	_view_btns = EdUi.toggle_row(root, GROUND_VIEWS, ground_view, set_ground_view, "Ground  V")
	EdUi.hint(root, "Solid: the ground as on the Terrain page. See-through: the ground faint, the tunnels under it. Hidden: no ground over the level, only the tunnels.")

	var shape := EdUi.section(root, "Tunnel")
	_width_edit = EdUi.float_field(shape, "Width", width, func(v: float) -> void: width = v, 0.5, MAX_WIDTH,
		"Tunnel width in metres ([Scroll])")
	_height_edit = EdUi.float_field(shape, "Height", height, func(v: float) -> void: height = v, 0.5, MAX_HEIGHT,
		"Tunnel height in the middle, floor to ceiling ([Alt+Scroll])")
	_depth_edit = EdUi.float_field(shape, "Depth", depth, func(v: float) -> void: depth = v, 0.0, MAX_DEPTH,
		"How far under the ground the tunnel's floor is ([E] shallower, [Q] deeper, [Ctrl+Scroll])")

	var ent := EdUi.section(root, "Entrances")
	EdUi.hint(ent, "Hold R and drag from outside to where the tunnel should be: a straight ramp from the surface down to Depth. Or dig with a Depth under the tunnel's height: it opens to the sky.")

	var lv := EdUi.section(root, "Level")
	var l_row := HBoxContainer.new()
	for b in [["◀", -1, "Level up ( [ )"], ["▶", 1, "Level down ( ] )"]]:
		var dir: int = b[1]
		var btn := EdUi.button(l_row, b[0] as String, func() -> void: set_level(level + dir), b[2] as String)
		btn.size_flags_horizontal = Control.SIZE_FILL
		btn.custom_minimum_size.x = 30
	_level_label = EdUi.label(l_row, "")
	lv.add_child(l_row)
	EdUi.hint(lv, "Leave this on level 1 unless a tunnel has to pass under another one: dig the lower tunnel on level 2. Each level is its own layer of caves, stacked under the one above.")

	var opts := EdUi.section(root, "Options")
	_open_check = EdUi.check(opts, "Open up  B", open_up, func(on: bool) -> void: open_up = on,
		"Where a tunnel reaches the ground (or, on level 2+, the tunnels above), it breaks through. Off: it stays under a skin of rock")

	var keys := EdUi.section(root, "Keys", true)
	EdUi.hint(keys, "[LMB] drag to dig   [R+LMB] hold R and drag an entrance ramp   [Ctrl+LMB] drag to fill in\n[E] / [Q] shallower / deeper (Ctrl: fine) — hold while digging to slope the tunnel\n[Scroll] width   [Alt+Scroll] height   [Ctrl+Scroll] depth\n[ / ] level   [B] open up   [V] ground: solid / see-through / hidden   [Ctrl+Z] undo")


func sync_page() -> void:
	var lt := level_text()
	if _level_label.text != lt: _level_label.text = lt
	EdUi.set_value(_width_edit, width)
	EdUi.set_value(_height_edit, height)
	EdUi.set_value(_depth_edit, depth)
	if _open_check.button_pressed != open_up: _open_check.set_pressed_no_signal(open_up)
	EdUi.set_toggle(_view_btns, ground_view)
