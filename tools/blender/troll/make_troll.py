"""TrollFromHuman: a PS2-style troll body built from the HumanMale body.

Re-runnable. It never touches HumanMale.blend: it copies it to
TrollFromHuman.blend, reshapes the copy and exports the glb.

    blender -b --python tools/blender/troll/make_troll.py -- \
        [--glb  res-or-abs path]   (default assets/monsters/troll/TrollFromHuman.glb)
        [--preview DIR]            (contact sheets: rest, Idle, Walk, Swing)
        [--no-export]

What it does to the copy:
- The six body meshes (Base.001 torso, .005/.008 arms, .006/.007 legs,
  .009 head) are reshaped vertex by vertex in world space by one
  position-based function (`shape`), so the seams between parts stay closed.
  A burly wildman on human proportions: broader, deeper torso, heavy traps,
  a slight stoop and a bit of a gut, thick limbs, arms a little long, hands
  1.25x (and thicker), slightly bigger feet, a near-human head a touch
  forward with a heavier jaw.
- A shaggy brown beast: low-poly tufts (3-sided wedges) grow from the
  faces of the back/hump, shoulders, flanks, upper arms, forearms, thighs
  and shins, swept the way the hair lies, each weighted like the face it
  grows from; a jagged hair skirt round the hips; a spiky crest and cheek
  tufts on the head; dark claws on fingers and toes.
- Head geometry (all on Head): nose, brow ridge, eyes, lower tusks, short
  swept-back ears. Nothing is weighted to a group that isn't a bone, so the
  glb gets no neutral_bone.
- Bone NAMES, hierarchy, orientations and rolls are the human's. Rest-pose
  changes are lengths only, along each bone's own direction: Forearm and
  Hand get longer with the mesh (ARM_KNOTS / HAND_SCALE), and LEG_DROP (now
  0) can lower the hips and shorten Leg/Shin. All the actions are
  rotation-only, so they play unchanged.
- Materials: `Skin` (the main red-brown fur; the human's leather texture,
  tinted, so SkinTint works), `FurDark` (shading bands, paws, tuft tips),
  `FurLight` (face, chest/belly, palms), `Claw`, `Tusk`, `Eye` (slightly
  emissive).
"""
import bpy
import bmesh
import math
import os
import shutil
import sys
from mathutils import Vector, geometry

BLEND_DIR = os.path.expanduser("~/Downloads/blender-5.2.0-linux-x64/blend")
SRC = os.path.join(BLEND_DIR, "HumanMale.blend")
OUT_BLEND = os.path.join(BLEND_DIR, "TrollFromHuman.blend")
REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
OUT_GLB = os.path.join(REPO, "assets", "monsters", "troll", "TrollFromHuman.glb")
FUR_PNG = os.path.join(REPO, "assets", "monsters", "troll", "textures", "troll_fur.png")
FUR_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "make_fur_texture.py")
FUR_MATS = ("Skin", "FurDark", "FurLight")
TILE = 0.30   # metres of body per repeat of the fur texture

# World metres (Armature scale 0.325). How far the hips come down.
LEG_DROP = 0.0   # 0 = the human's hip/leg rest (was 0.22 for stumpy legs)
HIP_Z = 1.008     # Core / Hip.* heads in the human rest pose
KNEE_Z = 0.485
ANKLE_Z = 0.031

COLORS = {
    # Linear values (glTF baseColorFactor). The three fur materials multiply
    # troll_fur.png (painted light warm brown) by these tints.
    "Skin":     (0.45, 0.25, 0.18),    # the main fur, warm red-brown
    "FurDark":  (0.13, 0.065, 0.045),  # back band, pelvis, paws, scalp
    "FurLight": (0.80, 0.62, 0.50),    # face, chest/belly, palms
    "Claw":     (0.10, 0.07, 0.05),
    "Tusk":     (0.93, 0.83, 0.45),   # yellowed
    "Eye":      (1.00, 0.80, 0.10),
}

TORSO, ARM_L, LEG_L, LEG_R, ARM_R, HEAD = ("Base.001", "Base.005", "Base.006",
                                           "Base.007", "Base.008", "Base.009")


# ------------------------------------------------------------------ helpers

def clamp(x, a=0.0, b=1.0):
    return max(a, min(b, x))


def smooth(a, b, x):
    t = clamp((x - a) / (b - a)) if b != a else (1.0 if x >= a else 0.0)
    return t * t * (3 - 2 * t)


def lerp(a, b, t):
    return a + (b - a) * t


