// Lake/sea/moat surface: refraction of what's under it (a framebuffer copy,
// bent by the ripples), depth-tinted colour, and a reflection of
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
uniform float depth_fade     = 5.0;   // metres of depth from shallow to deep colour
uniform float clarity        = 12.0;   // metres of water you can see through (1/e, blue; red fades ~2x sooner)
uniform float distortion     = 0.035; // screen-space ripple offset
uniform float wave_scale     = 1.0;   // >1 = smaller ripples
uniform float wave_speed     = 1.0;
uniform float fresnel_bias   = 0.02;  // reflection looking straight down (real water: ~0.02)
uniform float fresnel_power  = 5.0;
uniform float reflection_strength = 0.8;
uniform float scatter        = 0.55;  // brightness of the water's own colour (light scattered back up)
uniform float glint_power    = 350.0;
uniform float glint_strength = 3.0;

varying vec3  v_world;
varying float v_fog;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_fog   = ps2_fog(-(MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).z);
}

// Ripples: scrolling gradient noise, not sines — sums of straight sine waves
// read as parallel stripes and moiré. Each octave is two layers drifting in
// different directions (so the pattern churns instead of sliding), on a
// rotated grid (so no octave lines up with the world axes).
vec2 hash22(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy) * 2.0 - 1.0;
}

// Gradient noise and its analytic derivative (d/dx, d/dy).
vec2 noise_grad(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u  = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);
	vec2 ga = hash22(i);
	vec2 gb = hash22(i + vec2(1.0, 0.0));
	vec2 gc = hash22(i + vec2(0.0, 1.0));
	vec2 gd = hash22(i + vec2(1.0, 1.0));
	float va = dot(ga, f);
	float vb = dot(gb, f - vec2(1.0, 0.0));
	float vc = dot(gc, f - vec2(0.0, 1.0));
	float vd = dot(gd, f - vec2(1.0, 1.0));
	return ga + u.x * (gb - ga) + u.y * (gc - ga) + u.x * u.y * (ga - gb - gc + gd)
		+ du * (u.yx * (va - vb - vc + vd) + vec2(vb, vc) - va);
}

// One octave: freq in cycles/metre, amp in metres of height, rot in radians.
// fw = metres per pixel; the octave fades out before it gets under ~2 px a cell.
vec2 octave(vec2 p, float freq, float amp, float rot, vec2 drift_a, vec2 drift_b, float t, float fw) {
	float k = 1.0 - smoothstep(0.2, 0.5, freq * fw);
	if (k <= 0.0) return vec2(0.0);
	mat2 r = mat2(vec2(cos(rot), sin(rot)), vec2(-sin(rot), cos(rot)));
	vec2 q = r * p * freq;
	vec2 g = noise_grad(q + drift_a * t) + noise_grad(q * 1.13 + vec2(17.3, 4.1) + drift_b * t);
	return (transpose(r) * g) * (amp * freq * 0.5 * k);
}

vec2 waves_grad(vec2 p, float t, float fw) {
	p  *= wave_scale;
	fw *= wave_scale;
	vec2 g = vec2(0.0);
	g += octave(p, 0.16, 0.240, 0.0, vec2( 0.20,  0.06), vec2(-0.05,  0.17), t, fw);
	g += octave(p, 0.42, 0.100, 0.7, vec2(-0.30,  0.25), vec2( 0.28,  0.12), t, fw);
	g += octave(p, 1.05, 0.040, 1.9, vec2( 0.45, -0.35), vec2(-0.40, -0.30), t, fw);
	g += octave(p, 2.60, 0.014, 2.8, vec2(-0.60,  0.55), vec2( 0.70,  0.20), t, fw);
	return g;
}

vec3 world_from_depth(vec2 uv, float d, mat4 inv_proj, mat4 inv_view) {
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, d, 1.0);
	return (inv_view * vec4(v.xyz / v.w, 1.0)).xyz;
}

void fragment() {
	float t   = TIME * wave_speed;
	vec3  cam = CAMERA_POSITION_WORLD;
	bool below = cam.y < v_world.y;

	// Metres per pixel: octaves finer than the screen can show are dropped,
	// or far and grazing water turns to moiré at 448 lines.
	float fw = max(length(dFdx(v_world.xz)), length(dFdy(v_world.xz)));
	vec2 g = waves_grad(v_world.xz, t, fw);
	vec3 n = normalize(vec3(-g.x, 1.0, -g.y));
	vec3 v = normalize(cam - v_world);

	// Light on the water's own colour: ambient + the brightest two directional
	// lights (sun, moon) in GS units (0.5 == 1.0), like ps2_light without points.
	vec3 lum = ps2_ambient
		+ ps2_light_col0 * max(ps2_light_dir0.y, 0.0)
		+ ps2_light_col1 * max(ps2_light_dir1.y, 0.0);
	// Capped at 1: the world is lit by Godot's (dimmer) per-pixel lighting, and
	// a water colour lit brighter than the ground around it reads as paint.
	vec3 light = clamp(lum * 2.0, 0.0, 1.0);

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

	vec3 water_lin = ps2_to_linear(mix(shallow_color, deep_color, clamp(thick / depth_fade, 0.0, 1.0)) * light) * scatter;
	// Light through the water fades per channel (red first, so shallows tint
	// green-blue) and the water's own colour takes its place.
	float path = below ? 6.0 : length(scene - v_world);
	vec3  trans = exp(-path / (clarity * vec3(0.4, 0.75, 1.0)));
	vec3  under = refr * trans + water_lin * (1.0 - trans);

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
	}

	col = mix(ps2_to_linear(ps2_fog_color), col, v_fog);
	ALBEDO = col;
	// Soft shoreline instead of a hard cut where the plane meets the ground.
	ALPHA  = below ? 0.9 : smoothstep(0.0, 0.08, thick);
}
