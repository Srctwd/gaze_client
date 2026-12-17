extends RefCounted

# The edits `world apply` runs: a JSON array of {"op": ..., ...} objects,
# applied in order to a loaded world (world_ctx.gd). Names, not ids; world
# metres; heights absolute unless a field says otherwise. The full reference
# is README.md in this folder — keep the two in step.

const Ctx := preload("res://world_editor/agent/world_ctx.gd")


# Applies `ops` to `c`. Returns {ok, applied: [{i, op, note}], error?, at?}.
# Stops at the first failing edit (the caller then saves nothing).
static func apply(c: Ctx, ops: Array) -> Dictionary:
	var applied := []
	for i in range(ops.size()):
		var o: Variant = ops[i]
		if not o is Dictionary:
			return { "ok": false, "at": i, "error": "edit %d is not an object" % i, "applied": applied }
		var op := str((o as Dictionary).get("op", ""))
		var res: Variant
		match op:
			"wall":    res = _wall(c, o)
			"object":  res = _object(c, o)
			"prop":    res = _prop(c, o)
			"water":   res = _water(c, o)
			"terrain": res = _terrain(c, o)
			"paint":   res = _paint(c, o)
			"chunk":   res = _chunk(c, o)
			"cave":    res = _cave(c, o)
			"biome":   res = _biome(c, o)
			"spawn":   res = _spawn(c, o)
			"entity":  res = _entity(c, o)
			"remove":  res = _remove(c, o)
			_:         res = "unknown op '%s' (wall, object, prop, water, terrain, paint, chunk, cave, biome, spawn, entity, remove)" % op
		if res is String:
			return { "ok": false, "at": i, "error": "edit %d (%s): %s" % [i, op, res], "applied": applied }
		applied.append({ "i": i, "op": op, "note": res })
	return { "ok": true, "applied": applied }


static func _num(o: Dictionary, k: String, def: float) -> float:
	return float(o[k]) if o.has(k) else def


static func _need(o: Dictionary, keys: Array) -> String:
	for k in keys:
		if not o.has(k): return "missing '%s'" % k
	return ""


static func _rot(o: Dictionary) -> float:
	if o.has("rot_deg"): return deg_to_rad(float(o["rot_deg"]))
	return _num(o, "rot_y", 0.0)


# ── wall ───────────────────────────────────────────────────────────────────────
# {"op":"wall", "type":"Stone Wall", "from":[x,z], "to":[x,z], "thickness":0.4,
#  "height":3, "base_y":<abs y> | "y_offset":<above ground, default 0>,
#  "ramp_low":<top height at `from`, rising to `height` at `to`>,
#  "openings":[{"at":<m from `from`>, "width", "bottom":0, "top":<height>}]}
static func _wall(c: Ctx, o: Dictionary) -> Variant:
	var t := c.wall_id(o.get("type", "Stone"))
	if t < 0: return "unknown wall type %s — one of %s" % [JSON.stringify(o.get("type")), ", ".join(c.names_of(c.types.walls))]
	var h := _num(o, "height", 3.0)
	var thick := _num(o, "thickness", 0.4)
	var x: float; var z: float; var hx: float; var hz: float; var rot: float
	if o.has("from") and o.has("to"):
		var a := Ctx.v2(o["from"]); var b := Ctx.v2(o["to"])
		var d := b - a
		if d.length() < 0.05: return "'from' and 'to' are the same point"
		x = (a.x + b.x) * 0.5; z = (a.y + b.y) * 0.5
		hx = d.length() * 0.5; hz = thick * 0.5
		rot = atan2(-d.y, d.x)
	else:
		var e := _need(o, ["x", "z", "length"])
		if e != "": return e + " (give from/to, or x, z, length and rot_deg)"
		x = float(o["x"]); z = float(o["z"]); hx = float(o["length"]) * 0.5; hz = thick * 0.5; rot = _rot(o)
	if h <= 0.0 or hz <= 0.0: return "height and thickness must be > 0"
	var g := c.wall_ground(x, z)
	var yo := float(o["base_y"]) - g if o.has("base_y") else _num(o, "y_offset", 0.0)
	var low := _num(o, "ramp_low", -1.0)
	if low >= h: return "ramp_low must be under height"
	var openings := []
	for op in o.get("openings", []):
		var p := op as Dictionary
		if p.has("x_min"):
			openings.append(p)
			continue
		if not p.has("at") or not p.has("width"): return "an opening needs 'at' (m from 'from') and 'width'"
		var lx := float(p["at"]) - hx
		var w := float(p["width"])
		openings.append({ "x_min": clampf(lx - w * 0.5, -hx, hx), "x_max": clampf(lx + w * 0.5, -hx, hx),
			"y_min": clampf(_num(p, "bottom", 0.0), 0.0, h), "y_max": clampf(_num(p, "top", h), 0.0, h),
			"z_min": -hz, "z_max": hz })
	c.wd.add_wall(t, x, z, hx, hz, rot, h, yo, openings, low)
	var note := { "index": c.wd._walls.size() - 1, "base_y": Ctx.r2(g + yo) }
	if is_nan(c.ground(x, z)): note["warning"] = "centre over a hole: its base counts from y = 0"
	return note


