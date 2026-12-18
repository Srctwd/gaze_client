# Stylised low-poly grass on the terrain's tileable_grass ground: tufts of
# BLADES_NEAR (28) tapered blades (built here in code — 3 triangles a blade, optional grass_blade.png detail — blade_detail, off),
# scattered over every cell whose ground texture is tileable_grass (the
# default unpainted ground or a painted tileable_grass cell) and drawn as
# MultiMeshes with grass.gdshader: root colour = the ground under it, so
# blades grow out of the terrain seamlessly, brightening to a warm tip; wind
# waves + gusts roll across the field and the player pushes blades aside.
#
# Placement runs on terrain.gd's worker threads (build_chunk — pure data);
# nodes are made on the main thread (make_nodes). Draw cost is kept down by:
# - big patches (PATCH m a side, so a 64 m chunk is 16 patches, one draw each; 16 m
#   measured best on GPU: 32 m cut draws 44 -> 15 but kept the near LOD on
#   further (+80% triangles, +0.07 ms); 64 m doubled both),
# - 3 LODs per patch, swapped by visibility range (only one draws at a time):
#   near = every tuft with the full tuft mesh, mid = the tufts whose random
#   rank is under MID_KEEP with a thinner tuft, far = under FAR_KEEP with the
#   thinnest one. Instances are sorted by that rank, so a LOD's tufts are a
#   prefix of the patch's buffer.
# - the shader thinning tufts by distance with the same rank (density() in
#   grass.gdshader), so each LOD's dropped tufts have already sunk away
#   before its patch swaps — no popping — and sinking the last ones into the
#   ground between FADE_START and FADE_END.

const _GROUND_TEX   = preload("res://assets/textures/tileable_grass.png")
const _SHADER       = preload("res://world/grass.gdshader")
const _BLADE_TEX    = preload("res://assets/textures/grass_blade.png")   # tools/textures/make_grass_blade.py

# A cell's texture counts as "tiledgrass" when its path contains this.
const GRASS_TEXTURE_KEY := "tileable_grass"

const HEIGHT        := 0.8    # metres, tallest blade of a tuft at scale 1
const HEIGHT_JITTER := 0.10   # ± fraction per tuft (blades vary more within one)
# Tufts are SPACING-sided squares that tile the ground edge to edge (each
# chunk's side split evenly), blades spread evenly inside: no overlaps
# piling up, no bald gaps between tufts or at chunk edges.
const SPACING       := 0.9    # metres, tuft side (rounded to fit the chunk)
const PATCH         := 16.0   # metres per MultiMesh patch side
# Tuft mesh: blades per LOD (the mid/far tufts are the first blades of the
# near one, so a swap only thins it).
const BLADES_NEAR   := 28
const BLADES_MID    := 14
const BLADES_FAR    := 8
const BLADE_WIDTH   := 0.04   # metres, half width at the root
# Every tuft instance shares one mesh, so grass.gdshader breaks the pattern up
# per tuft and blade (hashed from the tuft's position): each tuft keeps
# between BLADE_KEEP_MIN and all of its blades (also following broad field
# noise, for thicker and thinner patches), moves each blade up to
# ± BLADE_JITTER of the tuft's side and scales its height by
# 1 ± BLADE_HEIGHT_VAR, plus 1 ± FIELD_HEIGHT_VAR from broad noise (longer
# and shorter stretches of field).
const BLADE_KEEP_MIN   := 0.55
const BLADE_JITTER     := 0.35
const BLADE_HEIGHT_VAR := 0.45
const FIELD_HEIGHT_VAR := 0.35
const SHOULDER_T    := 0.65   # blade height where the sides end and the point starts
const SHOULDER_W    := 1.0    # half width there, × root (1 = straight, uniform sides)
# Distance thinning (must match grass.gdshader's density()): every tuft to
# THIN_A, half of them (rank < MID_KEEP) by THIN_B, FAR_KEEP of them by THIN_C
# and on to the fade.
const THIN_A        := 14.0
const THIN_B        := 24.0
const THIN_C        := 42.0
const MID_KEEP      := 0.6
const FAR_KEEP      := 0.25
const FADE_START    := 70.0   # the last tufts start sinking into the ground
const FADE_END      := 90.0
# Skip cliffs: max height step (metres) between neighbouring height samples.
const MAX_STEP      := 0.45
# Blades stay off anything built at ground level (walls, floors): a box
# whose bottom is below ground + this and top above ground - BOX_BELOW.
const BOX_ABOVE     := 0.6
const BOX_BELOW     := 0.3

static var _meshes: Array = []   # [near, mid, far] ArrayMesh
static var _material: ShaderMaterial = null


