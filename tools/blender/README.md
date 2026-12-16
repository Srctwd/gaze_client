# Blender → Godot asset pipeline (`gzb`)

One command takes an asset from a Python generator (or a hand-made `.blend`) to
a game-ready model: `.blend` source, `.glb` in its asset folder (e.g. `res://assets/items/models/`), a
preview render, a forced Godot import (so the PS2 import plugin runs) and, for
items, the `res://assets/items/<Name>.tscn` prefab.

```
tools/blender/gzb.py list                         # generators + built/prefab state
tools/blender/gzb.py build quiver fire_sword      # or: build --all
tools/blender/gzb.py export ~/…/blend/Foo.blend res://assets/props/foo/foo.glb
tools/blender/gzb.py stats assets/nature/trees/tree04.glb
```

Flags: `--no-import` skips the Godot step (fast iteration on shape),
`--force-prefab` overwrites an existing prefab. By default a prefab is never
overwritten, because they get hand-tuned in the Godot editor after.

## Where things live

| What | Where | In git |
|---|---|---|
| Generators (source of truth for generated assets) | `tools/blender/assets/<name>.py` | yes |
| Shared helpers (meshes, materials) | `tools/blender/gz/build.py` | yes |
| `.blend` sources | `~/Downloads/blender-5.2.0-linux-x64/blend/` (next to the hand-made ones) | no |
| Exported models | next to their scene: `assets/items/models/`, `assets/nature/…`, `assets/props/<name>/` | yes |
| Item prefabs | `assets/items/<Name>.tscn` | yes |
| Preview contact sheets | `tools/blender/previews/<Name>.png` | no |

`tools/.gdignore` keeps Godot from importing anything under `tools/`.
Override paths with `GZB_BLENDER`, `GZB_GODOT`, `GZB_BLEND_DIR`, `GZB_PREVIEW_DIR`.

## Conventions

These match the hand-made items that are already in the game:

- **Scale:** 1 Blender unit = 1 m on the reference body (`ItemPlacement`,
  2 m tall). Item prefabs then need no scale. World objects (trees, bushes)
  are sized relative to their `object_types.json` ratios. Author them in the
  same units as a sibling asset (CoconutBush uses CoconutTree's units).
- **Axes:** Blender Z-up becomes Godot Y-up, and Blender +Y becomes Godot −Z.
  Melee weapons run along +Z with the handle at the bottom. Arrows point
  along Blender +Y (Godot −Z), like `Arrow.tscn`.
- **Look:** low poly, faceted, flat-colour Principled materials named for what
  they are (`Leather`, `Steel`; the name `Skin` has a special meaning on
  clothes). Emission survives the PS2 conversion, so use it for glowing bits.
  Textures are only for foliage. Use an alpha-cut atlas (`texture_material`)
  and reuse an existing atlas so siblings match.
- **Budgets:** held items 150–450 tris, bushes ~400. `budget_tris` in the
  spec makes the build print OVER BUDGET. Trees are the known hot spot
  (tree04 is 28k tris).
- **Character bodies** are built by scripts that copy the source `.blend`
  and never touch it, e.g. `human/new_human_male.py`. It rebuilds every
  body part as a sculpted surface on HumanMale's rig (`body.py` head/torso,
  `limbs.py` arms/legs), paints a 1024 skin atlas from the 3D surface
  (`paint.py`) and adds hair styles (`hair.py`). Run it, then `export`.
  Its `--check` flag reports how far seams open over Walk/Swing.
- **Skinned clothes** are *not* generated. They must be rebuilt inside a copy
  of the body `.blend` (same rig + rest pose). Use `export` on that `.blend`.

## Writing a generator

```python
"""What it is, which game id/type it fills."""
from gz.build import *

ASSET = {                                # literal: read by gzb.py without bpy
    "name": "Lantern",                   # .blend / preview name
    "glb": "res://assets/items/models/lantern.glb",
    "budget_tris": 300,
    "prefab": {                          # omit for world objects
        "file": "Lantern.tscn",          # = item name without spaces
        "hit_sound": "blunt",
        "markers": {                     # Godot coords (Y up), degrees
            "HandGrip": {"pos": (0, 0.3, 0)},
            "FirstPersonGrip": {"pos": (0, 0.3, 0)},
        },
        # optional: Torch-style PS2 flame + glow
        "flame": {"pos": (0, 0.2, 0), "radius": 0.03, "size": 0.06},
    },
}

def build():
    iron = material("Iron", (0.2, 0.2, 0.2), metallic=0.8, roughness=0.4)
    def mesh(bm):
        lathe(bm, [(0.05, 0), (0.06, 0.2), (0.0, 0.3)], segments=6, mat=0)
    obj = mesh_object("Lantern", mesh, [iron])
    flat(obj); smart_uv(obj)
```

Helpers in `gz/build.py` are `lathe` (revolve a profile), `prism`
(extrude/taper a section), `box`, `transform`, `join`, `material`,
`texture_material`, `flat`/`smooth` and `smart_uv`.

Grip markers: `HandGrip` is the marker placed on the hand socket. Copy the
rotation of an existing item that is held the same way: `Sword.tscn` is
`(90, 0, 0)` (blade forward), while clubs, bags and arrows use identity. Other
sockets look for `HeadGrip`, `ChestGrip`, `BackGrip` and `HipGrip` (see
`game/equipment.gd`).

## Loop

1. `gzb.py build <name> --no-import` and look at the preview PNG. Iterate.
2. `gzb.py build <name>`: imports, then writes the prefab if it is missing.
3. Check it in game or the editor and tune markers in the `.tscn` if needed.
   Re-running a build later updates the `.glb` only and keeps your prefab.

For a hand-made model: model in Blender, then
`gzb.py export file.blend res://assets/props/x/x.glb`, which applies the same
export settings and does the import. To make its prefab, copy a similar one in
`assets/items/` and edit it.

## Artist deliveries (`artist/`)

`tools/blender/artist/artist_import.py [table.json]` imports a whole artist
`.blend` (default table: `artist/srctwd02.json` → `~/Downloads/Srctwd02.blend`)
without touching it: one `.glb` per asset at real size, origin on the ground at
the trunk / footprint centre, external `.tres` materials on one shared copy of
each texture, a `<Name>.tscn` (prop browser, placed at scale 1) and an object
type in both `object_types.json` (here and `../stone_gaze`). The table holds the
per-asset scale, origin, material mode (`opaque` for bark/rock, `prepass` for
alpha foliage; never glTF BLEND: unsorted blending punched holes in the willow
trunk) and the collider size in metres. Ratios follow from it so that a placed
object of radius `nominal_radius` (2 for trees, 1 otherwise) is the model at
scale 1. A hand-edited `.tscn` (anything beyond the wrapper) is never overwritten.