# ── object (server-side static object: trees, rocks — they collide) ───────────
# {"op":"object", "type":"Tree01", "x", "z", "radius":1, "layer":"surface"}
static func _object(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["type", "x", "z"])
	if e != "": return e
	var id := c.object_id(o["type"])
	if id < 0: return "unknown object type %s — one of %s" % [JSON.stringify(o["type"]), ", ".join(c.names_of(c.types.objects))]
	var layer := Ctx.layer_index(o.get("layer", "surface"))
	if layer < 0: return "layer must be surface, cave_ceiling, cave_floor or a sheet name h1..h31"
	var x := float(o["x"]); var z := float(o["z"])
	if not c.inside(x, z): return "(%.1f, %.1f) is outside the world" % [x, z]
	var r := _num(o, "radius", 1.0)
	if r <= 0.0: return "radius must be > 0"
	var h := _num(o, "height", c.types.object_height(id, r))
	c.wd.add_static_object(id, x, z, r, h, layer)
	var note := { "index": c.wd._static_objects.size() - 1, "base_y": Ctx.r2(c.wd.sheet_floor_at(x, z, layer)) }
	if is_nan(c.ground(x, z, layer)): note["warning"] = "no %s here: it stands on the sheet below" % Ctx.layer_name(layer)
	return note


# ── prop (client-only decoration, any scene; absolute y) ──────────────────────
# {"op":"prop", "scene":"TorchPost" | "res://...tscn", "x", "z",
#  "y":<abs> | "y_offset":<above the ground of `layer`>, "layer":"surface",
#  "rot_deg", "scale": 1 | [sx, sy, sz]}
static func _prop(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["scene", "x", "z"])
	if e != "": return e
	var scene := EdAssetCatalog.resolve(str(o["scene"]), "placeable")
	if scene.is_empty(): scene = EdAssetCatalog.resolve(str(o["scene"]))
	if scene.is_empty() or not ResourceLoader.exists(scene): return "no scene called %s (see `world types` props)" % JSON.stringify(o["scene"])
	var x := float(o["x"]); var z := float(o["z"])
	if not c.inside(x, z): return "(%.1f, %.1f) is outside the world" % [x, z]
	var y: float
	if o.has("y"):
		y = float(o["y"])
	else:
		var layer := Ctx.layer_index(o.get("layer", "surface"))
		if layer < 0: return "layer must be surface, cave_ceiling, cave_floor or a sheet name h1..h31"
		y = c.wd.sheet_floor_at(x, z, layer) + _num(o, "y_offset", 0.0)
	var idx := c.wd._prop_types.find(scene)
	if idx < 0:
		if c.wd._prop_types.size() >= 255: return "the world already uses 255 prop scenes"
		c.wd._prop_types.append(scene)
		idx = c.wd._prop_types.size() - 1
	var s: Variant = o.get("scale", 1.0)
	var sv := Vector3(float(s[0]), float(s[1]), float(s[2])) if s is Array else Vector3.ONE * float(s)
	c.wd._prop_instances.append({ "type_idx": idx, "x": x, "y": y, "z": z, "rot_y": _rot(o),
		"sx": sv.x, "sy": sv.y, "sz": sv.z })
	return { "index": c.wd._prop_instances.size() - 1, "scene": scene, "y": Ctx.r2(y) }


