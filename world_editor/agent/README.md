# world — building worlds without the editor GUI

`world_editor/agent/world` is the command-line interface to the world editor,
written for AI agents (and scripts). It drives the editor's own
`EditorWorldData`, which is the one up-to-date reader and writer of the
`world.bin` format, through headless Godot. Everything is by **name** (wall
type "Stone Wall", object "Tree05", monster "Rat"), in **world metres**, and
every command prints one JSON object.

```sh
W=~/gaze_client/world_editor/agent/world
$W types                                   # every name an edit can use
$W inspect world.bin                       # what's there
$W apply world.bin edits.json --out new.bin
$W validate new.bin
$W render new.bin shots.json --out renders --markers   # look at it
```

Exit code 0 means it worked; 1 means it didn't, with `"ok": false` and an
`"error"` in the JSON. Set `GODOT=/path/to/godot` if `godot` isn't on PATH.

## Commands

| command | what it does |
|---|---|
| `types` | Every name an edit can use: walls, objects, monsters, items, textures, prop scenes, layers. |
| `inspect <world> [--only walls,objects,props,water,spawns,entities,chunks,cells] [--region x0,z0,x1,z1]` | The world as JSON. With no flags you get a summary, usage counts and the chunks; `--only` or `--region` lists the items. Walls come back as `from`/`to` lines with absolute `base_y`/`top_y`. |
| `probe <world> x,z [x,z ...]` | Terrain heights (every sheet the chunk has) at points, plus the chunk type and the painted cell. |
| `validate <world>` | Checks the world for problems (see Validation) and that it survives save and reload. |
| `apply <world> <edits.json> [--out other.bin] [--dry-run]` | Applies a list of edits all together (see Edits) and saves the `.bin` and its sidecars. |
| `new <world> [--chunks 2x2] [--cells 128] [--cell-size 0.5] [--height 0] [--force]` | Creates a new, flat, empty world. |
| `diff <a> <b>` | What changed: terrain per chunk, and added/removed walls, objects, props, water, spawns and entities. |
| `rotate <world> --deg 90\|180\|270\|-90 [--out other.bin] [--force]` | Turns the whole world (terrain, painted cells, everything on it, spawners, entities) clockwise as seen from above, north (-Z) up, inside its own footprint: 90 makes what faced north face east. It's the same rotation the editor's fragment import offers. On odd turns, sloped ground between grid points can shift by a few cm, because cells are always cut along the same diagonal. Positions are rounded to the millimetre. |
| `render <world> <shots.json> [--out dir] [--markers] [--width 1280 --height 720]` | Screenshots through the game's own terrain code, as players see it. Needs a display (it uses DISPLAY=:0). |

## A world is several files

`foo.bin` plus, next to it, `foo.cells.bin` (painted ground textures),
`foo.spawns.json` (the server's spawners) and `foo.entities.json` (chests,
berry bushes). The tool loads and saves them together.

**Where the live world is.** The game and the deploy read
`gaze_client/world.bin` + `world.cells.bin`, but the deployed spawns and
entities are `world_editor/world.spawns.json` / `world.entities.json` (see
`stone_gaze/commands`). `world_editor/world.bin` is an older copy: its props
still point at asset paths that no longer exist. Check with `validate` before
you build on either.

## Safety

- **All or nothing.** If any edit fails, nothing is saved. The error names the
  edit (`"at"`) and lists the valid names when a name was wrong.
- **No new errors.** `apply` validates before and after, and refuses to save
  when the edits add an error (`new_errors`). Problems the world already had
  don't block you.
- **Backups.** Before a file is overwritten, the old files and the edits are
  copied to `world_editor/agent/.history/<world>/<time>/` (git-ignored). To undo
  an edit, copy them back.
- **Previewing.** `--dry-run` applies and validates without saving. `--out`
  writes somewhere else and leaves the original alone.
- **Your workflow:** inspect, then apply with `--out`, then validate, then render,
  and look at the images. Apply in place only when you're happy.

## Coordinates and heights

- x and z are world metres; y is up. On a `map` render, **up in the image is −z**
  and **right is +x**.
- **Sheets.** h1 is the surface. A cave chunk has any number of cave levels
  (up to 15) under it: level 1 is h2 (ceiling) / h3 (floor), level 2 is h4 / h5,
  level n is h(2n) / h(2n+1). An object's `layer` is `surface`, `cave_ceiling`,
  `cave_floor` (level 1), or any sheet name `h1`..`h31`. The file format is GWLB
  (GWLA files still load as one level); `gwl.py`, `grow_world.py` and
  `smooth_seabed.py` refuse GWLB files.
