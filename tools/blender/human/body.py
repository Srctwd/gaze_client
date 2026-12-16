"""Head and torso surfaces for new_human_male.

Both are surfaces of revolution about a vertical axis: radius R(theta, z),
theta measured from the front (-Y) towards the character's left (+X). The
radius is a base shape (keyframe tables, Catmull-Rom interpolated in theta and z)
plus sculpted features: gaussian bumps and dents placed by (x, z) on the
front or back. Sampling is dense where the detail is (the face, the chest)
and sparse elsewhere. Ears are separate little shells on the head.

All positions are world metres in the rest pose (Blender: Z up, -Y forward).
"""
import math
from mathutils import Vector

# ---------------------------------------------------------------- helpers

def clamp(x, a=0.0, b=1.0):
    return max(a, min(b, x))


def smooth(a, b, x):
    t = clamp((x - a) / (b - a))
    return t * t * (3 - 2 * t)


def g(d, s):
    return math.exp(-(d / s) ** 2)


def catmull(p0, p1, p2, p3, t):
    t2, t3 = t * t, t * t * t
    return 0.5 * (2 * p1 + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                  + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)


def interp(keys, vals, x):
    """Catmull-Rom through (keys, vals), keys ascending, clamped ends."""
    n = len(keys)
    if x <= keys[0]:
        return vals[0]
    if x >= keys[-1]:
        return vals[-1]
    i = max(k for k in range(n - 1) if keys[k] <= x)
    t = (x - keys[i]) / (keys[i + 1] - keys[i])
    v = lambda k: vals[min(max(k, 0), n - 1)]
    return catmull(v(i - 1), v(i), v(i + 1), v(i + 2), t)


def half_interp(angles, radii, theta):
    """Symmetric in theta: tables over 0..180 degrees, mirrored at both ends."""
    a = abs(theta)
    ext_a = [-angles[1]] + angles + [360 - angles[-2]]
    ext_r = [radii[1]] + radii + [radii[-2]]
    return interp(ext_a, ext_r, a)


class Table:
    """Rings of (z, cy, radii at the half angles), interpolated both ways."""

    def __init__(self, angles, rings):
        self.angles = angles
        self.z = [r[0] for r in rings]
        self.cy = [r[1] for r in rings]
        self.rows = [r[2] for r in rings]

    def r(self, theta, z):
        per_ring = [half_interp(self.angles, row, theta) for row in self.rows]
        return max(0.0, interp(self.z, per_ring, z))

    def cy_at(self, z):
        return interp(self.z, self.cy, z)


def samples(spans):
    """[(start, end, step), ...] → sorted unique sample list."""
    out = []
    for a, b, step in spans:
        n = max(1, round((b - a) / step))
        out += [a + (b - a) * i / n for i in range(n + 1)]
    out = sorted(set(round(v, 6) for v in out))
    return out


# ---------------------------------------------------------------- head

HEAD_AXIS_Y = -0.015
HEAD_BOTTOM = 1.700
HEAD_TOP = 1.962

HEAD_BASE = Table(
    [0, 12, 28, 48, 75, 105, 135, 160, 180],
    [
        # z      cy    0     12    28    48    75    105   135   160   180
        (1.700, 0.0, [.088, .084, .074, .059, .051, .049, .050, .052, .053]),
        (1.712, 0.0, [.108, .104, .092, .072, .058, .054, .054, .056, .057]),
        (1.738, 0.0, [.120, .116, .103, .085, .074, .072, .070, .070, .070]),
        (1.762, 0.0, [.124, .121, .108, .094, .085, .084, .083, .082, .082]),
        (1.787, 0.0, [.126, .123, .113, .101, .093, .091, .091, .091, .091]),
        (1.812, 0.0, [.124, .121, .115, .108, .099, .097, .098, .098, .098]),
        (1.838, 0.0, [.122, .119, .113, .107, .100, .100, .103, .104, .104]),
        (1.862, 0.0, [.122, .120, .115, .107, .101, .102, .105, .106, .106]),
        (1.895, 0.0, [.113, .112, .108, .102, .098, .099, .102, .104, .104]),
        (1.928, 0.0, [.092, .091, .089, .086, .084, .086, .089, .090, .090]),
        (1.950, 0.0, [.058, .058, .057, .056, .055, .056, .057, .058, .058]),
        (1.962, 0.0, [.0, .0, .0, .0, .0, .0, .0, .0, .0]),
    ])

