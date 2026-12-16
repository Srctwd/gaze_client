"""Blender side of artist_import.py: exports each asset of an artist .blend
to its own .glb at game size, with its origin moved, and writes the packed
textures out as plain files.

    blender -b <artist.blend> --factory-startup --python export_blend.py -- <job.json>

job.json: {"assets": [{name, objects, scale, origin_blend, materials, glb}],
           "textures": {"<blender image name>": "/abs/path.png"}}
The .blend is never saved. glbs carry no images: every material is replaced
on import by an external .tres (see artist_import.py)."""
import bpy, sys, json, os
from mathutils import Matrix, Vector

job = json.load(open(sys.argv[sys.argv.index("--") + 1]))
if bpy.context.object and bpy.context.object.mode != "OBJECT":
    bpy.ops.object.mode_set(mode="OBJECT")
scene_coll = bpy.context.scene.collection
result = {}

for a in job["assets"]:
    s = float(a["scale"])
    xf = Matrix.Scale(s, 4) @ Matrix.Translation(-Vector(a["origin_blend"]))
    renames = {(m["object"], m["blender_material"]): m["name"] for m in a["materials"]}
    copies = []
    for name in a["objects"]:
        src = bpy.data.objects[name]
        src.name = name + ".src"  # frees the name, so the exported node is not "<name>.001"
        c = src.copy(); c.data = src.data.copy(); c.name = name
        scene_coll.objects.link(c)
        c.parent = None
        c.matrix_world = xf @ src.matrix_world
        for slot in c.material_slots:
            if slot.material is None: continue
            new_name = renames.get((name, slot.material.name), slot.material.name)
            if new_name != slot.material.name:
                m = bpy.data.materials.get(new_name)
                if m is None:
                    m = slot.material.copy(); m.name = new_name
                slot.link = "OBJECT"; slot.material = m
        copies.append(c)
    for o in bpy.context.view_layer.objects:
        o.select_set(o in copies)
    os.makedirs(os.path.dirname(a["glb"]), exist_ok=True)
    bpy.ops.export_scene.gltf(filepath=a["glb"], export_format="GLB", use_selection=True,
        export_apply=True, export_yup=True, export_texcoords=True, export_normals=True,
        export_tangents=False, export_materials="EXPORT", export_image_format="NONE",
        export_cameras=False, export_lights=False, export_animations=False, export_extras=False)
    mats = {}
    for c in copies:
        for sl in c.material_slots:
            if sl.material is None: continue
            imgs = [n.image.name for n in sl.material.node_tree.nodes if n.type == "TEX_IMAGE" and n.image] if sl.material.use_nodes else []
            mats[sl.material.name] = imgs[0] if imgs else None
    result[a["name"]] = mats  # glb material name -> blender image name
    for c in copies:
        name = c.name
        bpy.data.objects.remove(c, do_unlink=True)
        bpy.data.objects[name + ".src"].name = name

for img_name, path in job["textures"].items():
    img = bpy.data.images[img_name]
    data = img.packed_file.data if img.packed_file else open(bpy.path.abspath(img.filepath), "rb").read()
    if os.path.exists(path) and open(path, "rb").read() == data:
        continue
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").write(data)
    result.setdefault("_textures_written", []).append(path)

print("ARTIST_RESULT " + json.dumps(result))