def pw(x, knots):
    """Piecewise linear through (x, y) knots, clamped flat at the ends."""
    if x <= knots[0][0]:
        return knots[0][1]
    for (x0, y0), (x1, y1) in zip(knots, knots[1:]):
        if x <= x1:
            return lerp(y0, y1, (x - x0) / (x1 - x0))
    return knots[-1][1]


def pw_extrap(x, knots):
    """Piecewise linear, extrapolating the last segment."""
    if x > knots[-1][0]:
        (x0, y0), (x1, y1) = knots[-2], knots[-1]
        return y1 + (x - x1) * (y1 - y0) / (x1 - x0)
    return pw(x, knots)


# ------------------------------------------------------------------ the shape
# All in the human's world space (metres, Z up, the body faces -Y).

# Distance from the body's centre line along a T-pose arm, human -> troll.
# Knots: torso side, upper arm ring, elbow ring, forearm ring, wrist BONE,
# hand start, finger tips. The hand is 1.25x; the forearm ~1.1x.
ARM_KNOTS = [(0.0, 0.0), (0.24, 0.29), (0.385, 0.42), (0.546, 0.56),
             (0.696, 0.73), (0.782, 0.82), (0.817, 0.855), (1.08, 0.855 + 0.263 * 1.25)]
HAND_SCALE = 1.25


def arm_x(ax):
    return pw_extrap(ax, ARM_KNOTS)


def head_xform(p):
    """The head as a rigid-ish block: wide jaw, flat skull, heavy brow, then
    smaller and pushed forward + down (the hunch)."""
    x, y, z = p
    front = clamp((-y - 0.04) / 0.08)
    jaw = 1.0 - smooth(1.73, 1.80, z)
    x *= 1.0 + 0.18 * jaw
    y -= 0.01 * jaw * front
    y -= 0.022 * front * smooth(1.80, 1.83, z) * (1 - smooth(1.86, 1.89, z))  # brow
    z -= 0.015 * smooth(1.86, 1.96, z)                                      # flat skull
    z += 0.03 * (1 - smooth(0.0, 0.045, abs(x))) * smooth(1.88, 1.93, z)   # a ridge of hair
    # Smaller head, about the neck.
    piv = Vector((0.0, -0.02, 1.70))
    q = Vector((x, y, z)) - piv
    q.x *= 1.0
    q.y *= 0.98
    q.z *= 0.96
    q += piv
    q += Vector((0.0, -0.045, -0.005))  # a little forward: a slight stoop
    return q


def body_xform(p):
    x, y, z = p
    ax = abs(x)
    s = 1.0 if x >= 0 else -1.0

    arm = smooth(0.215, 0.26, ax) * smooth(1.45, 1.50, z)   # T-pose arm, past the shoulder
    leg = 1.0 - smooth(0.62, 0.95, z)                       # thigh/shin/foot

    # ---- torso: wider, deeper, hump, traps, belly
    tx = ax * 1.22
    bump = math.exp(-((z - 1.09) / 0.16) ** 2)
    front = clamp((-y - 0.02) / 0.10)
    tx *= 1.0 + 0.04 * bump
    ty = -0.01 + (y + 0.01) * 1.20
    ty -= 0.06 * bump * front                                 # a bit of a gut
    back = clamp((y - 0.03) / 0.08)
    ty += 0.04 * back * smooth(1.36, 1.60, z) * (1 - ax / 0.32)  # broad upper back
    tz = z + 0.015 * back * smooth(1.50, 1.65, z)
    trap = smooth(1.58, 1.64, z) * smooth(0.03, 0.07, ax) * (1 - smooth(0.15, 0.22, ax))
    tz += 0.04 * trap                                         # heavy traps
    torso = Vector((s * tx, ty, tz))

    # ---- arms: elbow stays on its bone, longer forearm, big hand, thick
    gx = arm_x(ax)
    th = pw(ax, [(0.22, 1.0), (0.26, 1.20), (0.385, 1.45), (0.546, 1.30),
                 (0.62, 1.40), (0.696, 1.40), (0.80, 1.30), (1.1, 1.25)])
    yc, zc = 0.02, 1.585
    thz = th * pw(ax, [(0.78, 1.0), (0.86, 1.35), (1.2, 1.35)])   # thicker (not flat) hands
    arm_p = Vector((s * gx, yc + (y - yc) * th, zc + (z - zc) * thz))

    # ---- legs: thick around the leg's own axis, big feet
    lc = 0.115
    lx = 0.135 + (ax - lc) * pw(z, [(0.0, 1.4), (0.09, 1.35), (0.35, 1.3), (0.6, 1.45)])
    ly = 0.02 + (y - 0.02) * pw(z, [(0.0, 1.25), (0.09, 1.25), (0.35, 1.25), (0.6, 1.35)])
    lz = z
    if z < 0.09:                       # the foot: longer toes, taller
        if y < -0.02:
            ly = -0.02 + (y + 0.02) * 1.3
        lz = z * 1.2
    leg_p = Vector((s * max(lx, 0.0) if ax > 1e-5 else 0.0, ly, lz))

    out = torso.lerp(leg_p, leg)
    out = out.lerp(arm_p, arm)
    # The hunch: the upper body leans forward.
    out.y -= 0.025 * smooth(1.25, 1.65, z)
    return out


