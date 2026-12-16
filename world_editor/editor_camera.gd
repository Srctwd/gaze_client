class_name EdCamera
extends Camera3D

# The editor's free-fly camera: [RMB] look, [WASD] move, [Space]/[Shift]
# up/down, plus the mouse rays everything in the 3D view is aimed with.
# main.gd routes the input (fly() each frame, look() on RMB motion).

const SPEED := 20.0          # metres per second
const LOOK_SENS := 0.003     # radians per pixel
const RAY_LENGTH := 2000.0

var yaw := 0.0
var pitch := -0.4
var pos := Vector3(0.0, 20.0, 30.0)


func _ready() -> void:
	apply()
	var fill := OmniLight3D.new()
	fill.omni_range   = 40.0
	fill.light_energy = 1.2
	fill.light_color  = Color(1.0, 0.95, 0.85)
	add_child(fill)


func apply() -> void:
	position = pos
	rotation = Vector3(pitch, yaw, 0.0)


# WASD / Space / Shift, polled. Ctrl is a shortcut modifier (Ctrl+S,
# Ctrl+Shift+S, Ctrl+D...), never movement.
func fly(delta: float) -> void:
	if Input.is_key_pressed(KEY_CTRL): return
	var speed := SPEED * delta
	var b := global_transform.basis
	if Input.is_key_pressed(KEY_W):     pos -= b.z * speed
	if Input.is_key_pressed(KEY_S):     pos += b.z * speed
	if Input.is_key_pressed(KEY_A):     pos -= b.x * speed
	if Input.is_key_pressed(KEY_D):     pos += b.x * speed
	if Input.is_key_pressed(KEY_SPACE): pos.y += speed
	if Input.is_key_pressed(KEY_SHIFT): pos.y -= speed


# RMB-drag mouse motion.
func look(relative: Vector2) -> void:
	yaw  -= relative.x * LOOK_SENS
	pitch = clampf(pitch - relative.y * LOOK_SENS, -1.5, 0.2)


# Looks at `p` from the current direction, backed off enough to see
# something `size` metres across.
func focus_on(p: Vector3, size: float = 10.0) -> void:
	var back := Basis.from_euler(Vector3(pitch, yaw, 0.0)) * Vector3(0, 0, 1)
	pos = p + back * clampf(size * 1.5, 6.0, 250.0)


# Drops the camera above the centre of `wd`. How far back/up scales with the
# world's size, so a single chunk fills the view and a big range still fits.
func frame_world(wd: EditorWorldData) -> void:
	if wd == null: return
	var span := wd.world_size()
	var center_x := wd.world_ox + span.x * 0.5
	var center_z := wd.world_oz + span.y * 0.5
	var ground_y := wd._get_height_at(center_x, center_z)
	if is_nan(ground_y): ground_y = 0.0
	var back := clampf(maxf(span.x, span.y) * 0.9, 12.0, 220.0)
	yaw   = 0.0
	pitch = -0.5
	pos   = Vector3(center_x, ground_y + back * 0.55, center_z + back)


# ── Mouse rays ───────────────────────────────────────────────────────────────

# Physics hit under the screen point `mouse` ({} = nothing): position, collider...
func raycast(mouse: Vector2) -> Dictionary:
	var origin := project_ray_origin(mouse)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + project_ray_normal(mouse) * RAY_LENGTH)
	return get_world_3d().direct_space_state.intersect_ray(query)


# The ground (anything with collision) under `mouse`, or where the ray meets
# y = 0 when it hits nothing.
# The ground (or anything with collision) under the mouse cursor.
func cursor_hit() -> Vector3:
	return raycast_or_plane(get_viewport().get_mouse_position())


func raycast_or_plane(mouse: Vector2) -> Vector3:
	var hit := raycast(mouse)
	if not hit.is_empty(): return hit.position
	var origin := project_ray_origin(mouse)
	var dir := project_ray_normal(mouse)
	if absf(dir.y) < 0.001: return Vector3.ZERO
	return origin + dir * maxf(-origin.y / dir.y, 0.0)


# Where the ray under `mouse` meets the horizontal plane at height `y` (in
# front of the camera), or null.
func ray_at_y(mouse: Vector2, y: float) -> Variant:
	return ray_plane_y(project_ray_origin(mouse), project_ray_normal(mouse), y)


static func ray_plane_y(origin: Vector3, dir: Vector3, y: float) -> Variant:
	if absf(dir.y) <= 0.0001: return null
	var t := (y - origin.y) / dir.y
	if t <= 0.0: return null
	return origin + dir * t
