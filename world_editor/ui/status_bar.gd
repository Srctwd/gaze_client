class_name EdStatusBar
extends PanelContainer

# Status bar, top-left over the 3D view: a bright message line and a dimmed
# line with the mode and the current tool's settings (shortcuts live in the
# F1 overlay rather than on screen). It never reaches under the side panel
# (long text wraps) and is transparent to the mouse, so it never blocks
# clicks on the world.

var _message: Label
var _hint: Label
var _layout_key := ""


func _init() -> void:
	theme_type_variation = "EdOverlay"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = Vector2(10, 10)
	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 2)
	add_child(vb)
	_message = Label.new()
	_hint = Label.new()
	_hint.theme_type_variation = "EdHint"
	for l in [_message, _hint]:
		(l as Label).mouse_filter = Control.MOUSE_FILTER_IGNORE
		(l as Label).autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		vb.add_child(l)


func show_status(message: String, hint: String) -> void:
	_message.text = message
	_hint.text = hint


# As wide as its text, but no wider than `avail` pixels. Cheap when nothing
# changed (runs every frame).
func fit(avail: float) -> void:
	avail = maxf(avail, 160.0)
	var key := "%s|%s|%d" % [_message.text, _hint.text, int(avail)]
	if key == _layout_key: return
	_layout_key = key
	var w := 0.0
	for l in [_message, _hint]:
		var lab := l as Label
		var font := lab.get_theme_font("font")
		var fs := lab.get_theme_font_size("font_size")
		w = maxf(w, font.get_multiline_string_size(lab.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x)
	w = minf(ceilf(w) + 2.0, avail)
	for l in [_message, _hint]: (l as Label).custom_minimum_size.x = w
	visible = not _message.text.is_empty() or not _hint.text.is_empty()
	reset_size()
