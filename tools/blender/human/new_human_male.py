"""new_human_male: a better-looking human male on the HumanMale rig.

Re-runnable. It never opens or writes HumanMale.blend in place: it copies it
to new_human_male.blend (next to it, in the blend dir) and works on the copy.

    blender -b --factory-startup --python tools/blender/human/new_human_male.py [-- --check]
    tools/blender/gzb.py export ~/Downloads/blender-5.2.0-linux-x64/blend/new_human_male.blend \\
        res://assets/characters/new_human_male/new_human_male.glb

What it does to the copy:
- Every body part is rebuilt as a dense sculpted surface on the same bones.
  Torso and head (body.py): pecs, abs, collarbones, shoulder blades, spine,
  glutes; a face with nose, lips, eye sockets, brow, cheekbones, jaw and
  real ears. Arms and legs (limbs.py): deltoid, biceps, triceps, elbow,
  forearm, a hand with four curled fingers and a thumb; quads, kneecap,
  calf, ankle bones and a foot. The arm owns the shoulder ball and the torso
  slopes into it. The torso's bottom edge tucks just inside the thighs, so
  the seam reads as the hip crease.
- Skinning: where two parts overlap (shoulder cap / arm root, hem / thigh tops,
  neck / nape) one position-only weight field is used by both parts, so
  coincident points move together (the HumanMale seams opened 5-11 cm in
  Swing/Walk). Weights are normalised, at most 4 per vertex.
- One 1024 skin atlas for all six parts, painted from the 3D surface with
  per-vertex ambient occlusion (paint.py): eyes, brows, lips, stubble,
  nostrils, nipples, muscle lines, knees, knuckles. It is kept light, because
  SkinTint multiplies it by the player's colour.
- Hair: six styles (hair.py) as separate meshes Hair_<style>, 100% Head,
  material `Hair` with alpha-cut strand tips. The game shows one of them
  (hair_style.gd); "bald" is none.

Untouched on purpose: the armature (names, rest pose, rolls) and the actions,
so animations, HumanMale.tscn's sockets and rig-built clothes keep working.
"""
import bpy
import bmesh
import math
import os
import shutil
import sys

import numpy as np
from mathutils import Matrix, Vector, kdtree
from mathutils.bvhtree import BVHTree

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import body   # noqa: E402
import hair   # noqa: E402
import limbs  # noqa: E402
import paint  # noqa: E402

BLEND_DIR = os.path.expanduser("~/Downloads/blender-5.2.0-linux-x64/blend")
SRC = os.path.join(BLEND_DIR, "HumanMale.blend")
OUT = os.path.join(BLEND_DIR, "new_human_male.blend")
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
TEX_DIR = os.path.join(REPO, "assets", "characters", "textures")
SKIN_PNG = os.path.join(TEX_DIR, "new_human_male_skin.png")
HAIR_PNG = os.path.join(TEX_DIR, "new_human_male_hair.png")
ATLAS = 1024
PREVIEW_HAIR_COLOR = (0.30, 0.20, 0.12, 1.0)

TORSO, ARM_L, ARM_R, LEG_L, LEG_R, HEAD = (
    "Base.001", "Base.005", "Base.008", "Base.006", "Base.007", "Base.009")
MAX_INFLUENCES = 4
SHOULDER_BAND = tuple(float(v) for v in os.environ.get("NHM_SHOULDER_BAND", "0.12,0.30").split(","))

# Atlas regions (u0, v0, u1, v1).
REGIONS = {
    paint.TORSO: (0.0, 0.0, 0.5, 1.0),
    paint.HEAD: (0.5, 0.56, 1.0, 1.0),
    "ear_l": (0.5, 0.5, 0.6, 0.555),
    "ear_r": (0.6, 0.5, 0.7, 0.555),
    "hand_l": (0.7, 0.5, 0.85, 0.555),
    "hand_r": (0.85, 0.5, 1.0, 0.555),
    "arm_l": (0.5, 0.38, 1.0, 0.49),
    "arm_r": (0.5, 0.26, 1.0, 0.37),
    "leg_l": (0.5, 0.13, 0.86, 0.25),
    "foot_l": (0.86, 0.13, 1.0, 0.25),
    "leg_r": (0.5, 0.0, 0.86, 0.12),
    "foot_r": (0.86, 0.0, 1.0, 0.12),
}
PART_OF = {TORSO: paint.TORSO, HEAD: paint.HEAD, ARM_L: paint.ARM_L,
           ARM_R: paint.ARM_R, LEG_L: paint.LEG_L, LEG_R: paint.LEG_R}

