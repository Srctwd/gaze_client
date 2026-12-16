#!/usr/bin/env python3
"""gzb — the Blender → Godot asset pipeline for gaze_client.

    tools/blender/gzb.py list                     generators and their state
    tools/blender/gzb.py build <name>... | --all  generate → .blend + .glb + preview,
                                                  Godot import, prefab .tscn
    tools/blender/gzb.py export <file.blend> <res://...glb>
                                                  export a hand-made .blend with the
                                                  same settings (+ preview + import)
    tools/blender/gzb.py stats <file.blend|.glb>  triangle/size/material report

Options:
    --no-import     skip the Godot headless import (and so the prefab step)
    --force-prefab  overwrite an existing prefab .tscn (default: keep it, since
                    it is often hand-tuned in the Godot editor afterwards)

Paths can be overridden with env vars: GZB_BLENDER, GZB_GODOT, GZB_BLEND_DIR,
GZB_PREVIEW_DIR. See tools/blender/README.md for the workflow.
"""
import ast
import glob
import json
import math
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(os.path.dirname(HERE))
HOME = os.path.expanduser("~")

BLENDER = os.environ.get("GZB_BLENDER", f"{HOME}/Downloads/blender-5.2.0-linux-x64/blender")
GODOT = os.environ.get("GZB_GODOT", f"{HOME}/Downloads/Godot_v4.6.2-stable_linux.x86_64")
# .blend sources stay out of git, next to the hand-made ones.
BLEND_DIR = os.environ.get("GZB_BLEND_DIR", f"{HOME}/Downloads/blender-5.2.0-linux-x64/blend")
# Previews are review aids, not game assets: kept out of res:// (no import).
PREVIEW_DIR = os.environ.get("GZB_PREVIEW_DIR", os.path.join(HERE, "previews"))

ITEM_SCRIPT_UID = "uid://cp25nf7o8ty0e"   # res://assets/items/item_prefab.gd
PS2_PARTICLE_SHADER = ("uid://dymwh2ohy70qj", "res://ps2/ps2_particle.gdshader")
FLAME_TEX = "res://assets/effects/particles/flame_particle_pixel01.ps2.res"


def res_to_abs(res):
    assert res.startswith("res://"), res
    return os.path.join(PROJECT, res[len("res://"):])


# ---------------------------------------------------------------- generators

def generators():
    out = {}
    for path in sorted(glob.glob(os.path.join(HERE, "assets", "*.py"))):
        name = os.path.splitext(os.path.basename(path))[0]
        out[name] = (path, read_asset_spec(path))
    return out


def read_asset_spec(path):
    """The generator's top-level `ASSET = {...}` literal, read without bpy."""
    tree = ast.parse(open(path).read(), path)
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(getattr(t, "id", None) == "ASSET" for t in node.targets):
            return ast.literal_eval(node.value)
    raise SystemExit(f"{path}: no ASSET = {{...}} literal")


# ---------------------------------------------------------------- blender

def run_blender(cmd, args, blend_file=None):
    argv = [BLENDER, "-b"]
    if blend_file:
        argv.append(blend_file)
    argv += ["--factory-startup", "--python", os.path.join(HERE, "gz", "blender_main.py"),
             "--", cmd, json.dumps(args)]
    p = subprocess.run(argv, capture_output=True, text=True)
    for line in p.stdout.splitlines():
        if line.startswith("GZB_RESULT "):
            res = json.loads(line[len("GZB_RESULT "):])
            if "error" in res:
                raise SystemExit("blender failed:\n" + res["error"])
            return res
    sys.stderr.write(p.stdout[-4000:] + p.stderr[-4000:])
    raise SystemExit(f"blender exited {p.returncode} without a result")


# ---------------------------------------------------------------- godot

def godot_import(glb_paths):
    """Forces a reimport of these .glbs (md5 + touch, see ps2-ahead-of-time
    notes) so the PS2 import plugin runs on the fresh export."""
    for glb in glb_paths:
        base = os.path.basename(glb)
        for md5 in glob.glob(os.path.join(PROJECT, ".godot", "imported", f"{base}-*.md5")):
            os.remove(md5)
        imp = glb + ".import"
        if os.path.exists(imp):
            os.utime(imp)
    p = subprocess.run([GODOT, "--headless", "--path", PROJECT, "--import"],
                       capture_output=True, text=True, timeout=900)
    errors = [l for l in (p.stdout + p.stderr).splitlines()
              if ("ERROR" in l or "SCRIPT ERROR" in l) and "glb" in l.lower()]
    for e in errors:
        print("  godot:", e)


def glb_uid(glb):
    imp = glb + ".import"
    if not os.path.exists(imp):
        return None
    for line in open(imp):
        if line.startswith("uid="):
            return line.split("=", 1)[1].strip().strip('"')
    return None


# ---------------------------------------------------------------- prefab

