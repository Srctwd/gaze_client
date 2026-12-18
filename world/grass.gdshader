// Stylised grass blades (world/grass.gd). Each instance is a low-poly tuft
// built in grass.gd; mesh COLOR.r = per-blade random, COLOR.g = height along the
// blade (0 root .. 1 tip), COLOR.b = across it (0..1); INSTANCE_CUSTOM = (rank: random 0..1,
// ground tile metres, ground tinted?, -). Tufts thin out with distance by
// rank (density()), matching grass.gd's LOD patches. Lit like ps2_world.gdshader, but every blade takes the
// ground's normal (straight up) so the field shades as one soft surface
// instead of thousands of flickering cards.
shader_type spatial;
render_mode world_vertex_coords, ambient_light_disabled, specular_disabled, fog_disabled, cull_disabled, depth_draw_opaque;
#include "res://ps2/ps2_common.gdshaderinc"

uniform sampler2D ground_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D gust_tex : filter_linear, repeat_enable;
// Blade detail atlas (tools/textures/make_grass_blade.py): blade_variants
// blades side by side, x across / y along (top = tip). 0.5 grey = no change;
// multiplied over the colour gradient below. blade_detail 0 = the plain
// stylised gradient (the look before the atlas), 1 = full detail.
uniform sampler2D blade_tex : filter_linear_mipmap, repeat_enable;
uniform float blade_detail = 0.0;
uniform float blade_variants = 8.0;
uniform vec3  ground_tint = vec3(0.85, 1.2, 0.75);   // WorldShaders._GRASS_TINT (unpainted ground)
uniform vec3  tip_color   = vec3(0.66, 0.80, 0.34);  // gamma
uniform vec3  tip_color_b = vec3(0.52, 0.72, 0.28);  // per-blade variation
uniform vec3  gust_color  = vec3(0.86, 0.94, 0.58);  // bright sheen riding the gusts
uniform float tip_start   = 0.25;   // blade height where the tip colour starts
uniform float tip_amount  = 0.80;   // how far toward the tip colour the tip goes
uniform float root_ao     = 0.75;   // darkening at the very root
// 1 = blades blend from the ground colour at the root to the tip colour (and
// darken at the root); 0 = one flat colour per blade (still faded into the
// ground with distance).
uniform float blade_gradient = 0.5;
uniform float blade_shade = 0.18;   // per-blade brightness variation

uniform vec2  wind_dir      = vec2(1.0, 0.35);
uniform float wind_strength = 0.12;   // sway, × blade height
uniform float wind_speed    = 1.2;
uniform float gust_strength = 0.22;
uniform float gust_speed    = 0.06;   // gust field scroll, UV per second

uniform vec3  push_pos = vec3(0.0, -10000.0, 0.0);
uniform float push_radius = 0.9;
uniform float push_strength = 0.9;

// grass.gd THIN_A/B/C, MID_KEEP/FAR_KEEP, FADE_START/END.
uniform vec3  thin_dist  = vec3(14.0, 24.0, 42.0);
uniform vec2  thin_keep  = vec2(0.5, 0.2);
uniform float fade_start = 70.0;
uniform float fade_end   = 90.0;
uniform float far_spread = 0.6;   // remaining far tufts spread out by up to this to cover for the thinning
uniform float far_widen  = 1.6;   // ... and their blades widen by up to this (× own width)
// Broad patches of lighter / darker, yellower / bluer grass across the field.
uniform float field_scale = 0.006;  // gust_tex UV per metre
uniform vec3  field_dark  = vec3(0.74, 0.84, 0.72);   // × tip colour
uniform vec3  field_light = vec3(1.16, 1.08, 0.80);

// Per-tuft / per-blade randomness (grass.gd BLADE_*): every tuft shares
// one mesh, so this is what keeps neighbours from looking alike.
uniform float tuft_side = 1.125;        // tuft square side, tuft units
uniform float keep_min = 0.55;          // fewest blades a tuft keeps (share)
uniform float blade_jitter = 0.35;      // blade root offset, × tuft side
uniform float blade_height_var = 0.45;  // blade height × 1 ± this
uniform float field_height_var = 0.35;  // ... and × 1 ± this from broad noise