smooth, clamp = body.smooth, body.clamp


def lerp_w(a, b, t):
    keys = set(a) | set(b)
    return {k: a.get(k, 0.0) * (1 - t) + b.get(k, 0.0) * t for k in keys}


# ---------------------------------------------------------------- weight fields
# World metres. Measured on HumanMale: arm meshes span |x| >= 0.164 and
# z >= 1.513, leg meshes top out at z = 1.085.

def shoulder_field(p):
    side = "L" if p.x > 0 else "R"
    # The bend spans the shoulder cap: the cap drops with the arm like a real
    # shoulder (picked from renders: a narrower band inside the cap folds it
    # into a lip, a band further out leaves the cap as a shelf).
    a = smooth(SHOULDER_BAND[0], SHOULDER_BAND[1], abs(p.x))
    rest = 1.0 - a
    return {f"Arm.{side}": a, f"Shoulder.{side}": rest * 0.85, "Chest": rest * 0.15}


def hip_field(p):
    leg = 1.0 - smooth(0.92, 1.09, p.z)
    rest = 1.0 - leg
    if abs(p.x) < 0.005:
        # The crotch centre line: both legs equally, Core for the rest, which
        # keeps it within 4 influences.
        return {"Leg.L": leg * 0.5, "Leg.R": leg * 0.5, "Core": rest}
    s = "L" if p.x > 0 else "R"
    return {f"Leg.{s}": leg, f"Hip.{s}": rest * 0.4, "Core": rest * 0.6}


def spine_field(p):
    c = smooth(1.28, 1.44, p.z)
    n1 = smooth(1.63, 1.69, p.z)
    n2 = smooth(1.72, 1.765, p.z)
    return {"Core": 1 - c, "Chest": c * (1 - n1), "Neck": n1 * (1 - n2), "Head": n1 * n2}


def torso_weights(p):
    own = spine_field(p)
    k_sh = smooth(0.10, 0.16, abs(p.x)) * smooth(1.44, 1.50, p.z)
    if k_sh > 0:
        return lerp_w(own, shoulder_field(p), k_sh)
    k_hip = 1.0 - smooth(1.09, 1.15, p.z)
    if k_hip > 0:
        return lerp_w(own, hip_field(p), k_hip)
    return own


def head_weights(p):
    theta = math.degrees(math.atan2(p.x, -(p.y - body.HEAD_AXIS_Y)))
    k = smooth(100, 140, abs(theta)) * (1 - smooth(1.73, 1.765, p.z))
    return lerp_w({"Head": 1.0}, spine_field(p), k)


def arm_weights(p):
    x = abs(p.x)
    if x < SHOULDER_BAND[1]:
        return shoulder_field(p)
    s = "L" if p.x > 0 else "R"
    f = smooth(0.48, 0.57, x)
    h = smooth(0.75, 0.80, x)
    return {f"Arm.{s}": 1 - f, f"Forearm.{s}": f * (1 - h), f"Hand.{s}": h}


def leg_weights(p):
    s = "L" if p.x > 0 else "R"
    k = smooth(0.44, 0.53, p.z)
    fo = 1 - smooth(0.05, 0.10, p.z)
    chain = {f"Leg.{s}": k * (1 - fo), f"Shin.{s}": (1 - k) * (1 - fo), f"Foot.{s}": fo}
    if p.z <= 0.86:
        return chain
    return lerp_w(chain, hip_field(p), smooth(0.86, 0.90, p.z))


def set_weights(o, v_index, w, bones):
    w = {k: x for k, x in w.items() if x > 1e-4 and k in bones}
    top = sorted(w.items(), key=lambda kv: -kv[1])[:MAX_INFLUENCES]
    s = sum(x for _, x in top)
    if s <= 0:
        raise RuntimeError(f"{o.name} v{v_index}: no weights left")
    for vg in o.vertex_groups:
        vg.remove([v_index])
    for name, x in top:
        vg = o.vertex_groups.get(name) or o.vertex_groups.new(name=name)
        vg.add([v_index], x / s, "REPLACE")


# ---------------------------------------------------------------- mesh helpers

