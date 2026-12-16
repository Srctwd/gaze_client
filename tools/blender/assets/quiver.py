"""Quiver (item 8): stitched leather tube with a hardened cap, two straps
bands, a shoulder strap and a few fletched arrows showing. ~0.62 m tall.
Held like Bag (identity grip at the strap); BackGrip ready for a back
socket (slung diagonally)."""
from gz.build import *

ASSET = {
    "name": "Quiver",
    "glb": "res://assets/items/models/quiver.glb",
    "budget_tris": 450,
    "prefab": {
        "file": "Quiver.tscn",
        "markers": {
            "HandGrip": {"pos": (0, 0.42, -0.07)},
            "FirstPersonGrip": {"pos": (0, 0.42, -0.07)},
            "BackGrip": {"pos": (0, 0.3, -0.07), "rot": (0, 0, 25)},
        },
    },
}

H = 0.5        # tube height
R0, R1 = 0.055, 0.07   # bottom / mouth radius
SEG = 8


def build():
    leather = material("Leather", (0.30, 0.13, 0.05))
    dark = material("DarkLeather", (0.10, 0.045, 0.02))
    wood = material("Wood", (0.35, 0.22, 0.10))
    feather = material("Feather", (0.55, 0.08, 0.05))
    brass = material("Brass", (0.55, 0.38, 0.12), metallic=0.8, roughness=0.4)

    def tube(bm):
        # Open-mouthed tube: outer wall, rim, short inner wall, closed bottom.
        lathe(bm, [(R0 * 0.9, 0.0), (R0, 0.04), (R1, H), (R1 * 0.9, H + 0.005), (R1 * 0.88, H - 0.06)],
              segments=SEG, mat=0, cap_top=True, phase=math.pi / SEG)
        # Hardened cap and strap bands (slightly proud of the wall).
        lathe(bm, [(R0 * 1.06, -0.005), (R0 * 1.08, 0.07)], segments=SEG, mat=1, phase=math.pi / SEG)
        for z in (0.16, 0.40):
            r = R0 + (R1 - R0) * z / H
            lathe(bm, [(r * 1.07, z), (r * 1.07, z + 0.03)], segments=SEG, mat=1, phase=math.pi / SEG)
        # Brass rim ring.
        lathe(bm, [(R1 * 1.06, H - 0.02), (R1 * 1.06, H + 0.006)], segments=SEG, mat=4, phase=math.pi / SEG)

    def strap(bm):
        # Flat strap from the top band to the cap, standing off the back (-Y).
        pts = [(0.0, 0.415), (0.03, 0.33), (0.035, 0.2), (0.02, 0.1), (0.0, 0.03)]
        prev = None
        for i, (off, z) in enumerate(pts):
            r = R0 + (R1 - R0) * z / H + 0.012 + off
            ring = [bm.verts.new((x, -r - t, z)) for x in (-0.018, 0.018) for t in (0, 0.006)]
            if prev:
                for a, b in ((0, 2), (2, 3), (3, 1), (1, 0)):
                    bm.faces.new((prev[a], prev[b], ring[b], ring[a])).material_index = 1
            prev = ring

    def arrows(bm):
        # Shafts poking out of the mouth, fletching on top.
        spots = [(0.025, 0.02, 0.0), (-0.028, 0.01, 6), (0.0, -0.03, -5), (-0.01, 0.035, 9)]
        for i, (x, y, lean) in enumerate(spots):
            top = H + 0.13 + 0.025 * (i % 2)
            verts_before = len(bm.verts)
            lathe(bm, [(0.005, H - 0.05), (0.005, top)], segments=4, mat=2)
            # Two crossed vanes (thin boxes), feather colour.
            box(bm, (0, 0, top - 0.05), (0.04, 0.003, 0.08), mat=3)
            box(bm, (0, 0, top - 0.05), (0.003, 0.04, 0.08), mat=3)
            bm.verts.ensure_lookup_table()
            new = bm.verts[verts_before:]
            m = Matrix.Translation((x, y, 0)) @ Matrix.Rotation(math.radians(lean), 4, "X") \
                @ Matrix.Rotation(i * 0.7, 4, "Z")
            transform(bm, new, m)

    mats = [leather, dark, wood, feather, brass]
    objs = [mesh_object("Tube", tube, mats), mesh_object("Strap", strap, mats),
            mesh_object("Arrows", arrows, mats)]
    obj = join(objs, "Quiver")
    flat(obj)
    smart_uv(obj)
