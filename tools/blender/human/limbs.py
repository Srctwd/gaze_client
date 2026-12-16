"""Arms and legs for new_human_male, built along the HumanMale bones.

Each piece is a loft: rings of points around a centre line, closed at both
ends. Arms run along +X (the T rest pose), palms down, thumb forward (-Y).
Legs run down Z, and feet forward along -Y. Everything is built for the
left side (+X) and mirrored for the right. Every face carries a tag that
says which part of the atlas it maps into ("arm", "hand", "leg", "foot"),
plus a raw UV: u along the piece, v around it.
"""
import math
from mathutils import Vector

from body import clamp, smooth, g, interp


def loft(rings, tag, u_range=(0.0, 1.0), cap_start=True, cap_end=True):
    """rings: list of lists of Vector (same length, ordered around).
    Returns verts, faces, uvs, tags."""
    n = len(rings[0])
    m = len(rings)
    verts = [p for ring in rings for p in ring]
    faces, uvs, tags = [], [], []
    for k in range(m - 1):
        ua = u_range[0] + (u_range[1] - u_range[0]) * k / (m - 1)
        ub = u_range[0] + (u_range[1] - u_range[0]) * (k + 1) / (m - 1)
        for i in range(n):
            j = (i + 1) % n
            vi, vj = i / n, (i + 1) / n
            faces.append((k * n + i, k * n + j, (k + 1) * n + j, (k + 1) * n + i))
            uvs.append([(ua, vi), (ua, vj), (ub, vj), (ub, vi)])
            tags.append(tag)
    for cap, k, u in ((cap_start, 0, u_range[0]), (cap_end, m - 1, u_range[1])):
        if not cap:
            continue
        c = sum(rings[k], Vector()) / n
        ci = len(verts)
        verts.append(c)
        for i in range(n):
            j = (i + 1) % n
            f = (ci, k * n + j, k * n + i) if k == 0 else (ci, k * n + i, k * n + j)
            faces.append(f)
            uvs.append([(u, 0.5), (u, (j if k == 0 else i) / n), (u, (i if k == 0 else j) / n)])
            tags.append(tag)
    return verts, faces, uvs, tags


def merge(*parts):
    verts, faces, uvs, tags = [], [], [], []
    for v, f, u, t in parts:
        off = len(verts)
        verts += v
        faces += [tuple(i + off for i in face) for face in f]
        uvs += u
        tags += t
    return verts, faces, uvs, tags


def mirror(part):
    v, f, u, t = part
    return ([Vector((-p.x, p.y, p.z)) for p in v],
            [tuple(reversed(face)) for face in f],
            [list(reversed(c)) for c in u], t)


# ---------------------------------------------------------------- arm

# Centre line through the joints (rest pose, world): shoulder, elbow, wrist.
ARM_X = [0.12, 0.208, 0.529, 0.781]
ARM_Y = [0.016, 0.014, 0.046, 0.022]
ARM_Z = [1.596, 1.600, 1.591, 1.590]

# Section half-sizes along x: ry (front-back), rz (up-down).
ARM_SECT_X = [0.12, 0.20, 0.25, 0.30, 0.36, 0.42, 0.48, 0.525, 0.56, 0.60, 0.66, 0.72, 0.785]
ARM_RY = [0.040, 0.058, 0.056, 0.052, 0.050, 0.047, 0.042, 0.041, 0.045, 0.043, 0.037, 0.030, 0.027]
ARM_RZ = [0.040, 0.058, 0.056, 0.050, 0.047, 0.044, 0.039, 0.037, 0.041, 0.039, 0.032, 0.024, 0.019]