def bake_object_transforms(arm):
    """Mesh data in armature space; object = identity child of the armature."""
    for o in arm.children:
        if o.type != "MESH":
            continue
        o.data.transform(arm.matrix_world.inverted() @ o.matrix_world)
        o.matrix_parent_inverse = Matrix.Identity(4)
        o.matrix_basis = Matrix.Identity(4)
    bpy.context.view_layer.update()


def replace_mesh(o, arm, verts, faces, uvs, smooth_shade=True, recalc=True):
    """Give object `o` new mesh data from world-space verts; uvs: per face, a
    list of (u, v) per corner. Vertex groups are emptied."""
    inv = arm.matrix_world.inverted()
    me = bpy.data.meshes.new(o.name + "_mesh")
    me.from_pydata([inv @ v for v in verts], [], faces)
    uvl = me.uv_layers.new(name="UVMap")
    li = 0
    for poly, fuv in zip(me.polygons, uvs):
        for k, loop in enumerate(poly.loop_indices):
            uvl.data[loop].uv = fuv[k]
    me.update()
    if recalc:
        bm = bmesh.new()
        bm.from_mesh(me)
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
        bm.to_mesh(me)
        bm.free()
    for poly in me.polygons:
        poly.use_smooth = smooth_shade
    mats = list(o.data.materials)
    old = o.data
    o.data = me
    for m in mats:
        me.materials.append(m)
    if old.users == 0:
        bpy.data.meshes.remove(old)
    for vg in list(o.vertex_groups):
        o.vertex_groups.remove(vg)
    return me


def world_verts(o):
    return [o.matrix_world @ v.co for v in o.data.vertices]


# ---------------------------------------------------------------- torso

def make_hug():
    """The thighs' outer surface radius about the torso axis at (theta, z),
    found by casting from outside in against the leg meshes."""
    verts, polys = [], []
    for name in (LEG_L, LEG_R):
        o = bpy.data.objects[name]
        base = len(verts)
        verts += world_verts(o)
        polys += [[base + i for i in p.vertices] for p in o.data.polygons]
    bvh = BVHTree.FromPolygons(verts, polys)

    def hug(theta, z):
        cy = body.TORSO_BASE.cy_at(z)
        th = math.radians(theta)
        d = Vector((math.sin(th), -math.cos(th), 0))
        origin = Vector((0, cy, z)) + d * 0.5
        hit = bvh.ray_cast(origin, -d, 0.5)
        if hit[0] is None:
            return 0.0
        return 0.5 - hit[3]
    return hug


def build_torso(arm):
    hug_r = make_hug()
    A, T = body.TORSO_ANGLES, body.TORSO_TS
    na = len(A)
    verts, faces, uvs = [], [], []
    zs = np.array([[body.torso_z(th, t) for th in A] for t in T])
    base = np.array([[body.torso_radius(th, zs[k, i]) for i, th in enumerate(A)]
                     for k in range(len(T))])
    r = base.copy()
    # The bottom edge tucks just inside the thighs (which are much slimmer
    # than the pelvis) and opens out to the hips over the first 8 cm, so the
    # seam reads as the crease where the thigh leaves the hip, not as a hem.
    hug = np.array([[hug_r(th, zs[k, i]) for i, th in enumerate(A)] for k in range(len(T))])
    for k in range(len(T)):
        for i, th in enumerate(A):
            zb = body.torso_bottom_z(th)
            if hug[k, i] > 0:
                w = smooth(zb, zb + 0.08, zs[k, i])
                inner = hug[k, i] - 0.006
                r[k, i] = inner + (r[k, i] - inner) * w
            else:
                # Between the thighs (front and back centre): the pelvis curves
                # in underneath to the crotch instead of hanging down.
                w = smooth(zb, zb + 0.07, zs[k, i]) ** 0.7
                r[k, i] = 0.05 + (r[k, i] - 0.05) * w
    for k in range(len(T)):
        for i, th in enumerate(A):
            verts.append(body.torso_pos(th, zs[k, i], r[k, i]))
    u = lambda i: (A[i] + 180) / 360
    for k in range(len(T) - 1):
        for i in range(na):
            j = (i + 1) % na
            a, b = k * na, (k + 1) * na
            faces.append((a + i, a + j, b + j, b + i))
            uvs.append([(u(i), T[k]), (u(j), T[k]), (u(j), T[k + 1]), (u(i), T[k + 1])])
    bottom = len(verts)
    verts.append(Vector((0, 0.0, body.TORSO_BOTTOM_FRONT + 0.004)))
    top = len(verts)
    verts.append(Vector((0, body.TORSO_BASE.cy_at(body.TORSO_TOP), body.TORSO_TOP + 0.01)))
    last = (len(T) - 1) * na
    for i in range(na):
        j = (i + 1) % na
        faces.append((bottom, j, i))
        uvs.append([((u(i) + u(j)) / 2, 0.0), (u(j), 0.0), (u(i), 0.0)])
        faces.append((top, last + i, last + j))
        uvs.append([((u(i) + u(j)) / 2, 1.0), (u(i), 1.0), (u(j), 1.0)])
    return verts, faces, uvs