# ── water ──────────────────────────────────────────────────────────────────────
# {"op":"water", "x", "z", "width", "depth", "y", "waterfall": false}  (x, z = centre)
static func _water(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["x", "z", "width", "depth", "y"])
	if e != "": return e
	if float(o["width"]) <= 0.0 or float(o["depth"]) <= 0.0: return "width and depth must be > 0"
	c.wd.add_water_rect(float(o["x"]), float(o["z"]), float(o["width"]), float(o["depth"]), float(o["y"]), bool(o.get("waterfall", false)))
	return { "index": c.wd._water_rects.size() - 1 }


# ── terrain ────────────────────────────────────────────────────────────────────
# Area: a circle {"x","z","radius"} or a rect {"x0","z0","x1","z1"}, plus
# "edge": metres of smooth falloff outside it (default 0), "layer":"h1".
#   {"action":"set", "height"}       vertices to an exact height
#   {"action":"shift", "amount"}     up (+) / down (-) by exactly `amount`
#   {"action":"ramp", "from":[x,z], "to":[x,z], "width", "heights":[h_from, h_to]}
#   {"action":"smooth", "strength":1}   (circle only) evens out bumps
#   {"action":"hole"}   (circle or rect) cut a hole: NaN vertices
#   {"action":"fill"}   (circle only) refill a hole
static func _terrain(c: Ctx, o: Dictionary) -> Variant:
	var act := str(o.get("action", ""))
	var layer := str(o.get("layer", "h1"))
	if not layer in Ctx.SHEETS: return "layer must be a sheet name: h1 (surface), h2/h3 (level 1 ceiling/floor), h4/h5, ..."
	var edge := maxf(_num(o, "edge", 0.0), 0.0)
	match act:
		"hole" when o.has("x0"):
			# A rect hole: the covered vertices go NaN (the brush version is
			# circles only). Only the given sheet — open the others yourself.
			var pts: Variant = _area_vertices(c, o, 0.0)
			if pts is String: return pts
			var inside := []
			for p in pts as Array:
				if (p[1] as float) >= 1.0: inside.append(p[0])
			c.wd._edit_vertices(inside, layer, func(_h: float) -> float: return NAN)
			return { "action": act, "vertices": inside.size() }
		"smooth", "hole", "fill":
			var e := _need(o, ["x", "z", "radius"])
			if e != "": return e + " (%s takes a circle)" % act
			var x := float(o["x"]); var z := float(o["z"]); var r := float(o["radius"])
			if act == "smooth":
				for _k in range(maxi(int(_num(o, "strength", 1.0) * 4.0), 1)):
					c.wd.smooth_brush(x, z, r, 1.0, layer)
			elif act == "hole":
				c.wd.hole_brush(x, z, r, layer)
			else:
				c.wd.fill_brush(x, z, r, layer)
			return { "action": act }
		"set", "shift":
			var key := "height" if act == "set" else "amount"
			if not o.has(key): return "missing '%s'" % key
			var v := float(o[key])
			var pts: Variant = _area_vertices(c, o, edge)
			if pts is String: return pts
			var groups := {}   # weight (1/32 steps) -> points
			for p in pts as Array:
				var wq := roundi((p[1] as float) * 32.0)
				if wq <= 0: continue
				if not groups.has(wq): groups[wq] = []
				groups[wq].append(p[0])
			var n := 0
			for wq in groups:
				var w := float(wq) / 32.0
				var f := func(old: float) -> float: return lerpf(old, v, w)
				if act == "shift":
					f = func(old: float) -> float: return old + v * w
				c.wd._edit_vertices(groups[wq], layer, f)
				n += (groups[wq] as Array).size()
			return { "action": act, "vertices": n }
		"ramp":
			var e := _need(o, ["from", "to", "width", "heights"])
			if e != "": return e
			var a := Ctx.v2(o["from"]); var b := Ctx.v2(o["to"])
			var hs := o["heights"] as Array
			var h0 := float(hs[0]); var h1 := float(hs[1])
			var d := b - a
			if d.length() < 0.05: return "'from' and 'to' are the same point"
			var dir := d.normalized()
			var half := float(o["width"]) * 0.5
			var lo := Vector2(minf(a.x, b.x), minf(a.y, b.y)) - Vector2.ONE * (half + edge)
			var hi := Vector2(maxf(a.x, b.x), maxf(a.y, b.y)) + Vector2.ONE * (half + edge)
			var groups := {}   # [height cm, weight] -> points
			for p in _grid(c, lo, hi):
				var q := Vector2(p.x, p.z) - a
				var t := q.dot(dir) / d.length()
				var side := absf(q.cross(dir))
				if t < 0.0 or t > 1.0: continue
				var w := 1.0 if side <= half else (1.0 - smoothstep(0.0, edge, side - half) if edge > 0.0 else 0.0)
				if w <= 0.0: continue
				var k := Vector2i(roundi(lerpf(h0, h1, t) * 100.0), roundi(w * 32.0))
				if not groups.has(k): groups[k] = []
				groups[k].append(p)
			var n := 0
			for k in groups:
				var target := float(k.x) / 100.0
				var w := float(k.y) / 32.0
				c.wd._edit_vertices(groups[k], layer, func(old: float) -> float: return lerpf(old, target, w))
				n += (groups[k] as Array).size()
			return { "action": act, "vertices": n }
	return "action must be set, shift, ramp, smooth, hole or fill"