varying vec3  v_light;
varying vec3  v_light_ns;
varying float v_fog;
varying vec3  v_ground;
varying float v_h;
varying float v_across;
varying float v_rand;
varying float v_gust;
varying float v_field;
varying float v_grow;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Share of tufts (by rank) still standing at distance d.
float density(float d) {
	float k = mix(1.0, thin_keep.x, smoothstep(thin_dist.x, thin_dist.y, d));
	return mix(k, thin_keep.y, smoothstep(thin_dist.y, thin_dist.z, d));
}

void vertex() {
	vec3  tuft = MODEL_MATRIX[3].xyz;
	float height = length(MODEL_MATRIX[1].xyz);
	float h = COLOR.g;
	float bend = h * h;
	vec3  wp = VERTEX;   // world space (world_vertex_coords)

	// Break up the shared tuft mesh. COLOR.r is per blade (same on all its
	// vertices, same blade in every LOD mesh), so hashing it with the tuft's
	// position gives each blade of each tuft its own numbers, stable over time.
	vec2  bseed = tuft.xz * 1.37 + COLOR.r * 97.13;
	// How many blades: a per-tuft share, pulled by broad field noise.
	float field_n = texture(gust_tex, tuft.xz * 0.02 + vec2(0.13, 0.57)).r;
	float tuft_keep = mix(keep_min, 1.0, clamp(hash12(tuft.xz * 0.731) * 0.6 + field_n * 0.7 - 0.15, 0.0, 1.0));
	float alive = step(hash12(bseed), tuft_keep);
	// Where: shift the whole blade along the tuft's (slope-sheared) axes, so
	// its root stays on the ground.
	vec2  shift = (vec2(hash12(bseed + 11.1), hash12(bseed + 23.7)) - 0.5) * 2.0 * blade_jitter * tuft_side;
	wp += MODEL_MATRIX[0].xyz * shift.x + MODEL_MATRIX[2].xyz * shift.y;
	// How tall: stretch the blade from its root (UV.y = its height).
	float hk = (hash12(bseed + 41.3) - 0.5) * 2.0 * blade_height_var;
	float field_h = texture(gust_tex, tuft.xz * 0.011 + vec2(0.71, 0.29)).r;
	hk += (smoothstep(0.2, 0.8, field_h) - 0.5) * 2.0 * field_height_var;
	hk = max(hk, -0.8);   // never shorter than a fifth
	wp += MODEL_MATRIX[1].xyz * (UV.y * h * hk);
	// Dropped blades collapse to one point: zero area, nothing drawn.
	wp = mix(tuft, wp, alive);

	// Thin out with distance, then sink the last tufts into the ground,
	// instead of popping. A tuft past its rank's distance shrinks to a point.
	float d = distance(tuft, CAMERA_POSITION_WORLD);
	float dens = density(d);
	float keep = 1.0 - smoothstep(dens - 0.06, dens, INSTANCE_CUSTOM.x);
	float grow = (1.0 - smoothstep(fade_start, fade_end, d)) * keep;
	float spread = (1.0 + far_spread * (1.0 - dens)) * smoothstep(0.0, 0.35, grow);
	wp = tuft + (wp - tuft) * vec3(spread, grow, spread);
	// Widen the remaining blades with distance: NORMAL = the vertex's way off
	// its blade's spine, UV.x = how far (tuft units, × instance scale).
	vec3 side = NORMAL;
	side.y = 0.0;
	float off_len = UV.x * length(MODEL_MATRIX[0].xyz) * far_widen * (1.0 - dens) * smoothstep(0.0, 0.35, grow);
	wp.xz += (dot(side, side) > 1e-6 ? normalize(side.xz) : vec2(0.0)) * off_len * alive;

	// Wind: a slow travelling sway plus a scrolling gust field.
	vec2 wd = normalize(wind_dir);
	float phase = INSTANCE_CUSTOM.x * 6.2831 + COLOR.r * 1.7;
	float gust = texture(gust_tex, tuft.xz * 0.015 - wd * TIME * gust_speed).r;
	gust = smoothstep(0.35, 0.85, gust);
	float sway = sin(TIME * wind_speed + dot(tuft.xz, wd) * 0.45 + phase) * 0.5 + 0.35;
	vec2 off = wd * (sway * wind_strength + gust * gust_strength);
	off += vec2(sin(TIME * 2.3 + phase * 3.0), cos(TIME * 1.9 + phase * 2.0)) * 0.025;   // flutter

	// The player parts the grass.
	vec2  dv = tuft.xz - push_pos.xz;
	float pd = length(dv);
	float push = (1.0 - smoothstep(push_radius * 0.3, push_radius, pd))
			* (1.0 - smoothstep(1.2, 2.2, abs(tuft.y - push_pos.y)));
	off += (pd > 0.001 ? dv / pd : vec2(0.0)) * push * push_strength;

	vec2 disp = off * bend * height * grow * alive;
	wp.xz += disp;
	wp.y  -= dot(disp, disp) / max(height, 0.01) * 0.5 * h;   // keep the blade's length while bending
	VERTEX = wp;
	NORMAL = vec3(0.0, 1.0, 0.0);
	POSITION = ps2_snap(PROJECTION_MATRIX * VIEW_MATRIX * vec4(wp, 1.0));

	float dir = ps2_sun_scale;
	vec3 up = vec3(0.0, 1.0, 0.0);
	vec3 rest = ps2_light_rest(up, wp, dir, 1.0);
	v_light    = clamp(rest + ps2_light_sun(up, dir), 0.0, 1.0);
	v_light_ns = clamp(rest, 0.0, 1.0);
	v_fog = ps2_fog(-(VIEW_MATRIX * vec4(wp, 1.0)).z);

	// The terrain's own colour under the tuft: painted cells untinted at their
	// tile, unpainted ground tinted at surface_mat's 66 m.
	vec3 g = texture(ground_tex, tuft.xz / INSTANCE_CUSTOM.y).rgb;   // linear
	g = ps2_to_gamma(g);
	v_ground = INSTANCE_CUSTOM.z > 0.5 ? g * ground_tint : g;
	v_h = h;
	v_across = COLOR.b;
	v_rand = fract(COLOR.r + INSTANCE_CUSTOM.x * 7.13);
	v_gust = gust;
	v_field = smoothstep(0.25, 0.75, texture(gust_tex, tuft.xz * field_scale + vec2(0.37, 0.71)).r);
	v_grow = grow;
}