def arm_ring(x, sides=16):
    yc = interp(ARM_X, ARM_Y, x)
    zc = interp(ARM_X, ARM_Z, x)
    ry = interp(ARM_SECT_X, ARM_RY, x)
    rz = interp(ARM_SECT_X, ARM_RZ, x)
    ring = []
    for s in range(sides):
        a = 2 * math.pi * s / sides          # 0 = front (-Y), pi/2 = up
        cy, cz = -math.cos(a), math.sin(a)
        r = 1.0
        # Deltoid: the cap over the top and front/back of the shoulder.
        r += 0.06 * g(x - 0.245, 0.045) * max(cz + 0.3, 0)
        # Biceps (front) and triceps (back).
        r += 0.11 * g(x - 0.40, 0.055) * max(cy, 0) ** 1.5
        r += 0.08 * g(x - 0.37, 0.06) * max(-cy, 0) ** 1.5
        # Elbow point at the back, forearm flexor bulge below/front.
        r += 0.16 * g(x - 0.525, 0.018) * max(-cy, 0) ** 3
        r += 0.07 * g(x - 0.60, 0.05) * max(-cz, 0)
        ring.append(Vector((x, yc + ry * r * cy, zc + rz * r * cz)))
    return ring


def hand_parts():
    zc = 1.588
    yc = 0.022
    parts = []
    # Palm: from the wrist out to the knuckles, widening, a little domed.
    rings = []
    xs = [0.780, 0.800, 0.825, 0.850, 0.870, 0.885]
    hw = [0.026, 0.034, 0.040, 0.043, 0.043, 0.040]
    ht = [0.017, 0.016, 0.015, 0.014, 0.013, 0.011]
    sides = 16
    for x, w, t in zip(xs, hw, ht):
        ring = []
        for s in range(sides):
            a = 2 * math.pi * s / sides
            c, sn = math.cos(a), math.sin(a)
            # Rounded rectangle (superellipse) in y-z.
            e = 0.6
            py = w * math.copysign(abs(c) ** e, c)
            pz = t * math.copysign(abs(sn) ** e, sn)
            pz += 0.003 * (1 - (py / w) ** 2) if pz > 0 else 0.0     # back of the hand dome
            ring.append(Vector((x, yc - py, zc + pz - 0.002 * (x - 0.78) / 0.1)))
        rings.append(ring)
    parts.append(loft(rings, "hand", (0.0, 0.45)))
    # Fingers: index (front, -Y) to pinky, gently curled down.
    for k, (dy, length, rad) in enumerate([(-0.028, 0.088, 0.0090), (-0.009, 0.097, 0.0092),
                                           (0.010, 0.091, 0.0087), (0.028, 0.072, 0.0078)]):
        y = yc + dy
        pts, radii = [], []
        for t in [0.0, 0.2, 0.4, 0.6, 0.8, 0.95, 1.0]:
            curl = 0.35 * t * t                     # radians of curl by the tip
            px = 0.872 + length * t * math.cos(curl)
            pz = zc - 0.002 - length * t * math.sin(curl) * 0.6
            pts.append(Vector((px, y, pz)))
            radii.append(rad * (1 - 0.3 * t) * (0.6 if t == 1.0 else 1.0))
        parts.append(tube(pts, radii, "hand", sides=8, u_range=(0.45, 1.0)))
    # Thumb: from the base of the palm, forward and out.
    pts = [Vector((0.792, yc - 0.024, zc - 0.006)), Vector((0.815, yc - 0.046, zc - 0.010)),
           Vector((0.840, yc - 0.062, zc - 0.014)), Vector((0.862, yc - 0.070, zc - 0.018)),
           Vector((0.880, yc - 0.073, zc - 0.022)), Vector((0.886, yc - 0.073, zc - 0.023))]
    radii = [0.014, 0.0125, 0.0108, 0.0095, 0.0082, 0.005]
    parts.append(tube(pts, radii, "hand", sides=8, u_range=(0.45, 1.0)))
    return merge(*parts)


def tube(points, radii, tag, sides=8, u_range=(0.0, 1.0)):
    rings = []
    for idx, (p, r) in enumerate(zip(points, radii)):
        nxt = points[min(idx + 1, len(points) - 1)]
        prv = points[max(idx - 1, 0)]
        t = (nxt - prv).normalized()
        up = Vector((0, 0, 1))
        side = t.cross(up)
        if side.length < 1e-4:
            side = Vector((0, 1, 0))
        side.normalize()
        up = side.cross(t).normalized()
        rings.append([p + (side * math.cos(2 * math.pi * s / sides) + up * math.sin(2 * math.pi * s / sides)) * r
                      for s in range(sides)])
    return loft(rings, tag, u_range)


