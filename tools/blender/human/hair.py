"""Hair styles for new_human_male, all skinned 100% to the Head bone.

Shells follow the skull (body.skull_radius) from the crown down to a hairline,
thick on top and thin at the edge. Their bottom row is alpha-cut into strand
tips by the hair texture (v = 0 at the edge, 1 at the crown). The ponytail and
the mohawk add their own pieces. Each style returns
(verts, faces, uvs-per-face-corner).
"""
import math
from mathutils import Vector

from body import HEAD_AXIS_Y, HEAD_TOP, HEAD_X_SCALE, skull_radius, smooth, clamp, g, interp

STYLES = ("buzz", "crop", "swept", "long", "ponytail", "mohawk")   # + "bald": none

SHELL_ANGLES = [a for a in range(-180, 180, 10)]   # 36 around
U_REPEAT = 3.0


def hairline(theta, kind):
    a = abs(theta)
    if kind == "long":
        # Parted in the middle and falling to the shoulders, framing the face.
        keys = [0, 12, 30, 45, 60, 75, 105, 135, 160, 180]
        zs = [1.918, 1.914, 1.895, 1.85, 1.78, 1.73, 1.70, 1.67, 1.648, 1.642]
    else:
        # Forehead, receding a little at the temples, sideburns in front of the
        # ear, over the ear, down to the nape.
        keys = [0, 20, 35, 50, 62, 72, 80, 92, 105, 135, 160, 180]
        zs = [1.918, 1.916, 1.906, 1.894, 1.874, 1.840, 1.845, 1.866, 1.838, 1.790, 1.770, 1.765]
    return interp(keys, zs, a)


def _profile_z(theta, z_edge):
    """s (0 crown .. 1 hairline) → z, equal steps of arc length down the skull
    at this angle (below the skull, straight down)."""
    zs = [HEAD_TOP - (HEAD_TOP - z_edge) * i / 120 for i in range(121)]
    pts = [(skull_radius(theta, max(z, 1.80)), z) for z in zs]
    acc = [0.0]
    for (r0, z0), (r1, z1) in zip(pts, pts[1:]):
        acc.append(acc[-1] + math.hypot(r1 - r0, z1 - z0))

    def at(s):
        target = acc[-1] * s
        for i in range(1, len(acc)):
            if acc[i] >= target:
                t = (target - acc[i - 1]) / max(acc[i] - acc[i - 1], 1e-9)
                return zs[i - 1] + (zs[i] - zs[i - 1]) * t
        return zs[-1]
    return at


def _ear_clearance(theta, z):
    """Hair that comes down over the ears stands off them."""
    return 0.022 * g(abs(theta) - 96, 14) * g(z - 1.826, 0.035)


def _shell(kind, thick, lift=None, rows=6, flare=0.0):
    """Crown point + `rows` rings down to the hairline."""
    verts, faces, uvs = [], [], []
    top_z = HEAD_TOP - 0.004 + thick(0, 0.0)      # no peak at the crown
    verts.append(Vector((0, HEAD_AXIS_Y + 0.004, top_z)))
    n = len(SHELL_ANGLES)
    ring_start = []
    # Rows are spaced by arc length over the skull's profile (its top is a
    # flattish dome: rows spaced evenly in z would cut under it).
    profiles = {th: _profile_z(th, hairline(th, kind)) for th in SHELL_ANGLES}
    for k in range(1, rows + 1):
        s = k / rows
        ring_start.append(len(verts))
        for th in SHELL_ANGLES:
            z = profiles[th](s)
            zs = max(z, 1.80)
            r = skull_radius(th, zs) + thick(th, s) + _ear_clearance(th, z)
            if z < 1.80:
                r += flare * (1.80 - z)
            lz = 0.0
            if lift:
                dr, lz = lift(th, s)
                r += dr
            t = math.radians(th)
            verts.append(Vector((r * math.sin(t) * HEAD_X_SCALE, HEAD_AXIS_Y - r * math.cos(t), z + lz)))
    def u_of(i, wrap=False):
        u = (SHELL_ANGLES[i] + 180) / 360
        return (1.0 if wrap and u == 0 else u) * U_REPEAT
    # Crown fan.
    r0 = ring_start[0]
    for i in range(n):
        j = (i + 1) % n
        faces.append((0, r0 + i, r0 + j))
        uj = u_of(j, wrap=(j == 0))
        uvs.append([((u_of(i) + uj) / 2, 1.0), (u_of(i), 1 - 1 / rows), (uj, 1 - 1 / rows)])
    for k in range(rows - 1):
        a, b = ring_start[k], ring_start[k + 1]
        va, vb = 1 - (k + 1) / rows, 1 - (k + 2) / rows
        for i in range(n):
            j = (i + 1) % n
            uj = u_of(j, wrap=(j == 0))
            faces.append((a + i, b + i, b + j, a + j))
            uvs.append([(u_of(i), va), (u_of(i), vb), (uj, vb), (uj, va)])
    return verts, faces, uvs


