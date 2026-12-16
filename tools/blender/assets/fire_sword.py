"""Fire Sword (item 21): a sword whose blade is made of fire.

The mesh is only the hilt, shaped after the reference sprite: a short,
chunky crimson crossguard with lit bevels and salmon-pink ends, a short
spiral-wrapped dark brown grip, and a chunky amber pommel block with dark
bevels and a bright inset centre. There is no metal blade. The blade is
the particle flame in assets/effects/fire_sword/fire_sword_flame.tscn, instanced by
assets/items/FireSword.tscn. Colours are sampled from the reference sprite.

Frame: blade along +Z (Godot +Y), width X (cutting edge -X, flame back
+X), thickness Y. The flame blade runs ~0.85 m above the guard. The
handle is centred at z=0.13 so the Sword-style grip holds it."""
from gz.build import *

ASSET = {
    "name": "FireSword",
    "glb": "res://assets/items/models/fire_sword.glb",
    "budget_tris": 650,
    "prefab": {
        "file": "FireSword.tscn",
        "hit_sound": "fire",
        "markers": {
            "HandGrip": {"pos": (0, 0.13, 0), "rot": (90, 0, 0)},
            "FirstPersonGrip": {"pos": (0, 0.13, 0), "rot": (90, 0, 0)},
        },
    },
}

# Colours sampled from the reference sprite (sRGB), glow = emission factor.
PALETTE = {
    "Crimson":      ((138, 2, 2),     0.0),
    "CrimsonLight": ((222, 70, 34),   0.0),
    "CrimsonPink":  ((249, 168, 151), 0.0),
    "HiltOutline":  ((22, 8, 6),      0.0),
    "GripDark":     ((44, 24, 12),    0.0),
    "Grip":         ((79, 46, 24),    0.0),
    "Amber":        ((156, 72, 0),    0.5),
    "AmberLight":   ((253, 175, 31),  0.7),   # bright centre of the pommel (FlameGold)
    "AmberDark":    ((139, 36, 8),    0.4),   # red-brown bevels (FlameDeep)
    "FlameYellow":  ((255, 223, 44),  0.8),   # glowing mouth the flame blade rises from
}

# ---------------------------------------------------------------- hilt

GUARD_Z = (0.194, 0.230)     # crossguard bottom / top
GUARD_X = 0.088               # half span
GRIP = (0.068, 0.196)         # short wrapped grip, centred on HandGrip (z=0.13)
POMMEL_Z = 0.038              # pommel block centre
POMMEL = 0.052                # pommel block size


def srgb_to_linear(c):
    c = c / 255.0
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def make_materials():
    mats, idx = [], {}
    for name, (col, glow) in PALETTE.items():
        lin = tuple(srgb_to_linear(c) for c in col)
        metal = name in ("HiltOutline",)
        if glow > 0:
            m = material(name, lin, roughness=0.9, emission=tuple(c * glow for c in lin))
        else:
            m = material(name, lin, metallic=0.6 if metal else 0.0, roughness=0.5 if metal else 0.7)
        idx[name] = len(mats)
        mats.append(m)
    return mats, idx


# ---------------------------------------------------------------- hilt

def ring_faces(bm, lo, hi, mats):
    n = len(lo)
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((lo[i], lo[j], hi[j], hi[i])).material_index = mats[i]


def rounded_rect(hw, hh, r, seg=2):
    """Rectangle (half width, half height) with corners rounded by radius r
    in `seg` facets each, counter-clockwise from the top-right corner."""
    pts = []
    for cx, cy, a0 in ((hw - r, hh - r, 0.0), (-hw + r, hh - r, 90.0),
                       (-hw + r, -hh + r, 180.0), (hw - r, -hh + r, 270.0)):
        for k in range(seg + 1):
            a = math.radians(a0 + 90.0 * k / seg)
            pts.append((cx + math.cos(a) * r, cy + math.sin(a) * r))
    return pts


def paint_by_normal(faces, M, top, side, bottom):
    """Material by facing: lit top, body sides, dark underside."""
    for f in faces:
        nz = f.normal.z
        f.material_index = M[top if nz > 0.45 else bottom if nz < -0.85 else side]