# ---------------------------------------------------------------- head

def head_u(theta):
    """Warped so the face (|theta| < 70) gets more texels."""
    def F(t):
        a = max(-70.0, min(70.0, t))
        out = 2.4 * (a + 70)
        if t > 70:
            out += t - 70
        if t < -70:
            out -= (-70 - t)
        return out
    return (F(theta) - F(-180)) / (F(180) - F(-180))


def build_head():
    A, Z = body.HEAD_ANGLES, body.HEAD_ZS
    na = len(A)
    verts, faces, uvs, ear_faces = [], [], [], set()
    for z in Z:
        for th in A:
            verts.append(body.head_point(th, z))
    v = lambda z: (z - body.HEAD_BOTTOM) / (body.HEAD_TOP - body.HEAD_BOTTOM)
    for k in range(len(Z) - 1):
        for i in range(na):
            j = (i + 1) % na
            a, b = k * na, (k + 1) * na
            uj = head_u(A[j]) if j else 1.0
            faces.append((a + i, a + j, b + j, b + i))
            uvs.append([(head_u(A[i]), v(Z[k])), (uj, v(Z[k])), (uj, v(Z[k + 1])), (head_u(A[i]), v(Z[k + 1]))])
    top = len(verts)
    verts.append(Vector((0, body.HEAD_AXIS_Y, body.HEAD_TOP)))
    bottom = len(verts)
    verts.append(Vector((0, body.HEAD_AXIS_Y + 0.01, body.HEAD_BOTTOM + 0.004)))
    last = (len(Z) - 1) * na
    for i in range(na):
        j = (i + 1) % na
        ui, uj = head_u(A[i]), (head_u(A[j]) if j else 1.0)
        faces.append((top, last + i, last + j))
        uvs.append([((ui + uj) / 2, 1.0), (ui, v(Z[-1])), (uj, v(Z[-1]))])
        faces.append((bottom, j, i))
        uvs.append([((ui + uj) / 2, 0.0), (uj, 0.0), (ui, 0.0)])

    def surface_x(y, z):
        best = None
        for th in range(55, 140):
            p = body.head_point(th, z)
            if best is None or abs(p.y - y) < abs(best.y - y):
                best = p
        return abs(best.x)

    for side, region in ((1, "ear_l"), (-1, "ear_r")):
        rows = body.ear_grid(side, surface_x)
        base = len(verts)
        cols = len(rows[0])
        for row in rows:
            verts += row
        for k in range(len(rows) - 1):
            for i in range(cols - 1):
                a, b = base + k * cols, base + (k + 1) * cols
                f = (a + i, a + i + 1, b + i + 1, b + i)
                faces.append(f)
                ear_faces.add(len(faces) - 1)
                uvs.append([((verts[q].y - body.HEAD_AXIS_Y + 0.004) / 0.045,
                             (verts[q].z - 1.785) / 0.08) for q in f])
    return verts, faces, uvs, ear_faces


# ---------------------------------------------------------------- UV atlas