def shape(p, is_head):
    if is_head:
        return head_xform(p)
    out = body_xform(p)
    # The neck blends into the head's move.
    hm = smooth(1.665, 1.745, p.z) * (1 - smooth(0.10, 0.14, abs(p.x)))
    if hm > 0:
        out = out.lerp(head_xform(p), hm)
    return out


def drop(p):
    """Rest-pose remap: hips down LEG_DROP, the legs shortened, feet stay."""
    z = p.z
    new_hip = HIP_Z - LEG_DROP
    k = (new_hip - ANKLE_Z) / (HIP_Z - ANKLE_Z)
    new_knee = ANKLE_Z + (KNEE_Z - ANKLE_Z) * k
    if z <= ANKLE_Z:
        nz = z
    elif z <= HIP_Z:
        nz = pw(z, [(ANKLE_Z, ANKLE_Z), (KNEE_Z, new_knee), (HIP_Z, new_hip)])
    else:
        nz = z - LEG_DROP
    return Vector((p.x, p.y, nz))


# ------------------------------------------------------------------ geometry

def part(bm, obj, verts, faces, mat, groups):
    """Adds a little mesh to `bm` (obj's), verts in final world space.
    groups: {bone: weight} for every vert."""
    inv = obj.matrix_world.inverted()
    dl = bm.verts.layers.deform.verify()
    vs = []
    for w in verts:
        v = bm.verts.new(inv @ Vector(w))
        for g, wt in groups.items():
            v[dl][obj.vertex_groups[g].index] = wt
        vs.append(v)
    mi = obj.data.materials.find(mat)
    for f in faces:
        face = bm.faces.new([vs[i] for i in f])
        face.material_index = mi
        face.smooth = False
        planar_uv(bm, face, obj)
    return vs


def planar_uv(bm, face, obj):
    """New faces get a front projection of the (tiling) skin texture."""
    uv = bm.loops.layers.uv.active
    if uv is None:
        return
    for loop in face.loops:
        w = obj.matrix_world @ loop.vert.co
        loop[uv].uv = (w.x * 2.0 + 0.5, w.z * 2.0)


def fur_image():
    if not os.path.exists(FUR_PNG):
        import subprocess
        subprocess.run(["python3", "-I", FUR_SCRIPT, FUR_PNG], check=True)
    img = bpy.data.images.get("troll_fur") or bpy.data.images.load(FUR_PNG)
    img.name = "troll_fur"
    return img


def fur_mat(mat, c):
    """troll_fur.png x tint (a Multiply mix: glTF exports it as the texture
    plus baseColorFactor). Skin is the human's material, re-pointed from its
    leather to the fur and made opaque (its alpha link is dropped)."""
    nt = mat.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    tex = next((n for n in nt.nodes if n.type == "TEX_IMAGE"), None)
    if tex is None:
        tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = fur_image()
    tex.interpolation = "Closest"
    for l in list(nt.links):
        if l.to_node == bsdf and l.to_socket.name == "Alpha":
            nt.links.remove(l)
    bsdf.inputs["Alpha"].default_value = 1.0
    mix = nt.nodes.get("TrollTint")
    if mix is None:
        mix = nt.nodes.new("ShaderNodeMix")
        mix.name = "TrollTint"
        mix.data_type = "RGBA"
        mix.blend_type = "MULTIPLY"
        mix.inputs["Factor"].default_value = 1.0
    nt.links.new(tex.outputs["Color"], mix.inputs[6])
    nt.links.new(mix.outputs[2], bsdf.inputs["Base Color"])
    mix.inputs[7].default_value = (*c, 1.0)
    bsdf.inputs["Roughness"].default_value = 0.9
    bsdf.inputs["Specular IOR Level"].default_value = 0.2