def basis_rows(rot_deg):
    """Godot Euler (YXZ order, degrees) → basis rows, as .tscn writes them."""
    x, y, z = (math.radians(a) for a in rot_deg)
    cx, sx, cy, sy, cz, sz = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    rx = [[1, 0, 0], [0, cx, -sx], [0, sx, cx]]
    ry = [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]]
    rz = [[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]]
    mul = lambda a, b: [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]
    return mul(mul(ry, rx), rz)


def xform(pos=(0, 0, 0), rot=(0, 0, 0), scale=1.0):
    r = basis_rows(rot)
    vals = [r[i][j] * scale for i in range(3) for j in range(3)] + list(pos)
    fmt = lambda v: "0" if abs(v) < 1e-7 else f"{v:.7g}"
    return "Transform3D(" + ", ".join(fmt(v) for v in vals) + ")"


def flame_block(parent, pos, radius, amount, size, light_range):
    """Torch-style PS2 flame: particles + a small warm glow (group item_glow,
    like Torch.tscn's FlameGlow)."""
    return f'''
[node name="Flame" type="GPUParticles3D" parent="{parent}"]
transform = {xform(pos)}
material_override = SubResource("flame_mat")
amount = {amount}
lifetime = 0.42
fixed_fps = 60
process_material = SubResource("flame_process")
draw_pass_1 = SubResource("flame_quad")

[node name="FlameGlow" type="OmniLight3D" parent="{parent}" groups=["item_glow"]]
transform = {xform(pos)}
light_color = Color(1, 0.45, 0.15, 1)
light_energy = 1.2
omni_range = {light_range}
''', f'''
[sub_resource type="ShaderMaterial" id="flame_mat"]
render_priority = 0
shader = ExtResource("shader")
shader_parameter/albedo_tex = ExtResource("flame_tex")
shader_parameter/albedo_color = Vector4(1, 0.1764706, 0, 1)
shader_parameter/use_vertex_colors = true
shader_parameter/lit = false

[sub_resource type="Curve" id="flame_scale_curve"]
_data = [Vector2(0, 1), 0.0, 0.0, 0, 0, Vector2(1, 0.35), 0.0, 0.0, 0, 0]
point_count = 2

[sub_resource type="CurveTexture" id="flame_scale_tex"]
curve = SubResource("flame_scale_curve")

[sub_resource type="Gradient" id="flame_gradient"]
colors = PackedColorArray(0.27450982, 0.27450982, 0.27450982, 0.27450982, 0, 0, 0, 0)

[sub_resource type="GradientTexture1D" id="flame_ramp"]
gradient = SubResource("flame_gradient")

[sub_resource type="ParticleProcessMaterial" id="flame_process"]
emission_shape = {3 if isinstance(radius, (list, tuple)) else 1}
{f"emission_box_extents = Vector3{tuple(radius)}" if isinstance(radius, (list, tuple)) else f"emission_sphere_radius = {radius}"}
gravity = Vector3(0, 0.45, 0)
scale_min = {size * 0.7:.4g}
scale_max = {size:.4g}
scale_curve = SubResource("flame_scale_tex")
color_ramp = SubResource("flame_ramp")

[sub_resource type="QuadMesh" id="flame_quad"]
'''


def write_prefab(spec, glb_res):
    pf = spec["prefab"]
    path = res_to_abs("res://assets/items/" + pf["file"])
    uid = glb_uid(res_to_abs(glb_res))
    uid_attr = f' uid="{uid}"' if uid else ""
    root = pf.get("root_name", os.path.splitext(pf["file"])[0])
    ext = [f'[ext_resource type="PackedScene"{uid_attr} path="{glb_res}" id="model"]',
           f'[ext_resource type="Script" uid="{ITEM_SCRIPT_UID}" path="res://assets/items/item_prefab.gd" id="script"]']
    subs, nodes = "", ""
    props = []
    if pf.get("hit_sound"):
        props.append(f'hit_sound = "{pf["hit_sound"]}"')
    if pf.get("projectile"):
        ext.append(f'[ext_resource type="PackedScene" path="{pf["projectile"]}" id="projectile"]')
        props.append('projectile_scene = ExtResource("projectile")')
    if pf.get("covers"):
        props.append("covers = Array[StringName]([" + ", ".join(f'&"{c}"' for c in pf["covers"]) + "])")
    for mname, m in pf.get("markers", {}).items():
        nodes += f'''
[node name="{mname}" type="Marker3D" parent="."]
transform = {xform(m.get("pos", (0, 0, 0)), m.get("rot", (0, 0, 0)))}
'''
    fl = pf.get("flame")
    if fl:
        ext.append(f'[ext_resource type="Shader" uid="{PS2_PARTICLE_SHADER[0]}" path="{PS2_PARTICLE_SHADER[1]}" id="shader"]')
        ext.append(f'[ext_resource type="Texture2D" path="{FLAME_TEX}" id="flame_tex"]')
        n, s = flame_block(".", fl["pos"], fl.get("radius", 0.04), fl.get("amount", 24),
                           fl.get("size", 0.1), fl.get("light_range", 2.0))
        nodes += n
        subs += s
    text = f'[gd_scene format=3]\n\n' + "\n".join(ext) + "\n" + subs + f'''
[node name="{root}" instance=ExtResource("model")]
transform = {xform(pf.get("pos", (0, 0, 0)), pf.get("rot", (0, 0, 0)), pf.get("scale", 1.0))}
script = ExtResource("script")
''' + "\n".join(props) + "\n" + nodes
    with open(path, "w") as f:
        f.write(text)
    return path


