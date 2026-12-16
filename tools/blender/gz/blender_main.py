"""Runs inside Blender (headless). Called by tools/blender/gzb.py:

    blender -b [file.blend] --python gz/blender_main.py -- <cmd> <args json>

cmd:
  build   — import an asset generator (tools/blender/assets/<name>.py), run its
            build(), then save the .blend source, export the .glb, render a
            preview and print the stats.
  export  — export an already open, hand-made .blend with the same settings.
  stats   — print the mesh report only (no writes).

Results are printed as one `GZB_RESULT <json>` line for gzb.py to parse.
"""
import importlib.util
import json
import math
import os
import sys

import bpy
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))


# ---------------------------------------------------------------- stats

def mesh_objects():
    return [o for o in bpy.context.scene.objects if o.type == "MESH" and o.visible_get()]


def stats():
    objs = mesh_objects()
    deps = bpy.context.evaluated_depsgraph_get()
    tris = 0
    lo = Vector((1e9, 1e9, 1e9))
    hi = -lo
    mats = set()
    per = []
    for o in objs:
        ev = o.evaluated_get(deps)
        me = ev.to_mesh()
        t = sum(len(p.vertices) - 2 for p in me.polygons)
        tris += t
        for v in me.vertices:
            w = o.matrix_world @ v.co
            lo = Vector(map(min, lo, w))
            hi = Vector(map(max, hi, w))
        for m in o.data.materials:
            if m:
                mats.add(m.name)
        per.append({"name": o.name, "tris": t})
        ev.to_mesh_clear()
    size = hi - lo if objs else Vector()
    return {
        "tris": tris,
        "objects": per,
        "materials": sorted(mats),
        # Godot axes: Blender Z is up (Godot Y).
        "size_m": [round(size.x, 3), round(size.z, 3), round(size.y, 3)],
        "min_z": round(lo.z, 3) if objs else 0,
    }


# ---------------------------------------------------------------- export

def export_glb(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    # Hand-made .blends may be saved mid edit-mode; select without operators.
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    meshes = set(mesh_objects())
    # Armatures ride along so skinned meshes keep their skeleton.
    rigs = {m.find_armature() for m in meshes} - {None}
    # A rig hidden in the viewport (common in hand-made character .blends)
    # can't be selected, and use_selection would then drop the skin silently.
    for r in rigs:
        r.hide_set(False)
    for o in bpy.context.view_layer.objects:
        o.select_set(o in meshes or o in rigs)
    bpy.ops.export_scene.gltf(
        filepath=path,
        export_format="GLB",
        use_selection=True,
        export_apply=True,          # modifiers baked
        export_yup=True,
        export_texcoords=True,
        export_normals=True,
        export_tangents=False,
        export_materials="EXPORT",
        export_image_format="AUTO",
        export_cameras=False,
        export_lights=False,
        export_animations=True,
        export_skins=True,
        export_extras=False,
    )


def save_blend(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=path, compress=True)


# ---------------------------------------------------------------- preview

def render_preview(path, views=4):
    """Contact sheet: `views` workbench renders around the asset, flat
    lighting + material colours, so a reviewer (human or Claude) can see the
    shape without opening Blender or Godot."""
    scene = bpy.context.scene
    objs = mesh_objects()
    if not objs:
        return None
    lo = Vector((1e9, 1e9, 1e9))
    hi = -lo
    for o in objs:
        for c in o.bound_box:
            w = o.matrix_world @ Vector(c)
            lo = Vector(map(min, lo, w))
            hi = Vector(map(max, hi, w))
    center = (lo + hi) / 2
    radius = max((hi - lo).length / 2, 0.01)

    scene.render.engine = "BLENDER_WORKBENCH"
    shading = scene.display.shading
    shading.light = "STUDIO"
    shading.color_type = "TEXTURE"   # material colour, or texture where there is one
    shading.show_object_outline = True
    shading.show_cavity = False
    scene.render.film_transparent = False
    scene.world = scene.world or bpy.data.worlds.new("World")
    scene.render.resolution_x = 384
    scene.render.resolution_y = 384
    scene.render.image_settings.file_format = "PNG"

    cam_data = bpy.data.cameras.new("gzb_cam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = radius * 2.2
    cam = bpy.data.objects.new("gzb_cam", cam_data)
    scene.collection.objects.link(cam)
    scene.camera = cam

    tmp_dir = os.path.join(os.path.dirname(path), ".gzb_views")
    os.makedirs(tmp_dir, exist_ok=True)
    frames = []
    for i in range(views):
        yaw = math.radians(30 + 360 * i / views)
        pitch = math.radians(20 if i % 2 == 0 else 5)
        d = Vector((math.cos(yaw) * math.cos(pitch), math.sin(yaw) * math.cos(pitch), math.sin(pitch)))
        cam.location = center + d * radius * 4
        cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
        f = os.path.join(tmp_dir, f"v{i}.png")
        scene.render.filepath = f
        bpy.ops.render.render(write_still=True)
        frames.append(f)

    # Stitch side by side with Blender's own image API (no PIL in Blender).
    w, h = scene.render.resolution_x, scene.render.resolution_y
    sheet = bpy.data.images.new("gzb_sheet", w * views, h, alpha=False)
    px = [0.0] * (w * views * h * 4)
    for i, f in enumerate(frames):
        im = bpy.data.images.load(f)
        src = list(im.pixels)
        for y in range(h):
            row = src[y * w * 4:(y + 1) * w * 4]
            off = (y * w * views + i * w) * 4
            px[off:off + w * 4] = row
        bpy.data.images.remove(im)
        os.remove(f)
    os.rmdir(tmp_dir)
    sheet.pixels = px
    sheet.filepath_raw = path
    sheet.file_format = "PNG"
    sheet.save()

    bpy.data.objects.remove(cam)
    bpy.data.cameras.remove(cam_data)
    return path


# ---------------------------------------------------------------- commands

def load_generator(path):
    spec = importlib.util.spec_from_file_location("gzb_asset", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main():
    argv = sys.argv[sys.argv.index("--") + 1:]
    cmd, args = argv[0], json.loads(argv[1])
    result = {}
    if cmd == "build":
        gen = load_generator(args["script"])
        from gz import build as B
        B.reset()
        gen.build()
        bpy.context.view_layer.update()
        result["stats"] = stats()
        save_blend(args["blend"])
        export_glb(args["glb"])
        result["preview"] = render_preview(args["preview"])
    elif cmd == "export":
        result["stats"] = stats()
        export_glb(args["glb"])
        if args.get("preview"):
            result["preview"] = render_preview(args["preview"])
    elif cmd == "stats":
        result["stats"] = stats()
    else:
        raise SystemExit(f"unknown command {cmd}")
    print("GZB_RESULT " + json.dumps(result))


try:
    main()
except Exception:
    import traceback
    traceback.print_exc()
    print("GZB_RESULT " + json.dumps({"error": traceback.format_exc()}))
    sys.exit(1)