# Main thread, once: true when the meshes and material are ready.
static func ready() -> bool:
	if _material != null: return true
	_meshes = [_build_tuft(BLADES_NEAR), _build_tuft(BLADES_MID), _build_tuft(BLADES_FAR)]
	_material = _make_material()
	return true


# The player's position, for blades to bend away from (shared material).
static func set_push(pos: Vector3) -> void:
	if _material != null:
		_material.set_shader_parameter("push_pos", pos)


# The shared blade material (null until the first grass is built), for live
# tuning (ui/grass_tuner.gd, the /grass chat command).
static func material() -> ShaderMaterial:
	return _material


# --- tuft mesh ---------------------------------------------------------------

# One tuft, tallest blade 1 high (instances scale it by HEIGHT), roots
# spread evenly over a SPACING / HEIGHT square so tufts tile. Each blade is
# 3 triangles: two from the root to the shoulder, one to the point. Roots
# follow the R2 low-discrepancy sequence, so the first `count` blades — the
# mid/far LOD meshes, subsets of the near one — are spread evenly too.
# COLOR.r = per-blade random, COLOR.g = height along
# the blade 0..1, COLOR.b = across the blade 0..1. NORMAL = which way the
# vertex sits off the blade's spine (horizontal unit vector) and UV.x how far
# (tuft units), so the shader can widen blades with distance; UV.y = the
# blade's height (tuft units), so the shader can resize it from its root.
static func _build_tuft(count: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1234
	var side_len := SPACING / HEIGHT
	var hw := BLADE_WIDTH / HEIGHT
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var norms := PackedVector3Array()
	for i in count:
		var root := Vector3(fposmod(0.5 + i * 0.7548777, 1.0) - 0.5, 0.0,
			fposmod(0.5 + i * 0.5698403, 1.0) - 0.5) * side_len
		var h := rng.randf_range(0.7, 1.0)
		# Lean a random way, curving over.
		var ang := rng.randf() * TAU
		var lean_dir := Vector2(cos(ang), sin(ang))
		var lean := rng.randf_range(0.2, 0.6) * h
		var face := rng.randf() * TAU               # the blade's flat side
		var side := Vector3(cos(face), 0.0, sin(face)) * hw
		var rnd := rng.randf()
		# Two triangles from the root up to the shoulder (SHOULDER_T up,
		# SHOULDER_W of the root width: straight sides), one to the
		# point. The spine curves over as lean * t^1.8.
		var sh := root + Vector3(lean_dir.x * lean * pow(SHOULDER_T, 1.8), h * SHOULDER_T, lean_dir.y * lean * pow(SHOULDER_T, 1.8))
		var tip := root + Vector3(lean_dir.x * lean, h, lean_dir.y * lean)
		var sh_side := side * SHOULDER_W
		var st := SHOULDER_T
		# [spine point, off-spine vector, height, across]
		var tri := [
			[root, -side, 0.0, 0.0], [root, side, 0.0, 1.0], [sh, sh_side, st, 1.0],
			[root, -side, 0.0, 0.0], [sh, sh_side, st, 1.0], [sh, -sh_side, st, 0.0],
			[sh, -sh_side, st, 0.0], [sh, sh_side, st, 1.0], [tip, Vector3.ZERO, 1.0, 0.5],
		]
		for v in tri:
			var off: Vector3 = v[1]
			verts.append((v[0] as Vector3) + off)
			cols.append(Color(rnd, v[2], v[3]))
			uvs.append(Vector2(off.length(), h))
			norms.append(off.normalized() if off.length() > 0.0 else Vector3.UP)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR]  = cols
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


static func _make_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = _SHADER
	m.set_shader_parameter("ground_tex", _GROUND_TEX)
	m.set_shader_parameter("blade_tex", _BLADE_TEX)
	m.set_shader_parameter("thin_dist", Vector3(THIN_A, THIN_B, THIN_C))
	m.set_shader_parameter("thin_keep", Vector2(MID_KEEP, FAR_KEEP))
	m.set_shader_parameter("fade_start", FADE_START)
	m.set_shader_parameter("fade_end", FADE_END)
	m.set_shader_parameter("blade_width", BLADE_WIDTH)
	m.set_shader_parameter("tuft_side", SPACING / HEIGHT)
	m.set_shader_parameter("keep_min", BLADE_KEEP_MIN)
	m.set_shader_parameter("blade_jitter", BLADE_JITTER)
	m.set_shader_parameter("blade_height_var", BLADE_HEIGHT_VAR)
	m.set_shader_parameter("field_height_var", FIELD_HEIGHT_VAR)
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.012
	noise.fractal_octaves = 2
	var tex := NoiseTexture2D.new()
	tex.width = 256
	tex.height = 256
	tex.seamless = true
	tex.noise = noise
	m.set_shader_parameter("gust_tex", tex)
	return m


