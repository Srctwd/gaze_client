extends RefCounted

# The read side for agents: `world inspect` (a world as JSON, by name, with
# walls as from/to lines and absolute base heights), `world diff` and
# `world types` (every name an edit can use).

const Ctx := preload("res://world_editor/agent/world_ctx.gd")
const SECTIONS := ["chunks", "walls", "objects", "props", "water", "spawns", "entities", "cells"]


# `only`: sections to list in full; `region`: Rect2 (size 0 = whole world).
# Without either, lists only the summary + chunks.
static func inspect(c: Ctx, only: PackedStringArray, region: Rect2) -> Dictionary:
	var wd := c.wd
	var b := c.bounds()
	var out := {
		"world": { "path": c.path, "chunk_cells": wd.chunk_cells, "cell_size": wd.cell_size,
			"chunks": [wd.chunks_x, wd.chunks_z], "origin_grid": [wd.origin_cx, wd.origin_cz],
			"bounds": [b.position.x, b.position.y, b.end.x, b.end.y],
			"chunk_size_m": wd.chunk_cells * wd.cell_size },
		"counts": { "walls": wd._walls.size(), "objects": wd._static_objects.size(),
			"props": wd._prop_instances.size(), "water": wd._water_rects.size(),
			"spawns": c.spawns.size(), "entities": c.entities.size() },
		"usage": _usage(c),
	}
	var all := only.is_empty() and region.size != Vector2.ZERO
	var want := func(s: String) -> bool: return all or s in only or (s == "chunks" and only.is_empty())
	var inr := func(x: float, z: float) -> bool: return region.size == Vector2.ZERO or region.grow(0.001).has_point(Vector2(x, z))
	if want.call("chunks"):
		var chunks := []
		for i in range(wd._chunks.size()):
			var ch := wd._chunks[i] as Dictionary
			var o := wd._chunk_origin(i)
			var span := wd.chunk_cells * wd.cell_size
			if region.size != Vector2.ZERO and not region.intersects(Rect2(o.x, o.z, span, span)): continue
			var d := { "index": i, "grid": [i % wd.chunks_x + wd.origin_cx, i / wd.chunks_x + wd.origin_cz],
				"bounds": [o.x, o.z, o.x + span, o.z + span],
				"type": Ctx.CHUNK_TYPES.get(int(ch["type"]), str(ch["type"])), "biome": c.biome_name(int(ch.get("biome", 0))),
				"painted": ch.has("cells") }
			for s in Ctx.SHEETS:
				var h: PackedFloat32Array = ch.get(s, PackedFloat32Array())
				if h.is_empty(): continue
				var lo := INF; var hi := -INF; var holes := 0
				for v in h:
					if is_nan(v): holes += 1
					else: lo = minf(lo, v); hi = maxf(hi, v)
				d[s] = { "min": Ctx.r2(lo), "max": Ctx.r2(hi), "holes": holes }
			chunks.append(d)
		out["chunks"] = chunks
	if want.call("walls"):
		var walls := []
		for k in range(wd._walls.size()):
			var w := wd._walls[k] as Dictionary
			if not inr.call(w.x, w.z): continue
			var l := Ctx.wall_line(w)
			var base := c.wall_ground(w.x, w.z) + float(w.y_offset)
			var d := { "index": k, "type": c.wall_name(int(w.type)),
				"from": [Ctx.r2(l.from.x), Ctx.r2(l.from.y)], "to": [Ctx.r2(l.to.x), Ctx.r2(l.to.y)],
				"thickness": Ctx.r2(l.thickness), "height": Ctx.r2(w.height), "base_y": Ctx.r2(base),
				"top_y": Ctx.r2(base + float(w.height)) }
			if float(w.get("low_height", -1.0)) >= 0.0: d["ramp_low"] = Ctx.r2(w.low_height)
			if not (w.get("openings", []) as Array).is_empty(): d["openings"] = (w.openings as Array).size()
			walls.append(d)
		out["walls"] = walls
	if want.call("objects"):
		var objs := []
		for k in range(wd._static_objects.size()):
			var o := wd._static_objects[k] as Dictionary
			if not inr.call(o.x, o.z): continue
			objs.append({ "index": k, "type": c.object_name(int(o.type)), "x": Ctx.r2(o.x), "z": Ctx.r2(o.z),
				"radius": Ctx.r2(o.radius), "layer": Ctx.layer_name(int(o.get("layer", 0))),
				"base_y": Ctx.r2(wd.object_base(o)) })
		out["objects"] = objs
	if want.call("props"):
		var props := []
		for k in range(wd._prop_instances.size()):
			var p := wd._prop_instances[k] as Dictionary
			if not inr.call(p.x, p.z): continue
			var scene := str(wd._prop_types[int(p.type_idx)]) if int(p.type_idx) < wd._prop_types.size() else "?"
			props.append({ "index": k, "scene": scene, "x": Ctx.r2(p.x), "y": Ctx.r2(p.y), "z": Ctx.r2(p.z),
				"rot_deg": Ctx.r2(rad_to_deg(float(p.rot_y))), "scale": [Ctx.r2(p.sx), Ctx.r2(p.sy), Ctx.r2(p.sz)] })
		out["props"] = props
	if want.call("water"):
		var water := []
		for k in range(wd._water_rects.size()):
			var r := wd._water_rects[k] as Dictionary
			if not inr.call(r.x, r.z): continue
			water.append({ "index": k, "x": Ctx.r2(r.x), "z": Ctx.r2(r.z), "width": Ctx.r2(r.width),
				"depth": Ctx.r2(r.depth), "y": Ctx.r2(r.y), "waterfall": bool(r.get("is_waterfall", false)) })
		out["water"] = water
	if want.call("spawns"):
		var sp := []
		for s in c.spawns:
			var a := (s as Dictionary).get("area", {}) as Dictionary
			var x := float(a.get("x", (float(a.get("x0", 0)) + float(a.get("x1", 0))) * 0.5))
			var z := float(a.get("z", (float(a.get("z0", 0)) + float(a.get("z1", 0))) * 0.5))
			if inr.call(x, z): sp.append(s)
		out["spawns"] = sp
	if want.call("entities"):
		var en := []
		for e in c.entities:
			if inr.call(float(e.get("x", 0)), float(e.get("z", 0))): en.append(e)
		out["entities"] = en
	if want.call("cells"):
		var pal := []
		for k in range(wd.cell_palette.size()):
			pal.append({ "value": k + 1, "texture": wd.cell_palette[k]["path"], "tile": wd.cell_palette[k]["tile"] })
		out["cells"] = { "palette": pal }
	return out


