extends CanvasLayer

# Live grass tuning panel (client only, the /grass chat command): the blade
# gradient and the blade colours of grass.gdshader, set straight on the shared
# blade material so every tuft changes at once. Nothing is saved: "Copy"
# puts the current values on the clipboard (and prints them) to paste into
# grass.gdshader's uniform defaults. Opening frees the mouse; closing (Close,
# Esc or /grass again) captures it back.

const Grass = preload("res://world/grass.gd")

# [uniform, label]
const COLORS := [
	["tip_color",   "Tip colour"],
	["tip_color_b", "Tip colour (variation)"],
	["gust_color",  "Gust sheen"],
	["ground_tint", "Root tint (× ground)"],
]
const GRADIENT_STEPS := [0.0, 0.25, 0.5, 0.75, 1.0]

var _panel: PanelContainer
var _slider: HSlider
var _value_label: Label
var _pickers := {}     # uniform -> ColorPickerButton
var _defaults := {}    # uniform -> value when first opened (Reset)


func _ready() -> void:
	layer = 90
	visible = false
	_build()


func toggle() -> void:
	if visible:
		close()
	else:
		open()


func open() -> void:
	var m := Grass.material()
	if m == null:
		push_warning("grass tuner: no grass material yet (no grass built)")
		return
	if _defaults.is_empty():
		_defaults["blade_gradient"] = _param(m, "blade_gradient")
		for c in COLORS:
			_defaults[c[0]] = _param(m, c[0])
	_sync_from(m)
	visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func close() -> void:
	visible = false
	if GameState.player_net_id != -1:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == KEY_ESCAPE:
		close()
		get_viewport().set_input_as_handled()   # not a logout


func _build() -> void:
	_panel = PanelContainer.new()
	_panel.position = Vector2(16, 48)
	_panel.custom_minimum_size = Vector2(320, 0)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	_panel.add_child(box)

	var title := Label.new()
	title.text = "Grass (/grass)"
	box.add_child(title)

	# Gradient: slider + quick steps.
	var row := HBoxContainer.new()
	var lbl := Label.new()
	lbl.text = "Gradient"
	lbl.custom_minimum_size.x = 90
	row.add_child(lbl)
	_slider = HSlider.new()
	_slider.min_value = 0.0
	_slider.max_value = 1.0
	_slider.step = 0.05
	_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slider.value_changed.connect(_on_gradient)
	row.add_child(_slider)
	_value_label = Label.new()
	_value_label.custom_minimum_size.x = 40
	row.add_child(_value_label)
	box.add_child(row)
	var steps := HBoxContainer.new()
	for v in GRADIENT_STEPS:
		var b := Button.new()
		b.text = str(v)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func(): _slider.value = v)
		steps.add_child(b)
	box.add_child(steps)

	for c in COLORS:
		var r := HBoxContainer.new()
		var l := Label.new()
		l.text = c[1]
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		r.add_child(l)
		var p := ColorPickerButton.new()
		p.custom_minimum_size = Vector2(70, 26)
		p.edit_alpha = false
		var uniform: String = c[0]
		p.color_changed.connect(func(col: Color): _apply(uniform, Vector3(col.r, col.g, col.b)))
		r.add_child(p)
		_pickers[uniform] = p
		box.add_child(r)

	var buttons := HBoxContainer.new()
	for spec in [["Reset", _reset], ["Copy", _copy], ["Close", close]]:
		var b := Button.new()
		b.text = spec[0]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(spec[1])
		buttons.add_child(b)
	box.add_child(buttons)


# The material's value, or the shader's default when never set on it.
func _param(m: ShaderMaterial, uniform: String) -> Variant:
	var v = m.get_shader_parameter(uniform)
	return v if v != null else RenderingServer.shader_get_parameter_default(m.shader.get_rid(), uniform)


func _sync_from(m: ShaderMaterial) -> void:
	_slider.set_value_no_signal(float(_param(m, "blade_gradient")))
	_value_label.text = "%.2f" % _slider.value
	for u in _pickers:
		var v = _param(m, u)
		if v is Vector3:
			_pickers[u].color = Color(v.x, v.y, v.z)


func _on_gradient(v: float) -> void:
	_value_label.text = "%.2f" % v
	_apply("blade_gradient", v)


func _apply(uniform: String, value) -> void:
	var m := Grass.material()
	if m != null:
		m.set_shader_parameter(uniform, value)


func _reset() -> void:
	var m := Grass.material()
	if m == null: return
	for u in _defaults:
		m.set_shader_parameter(u, _defaults[u])
	_sync_from(m)


func _copy() -> void:
	var m := Grass.material()
	if m == null: return
	var lines := ["uniform float blade_gradient = %.2f;" % float(_param(m, "blade_gradient"))]
	for c in COLORS:
		var v: Vector3 = _param(m, c[0])
		lines.append("uniform vec3  %s = vec3(%.2f, %.2f, %.2f);" % [c[0], v.x, v.y, v.z])
	var text := "\n".join(lines)
	DisplayServer.clipboard_set(text)
	print(text)
