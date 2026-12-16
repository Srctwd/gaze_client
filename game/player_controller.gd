extends Node

@onready var _camera:         CameraController = $"../Camera3D"
@onready var _targeting                       = $"../Targeting"
@onready var _entity_manager: Node             = $"../EntityManager"

var floor_items:      Node = null
var talent_tree_ui:   Node = null
var equipment:        Node = null  # set externally; used to tell E+B which direction to toggle
var _last_intent   := Vector2.ZERO
var _last_yaw      := 0.0
var _last_pitch    := 0.0
var _e_held        := 0.0
const _AIM_THRESHOLD  := 0.005  # rad (~0.3°) of look change before a fresh MoveIntent
const _PICKUP_HOLD    := 0.15
const _INTERACT_RANGE := 3.0
const _PICKUP_RANGE   := 3.0
const _LOOK_RANGE     := 10.0
const _LOOK_COLOR     := Color(0.3, 1.0, 0.3)  # green
const _LOOK_DURATION  := 2.5  # seconds a Look stays up (NPC speech: 6)
const _LOOK_ITEM_HEIGHT := 0.4  # a floor item's Look text, meters above where it lies

# Shift+<digit> Looks at a gear slot: the item there says its base stats over
# your own unit (an empty slot says nothing). Gear slot order, Sheath on 0.
const _LOOK_SLOT_KEYS := {
	KEY_1: Protocol.SLOT_MAINHAND, KEY_2: Protocol.SLOT_OFFHAND,
	KEY_3: Protocol.SLOT_HEADGEAR, KEY_4: Protocol.SLOT_ARMOR,
	KEY_5: Protocol.SLOT_GLOVES,   KEY_6: Protocol.SLOT_BOOTS,
	KEY_7: Protocol.SLOT_BAG,      KEY_8: Protocol.SLOT_NECKLACE,
	KEY_9: Protocol.SLOT_TRINKET,  KEY_0: Protocol.SLOT_SHEATH,
}

const _BAG_DIGIT_KEYS := {
	KEY_1: 0, KEY_2: 1, KEY_3: 2, KEY_4: 3, KEY_5: 4,
	KEY_6: 5, KEY_7: 6, KEY_8: 7, KEY_9: 8,
}

# Shift+B Looks inside your bag: asks the server for whichever slot holds it
# — a hand carrying it (MainHand, then OffHand), else the Bag slot — and the
# answer (InspectItemResponse) is listed in green over your own unit. One
# request only: the server keeps a single pending instant action per player
# (ActionTable::queue_instant), so a second one the same tick replaces it.

func _ready() -> void:
	Network.item_inspected.connect(_on_item_inspected)

func _process(delta: float) -> void:
	if GameState.player_net_id == -1 or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED or GameState.chat_typing:
		return
	var intent := _get_intent()
	var yaw    := _camera.yaw
	var pitch  := _camera.pitch
	if intent != _last_intent or absf(yaw - _last_yaw) >= _AIM_THRESHOLD \
			or absf(pitch - _last_pitch) >= _AIM_THRESHOLD:
		_last_intent = intent
		_last_yaw    = yaw
		_last_pitch  = pitch
		_send_intent(intent, yaw, pitch)
	if Input.is_key_pressed(KEY_E):
		_e_held += delta
		if _e_held >= _PICKUP_HOLD:
			_e_held = -INF
			# A chest we haven't looted (as far as the server has told us) or
			# a berry bush wins over floor items; once a chest answers
			# "opened"/"already opened" it drops out, so items on or under it
			# stay reachable. A bare bush stays in, so it can say so.
			var chest_id := _pick_interactable_chest()
			if chest_id != -1:
				Network.send(Protocol.pkt_interact_entity(chest_id))
				return
			var item_id: int = -1
			if floor_items != null:
				item_id = _targeting.pick_aimed_item(floor_items._items)
				if item_id != -1 and not _is_item_in_pickup_range(item_id):
					item_id = -1
			if item_id != -1:
				Network.send(Protocol.pkt_pickup(item_id))
			else:
				_try_interact_frozenstarlight()
	else:
		_e_held = 0.0

func _pick_interactable_chest() -> int:
	if not _entity_manager.entities.has(GameState.player_net_id):
		return -1
	var player_pos: Vector3 = (_entity_manager.entities[GameState.player_net_id] as StaticBody3D).position
	var candidates := {}
	for net_id: int in _entity_manager.chests:
		if _entity_manager.opened_chests.has(net_id):
			continue
		var body := _entity_manager.entities.get(net_id) as Node3D
		if body != null and player_pos.distance_to(body.position) <= _INTERACT_RANGE:
			candidates[net_id] = body
	for net_id: int in _entity_manager.bushes:
		var body := _entity_manager.entities.get(net_id) as Node3D
		if body != null and player_pos.distance_to(body.position) <= _INTERACT_RANGE:
			candidates[net_id] = body
	return _targeting.pick_aimed_item(candidates)