def ensure_mat(obj, name):
    mat = bpy.data.materials.get(name)
    c = COLORS[name]
    if mat is None:
        mat = bpy.data.materials.new(name)
        mat.use_nodes = True
        mat.use_backface_culling = True
    if name in FUR_MATS:
        fur_mat(mat, c)
    else:
        bsdf = mat.node_tree.nodes["Principled BSDF"]
        bsdf.inputs["Base Color"].default_value = (*c, 1.0)
        bsdf.inputs["Roughness"].default_value = 0.9
        bsdf.inputs["Specular IOR Level"].default_value = 0.2
        if name == "Eye":
            bsdf.inputs["Emission Color"].default_value = (*c, 1.0)
            bsdf.inputs["Emission Strength"].default_value = 0.6
    mat.diffuse_color = (*c, 1.0)
    if obj.data.materials.find(name) < 0:
        obj.data.materials.append(mat)
    return mat


def mirror_pts(pts):
    return [(-x, y, z) for (x, y, z) in pts]


def flip(faces):
    return [tuple(reversed(f)) for f in faces]


def head_features(obj, bm):
    """Built in the human's head space, then sent through head_xform + drop,
    so they sit on the reshaped head."""
    H = {"Head": 1.0}

    def fin(pts):
        return [drop(head_xform(Vector(p))) for p in pts]

    # Nose: big and bulbous, hooked down.
    nose = [(-0.035, -0.128, 1.815), (0.035, -0.128, 1.815), (0.04, -0.13, 1.745), (-0.04, -0.13, 1.745),
            (0.0, -0.178, 1.812), (0.03, -0.215, 1.758), (-0.03, -0.215, 1.758), (0.0, -0.185, 1.735)]
    nc = Vector((0.0, -0.13, 1.78))
    nose = [(q[0] * 1.15, nc.y + (q[1] - nc.y) * 0.8, nc.z + (q[2] - nc.z) * 0.95 - 0.015) for q in nose]  # broad
    part(bm, obj, fin(nose), [(0, 1, 4), (1, 2, 5, 4), (0, 4, 6, 3), (4, 5, 6), (2, 3, 7),
                              (2, 7, 5), (3, 6, 7), (5, 7, 6)], "Skin", H)
    # Brow ridge: a heavy V across the forehead.
    # 0,1 right outer (top, bottom); 2,3 left outer; 4,5 centre front (top, low);
    # 6 centre back top; 7-10 the in-betweens.
    bv = [(-0.095, -0.10, 1.865), (-0.095, -0.118, 1.83), (0.095, -0.10, 1.865), (0.095, -0.118, 1.83),
          (0.0, -0.162, 1.845), (0.0, -0.165, 1.812), (0.0, -0.13, 1.87),
          (-0.05, -0.15, 1.858), (-0.05, -0.155, 1.822), (0.05, -0.15, 1.858), (0.05, -0.155, 1.822)]
    part(bm, obj, fin(bv), [(0, 7, 8, 1), (7, 4, 5, 8), (4, 9, 10, 5), (9, 2, 3, 10),
                            (0, 6, 7), (7, 6, 4), (4, 6, 9), (9, 6, 2)], "Skin", H)
    # Eyes, under the brow.
    for xs in (-1, 1):
        e = [(xs * 0.022, -0.142, 1.812), (xs * 0.060, -0.132, 1.814),
             (xs * 0.058, -0.134, 1.798), (xs * 0.024, -0.144, 1.797)]
        # Mirroring flips the winding: each side gets its own, so both face out.
        f = [(0, 1, 2, 3)] if xs < 0 else [(3, 2, 1, 0)]
        part(bm, obj, fin(e), f, "Eye", H)
    # Lower tusks: from the jaw, up past the lip, curving out.
    for xs in (-1, 1):
        r = 0.011
        b = [(xs * 0.045 - r, -0.128, 1.712), (xs * 0.045 + r, -0.128, 1.712), (xs * 0.045, -0.112, 1.712)]
        m = [(xs * 0.052 - r * 0.7, -0.148, 1.752), (xs * 0.052 + r * 0.7, -0.148, 1.752), (xs * 0.054, -0.136, 1.752)]
        t = [(xs * 0.066, -0.150, 1.788)]
        pts = b + m + t
        tb = Vector((xs * 0.045, -0.125, 1.712))
        pts = [tuple(tb + (Vector(q) - tb) * 0.55) for q in pts]   # small: a wildman's, not an orc's
        faces = [(0, 1, 4, 3), (1, 2, 5, 4), (2, 0, 3, 5), (3, 4, 6), (4, 5, 6), (5, 3, 6), (2, 1, 0)]
        part(bm, obj, fin(pts), faces if xs > 0 else flip(faces), "Tusk", H)
    # Ears: human-sized.
    for xs in (-1, 1):
        root = [(xs * 0.095, 0.025, 1.845), (xs * 0.098, -0.045, 1.835), (xs * 0.096, -0.005, 1.765)]
        mid = [(xs * 0.12, 0.035, 1.835), (xs * 0.125, -0.01, 1.82), (xs * 0.118, 0.02, 1.775)]
        tip = [(xs * 0.13, 0.06, 1.85)]   # human-sized, a slight point at the top
        pts = root + mid + tip
        faces = [(0, 3, 4, 1), (1, 4, 5, 2), (2, 5, 3, 0), (3, 6, 4), (4, 6, 5), (5, 6, 3)]
        part(bm, obj, fin(pts), faces if xs > 0 else flip(faces), "Skin", H)