def fit_region(me, part_of_poly, wrap_axis_of):
    """Each part's raw UVs → its atlas region. Raw UVs of a cylindrical
    unwrap wrap around on one axis: faces crossing the seam get their high
    corners moved down by 1 first."""
    uvl = me.uv_layers["UVMap"]
    groups = {}
    for poly in me.polygons:
        groups.setdefault(part_of_poly(poly.index), []).append(poly)
    for region, polys in groups.items():
        axis = wrap_axis_of(region)
        corners = []
        for poly in polys:
            uvs = [Vector(uvl.data[l].uv) for l in poly.loop_indices]
            if axis is not None:
                vals = [c[axis] for c in uvs]
                if max(vals) - min(vals) > 0.5:
                    for c in uvs:
                        if c[axis] > 0.5:
                            c[axis] -= 1.0
            corners.append((poly, uvs))
        lo = Vector((min(c.x for _, u in corners for c in u), min(c.y for _, u in corners for c in u)))
        hi = Vector((max(c.x for _, u in corners for c in u), max(c.y for _, u in corners for c in u)))
        u0, v0, u1, v1 = REGIONS[region]
        pad = 4 / ATLAS
        u0, v0, u1, v1 = u0 + pad, v0 + pad, u1 - pad, v1 - pad
        for poly, uvs in corners:
            for l, c in zip(poly.loop_indices, uvs):
                tx = (c.x - lo.x) / max(hi.x - lo.x, 1e-9)
                ty = (c.y - lo.y) / max(hi.y - lo.y, 1e-9)
                uvl.data[l].uv = (u0 + (u1 - u0) * tx, v0 + (v1 - v0) * ty)


def limb_uvs(o, part):
    """Arms: along |x| → u, around the arm → v. Legs: down → u, around → v."""
    me = o.data
    uvl = me.uv_layers.get("UVMap") or me.uv_layers.new(name="UVMap")
    mw = o.matrix_world
    for poly in me.polygons:
        for l in poly.loop_indices:
            p = mw @ me.vertices[me.loops[l].vertex_index].co
            if part in (paint.ARM_L, paint.ARM_R):
                along = (abs(p.x) - 0.16) / (1.09 - 0.16)
                around = math.atan2(p.z - 1.595, p.y - 0.02) / (2 * math.pi) + 0.5
            else:
                sx = 1 if part == paint.LEG_L else -1
                along = 1 - p.z / 1.09
                around = math.atan2(p.x - sx * 0.126, -p.y) / (2 * math.pi) + 0.5
            uvl.data[l].uv = (along, around)
    fit_region(me, lambda i: part, lambda r: 1)


# ---------------------------------------------------------------- AO + texture

def vertex_ao(objs, rays=48, dist=0.18):
    """Per-vertex ambient occlusion, each part against itself only: the
    parts move relative to each other (the rest pose is a T), so occlusion
    from another part would be baked where it isn't in most poses."""
    rng = np.random.default_rng(3)
    u1, u2 = rng.random(rays), rng.random(rays)
    r = np.sqrt(u1)
    hemi = [Vector((r[k] * math.cos(2 * math.pi * u2[k]), r[k] * math.sin(2 * math.pi * u2[k]),
                    math.sqrt(1 - u1[k]))) for k in range(rays)]
    out = {}
    for o in objs:
        bvh = BVHTree.FromPolygons(world_verts(o), [list(p.vertices) for p in o.data.polygons])
        mw = o.matrix_world
        rot = mw.to_3x3().normalized()
        vals = []
        for v in o.data.vertices:
            p = mw @ v.co
            n = (rot @ v.normal).normalized()
            t = n.orthogonal().normalized()
            b = n.cross(t)
            occ = 0.0
            for h in hemi:
                d = t * h.x + b * h.y + n * h.z
                hit = bvh.ray_cast(p + n * 0.0015, d, dist)
                if hit[0] is not None:
                    occ += (1 - hit[3] / dist) ** 0.5
            vals.append(1 - occ / rays)
        out[o.name] = vals
    return out


def skin_triangles(objs, ao, part_of_tri):
    tris = []
    for o in objs:
        me = o.data
        me.calc_loop_triangles()
        mw = o.matrix_world
        rot = mw.to_3x3().normalized()
        uvl = me.uv_layers["UVMap"]
        pos = [mw @ v.co for v in me.vertices]
        nrm = [(rot @ v.normal).normalized() for v in me.vertices]
        a = ao[o.name]
        for lt in me.loop_triangles:
            vi = lt.vertices
            tris.append((part_of_tri(o, lt),
                         [tuple(uvl.data[l].uv) for l in lt.loops],
                         [tuple(pos[i]) for i in vi], [tuple(nrm[i]) for i in vi],
                         [a[i] for i in vi]))
    return tris


def save_png(rgba, path, name):
    h, w = rgba.shape[:2]
    if rgba.shape[2] == 3:
        rgba = np.concatenate([rgba, np.ones((h, w, 1), np.float32)], 2)
    img = bpy.data.images.get(name) or bpy.data.images.new(name, w, h, alpha=True)
    img.scale(w, h)
    img.pixels.foreach_set(rgba.astype(np.float32).ravel())
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.filepath_raw = path
    img.file_format = "PNG"
    img.save()
    return img


