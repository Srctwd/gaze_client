#!/usr/bin/env python3
"""Procedural, seamlessly tiling top-down grass ground texture.

    python3 tools/textures/make_realistic_grass.py [out.png] [--size 2048] [--seed 7]

Rendered at 2x and box-downsampled (anti-aliased blades). Layers, bottom up:
soil with pebbles/litter, then several passes of tapered, curved blades;
lower passes are darker (self-shadowed), upper ones lighter. Broad periodic
noise drives lush / yellow-green / dry patches and blade density, so the
66 m terrain tile has macro variation instead of a flat carpet. Everything
wraps modulo the image size, so the result tiles with no seam.
Only numpy + Pillow.
"""
import argparse
import numpy as np
from PIL import Image


# Mean sRGB colour of tileable_grass_stylised.png (the previous ground).
TARGET_MEAN = np.array([0.277, 0.332, 0.177])


def periodic_noise(rng, n, scale_px, octaves=4):
    """Tileable fractal noise in 0..1: white noise low-passed in the FFT domain."""
    out = np.zeros((n, n), np.float32)
    amp, total = 1.0, 0.0
    fy = np.fft.fftfreq(n)[:, None]
    fx = np.fft.fftfreq(n)[None, :]
    f = np.sqrt(fx * fx + fy * fy)
    for o in range(octaves):
        s = scale_px / (2 ** o)
        spec = np.fft.fft2(rng.standard_normal((n, n)))
        spec *= np.exp(-(f * s) ** 2 * 2.0)
        layer = np.real(np.fft.ifft2(spec)).astype(np.float32)
        layer /= layer.std() + 1e-8
        out += layer * amp
        total += amp
        amp *= 0.5
    out /= total
    lo, hi = np.percentile(out, [1, 99])
    return np.clip((out - lo) / (hi - lo), 0, 1)


def blur_wrap(a, r):
    """Cheap periodic box blur (3 passes ≈ gaussian)."""
    for _ in range(3):
        for ax in (0, 1):
            acc = np.zeros_like(a)
            for d in range(-r, r + 1):
                acc += np.roll(a, d, axis=ax)
            a = acc / (2 * r + 1)
    return a


def lerp(a, b, t):
    return a + (b - a) * t


def draw_blades(img, rng, n, count, length, width, colfn, macro, density):
    """Splat `count` tapered, curved blades (vectorised, painter's order)."""
    # Rejection-sample roots by the density map.
    xs = rng.uniform(0, n, count * 2)
    ys = rng.uniform(0, n, count * 2)
    keep = rng.uniform(0, 1, xs.size) < density[ys.astype(int) % n, xs.astype(int) % n]
    xs, ys = xs[keep][:count], ys[keep][:count]
    m = xs.size
    ang = rng.uniform(0, 2 * np.pi, m)
    ln = length * rng.uniform(0.45, 1.25, m) * lerp(0.75, 1.2, macro[ys.astype(int) % n, xs.astype(int) % n])
    curve = rng.normal(0, 0.45, m)              # bend, radians over the blade
    wd = width * rng.uniform(0.7, 1.3, m)
    seeds = rng.uniform(0, 1, m)
    steps = int(max(6, length * 0.55))   # ~2 px apart: discs overlap
    for i in range(steps):
        t = i / (steps - 1)
        a = ang + curve * t
        # integrate the curve approximately: position along the bent spine
        px = xs + np.cos(ang + curve * t * 0.5) * ln * t
        py = ys + np.sin(ang + curve * t * 0.5) * ln * t
        w = wd * (1.0 - t) ** 0.7 + 0.35        # taper to a point
        col = colfn(seeds, t, xs, ys)           # (m,3)
        # side light: blades facing the light read brighter
        lit = 0.85 + 0.25 * np.cos(a - 0.8)
        col = col * lit[:, None]
        r = int(np.ceil(wd.max() * (1.0 - t) ** 0.7 + 0.35))
        for oy in range(-r, r + 1):
            for ox in range(-r, r + 1):
                inside = (ox * ox + oy * oy) <= (w * w)
                if not inside.any():
                    continue
                ix = (px[inside] + ox).astype(int) % n
                iy = (py[inside] + oy).astype(int) % n
                img[iy, ix] = col[inside]


