"""PS2-style painted fur for TrollFromHuman: 128 px, tileable both ways.

    python3 -I tools/blender/troll/make_fur_texture.py [out.png]

Strands run DOWN the image (root at the top, lighter tip at the bottom), so
UVs whose v grows upward make the hair hang down. Painted in a light warm
brown: the materials tint it (Skin = main red-brown, FurDark, FurLight) as a
multiply in linear space.
"""
import math
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFilter

N = 128
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    os.path.dirname(__file__), "..", "..", "..", "assets", "monsters", "troll", "textures", "troll_fur.png")

rng = random.Random(11)
BASE = (178, 112, 70)
DARK = (92, 50, 28)
TIP = (236, 182, 128)


def mix(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


img = Image.new("RGB", (N, N), BASE)
d = ImageDraw.Draw(img)


def wrap(draw_fn):
    for ox in (-N, 0, N):
        for oy in (-N, 0, N):
            draw_fn(ox, oy)


# Darker clumps: soft blotches where the hair parts.
for _ in range(26):
    cx, cy = rng.uniform(0, N), rng.uniform(0, N)
    rx, ry = rng.uniform(4, 9), rng.uniform(8, 18)
    col = mix(BASE, DARK, rng.uniform(0.35, 0.7))
    wrap(lambda ox, oy: d.ellipse([cx + ox - rx, cy + oy - ry, cx + ox + rx, cy + oy + ry], fill=col))
img = img.filter(ImageFilter.GaussianBlur(2.2))
d = ImageDraw.Draw(img)

# Strands: short curved strokes, dark at the root, light at the tip.
for layer, (count, shade) in enumerate(((420, 0.55), (360, 0.0), (220, -0.4))):
    for _ in range(count):
        x0, y0 = rng.uniform(0, N), rng.uniform(0, N)
        length = rng.uniform(8, 18)
        bend = rng.uniform(-3.5, 3.5)
        width = 1 if rng.random() < 0.75 else 2
        segs = 5
        pts = [(x0 + bend * math.sin(math.pi * 0.5 * i / segs) , y0 + length * i / segs) for i in range(segs + 1)]
        for i in range(segs):
            t = i / segs
            if shade > 0:
                col = mix(BASE, DARK, shade * (1 - t * 0.6))
            elif shade == 0:
                col = mix(mix(BASE, DARK, 0.25), TIP, t * 0.7)
            else:
                col = mix(BASE, TIP, 0.5 + 0.5 * t)
            a, b = pts[i], pts[i + 1]
            wrap(lambda ox, oy: d.line([a[0] + ox, a[1] + oy, b[0] + ox, b[1] + oy], fill=col, width=width))

os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
img.save(OUT)
print("wrote", os.path.abspath(OUT))
