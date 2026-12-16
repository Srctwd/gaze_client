"""Geometry + material helpers for asset generators.

Conventions (match the hand-made items in assets/items/models):
  - 1 Blender unit = 1 metre at the reference body (ItemPlacement), so an item
    prefab needs no scale. Blender Z-up becomes Godot Y-up on export.
  - Long items (weapons, arrows) run along +Z, handle/nock at the bottom.
  - Low poly: flat-colour Principled materials, no textures unless the asset
    is foliage (alpha-cut atlas). The PS2 import plugin turns each material
    into its PS2 shader, keeping base colour, emission, metallic/roughness.
"""
import math

import bmesh
import bpy
from mathutils import Matrix, Vector


# ---------------------------------------------------------------- scene

def reset():
    """Empty scene, no default cube/camera/light."""
    bpy.ops.wm.read_factory_settings(use_empty=True)


def _link(obj):
    bpy.context.scene.collection.objects.link(obj)
    return obj


# ---------------------------------------------------------------- materials

def material(name, color, metallic=0.0, roughness=0.8, emission=None, strength=1.0):
    """Flat-colour material. color/emission are (r, g, b) in linear 0..1."""
    mat = bpy.data.materials.get(name) or bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*color, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    if emission is not None:
        bsdf.inputs["Emission Color"].default_value = (*emission, 1.0)
        bsdf.inputs["Emission Strength"].default_value = strength
    mat.diffuse_color = (*color, 1.0)  # workbench preview colour
    return mat


def texture_material(name, image_path, alpha_clip=True):
    """Textured material (foliage atlas). Image is packed into the .glb."""
    mat = bpy.data.materials.get(name) or bpy.data.materials.new(name)
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes.get("Principled BSDF")
    bsdf.inputs["Roughness"].default_value = 1.0
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(image_path, check_existing=True)
    tex.interpolation = "Closest"
    nt.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
    if alpha_clip:
        nt.links.new(tex.outputs["Alpha"], bsdf.inputs["Alpha"])
        # glTF exporter reads this as alphaMode MASK (Godot: alpha scissor).
        mat.surface_render_method = "DITHERED"
        mat.use_backface_culling = False
    return mat


# ---------------------------------------------------------------- meshes

def mesh_object(name, build, materials=()):
    """Runs build(bm) on a fresh bmesh and wraps it in a linked object.
    build may set face.material_index into `materials`."""
    bm = bmesh.new()
    build(bm)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in materials:
        me.materials.append(m)
    obj = _link(bpy.data.objects.new(name, me))
    return obj


def lathe(bm, profile, segments=8, mat=0, cap_bottom=True, cap_top=True, phase=0.0,
          sx=1.0, sy=1.0):
    """Revolves a profile [(radius, z), ...] (bottom to top) around Z.
    sx/sy squash the ring (e.g. a flat blade guard). Returns the rings."""
    rings = []
    for r, z in profile:
        ring = []
        for i in range(segments):
            a = phase + 2 * math.pi * i / segments
            ring.append(bm.verts.new((math.cos(a) * r * sx, math.sin(a) * r * sy, z)))
        rings.append(ring)
    for lo, hi in zip(rings, rings[1:]):
        for i in range(segments):
            j = (i + 1) % segments
            f = bm.faces.new((lo[i], lo[j], hi[j], hi[i]))
            f.material_index = mat
    if cap_bottom and profile[0][0] > 0:
        bm.faces.new(list(reversed(rings[0]))).material_index = mat
    if cap_top and profile[-1][0] > 0:
        bm.faces.new(rings[-1]).material_index = mat
    return rings


def box(bm, center, size, mat=0):
    """Axis-aligned box."""
    cx, cy, cz = center
    hx, hy, hz = (s / 2 for s in size)
    v = [bm.verts.new((cx + x * hx, cy + y * hy, cz + z * hz))
         for z in (-1, 1) for y in (-1, 1) for x in (-1, 1)]
    for idx in ((0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)):
        bm.faces.new([v[i] for i in idx]).material_index = mat


def prism(bm, section, z0, z1, mat=0, scale_top=1.0, cap=True):
    """Extrudes a closed XY polygon `section` [(x, y), ...] (CCW) from z0 to z1,
    scaling the top ring by scale_top (tapers)."""
    lo = [bm.verts.new((x, y, z0)) for x, y in section]
    hi = [bm.verts.new((x * scale_top, y * scale_top, z1)) for x, y in section]
    n = len(section)
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((lo[i], lo[j], hi[j], hi[i])).material_index = mat
    if cap:
        bm.faces.new(list(reversed(lo))).material_index = mat
        bm.faces.new(hi).material_index = mat
    return lo, hi


def transform(bm, verts, matrix):
    bmesh.ops.transform(bm, matrix=matrix, verts=verts)


def smart_uv(obj):
    """Cheap UVs so the glTF has a TEXCOORD_0 (Godot wants one for tangents)."""
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(island_margin=0.02)
    bpy.ops.object.mode_set(mode="OBJECT")
    obj.select_set(False)


def flat(obj):
    """Faceted shading: the low-poly PS2 look."""
    for p in obj.data.polygons:
        p.use_smooth = False


def smooth(obj):
    for p in obj.data.polygons:
        p.use_smooth = True


def join(objs, name):
    """Joins objects into one mesh object (fewer draw calls in Godot)."""
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    bpy.ops.object.join()
    objs[0].name = name
    objs[0].data.name = name
    return objs[0]


__all__ = [n for n in dir() if not n.startswith("_")] + ["Matrix", "Vector", "math"]
