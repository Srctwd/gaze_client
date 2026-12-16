class_name EdNamePicker
extends VBoxContainer

# Searchable list of plain names (monster types, item names — not asset
# paths, so not an EdAssetBrowser): a filter field over an ItemList, with a
# lazily rendered thumbnail per name when `icon_of(name) -> res:// path` is
# given. Mouse-only list; the filter is the only thing that takes keys.
# Build it with EdUi.name_picker(parent, names, height, icon_of).

signal picked(name: String)      # clicked
signal activated(name: String)   # double-clicked

var _filter: LineEdit
var _list: ItemList
var _names := PackedStringArray()
var _icon_of: Callable
var _icon_path: Dictionary = {}  # name -> resolved thumbnail path ("" = none)
var _selected := ""


func _init(height: float = 150.0, icon_of: Callable = Callable()) -> void:
	_icon_of = icon_of if EdThumbnails.enabled() else Callable()
	add_theme_constant_override("separation", 4)
	_filter = LineEdit.new()
	_filter.placeholder_text = "Search…"
	_filter.clear_button_enabled = true
	_filter.text_changed.connect(func(_t: String) -> void: _refill())
	add_child(_filter)
	_list = ItemList.new()
	_list.focus_mode = Control.FOCUS_NONE
	_list.custom_minimum_size = Vector2(0, height)
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _icon_of.is_valid():
		_list.fixed_icon_size = Vector2i(32, 32)
	_list.item_selected.connect(func(i: int) -> void:
		var n := _list.get_item_metadata(i) as String
		if n.is_empty(): return
		_selected = n
		picked.emit(n))
	_list.item_activated.connect(func(i: int) -> void:
		var n := _list.get_item_metadata(i) as String
		if not n.is_empty(): activated.emit(n))
	add_child(_list)


func set_names(names: PackedStringArray) -> void:
	_names = PackedStringArray(names)
	_refill()


func get_selected() -> String:
	return _selected


# Highlights `n` without emitting; a name hidden by the filter stays
# selected and shows again once the filter allows.
func select_name(n: String) -> void:
	_selected = n
	_list.deselect_all()
	for i in _list.item_count:
		if (_list.get_item_metadata(i) as String) == n:
			_list.select(i)
			_list.ensure_current_is_visible()
			return


func _thumb_path(n: String) -> String:
	if not _icon_of.is_valid(): return ""
	if not _icon_path.has(n): _icon_path[n] = _icon_of.call(n) as String
	return _icon_path[n] as String


func _refill() -> void:
	_list.clear()
	var q := _filter.text.strip_edges().to_lower()
	for n in _names:
		if not q.is_empty() and not n.to_lower().contains(q): continue
		var i := _list.add_item(n)
		_list.set_item_metadata(i, n)
		var p := _thumb_path(n)
		if p.is_empty(): continue
		_list.set_item_tooltip(i, "%s\n%s" % [n, p])
		var tex := EdThumbnails.request(p, _on_thumbnail)
		if tex != null: _list.set_item_icon(i, tex)
	if _list.item_count == 0:
		var i := _list.add_item("No match" if not _names.is_empty() else "Nothing to pick")
		_list.set_item_metadata(i, "")
		_list.set_item_disabled(i, true)
		_list.set_item_selectable(i, false)
	select_name(_selected)


func _on_thumbnail(path: String, tex: Texture2D) -> void:
	if tex == null or not is_instance_valid(_list): return
	for i in _list.item_count:
		if _thumb_path(_list.get_item_metadata(i) as String) == path: _list.set_item_icon(i, tex)
