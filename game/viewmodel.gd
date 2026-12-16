extends CanvasLayer
## First-person held items, drawn over the 3D view like UI so walls never hide
## them. Held items here are on LAYER; the main camera never draws that layer,
## and this overlay's camera — a copy of the main one — draws only it, into a
## transparent SubViewport sharing the main World3D (same lights and environment). Under ps2.gd's post layer (-1),
## so PS2 dither and line filter apply to it too.
##
## A camera only uses the lights whose layers it sees, so every Light3D (sun,
## moon, torches, effects) also gets LAYER, or the held items render unlit.
##
## The held items here are their own copies (set_item), on the hands of a
## first-person rig in front of the overlay camera: our own character's body
## (race and sex, from Appearances; a male human until that's known), mesh
## hidden, its head at the eye, holding them on its FirstPersonHandGrip/
## FirstPersonOffHandGrip markers (tuned for the view, apart from the
## HandGrip/OffHandGrip the body in the world holds by). Those markers are in
## body space — children of the body's root, not of a hand bone — so they're
## authored where the item sits in the Idle pose, on the body's axes; from
## there the item follows only the hand's motion away from Idle (the swing),
## carried rigidly around the hand. It plays its Swing on our melee windups and swings,
## Idle otherwise — not Walk, whose arms are just a different still pose, so
## switching to it (on every network tick that says we moved) jolted them. equipment.gd hides the body's copies in
## first person.

const LAYER := 1 << 19   # render layer 20

const _DEFAULT_RIG_SCENE := preload("res://assets/characters/human_male/HumanMale.tscn")
const _RIG_HEIGHT := ItemPlacement.REFERENCE_HEIGHT   # m, a human player body's
const _HAND_MARKERS: Array[String] = ["FirstPersonHandGrip", "FirstPersonOffHandGrip"]
# The bone-attached grips whose motion the first-person ones follow.
const _BONE_MARKERS: Array[String] = ["HandGrip", "OffHandGrip"]
# Where Swing's windup ends: the hand cocked at head height, before the chop.
const _SWING_IMPACT := 0.6
# Same as entity_manager.gd's windup handling.
const _WINDUP_MIN_SPEED := 0.6

static var current   # the one under the main camera, for equipment.gd (untyped: no class_name)

var _main: Camera3D
var _view: SubViewport
var _cam: Camera3D
var _rig: Node3D
var _rig_scene: PackedScene = _DEFAULT_RIG_SCENE
var _anim: AnimationPlayer
var _hands: Array[Node3D] = []    # [main hand, off hand] holders the items go on, in rig space
var _view_grips: Array[Transform3D] = []   # the first-person markers, in rig space
var _bones: Array[Node3D] = []    # the HandGrip/OffHandGrip each hand follows (null: stays put)
var _idle_inv: Array[Transform3D] = []   # inverse of each of those in the Idle pose, rig space
var _items: Array[PackedScene] = [null, null]   # what set_item put in each hand, kept across rig swaps
# Holding a windup's end pose. Only the server ends it: ActionOk, a cancel
# (ActionWindup with ACTION_NOTHING), or a FreeAimShot (a ranged attack).
var _winding_up := false
var _swinging := false


func _ready() -> void:
	layer = -2
	process_priority = 1000   # after everything that moves the main camera (entity_manager, input)
	_main = get_parent() as Camera3D
	_main.cull_mask &= ~LAYER

	var box := SubViewportContainer.new()
	box.stretch = true
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_view = SubViewport.new()
	_view.transparent_bg = true
	_view.gui_disable_input = true
	_cam = Camera3D.new()
	_cam.cull_mask = LAYER
	_view.add_child(_cam)
	box.add_child(_view)
	add_child(box)
	_cam.current = true
	_make_rig()
	current = self

	for light in get_tree().root.find_children("*", "Light3D", true, false):
		_light_on_layer(light)
	get_tree().node_added.connect(_light_on_layer)
	GameState.first_person_changed.connect(_set_on)
	_set_on(GameState.first_person)
	# The held items are the local player's: a new one (death, relog) starts
	# empty-handed, since the server sends EquipSync only for filled slots.
	GameState.player_id_changed.connect(func(_id: int) -> void:
		for hand in _hands.size():
			set_item(hand, null))
	Network.action_windup.connect(_on_action_windup)
	Network.action_ok.connect(_on_action_ok)
	Network.free_aim_shot.connect(_on_free_aim_shot)
	Appearances.appearance_known.connect(_on_appearance_known)