# ---------------------------------------------------------------- commands

def print_stats(name, st, budget=None):
    over = budget is not None and st["tris"] > budget
    flag = f"  OVER BUDGET ({budget})" if over else (f"  (budget {budget})" if budget else "")
    sx, sy, sz = st["size_m"]
    print(f"  {name}: {st['tris']} tris{flag}, size {sx}×{sy}×{sz} m (x×y×z, Godot), "
          f"materials {', '.join(st['materials']) or '-'}")


def cmd_build(names, do_import, force_prefab):
    gens = generators()
    if names == ["--all"]:
        names = list(gens)
    built = []
    for n in names:
        if n not in gens:
            raise SystemExit(f"no generator tools/blender/assets/{n}.py (have: {', '.join(gens)})")
        script, spec = gens[n]
        glb = res_to_abs(spec["glb"])
        args = {
            "script": script,
            "glb": glb,
            "blend": os.path.join(BLEND_DIR, spec.get("blend", spec["name"] + ".blend")),
            "preview": os.path.join(PREVIEW_DIR, spec["name"] + ".png"),
        }
        print(f"[{n}] building …")
        res = run_blender("build", args)
        print_stats(spec["name"], res["stats"], spec.get("budget_tris"))
        print(f"  blend   {args['blend']}\n  glb     {glb}\n  preview {res['preview']}")
        built.append((spec, glb))
    if do_import and built:
        print("godot import …")
        godot_import([g for _, g in built])
        for spec, glb in built:
            if spec.get("prefab"):
                dest = res_to_abs("res://assets/items/" + spec["prefab"]["file"])
                if os.path.exists(dest) and not force_prefab:
                    print(f"  prefab kept (exists): {dest}")
                else:
                    print(f"  prefab  {write_prefab(spec, spec['glb'])}")


def cmd_export(blend, glb_res, do_import):
    glb = res_to_abs(glb_res)
    name = os.path.splitext(os.path.basename(blend))[0]
    res = run_blender("export", {"glb": glb, "preview": os.path.join(PREVIEW_DIR, name + ".png")},
                      blend_file=os.path.abspath(blend))
    print_stats(name, res["stats"])
    print(f"  glb     {glb}\n  preview {res.get('preview')}")
    if do_import:
        print("godot import …")
        godot_import([glb])


def cmd_stats(path):
    if path.endswith(".glb"):
        # Import into an empty scene first.
        code = ("import bpy,sys;bpy.ops.wm.read_factory_settings(use_empty=True);"
                f"bpy.ops.import_scene.gltf(filepath={os.path.abspath(path)!r})")
        tmp = os.path.join(PREVIEW_DIR, ".gzb_stats.blend")
        os.makedirs(PREVIEW_DIR, exist_ok=True)
        subprocess.run([BLENDER, "-b", "--factory-startup", "--python-expr",
                        code + f";bpy.ops.wm.save_as_mainfile(filepath={tmp!r})"],
                       capture_output=True, check=True)
        res = run_blender("stats", {}, blend_file=tmp)
        os.remove(tmp)
    else:
        res = run_blender("stats", {}, blend_file=os.path.abspath(path))
    print_stats(os.path.basename(path), res["stats"])
    for o in res["stats"]["objects"]:
        print(f"    {o['name']}: {o['tris']}")


def cmd_list():
    for n, (path, spec) in generators().items():
        glb = res_to_abs(spec["glb"])
        pf = spec.get("prefab")
        pf_state = ""
        if pf:
            pf_state = " prefab " + ("ok" if os.path.exists(res_to_abs("res://assets/items/" + pf["file"])) else "missing")
        print(f"  {n:16} → {spec['glb']}  [{'built' if os.path.exists(glb) else 'not built'}]{pf_state}")


def main():
    argv = sys.argv[1:]
    do_import = "--no-import" not in argv
    force = "--force-prefab" in argv
    argv = [a for a in argv if a not in ("--no-import", "--force-prefab")]
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return
    cmd, rest = argv[0], argv[1:]
    if cmd == "list":
        cmd_list()
    elif cmd == "build" and rest:
        cmd_build(rest, do_import, force)
    elif cmd == "export" and len(rest) == 2:
        cmd_export(rest[0], rest[1], do_import)
    elif cmd == "stats" and len(rest) == 1:
        cmd_stats(rest[0])
    else:
        print(__doc__)
        sys.exit(2)


if __name__ == "__main__":
    main()
