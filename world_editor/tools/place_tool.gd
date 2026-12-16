class_name PlaceTool
extends Node3D

# Base for a place-mode tool — one page of the side panel (Objects, Water,
# Props, Biomes, Chunks, Walls, Spawns, Paint, Entities). main.gd owns the
# world, camera (ed._cam), type tables (ed._types), undo (ed._undo) and the
# status line, and routes input to whichever tool is active; each tool owns
# its own state, preview and panel page.
#
# Every hook is a no-op here, so a tool only overrides what it uses. Hooks are
# only called while this tool is the active one, except on_world_loaded,
# on_world_changed and build_page. Each tool registers in main.gd's
# _page_defs() (page title, nav group) and _place_picks() (number keys).

var ed: WorldEditor  # main.gd


# ── Shared preview helpers ───────────────────────────────────────────────────

# Unshaded, alpha-blended material for previews (ghosts, discs, rectangles).
static func flat_mat(color: Color, no_depth_test: bool = false, double_sided: bool = true) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = no_depth_test
	if double_sided: m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


# The green see-through overlay a placement ghost is drawn with.
static func ghost_mat() -> StandardMaterial3D:
	return flat_mat(Color(0.4, 1.0, 0.4, 0.35), false, false)


# Editor-only copies of models (ghosts, placed props/objects) must never be
# hit by the editor's own raycasts.
static func disable_collision(node: Node) -> void:
	for body in node.find_children("*", "CollisionObject3D", true, false):
		(body as CollisionObject3D).collision_layer = 0
		(body as CollisionObject3D).collision_mask  = 0


# Turns an instantiated model into a placement ghost: no collision, every
# mesh overlaid with ghost_mat().
static func ghostify(node: Node3D) -> void:
	disable_collision(node)
	var meshes: Array = node.find_children("*", "MeshInstance3D", true, false)
	if node is MeshInstance3D: meshes.append(node)
	for mi in meshes:
		(mi as MeshInstance3D).material_overlay = ghost_mat()


# A flat horizontal rectangle preview (water rect, chunk outline): a Node3D
# holding one PlaneMesh MeshInstance3D (get_child(0)) with a flat_mat().
static func plane_ghost(color: Color, size: Vector2 = Vector2.ONE) -> Node3D:
	var plane := PlaneMesh.new()
	plane.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = plane
	mi.material_override = flat_mat(color)
	var root := Node3D.new()
	root.add_child(mi)
	return root


# Billboard text over a marker (spawners, entities), drawn through walls.
static func label_3d(text: String, color: Color, font_size: int = 48) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.modulate = color
	l.outline_size = 8
	l.font_size = font_size
	l.pixel_size = 0.01
	return l


# An AoiSet under `parent` that builds the items near the camera (see
# aoi_set.gd for the three callables).
static func make_aoi(parent: Node, items: Callable, footprint: Callable, build: Callable) -> AoiSet:
	var aoi := AoiSet.new()
	parent.add_child(aoi)
	aoi.setup(items, footprint, build)
	return aoi


# A point footprint (x, z) for make_aoi.
static func point_footprint(d: Dictionary) -> Rect2:
	return Rect2(float(d["x"]), float(d["z"]), 0.0, 0.0)


# ── Hooks ────────────────────────────────────────────────────────────────────

# Fill this tool's page of the side panel. `vbox` already sits inside the
# page's ScrollContainer, under the page title/description; build with EdUi.
func build_page(_vbox: VBoxContainer) -> void:
	pass


# One-line description shown under the page title ("" = main.gd's default).
func page_description() -> String:
	return ""


# The page just became the visible one (via the nav, Tab or number keys):
# refresh lists derived from data that may have changed elsewhere.
func on_page_shown() -> void:
	pass


# Every frame while this tool's page is the visible one (wherever the
# cursor is): keep widgets in step with state changed by keys, the wheel,
# undo or other pages. Only touch what changed — it runs every frame.
func sync_page() -> void:
	pass


# A world was opened / created — rebuild anything derived from ed._wd.
func on_world_loaded() -> void:
	pass


# The open world's contents were rewritten in place (fragment import): refresh
# views derived from it, but keep tool state and anything not stored in it.
func on_world_changed() -> void:
	pass


# Left mouse button pressed / released over the 3D view (not over the UI).
# A press is always followed by a release: when the cursor slides onto the UI
# mid-press, main.gd cancels an open drag (cancel()) and sends the release.
func on_lmb(_pressed: bool, _event: InputEventMouseButton) -> void:
	pass


# Mouse wheel: dir = +1 (up) or -1 (down).
func on_scroll(_dir: int) -> void:
	pass


# Delete key pressed; `hit` is the point under the cursor.
func on_delete(_event: InputEventKey, _hit: Vector3) -> void:
	pass


# Any other key pressed in place mode (after the shared ones: number keys,
# Delete, Ctrl shortcuts). Return true when this tool used it.
func on_key(_event: InputEventKey) -> bool:
	return false


# Esc: abort an in-progress drag. Returns a status message when something
# was cancelled, "" when there was nothing to cancel (Esc then shows / hides
# the side panel).
func cancel() -> String:
	return ""


# Every frame while active and the cursor is over the 3D view (never while it
# is over the side panel or a dialog — then deactivate() runs instead): update
# the preview, apply held-button actions.
func update(_delta: float, _mouse: Vector2, _hit: Vector3) -> void:
	pass


# Every frame while active, wherever the cursor is (keys work over the UI too,
# like the terrain brushes): apply held-key actions at `hit`, the point under
# the cursor.
func held_keys(_delta: float, _hit: Vector3) -> void:
	pass


# True while a mouse drag is in progress — undo/redo waits until it ends.
func is_dragging() -> bool:
	return false


# Another tool (or terrain mode) took over, or the cursor moved onto the UI:
# hide previews and highlights. update() resumes when the cursor is back.
func deactivate() -> void:
	pass


# Radius of the shared ground ring main.gd draws under the cursor, or < 0
# for none: tools whose preview already shows their footprint (ghost model,
# disc, rectangle) return -1 so a second, unrelated ring doesn't mislead.
func brush_radius() -> float:
	return -1.0


# Undo: the history this tool's Ctrl+Z works on ("" = none).
func undo_feature() -> String:
	return ""


# Undo by snapshot diff: a deep copy of everything this tool edits, or null
# when the tool records its own steps instead (walls, cells). main.gd compares
# it after every mouse/key release, once nothing is held or being typed, and
# records a step when it changed, so a tool needs no undo code of its own
# beyond these two hooks.
func undo_snapshot() -> Variant:
	return null


# Make `snap` (from undo_snapshot) the live state and refresh the views. Must
# copy out of it: main.gd keeps `snap` as the new comparison base.
func undo_restore(_snap: Variant) -> void:
	pass


# Second line of the status bar while this tool is active.
func status_hint() -> String:
	return ""