# Vertices of a circle/rect area (+ edge falloff): [[Vector3 point, weight]].
static func _area_vertices(c: Ctx, o: Dictionary, edge: float) -> Variant:
	var out := []
	if o.has("radius"):
		var e := _need(o, ["x", "z"])
		if e != "": return e
		var ctr := Vector2(float(o["x"]), float(o["z"])); var r := float(o["radius"])
		for p in _grid(c, ctr - Vector2.ONE * (r + edge), ctr + Vector2.ONE * (r + edge)):
			var dd := Vector2(p.x, p.z).distance_to(ctr) - r
			out.append([p, _falloff(dd, edge)])
	elif o.has("x0"):
		var e := _need(o, ["z0", "x1", "z1"])
		if e != "": return e
		var lo := Vector2(minf(float(o["x0"]), float(o["x1"])), minf(float(o["z0"]), float(o["z1"])))
		var hi := Vector2(maxf(float(o["x0"]), float(o["x1"])), maxf(float(o["z0"]), float(o["z1"])))
		for p in _grid(c, lo - Vector2.ONE * edge, hi + Vector2.ONE * edge):
			var dx := maxf(maxf(lo.x - p.x, p.x - hi.x), 0.0)
			var dz := maxf(maxf(lo.y - p.z, p.z - hi.y), 0.0)
			var dd := Vector2(dx, dz).length()
			out.append([p, _falloff(dd if dd > 0.0 else -1.0, edge)])
	else:
		return "give a circle (x, z, radius) or a rect (x0, z0, x1, z1)"
	return out


static func _falloff(dist_out: float, edge: float) -> float:
	if dist_out <= 0.0: return 1.0
	if edge <= 0.0: return 0.0
	return 1.0 - smoothstep(0.0, edge, dist_out)