# Our own character's look: the rig becomes its race and sex's body, still
# holding what it held — if that body has first-person markers; otherwise the
# default human's.
func _on_appearance_known(net_id: int, race: int, sex: int, _color: Color) -> void:
	if net_id != GameState.player_net_id:
		return
	var scene := Races.model(race, sex)
	if not _has_view_markers(scene):
		scene = _DEFAULT_RIG_SCENE
	if scene == _rig_scene:
		return
	_rig_scene = scene
	_rig.queue_free()
	_winding_up = false
	_swinging = false
	_make_rig()
	for hand in _items.size():
		set_item(hand, _items[hand])


static func _has_view_markers(scene: PackedScene) -> bool:
	var state := scene.get_state()
	var found := 0
	for i in state.get_node_count():
		if String(state.get_node_name(i)) in _HAND_MARKERS:
			found += 1
	return found == _HAND_MARKERS.size()


# The rig faces the view (models face +Z, the camera looks down -Z), standing
# so its Head marker, in the Idle pose, is at the camera; the first-person
# markers place the held items from there. Its own mesh is hidden; it's in the
# shared world, where the main camera would see it.
func _make_rig() -> void:
	_rig = _rig_scene.instantiate() as Node3D
	# Fit like entity_manager.gd fits a body to its height.
	_rig.scale = Vector3.ONE * _RIG_HEIGHT / ModelBounds.rest_aabb(_rig).end.y
	_rig.rotation.y = PI
	_cam.add_child(_rig)
	for mi in _rig.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).visible = false
	_anim = _rig.find_child("AnimationPlayer", true, false) as AnimationPlayer
	_anim.get_animation("Idle").loop_mode = Animation.LOOP_LINEAR
	_anim.speed_scale *= 2.0   # TEMP: 2x speed for testing
	_anim.animation_finished.connect(func(_clip: StringName) -> void: _swinging = false)
	_anim.play("Idle")
	_anim.seek(0.0, true)
	_rig.position = -(_rig.basis * _posed_in_rig(_rig.find_child("Head", true, false) as Node3D).origin)
	_hands.clear()
	_view_grips.clear()
	_bones.clear()
	_idle_inv.clear()
	for i in _HAND_MARKERS.size():
		var holder := Node3D.new()
		holder.name = _HAND_MARKERS[i] + "Holder"
		_rig.add_child(holder)
		_hands.append(holder)
		_view_grips.append(_in_rig(_rig.find_child(_HAND_MARKERS[i], true, false) as Node3D))
		var bone := _rig.find_child(_BONE_MARKERS[i], true, false) as Node3D
		if bone != null and not (bone.get_parent() is BoneAttachment3D):
			bone = null
		_bones.append(bone)
		_idle_inv.append(_posed_in_rig(bone).affine_inverse() if bone != null else Transform3D.IDENTITY)
	_follow_hands()


# A node's static transform in rig space (the first-person markers: plain
# children of the body, no bones in between).
func _in_rig(node: Node3D) -> Transform3D:
	var xform := Transform3D.IDENTITY
	while node != _rig:
		xform = node.transform * xform
		node = node.get_parent_node_3d()
	return xform


# Each holder on its body-space marker, moved by its hand's motion since the
# Idle pose: (hand now) * (hand at Idle)^-1 carries the marker rigidly with
# the hand, and is identity at Idle.
func _follow_hands() -> void:
	for i in _hands.size():
		var delta := Transform3D.IDENTITY
		if _bones[i] != null:
			delta = _posed_in_rig(_bones[i]) * _idle_inv[i]
		_hands[i].transform = delta * _view_grips[i]


# A marker on a BoneAttachment3D, in rig space, at the skeleton's current pose
# (the attachment itself only catches up on the skeleton's next update).
func _posed_in_rig(marker: Node3D) -> Transform3D:
	var attachment := marker.get_parent() as BoneAttachment3D
	var skeleton := attachment.get_parent() as Skeleton3D
	var xform := skeleton.get_bone_global_pose(skeleton.find_bone(attachment.bone_name)) * marker.transform
	var node: Node = skeleton
	while node != _rig:
		xform = (node as Node3D).transform * xform
		node = node.get_parent()
	return xform


