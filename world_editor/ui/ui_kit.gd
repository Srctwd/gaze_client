class_name EdUi
extends RefCounted

# World editor UI kit: one dark theme plus small static builders, so every
# side-panel page looks and behaves the same and no page hand-rolls
# Label + LineEdit + float parsing rows. Every builder adds the control to
# `parent` and returns it.
#
# Key-focus rule (enforced centrally by main.gd for everything under the side
# panel): only text fields take the keyboard; buttons, lists and dropdowns are
# mouse-only, so WASD / Space / number keys always reach the 3D view.

const LABEL_W := 92.0         # width of the label column of a row()
const FIELD_W := 64.0         # minimum width of a numeric field
const ACCENT := Color(0.98, 0.72, 0.30)
const TEXT := Color(0.88, 0.89, 0.92)
const TEXT_DIM := Color(0.60, 0.63, 0.68)
const BG := Color(0.105, 0.112, 0.128, 0.97)
const BG_INSET := Color(0.075, 0.08, 0.092)
const BG_BUTTON := Color(0.19, 0.2, 0.23)
const BG_HOVER := Color(0.25, 0.27, 0.31)
const BG_PRESSED := Color(0.36, 0.28, 0.14)
const BORDER := Color(0.28, 0.3, 0.34)

static var _theme: Theme


# ── Theme ────────────────────────────────────────────────────────────────────