# Every terrain vertex (world xz) inside [lo, hi].
static func _grid(c: Ctx, lo: Vector2, hi: Vector2) -> Array:
	var cs := c.wd.cell_size
	var out := []
	for gz in range(ceili((lo.y - c.wd.world_oz) / cs), floori((hi.y - c.wd.world_oz) / cs) + 1):
		for gx in range(ceili((lo.x - c.wd.world_ox) / cs), floori((hi.x - c.wd.world_ox) / cs) + 1):
			out.append(Vector3(c.wd.world_ox + gx * cs, 0.0, c.wd.world_oz + gz * cs))
	return out


# ── paint (ground texture per cell) ────────────────────────────────────────────
# {"op":"paint", "texture":"tileable_grass" | "none", "tile":4,
#  + a circle {"x","z","radius"} or a rect {"x0","z0","x1","z1"}}
static func _paint(c: Ctx, o: Dictionary) -> Variant:
	if not o.has("texture"): return "missing 'texture'"
	var v := c.cell_value(str(o["texture"]), _num(o, "tile", 4.0))
	if v < 0: return "no texture called %s (see `world types` textures)" % JSON.stringify(o["texture"])
	if o.has("radius"):
		var e := _need(o, ["x", "z"])
		if e != "": return e
		c.wd.paint_cells(float(o["x"]), float(o["z"]), float(o["radius"]), v)
		return { "value": v }
	var e := _need(o, ["x0", "z0", "x1", "z1"])
	if e != "": return e + " (or a circle: x, z, radius)"
	var x0 := minf(float(o["x0"]), float(o["x1"])); var x1 := maxf(float(o["x0"]), float(o["x1"]))
	var z0 := minf(float(o["z0"]), float(o["z1"])); var z1 := maxf(float(o["z0"]), float(o["z1"]))
	var wd := c.wd
	var size := wd.chunk_cells * wd.cell_size
	var n := 0
	for i in range(wd._chunks.size()):
		var org := wd._chunk_origin(i)
		if x1 < org.x or x0 > org.x + size or z1 < org.z or z0 > org.z + size: continue
		var ch := wd._chunks[i] as Dictionary
		var cells: PackedByteArray = ch.get("cells", PackedByteArray())
		if cells.is_empty():
			if v == 0: continue
			cells.resize(wd.chunk_cells * wd.chunk_cells)
			cells.fill(0)
		for cz in range(wd.chunk_cells):
			var mz := org.z + (cz + 0.5) * wd.cell_size
			if mz < z0 or mz > z1: continue
			for cx in range(wd.chunk_cells):
				var mx := org.x + (cx + 0.5) * wd.cell_size
				if mx < x0 or mx > x1: continue
				cells[cz * wd.chunk_cells + cx] = v
				n += 1
		ch["cells"] = cells
		wd._refresh_cells(i)
	return { "value": v, "cells": n }