static func _usage(c: Ctx) -> Dictionary:
	var walls := {}; var objs := {}; var props := {}; var mons := {}
	for w in c.wd._walls:
		var n := c.wall_name(int(w.type)); walls[n] = int(walls.get(n, 0)) + 1
	for o in c.wd._static_objects:
		var n := c.object_name(int(o.type)); objs[n] = int(objs.get(n, 0)) + 1
	for p in c.wd._prop_instances:
		var n := str(c.wd._prop_types[int(p.type_idx)]).get_file().get_basename() if int(p.type_idx) < c.wd._prop_types.size() else "?"
		props[n] = int(props.get(n, 0)) + 1
	for s in c.spawns:
		var n := str(s.get("monster", "?")); mons[n] = int(mons.get(n, 0)) + 1
	return { "walls": walls, "objects": objs, "props": props, "spawn_monsters": mons }


# Heights at points: [[x, z], ...] -> [{x, z, h1, h2, h3, ... (every sheet the chunk has), chunk_type, painted}].
static func probe(c: Ctx, pts: Array) -> Array:
	var out := []
	for p in pts:
		var x := float(p[0]); var z := float(p[1])
		var d := { "x": x, "z": z }
		var i := c.wd._chunk_at(x, z)
		for s in range(maxi(c.wd.sheet_count(i), 3) if i >= 0 else 3):
			var g := c.ground(x, z, s)
			d[Ctx.SHEETS[s]] = null if is_nan(g) else Ctx.r2(g)
		d["chunk_type"] = Ctx.CHUNK_TYPES.get(c.wd.get_chunk_type(x, z), "?") if c.inside(x, z) else "outside"
		d["painted"] = c.wd.get_cell(x, z)
		out.append(d)
	return out


static func types(c: Ctx) -> Dictionary:
	var objs := []
	for id in c.types.object_ids():
		var d := c.types.objects[id] as Dictionary
		objs.append({ "id": id, "name": d.name, "height_per_radius": d.height_ratio, "mesh": d.mesh })
	var walls := []
	for id in c.types.wall_ids():
		var d := c.types.walls[id] as Dictionary
		walls.append({ "id": id, "name": d.name, "material": d.material, "mesh": d.mesh })
	var tex := PackedStringArray()
	for t in EditorWorldData.list_textures(): tex.append(t.get_file().get_basename())
	return {
		"walls": walls, "objects": objs, "monsters": c.monsters, "items": c.items,
		"entity_types": Ctx.ENTITY_TYPES, "layers": Ctx.LAYERS, "chunk_types": Ctx.CHUNK_TYPES.values(),
		"textures": tex, "props": EdAssetCatalog.placeable(),
	}


