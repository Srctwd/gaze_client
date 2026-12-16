class_name EdThumbnails
extends Node

# Lazily rendered asset thumbnails for EdAssetBrowser, cached in memory.
#
#   var tex := EdThumbnails.request(path, func(path, tex): ...)
#
# returns the cached texture right away, or null and queues the path; the
# callback runs once it is ready (tex may be null: nothing to show). Images
# are their own thumbnail. Scenes/models and materials load on a worker
# thread, then render one at a time in an off-screen SubViewport — only the
# meshes are copied in, never the scene itself, so no game script runs.
# Disabled under the headless display server (no renderer to draw with).

const SIZE := 64

static var _inst: EdThumbnails
static var _cache: Dictionary = {}    # path -> Texture2D (null = no thumbnail)

var _queue: Array[String] = []
var _waiters: Dictionary = {}         # path -> Array[Callable]
var _running := false
var _vp: SubViewport
var _cam: Camera3D
var _stage: Node3D


static func enabled() -> bool:
	return DisplayServer.get_name() != "headless"


static func request(path: String, on_ready: Callable) -> Texture2D:
	if _cache.has(path): return _cache[path] as Texture2D
	if not enabled(): return null
	var ext := path.get_extension().to_lower()
	if ext in EdAssetCatalog.IMAGE_EXTS:
		# An image is its own thumbnail — loaded on demand, nothing to render.
		var tex := load(path) as Texture2D if ResourceLoader.exists(path) else null
		_cache[path] = tex
		return tex
	var inst := _instance()
	if inst == null: return null
	if not inst._waiters.has(path):
		inst._waiters[path] = []
		inst._queue.append(path)
	(inst._waiters[path] as Array).append(on_ready)
	if not inst._running: inst._pump()
	return null


static func clear_cache() -> void:
	_cache.clear()


static func _instance() -> EdThumbnails:
	if is_instance_valid(_inst): return _inst
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null: return null
	_inst = EdThumbnails.new()
	_inst.name = "EdThumbnails"
	tree.root.add_child.call_deferred(_inst)
	return _inst


func _make_stage() -> void:
	_vp = SubViewport.new()
	_vp.size = Vector2i(SIZE, SIZE)
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_4X
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_vp)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_CLEAR_COLOR
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.75, 0.75, 0.8)
	e.ambient_light_energy = 0.8
	env.environment = e
	_vp.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-0.9, 0.6, 0.0)
	sun.light_energy = 1.4
	_vp.add_child(sun)
	_cam = Camera3D.new()
	_cam.fov = 30.0
	_vp.add_child(_cam)
	_stage = Node3D.new()
	_vp.add_child(_stage)


func _pump() -> void:
	_running = true
	if not is_inside_tree(): await tree_entered
	if _vp == null: _make_stage()
	while not _queue.is_empty():
		var path: String = _queue.pop_front()
		var tex: Texture2D = null
		if ResourceLoader.exists(path):
			var res := await _load_threaded(path)
			if res != null:
				tex = await _render(res)
		_cache[path] = tex
		var cbs: Array = _waiters.get(path, [])
		_waiters.erase(path)
		for cb in cbs:
			if (cb as Callable).is_valid(): (cb as Callable).call(path, tex)
	_running = false


func _load_threaded(path: String) -> Resource:
	if ResourceLoader.has_cached(path): return load(path)
	if ResourceLoader.load_threaded_request(path) != OK: return null
	while ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await get_tree().process_frame
	if ResourceLoader.load_threaded_get_status(path) != ResourceLoader.THREAD_LOAD_LOADED: return null
	return ResourceLoader.load_threaded_get(path)


# Copies the meshes of `res` (a scene, a mesh or a material on a sphere) onto
# the stage, frames them and grabs one frame.
func _render(res: Resource) -> Texture2D:
	for c in _stage.get_children(): c.free()
	var aabb := AABB()
	var first := true
	for m in _meshes_of(res):
		var mi := m as MeshInstance3D
		_stage.add_child(mi)
		var b := mi.transform * mi.mesh.get_aabb()
		aabb = b if first else aabb.merge(b)
		first = false
	if first: return null
	var center := aabb.get_center()
	var radius := maxf(aabb.size.length() * 0.5, 0.01)
	var dist := radius / sin(deg_to_rad(_cam.fov * 0.5)) * 0.85
	var dir := Vector3(0.75, 0.55, 1.0).normalized()
	_cam.near = maxf(dist * 0.01, 0.005)
	_cam.far = dist * 4.0
	_cam.look_at_from_position(center + dir * dist, center)
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	var img := _vp.get_texture().get_image()
	for c in _stage.get_children(): c.free()
	if img == null or img.is_empty(): return null
	return ImageTexture.create_from_image(img)


# Fresh MeshInstance3Ds standing in for `res`, with their transforms relative
# to the scene root. The instantiated scene is never added to the tree.
func _meshes_of(res: Resource) -> Array:
	var out: Array = []
	if res is Mesh:
		var mi := MeshInstance3D.new()
		mi.mesh = res as Mesh
		out.append(mi)
	elif res is Material:
		var sphere := SphereMesh.new()
		sphere.radius = 0.5; sphere.height = 1.0
		var mi := MeshInstance3D.new()
		mi.mesh = sphere
		mi.material_override = res as Material
		out.append(mi)
	elif res is PackedScene:
		var root := (res as PackedScene).instantiate()
		if root == null: return out
		var nodes: Array = [root]
		nodes.append_array(root.find_children("*", "MeshInstance3D", true, false))
		for n in nodes:
			if not (n is MeshInstance3D) or (n as MeshInstance3D).mesh == null: continue
			if not (n as MeshInstance3D).visible: continue
			var src := n as MeshInstance3D
			var mi := MeshInstance3D.new()
			mi.mesh = src.mesh
			mi.material_override = src.material_override
			for s in range(src.get_surface_override_material_count()):
				var mat := src.get_surface_override_material(s)
				if mat != null: mi.set_surface_override_material(s, mat)
			mi.transform = _to_root(src, root)
			out.append(mi)
		root.free()
	return out


static func _to_root(n: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	var p := n
	while p != null and p != root:
		if p is Node3D: t = (p as Node3D).transform * t
		p = p.get_parent()
	return t