# ── chunk ──────────────────────────────────────────────────────────────────────
#   {"op":"chunk", "action":"add", "grid":[cx, cz]}          grow the world (flat, y 0)
#   {"op":"chunk", "action":"cave", "x", "z", "ceiling":-3, "floor":-8}  give it cave sheets (one level)
#   {"op":"chunk", "action":"level", "x", "z", "ceiling":-3, "floor":-8}  add a level under its lowest
#        floor (offsets from that floor; equal offsets = closed rock); makes it a cave first
#   {"op":"chunk", "action":"unlevel", "x", "z"}             remove its lowest level
#   {"op":"chunk", "action":"uncave", "x", "z"}
#   {"op":"chunk", "action":"ocean" | "land", "x", "z", "water_y":0}
static func _chunk(c: Ctx, o: Dictionary) -> Variant:
	var act := str(o.get("action", ""))
	if act == "add":
		if not o.has("grid"): return "missing 'grid' ([cx, cz] chunk coordinates)"
		var g := o["grid"] as Array
		if not c.wd.add_chunk_at(int(g[0]), int(g[1])): return "chunk %s already exists" % str(g)
		return { "chunks": [c.wd.chunks_x, c.wd.chunks_z], "origin": [c.wd.origin_cx, c.wd.origin_cz] }
	var e := _need(o, ["x", "z"])
	if e != "": return e
	var x := float(o["x"]); var z := float(o["z"])
	if not c.inside(x, z): return "(%.1f, %.1f) is outside the world" % [x, z]
	var t := c.wd.get_chunk_type(x, z)
	match act:
		"cave":
			c.wd.make_cave_chunk(x, z, _num(o, "ceiling", -3.0), _num(o, "floor", -8.0))
		"level":
			if c.wd.add_cave_level(x, z, _num(o, "ceiling", -3.0), _num(o, "floor", -8.0)) == 0:
				return "no level added: already %d levels" % EditorWorldData.MAX_CAVE_LEVELS
		"unlevel":
			if c.wd.remove_cave_level(x, z) < 0: return "not a cave chunk"
		"uncave":
			c.wd.revert_cave_chunk(x, z)
		"ocean", "land":
			if EditorWorldData.is_ocean_type(t) != (act == "ocean"):
				c.wd.toggle_ocean_chunk(x, z, _num(o, "water_y", 0.0))
		_:
			return "action must be add, cave, level, unlevel, uncave, ocean or land"
	var i := c.wd._chunk_at(x, z)
	return { "type": Ctx.CHUNK_TYPES.get(c.wd.get_chunk_type(x, z), "?"), "levels": c.wd.cave_levels(i) }


# ── cave: carve a round tunnel along a path (the Cave tab's brush) ────────────
# {"op":"cave", "level":1 | "floor":"h3", "width":4, "height":3,
#  "path":[[x, z], [x, z, floor_y], ...], "floor_y":-6, "break_through":false,
#  "action":"carve" | "close"}
# Along the path the level's ceiling and floor are shaped into an ellipse
# `width` wide and `height` tall whose bottom (the floor at the centre line) is
# at floor_y — per point when a point gives a third number, interpolated
# between points, else the op's floor_y. Missing levels are added as closed
# rock. break_through: where the tunnel rises past the sheet over its ceiling,
# open a hole through it (an entrance). "close" turns the void back into rock.
static func _cave(c: Ctx, o: Dictionary) -> Variant:
	var kf := -1
	if o.has("level"): kf = 2 * int(o["level"])
	elif o.has("floor"): kf = EditorWorldData.sheet_index(str(o["floor"]))
	if kf < 2 or EditorWorldData.is_ceiling_sheet(kf) or kf >= EditorWorldData.MAX_SHEETS:
		return "give 'level' (1..%d) or 'floor' (a floor sheet: h3, h5, ...)" % EditorWorldData.MAX_CAVE_LEVELS
	if not o.has("path") or not o["path"] is Array or (o["path"] as Array).is_empty():
		return "missing 'path' ([[x, z], ...] or [[x, z, floor_y], ...])"
	var width := _num(o, "width", 4.0)
	var height := _num(o, "height", 3.0)
	if width <= 0.0 or height <= 0.0: return "width and height must be > 0"
	var close := str(o.get("action", "carve")) == "close"
	var pts: Array = []
	for p in o["path"] as Array:
		var a := p as Array
		if a.size() < 2: return "path points are [x, z] or [x, z, floor_y]"
		if a.size() < 3 and not o.has("floor_y") and not close: return "give 'floor_y', or a floor_y in every path point"
		pts.append(Vector3(float(a[0]), float(a[2]) if a.size() > 2 else _num(o, "floor_y", 0.0), float(a[1])))
	var r := width * 0.5
	var step := minf(c.wd.cell_size, r * 0.5)
	var stamps := 0
	var changed := false
	# One stamp every `step` along each segment; a single point is one stamp.
	var segs := maxi(pts.size() - 1, 1)
	for k in range(segs):
		var a: Vector3 = pts[k]
		var b: Vector3 = pts[mini(k + 1, pts.size() - 1)]
		var n := maxi(ceili(Vector2(b.x - a.x, b.z - a.z).length() / step), 1) if pts.size() > 1 else 0
		for j in range(1 if k > 0 else 0, n + 1):  # a segment's start is the previous one's end
			var q := a.lerp(b, float(j) / maxi(n, 1))
			if not c.inside(q.x, q.z): return "path point (%.1f, %.1f) is outside the world" % [q.x, q.z]
			if close: changed = c.wd.close_cave(q.x, q.z, r, kf) or changed
			else: changed = c.wd.carve_cave(q.x, q.z, r, height, q.y, kf, bool(o.get("break_through", false))) or changed
			stamps += 1
	return { "floor": EditorWorldData.sheet_name(kf), "ceiling": EditorWorldData.sheet_name(kf - 1), "stamps": stamps, "changed": changed }