def spike(bm, obj, c, n, d, length, r, mat, weights):
    """A 3-sided wedge rooted at c (on a surface of normal n), its tip along
    d (the claws). weights: {group index: weight}."""
    dl = bm.verts.layers.deform.verify()
    n = n.normalized()
    d = d.normalized()
    side = n.cross(d)
    if side.length < 1e-4:
        side = n.orthogonal()
    side.normalize()
    back = d - n * d.dot(n)
    back = (-back.normalized()) if back.length > 1e-4 else side.cross(n)
    root = c - n * 0.012
    pts = [root + side * r, root - side * r, root + back * r * 0.8 + n * r * 0.3, c + d * length]
    inv = obj.matrix_world.inverted()
    vs = []
    for w in pts:
        v = bm.verts.new(inv @ w)
        for g, wt in weights.items():
            v[dl][g] = wt
        vs.append(v)
    m = sum(pts, Vector()) / 4
    mi = obj.data.materials.find(mat)
    for a, b in ((0, 1), (1, 2), (2, 0)):
        tri = [a, b, 3]
        fn = (pts[b] - pts[a]).cross(pts[3] - pts[a])
        if fn.dot((pts[a] + pts[b] + pts[3]) / 3 - m) < 0:
            tri = [b, a, 3]
        f = bm.faces.new([vs[i] for i in tri])
        f.material_index = mi
        f.smooth = False
        planar_uv(bm, f, obj)


def faces_info(obj, bm, orig):
    """(face, human-space centre, final centre, final normal) of the faces
    there are now, before anything is added."""
    mw = obj.matrix_world
    out = []
    for f in list(bm.faces):
        hc = sum((orig[v.index] for v in f.verts), Vector()) / len(f.verts)
        wv = [mw @ v.co for v in f.verts]
        c = sum(wv, Vector()) / len(wv)
        nrm = geometry.normal(wv)
        out.append((f, hc, c, nrm))
    return out


def fur(obj, bm, orig):
    """Paint the fur bands: which faces get FurLight / FurDark (by region, in
    the human's T-pose space). The fur itself is the texture."""
    mat = lambda name: obj.data.materials.find(name)
    name = obj.name
    for f, hc, c, n in faces_info(obj, bm, orig):
        ax = abs(hc.x)
        if name == TORSO:
            if n.y < -0.35 and ax < 0.13 and 0.95 < hc.z < 1.50:
                f.material_index = mat("FurLight")             # chest + belly
            elif hc.z < 0.99 or (hc.y > 0.06 and 1.2 < hc.z < 1.45):
                f.material_index = mat("FurDark")              # pelvis, back band
        elif name in (ARM_L, ARM_R):
            if ax > 0.80 and n.z < -0.3:
                f.material_index = mat("FurLight")             # palms
            elif ax > 0.80:
                f.material_index = mat("FurDark")              # backs of the hands
        elif name in (LEG_L, LEG_R):
            if hc.z < 0.075:
                f.material_index = mat("FurDark")              # paws
        elif name == HEAD:
            if n.y < -0.45 and hc.z < 1.86:
                f.material_index = mat("FurLight")             # face


