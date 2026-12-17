extends SceneTree

# The AI / command-line interface to the world editor: run it through the
# `world` wrapper next to this file (it picks --headless, passes the caller's
# directory and collects the JSON result). README.md is the reference.
#
#   world types
#   world inspect  <world.bin> [--only walls,objects,...] [--region x0,z0,x1,z1]
#   world probe    <world.bin> x,z [x,z ...]
#   world validate <world.bin>
#   world apply    <world.bin> <edits.json> [--out other.bin] [--dry-run]
#   world new      <world.bin> [--chunks 2x2] [--cells 128] [--cell-size 0.5] [--height 0]
#   world diff     <a.bin> <b.bin>
#   world rotate   <world.bin> --deg 90|180|270|-90 [--out other.bin] [--force]
#   world render   <world.bin> <shots.json> [--out dir] [--markers]
#
# Every command writes one JSON object (to $WORLD_RESULT, else stdout) and
# exits 0 when it worked, 1 when it didn't ("ok": false + "error").

const Ctx := preload("res://world_editor/agent/world_ctx.gd")
const Ops := preload("res://world_editor/agent/world_ops.gd")
const Check := preload("res://world_editor/agent/world_check.gd")
const Info := preload("res://world_editor/agent/world_info.gd")
const TerrainScript := preload("res://world/terrain.gd")
const SpawnTool := preload("res://world_editor/tools/spawn_tool.gd")
const EntityTool := preload("res://world_editor/tools/entity_tool.gd")

const SETTLE_FRAMES := 150   # frames a render shot waits for chunks to stream in

var _render: Dictionary = {}


func _init() -> void:
	var argv := OS.get_cmdline_user_args()
	var cmd := argv[0] if argv.size() > 0 else "help"
	var pos := []
	var flags := {}
	var k := 1
	while k < argv.size():
		var a := argv[k]
		if a.begins_with("--"):
			var name := a.trim_prefix("--")
			if "=" in name:
				flags[name.get_slice("=", 0)] = name.get_slice("=", 1)
			elif k + 1 < argv.size() and not argv[k + 1].begins_with("--") and not name in ["dry-run", "markers"]:
				flags[name] = argv[k + 1]
				k += 1
			else:
				flags[name] = true
		else:
			pos.append(a)
		k += 1
	var res: Variant
	match cmd:
		"types": res = _types()
		"inspect": res = _inspect(pos, flags)
		"probe": res = _probe(pos)
		"validate": res = _validate(pos)
		"apply": res = _apply(pos, flags)
		"new": res = _new(pos, flags)
		"diff": res = _diff(pos)
		"rotate": res = _rotate(pos, flags)
		"render":
			res = _start_render(pos, flags)
			if res == null: return   # runs in _process, finishes itself
		_: res = _fail("unknown command '%s' — types, inspect, probe, validate, apply, new, diff, rotate, render (see world_editor/agent/README.md)" % cmd)
	_finish(res)


func _finish(res: Dictionary) -> void:
	if not res.has("ok"): res["ok"] = true
	var text := JSON.stringify(res, "  ", false) + "\n"
	var dest := OS.get_environment("WORLD_RESULT")
	if dest.is_empty():
		print(text)
	else:
		var f := FileAccess.open(dest, FileAccess.WRITE)
		f.store_string(text)
		f.close()
	quit(0 if res.ok else 1)


static func _fail(msg: String, extra: Dictionary = {}) -> Dictionary:
	var d := { "ok": false, "error": msg }
	d.merge(extra)
	return d


static func _ctx() -> Ctx:
	var c := Ctx.new()
	c.load_tables()
	return c


static func _floats(s: String) -> Array:
	var out := []
	for p in s.split(","): out.append(float(p.strip_edges()))
	return out


func _types() -> Dictionary:
	return Info.types(_ctx())


func _inspect(pos: Array, flags: Dictionary) -> Dictionary:
	if pos.is_empty(): return _fail("usage: world inspect <world.bin> [--only walls,objects,props,water,spawns,entities,chunks,cells] [--region x0,z0,x1,z1]")
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var only := PackedStringArray()
	if flags.has("only"):
		for s in str(flags["only"]).split(","):
			if not s in Info.SECTIONS: return _fail("unknown section '%s' — %s" % [s, ", ".join(Info.SECTIONS)])
			only.append(s)
	var region := Rect2()
	if flags.has("region"):
		var r := _floats(str(flags["region"]))
		if r.size() != 4: return _fail("--region is x0,z0,x1,z1")
		region = Rect2(Vector2(minf(r[0], r[2]), minf(r[1], r[3])), Vector2(absf(r[2] - r[0]), absf(r[3] - r[1])))
	return Info.inspect(c, only, region)