# {"op":"biome", "x", "z", "biome":"Grassland"}  — the chunk at (x, z)
static func _biome(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["x", "z", "biome"])
	if e != "": return e
	var id := c.biome_id(o["biome"])
	if id < 0: return "unknown biome %s" % JSON.stringify(o["biome"])
	var i := c.wd._chunk_at(float(o["x"]), float(o["z"]))
	if i < 0: return "outside the world"
	(c.wd._chunks[i] as Dictionary)["biome"] = id
	return { "chunk": i, "biome": c.biome_name(id) }


# ── spawn (server spawns.json) ─────────────────────────────────────────────────
# {"op":"spawn", "name", "monster":"Rat", "area":{"x","z","radius"} | {"x0","z0","x1","z1"},
#  "y":<abs, default: ground at the area's centre>, "max":3, "interval":10, "prob":1, "level":1}
# A spawner with the same name is replaced.
static func _spawn(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["name", "monster", "area"])
	if e != "": return e
	var m := c.monster_name(str(o["monster"]))
	if m.is_empty(): return "unknown monster %s — one of %s" % [JSON.stringify(o["monster"]), ", ".join(c.monsters)]
	var a := o["area"] as Dictionary
	var ctr: Vector2
	if a.has("radius"): ctr = Vector2(float(a["x"]), float(a["z"]))
	elif a.has("x0"): ctr = Vector2((float(a["x0"]) + float(a["x1"])) * 0.5, (float(a["z0"]) + float(a["z1"])) * 0.5)
	else: return "area is {x, z, radius} or {x0, z0, x1, z1}"
	if not c.inside(ctr.x, ctr.y): return "area centre is outside the world"
	var y := float(o["y"]) if o.has("y") else c.wd.sheet_floor_at(ctr.x, ctr.y, 0)
	var entry := { "name": str(o["name"]), "monster": m, "y": Ctx.r2(y), "area": a,
		"max": int(_num(o, "max", 3)), "interval": _num(o, "interval", 10.0),
		"prob": _num(o, "prob", 1.0), "level": int(_num(o, "level", 1)) }
	for i in range(c.spawns.size()):
		if str((c.spawns[i] as Dictionary).get("name", "")) == entry.name:
			c.spawns[i] = entry
			return { "replaced": entry.name }
	c.spawns.append(entry)
	return { "added": entry.name, "y": entry.y }


