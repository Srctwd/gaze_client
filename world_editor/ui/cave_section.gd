class_name EdCaveSection
extends Control

# The Cave tab's cross-section: a vertical slice through the ground at the
# cursor, across the view (the camera's left-right). It shows the sky, the
# rock, every cave level's open space, the ground line, and the dig brush's
# tunnel outline where it would go, so what happens underground can be seen
# without looking under the terrain. Drawn in metres to scale (a round
# tunnel looks round). EdCaveMode feeds it every frame with show_at().

var ed: WorldEditor

const SIZE := Vector2(300, 165)
const PAD := 7.0
const TITLE_H := 17.0
const COLS := 100

const C_BG := Color(0.07, 0.08, 0.10, 0.92)
const C_SKY := Color(0.30, 0.42, 0.58)
const C_ROCK := Color(0.45, 0.36, 0.27)
const C_CAVE := Color(0.10, 0.09, 0.08)
const C_CAVE_THIS := Color(0.13, 0.16, 0.20)   # open space on the level being dug
const C_GROUND := Color(0.55, 0.85, 0.40)
const C_DIG := Color(0.3, 0.9, 1.0)
const C_FILL := Color(1.0, 0.45, 0.2)
const C_TEXT := Color(0.92, 0.92, 0.92)
const C_DIM := Color(0.75, 0.75, 0.75)

var _center := Vector3.ZERO
var _axis := Vector3.RIGHT
var _b := {}   # brush: r, height, floor_y, ground, level, fill, opens


func _init(editor: WorldEditor) -> void:
	ed = editor
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = SIZE
	size = SIZE
	visible = false


func build(ui: CanvasLayer) -> void:
	ui.add_child(self)
	anchor_left = 0.0; anchor_right = 0.0; anchor_top = 1.0; anchor_bottom = 1.0
	offset_left = 12.0; offset_right = 12.0 + SIZE.x
	offset_top = -12.0 - SIZE.y; offset_bottom = -12.0


# Called every frame the cave tab shows a brush. `axis`: horizontal, unit.
func show_at(center: Vector3, axis: Vector3, brush: Dictionary) -> void:
	_center = center
	_axis = axis
	_b = brush
	visible = true
	queue_redraw()