# --- placement (worker thread) -------------------------------------------------

# Pure data, safe on a worker thread. `h1` = the chunk's (stride² = (cells+1)²)
# heights, `cells` = its painted-cell bytes (empty = all default ground),
# `is_grass[k]` = whether cell value k is tileable_grass, `tiles[k]` /
# `tinted[k]` = how the terrain draws that ground (so the blade roots match
# it), `boxes`/`water` = world.bin geometry as world_data.gd holds
# it, `ground_at` = Callable(x, z) -> terrain height (for box bases).
# Returns [{center: Vector3, reach: float (centre to farthest tuft, xz), buffers: [near, mid, far] PackedFloat32Array,
# counts: [near, mid, far]}] — one entry per non-empty patch, MultiMesh
# buffers relative to `center`, instances sorted by rank (custom.r).
static func build_chunk(origin: Vector3, chunk_cells: int, cell_size: float, h1: Array,
		cells: PackedByteArray, is_grass: PackedByteArray, tiles: PackedFloat32Array,
		tinted: PackedByteArray, boxes: Array, water: Array,
		ground_at: Callable, seed_: int) -> Array:
	var size := chunk_cells * cell_size
	var stride := chunk_cells + 1
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_
	# Only geometry that can touch this chunk.
	var near_boxes := []
	for wb in boxes:
		var reach := Vector2(wb.half_x, wb.half_z).length()
		if wb.x + reach < origin.x or wb.x - reach > origin.x + size \
				or wb.z + reach < origin.z or wb.z - reach > origin.z + size:
			continue
		var base: float = ground_at.call(wb.x as float, wb.z as float)
		if is_nan(base): base = 0.0
		var bottom := base + (wb.get("y_offset", 0.0) as float)
		near_boxes.append({ "x": wb.x, "z": wb.z, "hx": wb.half_x, "hz": wb.half_z,
			"rot": wb.rot_y, "bottom": bottom, "top": bottom + (wb.height as float) })

	var n := maxi(int(round(size / SPACING)), 1)
	var sp := size / n   # tuft side: the chunk splits into whole tufts
	var ws := sp / SPACING
	var per_side := maxi(int(round(PATCH / sp)), 1)
	var patches := {}   # Vector2i -> [Transform3D, custom Color] pairs
	for tz in n:
		for tx in n:
			var lx := (tx + 0.5) * sp
			var lz := (tz + 0.5) * sp
			# Quarter turns and mirroring keep the square tiling while
			# neighbours don't repeat one pattern.
			var yaw := (rng.randi() % 4) * PI * 0.5
			var mirror := -1.0 if rng.randf() < 0.5 else 1.0
			var hs := 1.0 + rng.randf_range(-HEIGHT_JITTER, HEIGHT_JITTER)
			var rnd := rng.randf()
			var cx := int(lx / cell_size)
			var cz := int(lz / cell_size)
			var cell := 0 if cells.is_empty() else cells[cz * chunk_cells + cx]
			if is_grass[cell] == 0: continue
			# Bilinear height; skip holes and cliffs.
			var i00: float = h1[cz * stride + cx]
			var i10: float = h1[cz * stride + cx + 1]
			var i01: float = h1[(cz + 1) * stride + cx]
			var i11: float = h1[(cz + 1) * stride + cx + 1]
			if is_nan(i00) or is_nan(i10) or is_nan(i01) or is_nan(i11): continue
			if maxf(maxf(i00, i10), maxf(i01, i11)) - minf(minf(i00, i10), minf(i01, i11)) > MAX_STEP: continue
			var fx := lx / cell_size - cx
			var fz := lz / cell_size - cz
			# Height and slope of the terrain triangle actually drawn here:
			# world_data._build_mesh_arrays splits each cell along its
			# (1,0)-(0,1) diagonal. Bilinear would sit below the surface on
			# one side of every non-planar cell.
			var y: float
			var gx: float
			var gz: float
			if fx + fz <= 1.0:
				gx = i10 - i00
				gz = i01 - i00
				y = i00 + gx * fx + gz * fz
			else:
				gx = i11 - i01
				gz = i11 - i10
				y = i11 - gx * (1.0 - fx) - gz * (1.0 - fz)
			gx /= cell_size
			gz /= cell_size
			var wx := origin.x + lx
			var wz := origin.z + lz
			if _blocked(wx, y, wz, near_boxes, water): continue
			var b := Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(HEIGHT * ws * mirror, HEIGHT * hs, HEIGHT * ws))
			# Shear the tuft onto the local slope (y += gx*x + gz*z): every blade
			# root lands on the ground, not just the tuft's centre, while blades
			# still grow straight up. Without it, wide tufts on slopes put their
			# uphill blades under the terrain.
			b = Basis(Vector3(1.0, gx, 0.0), Vector3.UP, Vector3(0.0, gz, 1.0)) * b
			var key := Vector2i(mini(tx / per_side, 999), mini(tz / per_side, 999))
			if not patches.has(key): patches[key] = []
			# Roots a hair below the surface so the terrain's own triangulation never shows a gap.
			patches[key].append([Transform3D(b, Vector3(wx, y - 0.02, wz)),
				Color(rnd, tiles[cell], float(tinted[cell]), 0.0)])

	var out := []
	for key in patches:
		var items: Array = patches[key]
		# Rank order: a LOD's tufts (rank < its keep) are a prefix.
		items.sort_custom(func(a, b): return (a[1] as Color).r < (b[1] as Color).r)
		# Centre = middle of the tufts' bounding box, which is (nearly) the
		# MultiMesh AABB's centre that visibility ranges measure to.
		var lo := Vector3(INF, INF, INF)
		var hi := -lo
		for it in items:
			lo = lo.min((it[0] as Transform3D).origin); hi = hi.max((it[0] as Transform3D).origin)
		var center := (lo + hi) * 0.5
		var buf := PackedFloat32Array()
		buf.resize(items.size() * 16)
		var o := 0
		var n_mid := 0
		var n_far := 0
		for it in items:
			var t: Transform3D = it[0]
			var c: Color = it[1]
			if c.r < MID_KEEP: n_mid += 1
			if c.r < FAR_KEEP: n_far += 1
			var p := t.origin - center
			buf[o]      = t.basis.x.x; buf[o + 1] = t.basis.y.x; buf[o + 2]  = t.basis.z.x; buf[o + 3]  = p.x
			buf[o + 4]  = t.basis.x.y; buf[o + 5] = t.basis.y.y; buf[o + 6]  = t.basis.z.y; buf[o + 7]  = p.y
			buf[o + 8]  = t.basis.x.z; buf[o + 9] = t.basis.y.z; buf[o + 10] = t.basis.z.z; buf[o + 11] = p.z
			buf[o + 12] = c.r; buf[o + 13] = c.g; buf[o + 14] = c.b; buf[o + 15] = c.a
			o += 16
		out.append({ "center": center, "reach": Vector2(hi.x - lo.x, hi.z - lo.z).length() * 0.5 + 1.0,
			"buffers": [buf, buf.slice(0, n_mid * 16), buf.slice(0, n_far * 16)],
			"counts": [items.size(), n_mid, n_far] })
	return out