def textured_material(mat, img, tint=None, alpha=False):
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = img
    bsdf.inputs["Roughness"].default_value = 0.6
    col = tex.outputs["Color"]
    if tint:
        mixn = nt.nodes.new("ShaderNodeMix")
        mixn.data_type = "RGBA"
        mixn.blend_type = "MULTIPLY"
        mixn.inputs["Factor"].default_value = 1.0
        nt.links.new(col, mixn.inputs[6])
        mixn.inputs[7].default_value = tint
        col = mixn.outputs[2]
    nt.links.new(col, bsdf.inputs["Base Color"])
    if alpha:
        nt.links.new(tex.outputs["Alpha"], bsdf.inputs["Alpha"])
    nt.links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    return mat


# ---------------------------------------------------------------- hair

def build_hair(arm, hair_mat):
    made = []
    for style in hair.STYLES:
        name = f"Hair_{style}"
        old = bpy.data.objects.get(name)
        if old:
            bpy.data.objects.remove(old)
        verts, faces, uvs = hair.build(style)
        # Face the shells away from the head (they are open, so orient by hand).
        centre = Vector((0, body.HEAD_AXIS_Y, 1.84))
        fixed_f, fixed_u = [], []
        for f, fu in zip(faces, uvs):
            a, b, c = (verts[i] for i in f[:3])
            n = (b - a).cross(c - a)
            mid = sum((verts[i] for i in f), Vector()) / len(f)
            ref = Vector((mid.x, mid.y - centre.y, max(mid.z - centre.z, 0) if mid.z > 1.75 else 0))
            if n.dot(ref) < 0:
                f, fu = tuple(reversed(f)), list(reversed(fu))
            fixed_f.append(f)
            fixed_u.append(fu)
        me = bpy.data.meshes.new(name + "_mesh")
        o = bpy.data.objects.new(name, me)
        arm.users_collection[0].objects.link(o)
        o.parent = arm
        o.data.materials.append(hair_mat)
        replace_mesh(o, arm, verts, fixed_f, fixed_u, recalc=False)
        mod = o.modifiers.new("Armature", "ARMATURE")
        mod.object = arm
        vg = o.vertex_groups.new(name="Head")
        vg.add(list(range(len(o.data.vertices))), 1.0, "REPLACE")
        made.append((name, len(o.data.polygons)))
    return made


# ---------------------------------------------------------------- check

def seam_report(arm, label, meshes):
    """For vertex pairs on different meshes within 1 cm at rest, the worst
    growth of their distance over Walk and Swing."""
    dg = bpy.context.evaluated_depsgraph_get()

    def posed():
        out = {}
        for o in meshes:
            ev = o.evaluated_get(dg)
            m = ev.to_mesh()
            out[o.name] = [ev.matrix_world @ v.co for v in m.vertices]
            ev.to_mesh_clear()
        return out

    arm.animation_data_create()
    arm.animation_data.action = None
    for pb in arm.pose.bones:
        pb.matrix_basis = Matrix.Identity(4)
    bpy.context.scene.frame_set(1)
    rest = posed()
    pairs = []
    for i, a in enumerate(meshes):
        for b in meshes[i + 1:]:
            kd = kdtree.KDTree(len(rest[b.name]))
            for k, p in enumerate(rest[b.name]):
                kd.insert(p, k)
            kd.balance()
            for ia, pa in enumerate(rest[a.name]):
                for (_, ib, d) in kd.find_range(pa, 0.01):
                    pairs.append((a.name, ia, b.name, ib, d))
    worst = {}
    for act in ("Walk", "Swing"):
        action = bpy.data.actions[act]
        arm.animation_data.action = action
        f0, f1 = map(int, action.frame_range)
        for f in range(f0, f1 + 1, 2):
            bpy.context.scene.frame_set(f)
            cur = posed()
            for an, ia, bn, ib, d0 in pairs:
                gap = (cur[an][ia] - cur[bn][ib]).length - d0
                if gap > worst.get((an, bn), (0,))[0]:
                    worst[(an, bn)] = (round(gap, 4), act, f)
    arm.animation_data.action = None
    for pb in arm.pose.bones:
        pb.matrix_basis = Matrix.Identity(4)
    bpy.context.scene.frame_set(1)
    print(f"SEAMS {label}: {len(pairs)} pairs within 1 cm")
    for k, v in sorted(worst.items(), key=lambda kv: -kv[1][0]):
        print(f"SEAMS {label}   {k[0]} / {k[1]}: worst opening {v[0] * 100:.1f} cm ({v[1]} f{v[2]})")