## Shows `prefab` in hand 0 (main) or 1 (off), replacing what was there; null
## empties it. Placed like equipment.gd does on a body's grip markers, but on
## the hand's body-space first-person marker (see _follow_hands) and by the
## item's FirstPersonGrip marker (falling back to its HandGrip).
## Lights are left to the body's copy (equipment.gd moves them to its
## HitPoint), which stays in the world, so a torch doesn't light everything twice
## — except a flame's warm glow (equipment.gd GLOW_GROUP), kept on the torch we see.
func set_item(hand: int, prefab: PackedScene) -> void:
	_items[hand] = prefab
	for c in _hands[hand].get_children():
		c.queue_free()
	if prefab == null:
		return
	# Reference size: the rig is a reference-height body.
	var wrapper := ItemPlacement.place(prefab, _hands[hand], [&"FirstPersonGrip", &"HandGrip"])
	for gi in wrapper.find_children("*", "GeometryInstance3D", true, false):
		(gi as GeometryInstance3D).layers = LAYER
	for light in wrapper.find_children("*", "Light3D", true, false):
		(light as Light3D).visible = light.is_in_group(&"item_glow")   # equipment.gd GLOW_GROUP


# Windup: Swing up to its cocked pose, stretched over the windup, held until
# the server resolves it (see _winding_up).
func _on_action_windup(actor_id: int, action_type: int, windup: float) -> void:
	if actor_id != GameState.player_net_id:
		return
	if action_type == Protocol.ACTION_NOTHING:
		_winding_up = false
		_swinging = false
	elif action_type == Protocol.ACTION_ATTACK or action_type == Protocol.ACTION_ABILITY:
		_anim.stop(true)
		_anim.play_section("Swing", 0.0, _SWING_IMPACT, -1, maxf(_SWING_IMPACT / maxf(windup, 0.01), _WINDUP_MIN_SPEED))
		_winding_up = true
		_swinging = true


# Swing: the chop, from the cocked pose if there was a windup.
func _on_action_ok(actor_id: int, effect: int, _target_id: int, action_type: int) -> void:
	if actor_id != GameState.player_net_id:
		return
	var was_winding_up := _winding_up
	_winding_up = false
	if action_type != Protocol.ACTION_ATTACK or effect != Protocol.EFFECT_SWING:
		_swinging = false
		return
	_anim.stop(true)
	if was_winding_up:
		_anim.play_section("Swing", _SWING_IMPACT)
		# Or the first frame shows the clip's start (stop() rewound it).
		_anim.seek(_SWING_IMPACT, true)
	else:
		_anim.play("Swing")
	_swinging = true


# A ranged attack resolves as a FreeAimShot, not an ActionOk.
func _on_free_aim_shot(actor_id: int, _origin: Vector3, _yaw: float, _pitch: float, _speed: float, _range: float, _effect: int) -> void:
	if actor_id != GameState.player_net_id:
		return
	_winding_up = false
	_swinging = false


# Back to Idle once a swing ends or the server ends a windup.
func _drive_rig() -> void:
	if _winding_up or _swinging:
		return
	if _anim.current_animation != "Idle":
		_anim.play("Idle", 0.15)   # Swing ends a couple of cm off Idle's pose


func _light_on_layer(node: Node) -> void:
	if node is Light3D:
		(node as Light3D).layers |= LAYER


func _set_on(on: bool) -> void:
	visible = on
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED


# Last in the frame's process step, so the copy lands in the same frame as the
# main camera's own move (a copy made at frame_pre_draw only reaches the
# renderer a frame late). The 3D scaling follows the main view's, i.e. ps2.gd's
# 448-line mode; set only on change, since a new value rebuilds the buffers.
func _process(_delta: float) -> void:
	if not visible or not _main.is_inside_tree():
		return
	_drive_rig()
	_follow_hands()
	_cam.global_transform = _main.global_transform
	_cam.near = _main.near
	_cam.far  = _main.far
	_cam.keep_aspect = _main.keep_aspect
	_cam.fov = _main.fov
	var vp := get_viewport()
	if _view.scaling_3d_mode != vp.scaling_3d_mode:
		_view.scaling_3d_mode = vp.scaling_3d_mode
	if _view.scaling_3d_scale != vp.scaling_3d_scale:
		_view.scaling_3d_scale = vp.scaling_3d_scale
