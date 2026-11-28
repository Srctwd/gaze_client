class_name ItemPlacement
## The one rule for putting an item prefab anywhere: a body's socket (held or
## worn, same thing), the floor, the first-person hand.
##
## Prefabs are authored at real size (metres) as seen on the reference body —
## a human player, REFERENCE_HEIGHT tall. Placing one:
##   - cancels every scale above the socket (a body model's Armature/import
##     scale, the fit to its server height) — body internals never leak into
##     item size;
##   - keeps the socket's own local scale: a per-body adjustment authored in
##     the body's .tscn (e.g. scale a big-headed race's Head marker up and
##     every helmet fits it);
##   - multiplies by `k`, which on a body is its height / REFERENCE_HEIGHT, so
##     gear grows and shrinks with the body (Wild Growth, small races).
## On the floor and in the first-person hand, k is 1: reference size.

## A human player's drawn height: stone_gaze models.json "Player", radius 0.3
## + height 1.7 (bodies are drawn radius + height tall, see entity_manager.gd
## _apply_body_size).
const REFERENCE_HEIGHT := 2.0


## Instantiates `prefab` under `socket`, its first existing grip marker of
## `grips` (ItemPrefab.get_grip) on the socket's origin and axes, at `k` times
## reference size. Returns the wrapper holding it (null for a null prefab).
## `socket` must be inside the tree (its parents' scale is read).
static func place(prefab: PackedScene, socket: Node3D, grips: Array[StringName], k: float = 1.0) -> Node3D:
	if prefab == null:
		return null
	var node := prefab.instantiate()
	var grip := Transform3D.IDENTITY
	if node is ItemPrefab:
		grip = (node as ItemPrefab).get_grip(grips)
	var above := Vector3.ONE
	var parent := socket.get_parent_node_3d()
	if parent != null:
		above = parent.global_transform.basis.get_scale()
	var wrapper := Node3D.new()
	wrapper.transform = Transform3D(Basis().scaled(Vector3.ONE * k / above)) * grip.affine_inverse()
	wrapper.add_child(node)
	socket.add_child(wrapper)
	return wrapper
