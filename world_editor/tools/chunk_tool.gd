extends "res://world_editor/tools/place_tool.gd"

# Chunks page (key 3): LMB on the grid outside the world adds a chunk there,
# growing chunks_x / chunks_z as needed. Not undoable.

var _ghost: Node3D

const COLOR_FREE  := Color(0.3, 0.85, 0.3, 0.35)
const COLOR_TAKEN := Color(0.85, 0.3, 0.3, 0.35)


func page_description() -> String:
	return "Grow the world: click an empty grid cell next to it to add a chunk."


var _info: Label  # the world grid summary


func build_page(vbox: VBoxContainer) -> void:
	var grid := EdUi.section(vbox, "World grid")
	_info = EdUi.label(grid, "")
	EdUi.button(grid, "Frame world", ed.frame_world, "Fly the camera back over the middle of the world")
	var add := EdUi.section(vbox, "Add a chunk")
	EdUi.hint(add, "[LMB] on the grid next to the world adds a chunk there: green = free, red = already a chunk. chunks_x / chunks_z grow as needed.")
	EdUi.hint(add, "Adding a chunk can't be undone; the world is marked unsaved.")
	EdUi.hint(add, "[Delete] removes the nearest object and [Scroll] sets the object radius, as on the Objects page (Ctrl+Z undoes objects here).")
	var kinds := EdUi.section(vbox, "Cave and ocean chunks")
	EdUi.hint(kinds, "Chunk kinds are set in terrain mode: [C] toggles a cave chunk, [O] an ocean chunk, at the cursor. The Terrain page has buttons for both.")
	EdUi.button(kinds, "Go to Terrain  Tab", func() -> void: ed._panel.pick_page("terrain"))


func sync_page() -> void:
	if _info == null: return
	var t := "No world open"
	var wd := ed._wd
	if wd != null:
		var caves := 0
		var oceans := 0
		for c in wd._chunks:
			var ty := (c as Dictionary)["type"] as int
			if EditorWorldData.is_cave_type(ty): caves += 1
			if EditorWorldData.is_ocean_type(ty): oceans += 1
		t = "%dx%d chunks of %.0f m (%d cells @ %s m)\nGrid (%d, %d) to (%d, %d)\n%d cave, %d ocean" % [
			wd.chunks_x, wd.chunks_z, wd.chunk_span(), wd.chunk_cells, EdUi.fmt(wd.cell_size),
			wd.origin_cx, wd.origin_cz, wd.origin_cx + wd.chunks_x - 1, wd.origin_cz + wd.chunks_z - 1,
			caves, oceans]
	if _info.text != t: _info.text = t


func on_lmb(pressed: bool, _event: InputEventMouseButton) -> void:
	if not pressed: return
	var c := ed._wd.chunk_cell_at(ed._cam.cursor_hit())
	var cx := ed._wd.origin_cx + c.x
	var cz := ed._wd.origin_cz + c.y
	if not ed._wd.add_chunk_at(cx, cz):
		ed._set_status("Chunk already exists at (%d, %d)" % [cx, cz])
		return
	ed._respawn_world()
	ed._undo.mark_dirty()
	ed._set_status("Added chunk (%d, %d) — world now %dx%d" % [cx, cz, ed._wd.chunks_x, ed._wd.chunks_z])


# Delete, Scroll and Ctrl+Z act on static objects, as they always did in
# chunk mode (it shared the Objects tool).
func on_scroll(dir: int) -> void:
	ed._object_tool.on_scroll(dir)


func on_delete(event: InputEventKey, hit: Vector3) -> void:
	ed._object_tool.on_delete(event, hit)


func undo_feature() -> String:
	return "objects"


func update(_delta: float, _mouse: Vector2, hit: Vector3) -> void:
	var span := ed._wd.chunk_span()
	if _ghost == null:
		_ghost = plane_ghost(COLOR_FREE)
		add_child(_ghost)
	var mi := _ghost.get_child(0) as MeshInstance3D
	(mi.mesh as PlaneMesh).size = Vector2(span, span)
	var c := ed._wd.chunk_cell_at(hit)
	var taken := ed._wd.has_chunk_cell(c)
	(mi.material_override as StandardMaterial3D).albedo_color = COLOR_TAKEN if taken else COLOR_FREE
	_ghost.position = ed._wd.chunk_cell_center(c, 0.15)
	_ghost.visible = true


func deactivate() -> void:
	if _ghost: _ghost.visible = false


func status_hint() -> String:
	return "[LMB] add chunk  [Delete] remove nearest object  — current: Chunk (green=valid red=occupied)"
