class_name EdAssetBrowser
extends VBoxContainer

# Searchable asset picker for side-panel pages: a filter field, a folder
# dropdown and a list of short names (tooltip = full res:// path), with
# thumbnails rendered lazily in the background (EdThumbnails). Build it with
# EdUi.asset_browser(parent, category) and connect the signals.
#
# Paths come from EdAssetCatalog (set_category) or any list (set_paths);
# add_extra_paths() appends paths the catalog doesn't know (e.g. a prop type
# a loaded world uses from outside res://assets) so they can still be picked.

signal asset_selected(path: String)   # clicked / picked in the list
signal asset_activated(path: String)  # double-clicked

var list_height := 260.0
var thumbnails := true

var _filter: LineEdit
var _folder: OptionButton
var _list: ItemList
var _count: Label
var _paths := PackedStringArray()   # everything this browser offers, sorted
var _extra := PackedStringArray()   # appended by add_extra_paths
var _selected := ""
var _category := ""
var _row_of: Dictionary = {}        # path -> list index, for the current filter


func _init() -> void:
	add_theme_constant_override("separation", 4)
	var top := HBoxContainer.new()
	add_child(top)
	_filter = LineEdit.new()
	_filter.placeholder_text = "Search…"
	_filter.clear_button_enabled = true
	_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter.text_changed.connect(func(_t: String) -> void: _refill())
	top.add_child(_filter)
	_folder = OptionButton.new()
	_folder.focus_mode = Control.FOCUS_NONE
	_folder.clip_text = true
	_folder.custom_minimum_size = Vector2(110, 0)
	_folder.tooltip_text = "Folder"
	_folder.item_selected.connect(func(_i: int) -> void: _refill())
	top.add_child(_folder)

	_list = ItemList.new()
	_list.focus_mode = Control.FOCUS_NONE
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.same_column_width = true
	_list.item_selected.connect(_on_item_selected)
	_list.item_activated.connect(func(i: int) -> void: asset_activated.emit(_list.get_item_metadata(i) as String))
	add_child(_list)

	_count = Label.new()
	_count.theme_type_variation = "EdHint"
	add_child(_count)


func _ready() -> void:
	_list.custom_minimum_size = Vector2(0, list_height)
	var icon := 40 if thumbnails else 0
	if icon > 0:
		_list.fixed_icon_size = Vector2i(icon, icon)
		_list.icon_mode = ItemList.ICON_MODE_LEFT


# Offer every path of an EdAssetCatalog category.
func set_category(category: String) -> void:
	_category = category
	set_paths(EdAssetCatalog.paths(category))


# Re-read the category from disk (EdAssetCatalog.rescan()) and refill.
func rescan() -> void:
	EdAssetCatalog.rescan()
	if not _category.is_empty(): set_paths(EdAssetCatalog.paths(_category))


func set_paths(paths: PackedStringArray) -> void:
	_paths = PackedStringArray(paths)
	_paths.sort()
	_rebuild_folders()
	_refill()


# Paths shown in addition to set_paths' (kept across set_paths calls).
func set_extra_paths(paths: PackedStringArray) -> void:
	_extra = PackedStringArray()
	for p in paths:
		if not _paths.has(p): _extra.append(p)
	_rebuild_folders()
	_refill()


func get_paths() -> PackedStringArray:
	var all := PackedStringArray(_paths)
	all.append_array(_extra)
	return all


func get_selected_path() -> String:
	return _selected


# Highlights `path` (no signal unless `emit`); "" clears the selection. A
# path hidden by the filter stays selected and shows once the filter allows.
func select_path(path: String, emit: bool = false) -> void:
	_selected = path
	_list.deselect_all()
	if _row_of.has(path):
		_list.select(_row_of[path] as int)
		_list.ensure_current_is_visible()
	if emit and not path.is_empty(): asset_selected.emit(path)


# Moves the selection by `dir` rows within the visible (filtered) list and
# emits asset_selected. Returns the new path ("" when the list is empty).
func cycle(dir: int) -> String:
	if _list.item_count == 0: return ""
	var i: int = _row_of.get(_selected, -1)
	i = (i + dir + _list.item_count) % _list.item_count if i >= 0 else (0 if dir > 0 else _list.item_count - 1)
	var p := _list.get_item_metadata(i) as String
	select_path(p, true)
	return p


func get_item_list() -> ItemList:
	return _list


func set_filter_text(text: String) -> void:
	_filter.text = text
	_refill()


func _rebuild_folders() -> void:
	var keep := _folder.get_item_text(_folder.selected) if _folder.selected > 0 else ""
	var groups := {}
	for p in get_paths(): groups[EdAssetCatalog.group_of(p)] = true
	var names := PackedStringArray(groups.keys())
	names.sort()
	_folder.clear()
	_folder.add_item("All folders")
	for n in names: _folder.add_item(n)
	_folder.visible = names.size() > 1
	_folder.select(0)
	for i in range(1, _folder.item_count):
		if _folder.get_item_text(i) == keep: _folder.select(i)


func _refill() -> void:
	var group := _folder.get_item_text(_folder.selected) if _folder.selected > 0 else ""
	var shown := EdAssetCatalog.filter_paths(get_paths(), _filter.text)
	_list.clear()
	_row_of = {}
	var total := 0
	for p in shown:
		if not group.is_empty() and EdAssetCatalog.group_of(p) != group: continue
		var i := _list.add_item(EdAssetCatalog.display_name(p))
		_list.set_item_metadata(i, p)
		_list.set_item_tooltip(i, p)
		_row_of[p] = i
		total += 1
		if thumbnails:
			var tex := EdThumbnails.request(p, _on_thumbnail)
			if tex != null: _list.set_item_icon(i, tex)
	if _row_of.has(_selected):
		_list.select(_row_of[_selected] as int)
		_list.ensure_current_is_visible()
	_count.text = "%d of %d" % [total, get_paths().size()]


func _on_thumbnail(path: String, tex: Texture2D) -> void:
	if not is_instance_valid(_list) or tex == null or not _row_of.has(path): return
	var i := _row_of[path] as int
	if i < _list.item_count and (_list.get_item_metadata(i) as String) == path:
		_list.set_item_icon(i, tex)


func _on_item_selected(i: int) -> void:
	_selected = _list.get_item_metadata(i) as String
	asset_selected.emit(_selected)
