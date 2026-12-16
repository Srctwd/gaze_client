"""Arrow base: the one arrow model shared by Arrow (item 10) and Flaming Arrow
(item 12), as item prefabs and as the flying projectiles. Iron bodkin-leaf
head on a socket, ash shaft, sinew bindings, three vanes (one red cock
feather) and a horn nock with a string notch.

Frame (kept from the old Arrow.tscn so held/flying arrows line up): tip toward
Godot -Z (Blender +Y) at z = -0.75, nock end at z = +0.52, shaft centred on
the Z axis. Prefabs: Arrow.tscn / FlamingArrow.tscn (hand-written, not
generated: one base, several users)."""
from gz.build import *

ASSET = {
    "name": "ArrowBase",
    "glb": "res://assets/items/models/arrow_base.glb",
    "budget_tris": 300,
}

TIP, NOCK = 0.75, -0.52      # along the arrow (lathe Z, Blender +Y after rot)
SHAFT_R = 0.0085
SEG = 6

# Head outline in the (lathe Y, lathe Z) plane, upper half, tip first; it is
# mirrored for the lower half. Ends at the neck where it meets the socket.
HEAD = [(0.0, TIP), (0.024, TIP - 0.072), (0.027, TIP - 0.086),
        (0.019, TIP - 0.112), (0.0085, TIP - 0.094)]
RIDGE = (0.0055, TIP - 0.07)   # half thickness / where the midrib peaks

# Vane profile (radius from the axis, distance from its front end), front
# (toward the tip) to back.
VANE = [(SHAFT_R, 0.0), (0.016, 0.012), (0.027, 0.07), (0.033, 0.13),
        (0.034, 0.158), (SHAFT_R, 0.172)]
VANE_BACK = NOCK + 0.045      # back end of the vanes along the arrow


def head(bm, mat):
    """Flat leaf blade with a raised midrib, faceted both sides."""
    up = HEAD
    down = [(-y, z) for y, z in reversed(HEAD[1:-1])]
    outline = up + [(0.0, HEAD[-1][1] - 0.004)] + down   # closed, CCW-ish
    ring = [bm.verts.new((0.0, y, z)) for y, z in outline]
    t, zr = RIDGE
    left = bm.verts.new((t, 0.0, zr))
    right = bm.verts.new((-t, 0.0, zr))
    n = len(ring)
    for i in range(n):
        a, b = ring[i], ring[(i + 1) % n]
        bm.faces.new((left, a, b)).material_index = mat
        bm.faces.new((right, b, a)).material_index = mat


def vane(bm, angle, mat):
    """One feather: thin slab, fixed to the shaft along its root."""
    n0 = len(bm.verts)
    z_front = VANE_BACK + VANE[-1][1]
    pts = [(r, z_front - d) for r, d in VANE]
    th = 0.0011
    front = [bm.verts.new((x, th, z)) for x, z in pts]
    back = [bm.verts.new((x, -th, z)) for x, z in pts]
    bm.faces.new(front).material_index = mat
    bm.faces.new(list(reversed(back))).material_index = mat
    for a in range(len(pts) - 1):
        bm.faces.new((back[a], back[a + 1], front[a + 1], front[a])).material_index = mat
    bm.verts.ensure_lookup_table()
    transform(bm, bm.verts[n0:], Matrix.Rotation(angle, 4, "Z"))


def build():
    wood = material("Wood", (0.46, 0.29, 0.13), roughness=0.9)
    iron = material("Iron", (0.24, 0.24, 0.26), metallic=0.85, roughness=0.35)
    sinew = material("Sinew", (0.20, 0.09, 0.05))
    feather = material("Feather", (0.86, 0.83, 0.74))
    cock = material("FeatherRed", (0.62, 0.07, 0.04))
    horn = material("Horn", (0.80, 0.72, 0.55), roughness=0.5)

    def arrow(bm):
        # Shaft, slightly barrelled (thicker in the middle).
        lathe(bm, [(SHAFT_R * 0.9, NOCK + 0.02), (SHAFT_R, 0.05),
                   (SHAFT_R * 0.92, TIP - 0.13)], segments=SEG, mat=0)
        # Head socket: tapered iron ferrule over the shaft end.
        lathe(bm, [(0.0098, TIP - 0.15), (0.0108, TIP - 0.135), (0.0095, TIP - 0.112),
                   (0.0075, TIP - 0.096)], segments=SEG, mat=1, phase=math.pi / SEG)
        head(bm, 1)
        # Sinew whipping behind the socket and at both ends of the fletching.
        for z0, z1 in ((TIP - 0.175, TIP - 0.152),
                       (VANE_BACK + VANE[-1][1] - 0.004, VANE_BACK + VANE[-1][1] + 0.014),
                       (VANE_BACK - 0.016, VANE_BACK + 0.002)):
            lathe(bm, [(SHAFT_R + 0.0018, z0), (SHAFT_R + 0.0022, (z0 + z1) / 2),
                       (SHAFT_R + 0.0018, z1)], segments=SEG, mat=2, phase=math.pi / SEG)
        # Horn nock: a collar, then two prongs around the string notch.
        lathe(bm, [(SHAFT_R * 0.9, NOCK + 0.026), (0.0102, NOCK + 0.016),
                   (0.0102, NOCK + 0.011)], segments=SEG, mat=5)
        box(bm, (0.0, 0.0058, NOCK + 0.0055), (0.0150, 0.0060, 0.011), mat=5)
        box(bm, (0.0, -0.0058, NOCK + 0.0055), (0.0150, 0.0060, 0.011), mat=5)
        # Three vanes, 120 deg apart, the red cock feather straight up
        # (lathe -Y is Blender +Z after the rotation below).
        for k in range(3):
            vane(bm, 1.5 * math.pi + k * 2 * math.pi / 3, 4 if k == 0 else 3)
        bm.verts.ensure_lookup_table()
        # Lathe Z → Blender +Y (tip forward = Godot -Z).
        transform(bm, bm.verts[:], Matrix.Rotation(-math.pi / 2, 4, "X"))

    obj = mesh_object("ArrowBase", arrow, [wood, iron, sinew, feather, cock, horn])
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(obj.data)
    bm.free()
    flat(obj)
    smart_uv(obj)
