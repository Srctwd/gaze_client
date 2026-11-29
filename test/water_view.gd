extends SceneTree
# Off-screen render of the water: saves user://water_view_<n>.png.
# godot --path . -s res://test/water_view.gd
var _frames := 0
var _cam: Camera3D
var _terrain
# [x, z, height above ground, pitch, yaw]
# [x, z, height above ground, pitch, yaw, sun angle (deg above +x horizon)]
var _shots := [
	[0.0, -30.0, 3.0, 8.0, 0.0, 70.0],
	[32.0, -40.0, 3.0, -8.0, 180.0, 35.0],
	[0.0, -30.0, 3.0, 2.0, -90.0, 6.0],
	[-26.0, -32.0, 3.0, -12.0, 180.0, 50.0],
]
var _shot := 0
var _sky_mat: ShaderMaterial
var _sun: DirectionalLight3D
func _init() -> void:
	var root3d := Node3D.new()
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	var sky := Sky.new()
	_sky_mat = ShaderMaterial.new()
	_sky_mat.shader = load("res://world/sky.gdshader")
	sky.sky_material = _sky_mat
	env.environment.background_mode = Environment.BG_SKY
	env.environment.sky = sky
	env.environment.ambient_light_color = Color(0.7, 0.75, 0.8)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	root3d.add_child(env)
	var sun := DirectionalLight3D.new()
	_sun = sun
	sun.rotation_degrees = Vector3(-50, 200, 0)
	sun.light_energy = 0.2
	sun.shadow_enabled = true
	root3d.add_child(sun)
	var terrain = load("res://world/terrain.gd").new()
	terrain.name = "Terrain"
	_terrain = terrain
	root3d.add_child(terrain)
	_cam = Camera3D.new()
	_cam.far = 400.0
	_cam.cull_mask &= ~(1 << 19)   # as viewmodel.gd does in game: layer 20 is its overlay
	root3d.add_child(_cam)
	get_root().add_child(root3d)
	get_root().size = Vector2i(1280, 720)
func _place() -> void:
	var s: Array = _shots[_shot]
	var wd = _terrain._wd
	var y: float = maxf(wd._get_height_at(s[0], s[1]), -0.1)
	_cam.position = Vector3(s[0], y + s[2], s[1])
	_cam.rotation_degrees = Vector3(s[3], s[4], 0)
	_terrain.set_grass_push(_cam.position)
	var a := deg_to_rad(s[5] as float)
	var sun_dir := Vector3(cos(a), sin(a), 0.0)
	_sun.basis = Basis.looking_at(-sun_dir, Vector3(0, 0, 1))
	var elev := smoothstep(-0.05, 0.15, sun_dir.y)
	_sun.light_energy = elev * 0.2
	_sun.light_color = Color(1.0, 0.45 + 0.55 * elev, 0.1 + 0.9 * elev)
	RenderingServer.global_shader_parameter_set("sky_sun_dir", sun_dir)
	_sky_mat.set_shader_parameter("moon_dir", Vector3(-0.5, 0.6, 0.2).normalized())
func _process(_d: float) -> bool:
	_frames += 1
	if _frames == 2:
		get_root().get_node("Ps2").set_screen(true)   # the game's 448-line view
		_place()
	if _frames % 200 == 0:
		var img := get_root().get_texture().get_image()
		img.save_png(ProjectSettings.globalize_path("user://water_view_%d.png" % _shot))
		_shot += 1
		if _shot >= _shots.size():
			return true
		_place()
	return false