# ── entity (server entities.json) ──────────────────────────────────────────────
# {"op":"entity", "type":"Chest", "x", "z", "y"?, "rot_deg", "items":[{"item":"Torch","quantity":1}]}
# {"op":"entity", "type":"BerryBush", "x", "z", "y"?, "rot_deg", "max":12, "regrow":60}
# "y" only off the terrain (a floor, a cave) — the server uses the terrain otherwise.
static func _entity(c: Ctx, o: Dictionary) -> Variant:
	var e := _need(o, ["type", "x", "z"])
	if e != "": return e
	var t := str(o["type"])
	if not t in Ctx.ENTITY_TYPES: return "type must be one of %s" % ", ".join(Ctx.ENTITY_TYPES)
	var x := float(o["x"]); var z := float(o["z"])
	if not c.inside(x, z): return "(%.1f, %.1f) is outside the world" % [x, z]
	var out := { "type": t, "x": Ctx.r2(x), "z": Ctx.r2(z), "rot_y": Ctx.r2(_rot(o)) }
	if o.has("y"): out["y"] = Ctx.r2(float(o["y"]))
	if t == "Chest":
		var top := 0
		for en in c.entities:
			if (en as Dictionary).get("type") == "Chest": top = maxi(top, int(en.get("id", 0)))
		out["id"] = top + 1
		var its := []
		for it in o.get("items", []):
			var n := c.item_name(str((it as Dictionary).get("item", "")))
			if n.is_empty(): return "unknown item %s" % JSON.stringify(it)
			var d := { "item": n }
			if (it as Dictionary).has("quantity"): d["quantity"] = int(it["quantity"])
			its.append(d)
		out["items"] = its
	else:
		out["max"] = int(_num(o, "max", 12))
		if o.has("regrow"): out["regrow"] = float(o["regrow"])
	c.entities.append(out)
	var note := { "index": c.entities.size() - 1 }
	if out.has("id"): note["id"] = out["id"]
	return note


# ── remove ─────────────────────────────────────────────────────────────────────
# {"op":"remove", "what":"walls|objects|props|water|spawns|entities",
#  "region":[x0,z0,x1,z1] (centre inside), "type":<name>, "name":<spawner>}
# At least one filter; everything matching all given filters goes.
static func _remove(c: Ctx, o: Dictionary) -> Variant:
	var what := str(o.get("what", ""))
	var list: Array
	match what:
		"walls": list = c.wd._walls
		"objects": list = c.wd._static_objects
		"props": list = c.wd._prop_instances
		"water": list = c.wd._water_rects
		"spawns": list = c.spawns
		"entities": list = c.entities
		_: return "what must be walls, objects, props, water, spawns or entities"
	if not (o.has("region") or o.has("type") or o.has("name")): return "give a region, type or name (refusing to remove everything)"
	var rect := Rect2()
	if o.has("region"):
		var r := o["region"] as Array
		var x0 := float(r[0]); var z0 := float(r[1]); var x1 := float(r[2]); var z1 := float(r[3])
		rect = Rect2(Vector2(minf(x0, x1), minf(z0, z1)), Vector2(absf(x1 - x0), absf(z1 - z0)))
	var keep := []
	var removed := 0
	for item in list:
		var d := item as Dictionary
		var p: Vector2
		if what == "spawns":
			var a := d.get("area", {}) as Dictionary
			p = Vector2(float(a.get("x", (float(a.get("x0", 0)) + float(a.get("x1", 0))) * 0.5)),
				float(a.get("z", (float(a.get("z0", 0)) + float(a.get("z1", 0))) * 0.5)))
		else:
			p = Vector2(float(d.get("x", 0)), float(d.get("z", 0)))
		var hit := true
		if o.has("region") and not rect.grow(0.001).has_point(p): hit = false
		if hit and o.has("name") and str(d.get("name", "")) != str(o["name"]): hit = false
		if hit and o.has("type"):
			match what:
				"walls": hit = int(d["type"]) == c.wall_id(o["type"])
				"objects": hit = int(d["type"]) == c.object_id(o["type"])
				"props": hit = (c.wd._prop_types[int(d["type_idx"])] as String).get_file().get_basename().to_lower() == str(o["type"]).get_file().get_basename().to_lower()
				"spawns": hit = Ctx._key(str(d.get("monster", ""))) == Ctx._key(str(o["type"]))
				_: hit = Ctx._key(str(d.get("type", ""))) == Ctx._key(str(o["type"]))
		if hit: removed += 1
		else: keep.append(item)
	list.clear()
	list.append_array(keep)
	return { "removed": removed }
