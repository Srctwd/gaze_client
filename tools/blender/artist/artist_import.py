#!/usr/bin/env python3
"""Imports the artist's assets from one .blend into the game: one .glb per
asset at real-world size (1 unit = 1 m, origin on the ground at the trunk /
footprint centre), its materials as external .tres on one shared copy of
each texture, a <Name>.tscn wrapper (which the world editor's prop browser
lists, placed at scale 1), and an object type in BOTH object_types.json
(gaze_client: client; ../stone_gaze: editor + server colliders).

    tools/blender/artist/artist_import.py [table.json] [--no-import]

The table (default srctwd02.json next to this file) holds per asset: blender
objects, scale, origin, material modes and the collider size in metres —
measured per asset, see each entry. Object ratios are derived so that a
placed object of radius `nominal_radius` shows the model at scale 1 with a
collider of collider_radius_m x collider_height_m:
    scale_ratio = collider_radius_m, collision_ratio = collider_radius_m / nominal_radius,
    height_ratio = collider_height_m / nominal_radius
(client/editor: model scale = radius * collision_ratio / scale_ratio).

Material modes: "opaque" (no face samples transparent texels — bark, rock),
"prepass" (alpha with depth pre-pass, the foliage convention). glTF BLEND
is never used: unsorted blending punched holes in the willow trunk."""
import json, os, re, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import gzb  # noqa: E402  (paths, godot_import, glb_uid, res_to_abs)

PROJECT = gzb.PROJECT
STONE_GAZE_TYPES = os.path.join(os.path.dirname(PROJECT), "stone_gaze", "object_types.json")
CLIENT_TYPES = os.path.join(PROJECT, "object_types.json")

GLB_PARAMS = """nodes/root_type=""
nodes/root_name=""
nodes/root_script=null
nodes/apply_root_scale=true
nodes/root_scale=1.0
nodes/import_as_skeleton_bones=false
nodes/use_name_suffixes=true
nodes/use_node_type_suffixes=true
meshes/ensure_tangents=true
meshes/generate_lods=true
meshes/create_shadow_meshes=true
meshes/light_baking=1
meshes/lightmap_texel_size=0.2
meshes/force_disable_compression=false
skins/use_named_skins=true
animation/import=true
animation/fps=30
animation/trimming=false
animation/remove_immutable_tracks=true
animation/import_rest_as_RESET=false
import_script/path=""
materials/extract=0
materials/extract_format=0
materials/extract_path=""
_subresources={SUBRES}
gltf/naming_version=2
gltf/embedded_image_handling=0
"""

TEX_IMPORT = """[remap]

importer="texture"
type="CompressedTexture2D"

[params]

compress/mode=2
compress/high_quality=false
compress/lossy_quality=0.7
compress/uastc_level=0
compress/rdo_quality_loss=0.0
compress/hdr_compression=1
compress/normal_map=0
compress/channel_pack=0
mipmaps/generate=true
mipmaps/limit=-1
roughness/mode=0
roughness/src_normal=""
process/channel_remap/red=0
process/channel_remap/green=1
process/channel_remap/blue=2
process/channel_remap/alpha=3
process/fix_alpha_border=true
process/premult_alpha=false
process/normal_map_invert_y=false
process/hdr_as_srgb=false
process/hdr_clamp_exposure=false
process/size_limit=0
detect_3d/compress_to=0
"""


def snake(name):
    return re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")


def mat_dir(asset_dir):
    # nature assets share nature/materials; a prop keeps its own next to it
    return "res://assets/nature/materials" if asset_dir.startswith("res://assets/nature") else asset_dir


def write_if_changed(path, text):
    if os.path.exists(path) and open(path).read() == text:
        return False
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(text)
    return True


def tres_text(name, tex_res, mode):
    lines = ['[gd_resource type="StandardMaterial3D" format=3]', "",
             f'[ext_resource type="Texture2D" path="{tex_res}" id="1_tex"]', "", "[resource]",
             f'resource_name = "{name}"']
    if mode == "prepass":
        lines.append("transparency = 4")   # alpha + depth pre-pass (PS2 prepass shader)
    elif mode != "opaque":
        raise SystemExit(f"material {name}: unknown mode {mode}")
    lines += ["cull_mode = 2", 'albedo_texture = ExtResource("1_tex")', ""]
    return "\n".join(lines)


def same_material(path, tex_res, mode):
    """An existing .tres already on this texture with this mode is kept as is."""
    if not os.path.exists(path):
        return False
    t = open(path).read()
    is_prepass = "transparency = 4" in t
    is_opaque = "transparency" not in t
    return f'path="{tex_res}"' in t and (is_prepass if mode == "prepass" else is_opaque)