def fur_uvs(obj, bm):
    """Strands run DOWN the texture, so v must grow upward along the hair:
    cylinders round the torso/head/legs (v = height) and along the T-pose
    arms (v falls toward the hand, so it hangs down in Idle); faces looking
    straight up/down get a top projection (strands toward the back)."""
    uv = bm.loops.layers.uv.verify()
    mw = obj.matrix_world
    name = obj.name
    fur_idx = {obj.data.materials.find(m) for m in FUR_MATS}
    for f in bm.faces:
        if f.material_index not in fur_idx:
            continue
        wv = [mw @ l.vert.co for l in f.loops]
        n = geometry.normal(wv)
        c = sum(wv, Vector()) / len(wv)
        if name in (ARM_L, ARM_R) and abs(n.x) < 0.8:
            R = 0.07
            uvs = [(math.atan2(w.z - 1.585, -(w.y - 0.02)) * R / TILE, -abs(w.x) / TILE) for w in wv]
        elif name in (ARM_L, ARM_R):    # caps facing along the arm
            uvs = [(w.y / TILE, w.z / TILE) for w in wv]
            R = None
        elif abs(n.z) > 0.75:
            uvs = [(w.x / TILE, -w.y / TILE) for w in wv]
            R = None
        else:
            if name == TORSO:
                cx, cy, R = 0.0, 0.0, 0.22
            elif name == HEAD:
                cx, cy, R = 0.0, -0.05, 0.10
            else:
                cx, cy, R = math.copysign(0.135, c.x), 0.02, 0.09
            uvs = [(math.atan2(w.x - cx, -(w.y - cy)) * R / TILE, w.z / TILE) for w in wv]
        if R:   # keep a face on one side of the cylinder's wrap
            per = 2 * math.pi * R / TILE
            ref = uvs[0][0]
            fixed = []
            for u, v in uvs:
                while u - ref > per / 2:
                    u -= per
                while ref - u > per / 2:
                    u += per
                fixed.append((u, v))
            uvs = fixed
        for l, (u, v) in zip(f.loops, uvs):
            l[uv].uv = (u, v)


def claws(obj, bm, orig, pick, d, length, r):
    """Dark claws on the original verts `pick` selects (human space)."""
    dl = bm.verts.layers.deform.verify()
    bm.verts.ensure_lookup_table()
    mw = obj.matrix_world
    nm = mw.to_3x3().inverted().transposed()
    for v in [bm.verts[i] for i in range(len(orig)) if pick(orig[i])]:
        n = (nm @ v.normal).normalized()
        dd = d(orig[v.index])
        spike(bm, obj, mw @ v.co, n, dd, length, r, "Claw", dict(v[dl].items()))


# ------------------------------------------------------------------ build

ORIG = {}   # object name -> the human's world positions of its vertices


def reshape_meshes():
    for name in (TORSO, ARM_L, LEG_L, LEG_R, ARM_R, HEAD):
        obj = bpy.data.objects[name]
        mw = obj.matrix_world.copy()
        inv = mw.inverted()
        ORIG[name] = [mw @ v.co for v in obj.data.vertices]
        for v in obj.data.vertices:
            p = mw @ v.co
            v.co = inv @ drop(shape(p, name == HEAD))
        obj.data.update()


def reshape_bones(arm):
    """Same names, hierarchy, orientations, rolls; hips down LEG_DROP."""
    bpy.context.view_layer.objects.active = arm
    for o in bpy.context.view_layer.objects:
        o.select_set(o == arm)
    bpy.ops.object.mode_set(mode="EDIT")
    eb = arm.data.edit_bones
    mw = arm.matrix_world
    inv = mw.inverted()
    orig = {b.name: (mw @ b.head, mw @ b.tail, b.roll) for b in eb}
    new_hip = HIP_Z - LEG_DROP
    k = (new_hip - ANKLE_Z) / (HIP_Z - ANKLE_Z)
    target = {}
    for name, (h, t, roll) in orig.items():
        if name.startswith("Foot."):
            target[name] = (h, t)
        elif name.startswith("Leg.") or name.startswith("Shin."):
            continue
        else:
            target[name] = (h - Vector((0, 0, LEG_DROP)), t - Vector((0, 0, LEG_DROP)))
    for sfx in (".L", ".R"):
        lh, lt, _ = orig["Leg" + sfx]
        sh, st, _ = orig["Shin" + sfx]
        hip = lh - Vector((0, 0, LEG_DROP))
        knee = hip + (lt - lh) * k
        ankle = knee + (st - sh) * k
        target["Leg" + sfx] = (hip, knee)
        target["Shin" + sfx] = (knee, ankle)
        print(f"ankle{sfx} moved by {(ankle - st).length:.5f} m")
    # Arms: elbow and wrist follow the mesh's arm_x along the bones' own
    # directions (only lengths change), the hand bone grows with the hand.
    drop_v = Vector((0, 0, LEG_DROP))
    for sfx in (".L", ".R"):
        ah, at, _ = orig["Arm" + sfx]
        fh, ft, _ = orig["Forearm" + sfx]
        hh, ht, _ = orig["Hand" + sfx]
        ex, wx = abs(fh.x), abs(hh.x)
        da = (at - ah).normalized()
        elbow = fh + da * ((arm_x(ex) - ex) / abs(da.x))
        wrist = elbow + (ft - fh) * ((arm_x(wx) - arm_x(ex)) / (wx - ex))
        tip = wrist + (ht - hh) * HAND_SCALE
        target["Arm" + sfx] = (ah - drop_v, elbow - drop_v)
        target["Forearm" + sfx] = (elbow - drop_v, wrist - drop_v)
        target["Hand" + sfx] = (wrist - drop_v, tip - drop_v)
    for name, (h, t) in target.items():
        b = eb[name]
        b.head = inv @ h
        b.tail = inv @ t
    for name, (_, _, roll) in orig.items():
        eb[name].roll = roll
    bpy.ops.object.mode_set(mode="OBJECT")


