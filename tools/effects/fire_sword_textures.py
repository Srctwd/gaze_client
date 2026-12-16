#!/usr/bin/env python3
"""Textures for the Fire Sword's flame blade (assets/effects/fire_sword/).

  flame_circle.png    32x32  round blob; no direction.
  flame_crescent.png  32x32  half moon; the shader gives each particle a
                  random rotation, so it has no direction either.
                  Both: R = density (1 in the heart, 0 at the rim), A =
                  coverage. The shader warps it with noise, erodes it with
                  age and bands it into the reference's red rim / orange
                  body / yellow heart, so it is grey, not coloured.
                  Quantised to 8 levels: pixel-art steps, like the sprite.
  flame_noise.png 64x64  tiling value noise, R and G independent, used as
                  a scrolling UV offset.

Run: python3 tools/effects/fire_sword_textures.py
"""
import math
import os

import numpy as np
from PIL import Image

OUT = os.path.join(os.path.dirname(__file__), "..", "..", "assets", "effects", "fire_sword")


def _quantise(d):
    return round(max(0.0, min(1.0, d)) * 7) / 7      # 8 levels: pixel-art steps


def flame_circle(n=32):
    """Round blob, densest in the middle: no direction, so stacked circles
    build the flame shape from the emitters alone."""
    img = np.zeros((n, n, 4), np.uint8)
    for y in range(n):
        for x in range(n):
            u, v = (x + 0.5) / n * 2 - 1, (y + 0.5) / n * 2 - 1
            r = math.hypot(u, v)
            if r >= 0.9:
                continue
            d = _quantise((1 - r / 0.9) * 1.3)
            img[y, x] = (int(d * 255),) * 3 + (255,)
    return Image.fromarray(img, "RGBA")


def flame_crescent(n=32):
    """Half moon: a disc with an offset disc bitten out. The shader turns it
    to a random angle per particle, so it has no overall direction."""
    img = np.zeros((n, n, 4), np.uint8)
    for y in range(n):
        for x in range(n):
            u, v = (x + 0.5) / n * 2 - 1, (y + 0.5) / n * 2 - 1
            outer = 0.9 - math.hypot(u, v)
            inner = math.hypot(u - 0.38, v) - 0.62
            if outer <= 0 or inner <= 0:
                continue
            d = _quantise(min(outer, inner) / 0.22)
            img[y, x] = (int(d * 255),) * 3 + (255,)
    return Image.fromarray(img, "RGBA")


def value_noise(n=64, cells=8, octaves=3, seed=7):
    rng = np.random.default_rng(seed)
    out = np.zeros((n, n))
    amp, total = 1.0, 0.0
    for o in range(octaves):
        c = cells * 2 ** o
        grid = rng.random((c, c))
        ys, xs = np.mgrid[0:n, 0:n] * (c / n)
        x0, y0 = xs.astype(int), ys.astype(int)
        fx, fy = xs - x0, ys - y0
        sx, sy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
        x1, y1 = (x0 + 1) % c, (y0 + 1) % c   # wraps: the texture tiles
        top = grid[y0, x0] * (1 - sx) + grid[y0, x1] * sx
        bot = grid[y1, x0] * (1 - sx) + grid[y1, x1] * sx
        out += amp * (top * (1 - sy) + bot * sy)
        total += amp
        amp *= 0.5
    out /= total
    out = (out - out.min()) / (out.max() - out.min())
    return out


def flame_noise(n=64):
    r, g = value_noise(n, seed=7), value_noise(n, seed=19)
    img = np.zeros((n, n, 4), np.uint8)
    img[..., 0] = (r * 255).astype(np.uint8)
    img[..., 1] = (g * 255).astype(np.uint8)
    img[..., 3] = 255
    return Image.fromarray(img, "RGBA")


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    flame_circle().save(os.path.join(OUT, "flame_circle.png"))
    flame_crescent().save(os.path.join(OUT, "flame_crescent.png"))
    flame_noise().save(os.path.join(OUT, "flame_noise.png"))
    print("wrote", os.path.normpath(OUT))