- **Walls are stored relative to the ground under their centre,** and their base
  is counted from y = 0 when that centre is over a hole. You don't need to
  handle that: give `base_y` (absolute) and the tool works out the stored offset.
  Raising the terrain later lifts walls with it. **Props are absolute,** so
  re-place them if you move the ground under them.
- Terrain is a grid of vertices every `cell_size` m (0.5 m in the village), and
  chunks are `chunk_cells × cell_size` (64 m). A `set` edit to height h gives
  exact heights on the vertices it covers.

## Edits

`edits.json` is a JSON array, applied in order. Each item is `{"op": ..., ...}`.
Rotations are `rot_deg` (degrees, about y).

### wall: a box collider with a look (walls, floors, roofs, ramps)
```json
{"op":"wall", "type":"Stone Wall", "from":[74,144], "to":[96,144],
 "thickness":0.5, "height":2.5, "base_y":0.5,
 "openings":[{"at":11, "width":3, "bottom":0, "top":2.2}]}
```
- `from`/`to` are the ends of the wall's centre line. You can give
  `x, z, length, rot_deg` instead.
- `base_y` is absolute; or use `y_offset` (above the ground, default 0).
- `openings` cut doors and windows: `at` is metres from `from` to the
  opening's centre, `bottom` and `top` are measured from the wall's base.
- `"ramp_low": h` makes a ramp: the top rises from `h` at `from` to `height` at
  `to`.
- A floor or roof is a wall with a wide `thickness` and a small `height`.
- Type 2, "Ladder", is climbable; it isn't rock. For rough rock use "Cave Wall".

### object: server static objects (trees, rocks; they collide)
```json
{"op":"object", "type":"Tree05", "x":92, "z":149, "radius":1, "layer":"surface"}
```
The model scales with `radius`, and its height comes from the type.

### prop: client-only decoration (any scene; no collision)
```json
{"op":"prop", "scene":"TorchPost", "x":83, "z":167, "rot_deg":0, "scale":1}
```
`scene` is a name from `types` → `props`, or a `res://` path. `y` defaults
to the ground of `layer`, plus `y_offset`; or give an absolute `y`.

### water
```json
{"op":"water", "x":90, "z":160, "width":5, "depth":5, "y":0.2, "waterfall":false}
```
(x, z) is the centre. Water has no floor, so put ground under it.

### terrain
The area is a circle (`x, z, radius`) or a rectangle (`x0, z0, x1, z1`). Add
`"edge": m` to blend smoothly into the surroundings, and `"layer":"h1"`/`"h2"`/`"h3"`
to pick a sheet.
```json
{"op":"terrain", "action":"set",   "x0":73, "z0":143, "x1":97, "z1":167, "height":0.5, "edge":3}
{"op":"terrain", "action":"shift", "x":90, "z":160, "radius":2.5, "amount":-1.2, "edge":1.5}
{"op":"terrain", "action":"ramp",  "from":[85,174], "to":[85,167], "width":4, "heights":[0,0.5], "edge":1}
{"op":"terrain", "action":"smooth", "x":90, "z":160, "radius":4, "strength":1}
{"op":"terrain", "action":"hole",  "x":32, "z":32, "radius":1}
{"op":"terrain", "action":"hole",  "x0":30, "z0":28, "x1":34, "z1":44, "layer":"h2"}
{"op":"terrain", "action":"fill",  "x":32, "z":32, "radius":1}
```
`hole` makes NaN vertices (an opening into a cave, a well shaft), and `fill`
closes holes again (circle only). A rect `hole` affects only the given sheet,
so for an open shaft into a cave, hole both h1 and h2.

**Building a cave: use the `cave` op below**, which carves round tunnels on
any level in one step. By hand, it works like this (the village's rat cave
was built this way): make the chunk a
cave with `"ceiling":-0.3, "floor":-0.3`, which closes it into solid rock just
under the surface. Then carve: `set` h3 (the floor) down and h2 (the ceiling)
to somewhere between, with an `edge`, so the two meet at the sides. An
entrance from the surface is a hole in h1 and h2, with an h3 `ramp` down into
it. Where the ceiling starts, `ramp` h2 from just under the surface down to
the tunnel's ceiling, so the mouth has no gap.

### cave: round tunnels on any level
```json
{"op":"cave", "level":1, "width":5, "height":4,
 "path":[[40,64,-6],[60,64,-6],[76,64,-0.5]], "break_through":true}
{"op":"cave", "level":2, "width":3, "action":"close", "path":[[50,64],[55,64]]}
```
Stamps an elliptical cross-section along `path` (`width` across, `height`
from floor to ceiling, floor lowest on the centre line at `floor_y`). A point's
third value is its own floor height, interpolated between points, so a ramp
is two points with different floor heights. Chunks gain any missing levels as closed rock. Where
stamps overlap, the cave is the union. `break_through` holes the sheet above
(the surface for level 1), so the tunnel opens out with a mouth there. `"floor":
"h5"` works instead of `level`. `"action":"close"` fills the cave back to rock.

