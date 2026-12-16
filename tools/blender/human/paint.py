"""Skin and hair textures for new_human_male, painted from the 3D surface.

raster() fills, per texel of the atlas, the rest-pose world position, the
normal and the ambient occlusion of the surface that maps there. skin() then
paints every texel from those values: features are placed in metres on the
body, not in UV space, so they land in the same spot whatever the UV layout.

The skin is kept light and only slightly warm: the game tints the whole body
(SkinTint multiplies the texture by the player's colour), so the texture
carries shading and detail more than hue.
"""
import math
import numpy as np

TORSO, HEAD, ARM_L, ARM_R, LEG_L, LEG_R, EAR = range(7)


# ---------------------------------------------------------------- raster

def raster(size, tris):
    """tris: iterable of (part, uv[3][2] in 0..1, pos[3][3], nrm[3][3], ao[3]).
    Returns dict of H×W arrays: P (3), N (3), AO, PART (-1 = empty)."""
    H = W = size
    P = np.zeros((H, W, 3), np.float32)
    N = np.zeros((H, W, 3), np.float32)
    AO = np.ones((H, W), np.float32)
    PART = np.full((H, W), -1, np.int8)
    for part, uv, pos, nrm, ao in tris:
        uv = np.asarray(uv, np.float64) * [W, H] - 0.5
        x0, y0 = np.floor(uv.min(0)).astype(int)
        x1, y1 = np.ceil(uv.max(0)).astype(int)
        x0, y0 = max(x0, 0), max(y0, 0)
        x1, y1 = min(x1, W - 1), min(y1, H - 1)
        if x1 < x0 or y1 < y0:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        (ax, ay), (bx, by), (cx, cy) = uv
        den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
        if abs(den) < 1e-12:
            continue
        w0 = ((by - cy) * (xs - cx) + (cx - bx) * (ys - cy)) / den
        w1 = ((cy - ay) * (xs - cx) + (ax - cx) * (ys - cy)) / den
        w2 = 1 - w0 - w1
        eps = -0.02
        m = (w0 >= eps) & (w1 >= eps) & (w2 >= eps)
        if not m.any():
            continue
        w = np.stack([w0[m], w1[m], w2[m]], 1)
        yy, xx = ys[m], xs[m]
        P[yy, xx] = w @ np.asarray(pos, np.float64)
        n = w @ np.asarray(nrm, np.float64)
        N[yy, xx] = n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)
        AO[yy, xx] = w @ np.asarray(ao, np.float64)
        PART[yy, xx] = part
    return {"P": P, "N": N, "AO": AO, "PART": PART}


def dilate(img, filled, passes=8):
    img = img.copy()
    filled = filled.copy()
    for _ in range(passes):
        acc = np.zeros_like(img)
        cnt = np.zeros(filled.shape, np.float32)
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if dx == 0 and dy == 0:
                    continue
                f = np.roll(np.roll(filled, dy, 0), dx, 1)
                acc += np.roll(np.roll(img, dy, 0), dx, 1) * f[..., None]
                cnt += f
        grow = (~filled) & (cnt > 0)
        img[grow] = acc[grow] / cnt[grow][:, None]
        filled = filled | grow
    return img


# ---------------------------------------------------------------- noise

def _hash3(ix, iy, iz):
    h = np.sin(ix * 127.1 + iy * 311.7 + iz * 74.7) * 43758.5453
    return h - np.floor(h)


def vnoise(p):
    """Value noise in [0,1], p: (n, 3)."""
    i = np.floor(p)
    f = p - i
    f = f * f * (3 - 2 * f)
    out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = ((f[:, 0] if dx else 1 - f[:, 0]) * (f[:, 1] if dy else 1 - f[:, 1])
                     * (f[:, 2] if dz else 1 - f[:, 2]))
                out = out + w * _hash3(i[:, 0] + dx, i[:, 1] + dy, i[:, 2] + dz)
    return out


def fbm(p, octaves=4):
    out, amp, tot = 0, 1.0, 0
    for o in range(octaves):
        out = out + amp * vnoise(p * (2 ** o))
        tot += amp
        amp *= 0.5
    return out / tot


# ---------------------------------------------------------------- skin

BASE = np.array([0.965, 0.865, 0.80])
RED = np.array([0.98, 0.74, 0.70])
OCCL = np.array([0.50, 0.36, 0.34])
LIPS = np.array([0.80, 0.50, 0.48])
BROW = np.array([0.24, 0.17, 0.12])
LASH = np.array([0.12, 0.08, 0.07])
SCLERA = np.array([0.93, 0.90, 0.86])
IRIS = np.array([0.33, 0.24, 0.17])
STUBBLE = np.array([0.66, 0.65, 0.68])