def _tube(points, radii, sides=8, v0=0.0, v1=1.0):
    """A tube along `points`; the last point closes to a tip."""
    verts, faces, uvs = [], [], []
    rings = []
    for idx, (p, r) in enumerate(zip(points, radii)):
        nxt = points[min(idx + 1, len(points) - 1)]
        prv = points[max(idx - 1, 0)]
        tdir = (nxt - prv).normalized()
        # Tubes here run in the y-z plane: a fixed side axis, so rings don't twist.
        side = Vector((1, 0, 0))
        up = side.cross(tdir).normalized()
        ring = []
        for s in range(sides):
            a = 2 * math.pi * s / sides
            ring.append(len(verts))
            verts.append(p + (side * math.cos(a) + up * math.sin(a)) * r)
        rings.append(ring)
    m = len(points)
    for k in range(m - 1):
        va = v1 - (v1 - v0) * k / (m - 1)
        vb = v1 - (v1 - v0) * (k + 1) / (m - 1)
        for s in range(sides):
            t = (s + 1) % sides
            ua, ub = s / sides, (s + 1) / sides
            faces.append((rings[k][s], rings[k + 1][s], rings[k + 1][t], rings[k][t]))
            uvs.append([(ua, va), (ua, vb), (ub, vb), (ub, va)])
    return verts, faces, uvs


def _merge(*parts):
    verts, faces, uvs = [], [], []
    for v, f, u in parts:
        off = len(verts)
        verts += v
        faces += [tuple(i + off for i in face) for face in f]
        uvs += u
    return verts, faces, uvs


def _thick(top, edge, front_bonus=0.0):
    def f(th, s):
        t = edge + (top - edge) * (1 - s ** 1.6)
        t += front_bonus * smooth(0.6, 1.0, math.cos(math.radians(th))) * (1 - s) ** 0.5
        return t
    return f


def _midline(n):
    """Points over the skull's midline (x = 0) from the front hairline,
    over the top, down to the nape, evenly spaced, with outward normals."""
    pts = []
    for i in range(60):
        z = 1.888 + (1.958 - 1.888) * i / 59
        pts.append(Vector((0, HEAD_AXIS_Y - skull_radius(0, z), z)))
    for i in range(60):
        z = 1.958 - (1.958 - 1.80) * i / 59
        pts.append(Vector((0, HEAD_AXIS_Y + skull_radius(180, z), z)))
    acc = [0.0]
    for a, b in zip(pts, pts[1:]):
        acc.append(acc[-1] + (b - a).length)
    out = []
    centre = Vector((0, HEAD_AXIS_Y, 1.83))
    for k in range(n + 1):
        target = acc[-1] * k / n
        i = max(j for j in range(len(acc)) if acc[j] <= target + 1e-9)
        i = min(i, len(pts) - 2)
        t = (target - acc[i]) / max(acc[i + 1] - acc[i], 1e-9)
        p = pts[i].lerp(pts[i + 1], t)
        out.append((p, (p - centre).normalized()))
    return out


def _mohawk():
    """A fin along the midline, jagged crest, swept back."""
    verts, faces, uvs = [], [], []
    n = 24
    prev = None
    for i, (p, nrm) in enumerate(_midline(n)):
        t = i / n
        h = 0.04 + 0.045 * math.sin(math.pi * clamp(0.1 + t))
        h *= 1.0 if i % 2 == 0 else 0.78          # jagged crest
        wid = 0.017 * (1 - 0.35 * t)
        base = p - nrm * 0.004
        l = base + Vector((wid, 0, 0))
        r = base - Vector((wid, 0, 0))
        top = p + nrm * h + Vector((0, 0.035 * h / 0.085, 0))
        idx = len(verts)
        verts += [l, top, r]
        if prev is not None:
            pl, pt, pr = prev
            t0 = (i - 1) / n
            # v = 1 at the roots, 0 at the tips (the texture's alpha-cut end).
            faces.append((pl, idx, idx + 1, pt))
            uvs.append([(t0 * 2, 1.0), (t * 2, 1.0), (t * 2, 0.0), (t0 * 2, 0.0)])
            faces.append((pt, idx + 1, idx + 2, pr))
            uvs.append([(t0 * 2, 0.0), (t * 2, 0.0), (t * 2, 1.0), (t0 * 2, 1.0)])
        prev = (idx, idx + 1, idx + 2)
    return verts, faces, uvs


def build(style):
    if style == "buzz":
        return _shell("short", _thick(0.0065, 0.0015), rows=8)
    if style == "crop":
        return _shell("short", _thick(0.014, 0.004, front_bonus=0.004), rows=8)
    if style == "swept":
        def lift(th, s):
            fr = smooth(0.3, 1.0, math.cos(math.radians(th)))
            # A quiff: the front rows rise and push forward, the top swells.
            return 0.012 * fr * g(s - 0.75, 0.25), 0.010 * fr * g(s - 0.85, 0.18)
        return _shell("short", _thick(0.024, 0.005), lift=lift, rows=9)
    if style == "long":
        return _shell("long", _thick(0.017, 0.010), rows=12, flare=0.16)
    if style == "ponytail":
        shell = _shell("short", _thick(0.007, 0.002), rows=8)
        back_y = HEAD_AXIS_Y + skull_radius(180, 1.86)
        pts = [Vector((0, back_y + 0.004, 1.872)), Vector((0, back_y + 0.022, 1.862)),
               Vector((0, back_y + 0.045, 1.825)), Vector((0, back_y + 0.058, 1.77)),
               Vector((0, back_y + 0.060, 1.71)), Vector((0, back_y + 0.052, 1.655)),
               Vector((0, back_y + 0.042, 1.615))]
        radii = [0.017, 0.016, 0.024, 0.025, 0.021, 0.015, 0.007]
        tail = _tube(pts, radii, sides=10)
        tie = _tube([pts[1] + Vector((0, -0.003, 0.003)), pts[1] + Vector((0, 0.007, -0.003))],
                    [0.0185, 0.0185], sides=10, v0=0.97, v1=0.99)
        return _merge(shell, tail, tie)
    if style == "mohawk":
        return _mohawk()
    raise ValueError(style)