def build():
    shutil.copyfile(SRC, OUT_BLEND)
    bpy.ops.wm.open_mainfile(filepath=OUT_BLEND)
    arm = next(o for o in bpy.data.objects if o.type == "ARMATURE")
    if arm.animation_data:
        arm.animation_data.action = None
    for pb in arm.pose.bones:
        pb.matrix_basis.identity()
    bpy.context.view_layer.update()

    reshape_meshes()
    reshape_bones(arm)

    head = bpy.data.objects[HEAD]
    for name in (TORSO, ARM_L, LEG_L, LEG_R, ARM_R, HEAD):
        obj = bpy.data.objects[name]
        for m in ("Skin", "FurDark", "FurLight") + (("Claw",) if name in (ARM_L, ARM_R, LEG_L, LEG_R) else ()):
            ensure_mat(obj, m)
    for m in ("Tusk", "Eye"):
        ensure_mat(head, m)

    for name in (TORSO, ARM_L, LEG_L, LEG_R, ARM_R, HEAD):
        obj = bpy.data.objects[name]
        bm = bmesh.new(); bm.from_mesh(obj.data); bm.normal_update()
        orig = ORIG[name]
        fur(obj, bm, orig)
        if name in (ARM_L, ARM_R):      # finger tips + thumb
            claws(obj, bm, orig, lambda p: abs(p.x) > 1.04 and p.z < 1.572 or (abs(p.x) > 0.91 and p.z < 1.52),
                  lambda p: Vector((math.copysign(1.0, p.x), 0, -0.7)), 0.07, 0.016)
        if name in (LEG_L, LEG_R):      # toes
            claws(obj, bm, orig, lambda p: p.y < -0.15 and p.z < 0.01,
                  lambda p: Vector((0, -1, -0.4)), 0.06, 0.018)
        if name == HEAD:
            head_features(obj, bm)
        fur_uvs(obj, bm)
        bm.to_mesh(obj.data); bm.free()

    for o in bpy.data.objects:
        if o.type == "MESH":
            o.data.update()
            o.data.validate()
    # Restore the human's default action so the .blend opens the same way.
    if arm.animation_data and "T" in bpy.data.actions:
        arm.animation_data.action = bpy.data.actions["T"]
    bpy.ops.wm.save_as_mainfile(filepath=OUT_BLEND, compress=True)
    print("saved", OUT_BLEND)
    return arm


def check(arm):
    bones = {b.name for b in arm.data.bones}
    tris = 0
    for o in bpy.data.objects:
        if o.type != "MESH":
            continue
        tris += sum(len(p.vertices) - 2 for p in o.data.polygons)
        extra = {g.name for g in o.vertex_groups} - bones
        unweighted = [v.index for v in o.data.vertices
                      if not any(g.weight > 0 and o.vertex_groups[g.group].name in bones for g in v.groups)]
        print(f"CHECK {o.name}: verts={len(o.data.vertices)} extra_groups={sorted(extra)} unweighted={unweighted[:10]}")
        assert not extra and not unweighted, o.name
    print("CHECK tris", tris)


def export(path):
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    for o in bpy.context.view_layer.objects:
        if o.type in ("MESH", "ARMATURE"):
            o.hide_set(False)   # the human .blend keeps its Armature hidden
        o.select_set(o.type in ("MESH", "ARMATURE"))
    bpy.ops.export_scene.gltf(
        filepath=path, export_format="GLB", use_selection=True, export_apply=True,
        export_yup=True, export_texcoords=True, export_normals=True, export_tangents=False,
        export_materials="EXPORT", export_image_format="AUTO", export_cameras=False,
        export_lights=False, export_animations=True, export_skins=True, export_extras=False)
    print("exported", path)