def crossguard(bm, M):
    """Short, chunky crossguard: a rounded bar swept along X, arms tipping
    up a little toward the blade, ends rounded off. Lit top, dark underside,
    salmon-pink highlight on the ends."""
    z0, z1 = GUARD_Z
    zc, hh = (z0 + z1) / 2, (z1 - z0) / 2
    hw = 0.018                                # half depth (Y)
    sec = rounded_rect(hw, hh, 0.0075)
    # Stations along X; the last ones shrink to round the ends off.
    xs = [(-GUARD_X, 0.72), (-GUARD_X + 0.005, 0.93), (-GUARD_X + 0.016, 1.0), (-0.030, 1.0),
          (0.030, 1.0), (GUARD_X - 0.016, 1.0), (GUARD_X - 0.005, 0.93), (GUARD_X, 0.72)]
    rings = []
    for x, k in xs:
        a = abs(x) / GUARD_X
        lift = 0.006 * max(0.0, a - 0.35) / 0.65   # arms tip up a touch
        grow = (1.0 + 0.16 * max(0.0, a - 0.6) / 0.4) * k   # ends flare, then round off
        rings.append([bm.verts.new((x, y * grow, zc + lift + z * grow)) for y, z in sec])
    n = len(sec)
    for i, (lo, hi) in enumerate(zip(rings, rings[1:])):
        fs = []
        for j in range(n):
            jj = (j + 1) % n
            fs.append(bm.faces.new((lo[j], lo[jj], hi[jj], hi[j])))
        bm.normal_update()
        ends = i in (0, 1, len(rings) - 3, len(rings) - 2)
        paint_by_normal(fs, M, "CrimsonPink" if ends else "CrimsonLight",
                        "CrimsonLight" if ends else "Crimson", "HiltOutline")
    for cap in (list(reversed(rings[0])), rings[-1]):
        bm.faces.new(cap).material_index = M["CrimsonPink"]
    # Raised, rounded centre block where the flame blade springs from.
    blk = rounded_rect(0.026, 0.021, 0.008)
    lo = [bm.verts.new((x, y, z1 - 0.002)) for x, y in blk]
    hi = [bm.verts.new((x * 0.82, y * 0.82, z1 + 0.010)) for x, y in blk]
    m = len(blk)
    for j in range(m):
        jj = (j + 1) % m
        bm.faces.new((lo[j], lo[jj], hi[jj], hi[j])).material_index = M["Crimson"]
    bm.faces.new(hi).material_index = M["FlameYellow"]   # glowing mouth the flame blade rises from
    bm.faces.new(list(reversed(lo))).material_index = M["Crimson"]


def grip(bm, M):
    """Plain, smooth leather grip: a 10-sided core with a gentle swell, dark
    end caps."""
    g0, g1 = GRIP
    seg, n = 10, 8
    rings = []
    for i in range(n + 1):
        t = i / n
        z = g0 + (g1 - g0) * t
        r = 0.0158 * (1.0 + 0.07 * math.sin(t * math.pi))
        rings.append([bm.verts.new((math.cos(2 * math.pi * k / seg) * r,
                                    math.sin(2 * math.pi * k / seg) * r * 0.9, z)) for k in range(seg)])
    for i, (lo, hi) in enumerate(zip(rings, rings[1:])):
        ring_faces(bm, lo, hi, [M["Grip"]] * seg)
    bm.faces.new(list(reversed(rings[0]))).material_index = M["GripDark"]
    bm.faces.new(rings[-1]).material_index = M["GripDark"]


def pommel(bm, M):
    """Chunky amber block: chamfered cube with dark red-brown bevels and a
    bright orange-yellow inset centre on its broad faces."""
    h = POMMEL / 2
    res = bmesh.ops.create_cube(bm, size=POMMEL)
    verts = res["verts"]
    for v in verts:
        v.co.y *= 0.85
        v.co.z = v.co.z * 0.9 + POMMEL_Z
    edges = list(bm.edges)   # pommel has its own bmesh
    bev = bmesh.ops.bevel(bm, geom=edges + verts, offset=0.008, segments=2, affect="EDGES",
                          profile=0.5, clamp_overlap=True)
    for f in bev["faces"]:
        f.material_index = M["AmberDark"]
    bevelled = set(bev["faces"])
    main = [f for f in bm.faces if f not in bevelled]
    for f in main:
        f.material_index = M["Amber"]
    broad = [f for f in main if abs(f.normal.y) > 0.9 or abs(f.normal.x) > 0.9]
    ins = bmesh.ops.inset_individual(bm, faces=broad, thickness=0.007, depth=0.003)
    for f in broad:
        f.material_index = M["AmberLight"]
    for f in ins["faces"]:
        f.material_index = M["Amber"]
    # Short dark neck joining the grip.
    lathe(bm, [(0.013, POMMEL_Z + h * 0.9 - 0.002), (0.016, GRIP[0] + 0.002)],
          segments=8, mat=M["AmberDark"], phase=math.pi / 8)


# ---------------------------------------------------------------- build

def build():
    mats, M = make_materials()
    parts = [
        mesh_object("Guard", lambda bm: crossguard(bm, M), mats),
        mesh_object("Grip", lambda bm: grip(bm, M), mats),
        mesh_object("Pommel", lambda bm: pommel(bm, M), mats),   # own bmesh: pommel() bevels every edge
    ]
    obj = join(parts, "FireSword")
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(obj.data)
    bm.free()
    soften(obj, SHARP_ANGLE)
    smart_uv(obj)


SHARP_ANGLE = 50.0   # degrees: creases sharper than this stay hard


def soften(obj, angle):
    """Smooth shading with hard edges only above `angle` (auto-smooth by
    hand), so the rounded bevels read soft while real corners stay crisp."""
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    lim = math.radians(angle)
    for f in bm.faces:
        f.smooth = True
    for e in bm.edges:
        e.smooth = not (len(e.link_faces) != 2 or e.calc_face_angle(0.0) > lim)
    bm.to_mesh(obj.data)
    bm.free()