def build_arm():
    xs = []
    x = 0.12
    while x < 0.785:
        xs.append(x)
        x += 0.018 if 0.18 < x < 0.6 else 0.022
    xs.append(0.785)
    arm = loft([arm_ring(x) for x in xs], "arm")
    return merge(arm, hand_parts())


# ---------------------------------------------------------------- leg

LEG_Z = [1.06, 1.007, 0.484, 0.031]
LEG_X = [0.112, 0.120, 0.126, 0.127]
LEG_Y = [0.012, 0.012, 0.004, 0.012]

LEG_SECT_Z = [1.06, 1.00, 0.88, 0.75, 0.62, 0.54, 0.49, 0.43, 0.34, 0.24, 0.15, 0.10, 0.06]
LEG_RX = [0.086, 0.090, 0.086, 0.079, 0.068, 0.057, 0.053, 0.051, 0.052, 0.043, 0.033, 0.030, 0.032]
LEG_RY = [0.088, 0.094, 0.089, 0.082, 0.071, 0.059, 0.057, 0.055, 0.061, 0.048, 0.036, 0.036, 0.040]


def leg_ring(z, sides=16):
    xc = interp(LEG_Z[::-1], LEG_X[::-1], z)
    yc = interp(LEG_Z[::-1], LEG_Y[::-1], z)
    rx = interp(LEG_SECT_Z[::-1], LEG_RX[::-1], z)
    ry = interp(LEG_SECT_Z[::-1], LEG_RY[::-1], z)
    ring = []
    for s in range(sides):
        a = 2 * math.pi * s / sides          # 0 = front (-Y), pi/2 = outer (+X)
        fx, fy = math.sin(a), -math.cos(a)
        front, back = max(-fy, 0), max(fy, 0)
        outer, inner = max(fx, 0), max(-fx, 0)
        r = 1.0
        r += 0.07 * g(z - 0.74, 0.12) * front ** 1.5           # quads
        r += 0.06 * g(z - 0.58, 0.05) * front * inner          # inner quad teardrop
        r += 0.05 * g(z - 0.80, 0.12) * back                   # hamstrings
        r += 0.10 * g(z - 0.49, 0.025) * front ** 3            # kneecap
        r += 0.14 * g(z - 0.36, 0.07) * back ** 1.3            # calf
        r += 0.06 * g(z - 0.33, 0.06) * back * inner           # inner calf lower
        r -= 0.05 * g(z - 0.36, 0.08) * front ** 2             # flat shin
        r += 0.10 * g(z - 0.075, 0.02) * (outer + inner) ** 2  # ankle bones
        ring.append(Vector((xc + rx * r * fx, yc + ry * r * fy, z)))
    return ring


def foot():
    # Sections along y (heel → toe): (y, half width, top z, centre x).
    sect = [(0.058, 0.026, 0.055, 0.127), (0.045, 0.033, 0.080, 0.127),
            (0.020, 0.036, 0.095, 0.127), (-0.020, 0.040, 0.080, 0.129),
            (-0.060, 0.045, 0.058, 0.132), (-0.100, 0.048, 0.040, 0.135),
            (-0.135, 0.046, 0.030, 0.137), (-0.160, 0.040, 0.024, 0.138),
            (-0.177, 0.028, 0.016, 0.137)]
    sides = 16
    rings = []
    for y, w, top, xc in sect:
        ring = []
        for s in range(sides):
            a = 2 * math.pi * s / sides      # 0 = outer side, pi/2 = top
            c, sn = math.cos(a), math.sin(a)
            e = 0.55
            px = w * math.copysign(abs(c) ** e, c)
            zz = (top / 2) + (top / 2) * math.copysign(abs(sn) ** e, sn)
            zz = max(zz, 0.0)                # flat sole
            ring.append(Vector((xc + px, y, zz)))
        rings.append(ring)
    return loft(rings, "foot")


def build_leg():
    zs = []
    z = 1.06
    while z > 0.06:
        zs.append(z)
        z -= 0.022 if z > 0.6 else 0.018
    zs.append(0.06)
    leg = loft([leg_ring(z) for z in zs], "leg")
    return merge(leg, foot())