# ---------------------------------------------------------------- main

def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    check = "--check" in argv
    if os.path.realpath(OUT) == os.path.realpath(SRC):
        raise SystemExit("refusing to overwrite the source")
    shutil.copyfile(SRC, OUT)
    bpy.ops.wm.open_mainfile(filepath=OUT)
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    arm = bpy.data.objects["Armature"]
    bones = {b.name for b in arm.data.bones}
    bake_object_transforms(arm)

    # Arms and legs, rebuilt along the same bones (left built, right mirrored).
    limb_tags = {}
    for name, side, build, rule in ((ARM_L, "l", limbs.build_arm, arm_weights),
                                    (ARM_R, "r", limbs.build_arm, arm_weights),
                                    (LEG_L, "l", limbs.build_leg, leg_weights),
                                    (LEG_R, "r", limbs.build_leg, leg_weights)):
        part = build()
        if side == "r":
            part = limbs.mirror(part)
        v, f, u, t = part
        o = bpy.data.objects[name]
        replace_mesh(o, arm, v, f, u)
        limb_tags[name] = [f"{tag}_{side}" for tag in t]
        for vert in o.data.vertices:
            set_weights(o, vert.index, rule(o.matrix_world @ vert.co), bones)

    # Torso and head, rebuilt.
    to = bpy.data.objects[TORSO]
    replace_mesh(to, arm, *build_torso(arm))
    for v in to.data.vertices:
        set_weights(to, v.index, torso_weights(to.matrix_world @ v.co), bones)
    ho = bpy.data.objects[HEAD]
    hv, hf, hu, ear_faces = build_head()
    replace_mesh(ho, arm, hv, hf, hu)
    for v in ho.data.vertices:
        set_weights(ho, v.index, head_weights(ho.matrix_world @ v.co), bones)

    # UV atlas.
    fit_region(to.data, lambda i: paint.TORSO, lambda r: 0)

    def head_region(i):
        if i in ear_faces:
            c = ho.data.polygons[i].center
            return "ear_l" if c.x > 0 else "ear_r"
        return paint.HEAD
    fit_region(ho.data, head_region, lambda r: 0 if r == paint.HEAD else None)
    for name in (ARM_L, ARM_R, LEG_L, LEG_R):
        tags = limb_tags[name]
        fit_region(bpy.data.objects[name].data, lambda i, tags=tags: tags[i], lambda r: None)

    # Texture.
    objs = [bpy.data.objects[n] for n in (TORSO, HEAD, ARM_L, ARM_R, LEG_L, LEG_R)]
    for o in objs:
        o.data.update()
    ao = vertex_ao(objs)

    def part_of_tri(o, lt):
        if o.name == HEAD and lt.polygon_index in ear_faces:
            return paint.EAR
        return PART_OF[o.name]
    R = paint.raster(ATLAS, skin_triangles(objs, ao, part_of_tri))
    rgb = paint.skin(R, body.EYE_X, body.EYE_Z, body.HEAD_AXIS_Y)
    skin_img = save_png(rgb, SKIN_PNG, "new_human_male_skin")
    skin_mat = bpy.data.materials["Skin"]
    textured_material(skin_mat, skin_img)
    for o in objs:
        o.data.materials.clear()
        o.data.materials.append(skin_mat)

    hair_img = save_png(paint.hair(256), HAIR_PNG, "new_human_male_hair")
    hair_mat = bpy.data.materials.get("Hair") or bpy.data.materials.new("Hair")
    textured_material(hair_mat, hair_img, tint=PREVIEW_HAIR_COLOR, alpha=True)
    made = build_hair(arm, hair_mat)

    for o in objs:
        print(f"PART {o.name}: {len(o.data.vertices)} verts, "
              f"{sum(len(p.vertices) - 2 for p in o.data.polygons)} tris")
    for name, n in made:
        print(f"HAIR {name}: {n} faces")
    if check:
        seam_report(arm, "after", objs)
    bpy.ops.wm.save_as_mainfile(filepath=OUT, compress=True)
    print("SAVED", OUT)


main()
