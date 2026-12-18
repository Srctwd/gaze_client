#!/usr/bin/env python3
"""Grass blade detail atlas for world/grass.gdshader.

    python3 tools/textures/make_grass_blade.py [out.png] [--seed 3]

VARIANTS blades side by side (columns), each one column wide: x = across
the blade (0..1), y = along it (top row = tip, bottom = root). The shader
multiplies it over its own root->tip colour gradient, so it holds *detail*,
not colour: RGB 128 = leave the colour as is, so the texture's mean stays
neutral and the field's overall palette is unchanged. It adds a lighter
midrib, fine parallel veins, darker edges, faint mottling, and on some
variants a dry yellow / brown tip. Only numpy + Pillow.
"""
import argparse
import numpy as np
from PIL import Image

VARIANTS = 8
W, H = 32, 256          # per blade


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default="assets/textures/grass_blade.png")
    ap.add_argument("--seed", type=int, default=3)
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)

    x = (np.arange(W) + 0.5) / W                 # across 0..1
    y = 1.0 - (np.arange(H) + 0.5) / H           # along: 0 root .. 1 tip
    X, Y = np.meshgrid(x, y)
    a = np.abs(X - 0.5) * 2.0                    # 0 spine .. 1 edge

    cols = []
    for v in range(VARIANTS):
        m = np.ones((H, W, 3), np.float32)
        # midrib: a lighter (slightly yellower) line down the spine, fading at the tip
        rib = np.exp(-(a / 0.12) ** 2) * (1.0 - Y ** 3)
        m *= 1.0 + rib[..., None] * np.array([0.22, 0.18, 0.05])
        # parallel veins
        nv = rng.integers(3, 6)
        vein = 0.5 + 0.5 * np.cos(a * np.pi * nv + rng.uniform(0, 6))
        m *= (1.0 - 0.07 * vein)[..., None]
        # darker edges (the blade curls away from the light)
        m *= (1.0 - 0.30 * a ** 2.5)[..., None]
        # mottling along the length
        mot = np.convolve(rng.standard_normal(H + 48), np.ones(48) / 48, "same")[24:H + 24]
        m *= (1.0 + 0.06 * mot / (np.abs(mot).max() + 1e-6))[:, None, None]
        # a few tiny specks
        for _ in range(rng.integers(0, 6)):
            sy, sx = rng.integers(0, H), rng.integers(2, W - 2)
            m[max(0, sy - 2):sy + 2, sx - 1:sx + 2] *= np.array([0.82, 0.80, 0.85])
        # dry tip on some blades: yellow then brown toward the point
        dry = [0.0, 0.0, 0.0, 0.35, 0.5, 0.0, 0.7, 0.25][v]
        if dry > 0:
            start = 1.0 - dry * 0.45
            t = np.clip((Y - start) / (1.0 - start), 0, 1) ** 1.3
            yellow = np.array([1.30, 1.05, 0.95])
            brown = np.array([1.15, 0.78, 0.80])
            tint = np.where((t > 0.6)[..., None],
                            yellow + (brown - yellow) * ((t - 0.6) / 0.4)[..., None],
                            1.0 + (yellow - 1.0) * (t / 0.6)[..., None])
            m *= tint
        # root a touch darker in the texture too (sheath)
        m *= (0.88 + 0.12 * np.clip(Y / 0.12, 0, 1))[..., None]
        # neutral mean, then encode: 128 = ×1
        m /= m.reshape(-1, 3).mean(0)
        cols.append(m)
    atlas = np.concatenate(cols, axis=1)
    enc = np.clip(atlas * 0.5, 0, 1)
    Image.fromarray((enc * 255 + 0.5).astype(np.uint8), "RGB").save(args.out)
    print("wrote", args.out, atlas.shape[1], "x", atlas.shape[0])


if __name__ == "__main__":
    main()