func _is_item_in_pickup_range(item_id: int) -> bool:
	if not _entity_manager.entities.has(GameState.player_net_id):
		return false
	var player_pos: Vector3 = (_entity_manager.entities[GameState.player_net_id] as StaticBody3D).position
	var item_node := floor_items._items.get(item_id) as Node3D
	if item_node == null:
		return false
	return player_pos.distance_to(item_node.position) <= _PICKUP_RANGE

func _try_interact_frozenstarlight() -> void:
	if not _entity_manager.entities.has(GameState.player_net_id):
		return
	var player_pos: Vector3 = (_entity_manager.entities[GameState.player_net_id] as StaticBody3D).position
	var best_id := -1
	var best_dist := _INTERACT_RANGE
	for net_id: int in _entity_manager.starlights:
		var body := _entity_manager.entities.get(net_id) as Node3D
		if body == null:
			continue
		var d := Vector2(player_pos.x - body.position.x, player_pos.z - body.position.z).length()
		if d <= best_dist:
			best_dist = d
			best_id = net_id
	if best_id == -1:
		return
	if talent_tree_ui != null:
		talent_tree_ui.expect_open()
	Network.send(Protocol.pkt_interact_entity(best_id))

func _get_intent() -> Vector2:
	var x := float(int(Input.is_key_pressed(KEY_D)) - int(Input.is_key_pressed(KEY_A)))
	var z := float(int(Input.is_key_pressed(KEY_S)) - int(Input.is_key_pressed(KEY_W)))
	var yaw: float = _camera.yaw
	var forward := Vector2(-sin(yaw), -cos(yaw))
	var right   := Vector2( cos(yaw), -sin(yaw))
	var dir := forward * (-z) + right * x
	if dir.length_squared() > 0.0:
		dir = dir.normalized()
	return dir

func _input(event: InputEvent) -> void:
	if GameState.player_net_id == -1 or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED or GameState.chat_typing:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		if Input.is_key_pressed(KEY_SHIFT):
			_look_at_aim()
			return
		_sync_aim()
		var aimed_id: int = _targeting.pick_aimed_unit()
		Network.send(Protocol.pkt_action(Protocol.ACTION_REQ_ATTACK, aimed_id if aimed_id != -1 else 0))
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if Input.is_key_pressed(KEY_E):
		match event.keycode:
			KEY_1:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_OFFHAND))
				return
			KEY_2:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_OFFHAND))
				return
			KEY_3:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_HEADGEAR))
				return
			KEY_4:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_ARMOR))
				return
			KEY_5:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_POUCH))
				return
			KEY_TAB:
				Network.send(Protocol.pkt_slot_swap(Protocol.SLOT_MAINHAND, Protocol.SLOT_SHEATH))
				return
			KEY_B:
				# Same combo either direction, like the other E+<slot> swaps above —
				# an empty MainHand means the bag (if any) is already stowed in the
				# Bag slot, so this toggle brings it back instead of trying (and
				# silently failing server-side) to stow an empty hand again.
				var mainhand_item: int = equipment.get_mainhand_item(GameState.player_net_id) if equipment != null else -1
				if mainhand_item <= 0:
					Network.send(Protocol.pkt_bag_unequip())
				else:
					Network.send(Protocol.pkt_equip_bag_toggle())
				return
	if Input.is_key_pressed(KEY_B) and _BAG_DIGIT_KEYS.has(event.keycode):
		Network.send(Protocol.pkt_bag_slot_swap(_BAG_DIGIT_KEYS[event.keycode]))
		return
	if Input.is_key_pressed(KEY_SHIFT) and event.keycode == KEY_B:
		_look_in_bag()
		return
	if Input.is_key_pressed(KEY_SHIFT) and _LOOK_SLOT_KEYS.has(event.keycode):
		_look_at_slot(_LOOK_SLOT_KEYS[event.keycode])
		return
	if event.keycode == KEY_1:
		_sync_aim()
		var aimed_id: int = _targeting.pick_aimed_unit()
		Network.send(Protocol.pkt_cast(0, aimed_id if aimed_id != -1 else 0))
	if event.keycode == KEY_2:
		Network.send(Protocol.pkt_cast(1, 0))
	if event.keycode == KEY_3:
		Network.send(Protocol.pkt_cast(2, 0))  # Blink
	if event.keycode == KEY_4:
		Network.send(Protocol.pkt_cast(3, 0))  # Translocate
	if event.keycode == KEY_5:
		Network.send(Protocol.pkt_cast(4, 0))  # Heal (self)
	if event.keycode == KEY_TAB:
		# Auto action: the server repeats our last attack/spell until Tab
		# again, another action, or it can't happen any more.
		Network.send(Protocol.pkt_auto_action_toggle())
	if event.keycode == KEY_SPACE:
		Network.send(Protocol.pkt_action(Protocol.ACTION_REQ_JUMP))
	if event.keycode == KEY_G:
		Network.send(Protocol.pkt_action(Protocol.ACTION_REQ_DROP))

