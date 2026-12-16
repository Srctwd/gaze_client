"""CoconutBush (object type 14): a young coconut palm — fronds fanning out of
a short fibrous stump, a couple of green coconuts at its foot. Uses
CoconutTree's own palm atlas so the two match. Authored in CoconutTree's
units (same collision/scale ratios in object_types.json): ~4.5 tall."""
import os

from gz.build import *

ASSET = {
    "name": "CoconutBush",
    "glb": "res://assets/nature/bushes/CoconutBush.glb",
    "budget_tris": 400,
}

PROJECT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
ATLAS = os.path.join(PROJECT, "assets/nature/trees/CoconutTree_Palm Tree.png")

# Atlas regions (u0, u1, v0, v1), Blender UV (v up). Frond: base at top.
FROND_UV = (124 / 256, 184 / 256, 0.0, 1.0)
BARK_UV = (0.0, 80 / 256, 0.0, 1.0)


def build():
    palm = texture_material("Palm Tree", ATLAS, alpha_clip=True)
    husk = material("Husk", (0.22, 0.35, 0.08), roughness=0.9)

    def stump(bm):
        rings = lathe(bm, [(0.42, -0.1), (0.38, 0.35), (0.3, 0.8), (0.2, 1.15)],
                      segments=7, mat=0, cap_bottom=False, phase=0.2)
        return rings

    def fronds(bm, uv):
        import random
        rnd = random.Random(14)
        u0, u1, v0, v1 = FROND_UV
        specs = []
        n_outer = 9
        for i in range(n_outer):
            yaw = 2 * math.pi * i / n_outer + rnd.uniform(-0.2, 0.2)
            specs.append((yaw, rnd.uniform(3.0, 3.8), rnd.uniform(0.75, 1.0), rnd.uniform(0.9, 1.15)))
        for i in range(5):   # younger, steeper fronds in the middle
            yaw = 2 * math.pi * i / 5 + 0.5
            specs.append((yaw, rnd.uniform(2.4, 2.9), rnd.uniform(0.25, 0.4), 0.85))
        faces = []
        for yaw, length, droop, width in specs:
            # Spine bending: rises, then arcs down by `droop` (0 = upright).
            stations = 5
            rows = []
            for s in range(stations):
                t = s / (stations - 1)
                rise = 1.0 - droop * 0.6
                h = 1.0 + length * (rise * t - droop * 0.9 * t * t) + 0.05
                d = length * t * (0.35 + 0.65 * droop)
                w = width * 0.62 * math.sin(math.pi * min(0.15 + t, 1.0) * 0.95)
                fold = 0.12 * w   # V-fold: spine raised over the leaflets
                c = Vector((math.cos(yaw) * d, math.sin(yaw) * d, h))
                side = Vector((-math.sin(yaw), math.cos(yaw), 0)) * w
                rows.append(([bm.verts.new(c - side), bm.verts.new(c + Vector((0, 0, fold))),
                              bm.verts.new(c + side)], t))
            for (ra, ta), (rb, tb) in zip(rows, rows[1:]):
                va, vb = v1 - ta * (v1 - v0), v1 - tb * (v1 - v0)
                um = (u0 + u1) / 2
                for k in range(2):
                    f = bm.faces.new((ra[k], ra[k + 1], rb[k + 1], rb[k]))
                    f.material_index = 0
                    uk0, uk1 = (u0, um) if k == 0 else (um, u1)
                    for loop, (u, v) in zip(f.loops, ((uk0, va), (uk1, va), (uk1, vb), (uk0, vb))):
                        loop[uv].uv = (u, v)
                    faces.append(f)
        return faces

    def build_bush(bm):
        uv = bm.loops.layers.uv.new("UVMap")
        n0 = len(bm.faces)
        stump(bm)
        bm.faces.ensure_lookup_table()
        bu0, bu1, bv0, bv1 = BARK_UV
        for f in bm.faces[n0:]:
            for loop in f.loops:
                co = loop.vert.co
                a = (math.atan2(co.y, co.x) / (2 * math.pi)) % 1.0
                loop[uv].uv = (bu0 + (bu1 - bu0) * a, bv0 + (co.z + 0.1) / 1.25 * (bv1 - bv0))
        fronds(bm, uv)
        # Coconuts at the foot: small faceted spheres.
        for x, y, r in ((0.6, 0.25, 0.22), (0.35, 0.62, 0.2)):
            n1 = len(bm.faces)
            res = bmesh.ops.create_icosphere(bm, subdivisions=1, radius=r)
            transform(bm, res["verts"], Matrix.Translation((x, y, r * 0.8)))
            bm.faces.ensure_lookup_table()
            for f in bm.faces[n1:]:
                f.material_index = 1

    obj = mesh_object("CoconutBush", build_bush, [palm, husk])
    flat(obj)
