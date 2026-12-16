#!/usr/bin/env python3
"""Writes assets/effects/fire_sword/fire_sword_flame.tscn: the Fire Sword's
blade, made only of particles (the model is just the hilt).

Frame (the prefab's, Godot): the blade runs up local +Y from the guard top
(y = 0.24) to the tip (~1.0); its back edge is +X. Every blade emitter uses
local coords, so the flame follows each move and turn of the sword. Particles
are born inside the hilt with no velocity and are carried up the blade axis
by gravity, shrinking and burning away as they go, which gives the taper and
the pointed tip. Only the outer layer (and its licks) jitters.

Look (fire_sword_flame.gdshaderinc): each sprite is the flame-tongue mask
warped by scrolling noise and banded like the reference sprite, with a dark
red rim on the outer layer, orange body and yellow heart. Colours come from
the reference.

Run: python3 tools/effects/fire_sword_flame.py   (then textures, if changed:
     python3 tools/effects/fire_sword_textures.py)
     Pass a number to change the share of circles among the half moons.
"""
import os
import sys

DIR = "res://assets/effects/fire_sword"
OUT = os.path.join(os.path.dirname(__file__), "..", "..", "assets", "effects", "fire_sword",
                   "fire_sword_flame.tscn")

GUARD_TOP = 0.24

# Masks the flames are built from: each particle is a half moon (randomly
# rotated) or, for a CIRCLE_SHARE of them, a circle.
# Override: fire_sword_flame.py <circle share 0..1>
CIRCLE_SHARE = float(sys.argv[1]) if len(sys.argv) > 1 else 0.3


def lin(v):
    """sRGB → linear: the ramps feed COLOR, which the shader treats as linear."""
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def f(v):
    return f"{v:.4g}"


def vec3(*v):
    return "Vector3(" + ", ".join(f(x) for x in v) + ")"


def rgb(c):
    return tuple(x / 255 for x in c)


# Reference sprite colours (sRGB 0..255).
DEEP_RED = (139, 36, 8)
RED = (222, 70, 34)
CRIMSON = (190, 34, 8)
ORANGE = (245, 128, 18)
AMBER = (253, 175, 31)
YELLOW = (255, 223, 44)
PALE = (255, 246, 170)

RAMPS = {   # id: [(offset, sRGB, alpha)]
    "outer_ramp": [(0, RED, 1), (0.5, CRIMSON, 1), (1, DEEP_RED, 1)],
    "body_ramp":  [(0, AMBER, 1), (0.5, ORANGE, 1), (1, RED, 1)],
    "core_ramp":  [(0, YELLOW, 1), (1, AMBER, 1)],
}
CURVES = {
    "taper": [(0, 0.8), (0.12, 1), (0.6, 0.6), (1, 0.08)],          # outer: licks to a point
    "center_taper": [(0, 0.95), (0.12, 1), (0.6, 0.9), (1, 0.77)],  # body: gentle shrink
    "core_taper": [(0, 0.98), (0.12, 1), (0.6, 0.95), (1, 0.87)],   # core: barely shrinks
    "lick":  [(0, 0.5), (0.25, 1), (1, 0.3)],
}
# Shader materials: id: uniforms
MATERIALS = {
    "outer_mat": {"rim": 0.2, "rim_color": DEEP_RED, "erode_end": 0.42, "opacity": 0.5, "distort": 0.14},
    "body_mat":  {"heart": 0.72, "heart_color": YELLOW, "erode_end": 0.6, "opacity": 0.65, "distort": 0.12},
    "core_mat":  {"heart": 0.6, "heart_color": PALE, "erode_end": 0.6, "opacity": 0.8},
}

res, nodes = [], []


def process(pid, ramp, curve, *, box, gravity=(0, 4.0, 0), scale=(0.1, 0.12), rnd=0.05, turb=0.0):
    """No initial velocity: the flames are carried by gravity, pointing up the
    blade (local coords), so they start slow at the hilt and speed up toward
    the tip."""
    L = [f'[sub_resource type="ParticleProcessMaterial" id="{pid}"]',
         f"lifetime_randomness = {rnd}",
         "emission_shape = 3", f"emission_box_extents = {vec3(*box)}",
         "initial_velocity_min = 0.0", "initial_velocity_max = 0.0",
         f"gravity = {vec3(*gravity)}",
         f"scale_min = {f(scale[0])}", f"scale_max = {f(scale[1])}"]
    if curve:
        L.append(f'scale_curve = SubResource("{curve}_tex")')
    L.append(f'color_ramp = SubResource("{ramp}")')
    if turb:   # jitter: outer layer only
        L += ["turbulence_enabled = true", "turbulence_noise_strength = 1.2",
              "turbulence_noise_scale = 3.0", "turbulence_noise_speed = Vector3(0, 1.5, 0)",
              f"turbulence_influence_min = {f(turb * 0.5)}", f"turbulence_influence_max = {f(turb)}"]
    res.append("\n".join(L))


