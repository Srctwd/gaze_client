#!/usr/bin/env python3
"""Talent tree icons (32x32, res://assets/ui/talent_icons/<key>.png).

Built from the user's own pixel sprites (source/Item_Canvas.png and
source/equip_canvas.png: a 15x15 grid of 30 px cells, rows = material /
element, columns = weapon type) plus small hand-drawn symbols below, in the
palettes of the existing hand-made icons (the element books, Flames).

    tools/icons/make_talent_icons.py            # writes icons that are missing
    tools/icons/make_talent_icons.py --force    # rewrites every icon made here
    tools/icons/make_talent_icons.py --sheet out.png   # + a preview sheet

Hand-made icons (the books, Flames, Swiftness, ...) are never overwritten:
only keys in ICONS are written, and those without a file unless --force."""
import json, os, sys
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(os.path.dirname(HERE))
OUT_DIR = os.environ.get("ICON_OUT", os.path.join(PROJECT, "assets", "ui", "talent_icons"))
S = 32


def hexc(h):
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), 255)


# Element palettes, taken from the existing books (dark, mid, light, hi).
PAL = {
    "fire":      {"d": "#8e0102", "m": "#ff3f00", "l": "#ffff00", "h": "#ffffff", "r": "#ff0000", "k": "#5a0000"},
    "water":     {"d": "#095390", "m": "#2793f4", "l": "#94d4ff", "h": "#ffffff", "k": "#04294a"},
    "wind":      {"d": "#34806c", "m": "#60c4aa", "l": "#b4ecdc", "h": "#ebfffa", "k": "#1c4a3e"},
    "lightning": {"d": "#967606", "m": "#e8be14", "l": "#fae278", "h": "#ffffff", "k": "#5a4604"},
    "poison":    {"d": "#26600e", "m": "#46a01e", "l": "#a0dc6e", "h": "#c8ff78", "k": "#123008", "p": "#963cbe"},
    "void":      {"d": "#280842", "m": "#4e1878", "l": "#a06ec8", "h": "#e6d2ff", "k": "#14001e"},
    "arcane":    {"d": "#0a0f8c", "m": "#0517ff", "l": "#838cff", "h": "#ffffff", "k": "#05084a"},
}
GOLD = {"d": "#967606", "m": "#e8be14", "l": "#fae278", "h": "#ffffff", "r": "#d80204", "b": "#2793f4", "g": "#46a01e"}
STEEL = {"d": "#272727", "m": "#5a6470", "l": "#aab4be", "h": "#f5f5fa"}
WOOD = {"d": "#3b1509", "m": "#762911", "l": "#b4643c", "h": "#e6a070"}
TARGET = {"r": "#d80204", "w": "#f5f5fa", "d": "#8e0102"}


def art(rows, pal):
    """ASCII pixel art -> RGBA image. '.' = clear, other chars index `pal`."""
    h, w = len(rows), max(len(r) for r in rows)
    im = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    for y, row in enumerate(rows):
        for x, ch in enumerate(row):
            if ch != "." and ch != " ":
                im.putpixel((x, y), hexc(pal[ch]))
    return im


# ---------------------------------------------------------------- symbols
# Big symbols (~11-13 px, like Flames) for "+x% damage" and masteries.