# The shared dark theme (built once).
static func theme() -> Theme:
	if _theme != null: return _theme
	var t := Theme.new()
	t.default_font_size = 14

	var panel := _box(BG, 0, BORDER, 1)
	t.set_stylebox("panel", "Panel", panel)
	t.set_stylebox("panel", "PanelContainer", _box(BG_INSET, 6, BORDER, 1))

	t.set_stylebox("normal", "Button", _box(BG_BUTTON, 4, BORDER, 1))
	t.set_stylebox("hover", "Button", _box(BG_HOVER, 4, BORDER, 1))
	t.set_stylebox("pressed", "Button", _box(BG_PRESSED, 4, ACCENT, 1))
	t.set_stylebox("hover_pressed", "Button", _box(BG_PRESSED.lightened(0.1), 4, ACCENT, 1))
	t.set_stylebox("disabled", "Button", _box(BG_BUTTON.darkened(0.35), 4, BORDER.darkened(0.3), 1))
	t.set_stylebox("focus", "Button", StyleBoxEmpty.new())
	t.set_color("font_color", "Button", TEXT)
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_pressed_color", "Button", ACCENT.lightened(0.3))
	t.set_color("font_hover_pressed_color", "Button", ACCENT.lightened(0.4))
	t.set_color("font_disabled_color", "Button", TEXT_DIM.darkened(0.35))
	for kind in ["OptionButton", "CheckBox", "CheckButton", "MenuButton"]:
		t.set_color("font_color", kind, TEXT)
		t.set_color("font_hover_color", kind, Color.WHITE)
		t.set_stylebox("focus", kind, StyleBoxEmpty.new())
	for state in ["normal", "hover", "pressed", "disabled"]:
		t.set_stylebox(state, "OptionButton", t.get_stylebox(state, "Button"))
	var flat := StyleBoxEmpty.new()
	flat.content_margin_left = 2; flat.content_margin_right = 4
	flat.content_margin_top = 2; flat.content_margin_bottom = 2
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		t.set_stylebox(state, "CheckBox", flat)
	t.set_stylebox("hover_pressed", "OptionButton", t.get_stylebox("hover_pressed", "Button"))
	# The default theme's check boxes are dark-on-dark here: draw our own.
	t.set_icon("unchecked", "CheckBox", _check_icon(false, false))
	t.set_icon("checked", "CheckBox", _check_icon(true, false))
	t.set_icon("unchecked_disabled", "CheckBox", _check_icon(false, true))
	t.set_icon("checked_disabled", "CheckBox", _check_icon(true, true))

	var field := _box(BG_INSET, 3, BORDER, 1)
	field.content_margin_left = 6; field.content_margin_right = 6
	t.set_stylebox("normal", "LineEdit", field)
	var field_focus := field.duplicate() as StyleBoxFlat
	field_focus.border_color = ACCENT
	t.set_stylebox("focus", "LineEdit", field_focus)
	var field_ro := field.duplicate() as StyleBoxFlat
	field_ro.bg_color = BG_INSET.lightened(0.04)
	t.set_stylebox("read_only", "LineEdit", field_ro)
	t.set_color("font_color", "LineEdit", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", TEXT_DIM.darkened(0.2))
	t.set_color("caret_color", "LineEdit", ACCENT)
	t.set_stylebox("normal", "TextEdit", field)
	t.set_stylebox("focus", "TextEdit", field_focus)

	t.set_stylebox("panel", "ItemList", _box(BG_INSET, 3, BORDER, 1))
	t.set_stylebox("focus", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("selected", "ItemList", _box(BG_PRESSED, 2, Color(0, 0, 0, 0), 0))
	t.set_stylebox("selected_focus", "ItemList", _box(BG_PRESSED, 2, Color(0, 0, 0, 0), 0))
	t.set_stylebox("hovered", "ItemList", _box(BG_HOVER, 2, Color(0, 0, 0, 0), 0))
	t.set_color("font_color", "ItemList", TEXT)
	t.set_color("font_selected_color", "ItemList", Color.WHITE)
	t.set_color("guide_color", "ItemList", Color(0, 0, 0, 0))

	t.set_stylebox("panel", "PopupMenu", _box(BG.lightened(0.03), 3, BORDER, 1))
	t.set_stylebox("hover", "PopupMenu", _box(BG_PRESSED, 2, Color(0, 0, 0, 0), 0))
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_hover_color", "PopupMenu", Color.WHITE)
	t.set_stylebox("panel", "TooltipPanel", _box(Color(0.05, 0.05, 0.06, 0.96), 3, BORDER, 1))
	t.set_color("font_color", "TooltipLabel", TEXT)

	t.set_color("font_color", "Label", TEXT)
	t.set_constant("separation", "VBoxContainer", 6)
	t.set_constant("separation", "HBoxContainer", 6)
	t.set_constant("separation", "HSeparator", 6)
	var sep := StyleBoxLine.new()
	sep.color = BORDER
	sep.thickness = 1
	t.set_stylebox("separator", "HSeparator", sep)

	# Type variations used by the builders below.
	t.set_type_variation("EdHeader", "Label")
	t.set_color("font_color", "EdHeader", ACCENT)
	t.set_font_size("font_size", "EdHeader", 15)
	t.set_type_variation("EdTitle", "Label")
	t.set_color("font_color", "EdTitle", Color.WHITE)
	t.set_font_size("font_size", "EdTitle", 18)
	t.set_type_variation("EdHint", "Label")
	t.set_color("font_color", "EdHint", TEXT_DIM)
	t.set_font_size("font_size", "EdHint", 12)
	t.set_type_variation("EdSection", "Button")
	t.set_stylebox("normal", "EdSection", _box(BG_INSET.lightened(0.03), 3, Color(0, 0, 0, 0), 0))
	t.set_stylebox("hover", "EdSection", _box(BG_HOVER, 3, Color(0, 0, 0, 0), 0))
	t.set_stylebox("pressed", "EdSection", _box(BG_INSET.lightened(0.03), 3, Color(0, 0, 0, 0), 0))
	t.set_stylebox("hover_pressed", "EdSection", _box(BG_HOVER, 3, Color(0, 0, 0, 0), 0))
	t.set_color("font_color", "EdSection", ACCENT)
	t.set_color("font_pressed_color", "EdSection", ACCENT)
	t.set_color("font_hover_color", "EdSection", ACCENT.lightened(0.2))
	t.set_color("font_hover_pressed_color", "EdSection", ACCENT.lightened(0.2))
	t.set_type_variation("EdNav", "Button")
	t.set_stylebox("normal", "EdNav", _box(BG_BUTTON, 3, Color(0, 0, 0, 0), 0))
	t.set_stylebox("hover", "EdNav", _box(BG_HOVER, 3, Color(0, 0, 0, 0), 0))
	t.set_stylebox("pressed", "EdNav", _box(BG_PRESSED, 3, ACCENT, 1))
	t.set_stylebox("hover_pressed", "EdNav", _box(BG_PRESSED, 3, ACCENT, 1))
	t.set_stylebox("disabled", "EdNav", _box(BG_BUTTON.darkened(0.4), 3, Color(0, 0, 0, 0), 0))
	t.set_font_size("font_size", "EdNav", 13)
	# Translucent backing for text over the 3D view (the status bar).
	t.set_type_variation("EdOverlay", "PanelContainer")
	var overlay := _box(Color(0.05, 0.055, 0.065, 0.72), 4, Color(0, 0, 0, 0), 0)
	overlay.content_margin_left = 10; overlay.content_margin_right = 10
	overlay.content_margin_top = 6; overlay.content_margin_bottom = 6
	t.set_stylebox("panel", "EdOverlay", overlay)
	_theme = t
	return t


# Gives `root` (a side panel, a dialog) and everything under it the theme.
static func apply_theme(root: Control) -> void:
	root.theme = theme()


# 16 px check box: a light 2 px frame around a lifted square (so an
# unchecked box reads clearly on the dark panels), filled with the accent
# when checked.
static func _check_icon(checked: bool, disabled: bool) -> ImageTexture:
	const N := 16
	var border := TEXT_DIM
	var inner := BG_HOVER
	if disabled:
		border = border.darkened(0.45)
		inner = inner.darkened(0.3)
	var img := Image.create(N, N, false, Image.FORMAT_RGBA8)
	img.fill(border)
	img.fill_rect(Rect2i(2, 2, N - 4, N - 4), inner)
	if checked: img.fill_rect(Rect2i(4, 4, N - 8, N - 8), ACCENT.darkened(0.4) if disabled else ACCENT)
	return ImageTexture.create_from_image(img)


static func _box(bg: Color, radius: int, border: Color, border_w: int) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = bg
	b.set_corner_radius_all(radius)
	b.border_color = border
	b.set_border_width_all(border_w)
	b.content_margin_left = 8; b.content_margin_right = 8
	b.content_margin_top = 4; b.content_margin_bottom = 4
	return b


# ── Text ─────────────────────────────────────────────────────────────────────

# Accent-coloured heading of a block of controls.
static func header(parent: Control, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = "EdHeader"
	parent.add_child(l)
	return l


# Small dimmed, wrapping caption: key hints, explanations.
static func hint(parent: Control, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = "EdHint"
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.custom_minimum_size = Vector2(40, 0)  # wraps instead of widening the panel
	parent.add_child(l)
	return l


# Plain wrapping label (e.g. a selection summary that changes at runtime).
static func label(parent: Control, text: String = "") -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.custom_minimum_size = Vector2(40, 0)
	parent.add_child(l)
	return l


static func separator(parent: Control) -> HSeparator:
	var s := HSeparator.new()
	parent.add_child(s)
	return s


# ── Layout ───────────────────────────────────────────────────────────────────

# Collapsible section: a header button that folds the returned body VBox.
# Add the section's controls to the returned VBox.
static func section(parent: Control, title: String, collapsed: bool = false) -> VBoxContainer:
	var holder := VBoxContainer.new()
	holder.add_theme_constant_override("separation", 4)
	parent.add_child(holder)
	var btn := Button.new()
	btn.theme_type_variation = "EdSection"
	btn.toggle_mode = true
	btn.button_pressed = not collapsed
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.focus_mode = Control.FOCUS_NONE
	holder.add_child(btn)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 6)
	margin.add_theme_constant_override("margin_bottom", 4)
	margin.add_child(body)
	holder.add_child(margin)
	var sync := func(open: bool) -> void:
		btn.text = ("▾  " if open else "▸  ") + title
		margin.visible = open
	sync.call(not collapsed)
	btn.toggled.connect(sync)
	return body


# The whole section (header button + body) a section() body belongs to — to
# show / hide the section as one.
static func section_of(body: VBoxContainer) -> VBoxContainer:
	return body.get_parent().get_parent() as VBoxContainer


# A labelled row: fixed-width label, then `control` filling the rest. Returns
# the row (the control is already inside it).
static func row(parent: Control, label_text: String, control: Control, label_w: float = LABEL_W) -> HBoxContainer:
	var r := HBoxContainer.new()
	var l := Label.new()
	l.text = label_text
	l.custom_minimum_size = Vector2(label_w, 0)
	l.clip_text = true
	r.add_child(l)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r.add_child(control)
	parent.add_child(r)
	return r


# Horizontal row of equal-width buttons: items = [[text, Callable], ...] or
# [[text, Callable, tooltip], ...]. Returns the buttons in order.
static func button_row(parent: Control, items: Array) -> Array[Button]:
	var r := HBoxContainer.new()
	parent.add_child(r)
	var out: Array[Button] = []
	for it in items:
		var a := it as Array
		var b := button(r, a[0] as String, a[1] as Callable, (a[2] as String) if a.size() > 2 else "")
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		out.append(b)
	return out


static func button(parent: Control, text: String, on_pressed: Callable, tooltip: String = "") -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tooltip
	b.focus_mode = Control.FOCUS_NONE
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(on_pressed)
	parent.add_child(b)
	return b


# Exclusive toggle buttons in one row (a ButtonGroup), e.g. h1 / h2 / h3,
# after a row label when `label_text` is given. on_pick(name: String) runs
# when one is clicked. Returns name -> Button; keep it in step with state via
# set_toggle().
static func toggle_row(parent: Control, names: Array, selected: String, on_pick: Callable,
		label_text: String = "") -> Dictionary:
	var r := HBoxContainer.new()
	if label_text.is_empty(): parent.add_child(r)
	else: row(parent, label_text, r)
	var group := ButtonGroup.new()
	var out := {}
	for n in names:
		var key := str(n)
		var b := Button.new()
		b.text = key
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = key == selected
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func() -> void: on_pick.call(key))
		r.add_child(b)
		out[key] = b
	return out


# Presses the toggle_row() button `selected` without emitting.
static func set_toggle(buttons: Dictionary, selected: String) -> void:
	for k in buttons:
		var b := buttons[k] as Button
		if b.button_pressed != (k == selected): b.set_pressed_no_signal(k == selected)


static func check(parent: Control, text: String, value: bool, on_toggled: Callable, tooltip: String = "") -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	c.tooltip_text = tooltip
	c.button_pressed = value
	c.focus_mode = Control.FOCUS_NONE
	c.toggled.connect(on_toggled)
	parent.add_child(c)
	return c


# Labelled dropdown. items = Array of strings; on_selected(index: int).
static func option(parent: Control, label_text: String, items: Array, selected: int, on_selected: Callable) -> OptionButton:
	var o := OptionButton.new()
	o.focus_mode = Control.FOCUS_NONE
	o.clip_text = true
	for s in items: o.add_item(str(s))
	if selected >= 0 and selected < o.item_count: o.select(selected)
	o.item_selected.connect(on_selected)
	if label_text.is_empty():
		o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		parent.add_child(o)
	else:
		row(parent, label_text, o)
	return o


# ── Fields ───────────────────────────────────────────────────────────────────

# Labelled numeric field. on_changed(value: float) runs on every edit that
# parses as a number within [min_v, max_v] — half-typed text ("", "-", "0."
# on the way to "0.5", or a value out of range) is ignored, never applied.
# Keep it showing the live value with set_value(). Without a label the field
# fills the row, or is exactly `width` wide when one is given (inline fields).
static func float_field(parent: Control, label_text: String, value: float, on_changed: Callable,
		min_v: float = -INF, max_v: float = INF, tooltip: String = "", width: float = 0.0) -> LineEdit:
	var e := LineEdit.new()
	e.text = fmt(value)
	e.tooltip_text = tooltip
	e.text_changed.connect(func(t: String) -> void:
		var v := parse_float(t, NAN)
		if not is_nan(v) and v >= min_v and v <= max_v: on_changed.call(v))
	return _place_field(parent, label_text, e, width)


# Labelled integer field; same rules as float_field. on_changed(value: int).
static func int_field(parent: Control, label_text: String, value: int, on_changed: Callable,
		min_v: int = -2147483648, max_v: int = 2147483647, tooltip: String = "") -> LineEdit:
	var e := LineEdit.new()
	e.text = str(value)
	e.tooltip_text = tooltip
	e.text_changed.connect(func(t: String) -> void:
		var s := t.strip_edges()
		if s.is_valid_int() and s.to_int() >= min_v and s.to_int() <= max_v: on_changed.call(s.to_int()))
	return _place_field(parent, label_text, e)


# Shared by the numeric fields: size, select-on-focus, and its own row when
# labelled.
static func _place_field(parent: Control, label_text: String, e: LineEdit, width: float = 0.0) -> LineEdit:
	e.custom_minimum_size = Vector2(width if width > 0.0 else FIELD_W, 0)
	e.select_all_on_focus = true
	if not label_text.is_empty():
		row(parent, label_text, e)
		return e
	e.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN if width > 0.0 else Control.SIZE_EXPAND_FILL
	parent.add_child(e)
	return e


# Several numeric fields on one labelled row (e.g. "Scale  min [ ] max [ ]").
# specs = [[value: float, on_changed: Callable(float), min, max, tooltip], ...]
# (min/max/tooltip optional). Returns the fields in order.
static func float_fields_row(parent: Control, label_text: String, specs: Array) -> Array[LineEdit]:
	var box := HBoxContainer.new()
	var out: Array[LineEdit] = []
	for s in specs:
		var a := s as Array
		var e := float_field(box, "", a[0] as float, a[1] as Callable,
			(a[2] as float) if a.size() > 2 else -INF, (a[3] as float) if a.size() > 3 else INF,
			(a[4] as String) if a.size() > 4 else "")
		out.append(e)
	row(parent, label_text, box)
	return out


# Labelled text field. on_submitted(text) runs on Enter; on_changed (optional)
# on every edit.
static func text_field(parent: Control, label_text: String, text: String, on_submitted: Callable,
		placeholder: String = "", on_changed: Callable = Callable()) -> LineEdit:
	var e := LineEdit.new()
	e.text = text
	e.placeholder_text = placeholder
	if on_submitted.is_valid(): e.text_submitted.connect(on_submitted)
	if on_changed.is_valid(): e.text_changed.connect(on_changed)
	if label_text.is_empty():
		e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		parent.add_child(e)
	else:
		row(parent, label_text, e)
	return e


# Shows `value` in a float_field unless the user is typing in it (or it
# already holds that number in another spelling, e.g. "1." vs "1.00").
# `decimals` as in fmt() (3 for values copied from data at mm precision).
static func set_value(field: LineEdit, value: float, decimals: int = 2) -> void:
	if field == null or field.has_focus(): return
	if is_equal_approx(parse_float(field.text, NAN), value): return
	field.text = fmt(value, decimals)


# Same for any text field: replaces the text unless it is being edited.
static func set_text(field: LineEdit, text: String) -> void:
	if field == null or field.has_focus() or field.text == text: return
	field.text = text


# Float from user text, `fallback` when it isn't a number.
static func parse_float(text: String, fallback: float = 0.0) -> float:
	var s := text.strip_edges()
	return s.to_float() if s.is_valid_float() else fallback


# Compact number text: `decimals` at most, no trailing zeros ("1.5", "3").
static func fmt(v: float, decimals: int = 2) -> String:
	var s := "%.*f" % [decimals, v]
	if s.contains("."): s = s.rstrip("0").rstrip(".")
	return "0" if s == "-0" or s.is_empty() else s


# "1 prop", "3 props" (plural defaults to singular + "s").
static func count(n: int, singular: String, plural: String = "") -> String:
	return "%d %s" % [n, singular if n == 1 else (plural if not plural.is_empty() else singular + "s")]


# Slider row: a value label (row child 0, its text is the caller's to write)
# then the slider. on_changed(value: float).
static func slider_row(parent: Control, min_v: float, max_v: float, step: float, value: float,
		on_changed: Callable) -> HSlider:
	var r := HBoxContainer.new()
	var l := Label.new()
	l.custom_minimum_size = Vector2(LABEL_W, 0)
	r.add_child(l)
	var s := HSlider.new()
	s.min_value = min_v; s.max_value = max_v; s.step = step; s.value = value
	s.focus_mode = Control.FOCUS_NONE
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.value_changed.connect(on_changed)
	r.add_child(s)
	parent.add_child(r)
	return s


# The value label of a slider_row().
static func slider_label(slider: HSlider) -> Label:
	return slider.get_parent().get_child(0) as Label


# ── Lists ────────────────────────────────────────────────────────────────────

# ItemList with sane defaults for the panel: fixed height (lists inside the
# page ScrollContainer can't expand), mouse-only.
static func item_list(parent: Control, height: float = 160.0) -> ItemList:
	var l := ItemList.new()
	l.custom_minimum_size = Vector2(0, height)
	l.focus_mode = Control.FOCUS_NONE
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(l)
	return l


# Gives row `row` of `list` the thumbnail of `path` (now if cached, else when
# rendered). Fill such lists after clear_list(), so a late thumbnail never
# lands on a row that has since been refilled with something else.
static func list_thumbnail(list: ItemList, row: int, path: String) -> void:
	if path.is_empty(): return
	var rows := list.get_meta("thumb_paths", {}) as Dictionary
	rows[row] = path
	list.set_meta("thumb_paths", rows)
	var tex := EdThumbnails.request(path, func(p: String, t: Texture2D) -> void:
		if not is_instance_valid(list) or t == null or row >= list.item_count: return
		if (list.get_meta("thumb_paths", {}) as Dictionary).get(row, "") == p: list.set_item_icon(row, t))
	if tex != null: list.set_item_icon(row, tex)


# Empties a list filled with list_thumbnail().
static func clear_list(list: ItemList) -> void:
	list.clear()
	list.set_meta("thumb_paths", {})


# Searchable list of plain names (monster types, item names); see
# EdNamePicker. icon_of(name) -> res:// path of its thumbnail ("" = none).
static func name_picker(parent: Control, names: PackedStringArray, height: float = 150.0,
		icon_of: Callable = Callable()) -> EdNamePicker:
	var p := EdNamePicker.new(height, icon_of)
	parent.add_child(p)
	p.set_names(names)
	return p


# Searchable asset picker (filter + folder dropdown + list, optional
# thumbnails). `category` is an EdAssetCatalog category ("placeable",
# "textures", "materials", "monsters", ...); "" = fill it with set_paths().
# Connect its `asset_selected(path)` / `asset_activated(path)` signals.
static func asset_browser(parent: Control, category: String = "", height: float = 260.0,
		thumbnails: bool = true) -> EdAssetBrowser:
	var b := EdAssetBrowser.new()
	b.list_height = height
	b.thumbnails = thumbnails
	parent.add_child(b)
	if not category.is_empty(): b.set_category(category)
	return b


# ── Dialogs ──────────────────────────────────────────────────────────────────

# Places a panel in the middle of the screen at its minimum size.
static func center_panel(panel: Control) -> void:
	var sz := panel.custom_minimum_size
	panel.anchor_left = 0.5; panel.anchor_right  = 0.5
	panel.anchor_top  = 0.5; panel.anchor_bottom = 0.5
	panel.offset_left = -sz.x * 0.5; panel.offset_right  = sz.x * 0.5
	panel.offset_top  = -sz.y * 0.5; panel.offset_bottom = sz.y * 0.5


# A centered, hidden dialog panel under `parent` with a title and separator;
# returns the body VBox for the form (dialog_of(body) is the Panel). Without
# a title the body starts at the top. Buttons go in the body too
# (dialog_buttons). `panel` lays out an existing Panel (a Panel subclass that
# is the dialog) instead of a new one.
static func dialog_panel(parent: Node, title: String, size: Vector2, margin_x: int = 16,
		panel: Panel = null) -> VBoxContainer:
	if panel == null: panel = Panel.new()
	panel.custom_minimum_size = size
	panel.visible = false
	parent.add_child(panel)
	center_panel(panel)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right"]: margin.add_theme_constant_override("margin_" + side, margin_x)
	for side in ["top", "bottom"]: margin.add_theme_constant_override("margin_" + side, 12)
	panel.add_child(margin)
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	margin.add_child(vbox)
	if not title.is_empty():
		var t := Label.new()
		t.text = title
		t.theme_type_variation = "EdTitle"
		vbox.add_child(t)
		separator(vbox)
	return vbox


# The Panel a dialog_panel() body belongs to.
static func dialog_of(body: VBoxContainer) -> Panel:
	return body.get_parent().get_parent() as Panel


# A dialog's bottom row: a spacer pushes [Cancel  Esc] [<confirm>  Enter] down.
static func dialog_buttons(body: VBoxContainer, confirm_text: String, on_confirm: Callable, on_cancel: Callable) -> void:
	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(spacer)
	separator(body)
	button_row(body, [["Cancel  Esc", on_cancel], [confirm_text + "  Enter", on_confirm]])