def emitter(name, pid, mat, y, amount, lifetime, *, x=0.0, sort=0.0, local=True):
    L = [f'[node name="{name}" type="GPUParticles3D" parent="."]',
         f"transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, {f(x)}, {f(y)}, 0)"]
    if sort:
        L.append(f"sorting_offset = {sort}")
    L += [f'material_override = SubResource("{mat}")', "cast_shadow = 0",
          f"amount = {amount}", f"lifetime = {lifetime}"]
    if local:
        L.append("local_coords = true")
    L += [f'process_material = SubResource("{pid}")', 'draw_pass_1 = SubResource("quad")']
    nodes.append("\n".join(L))


# --- blade: three layers born inside the hilt (guard: y 0.194-0.24), carried
# up the blade by gravity. Reach = 0.5 * 4.0 * lifetime^2 above the hilt.
HILT = 0.215
process("outer", "outer_ramp", "taper", box=(0.017, 0.015, 0.005), scale=(0.105, 0.12), turb=0.008)
emitter("Outer", "outer", "outer_mat", HILT, 90, 0.62)
process("body", "body_ramp", "center_taper", box=(0.006, 0.015, 0.003), scale=(0.08, 0.09))
emitter("Body", "body", "body_mat", HILT, 130, 0.56, sort=0.1)
process("core", "core_ramp", "core_taper", box=(0.002, 0.015, 0.002), scale=(0.05, 0.06))
emitter("Core", "core", "core_mat", HILT, 90, 0.48, x=-0.003, sort=0.2)

# Licks: outer flames from both sides of the hilt, leaning outward as they
# climb. Uneven on purpose: each emitter has its own lean, count and life, two
# on the back edge and one on the front, with random lifetimes and jitter, so
# no two licks reach or bend the same.
LICKS = [   # (name, side, lean, amount, lifetime, turbulence)
    ("LicksBackWide",  +1, 1.3, 7, 0.45, 0.05),
    ("LicksBackLow",   +1, 0.5, 6, 0.6, 0.035),
    ("LicksFront",     -1, 0.8, 9, 0.5, 0.045),
]
for name, side, lean, amount, life, turb in LICKS:
    pid = name.lower()
    process(pid, "outer_ramp", "lick", box=(0.004, 0.015, 0.003), gravity=(lean * side, 4.0, 0),
            scale=(0.045, 0.07), rnd=0.6, turb=turb)
    emitter(name, pid, "outer_mat", HILT, amount, life, x=0.014 * side, sort=-0.05)


def write():
    head = ['[gd_scene format=3]', '',
            f'[ext_resource type="Shader" path="{DIR}/fire_sword_flame.gdshader" id="flame"]',
            f'[ext_resource type="Texture2D" path="{DIR}/flame_crescent.png" id="mask"]',
            f'[ext_resource type="Texture2D" path="{DIR}/flame_circle.png" id="alt_mask"]',
            f'[ext_resource type="Texture2D" path="{DIR}/flame_noise.png" id="noise"]']
    pre = []
    for mid, uni in MATERIALS.items():
        L = [f'[sub_resource type="ShaderMaterial" id="{mid}"]', "render_priority = 0",
             'shader = ExtResource("flame")',
             'shader_parameter/mask_tex = ExtResource("mask")',
             'shader_parameter/alt_mask_tex = ExtResource("alt_mask")',
             f"shader_parameter/alt_ratio = {f(CIRCLE_SHARE)}",
             'shader_parameter/noise_tex = ExtResource("noise")']
        for k, v in uni.items():
            if isinstance(v, tuple):      # source_color uniform: sRGB Color
                r, g, b = rgb(v)
                L.append(f"shader_parameter/{k} = Color({f(r)}, {f(g)}, {f(b)}, 1)")
            else:
                L.append(f"shader_parameter/{k} = {f(v)}")
        pre.append("\n".join(L))
    pre.append('[sub_resource type="QuadMesh" id="quad"]')
    for cid, pts in CURVES.items():
        data = ", ".join(f"Vector2({f(x)}, {f(y)}), 0.0, 0.0, 0, 0" for x, y in pts)
        pre.append(f'[sub_resource type="Curve" id="{cid}"]\n_data = [{data}]\npoint_count = {len(pts)}')
        pre.append(f'[sub_resource type="CurveTexture" id="{cid}_tex"]\ncurve = SubResource("{cid}")')
    for rid, stops in RAMPS.items():
        offs = ", ".join(f(o) for o, _, _ in stops)
        cols = ", ".join(f(x) for _, c, a in stops for x in (*(lin(v) for v in rgb(c)), a))
        pre.append(f'[sub_resource type="Gradient" id="{rid}_g"]\noffsets = PackedFloat32Array({offs})\n'
                   f'colors = PackedColorArray({cols})')
        pre.append(f'[sub_resource type="GradientTexture1D" id="{rid}"]\ngradient = SubResource("{rid}_g")')
    glow = ('[node name="FlameGlow" type="OmniLight3D" parent="." groups=["item_glow"]]\n'
            'transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0.005, 0.62, 0)\n'
            'light_color = Color(1, 0.5, 0.18, 1)\nlight_energy = 1.4\nomni_range = 2.2')
    with open(OUT, "w") as fh:
        fh.write("\n".join(head) + "\n\n" + "\n\n".join(pre + res) + "\n\n"
                 + '[node name="FireSwordFlame" type="Node3D"]\n\n' + "\n\n".join(nodes + [glow]) + "\n")
    print("wrote", os.path.normpath(OUT))


if __name__ == "__main__":
    write()
