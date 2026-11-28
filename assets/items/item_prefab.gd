extends Node3D
class_name ItemPrefab

## Fired instead of the item's own model when used at range (dagger throw,
## arrow, staff bolt). Null = melee. Shared across items that use the same
## projectile visual (e.g. multiple arrow types).
@export var projectile_scene: PackedScene

## Played when a hit with this item lands (sounds/hit_<name>.wav) — melee,
## or a ranged shot whose projectile leaves its own hit_sound on "default".
## Same list as Projectile.hit_sound.
@export_enum("default", "blunt", "slash", "pierce", "rock", "fire", "magic") var hit_sound: String = "default"

## The body's own meshes this item replaces while worn: the race model's
## meshes whose `body_part` metadata is listed (e.g. [&"torso"] on a tunic
## cut for that body, carrying the skin that still shows as `Skin`
## surfaces), so the body never pokes through it.
@export var covers: Array[StringName] = []

## The frame of the first of `names` this prefab has as a child marker
## (e.g. [&"HeadGrip", &"HandGrip"]), relative to wherever this node itself
## ends up parented (this node's own baked transform composed with the
## marker's local one), position and rotation only — the item's baked scale
## stays its own. Identity if it has none of them. ItemPlacement parents this
## node under grip.affine_inverse(), which puts the marker on the socket, axes
## on the socket's axes: turning the marker turns how the item is held or
## worn, without ever touching this node's own transform, which would destroy
## the model's baked scale/rotation.
func get_grip(names: Array[StringName]) -> Transform3D:
	for n in names:
		var marker := get_node_or_null(NodePath(n)) as Node3D
		if marker != null:
			var xform := transform * marker.transform
			return Transform3D(xform.basis.orthonormalized(), xform.origin)
	return Transform3D.IDENTITY
