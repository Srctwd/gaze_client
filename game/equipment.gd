extends Node

const Viewmodel := preload("res://game/viewmodel.gd")

# Where each slot's item goes on a body: the bone-attached `socket` marker
# baked into the model (e.g. HumanMale.tscn's HandGrip/Head) or, on a model
# without one, a fixed `pos`/`rot` off the body root; the prefab's first
# existing marker of `grips` goes on it (ItemPlacement). `view_hand`: our own
# copy in the first-person viewmodel (0 main, 1 off, -1 none). `hide_fp`:
# hidden on ourselves in first person like the rest of the local body —
# worn gear the first-person camera sits inside (the camera is on the Head
# marker). Body armor's fallback sits on the chest bone holding the Back
# marker (`beside`), so it follows the torso; `at_beside` also takes that
# marker's place: the quiver hangs on the back like a bag, but from its own
# socket (placing a slot clears its socket, so sharing Back a bag and a quiver
# would knock each other off), and where on the back is the prefab's
# BackGrip, so it fits every body without per-body markers. `held`: carried, not worn —
# always the plain prefab on the socket, never a body's own cut of it (a
# tunic in the hand is a tunic, not a dressed body). `upright`: a socket made
# beside a bone marker keeps the body's axes (x left, y up, z forward; the
# bone's rest turn undone) rather than the bone's own, so `hang` can be
# written once for every rig. `hang`: a carried weapon slung on the body
# (see _SHEATH_GRIP); `long`: the slot's def instead for a long or two-handed
# item. `stowed`: put away — its lights and particles (a torch's flame, a
# fire sword's) stay off. Not const: Protocol is an autoload, not usable in a
# constant expression.
var _slots := {
	Protocol.SLOT_MAINHAND: {socket = &"HandGrip",    pos = Vector3(0.45, 0.9, 0.1),  rot = Vector3(0, 0, 90),
		grips = [&"HandGrip"] as Array[StringName], view_hand = 0, hide_fp = false, held = true},
	Protocol.SLOT_OFFHAND:  {socket = &"OffHandGrip", pos = Vector3(-0.45, 0.9, 0.1), rot = Vector3(0, 0, -90),
		grips = [&"HandGrip"] as Array[StringName], view_hand = 1, hide_fp = false, held = true},
	Protocol.SLOT_HEADGEAR: {socket = &"Head",        pos = Vector3(0, 1.7, 0),
		grips = [&"HeadGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = true},
	Protocol.SLOT_ARMOR:    {socket = &"Torso",       pos = Vector3(0, 1.2, 0), beside = &"Back",
		grips = [&"ChestGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = true},
	Protocol.SLOT_BAG:      {socket = &"Back",        pos = Vector3(0, 1.0, -0.25),
		grips = [&"BackGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = false},
	Protocol.SLOT_QUIVER:   {socket = &"QuiverBack",  pos = Vector3(0, 1.0, -0.25), beside = &"Back", at_beside = true,
		grips = [&"BackGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = false},
	Protocol.SLOT_POUCH:    {socket = &"Hip",         pos = Vector3(0.25, 0.9, 0),
		grips = [&"HipGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = false},
	# Left hip, blade down and raked back, flat against the leg — drawn by the
	# right hand. Its own socket at the pelvis (not Pouch's Hip, which placing
	# would clear), at the Hip marker's bone since Hip markers sit anywhere on
	# it per body. hide_fp: in first person it would float below the camera
	# with the body hidden. Long items go across the back instead, the upper
	# end over the left shoulder so they cross a quiver's (right) rather than
	# lie along it.
	Protocol.SLOT_SHEATH:   {socket = &"SheathHip",   pos = Vector3(0, 1.0, 0), beside = &"Hip", upright = true,
		grips = [&"SheathGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = true, held = true, stowed = true,
		hang = {tip = Vector3(0, -1, -0.35), flat = Vector3.RIGHT, offset = Vector3(0.24, 0.05, 0.02)},
		long = {socket = &"SheathBack", pos = Vector3(0, 1.0, -0.25), beside = &"Back", at_beside = true,
			grips = [&"SheathGrip", &"HandGrip"] as Array[StringName], view_hand = -1, hide_fp = false, held = true, stowed = true,
			hang = {tip = Vector3(0.55, 1, 0), flat = Vector3.FORWARD, offset = Vector3(0, -0.05, -0.12), center = true}}},
}

# `hang` places the item from its own SheathGrip marker if the
# prefab has one: that point goes on the sheath spot (`offset`, metres at
# reference size off the socket), marker axes on the body's. Without one it is
# worked out from HandGrip, which every prefab already authors for the same
# hand: in that frame the item's longest extent is its length, the farther end
# from the hand its tip (a blade, a club's head), its thinnest side its flat.
# The tip turns to `tip` and the flat to `flat` (socket axes) with the hand's
# point on `offset`, or the item's middle there with `center`.
const _SHEATH_GRIP := &"SheathGrip"
# Longer than this (metres, reference size, longest extent) goes on the back
# even if one-handed (a staff); swords stay on the hip.
const _LONG_SHEATH := 1.1

@onready var _entity_manager: Node = $"../EntityManager"

var _mainhand: Dictionary = {}           # net_id -> item_def_id currently equipped in SLOT_MAINHAND
var _mainhand_quantity: Dictionary = {}  # net_id -> stack count (1 if not stackable, see EquipSync)
# net_id -> {slot: item_def_id}, every unit's last EquipSync per slot — put back
# on a player's body when its model arrives or changes (body_model_changed).
var _equipped: Dictionary = {}
# net_id -> {slot: Array[StringName]}, the body parts each slot's worn prefab
# covers (ItemPrefab.covers).
var _covers: Dictionary = {}

func _ready() -> void:
	Network.equip_synced.connect(_on_equip_synced)
	Network.unit_destroyed.connect(func(net_id: int) -> void:
		_equipped.erase(net_id)
		_covers.erase(net_id))
	_entity_manager.body_model_changed.connect(_on_body_model_changed)
	# Gear is sized by the body's height: re-placed at the new one.
	_entity_manager.body_size_changed.connect(_on_body_model_changed)
	GameState.first_person_changed.connect(func(_fp: bool) -> void: _update_viewmodel.call_deferred())

func get_mainhand_item(net_id: int) -> int:
	return _mainhand.get(net_id, -1)

# The item def id in `slot` per the last EquipSync, -1 (or 0) if empty/unknown.
func get_slot_item(net_id: int, slot: int) -> int:
	return (_equipped.get(net_id, {}) as Dictionary).get(slot, -1)

# 1 for anything non-stackable, or the real stack count while MainHand holds
# a stackable resource (e.g. a pile of arrows/stones) — see HeldStack, item.h.
func get_mainhand_quantity(net_id: int) -> int:
	return _mainhand_quantity.get(net_id, 1)

func _on_equip_synced(net_id: int, slot: int, item_def_id: int, quantity: int) -> void:
	if slot == Protocol.SLOT_MAINHAND:
		_mainhand[net_id] = item_def_id
		_mainhand_quantity[net_id] = quantity
	if not _equipped.has(net_id):
		_equipped[net_id] = {}
	_equipped[net_id][slot] = item_def_id
	# A player's body without its model yet: placed on body_model_changed.
	if _entity_manager.has_model(net_id):
		_place(net_id, slot, item_def_id)

func _on_body_model_changed(net_id: int) -> void:
	var slots: Dictionary = _equipped.get(net_id, {})
	for slot: int in slots:
		_place(net_id, slot, slots[slot])

func _place(net_id: int, slot: int, item_def_id: int) -> void:
	var def: Dictionary = _slots.get(slot, {})
	if def.is_empty():
		return
	var item_name: String = Protocol.item_name_by_id.get(item_def_id, "")
	var held: bool = def.get("held", false)
	var prefab := Protocol.get_item_prefab(item_name) if held else _body_prefab(net_id, item_name)
	var body := _entity_manager.entities.get(net_id) as StaticBody3D
	var fit := _sheath_fit(prefab) if def.has("hang") else {}
	if def.has("long"):
		# Whichever of its sockets the last item hung on is cleared too.
		_clear_socket(body, def.socket)
		_clear_socket(body, def.long.socket)
		var two_handed: bool = (Protocol.item_defs.get(item_def_id, {}) as Dictionary).get("two_handed", false)
		if two_handed or (not fit.is_empty() and (fit.box as AABB).get_longest_axis_size() > _LONG_SHEATH):
			def = def.long
	var socket := _get_or_create_socket(body, def)
	# No prefab (res://assets/items/<Name>.tscn missing) still clears it: the
	# item def has no client-side look yet — render nothing rather than guess.
	for c in socket.get_children():
		c.queue_free()
	var skeleton: Skeleton3D = _entity_manager.body_skeleton(net_id)
	_take_off_skinned(net_id, skeleton, slot)
	var meshes: Array[MeshInstance3D] = []
	var covers: Array[StringName] = []
	if not held and prefab != null:
		var node := prefab.instantiate()
		if node is ItemPrefab:
			covers = (node as ItemPrefab).covers
		meshes = _wear_skinned(skeleton, slot, node)
		node.free()
		for mi in meshes:
			_entity_manager.tint_worn_skin(net_id, mi)
	_set_covers(net_id, slot, covers)
	var item: Node3D = null
	if meshes.is_empty():
		# Held and worn alike: reference size scaled by the body's height.
		var k: float = _entity_manager.body_height(net_id) / ItemPlacement.REFERENCE_HEIGHT
		item = ItemPlacement.place(prefab, socket, def.grips, k)
		if item != null and not fit.is_empty():
			_hang(item, def.hang, fit)
		if item != null and def.get("stowed", false):
			for fx in item.find_children("*", "Light3D", true, false) \
					+ item.find_children("*", "GPUParticles3D", true, false) \
					+ item.find_children("*", "CPUParticles3D", true, false):
				# Out now, before the lights are moved to the HitPoint below.
				fx.get_parent().remove_child(fx)
				fx.queue_free()
		_emit_lights_from_hit_point(body, slot, item, k)
		if item != null:
			meshes.assign(item.find_children("*", "MeshInstance3D", true, false))
	else:
		_emit_lights_from_hit_point(body, slot, null, 1.0)
	if net_id != GameState.player_net_id:
		return
	if def.view_hand >= 0:
		_set_viewmodel_item(def.view_hand, prefab)
	if def.hide_fp:
		# Toggled from then on by entity_manager.set_first_person, since it
		# lives under the body.
		for mi in meshes:
			mi.visible = not GameState.first_person

# The item's prefab for this body: <Name>_<BodyModel>.tscn (e.g.
# Tunic_HumanFemale, a tunic cut and skinned for that body) when there is
# one, else the plain <Name>.tscn every other body wears. Same item on the
# server either way.
func _body_prefab(net_id: int, item_name: String) -> PackedScene:
	var model: String = _entity_manager.body_model_name(net_id)
	if not item_name.is_empty() and not model.is_empty():
		var own := Protocol.get_item_prefab(item_name + "_" + model)
		if own != null:
			return own
	return Protocol.get_item_prefab(item_name)

func _clear_socket(body: StaticBody3D, socket_name: StringName) -> void:
	var socket := body.find_child(socket_name, true, false)
	if socket != null:
		for c in socket.get_children():
			c.queue_free()

# What `hang` needs of a prefab, off a throwaway instance (the socket depends on
# it, so before placing): {authored = has its own SheathGrip, grip = the grip
# ItemPlacement will use, box = its meshes' bounds in that grip's frame, in
# metres at reference size}. Empty for no prefab.
func _sheath_fit(prefab: PackedScene) -> Dictionary:
	if prefab == null:
		return {}
	var node := prefab.instantiate()
	var authored := node.has_node(NodePath(_SHEATH_GRIP))
	var grip := Transform3D.IDENTITY
	if node is ItemPrefab:
		grip = (node as ItemPrefab).get_grip([_SHEATH_GRIP, &"HandGrip"] as Array[StringName])
	var to_grip := grip.affine_inverse()
	var box := AABB()
	var first := true
	for mi: MeshInstance3D in node.find_children("*", "MeshInstance3D", true, false):
		# Its place relative to the prefab's parent, as get_grip's is.
		var rel := Transform3D.IDENTITY
		var n: Node = mi
		while n != null and n is Node3D:
			rel = (n as Node3D).transform * rel
			if n == node:
				break
			n = n.get_parent()
		var b := to_grip * rel * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	node.free()
	return {authored = authored, grip = grip, box = box}

# Turns the placed wrapper (ItemPlacement: scale * grip⁻¹) into
# scale * hang * grip⁻¹: the item as `hang` lays it in socket space instead of
# its grip frame straight on the socket. See _SHEATH_GRIP.
func _hang(wrapper: Node3D, hang: Dictionary, fit: Dictionary) -> void:
	var lay := Transform3D(Basis.IDENTITY, hang.offset)
	if not fit.authored:
		var box: AABB = fit.box
		var size := box.size
		var a := size.max_axis_index()
		var tip := Vector3.ZERO
		tip[a] = 1.0 if box.end[a] > -box.position[a] else -1.0
		var b := (a + 1) % 3
		var c := (a + 2) % 3
		var flat := Vector3.ZERO
		flat[b if size[b] <= size[c] else c] = 1.0
		var want_tip: Vector3 = (hang.tip as Vector3).normalized()
		var want_flat: Vector3 = hang.flat
		want_flat = (want_flat - want_tip * want_tip.dot(want_flat)).normalized()
		# Both frames right-handed, so this turns the item, never mirrors it.
		var turn := Basis(want_tip, want_flat, want_tip.cross(want_flat)) \
				* Basis(tip, flat, tip.cross(flat)).transposed()
		lay = Transform3D(turn, hang.offset)
		if hang.get("center", false):
			lay.origin -= turn * box.get_center()
	var grip: Transform3D = fit.grip
	wrapper.transform = wrapper.transform * grip * lay * grip.affine_inverse()

const _WORN_SLOT_META := &"worn_slot"

# Clothes rigged to the body's own armature (same bone names and rest pose,
# e.g. TunicFemale.glb on HumanFemale's rig): the prefab's skinned meshes move
# onto the body's Skeleton3D, so they bend with every bone instead of riding
# one socket. Sized by the body model's own fit, no ItemPlacement scaling.
# Returns the meshes worn — empty for a prefab with no skinned mesh (or a
# body without a skeleton), which then goes on the slot's socket as usual.
func _wear_skinned(skeleton: Skeleton3D, slot: int, node: Node) -> Array[MeshInstance3D]:
	var worn: Array[MeshInstance3D] = []
	if skeleton == null:
		return worn
	for mi: MeshInstance3D in node.find_children("*", "MeshInstance3D", true, false):
		var own := mi.get_node_or_null(mi.skeleton) as Skeleton3D
		if mi.skin == null or own == null:
			continue
		# Its place relative to its own skeleton, kept on the body's.
		var rel := Transform3D.IDENTITY
		var n: Node = mi
		while n != own and n is Node3D:
			rel = (n as Node3D).transform * rel
			n = n.get_parent()
		mi.get_parent().remove_child(mi)
		mi.owner = null
		# Named after the item, not the mesh it was cut from (a tunic made
		# from the body's Base.002 would clash with the body's own).
		mi.name = String(node.name) if worn.is_empty() else "%s%d" % [node.name, worn.size() + 1]
		mi.set_meta(_WORN_SLOT_META, slot)
		skeleton.add_child(mi)
		mi.transform = rel
		mi.skeleton = NodePath("..")
		worn.append(mi)
	return worn

# Hides the body parts every worn prefab covers, shows the rest.
func _set_covers(net_id: int, slot: int, covers: Array[StringName]) -> void:
	if not _covers.has(net_id):
		_covers[net_id] = {}
	_covers[net_id][slot] = covers
	var hidden := {}
	for s: int in _covers[net_id]:
		for part: StringName in _covers[net_id][s]:
			hidden[part] = true
	_entity_manager.set_covered_body_parts(net_id, hidden)

func _take_off_skinned(net_id: int, skeleton: Skeleton3D, slot: int) -> void:
	if skeleton == null:
		return
	for c in skeleton.get_children():
		if c.get_meta(_WORN_SLOT_META, -1) == slot:
			_entity_manager.untint_worn_skin(net_id, c as MeshInstance3D)
			skeleton.remove_child(c)
			c.queue_free()

func _set_viewmodel_item(hand: int, prefab: PackedScene) -> void:
	if Viewmodel.current != null:
		Viewmodel.current.set_item(hand, prefab)
	_update_viewmodel()

## Lights in this group stay on the item instead (a torch's warm FlameGlow):
## short-range, no shadows, following the flame itself.
const GLOW_GROUP := &"item_glow"

# How far in front of and behind the HitPoint a held light's two copies sit,
# in metres on a reference-height body (scaled by k with it): just outside
# the chest and back, so neither starts inside the body.
const _LIGHT_OFFSET := 0.35

# An item's lights (a torch's) shine from around the holder's HitPoint marker
# on the chest, not from the item: steady while the hand swings, and the same
# spot in first and third person (except GLOW_GROUP ones). Each becomes two shadow-casting lights, one
# in front of the chest and one behind, each at half the authored energy, so
# the holder's own body only blocks each one toward the other's side: lit
# front and back by its own torch and never shadowed by it, while walls and
# everyone else still cast shadows (and stop the light going through walls).
# Kept in a per-slot holder, cleared on every re-place of the slot; the holder
# cancels the scale above it, so the lights keep their authored range. Front
# is the body's +Z (models face +Z), taken when placed: the holder then turns
# with the chest bone. A body without a HitPoint keeps them on the item.
func _emit_lights_from_hit_point(body: StaticBody3D, slot: int, item: Node3D, k: float) -> void:
	var hit_point := body.find_child("HitPoint", true, false) as Node3D
	if hit_point == null:
		return
	var holder_name := "ItemLights%d" % slot
	var old := hit_point.get_node_or_null(holder_name)
	if old != null:
		hit_point.remove_child(old)
		old.queue_free()
	if item == null:
		return
	var lights := item.find_children("*", "Light3D", true, false).filter(
		func(l: Node) -> bool: return not l.is_in_group(GLOW_GROUP))
	if lights.is_empty():
		return
	var holder := Node3D.new()
	holder.name = holder_name
	holder.scale = Vector3.ONE / hit_point.global_transform.basis.get_scale()
	hit_point.add_child(holder)
	var forward := body.global_transform.basis.z.normalized() * _LIGHT_OFFSET * k
	var offset := holder.global_transform.basis.inverse() * forward
	for light: Light3D in lights:
		light.get_parent().remove_child(light)
		light.light_energy *= 0.5
		light.shadow_enabled = true
		var back := light.duplicate() as Light3D
		light.transform = Transform3D(Basis.IDENTITY, offset)
		back.transform = Transform3D(Basis.IDENTITY, -offset)
		holder.add_child(light)
		holder.add_child(back)

# Our own MainHand/OffHand items on the body: hidden in first person, where
# the viewmodel draws its own copies instead, like the rest of our body
# (entity_manager.set_first_person only covers MeshInstance3D, not a torch's
# particles). Their lights, on the HitPoint, stay on — the viewmodel copies
# have none, apart from their GLOW_GROUP glow, which replaces the body's.
func _update_viewmodel() -> void:
	var body := _entity_manager.entities.get(GameState.player_net_id) as StaticBody3D
	if body == null:
		return
	var fp := GameState.first_person
	for slot: int in [Protocol.SLOT_MAINHAND, Protocol.SLOT_OFFHAND]:
		var hand := _get_or_create_socket(body, _slots[slot])
		for gi in hand.find_children("*", "GeometryInstance3D", true, false):
			(gi as GeometryInstance3D).visible = not fp
		# The viewmodel copy's glow takes over, at the torch we actually see.
		for glow in hand.get_tree().get_nodes_in_group(GLOW_GROUP):
			if hand.is_ancestor_of(glow):
				(glow as Light3D).visible = not fp

# The slot's socket on `body`: the model's own bone-attached marker if it has
# one (tracks the actual bone), else made once at the slot's fixed offset.
func _get_or_create_socket(body: StaticBody3D, def: Dictionary) -> Node3D:
	var socket := body.find_child(def.socket, true, false) as Node3D
	if socket != null:
		return socket
	socket = Node3D.new()
	socket.name = def.socket
	var beside: Node3D = null
	if def.has("beside"):
		beside = body.find_child(def.beside, true, false) as Node3D
	if beside != null and beside.get_parent() is BoneAttachment3D:
		var bone := beside.get_parent() as BoneAttachment3D
		if def.get("at_beside", false):
			socket.transform = beside.transform
		elif def.get("upright", false):
			socket.basis = _bone_rest_basis(bone).inverse()
		bone.add_child(socket)
		return socket
	socket.position = def.pos
	socket.rotation_degrees = def.get("rot", Vector3.ZERO)
	body.add_child(socket)
	return socket

# The attachment's bone's turn in its skeleton at rest. Skeleton space is the
# body's own (y up, facing +z: the Chest attachments are unturned in it), so
# undoing this gives a socket on the bone with the body's axes, which then
# follows the bone as it moves.
func _bone_rest_basis(bone: BoneAttachment3D) -> Basis:
	var skeleton := bone.get_parent() as Skeleton3D
	if skeleton == null:
		return Basis.IDENTITY
	var idx := skeleton.find_bone(bone.bone_name)
	if idx < 0:
		return Basis.IDENTITY
	return skeleton.get_bone_global_rest(idx).basis.orthonormalized()
