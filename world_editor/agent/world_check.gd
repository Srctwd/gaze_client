extends RefCounted

# `world validate`: everything a world can get wrong that the editor and
# game won't tell you about (or only by a thing silently not showing up).
# Each issue: {severity: "error" | "warning", what, index?, at?: [x, z], msg}.
# `world apply` refuses to save when its edits ADD an error (key()).

const Ctx := preload("res://world_editor/agent/world_ctx.gd")


static func run(c: Ctx) -> Array:
	var out := []
	var wd := c.wd
	var b := c.bounds()

	# Terrain: a cave floor above its ceiling, on any level.
	for i in range(wd._chunks.size()):
		var ch := wd._chunks[i] as Dictionary
		if not EditorWorldData.is_cave_type(ch["type"]): continue
		for kf in range(2, EditorWorldData.chunk_sheet_count(ch), 2):
			var hc: PackedFloat32Array = ch[EditorWorldData.sheet_name(kf - 1)]
			var hf: PackedFloat32Array = ch[EditorWorldData.sheet_name(kf)]
			var bad := 0
			for j in range(mini(hc.size(), hf.size())):
				if not is_nan(hc[j]) and not is_nan(hf[j]) and hf[j] > hc[j] + 0.01: bad += 1
			if bad > 0:
				out.append(_issue("warning", "chunk", i, wd._chunk_origin(i), "%d level-%d floor vertices (%s) are above its ceiling (%s)"
					% [bad, kf / 2, EditorWorldData.sheet_name(kf), EditorWorldData.sheet_name(kf - 1)]))

	for k in range(wd._walls.size()):
		var w := wd._walls[k] as Dictionary
		var at := Vector3(w.x, 0, w.z)
		for f in ["x", "z", "half_x", "half_z", "rot_y", "height", "y_offset"]:
			if not is_finite(float(w[f])):
				out.append(_issue("error", "wall", k, at, "%s is %s — the wall won't show (NaN y_offset: a re-based wall over a hole)" % [f, str(w[f])]))
		if float(w.height) <= 0.0 or float(w.half_x) <= 0.0 or float(w.half_z) <= 0.0:
			out.append(_issue("error", "wall", k, at, "zero or negative size"))
		if not c.types.walls.has(int(w.type)):
			out.append(_issue("error", "wall", k, at, "unknown wall type %d" % int(w.type)))
		if not b.has_point(Vector2(w.x, w.z)):
			out.append(_issue("warning", "wall", k, at, "centre outside the world"))
		elif is_nan(c.ground(w.x, w.z)):
			out.append(_issue("warning", "wall", k, at, "centre over a hole: its base counts from y = 0 (y_offset %.2f)" % float(w.y_offset)))

	for k in range(wd._static_objects.size()):
		var o := wd._static_objects[k] as Dictionary
		var at := Vector3(o.x, 0, o.z)
		if not c.types.objects.has(int(o.type)):
			out.append(_issue("error", "object", k, at, "unknown object type %d (not in object_types.json)" % int(o.type)))
		if not (is_finite(float(o.x)) and is_finite(float(o.z)) and float(o.radius) > 0.0):
			out.append(_issue("error", "object", k, at, "bad position or radius"))
		elif not b.has_point(Vector2(o.x, o.z)):
			out.append(_issue("error", "object", k, at, "outside the world"))
		elif is_nan(c.ground(o.x, o.z, int(o.get("layer", 0)))):
			out.append(_issue("warning", "object", k, at, "no %s under it: it falls to the sheet below" % Ctx.layer_name(int(o.get("layer", 0)))))

	for k in range(wd._prop_instances.size()):
		var p := wd._prop_instances[k] as Dictionary
		var at := Vector3(p.x, p.y, p.z)
		var ti := int(p.type_idx)
		if ti >= wd._prop_types.size():
			out.append(_issue("error", "prop", k, at, "scene index %d out of range" % ti))
			continue
		var scene := str(wd._prop_types[ti])
		if not ResourceLoader.exists(scene):
			out.append(_issue("error", "prop", k, at, "scene missing: " + scene))
		if not (is_finite(float(p.x)) and is_finite(float(p.y)) and is_finite(float(p.z))):
			out.append(_issue("error", "prop", k, at, "position is not a number"))
			continue
		var lowest := INF
		for s in range(3):
			var g := c.ground(p.x, p.z, s)
			if not is_nan(g): lowest = minf(lowest, g)
		if lowest < INF and float(p.y) < lowest - 1.0:
			out.append(_issue("warning", "prop", k, at, "%.1f m under the lowest ground here (%s)" % [lowest - float(p.y), scene.get_file()]))

	for k in range(wd._water_rects.size()):
		var r := wd._water_rects[k] as Dictionary
		if float(r.width) <= 0.0 or float(r.depth) <= 0.0 or not is_finite(float(r.y)):
			out.append(_issue("error", "water", k, Vector3(r.x, 0, r.z), "bad size or height"))

	var names := {}
	for k in range(c.spawns.size()):
		var s := c.spawns[k] as Dictionary
		var a := s.get("area", {}) as Dictionary
		var ctr := Vector2(float(a.get("x", (float(a.get("x0", 0)) + float(a.get("x1", 0))) * 0.5)),
			float(a.get("z", (float(a.get("z0", 0)) + float(a.get("z1", 0))) * 0.5)))
		var at := Vector3(ctr.x, float(s.get("y", 0)), ctr.y)
		var nm := str(s.get("name", ""))
		if nm.is_empty(): out.append(_issue("error", "spawn", k, at, "no name"))
		elif names.has(nm): out.append(_issue("error", "spawn", k, at, "duplicate name " + nm))
		names[nm] = true
		if c.monster_name(str(s.get("monster", ""))).is_empty():
			out.append(_issue("error", "spawn", k, at, "unknown monster %s" % str(s.get("monster"))))
		if not (a.has("radius") or a.has("x0")):
			out.append(_issue("error", "spawn", k, at, "area is neither {x,z,radius} nor {x0,z0,x1,z1}"))
		if not b.has_point(ctr):
			out.append(_issue("error", "spawn", k, at, "area centre outside the world"))
			continue
		var y := float(s.get("y", 0))
		for wi in range(wd._walls.size()):
			var w := wd._walls[wi] as Dictionary
			var base := c.wall_ground(w.x, w.z) + float(w.y_offset)
			if y >= base - 0.1 and y < base + float(w.height) and Ctx.in_wall(w, ctr.x, ctr.y):
				out.append(_issue("error", "spawn", k, at, "%s's centre is inside wall %d (%s)" % [nm, wi, c.wall_name(int(w.type))]))
				break

	var chest_ids := {}
	for k in range(c.entities.size()):
		var e := c.entities[k] as Dictionary
		var at := Vector3(float(e.get("x", 0)), float(e.get("y", 0)), float(e.get("z", 0)))
		var t := str(e.get("type", ""))
		if not t in Ctx.ENTITY_TYPES:
			out.append(_issue("error", "entity", k, at, "unknown type " + t))
		if not b.has_point(Vector2(at.x, at.z)):
			out.append(_issue("error", "entity", k, at, "outside the world"))
		if t == "Chest":
			var id := int(e.get("id", 0))
			if chest_ids.has(id): out.append(_issue("error", "entity", k, at, "duplicate chest id %d" % id))
			chest_ids[id] = true
			for it in e.get("items", []):
				if c.item_name(str((it as Dictionary).get("item", ""))).is_empty():
					out.append(_issue("error", "entity", k, at, "unknown item %s" % str(it.get("item"))))

	for k in range(wd.cell_palette.size()):
		var pth := str(wd.cell_palette[k]["path"])
		if EditorWorldData.resolve_texture_path(pth).is_empty():
			out.append(_issue("warning", "cells", k, Vector3.ZERO, "palette texture missing: " + pth))
	return out


static func _issue(sev: String, what: String, index: int, at: Vector3, msg: String) -> Dictionary:
	var d := { "severity": sev, "what": what, "index": index, "msg": msg }
	if at != Vector3.ZERO: d["at"] = [Ctx.r2(at.x), Ctx.r2(at.z)]
	return d


# Identity of an issue for "did the edits add it" (index-free: removing an
# earlier item shifts indices).
static func key(i: Dictionary) -> String:
	return "%s|%s|%s|%s" % [i.severity, i.what, str(i.get("at", "")), i.msg]


static func count(issues: Array, sev: String) -> int:
	var n := 0
	for i in issues:
		if (i as Dictionary).severity == sev: n += 1
	return n