SYM = {
"water": [
    ".....d.....",
    ".....d.....",
    "....dmd....",
    "....dmd....",
    "...dmmmd...",
    "...dmmmd...",
    "..dmmmmmd..",
    ".dmlmmmmmd.",
    ".dmhlmmmmd.",
    ".dmlmmmmmd.",
    ".dmmmmmmmd.",
    "..dmmmmmd..",
    "...ddddd...",
],
"lightning": [
    "......kkkk",
    ".....kllk.",
    "....kllk..",
    "...klmk...",
    "..klmmkkkk",
    ".kmmmmmmk.",
    ".kkkkmmk..",
    "....kmk...",
    "...kmk....",
    "...kmk....",
    "..kmk.....",
    "..kk......",
],
"wind": [
    ".......ddd...",
    "......d...d..",
    "..........d..",
    ".mmmmmmmmmd..",
    ".............",
    "llllllllllll.",
    "............l",
    ".mmmmmmm....l",
    "........m.ll.",
    "...ddd..m....",
    "..d...dm.....",
    "......d......",
    "mmmmmm.......",
],
"void": [
    "....dddd....",
    "..ddmmmmdd..",
    ".dmmllmmmmd.",
    ".dmlkkkkmmd.",
    "dmlkkkkkkmmd",
    "dmlkkkkkkkmd",
    "dmmkkkkkklmd",
    "dmmkkkkkklmd",
    ".dmmkkkklmd.",
    ".dmmmmllmmd.",
    "..ddmmmmdd..",
    "....dddd....",
],
"poison": [
    "....d...l..",
    "...dmd.lhl.",
    "...dmd..l..",
    "..dmmmd....",
    "..dmmmd..l.",
    ".dmmmmmd...",
    "dmlmmmmmd..",
    "dmhlmmmmd..",
    "dmlmmmmmd..",
    "dmmmmmmmd..",
    ".dmmmmmd...",
    "..ddddd....",
],
"arcane": [
    "......h......",
    "......l......",
    ".....dld.....",
    ".....dld.....",
    "....dmlmd....",
    "..ddmlhlmdd..",
    "hllllhhhllllh",
    "..ddmlhlmdd..",
    "....dmlmd....",
    ".....dld.....",
    ".....dld.....",
    "......l......",
    "......h......",
],
"fire": [   # the hand-made Flames icon's shape
    "......r......",
    ".....rr......",
    "....rrrr.....",
    "....rrrrr....",
    "....rrmrrr...",
    "...rrrmmrrr..",
    "..rrrmmlmrr..",
    "..rrmmllmrr..",
    "..rrmllhlmr..",
    "...rmlhhlr...",
    "....rmllr....",
    ".....rrr.....",
],
}

# Small symbols (7 px) for ward shields, blade corners and the triangle.
MINI = {
"water":     ["...d...", "..dmd..", ".dmmmd.", "dmlmmmd", "dmhmmmd", ".dmmmd.", "..ddd.."],
"lightning": ["...kkk.", "..klk..", ".klk...", "kmmmmk.", "..kmk..", ".kmk...", ".kk...."],
"wind":      ["..ddd..", ".....d.", "mmmmmd.", ".......", "lllll..", ".....l.", "mmmml.."],
"void":      ["..ddd..", ".dmmmd.", "dmkkkld", "dmkkkld", "dlkkkmd", ".dmmmd.", "..ddd.."],
"poison":    ["...d...", "..dmd.l", ".dmmmd.", "dmlmmmd", "dmhmmmd", ".dmmmd.", "..ddd.."],
"arcane":    ["...h...", "...l...", "..dld..", "hllhllh", "..dld..", "...l...", "...h..."],
"fire":      ["...r...", "..rr...", "..rmr..", ".rmmlr.", ".rmlhr.", ".rmlmr.", "..rrr.."],
}

SHIELD = [  # face 'f', rim steel; 15 x 17
    ".ddddddddddddd.",
    "dllllllllllllld",
    "dlffffffffffffd",
    "dlffffffffffffd",
    "dlffffffffffffd",
    "dlffffffffffffd",
    "dlffffffffffffd",
    "dlffffffffffffd",
    "dlffffffffffffd",
    ".dlffffffffffd.",
    ".dlffffffffffd.",
    "..dlffffffffd..",
    "..dlffffffffd..",
    "...dlffffffd...",
    "....dlffffd....",
    ".....dlffd.....",
    "......dd.......",
]

TARGET_ART = [
    "....ddddd....",
    "..ddrrrrrdd..",
    ".drrwwwwwrrd.",
    ".drwwrrrwwrd.",
    "drwwrrrrrwwrd",
    "drwrrwwwrrwrd",
    "drwrrwrwrrwrd",
    "drwrrwwwrrwrd",
    "drwwrrrrrwwrd",
    ".drwwrrrwwrd.",
    ".drrwwwwwrrd.",
    "..ddrrrrrdd..",
    "....ddddd....",
]