def g(d, s):
    return np.exp(-(d / s) ** 2)


def sm(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(col, target, w):
    w = np.clip(w, 0, 1)[:, None]
    return col * (1 - w) + np.asarray(target) * w


def mul(col, amount):
    """Darken by `amount` (0 = none, 1 = black)."""
    return col * (1 - np.clip(amount, 0, 1))[:, None]


def seg_dist(px, pz, a, b):
    ax, az = a
    bx, bz = b
    vx, vz = bx - ax, bz - az
    t = np.clip(((px - ax) * vx + (pz - az) * vz) / (vx * vx + vz * vz), 0, 1)
    return np.hypot(px - (ax + t * vx), pz - (az + t * vz))


def skin(R, eye_x, eye_z, head_axis_y):
    P, N, AO, PART = R["P"], R["N"], R["AO"], R["PART"]
    filled = PART >= 0
    p = P[filled].astype(np.float64)
    n = N[filled].astype(np.float64)
    ao = AO[filled].astype(np.float64)
    part = PART[filled]
    x, y, z = p[:, 0], p[:, 1], p[:, 2]
    ax = np.abs(x)

    # Base: light warm skin with soft blotches and fine pores.
    col = np.tile(BASE, (len(p), 1))
    blot = fbm(p * 28.0, 4)
    col = col * (0.955 + 0.09 * blot)[:, None]
    col = mix(col, RED, 0.18 * sm(0.55, 0.8, fbm(p * 9.0 + 3.1, 3)))
    pores = vnoise(p * 900.0)
    col = col * (0.985 + 0.03 * pores)[:, None]

    head = (part == HEAD) | (part == EAR)
    torso = part == TORSO
    arms = (part == ARM_L) | (part == ARM_R)
    legs = (part == LEG_L) | (part == LEG_R)
    front = sm(-0.2, -0.6, n[:, 1])               # facing -Y
    face = head & (y < head_axis_y - 0.04)

    # ---- face
    fz = face.astype(float)
    # Redness: cheeks, nose, ears, chin.
    red = (0.25 * g(ax - 0.055, 0.02) * g(z - 1.80, 0.018)
           + 0.55 * g(x, 0.012) * g(z - 1.79, 0.01)
           + 0.25 * g(x, 0.02) * g(z - 1.73, 0.012)) * fz
    red += 0.45 * (part == EAR)
    col = mix(col, RED, red)

    # Stubble: jaw, chin, upper lip, cheeks below a line to the sideburns.
    beard_top = 1.776 + 0.25 * np.clip(ax - 0.03, 0, None) + 0.6 * np.clip(ax - 0.075, 0, None)
    beard = head & (z < beard_top) & (z > 1.705)
    lipzone = g(x, 0.022) * g(z - 1.759, 0.008)
    st = beard * sm(0.0, 0.018, beard_top - z) * (1 - lipzone * 1.6).clip(0, 1)
    st *= sm(head_axis_y + 0.02, head_axis_y - 0.01, y)     # front half + jaw sides only
    dots = (vnoise(p * 1400.0) > 0.55).astype(float)
    col = mix(col, STUBBLE * col, st * (0.20 + 0.22 * dots))

    # Eyes: almond shape, tilted slightly up at the outer corner.
    dx = ax - eye_x
    dz = z - eye_z - 0.0012 * (dx / 0.0165)
    hw = 0.0165
    inside_w = np.clip(1 - (dx / hw) ** 2, 0, 1)
    hh = 0.0068 * inside_w ** 0.65
    eye = face & (np.abs(dx) < hw) & (np.abs(dz) < hh)
    # Sclera, shaded darker under the upper lid and at the corners.
    sc = SCLERA * (0.78 + 0.22 * np.clip(1 - (dz + hh) / (2 * hh + 1e-9), 0, 1) ** 0.5)[:, None]
    sc = sc * (0.8 + 0.2 * inside_w)[:, None]
    col = np.where(eye[:, None], sc, col)
    ir = np.hypot(dx + 0.0004, dz + 0.0004)
    iris = eye & (ir < 0.0060)
    icol = IRIS * (0.75 + 0.5 * vnoise(p * 3000.0))[:, None]
    icol = mix(icol, IRIS * 0.4, sm(0.0045, 0.006, ir))
    col = np.where(iris[:, None], icol, col)
    col = np.where((eye & (ir < 0.0024))[:, None], np.array([0.04, 0.03, 0.03]), col)
    hl = eye & (np.hypot(dx + 0.0020, dz - 0.0020) < 0.0010)
    col = np.where(hl[:, None], np.array([0.98, 0.97, 0.95]), col)
    # Upper lid line + lashes (heavier at the outer corner), lower lid, crease.
    lid = face & (np.abs(dx) < hw * 1.08)
    lid_d = dz - hh
    lash_w = 0.0011 + 0.0009 * sm(0.0, hw, dx)
    col = mix(col, LASH, lid * g(lid_d, lash_w) * 0.95)
    col = mix(col, LASH, lid * g(dz + hh, 0.0006) * 0.45)
    col = mix(col, RED * 0.8, lid * g(dz + hh + 0.0011, 0.0007) * 0.4)
    col = mul(col, lid * g(lid_d - 0.0052, 0.0016) * 0.22)
    # Socket shadow above and around, under-eye shadow.
    col = mul(col, face * g(dx, 0.022) * g(z - eye_z - 0.010, 0.006) * 0.08)
    col = mul(col, face * g(dx, 0.016) * g(z - eye_z + 0.0098, 0.0035) * 0.12)
    col = mix(col, np.array([0.72, 0.6, 0.64]) * col, face * g(dx, 0.015) * g(z - eye_z + 0.0105, 0.004) * 0.35)

    # Brows: thick inner end, arched, tapering out; strands.
    bx = ax - 0.011
    bt = np.clip(bx / 0.050, 0, 1)
    bz = 1.8550 + 0.0050 * np.sin(np.pi * np.clip(bt * 0.8, 0, 1)) - 0.0015 * bt
    bth = 0.0046 * (1 - 0.55 * bt) + 0.0010
    brow = face & (bx > -0.002) & (bx < 0.052)
    strands = 0.35 + 0.65 * vnoise(np.stack([x * 1500.0, z * 260.0, np.zeros_like(x)], 1))
    bm = brow * sm(-1.0, -0.4, -np.abs(z - bz) / bth) * sm(-0.002, 0.006, bx) * sm(0.052, 0.036, bx)
    col = mix(col, BROW, bm * strands * 0.85)

    # Nose: nostrils, crease of the wings, tip highlight.
    nos = face & (n[:, 2] < 0.35)
    ndist = np.hypot((ax - 0.0095) / 0.0045, (z - 1.7855) / 0.0028)
    col = mix(col, np.array([0.30, 0.17, 0.16]), nos * sm(1.2, 0.6, ndist) * 0.9)
    col = mul(col, face * g(np.hypot((ax - 0.0175) / 0.003, (z - 1.791) / 0.007), 1.0) * 0.18)
    col = col * (1 + face * 0.05 * g(x, 0.006) * g(z - 1.796, 0.006))[:, None]
    # Nasolabial folds.
    nl = seg_dist(ax, z, (0.0185, 1.792), (0.034, 1.757))
    col = mul(col, face * g(nl, 0.0022) * 0.13)

    # Lips.
    lw = 0.0235
    lx = np.clip(1 - (ax / lw) ** 2, 0, 1)
    top = 1.7690 + 0.0011 * g(ax - 0.0055, 0.0035) - 0.0042 * (ax / lw) ** 2
    bot = 1.7480 + 0.0045 * (ax / lw) ** 2
    mouth = 1.7588 - 0.0014 * (ax / lw) ** 2
    lips = face & (ax < lw)
    lm = lips * sm(-0.0011, 0.0004, top - z) * sm(-0.0011, 0.0004, z - bot) * lx ** 0.35
    col = mix(col, LIPS * col / BASE, lm * 0.75)
    col = col * (1 + lips * 0.06 * g(z - 1.752, 0.0018) * lx)[:, None]   # lower lip sheen
    col = mix(col, np.array([0.32, 0.16, 0.15]), lips * g(z - mouth, 0.0008) * lx ** 0.2 * 0.95)
    col = mul(col, face * g(ax - lw, 0.0025) * g(z - mouth, 0.002) * 0.4)   # corners
    col = mul(col, face * g(x, 0.016) * g(z - 1.7415, 0.0025) * 0.10)       # under lower lip

    # Ears: darker in the bowl (low occlusion does most of it).
    col = mix(col, RED * 0.85, (part == EAR) * (1 - ao) * 0.6)

    # ---- torso
    tf = torso * front
    tb = torso * sm(0.2, 0.6, n[:, 1])
    # Nipples.
    nd = np.hypot(ax - 0.098, z - 1.462)
    col = mix(col, np.array([0.76, 0.52, 0.48]), tf * sm(0.0115, 0.008, nd) * 0.7)
    col = mix(col, np.array([0.62, 0.40, 0.38]), tf * sm(0.0040, 0.0025, nd) * 0.8)
    # Pec underline, sternum, abs, navel, the V, collarbones.
    lower = 1.405 + 2.2 * np.clip(ax - 0.07, 0, None) ** 2
    col = mul(col, tf * g(z - lower + 0.004, 0.007) * sm(0.02, 0.05, ax) * sm(0.2, 0.15, ax) * 0.22)
    col = mul(col, tf * g(x, 0.006) * sm(1.17, 1.22, z) * sm(1.62, 1.55, z) * 0.10)
    for az in (1.39, 1.322, 1.257, 1.19):
        col = mul(col, tf * g(z - az, 0.004) * g(ax - 0.03, 0.03) * 0.08)
    col = mul(col, tf * sm(0.008, 0.0035, np.hypot(x, z - 1.168)) * 0.55)
    t = np.clip((z - 0.98) / 0.15, 0, 1)
    col = mul(col, tf * g(ax - (0.04 + 0.11 * t), 0.008) * sm(0.97, 1.0, z) * sm(1.14, 1.11, z) * 0.16)
    cz = 1.646 + 0.12 * ax
    col = col * (1 + tf * 0.05 * g(z - cz, 0.005) * sm(0.01, 0.03, ax) * sm(0.2, 0.16, ax))[:, None]
    col = mul(col, tf * g(z - (cz - 0.015), 0.006) * sm(0.03, 0.05, ax) * sm(0.17, 0.14, ax) * 0.12)
    # Neck: the two cords from behind the ears to the notch.
    col = mul(col, tf * g(np.hypot(x, z - 1.662), 0.010) * 0.06)   # jugular notch
    # Back: spine, shoulder blades, lower back.
    col = mul(col, tb * g(x, 0.008) * sm(1.05, 1.12, z) * sm(1.66, 1.6, z) * 0.16)
    sca = np.hypot((ax - 0.085) / 0.055, (z - 1.525) / 0.075)
    col = mul(col, tb * g(sca - 1.0, 0.15) * sm(1.56, 1.46, z) * 0.12)
    col = mul(col, tb * g(np.hypot(ax - 0.035, z - 1.10), 0.008) * 0.2)   # dimples
    col = mul(col, tb * g(x, 0.006) * sm(1.06, 1.0, z) * 0.3)

    # ---- arms and legs
    col = mix(col, RED, arms * (0.3 * g(ax - 0.53, 0.03) * sm(0.2, 0.6, n[:, 1])     # elbow
                                + 0.35 * sm(0.86, 0.95, ax)))                     # hands
    col = mul(col, arms * g(ax - 0.785, 0.004) * 0.10)                             # wrist crease
    col = mix(col, RED, legs * (0.35 * g(z - 0.49, 0.03) * front + 0.3 * sm(0.09, 0.02, z)))
    col = mul(col, legs * front * g(np.hypot(ax - 0.127, z - 0.455) - 0.03, 0.006) * 0.10)

    # ---- light and occlusion
    col = col * (0.965 + 0.035 * np.clip(n[:, 2], -1, 1))[:, None]
    occ = (1 - ao)[:, None]
    col = col * (1 - occ + OCCL * occ)
    col = np.clip(col, 0, 1)

    out = np.zeros(P.shape, np.float32)
    out[filled] = col
    return dilate(out, filled)


# ---------------------------------------------------------------- hair

def hair(size=256, seed=7):
    """Light strands (tinted per character in game) with alpha-cut tips at
    v = 0: clumps of fine strands, darker roots, a soft highlight band."""
    rng = np.random.default_rng(seed)
    H = W = size
    v = ((np.arange(H) + 0.5) / H)[:, None]
    u = np.arange(W)
    clump = np.repeat(rng.uniform(0.75, 1.0, W // 8 + 1), 8)[:W]
    clump = np.convolve(np.concatenate([clump[-4:], clump, clump[:4]]), np.ones(5) / 5, "same")[4:-4]
    strand = rng.uniform(0.7, 1.0, W) * clump
    strand = strand * np.where(u % 2 == 0, 1.0, 0.9)
    drift = rng.normal(0, 1, (H, W)).cumsum(0) * 0.004       # slow change along a strand
    shade = strand[None, :] * (0.72 + 0.28 * np.clip(1.15 - v, 0, 1) ** 0.6) + drift
    shade = shade * (1 + 0.16 * np.exp(-((v - 0.62) / 0.06) ** 2) * (0.6 + 0.4 * clump[None, :]))
    tip = (rng.uniform(0.0, 1.0, W) ** 1.5 * 0.22 * (1.2 - clump))[None, :]
    alpha = (v > tip).astype(np.float32)
    img = np.zeros((H, W, 4), np.float32)
    img[..., 0] = img[..., 1] = img[..., 2] = np.clip(shade, 0, 1)
    img[..., 3] = alpha
    return img