def ps2_reduce(im, final, colors):
    """Downsample (Lanczos) and quantise to a `colors`-entry palette, no dither."""
    if final and im.width != final:
        im = im.resize((final, final), Image.LANCZOS)
    if colors:
        im = im.quantize(colors, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE).convert("RGB")
    return im


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default="assets/textures/tileable_grass.png")
    ap.add_argument("--size", type=int, default=2048)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--final", type=int, default=512,
                    help="PS2 look: downsample to this size (0 = keep --size)")
    ap.add_argument("--colors", type=int, default=256,
                    help="PS2 look: palette size, like an 8-bit CLUT texture (0 = full colour)")
    args = ap.parse_args()

    rng = np.random.default_rng(args.seed)
    out_n = args.size
    n = out_n * 2                    # supersampled
    k = n / 2048.0                   # px scale relative to a 2048 render

    # Broad fields (computed small, upsampled — they are smooth anyway).
    small = n // 4
    def field(scale, octv=4):
        f = periodic_noise(rng, small, scale * small / 512.0, octv)
        return np.kron(f, np.ones((4, 4), np.float32))
    lush = field(90)        # lush vs dry
    hue = field(40)         # blue-green vs yellow-green
    dens = field(55)        # thin vs thick cover
    fine = periodic_noise(rng, n, 6 * k, 3)

    # ---- soil ----
    soil_dark = np.array([0.20, 0.15, 0.10])
    soil_light = np.array([0.38, 0.30, 0.21])
    s = (0.55 * fine + 0.45 * field(20))[..., None]
    img = lerp(soil_dark, soil_light, s).astype(np.float32)
    # pebbles
    for _ in range(int(2500 * k * k)):
        x, y = rng.integers(0, n, 2)
        r = rng.uniform(1.5, 4.5) * k
        c = np.array([0.42, 0.39, 0.34]) * rng.uniform(0.7, 1.15)
        rr = int(np.ceil(r))
        yy, xx = np.mgrid[-rr:rr + 1, -rr:rr + 1]
        msk = xx * xx + yy * yy <= r * r
        img[(y + yy[msk]) % n, (x + xx[msk]) % n] = c

    # ---- blade colours ----
    deep = np.array([0.10, 0.20, 0.06])
    green = np.array([0.26, 0.42, 0.12])
    green_b = np.array([0.20, 0.38, 0.16])   # cooler
    yellow = np.array([0.45, 0.50, 0.18])
    straw = np.array([0.62, 0.55, 0.32])

    def make_colfn(layer_dark, dry_bias):
        def colfn(seed, t, xs, ys):
            ix, iy = xs.astype(int) % n, ys.astype(int) % n
            l = lush[iy, ix][:, None]
            h = hue[iy, ix][:, None]
            base = lerp(green_b, green, h)
            base = lerp(lerp(yellow, base, 0.35), base, l)
            # a share of dead blades, more in dry patches
            dead = (seed < (0.05 + dry_bias + 0.30 * (1 - l[:, 0]) ** 2))[:, None]
            base = np.where(dead, straw * lerp(0.75, 1.1, seed[:, None] * 8 % 1), base)
            # per-blade value variation
            base = base * lerp(0.75, 1.2, (seed[:, None] * 13.7) % 1)
            # root darker, tip lighter
            shade = lerp(0.55, 1.1, t ** 0.8)
            return np.clip(lerp(deep, base, layer_dark) * shade, 0, 1)
        return colfn

    cover = np.clip(0.55 + 0.6 * (dens - 0.5), 0.25, 1.0)
    base_count = int(1_300_000 * k * k)
    layers = [  # (share of count, length, width, layer brightness, dry bias)
        (0.30, 26, 1.6, 0.45, 0.00),
        (0.28, 30, 1.6, 0.65, 0.02),
        (0.24, 34, 1.5, 0.85, 0.03),
        (0.18, 38, 1.4, 1.00, 0.05),
    ]
    for share, length, width, dark, dry in layers:
        draw_blades(img, rng, n, int(base_count * share), length * k, width * k,
                    make_colfn(dark, dry), lush, cover)

    # small clover / weed clusters
    for _ in range(int(140 * k * k)):
        cx, cy = rng.uniform(0, n, 2)
        for _ in range(rng.integers(4, 12)):
            x = cx + rng.normal(0, 14 * k)
            y = cy + rng.normal(0, 14 * k)
            for li in range(3):
                a = li * 2.094 + rng.uniform(0, 1)
                lx, ly = x + np.cos(a) * 3.2 * k, y + np.sin(a) * 3.2 * k
                r = 3.0 * k
                rr = int(np.ceil(r))
                yy, xx = np.mgrid[-rr:rr + 1, -rr:rr + 1]
                msk = xx * xx + yy * yy <= r * r
                c = np.array([0.22, 0.40, 0.14]) * rng.uniform(0.85, 1.15)
                img[(int(ly) + yy[msk]) % n, (int(lx) + xx[msk]) % n] = c

    # ---- ambient occlusion: dark where cover is thick, lifted on exposed tips ----
    lum = img.mean(axis=2)
    ao = blur_wrap(lum, int(5 * k))
    img *= np.clip(0.75 + 0.6 * (lum - ao), 0.6, 1.15)[..., None]
    # macro value variation so the 66 m tile does not read as flat
    img *= lerp(0.85, 1.08, field(120, 3))[..., None]

    # ---- downsample 2x (anti-alias) and save ----
    img = img.reshape(out_n, 2, out_n, 2, 3).mean(axis=(1, 3))
    # Match the old stylised texture's mean colour: grass.gdshader takes the
    # blades' root colour from this ground and WorldShaders tints it, both
    # tuned to that palette.
    img = img * (TARGET_MEAN / img.reshape(-1, 3).mean(0))
    img = np.clip(img, 0, 1)
    im = ps2_reduce(Image.fromarray((img * 255 + 0.5).astype(np.uint8), "RGB"), args.final, args.colors)
    im.save(args.out, optimize=True)
    print("wrote", args.out, im.width)


if __name__ == "__main__":
    main()