FOOTPRINT = [  # boot sole, 5 x 10
    ".ddd.",
    "dmmmd",
    "dmmmd",
    "dmmmd",
    ".dmd.",
    "..d..",
    ".ddd.",
    "dmmmd",
    "dmmmd",
    ".ddd.",
]

FEATHER = [
    "........h",
    ".......hl",
    "......hll",
    ".....hlld",
    "....hlld.",
    "...hlld..",
    "..hlld...",
    "..lld....",
    ".dd......",
    "d........",
]

HOOK = [  # grappling hook (steel, 3 prongs) on a twisted rope (wood)
    "d....d....d",
    "ld...l...dl",
    "ld...l...dl",
    "ld...l...dl",
    ".ld..l..dl.",
    "..lddlddl..",
    "...lllll...",
    ".....d.....",
    ".....h.....",
    "....mh.....",
    "....hm.....",
    ".....mh....",
    ".....hm....",
    "....mh.....",
    "....hm.....",
    "...mh......",
    "...hm......",
    "....mh.....",
]

MOTION = ["hh.", "...", ".hh", "...", "hh."]  # speed lines beside a print

BURST = [
    "..y...y..",
    "...y.y...",
    "y...h...y",
    ".y.hhh.y.",
    "...hhh...",
    ".y.hhh.y.",
    "y...h...y",
    "...y.y...",
    "..y...y..",
]

SPARK = ["..h..", ".hlh.", "hlhlh", ".hlh.", "..h.."]

DASHES = ["ww....ww..", "..........", ".www...ww.", "..........", "ww...www.."]

# ---------------------------------------------------------------- user sprites

_canvas_cache = {}


def cell(canvas, r, c):
    """One 30x30 cell of a source canvas (white = clear), trimmed."""
    if canvas not in _canvas_cache:
        _canvas_cache[canvas] = Image.open(os.path.join(HERE, "source", canvas + ".png")).convert("RGBA")
    im = _canvas_cache[canvas].crop((1 + c * 33, 1 + r * 33, 31 + c * 33, 31 + r * 33))
    px = im.load()
    for y in range(im.height):
        for x in range(im.width):
            if px[x, y][:3] == (255, 255, 255):
                px[x, y] = (0, 0, 0, 0)
    return im.crop(im.getbbox())


def item(r, c): return cell("Item_Canvas", r, c)
def equip(r, c): return cell("equip_canvas", r, c)


def mirror(im): return im.transpose(Image.FLIP_LEFT_RIGHT)


def recolor(im, pal):
    """Maps a grey/steel sprite onto an element palette by brightness."""
    ramp = [hexc(pal[k]) for k in ("k", "d", "m", "l", "h") if k in pal]
    out = im.copy(); px = out.load()
    for y in range(out.height):
        for x in range(out.width):
            p = px[x, y]
            if p[3] == 0: continue
            lum = (0.3 * p[0] + 0.59 * p[1] + 0.11 * p[2]) / 255.0
            px[x, y] = ramp[min(len(ramp) - 1, int(lum * len(ramp)))]
    return out


def outline(im, color="#14141a"):
    """1 px dark outline around a symbol so it reads on any frame colour."""
    w, h = im.size
    out = Image.new("RGBA", (w + 2, h + 2), (0, 0, 0, 0))
    src = im.load(); dst = out.load(); col = hexc(color)
    for y in range(h):
        for x in range(w):
            if src[x, y][3]:
                for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                    dst[x + 1 + dx, y + 1 + dy] = col
    out.alpha_composite(im, (1, 1))
    return out


# ---------------------------------------------------------------- composition