func _draw() -> void:
	var wd: EditorWorldData = ed._wd
	if wd == null or _b.is_empty(): return
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, SIZE), C_BG)
	draw_string(font, Vector2(PAD, 13), "Slice at the cursor", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)
	var plot := Rect2(PAD, TITLE_H, SIZE.x - PAD * 2.0, SIZE.y - TITLE_H - PAD - 13.0)

	var r: float = _b.r
	var fy: float = _b.floor_y
	var top_b: float = fy + (_b.height as float)
	var ground: float = _b.ground

	# Scale: wide enough for the brush and its surroundings, tall enough for
	# the ground, the brush and the cave floors under the cursor. Same metres
	# per pixel both ways.
	var hi := maxf(ground, top_b)
	var lo := fy
	var mid_s := wd.sheets_at(_center.x, _center.z)
	for k in mid_s.size():
		if not is_nan(mid_s[k]):
			hi = maxf(hi, mid_s[k]); lo = minf(lo, mid_s[k])
	hi += 2.0; lo -= 2.0
	var span := clampf(r * 2.0 * 4.0, 16.0, 120.0)
	var mpp := maxf(span / plot.size.x, (hi - lo) / plot.size.y)
	span = mpp * plot.size.x
	var y_mid := (hi + lo) * 0.5
	var to_px := func(t: float, y: float) -> Vector2:
		return Vector2(plot.position.x + (t + span * 0.5) / mpp, plot.position.y + plot.size.y * 0.5 - (y - y_mid) / mpp)
	var y_bottom := y_mid - plot.size.y * 0.5 * mpp

	draw_rect(plot, C_SKY)
	var col_w := plot.size.x / COLS
	var ground_line := PackedVector2Array()
	var this_floor := 2 * int(_b.level)
	var levels_here := 0
	for j in COLS:
		var t := -span * 0.5 + (j + 0.5) * span / COLS
		var p := _center + _axis * t
		var s := wd.sheets_at(p.x, p.z)
		if s.is_empty(): continue
		var x0: float = plot.position.x + j * col_w
		var h1: float = s[0]
		# Rock from the ground down; through a hole in the ground, from the
		# first floor under it.
		var rock_top := h1
		if is_nan(rock_top):
			for k in range(2, s.size(), 2):
				if not is_nan(s[k]): rock_top = s[k]; break
		if not is_nan(rock_top):
			_col(x0, col_w, rock_top, y_bottom, C_ROCK, to_px, plot)
		if not is_nan(h1): ground_line.append(to_px.call(t, h1))
		# Open space of each level: ceiling down to floor, or (ceiling holed)
		# from the floor up to the open space above.
		var air_top := INF if is_nan(h1) else NAN
		for k in range(2, s.size(), 2):
			var c: float = s[k - 1]
			var f: float = s[k]
			if is_nan(f):
				# a hole in this floor: a shaft from this level's ceiling on down
				if not is_nan(c): air_top = c
				continue
			var color := C_CAVE_THIS if k == this_floor else C_CAVE
			if not is_nan(c) and c - f > EditorWorldData.CAVE_OPEN_EPS:
				_col(x0, col_w, c, f, color, to_px, plot)
				air_top = c
			elif is_nan(c) and not is_nan(air_top):
				if is_inf(air_top): air_top = rock_top  # open to the sky: rock_top is this floor
				_col(x0, col_w, maxf(air_top, f), f, color, to_px, plot)
				air_top = maxf(air_top, f)
			else:
				air_top = NAN
		if j == COLS / 2: levels_here = (s.size() - 1) / 2

	if ground_line.size() > 1:
		draw_polyline(ground_line, C_GROUND, 2.0)

	# The brush: the tunnel's outline, the depth from the ground, the level.
	var color: Color = C_FILL if _b.fill else C_DIG
	var cmid := fy + (_b.height as float) * 0.5
	var pts := PackedVector2Array()
	for i in range(49):
		var a := float(i) / 48.0 * TAU
		pts.append(to_px.call(cos(a) * r, cmid + sin(a) * (_b.height as float) * 0.5))
	draw_polyline(pts, color, 2.0)
	if not is_nan(ground):
		var g_px: Vector2 = to_px.call(0.0, ground)
		var f_px: Vector2 = to_px.call(0.0, fy)
		draw_dashed_line(g_px, f_px, color, 1.0, 4.0)
		draw_string(font, f_px.lerp(g_px, 0.5) + Vector2(6, 4), "%.1f m" % (ground - fy), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, color)
	if _b.get("opens", false):
		draw_string(font, (to_px.call(r, top_b) as Vector2) + Vector2(6, 0), "opens", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, color)

	# Legend.
	var ly := SIZE.y - 6.0
	var lx := PAD
	for item in [[C_SKY, "sky"], [C_ROCK, "rock"], [C_CAVE, "cave"], [C_CAVE_THIS, "level %d" % _b.level], [C_GROUND, "ground"]]:
		draw_rect(Rect2(lx, ly - 8.0, 8, 8), item[0] as Color)
		draw_rect(Rect2(lx, ly - 8.0, 8, 8), C_DIM, false, 1.0)
		draw_string(font, Vector2(lx + 11, ly), item[1] as String, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
		lx += 18.0 + font.get_string_size(item[1] as String, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	var lv := "no caves here" if levels_here == 0 else "%d level%s here" % [levels_here, "" if levels_here == 1 else "s"]
	draw_string(font, Vector2(SIZE.x - PAD - font.get_string_size(lv, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x, 13), lv, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)


# One column from y_a down to y_b (either order), clipped to the plot.
func _col(x0: float, w: float, y_a: float, y_b: float, color: Color, to_px: Callable, plot: Rect2) -> void:
	var a: Vector2 = to_px.call(0.0, maxf(y_a, y_b))
	var b: Vector2 = to_px.call(0.0, minf(y_a, y_b))
	var top := clampf(a.y, plot.position.y, plot.end.y)
	var bot := clampf(b.y, plot.position.y, plot.end.y)
	if bot - top < 0.5: return
	draw_rect(Rect2(x0, top, w + 0.5, bot - top), color)
