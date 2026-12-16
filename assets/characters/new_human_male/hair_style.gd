extends Node3D
## Picks new_human_male's hair: the glb carries every style as a mesh
## (Hair_<style>, skinned to Head). This keeps the chosen one, frees the
## rest and colours it. Runs in _ready, so before entity_manager builds the
## body's SkinTint (which leaves `Hair` surfaces alone) and before equipment
## can cover body parts: the kept mesh is body_part "hair", so a helmet
## prefab can hide it with covers = [&"hair"].

const STYLES := [&"bald", &"buzz", &"crop", &"swept", &"long", &"ponytail", &"mohawk"]

@export_enum("bald", "buzz", "crop", "swept", "long", "ponytail", "mohawk") var hair_style: String = "crop"
@export var hair_color := Color(0.30, 0.20, 0.12)

const Ps2Materials := preload("res://ps2/ps2_materials.gd")


func _ready() -> void:
	for mi: MeshInstance3D in find_children("Hair_*", "MeshInstance3D", true, false):
		if mi.name != "Hair_" + hair_style:
			mi.get_parent().remove_child(mi)
			mi.free()
			continue
		mi.set_meta(&"body_part", &"hair")
		for i in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(i)
			if Ps2Materials.is_model(mat):
				var own := mat.duplicate() as ShaderMaterial
				Ps2Materials.set_color(own, hair_color)
				mi.set_surface_override_material(i, own)