EYE_X = 0.034
EYE_Z = 1.836


def head_features(x, z, front):
    """Radial offset (m) for a point of the base head at (x, z); `front` is
    0..1, how much the point faces forward."""
    ax = abs(x)
    d = 0.0
    if front > 0:
        f = front
        # Nose: a ridge from the bridge to the tip, narrow at the bridge.
        if 1.776 < z < 1.852:
            tip_z = 1.789
            t = clamp((z - tip_z) / (1.846 - tip_z))       # 0 tip .. 1 bridge
            amp = 0.024 * (1 - t) ** 0.8 + 0.006 * t
            wid = 0.0105 - 0.0045 * t
            below = g(z - tip_z, 0.0055) if z < tip_z else 1.0
            d += f * amp * g(x, wid) * below
        # Nostril wings.
        d += f * 0.0075 * g(ax - 0.0135, 0.0055) * g(z - 1.788, 0.0065)
        # Eye sockets, then the eyeball inside, then the lids' rims.
        d -= f * 0.0105 * g(ax - EYE_X, 0.017) * g(z - EYE_Z, 0.0105)
        d += f * 0.0055 * g(ax - EYE_X, 0.0105) * g(z - EYE_Z, 0.0062)
        # Brow ridge, heavier in the middle third.
        d += f * 0.0065 * g(ax - 0.028, 0.026) * g(z - 1.858, 0.0058)
        d += f * 0.003 * g(x, 0.012) * g(z - 1.852, 0.007)
        # Cheekbones.
        d += f * 0.007 * g(ax - 0.058, 0.016) * g(z - 1.815, 0.011)
        # Lips: upper and lower, a groove between, corners pulled in.
        lip_w = g(x, 0.021)
        d += f * 0.0045 * lip_w * g(z - 1.7665, 0.0045)
        d += f * 0.0060 * lip_w * g(z - 1.7505, 0.0050)
        d -= f * 0.0035 * g(x, 0.024) * g(z - 1.7585, 0.0016)
        # Philtrum (the little groove under the nose).
        d -= f * 0.0015 * g(x, 0.004) * g(z - 1.776, 0.006)
        # Chin and the dip above it.
        d += f * 0.009 * g(x, 0.019) * g(z - 1.728, 0.010)
        d -= f * 0.003 * g(x, 0.02) * g(z - 1.741, 0.004)
        # Cheeks a little hollow under the cheekbones.
        d -= f * 0.004 * g(ax - 0.055, 0.015) * g(z - 1.776, 0.012)
    # Jaw corners (side, low).
    side = 1.0 - abs(front)
    d += side * 0.004 * g(z - 1.728, 0.012) * g(ax - 0.068, 0.02)
    # Temples a touch hollow.
    d -= side * 0.003 * g(z - 1.865, 0.015) * g(ax - 0.095, 0.02)
    return d


def head_front_weight(theta):
    c = math.cos(math.radians(theta))
    return smooth(0.35, 0.85, c)


# The tables are a touch wide for a realistic face: the head is narrowed in x
# (hair shells use the same factor). Features are placed in world x.
HEAD_X_SCALE = 0.9


def head_point(theta, z):
    r = HEAD_BASE.r(theta, z)
    th = math.radians(theta)
    x0 = r * math.sin(th) * HEAD_X_SCALE
    r += head_features(x0, z, head_front_weight(theta)) if r > 0 else 0.0
    return Vector((r * math.sin(th) * HEAD_X_SCALE, HEAD_AXIS_Y - r * math.cos(th), z))