def setup_lit_render(scene):
    """EEVEE, flat-ish light: textures and tints show as in a material view."""
    if scene.get("troll_lit"):
        return
    scene["troll_lit"] = True
    scene.render.engine = "BLENDER_EEVEE"
    w = scene.world or bpy.data.worlds.new("World")
    scene.world = w
    w.use_nodes = True
    bg = w.node_tree.nodes.get("Background")
    bg.inputs["Color"].default_value = (0.25, 0.25, 0.27, 1)
    bg.inputs["Strength"].default_value = 1.6
    sun = bpy.data.lights.new("pv_sun", "SUN")
    sun.energy = 2.5
    so = bpy.data.objects.new("pv_sun", sun)
    so.rotation_euler = (math.radians(50), 0, math.radians(-30))
    scene.collection.objects.link(so)
    scene.view_settings.view_transform = "Standard"


def render(out, arm, action=None, frame=1, center=(0, 0, 1.0), ortho=2.75):
    scene = bpy.context.scene
    if arm.animation_data is None:
        arm.animation_data_create()
    if action:
        arm.animation_data.action = bpy.data.actions[action]
        if getattr(arm.animation_data.action, "slots", None):
            arm.animation_data.action_slot = arm.animation_data.action.slots[0]
        scene.frame_set(frame)
    else:
        arm.animation_data.action = None
        for pb in arm.pose.bones:
            pb.matrix_basis.identity()
    bpy.context.view_layer.update()
    setup_lit_render(scene)
    scene.render.resolution_x, scene.render.resolution_y = 320, 400
    scene.render.film_transparent = False
    scene.world = scene.world or bpy.data.worlds.new("World")
    cd = bpy.data.cameras.new("pv")
    cd.type = "ORTHO"
    cd.ortho_scale = ortho
    cam = bpy.data.objects.new("pv", cd)
    scene.collection.objects.link(cam)
    scene.camera = cam
    center = Vector(center)
    frames = []
    for i, (yaw, pitch) in enumerate([(-90, 5), (0, 5), (-45, 15), (-130, 20)]):
        y, p = math.radians(yaw), math.radians(pitch)
        d = Vector((math.cos(y) * math.cos(p), math.sin(y) * math.cos(p), math.sin(p)))
        cam.location = center + d * 5
        cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
        f = f"{out}.v{i}.png"
        scene.render.filepath = f
        bpy.ops.render.render(write_still=True)
        frames.append(f)
    w, h, n = 320, 400, len(frames)
    sheet = bpy.data.images.new("sheet", w * n, h, alpha=False)
    px = [0.0] * (w * n * h * 4)
    for i, f in enumerate(frames):
        im = bpy.data.images.load(f)
        src = list(im.pixels)
        for yy in range(h):
            off = (yy * w * n + i * w) * 4
            px[off:off + w * 4] = src[yy * w * 4:(yy + 1) * w * 4]
        bpy.data.images.remove(im)
        os.remove(f)
    sheet.pixels = px
    sheet.filepath_raw = out
    sheet.file_format = "PNG"
    sheet.save()
    bpy.data.images.remove(sheet)
    bpy.data.objects.remove(cam)
    bpy.data.cameras.remove(cd)
    print("preview", out)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    glb, preview, do_export = OUT_GLB, None, True
    i = 0
    while i < len(argv):
        if argv[i] == "--glb":
            glb = argv[i + 1]; i += 1
        elif argv[i] == "--preview":
            preview = argv[i + 1]; i += 1
        elif argv[i] == "--no-export":
            do_export = False
        i += 1
    if glb.startswith("res://"):
        glb = os.path.join(REPO, glb[len("res://"):])
    arm = build()
    check(arm)
    if do_export:
        export(glb)
    if preview:
        os.makedirs(preview, exist_ok=True)
        for tag, act, fr in (("rest", None, 1), ("idle", "Idle", 1), ("walk", "Walk", 9), ("swing", "Swing", 18)):
            render(os.path.join(preview, f"TrollFromHuman_{tag}.png"), arm, act, fr)
        head_z = (arm.matrix_world @ arm.data.bones["Head"].head_local).z
        render(os.path.join(preview, "TrollFromHuman_face.png"), arm, None, 1,
               center=(0, -0.1, head_z + 0.08), ortho=0.7)


main()