def glb_import_text(glb_abs, mat_map):
    """Keeps an existing .import's [remap]/[deps] (uid!), rewrites [params]."""
    subres = "{}" if not mat_map else "{\n\"materials\": {\n" + ",\n".join(
        f'"{m}": {{\n"use_external/enabled": true,\n"use_external/fallback_path": "{p}",\n"use_external/path": "{p}"\n}}'
        for m, p in sorted(mat_map.items())) + "\n}\n}"
    imp = glb_abs + ".import"
    head = '[remap]\n\nimporter="scene"\nimporter_version=1\ntype="PackedScene"\n\n'
    if os.path.exists(imp):
        old = open(imp).read()
        head = old[:old.index("[params]")]
    return head + "[params]\n\n" + GLB_PARAMS.replace("{SUBRES}", subres)


def tscn_text(name, glb_res, uid):
    u = f' uid="{uid}"' if uid else ""
    return (f'[gd_scene format=3]\n\n[ext_resource type="PackedScene"{u} path="{glb_res}" id="1_model"]\n\n'
            f'[node name="{name}" instance=ExtResource("1_model")]\n')


def upsert_types(path, rows):
    data = json.load(open(path))
    by_id = {int(r["id"]): r for r in data}
    for r in rows:
        by_id[r["id"]] = r
    out = [by_id[i] for i in sorted(by_id)]
    open(path, "w").write(json.dumps(out, indent=2) + "\n")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    table_path = args[0] if args else os.path.join(HERE, "srctwd02.json")
    table = json.load(open(table_path))
    blend = os.path.expanduser(table["blend"])
    tex_res = table["textures"]

    job = {"assets": [], "textures": {k: gzb.res_to_abs(v) for k, v in tex_res.items()}}
    for a in table["assets"]:
        job["assets"].append(dict(a, glb=gzb.res_to_abs(f"{a['dir']}/{a['name']}.glb")))
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump(job, f)
    p = subprocess.run([gzb.BLENDER, "-b", blend, "--factory-startup", "--python",
                        os.path.join(HERE, "export_blend.py"), "--", f.name], capture_output=True, text=True)
    line = next((l for l in p.stdout.splitlines() if l.startswith("ARTIST_RESULT ")), None)
    if line is None:
        sys.stderr.write(p.stdout[-4000:] + p.stderr[-4000:])
        raise SystemExit("blender export failed")
    exported = json.loads(line[len("ARTIST_RESULT "):])
    for t in exported.pop("_textures_written", []):
        print("  texture", t)
        imp = t + ".import"
        if not os.path.exists(imp):
            open(imp, "w").write(TEX_IMPORT)

    glbs, type_rows = [], []
    for a in table["assets"]:
        name, d = a["name"], a["dir"]
        glb_res = f"{d}/{name}.glb"
        modes = {m["name"]: m["mode"] for m in a["materials"]}
        mat_map = {}
        for mat, img in exported[name].items():
            if img is None:
                raise SystemExit(f"{name}: material {mat} has no texture")
            mode = modes.get(mat)
            if mode is None:
                raise SystemExit(f"{name}: material {mat} has no mode in the table")
            tres = f"{mat_dir(d)}/{snake(mat)}.tres"
            if same_material(gzb.res_to_abs(tres), tex_res[img], mode):
                pass
            elif write_if_changed(gzb.res_to_abs(tres), tres_text(mat, tex_res[img], mode)):
                print("  material", tres, mode)
            mat_map[mat] = tres
        glb_abs = gzb.res_to_abs(glb_res)
        write_if_changed(glb_abs + ".import", glb_import_text(glb_abs, mat_map))
        glbs.append(glb_abs)
        r, R = float(a["collider_radius_m"]), float(a["nominal_radius"])
        type_rows.append({"id": a["object_id"], "name": name, "mesh": f"{d}/{name}.tscn",
                          "collision_ratio": round(r / R, 4), "height_ratio": round(float(a["collider_height_m"]) / R, 4),
                          "scale_ratio": round(r, 4)})
        print(f"  {name:16} {glb_res}")

    if "--no-import" in sys.argv:
        return
    print("godot import …")
    gzb.godot_import(glbs)
    for a in table["assets"]:
        name, d = a["name"], a["dir"]
        glb_res = f"{d}/{name}.glb"
        uid = gzb.glb_uid(gzb.res_to_abs(glb_res))
        tscn = gzb.res_to_abs(f"{d}/{name}.tscn")
        if os.path.exists(tscn) and open(tscn).read().count("\n[") != 2:  # not just ext_resource + root
            print("  keep hand-made", tscn)  # never clobber an edited scene
            continue
        write_if_changed(tscn, tscn_text(name, glb_res, uid))
    for path in (CLIENT_TYPES, STONE_GAZE_TYPES):
        upsert_types(path, type_rows)
        print("  types  ", path)


if __name__ == "__main__":
    main()