class Icon:
    def __init__(self):
        self.im = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    def put(self, sprite, cx, cy):
        """Pastes `sprite` centred on (cx, cy)."""
        self.im.alpha_composite(sprite, (int(round(cx - sprite.width / 2)), int(round(cy - sprite.height / 2))))
        return self

    def trim_center(self):
        bb = self.im.getbbox()
        if not bb: return self.im
        content = self.im.crop(bb)
        out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        out.alpha_composite(content, ((S - content.width) // 2, (S - content.height) // 2))
        return out


def sym(el): return art(SYM[el], PAL[el])
def mini(el): return art(MINI[el], PAL[el])


def damage(el):            # "+3% <element> damage": the element's symbol, like Flames
    return Icon().put(sym(el), 16, 16).trim_center()


def ward(el):              # "+4 <element> resistance": steel-rimmed shield in the element's colour
    pal = dict(STEEL, f=PAL[el]["d"])
    sh = art(SHIELD, pal)
    ic = Icon().put(sh, 16, 16)
    return ic.put(outline(mini(el), PAL[el]["k"]), 16, 15).trim_center()


# The user's elemental swords (Item_Canvas column 1); wind/lightning are recoloured iron.
BLADES = {"fire": (8, 1), "water": (9, 1), "poison": (11, 1), "void": (12, 1), "arcane": (2, 1)}


def blade(el):
    if el in BLADES:
        return item(*BLADES[el])
    return recolor(item(1, 1), PAL[el])


def edge(el):              # "weapon hits deal +2 <element> damage": elemental sword + symbol
    ic = Icon().put(blade(el), 14, 16)
    return ic.put(outline(mini(el), PAL[el]["k"]), 22, 22).trim_center()


def medal(el, size=19):
    """Round medallion: gold rim (lit top-left) around the element's darkest colour."""
    im = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    c = (size - 1) / 2.0
    for y in range(size):
        for x in range(size):
            d = ((x - c) ** 2 + (y - c) ** 2) ** 0.5
            if d > c + 0.3: continue
            if d > c - 0.7:   col = GOLD["d"]
            elif d > c - 1.7: col = GOLD["l"] if (x + y) < size - 1 else GOLD["m"]
            elif d > c - 2.7: col = GOLD["d"]
            else:             col = PAL[el]["k"]
            im.putpixel((x, y), hexc(col))
    return im


def mastery(el):           # "<element> mastery": the symbol on a gold-rimmed medallion
    m = medal(el, 21)
    m.alpha_composite(sym(el), ((21 - sym(el).width) // 2, (21 - sym(el).height) // 2))
    return Icon().put(m, 16, 16).trim_center()


def weapon_mastery():
    return Icon().put(item(1, 1), 16, 16).put(mirror(item(1, 11)), 16, 16).trim_center()


def grand_mastery():       # blade and arcane arts
    ic = Icon().put(item(1, 1), 16, 16).put(mirror(item(2, 3)), 16, 16)
    return ic.put(art(SPARK, PAL["arcane"]), 24, 9).trim_center()


def elemental_mastery():   # fire, water and lightning
    ic = Icon().put(sym("fire"), 16, 10).put(sym("water"), 9, 21)
    return ic.put(sym("lightning"), 23, 21).trim_center()


def titans_grip():         # a two-hander in each hand
    return Icon().put(item(3, 4), 16, 16).put(mirror(item(3, 4)), 16, 16).trim_center()


def power_shots():
    ic = Icon().put(item(1, 8), 12, 16).put(item(1, 7), 16, 16)
    return ic.put(art(BURST, dict(GOLD, y=GOLD["m"])), 23, 9).trim_center()


def arcane_arrow():
    ic = Icon().put(recolor(item(1, 7), PAL["arcane"]), 16, 16)
    ic.put(art(SPARK, PAL["arcane"]), 9, 22).put(art(SPARK, PAL["arcane"]), 23, 9)
    return ic.trim_center()


def sharpshooter():
    return Icon().put(art(TARGET_ART, TARGET), 15, 17).put(item(1, 7), 19, 13).trim_center()


def long_shot():
    ic = Icon().put(item(1, 7), 20, 12)
    return ic.put(art(DASHES, {"w": STEEL["l"]}), 10, 22).trim_center()


def shield_training():
    return Icon().put(mirror(item(1, 1)), 18, 14).put(item(2, 11), 13, 18).trim_center()


def toughness(): return Icon().put(equip(0, 4), 16, 16).trim_center()       # leather armour


def iron_skin():
    ic = Icon().put(equip(0, 6), 16, 16)
    return ic.put(art(SPARK, STEEL), 22, 9).trim_center()


def footwork():
    fp = art(FOOTPRINT, {"d": WOOD["d"], "m": WOOD["l"]})
    ic = Icon().put(fp, 13, 20).put(fp, 20, 11)
    mo = art(MOTION, {"h": STEEL["l"]})
    return ic.put(mo, 8, 20).put(mo, 15, 11).trim_center()


def light_feet():          # thief: soft, quiet steps
    fp = art(FOOTPRINT, {"d": STEEL["m"], "m": STEEL["l"]})
    ic = Icon().put(fp, 10, 21).put(fp, 17, 13)
    return ic.put(art(FEATHER, STEEL), 23, 21).trim_center()


def climb():
    return Icon().put(art(HOOK, dict(STEEL, m=WOOD["m"], h=WOOD["h"])), 16, 16).trim_center()


ICONS = {
    "Waters": lambda: damage("water"), "Voids": lambda: damage("void"), "Gusts": lambda: damage("wind"),
    "Sparks": lambda: damage("lightning"), "Venoms": lambda: damage("poison"), "Arcana": lambda: damage("arcane"),
    "FireWard": lambda: ward("fire"), "WaterWard": lambda: ward("water"), "WindWard": lambda: ward("wind"),
    "LightningWard": lambda: ward("lightning"), "PoisonWard": lambda: ward("poison"),
    "VoidWard": lambda: ward("void"), "ArcaneWard": lambda: ward("arcane"),
    "BurningBlade": lambda: edge("fire"), "TidalEdge": lambda: edge("water"), "GaleStrikes": lambda: edge("wind"),
    "ChargedStrikes": lambda: edge("lightning"), "ToxicEdge": lambda: edge("poison"),
    "VoidEdge": lambda: edge("void"), "ArcaneEdge": lambda: edge("arcane"),
    "FireMastery": lambda: mastery("fire"), "WaterMastery": lambda: mastery("water"),
    "WindMastery": lambda: mastery("wind"), "LightningMastery": lambda: mastery("lightning"),
    "PoisonMastery": lambda: mastery("poison"), "VoidMastery": lambda: mastery("void"),
    "ArcaneMastery": lambda: mastery("arcane"),
    "WeaponMastery": weapon_mastery, "GrandMastery": grand_mastery, "ElementalMastery": elemental_mastery,
    "TitansGrip": titans_grip, "PowerShots": power_shots, "ArcaneArrow": arcane_arrow,
    "Sharpshooter": sharpshooter, "LongShot": long_shot, "ShieldTraining": shield_training,
    "Toughness": toughness, "IronSkin": iron_skin, "Footwork": footwork, "LightFeet": light_feet,
    "Climb": climb,
}


def main():
    force = "--force" in sys.argv
    keys = [t["key"] for t in json.load(open(os.path.join(PROJECT, "talents.json")))]
    written, missing = [], []
    for key in keys:
        path = os.path.join(OUT_DIR, key + ".png")
        if key not in ICONS:
            if not os.path.exists(path): missing.append(key)
            continue
        if os.path.exists(path) and not force:
            continue
        ICONS[key]().save(path)
        written.append(key)
    print("wrote %d icon(s): %s" % (len(written), " ".join(written)))
    if missing: print("still without an icon:", " ".join(missing))
    if "--sheet" in sys.argv:
        out = sys.argv[sys.argv.index("--sheet") + 1]
        names = [k for k in keys if os.path.exists(os.path.join(OUT_DIR, k + ".png"))]
        cols = 10; z = 3
        sheet = Image.new("RGBA", (cols * S * z, ((len(names) + cols - 1) // cols) * S * z), (34, 30, 40, 255))
        for i, k in enumerate(names):
            ic = Image.open(os.path.join(OUT_DIR, k + ".png")).convert("RGBA").resize((S * z, S * z), Image.NEAREST)
            sheet.alpha_composite(ic, ((i % cols) * S * z, (i // cols) * S * z))
        sheet.save(out)


if __name__ == "__main__":
    main()
