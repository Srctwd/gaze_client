#!/usr/bin/env python3
"""Smooth the seabed cliffs along the sea's chunk borders.

The sea (water rects at y=-0.1, z -64..0) sat on chunks whose borders didn't
match: along x=0 the west chunk's seabed dropped from a ridge at ~+1 m to
-5..-8 m within 3 m, and along z=0 (x<0) a +2.8 m ridge fell to -8 m. With the
depth-tinted water those showed as dead-straight lines (colour step + foam).

Each border gets a band of +-BAND metres rebuilt as a smoothstep slope between
the untouched heights at the band's edges, per row. z=0 is only rebuilt on the
sea side (z<0, over BAND_Z): the land north of it is left alone, the slope
starts from the border row.

Patches the h1 floats in place, so every other byte stays as it was (gwl.save
doesn't round-trip GWLA files with 3-layer type-3/4 chunks).

    python3 smooth_seabed.py ../world.bin village.bin
"""
import struct, sys, math

BAND = 10.0          # metres either side of the x=0 border
BAND_Z = 20.0        # metres on the sea side of z=0 (deeper there: -10 m)
SEA_Z = (-64.0, 0.0) # the sea rects' z range
SEA_X = (-64.0, 128.0)


def load(path):
    b = bytearray(open(path, 'rb').read())
    magic, cc, cx, cz = struct.unpack_from('<IIII', b, 0)
    assert magic == 0x47574C41, hex(magic)
    cs, = struct.unpack_from('<f', b, 16)
    ox, oz = (v - (1 << 32) if v >= 1 << 31 else v for v in struct.unpack_from('<II', b, 20))
    offs = []
    for k in range(cx * cz):
        t, bi, o = struct.unpack_from('<BBI', b, 36 + k * 6)
        offs.append(o)
    return dict(b=b, cc=cc, cx=cx, cz=cz, cs=cs, cw=cc * cs, ox=ox * cc * cs, oz=oz * cc * cs, offs=offs)


def grid(W):
    """Global (cx*cc+1)^2 height grid from the chunks' h1."""
    cc, cx, cz = W['cc'], W['cx'], W['cz']
    n = cc + 1
    G = [[0.0] * (cx * cc + 1) for _ in range(cz * cc + 1)]
    for j in range(cz):
        for i in range(cx):
            o = W['offs'][j * cx + i]
            h = struct.unpack_from('<%df' % (n * n), W['b'], o)
            for lz in range(n):
                row = G[j * cc + lz]
                for lx in range(n):
                    row[i * cc + lx] = h[lz * n + lx]
    return G


def write(W, G):
    cc, cx, cz = W['cc'], W['cx'], W['cz']
    n = cc + 1
    for j in range(cz):
        for i in range(cx):
            o = W['offs'][j * cx + i]
            vals = [G[j * cc + lz][i * cc + lx] for lz in range(n) for lx in range(n)]
            struct.pack_into('<%df' % (n * n), W['b'], o, *vals)


def smoothstep(t):
    t = min(max(t, 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)


def smooth(W, G):
    cs, ox, oz = W['cs'], W['ox'], W['oz']
    gx = lambda x: int(round((x - ox) / cs))
    gz = lambda z: int(round((z - oz) / cs))
    b = int(round(BAND / cs))
    changed = 0

    # x = 0 border, across the whole sea (both sides).
    c = gx(0.0)
    for zi in range(gz(SEA_Z[0]), gz(SEA_Z[1]) + 1):
        row = G[zi]
        a, e = row[c - b], row[c + b]
        for k in range(-b + 1, b):
            new = a + (e - a) * smoothstep((k + b) / (2 * b))
            if abs(row[c + k] - new) > 1e-4: changed += 1
            row[c + k] = new

    # z = 0 border, west of x=0 (the east side is beach, no cliff): only the
    # sea side, sloping from the border row down to the band's edge.
    r = gz(0.0)
    bz = int(round(BAND_Z / cs))
    for xi in range(gx(SEA_X[0]), gx(0.0) - b + 1):
        top, bot = G[r][xi], G[r - bz][xi]
        for k in range(1, bz):
            new = top + (bot - top) * smoothstep(k / bz)
            if abs(G[r - k][xi] - new) > 1e-4: changed += 1
            G[r - k][xi] = new
    # Corner: blend the z-band's columns into the already smoothed x-band.
    for xi in range(gx(0.0) - b + 1, gx(0.0)):
        w = smoothstep((gx(0.0) - xi) / b)   # 1 at the x-band's west edge, 0 at x=0
        top, bot = G[r][xi], G[r - bz][xi]
        for k in range(1, bz):
            new = top + (bot - top) * smoothstep(k / bz)
            G[r - k][xi] = G[r - k][xi] * (1 - w) + new * w
    return changed


if __name__ == '__main__':
    src = sys.argv[1]
    W = load(src)
    G = grid(W)
    # Refuse a second pass: the x=0 ridge (+1.6 m at z=-62) is gone after one.
    probe = G[int(round((-62 - W['oz']) / W['cs']))][int(round((1.5 - W['ox']) / W['cs']))]
    if probe < 1.0:
        sys.exit('seabed already smoothed (probe %.2f)' % probe)
    print('changed vertices:', smooth(W, G))
    write(W, G)
    for out in sys.argv[1:]:
        open(out, 'wb').write(W['b'])
        print('wrote', out)