def skull_radius(theta, z):
    """The head without face features (for hair shells)."""
    return HEAD_BASE.r(theta, z)


HEAD_ANGLES = samples([(-180, -96, 12), (-96, -44, 7), (-44, 44, 3.0),
                       (44, 96, 7), (96, 180, 12)])[:-1]   # 180 == -180
HEAD_ZS = samples([(HEAD_BOTTOM, 1.722, 0.0055), (1.722, 1.870, 0.0042),
                   (1.870, 1.950, 0.009)])


# ---------------------------------------------------------------- torso

TORSO_BOTTOM_FRONT = 0.945
TORSO_TOP = 1.790

TORSO_BASE = Table(
    [0, 25, 55, 90, 125, 155, 180],
    [
        # z      cy      0     25    55    90    125   155   180
        (0.940, 0.000, [.135, .145, .165, .198, .165, .145, .135]),
        (1.030, 0.000, [.140, .150, .175, .205, .180, .155, .142]),
        (1.120, 0.000, [.128, .136, .157, .180, .158, .128, .115]),
        (1.210, 0.000, [.118, .126, .145, .163, .143, .112, .100]),
        (1.300, 0.000, [.120, .128, .150, .170, .152, .117, .102]),
        (1.390, -0.004, [.128, .136, .160, .186, .168, .126, .108]),
        (1.470, -0.006, [.126, .136, .166, .202, .180, .133, .113]),
        (1.550, -0.004, [.118, .128, .164, .195, .178, .131, .112]),
        (1.615, 0.000, [.098, .110, .145, .182, .152, .112, .102]),
        (1.660, 0.000, [.076, .086, .112, .150, .118, .092, .086]),
        (1.700, -0.002, [.062, .064, .072, .080, .076, .070, .066]),
        (1.745, -0.005, [.054, .055, .056, .057, .057, .056, .056]),
        (1.790, -0.008, [.050, .050, .050, .050, .050, .050, .050]),
    ])


def torso_bottom_z(theta):
    """The crotch line: low at front and back centre, high at the sides."""
    s = abs(math.sin(math.radians(theta)))
    return TORSO_BOTTOM_FRONT + 0.058 * s ** 1.5


def torso_features(x, z, theta):
    c = math.cos(math.radians(theta))
    front = smooth(0.2, 0.75, c)
    back = smooth(0.2, 0.75, -c)
    ax = abs(x)
    d = 0.0
    if front > 0:
        # Pecs: a full upper chest with a sharp lower edge, a groove between.
        lower = 1.405 + 2.2 * max(ax - 0.07, 0.0) ** 2
        pec = g(ax - 0.085, 0.055) * (g(z - 1.47, 0.05) if z > lower
                                      else g(z - lower, 0.012) * g(1.47 - lower, 0.05))
        d += front * 0.016 * pec
        d -= front * 0.004 * g(x, 0.009) * g(z - 1.47, 0.07)
        # Collarbones.
        cz = 1.646 + 0.12 * ax
        d += front * 0.004 * g(z - cz, 0.006) * smooth(0.01, 0.03, ax) * (1 - smooth(0.16, 0.2, ax))
        d -= front * 0.003 * g(z - (cz - 0.016), 0.008) * smooth(0.03, 0.05, ax) * (1 - smooth(0.14, 0.18, ax))
        # Abs: three pairs of soft pads, the midline and a belly button.
        for az in (1.355, 1.29, 1.225):
            d += front * 0.0045 * g(ax - 0.032, 0.020) * g(z - az, 0.022)
        d -= front * 0.003 * g(x, 0.006) * smooth(1.15, 1.2, z) * (1 - smooth(1.38, 1.42, z))
        d += front * 0.003 * g(x, 0.04) * g(z - 1.14, 0.03)   # lower belly
        d -= front * 0.005 * g(x, 0.006) * g(z - 1.168, 0.006)  # navel
        # The "V" of the obliques toward the groin.
        t = clamp((z - 0.98) / (1.13 - 0.98))
        vx = 0.04 + 0.11 * t
        d -= front * 0.004 * g(ax - vx, 0.010) * smooth(0.97, 1.0, z) * (1 - smooth(1.12, 1.16, z))
        # Serratus / lat edge at the side front.
        d += front * 0.003 * g(ax - 0.15, 0.02) * g(z - 1.36, 0.05)
    if back > 0:
        # Spine groove, shoulder blades, lats, lower back, glutes.
        d -= back * 0.006 * g(x, 0.012) * smooth(1.05, 1.12, z) * (1 - smooth(1.62, 1.68, z))
        d += back * 0.010 * g(ax - 0.08, 0.04) * g(z - 1.53, 0.06)
        d -= back * 0.004 * g(ax - 0.05, 0.012) * g(z - 1.49, 0.04)
        d += back * 0.006 * g(ax - 0.12, 0.04) * g(z - 1.38, 0.07)
        d += back * 0.004 * g(ax - 0.045, 0.025) * g(z - 1.2, 0.06)
        glute = g(ax - 0.085, 0.06) * g(z - 1.0, 0.06)
        d += back * 0.022 * glute
        d -= back * 0.008 * g(x, 0.008) * (1 - smooth(1.02, 1.08, z))   # cleft
    # Trapezius into the neck.
    d += 0.007 * g(ax - 0.075, 0.03) * g(z - 1.655, 0.022)
    return d