void fragment() {
	vec3 tip  = mix(tip_color, tip_color_b, v_rand);
	tip *= mix(field_dark, field_light, v_field);
	// Far blades fade to the ground colour as they sink, so the field's edge
	// doesn't sparkle.
	float t   = mix(1.0, smoothstep(tip_start, 1.0, v_h) * tip_amount, blade_gradient) * v_grow;
	vec3 base = mix(v_ground, tip, t);
	base *= 1.0 + blade_shade * (v_rand - 0.5) * t;
	base *= mix(1.0, mix(root_ao, 1.0, smoothstep(0.0, 0.35, v_h)), blade_gradient);
	// Blade detail: midrib, veins, edges, dry tips. Variant per blade.
	float variant = floor(fract(v_rand * 7.31) * blade_variants);
	vec2  buv = vec2((variant + clamp(v_across, 0.02, 0.98)) / blade_variants, 1.0 - v_h);
	vec3  detail = texture(blade_tex, buv).rgb * 2.0;   // linear-ish: no source_color, 0.5 = ×1
	base *= mix(vec3(1.0), detail, blade_detail * smoothstep(0.0, 0.2, v_h) * v_grow);
	base = mix(base, gust_color, v_gust * t * 0.30);
	base = clamp(base, 0.0, 1.0);

	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	if (ps2_godot_lighting) {
		ps2_godot_surface(base, vec3(0.0), v_fog, ALBEDO, EMISSION);
	} else {
		vec3 lit   = ps2_to_linear(ps2_apply_fog(clamp(ps2_modulate(base, v_light),    0.0, 1.0), v_fog));
		vec3 shade = ps2_to_linear(ps2_apply_fog(clamp(ps2_modulate(base, v_light_ns), 0.0, 1.0), v_fog));
		EMISSION = shade;
		ALBEDO   = max(lit - shade, vec3(0.0));
	}
	SPECULAR  = 0.0;
	METALLIC  = 0.0;
	ROUGHNESS = 1.0;
}