func _probe(pos: Array) -> Dictionary:
	if pos.size() < 2: return _fail("usage: world probe <world.bin> x,z [x,z ...]")
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var pts := []
	for p in pos.slice(1): pts.append(_floats(p))
	return { "points": Info.probe(c, pts) }


func _validate(pos: Array) -> Dictionary:
	if pos.is_empty(): return _fail("usage: world validate <world.bin>")
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var issues := Check.run(c)
	# Round trip: what the editor writes must read back the same.
	var tmp := OS.get_cache_dir().path_join("world_cli_roundtrip_%d.bin" % OS.get_process_id())
	var rt := "ok"
	var save_err := c.save_world(tmp)
	if save_err != "":
		rt = save_err
	else:
		var c2 := _ctx()
		var e2 := c2.load_world(tmp)
		if e2 != "": rt = e2
		else:
			for f in ["_walls", "_static_objects", "_prop_instances", "_water_rects", "_chunks"]:
				if (c.wd.get(f) as Array).size() != (c2.wd.get(f) as Array).size():
					rt = "%s count changed on save/reload" % f
		for f in [tmp, EditorWorldData.cells_path_for(tmp), Ctx.spawns_path(tmp), Ctx.entities_path(tmp)]:
			DirAccess.remove_absolute(f)
	if rt != "ok":
		issues.append({ "severity": "error", "what": "file", "msg": "round trip: " + rt })
	return { "ok": Check.count(issues, "error") == 0, "errors": Check.count(issues, "error"),
		"warnings": Check.count(issues, "warning"), "issues": issues }


func _apply(pos: Array, flags: Dictionary) -> Dictionary:
	if pos.size() < 2: return _fail("usage: world apply <world.bin> <edits.json> [--out other.bin] [--dry-run]")
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var ops_path := Ctx.abs_path(pos[1])
	var text := FileAccess.get_file_as_string(ops_path)
	if text.is_empty(): return _fail("cannot read edits file " + ops_path)
	var ops: Variant = JSON.parse_string(text)
	if ops is Dictionary: ops = [ops]
	if not ops is Array: return _fail("edits file is not a JSON array of edits")
	var before := {}
	for i in Check.run(c): before[Check.key(i)] = true
	var res := Ops.apply(c, ops)
	if not res.ok:
		return _fail(res.error, { "at": res.at, "applied_before_failure": res.applied, "saved": false })
	var after := Check.run(c)
	var new_errors := []
	var new_warnings := []
	for i in after:
		if before.has(Check.key(i)): continue
		if i.severity == "error": new_errors.append(i)
		else: new_warnings.append(i)
	var out := { "applied": res.applied, "new_errors": new_errors, "new_warnings": new_warnings,
		"counts": { "walls": c.wd._walls.size(), "objects": c.wd._static_objects.size(),
			"props": c.wd._prop_instances.size(), "water": c.wd._water_rects.size(),
			"spawns": c.spawns.size(), "entities": c.entities.size() } }
	if not new_errors.is_empty():
		out["ok"] = false
		out["error"] = "the edits add %d error(s) — nothing saved" % new_errors.size()
		out["saved"] = false
		return out
	if flags.has("dry-run"):
		out["saved"] = false
		return out
	var dest := Ctx.abs_path(str(flags["out"])) if flags.has("out") else c.path
	if FileAccess.file_exists(dest):
		out["backup"] = c.backup(dest, text)
	var se := c.save_world(dest)
	if se != "": return _fail(se, out)
	out["saved"] = dest
	return out


func _new(pos: Array, flags: Dictionary) -> Dictionary:
	if pos.is_empty(): return _fail("usage: world new <world.bin> [--chunks 2x2] [--cells 128] [--cell-size 0.5] [--height 0]")
	var dest := Ctx.abs_path(pos[0])
	if FileAccess.file_exists(dest) and not flags.has("force"): return _fail(dest + " exists (--force to replace it)")
	var dims := str(flags.get("chunks", "2x2")).split("x")
	var c := _ctx()
	c.new_world(dest, int(dims[0]), int(dims[1]), int(flags.get("cells", 128)), float(flags.get("cell-size", 0.5)), float(flags.get("height", 0.0)))
	var se := c.save_world(dest)
	if se != "": return _fail(se)
	return { "saved": dest, "bounds": [c.bounds().position.x, c.bounds().position.y, c.bounds().end.x, c.bounds().end.y] }