static func _blocked(x: float, y: float, z: float, boxes: Array, water: Array) -> bool:
	for wb in boxes:
		if wb.bottom > y + BOX_ABOVE or wb.top < y - BOX_BELOW: continue
		var local := Vector2(x - (wb.x as float), z - (wb.z as float)).rotated(wb.rot as float)
		if absf(local.x) <= (wb.hx as float) + 0.1 and absf(local.y) <= (wb.hz as float) + 0.1:
			return true
	for wr in water:
		var hw := (wr.width as float) * 0.5
		var hd := (wr.depth as float) * 0.5
		if absf(x - (wr.x as float)) <= hw and absf(z - (wr.z as float)) <= hd and y < (wr.y as float):
			return true
	return false


# Main thread: one MultiMeshInstance3D per LOD per patch; visibility ranges
# (measured to the patch's middle) leave one drawing at a time. A LOD may
# only take over once the shader has thinned every tuft it lacks, wherever
# in the patch that tuft is — hence the patch's reach (half diagonal) of slack.
static func make_nodes(parent: Node3D, patches: Array) -> void:
	if patches.is_empty() or not ready(): return
	var holder := Node3D.new()
	holder.name = "Grass"
	parent.add_child(holder)
	for p in patches:
		var slack: float = p.reach
		var ends := [THIN_B + slack, THIN_C + slack, FADE_END + slack]
		for lod in 3:
			var cnt: int = p.counts[lod]
			if cnt == 0: continue
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = _meshes[lod]
			mm.instance_count = cnt
			mm.buffer = p.buffers[lod]
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			mmi.material_override = _material
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.position = p.center
			mmi.visibility_range_begin = 0.0 if lod == 0 else ends[lod - 1]
			mmi.visibility_range_end = ends[lod]
			holder.add_child(mmi)