# What changed from a to b: terrain per chunk, the other sections as added /
# removed items (an edited item shows as one of each).
static func diff(a: Ctx, b: Ctx) -> Dictionary:
	var out := {}
	var terrain := []
	if a.wd.chunk_cells == b.wd.chunk_cells:
		for i in range(b.wd._chunks.size()):
			var key := b.wd._chunk_grid(i)
			var j := _chunk_index(a.wd, key)
			if j < 0:
				terrain.append({ "grid": [key.x, key.y], "change": "added" })
				continue
			var ca := a.wd._chunks[j] as Dictionary; var cb := b.wd._chunks[i] as Dictionary
			var d := { "grid": [key.x, key.y] }
			if int(ca.type) != int(cb.type): d["type"] = [Ctx.CHUNK_TYPES.get(int(ca.type)), Ctx.CHUNK_TYPES.get(int(cb.type))]
			for s in Ctx.SHEETS:
				var ha: PackedFloat32Array = ca.get(s, PackedFloat32Array()); var hb: PackedFloat32Array = cb.get(s, PackedFloat32Array())
				if ha.size() != hb.size():
					if ha.size() != 0 or hb.size() != 0: d[s] = "sheet added/removed"
					continue
				var n := 0; var mx := 0.0
				for k in range(ha.size()):
					var x := ha[k]; var y := hb[k]
					if is_nan(x) and is_nan(y): continue
					if is_nan(x) != is_nan(y) or absf(x - y) > 0.001:
						n += 1
						if not is_nan(x) and not is_nan(y): mx = maxf(mx, absf(x - y))
				if n > 0: d[s] = { "vertices": n, "max_delta": Ctx.r2(mx) }
			var pa: PackedByteArray = ca.get("cells", PackedByteArray()); var pb: PackedByteArray = cb.get("cells", PackedByteArray())
			if pa != pb: d["painted_cells_changed"] = true
			if d.size() > 1: terrain.append(d)
	else:
		terrain.append("different chunk_cells: terrain not compared")
	out["terrain"] = terrain
	out["walls"] = _set_diff(_walls_view(a), _walls_view(b))
	out["objects"] = _set_diff(_list_view(a.wd._static_objects, func(o): return { "type": a.object_name(int(o.type)), "x": Ctx.r2(o.x), "z": Ctx.r2(o.z), "radius": Ctx.r2(o.radius), "layer": int(o.get("layer", 0)) }),
		_list_view(b.wd._static_objects, func(o): return { "type": b.object_name(int(o.type)), "x": Ctx.r2(o.x), "z": Ctx.r2(o.z), "radius": Ctx.r2(o.radius), "layer": int(o.get("layer", 0)) }))
	out["props"] = _set_diff(_props_view(a), _props_view(b))
	out["water"] = _set_diff(_list_view(a.wd._water_rects, _round_all), _list_view(b.wd._water_rects, _round_all))
	out["spawns"] = _set_diff(_list_view(a.spawns, func(s): return s), _list_view(b.spawns, func(s): return s))
	out["entities"] = _set_diff(_list_view(a.entities, func(s): return s), _list_view(b.entities, func(s): return s))
	return out


static func _chunk_index(wd: EditorWorldData, key: Vector2i) -> int:
	var ax := key.x - wd.origin_cx; var az := key.y - wd.origin_cz
	if ax < 0 or az < 0 or ax >= wd.chunks_x or az >= wd.chunks_z: return -1
	return az * wd.chunks_x + ax


static func _round_all(d: Dictionary) -> Dictionary:
	var o := {}
	for k in d: o[k] = Ctx.r2(d[k]) if (d[k] is float) else d[k]
	return o


static func _walls_view(c: Ctx) -> Array:
	return _list_view(c.wd._walls, func(w):
		var l := Ctx.wall_line(w)
		return { "type": c.wall_name(int(w.type)), "from": [Ctx.r2(l.from.x), Ctx.r2(l.from.y)], "to": [Ctx.r2(l.to.x), Ctx.r2(l.to.y)],
			"thickness": Ctx.r2(l.thickness), "height": Ctx.r2(w.height), "base_y": Ctx.r2(c.wall_ground(w.x, w.z) + float(w.y_offset)) })


static func _props_view(c: Ctx) -> Array:
	return _list_view(c.wd._prop_instances, func(p):
		var scene := str(c.wd._prop_types[int(p.type_idx)]) if int(p.type_idx) < c.wd._prop_types.size() else "?"
		return { "scene": scene.get_file(), "x": Ctx.r2(p.x), "y": Ctx.r2(p.y), "z": Ctx.r2(p.z) })


static func _list_view(list: Array, f: Callable) -> Array:
	var out := []
	for e in list: out.append(f.call(e))
	return out


static func _set_diff(a: Array, b: Array, cap: int = 50) -> Dictionary:
	var ca := {}
	for e in a:
		var k := JSON.stringify(e, "", true); ca[k] = int(ca.get(k, 0)) + 1
	var added := []; var n_added := 0
	for e in b:
		var k := JSON.stringify(e, "", true)
		if int(ca.get(k, 0)) > 0: ca[k] = int(ca[k]) - 1
		else:
			n_added += 1
			if added.size() < cap: added.append(e)
	var removed := []; var n_removed := 0
	for k in ca:
		for _r in range(int(ca[k])):
			n_removed += 1
			if removed.size() < cap: removed.append(JSON.parse_string(k))
	var d := { "added": n_added, "removed": n_removed }
	if n_added > 0: d["added_items"] = added
	if n_removed > 0: d["removed_items"] = removed
	return d