# Sends the exact current aim right before an action request. The server locks
# a windup's shot to the aim it has when the action starts, and MoveIntent is
# otherwise only sent past _AIM_THRESHOLD, so a small look adjustment just
# before the click would leave that aim slightly stale.
func _sync_aim() -> void:
	_last_intent = _get_intent()
	_last_yaw    = _camera.yaw
	_last_pitch  = _camera.pitch
	_send_intent(_last_intent, _last_yaw, _last_pitch)

func _send_intent(dir: Vector2, rot_y: float, pitch: float) -> void:
	if not Network.is_connected_to_server():
		return
	Network.send(Protocol.pkt_move_intent(dir, rot_y, pitch))

# Force-sends a zero move intent so the server stops the player immediately —
# used when chat typing opens, since _process() stops sending updates at all
# while GameState.chat_typing is true, and whatever intent was last sent
# (e.g. still holding W) would otherwise keep the player moving server-side.
func stop_movement() -> void:
	_last_intent = Vector2.ZERO
	_last_yaw    = _camera.yaw
	_last_pitch  = _camera.pitch
	_send_intent(_last_intent, _last_yaw, _last_pitch)

func _look_in_bag() -> void:
	var slot := Protocol.SLOT_BAG
	if equipment != null:
		for hand in [Protocol.SLOT_MAINHAND, Protocol.SLOT_OFFHAND]:
			var held: int = equipment.get_slot_item(GameState.player_net_id, hand)
			if Protocol.item_defs.get(held, {}).get("bag_capacity", 0) > 0:
				slot = hand
				break
	print("[look] asking for bag contents in slot %d" % slot)
	Network.send(Protocol.pkt_inspect_item(slot))

# The Shift+B answer, one line per item:
#   Bag [6]:
#   [Sword]
#   [Arrow] x2
func _on_item_inspected(container_def_id: int, contents: Array) -> void:
	var text := _container_text(container_def_id, contents)
	print("[look] %s" % text.replace("\n", " "))
	_entity_manager.say(GameState.player_net_id, text, _LOOK_COLOR, null, 0.0, _LOOK_DURATION)

# Also a floor container's Shift+LMB Look (its contents came with SpawnFloorItem).
func _container_text(container_def_id: int, contents: Array) -> String:
	var def: Dictionary = Protocol.item_defs.get(container_def_id, {})
	var lines: Array[String] = ["%s [%d]:" % [def.get("name", "?"), def.get("bag_capacity", 0)]]
	for slot: Dictionary in contents:
		var def_id: int = slot.def_id
		if def_id == 0:
			continue
		var line := "[%s]" % Protocol.item_name_by_id.get(def_id, "?")
		lines.append(line if slot.quantity <= 1 else "%s x%d" % [line, slot.quantity])
	if lines.size() == 1:
		lines.append("(empty)")
	return "\n".join(lines)

# Look (Shift+LMB): whatever is aimed at describes itself in green. For now
# that's floor items — the item says its name and base stats over itself; a
# floor container also prints its contents (they arrived with its
# SpawnFloorItem, see floor_items.gd — no round trip).
func _look_at_aim() -> void:
	if floor_items == null or not _entity_manager.entities.has(GameState.player_net_id):
		return
	var item_id: int = _targeting.pick_aimed_item(floor_items._items)
	if item_id == -1:
		print("[look] no floor item aimed (%d known)" % floor_items._items.size())
		return
	var node := floor_items._items[item_id] as Node3D
	var player_pos: Vector3 = (_entity_manager.entities[GameState.player_net_id] as StaticBody3D).position
	if player_pos.distance_to(node.position) > _LOOK_RANGE:
		print("[look] aimed floor item is %.1f m away (max %.0f)" % [player_pos.distance_to(node.position), _LOOK_RANGE])
		return
	var data: Dictionary = floor_items.get_item_data(item_id)
	if data.is_empty():
		return
	var def: Dictionary = Protocol.item_defs.get(data.def_id, {})
	if def.is_empty():
		return
	# A container (a dropped bag) lists its contents over itself, like Shift+B.
	var text: String = _container_text(data.def_id, data.contents) if def.bag_capacity > 0 \
		else Protocol.item_look_text(data.def_id)
	print("[look] %s" % text.replace("\n", " "))
	_entity_manager.say(item_id, text, _LOOK_COLOR, node, _LOOK_ITEM_HEIGHT, _LOOK_DURATION)

# A container (the bag, in hand or worn) shows its contents like Shift+B
# instead of its stats.
func _look_at_slot(slot: int) -> void:
	if equipment == null:
		return
	var def_id: int = equipment.get_slot_item(GameState.player_net_id, slot)
	if Protocol.item_defs.get(def_id, {}).get("bag_capacity", 0) > 0:
		print("[look] asking for container contents in slot %d" % slot)
		Network.send(Protocol.pkt_inspect_item(slot))
		return
	var text: String = Protocol.item_look_text(def_id)
	print("[look] slot %d: %s" % [slot, text if not text.is_empty() else "(empty)"])
	if not text.is_empty():
		_entity_manager.say(GameState.player_net_id, text, _LOOK_COLOR, null, 0.0, _LOOK_DURATION)