### paint: ground texture per cell
```json
{"op":"paint", "texture":"rock01_RockMossy0033_1_350", "x0":83, "z0":163, "x1":87, "z1":174}
{"op":"paint", "texture":"none", "x":10, "z":10, "radius":3}
```
`texture` is a name from `types` → `textures`; `none` restores the chunk's own
ground. Only the default ground and `tileable_grass` cells grow grass, so
painting something else clears the grass there.

### chunk
```json
{"op":"chunk", "action":"add", "grid":[2,0]}
{"op":"chunk", "action":"cave", "x":100, "z":30, "ceiling":-3, "floor":-8}
{"op":"chunk", "action":"uncave", "x":100, "z":30}
{"op":"chunk", "action":"ocean", "x":-30, "z":-30, "water_y":0}
{"op":"chunk", "action":"land",  "x":-30, "z":-30}
```
- `add` grows the world by a chunk at grid coordinates; the new chunk is flat at y 0.
- `cave` adds the h2/h3 sheets, offset from the surface.
- `level` adds one more cave level under the deepest one, and `unlevel`
  removes the deepest (`{"op":"chunk","action":"level","x":..,"z":..,"ceiling":-3,"floor":-8}`,
  offsets from the floor above). The result reports `levels`.

### biome
```json
{"op":"biome", "x":10, "z":10, "biome":"default"}
```
Sets the biome of the chunk at (x, z).

### spawn: the server's spawners
```json
{"op":"spawn", "name":"Hamlet_Rats", "monster":"Rat", "area":{"x":78,"z":160,"radius":3},
 "max":2, "interval":20, "prob":1, "level":1}
```
- `area` can also be a rectangle: `{"x0","z0","x1","z1"}`.
- `y` defaults to the ground at the area's centre. In a cave, give the cave
  floor's `y`.
- A spawner with the same `name` gets replaced.
- Don't put spawners inside the town walls.

### entity: chests and berry bushes
```json
{"op":"entity", "type":"Chest", "x":83, "z":150.5, "y":0.5, "items":[{"item":"Torch","quantity":1}]}
{"op":"entity", "type":"BerryBush", "x":72, "z":66, "max":12, "regrow":60}
```
- Chest ids are assigned for you.
- Give `y` only when the entity isn't on the terrain (on a floor, in a cave).

### remove
```json
{"op":"remove", "what":"walls", "region":[79,147,87,154], "type":"Wood Planks"}
{"op":"remove", "what":"spawns", "name":"Hamlet_Rats"}
```
- `what` is walls, objects, props, water, spawns or entities.
- Everything whose centre matches all the filters you give is removed:
  `region`, `type` (for spawns, the monster), `name`.
- At least one filter is required.
- Use `inspect --region` first to see what will match.

## Shots (`render`)

```json
[
  {"name":"map",  "map":[68,138,102,178]},
  {"name":"gate", "eye":[85,180], "height":2.5, "look_at":[85,155]},
  {"name":"yard", "eye":[94,164], "height":3, "yaw":45, "pitch":-15, "fov":70}
]
```
- `map` looks straight down (orthographic) over the rectangle.
- `eye` stands `height` m above the ground at (x, z), or at an absolute `y`.
  It looks at `look_at` ([x,z], or [x,y,z]), or uses `yaw`/`pitch` in degrees.
- `--markers` draws spawn areas (red), chests (yellow) and berry bushes (green).
- Each shot takes about 3 s while the chunks stream in.

## Validation

`validate` (and every `apply`) reports issues as
`{severity, what, index, at:[x,z], msg}`.

**Errors:**
- Walls with NaN or zero sizes, or an unknown type (they don't show).
- Objects with an unknown type, or outside the world.
- Props whose scene file is missing.
- Spawns with an unknown monster, a duplicate name, an area outside the world, or a centre inside a wall.
- Chests with duplicate ids or unknown items.
- A world that doesn't survive save and reload.

**Warnings:**
- A wall centred over a hole (its base then counts from y = 0).
- An object with no ground under it on its layer.
- A prop buried more than 1 m below the lowest ground.
- A cave floor above its cave ceiling.
- A missing texture in the cells palette.

## Not covered yet

Moving or editing an item in place (remove it and add it again), biome prop
scatter, ladders as wall props, and the pillar shape (dropped from the format).
The editor GUI is still the tool for hand work; this tool and the GUI read and
write the same files.