def torso_radius(theta, z):
    r = TORSO_BASE.r(theta, z)
    x0 = r * math.sin(math.radians(theta))
    return r + torso_features(x0, z, theta)


def torso_pos(theta, z, r):
    th = math.radians(theta)
    cy = TORSO_BASE.cy_at(z)
    return Vector((r * math.sin(th), cy - r * math.cos(th), z))


TORSO_ANGLES = samples([(-180, -110, 14), (-110, -70, 8), (-70, 70, 7),
                        (70, 110, 8), (110, 180, 14)])[:-1]
# Normalised heights: 0 = crotch line (per angle), 1 = neck top.
TORSO_TS = samples([(0.0, 0.08, 0.02), (0.08, 0.55, 0.028), (0.55, 0.85, 0.02),
                    (0.85, 1.0, 0.03)])


def torso_z(theta, t):
    zb = torso_bottom_z(theta)
    return zb + (TORSO_TOP - zb) * t


# ---------------------------------------------------------------- ears

def ear_grid(side, head_surface_x):
    """Rows of world points for one ear, root (on the head) → rim → the
    rim's inward curl. side = +1 (left, +X) or -1. head_surface_x(y, z)
    gives the skull's |x| there, so the root sits on the head. The ear leans
    back from the head (out grows with b) and cups in the middle (concha)."""
    # Helix outline in the ear plane: (b = backwards from the root, z).
    rim = [(0.004, 1.853), (0.012, 1.862), (0.024, 1.861), (0.032, 1.852),
           (0.036, 1.836), (0.035, 1.819), (0.030, 1.804), (0.022, 1.794),
           (0.012, 1.788), (0.004, 1.792)]
    root_y = HEAD_AXIS_Y + 0.004
    rows = []
    for w, shrink, lift in ((0.0, 1.0, 0.0), (0.3, 1.0, -0.0015), (0.55, 1.0, -0.004),
                            (0.8, 1.0, -0.002), (1.0, 1.0, 0.003), (1.0, 0.86, 0.0045)):
        row = []
        for (b, z) in rim:
            zr = min(max(z, 1.796), 1.850)
            bb = 0.002 + (b - 0.002) * w * shrink
            zz = zr + (z - zr) * w
            zz = 1.826 + (zz - 1.826) * (shrink if w == 1.0 else 1.0)
            y = root_y + bb
            base = head_surface_x(y, zz)
            out = 0.001 + 0.42 * (bb - 0.002) + lift * (1 if w > 0 else 0)
            row.append(Vector((side * (base + out), y, zz)))
        rows.append(row)
    return rows