func _diff(pos: Array) -> Dictionary:
	if pos.size() < 2: return _fail("usage: world diff <a.bin> <b.bin>")
	var a := _ctx()
	var e := a.load_world(pos[0])
	if e != "": return _fail(e)
	var b := _ctx()
	e = b.load_world(pos[1])
	if e != "": return _fail(e)
	return Info.diff(a, b)


# Turns a whole world (terrain, painted cells, everything on it and its
# sidecars) in quarter turns clockwise seen from above, north up, inside its
# own footprint — the editor's import rotation, saved as a world of its own.
func _rotate(pos: Array, flags: Dictionary) -> Dictionary:
	var usage := "usage: world rotate <world.bin> --deg 90|180|270|-90 [--out other.bin] [--force]"
	if pos.is_empty() or not flags.has("deg"): return _fail(usage)
	var deg := int(str(flags["deg"]))
	if deg % 90 != 0: return _fail("--deg must be a multiple of 90 (clockwise seen from above)")
	var turns := posmod(deg / 90, 4)
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var dest := Ctx.abs_path(str(flags["out"])) if flags.has("out") else c.path
	if dest != c.path and FileAccess.file_exists(dest) and not flags.has("force"):
		return _fail(dest + " exists (--force to replace it)")
	var foot := c.wd.footprint()
	c.wd.rotate_quarter_turns(turns)
	for s in c.spawns:
		if (s as Dictionary).has("area"): SpawnTool.turn_area(s["area"] as Dictionary, turns, foot)
	for en in c.entities:
		if (en as Dictionary).has("x") and (en as Dictionary).has("z"): EntityTool.turn_entity(en as Dictionary, turns, foot)
	var out := { "turns_clockwise": turns, "chunks": [c.wd.chunks_x, c.wd.chunks_z],
		"bounds": [c.bounds().position.x, c.bounds().position.y, c.bounds().end.x, c.bounds().end.y] }
	if FileAccess.file_exists(dest):
		out["backup"] = c.backup(dest, "rotate %d" % deg)
		# Its painted chunks are keyed by grid coord: written afresh, not merged into.
		DirAccess.remove_absolute(EditorWorldData.cells_path_for(dest))
	var se := c.save_world(dest)
	if se != "": return _fail(se, out)
	out["saved"] = dest
	return out


# ── render ─────────────────────────────────────────────────────────────────────
# Shots (JSON array), each one of:
#   {"name", "eye":[x,z], "height":1.7 (above ground), "look_at":[x,z] | "yaw":deg, "pitch":-10, "fov":70}
#   {"name", "map":[x0,z0,x1,z1]}   straight down, orthographic, fits the rect
# Drawn through the game's own terrain (world/terrain.gd), as players see it.

func _start_render(pos: Array, flags: Dictionary) -> Variant:
	if pos.size() < 2: return _fail("usage: world render <world.bin> <shots.json> [--out dir] [--markers]")
	if DisplayServer.get_name() == "headless": return _fail("render needs a display (the wrapper runs it without --headless; is DISPLAY set?)")
	var c := _ctx()
	var e := c.load_world(pos[0])
	if e != "": return _fail(e)
	var shots: Variant = JSON.parse_string(FileAccess.get_file_as_string(Ctx.abs_path(pos[1])))
	if shots is Dictionary: shots = [shots]
	if not shots is Array or (shots as Array).is_empty(): return _fail("shots file is not a JSON array of shots")
	var out_dir := Ctx.abs_path(str(flags.get("out", "renders")))
	DirAccess.make_dir_recursive_absolute(out_dir)

	var root3d := Node3D.new()
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.55, 0.7, 0.9)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.7, 0.75, 0.8)
	root3d.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	root3d.add_child(sun)
	var terrain := TerrainScript.new()
	terrain.world_path = c.path
	root3d.add_child(terrain)
	var cam := Camera3D.new()
	root3d.add_child(cam)
	if flags.has("markers"): _add_markers(c, root3d)
	get_root().add_child(root3d)
	get_root().size = Vector2i(int(flags.get("width", 1280)), int(flags.get("height", 720)))
	cam.current = true
	_render = { "c": c, "cam": cam, "shots": shots, "i": -1, "wait": 0, "out_dir": out_dir, "files": [] }
	return null


func _process(_delta: float) -> bool:
	if _render.is_empty(): return false
	var r := _render
	if r.i < 0 or r.wait >= SETTLE_FRAMES:
		if r.i >= 0:
			var shot := r.shots[r.i] as Dictionary
			var file := (r.out_dir as String).path_join("%s.png" % str(shot.get("name", "shot%d" % r.i)))
			get_root().get_texture().get_image().save_png(file)
			(r.files as Array).append(file)
		r.i += 1
		r.wait = 0
		if r.i >= (r.shots as Array).size():
			_render = {}
			_finish({ "files": r.files })
			return true
		var err := _aim(r.c, r.cam, r.shots[r.i] as Dictionary)
		if err != "":
			_render = {}
			_finish(_fail("shot %d: %s" % [r.i, err], { "files": r.files }))
			return true
	r.wait += 1
	return false


