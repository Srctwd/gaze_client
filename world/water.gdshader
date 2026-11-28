// Lake/sea/moat surface: refraction of what's under it (a framebuffer copy,
// bent by the ripples), depth-tinted colour, shore foam, and a reflection of
// the sky gradient plus a sun glint, mixed by fresnel. Faked the PS2 way: the
// sky colour is reflected, never a mirrored render of the scene.
// Waterfalls keep the flat ps2_water.gdshader.
shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, blend_mix, depth_draw_never, shadows_disabled;
#include "res://ps2/ps2_common.gdshaderinc"
#include "res://world/sky_gradient.gdshaderinc"

uniform sampler2D screen_tex : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D depth_tex  : hint_depth_texture, filter_nearest, repeat_disable;

// Colours are raw (gamma), like the rest of the PS2 palette.
uniform vec3  shallow_color : source_color = vec3(0.16, 0.58, 0.62);
uniform vec3  deep_color    : source_color = vec3(0.06, 0.26, 0.40);
uniform vec3  foam_color    : source_color = vec3(0.92, 0.96, 1.0);
uniform float depth_fade     = 5.0;   // metres of depth from shallow to deep colour
uniform float clarity        = 3.0;   // metres of water you can see through (1/e)
uniform float foam_width     = 0.3;   // metres of depth the shore foam covers
uniform float distortion     = 0.035; // screen-space ripple offset
uniform float wave_scale     = 1.0;   // >1 = smaller ripples
uniform float wave_speed     = 1.0;
uniform float fresnel_bias   = 0.12;  // reflection looking straight down
uniform float fresnel_power  = 3.0;
uniform float reflection_strength = 0.9;
uniform float glint_power    = 350.0;
uniform float glint_strength = 3.0;

varying vec3  v_world;
varying float v_fog;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_fog   = ps2_fog(-(MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).z);
}

// Sum of directional sines: returns the height gradient (d/dx, d/dz).
vec2 wave(vec2 p, vec2 dir, float freq, float amp, float speed, float t) {
	dir = normalize(dir);
	float ph = dot(dir, p) * freq + t * speed;
	return dir * (amp * freq * cos(ph));
}

vec2 waves_grad(vec2 p, float t) {
	p *= wave_scale;
	vec2 g = vec2(0.0);
	g += wave(p, vec2( 1.0,  0.35), 0.55, 0.060, 1.10, t);
	g += wave(p, vec2(-0.6,  1.0 ), 0.90, 0.040, 1.45, t);
	g += wave(p, vec2( 0.3, -1.0 ), 1.70, 0.022, 2.10, t);
	g += wave(p, vec2(-1.0, -0.2 ), 2.90, 0.012, 2.90, t);
	g += wave(p, vec2( 0.8,  0.9 ), 5.30, 0.006, 4.20, t);
	return g;
}

// Sine-free hash (Hoskins): sin()-based ones go blocky at large inputs.
float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float vnoise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
	           mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

vec3 world_from_depth(vec2 uv, float d, mat4 inv_proj, mat4 inv_view) {
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, d, 1.0);
	return (inv_view * vec4(v.xyz / v.w, 1.0)).xyz;
}

void fragment() {
	float t   = TIME * wave_speed;
	vec3  cam = CAMERA_POSITION_WORLD;
	bool below = cam.y < v_world.y;

	vec2 g = waves_grad(v_world.xz, t);
	vec3 n = normalize(vec3(-g.x, 1.0, -g.y));
	vec3 v = normalize(cam - v_world);
	// Ripples fade with distance, or far water turns to noise at 448 lines.
	float dist = length(cam - v_world);
	float near = 1.0 - smoothstep(30.0, 140.0, dist);
	n = normalize(mix(vec3(0.0, 1.0, 0.0), n, 0.35 + 0.65 * near));

	// Light on the water's own colour: ambient + the brightest two directional
	// lights (sun, moon) in GS units (0.5 == 1.0), like ps2_light without points.
	vec3 lum = ps2_ambient
		+ ps2_light_col0 * max(ps2_light_dir0.y, 0.0)
		+ ps2_light_col1 * max(ps2_light_dir1.y, 0.0);
	vec3 light = clamp(lum * 2.0, 0.0, 1.5);

	// --- What's under the surface ------------------------------------------
	vec3 scene0 = world_from_depth(SCREEN_UV, texture(depth_tex, SCREEN_UV).r, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX);
	float thick = below ? 10.0 : max(v_world.y - scene0.y, 0.0);   // vertical depth here

	vec2 off  = n.xz * distortion * clamp(thick * 1.5, 0.0, 1.0);
	vec2 ruv  = clamp(SCREEN_UV + off, vec2(0.001), vec2(0.999));
	vec3 scene = world_from_depth(ruv, texture(depth_tex, ruv).r, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX);
	if (!below && scene.y > v_world.y) {   // the offset landed on something above water: don't bend it in
		ruv = SCREEN_UV;
		scene = scene0;
	}
	vec3 refr = texture(screen_tex, ruv).rgb;

	vec3 water_lin = ps2_to_linear(mix(shallow_color, deep_color, clamp(thick / depth_fade, 0.0, 1.0)) * light);
	float path   = below ? 6.0 : length(scene - v_world);
	float absorb = 1.0 - exp(-path / clarity);
	vec3 under   = mix(refr, water_lin, absorb);

	vec3 col;
	if (below) {
		// From underneath: the surface is a bright, wobbly window.
		col = mix(refr, ps2_to_linear(shallow_color * light), 0.45);
	} else {
		// --- Reflection ------------------------------------------------------
		float fres = fresnel_bias + (1.0 - fresnel_bias) * pow(1.0 - clamp(dot(n, v), 0.0, 1.0), fresnel_power);
		vec3 r = reflect(-v, n);
		vec3 refl = ps2_to_linear(sky_gradient(r, normalize(sky_sun_dir)));
		col = mix(under, refl, clamp(fres * reflection_strength, 0.0, 1.0));

		// --- Sun glint -------------------------------------------------------
		float glint = pow(max(dot(r, ps2_light_dir0), 0.0), glint_power) * glint_strength;
		col += ps2_to_linear(clamp(ps2_light_col0 * 2.0, 0.0, 1.0)) * glint * step(0.0, ps2_light_dir0.y);

		// --- Shore foam ------------------------------------------------------
		float edge = 1.0 - smoothstep(0.0, foam_width, thick);
		float fn   = vnoise(v_world.xz * 2.2 + vec2(t * 0.35, t * 0.2)) * 0.6
		           + vnoise(v_world.xz * 5.0 - vec2(t * 0.5, -t * 0.3)) * 0.4;
		float band = sin(thick / max(foam_width, 0.01) * 9.0 - t * 2.4) * 0.5 + 0.5;  // waves lapping in
		float foam = smoothstep(0.45, 0.8, edge * edge * (fn * 0.7 + band * 0.5));
		col = mix(col, ps2_to_linear(foam_color * light), foam * 0.75);
	}

	col = mix(ps2_to_linear(ps2_fog_color), col, v_fog);
	ALBEDO = col;
	// Soft shoreline instead of a hard cut where the plane meets the ground.
	ALPHA  = below ? 0.9 : smoothstep(0.0, 0.08, thick);
}