func _aim(c: Ctx, cam: Camera3D, s: Dictionary) -> String:
	if s.has("map"):
		var m := s["map"] as Array
		var x0 := float(m[0]); var z0 := float(m[1]); var x1 := float(m[2]); var z1 := float(m[3])
		cam.projection = Camera3D.PROJECTION_ORTHOGONAL
		var aspect := float(get_root().size.x) / float(get_root().size.y)
		cam.size = maxf(absf(z1 - z0), absf(x1 - x0) / aspect)   # vertical extent
		# Just above the highest ground in view: the game's distance fog
		# swallows anything much further than that.
		var top := -INF
		for i in range(17):
			for j in range(17):
				var g := c.ground(lerpf(x0, x1, i / 16.0), lerpf(z0, z1, j / 16.0), 0)
				if not is_nan(g): top = maxf(top, g)
		if top == -INF: top = 0.0
		cam.near = 0.5
		cam.far = 200.0
		cam.position = Vector3((x0 + x1) * 0.5, top + 25.0, (z0 + z1) * 0.5)
		cam.rotation_degrees = Vector3(-90, 0, 0)   # up in the image = -z
		return ""
	if not s.has("eye"): return "a shot needs 'eye' [x, z] or 'map' [x0, z0, x1, z1]"
	var e := Ctx.v2(s["eye"])
	var g := c.ground(e.x, e.y, 0)
	if is_nan(g): g = 0.0
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = float(s.get("fov", 70.0))
	cam.near = 0.05
	cam.far = 1000.0
	cam.position = Vector3(e.x, (float(s["y"]) if s.has("y") else g + float(s.get("height", 1.7))), e.y)
	if s.has("look_at"):
		var la := s["look_at"] as Array
		var ty := float(la[2]) if la.size() > 2 else cam.position.y - 0.3
		var t := Vector3(float(la[0]), ty, float(la[1])) if la.size() == 2 else Vector3(float(la[0]), float(la[1]), float(la[2]))
		if t.is_equal_approx(cam.position): return "look_at is the eye"
		cam.look_at_from_position(cam.position, t, Vector3.UP)
	else:
		cam.rotation_degrees = Vector3(float(s.get("pitch", -10.0)), float(s.get("yaw", 0.0)), 0.0)
	return ""


# Spawn areas (red discs/boxes just above the grass), chests (yellow cubes),
# berry bushes (green cubes): markers so a render shows where the
# server-side things are.
func _add_markers(c: Ctx, parent: Node3D) -> void:
	var mat := func(col: Color) -> StandardMaterial3D:
		var m := StandardMaterial3D.new()
		m.albedo_color = col
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		return m
	for s in c.spawns:
		var a := (s as Dictionary).get("area", {}) as Dictionary
		var mi := MeshInstance3D.new()
		if a.has("radius"):
			var cyl := CylinderMesh.new()
			cyl.top_radius = float(a["radius"]); cyl.bottom_radius = float(a["radius"]); cyl.height = 0.1
			mi.mesh = cyl
			mi.position = Vector3(float(a["x"]), float(s.get("y", 0)) + 0.9, float(a["z"]))
		else:
			var box := BoxMesh.new()
			box.size = Vector3(absf(float(a["x1"]) - float(a["x0"])), 0.1, absf(float(a["z1"]) - float(a["z0"])))
			mi.mesh = box
			mi.position = Vector3((float(a["x0"]) + float(a["x1"])) * 0.5, float(s.get("y", 0)) + 0.9, (float(a["z0"]) + float(a["z1"])) * 0.5)
		mi.material_override = mat.call(Color(1, 0.2, 0.1, 0.35))
		parent.add_child(mi)
	for en in c.entities:
		var e := en as Dictionary
		var mi := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(1, 1, 1)
		mi.mesh = box
		var x := float(e.get("x", 0)); var z := float(e.get("z", 0))
		var g := c.ground(x, z, 0)
		mi.position = Vector3(x, (float(e["y"]) if e.has("y") else (0.0 if is_nan(g) else g)) + 0.5, z)
		mi.material_override = mat.call(Color(1, 0.85, 0.1, 0.6) if e.get("type") == "Chest" else Color(0.2, 0.9, 0.3, 0.6))
		parent.add_child(mi)
