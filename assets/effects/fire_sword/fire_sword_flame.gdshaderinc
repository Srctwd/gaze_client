// Fire Sword blade flames: PS2 sprites (screen-aligned, like ps2_particle)
// whose shape is a non-directional mask (circle or randomly rotated half
// moon) warped by scrolling noise, eroded from
// the rim as the particle ages, and banded like the reference sprite:
// rim_color at the edge, the particle's ramp colour (COLOR) in the body,
// heart_color in the middle. Alpha thins toward the rim (opacity, edge_fade). UVs snap to the mask's 32-px grid so the
// warped edge stays pixel-stepped.
#include "res://ps2/ps2_common.gdshaderinc"

uniform sampler2D mask_tex : hint_default_white, filter_nearest, repeat_disable;
uniform sampler2D alt_mask_tex : hint_default_white, filter_nearest, repeat_disable;
uniform float alt_ratio = 0.0;       // share of particles drawn with alt_mask_tex instead
uniform sampler2D noise_tex : hint_default_black, filter_linear, repeat_enable;
uniform bool random_rotation = true; // turn the mask by a random angle per particle
uniform float grid = 32.0;           // mask pixels across: the warp snaps to it
uniform float distort = 0.2;         // UV warp, in sprite widths
uniform float noise_scale = 0.5;     // noise tiles per sprite
uniform float scroll = 1.4;          // noise flow, tiles per second (upward)
uniform float erode_start = 0.06;    // density cut at birth ...
uniform float erode_end = 0.8;       // ... and at death: the flame burns away
uniform float rim = 0.0;             // density band painted rim_color
uniform vec4 rim_color : source_color = vec4(0.55, 0.05, 0.01, 1.0);
uniform float heart = 2.0;           // density above this is heart_color (>1 = none)
uniform vec4 heart_color : source_color = vec4(1.0, 0.85, 0.3, 1.0);
uniform float opacity = 1.0;         // overall see-through, so layers blend
uniform float edge_fade = 0.3;       // density above the cut over which the rim fades in

varying float v_fog;
varying flat float v_age;
varying flat float v_seed;

void vertex() {
	vec3 scale = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), length(MODEL_MATRIX[2].xyz));
	vec4 view_pos = VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0) + vec4(VERTEX * scale, 0.0);
	POSITION = ps2_snap(PROJECTION_MATRIX * view_pos);
	v_fog = ps2_fog(-view_pos.z);
	v_age = INSTANCE_CUSTOM.y;                       // 0 at birth, 1 at death
	v_seed = fract(sin(float(INSTANCE_ID) * 12.9898) * 43758.5453);
}

void fragment() {
	vec2 p = UV - 0.5;
	if (random_rotation) {
		float a = v_seed * 6.2831853;
		p = mat2(vec2(cos(a), sin(a)), vec2(-sin(a), cos(a))) * p;
	}
	vec2 q = (floor((p + 0.5) * grid) + 0.5) / grid;
	vec2 n = texture(noise_tex, q * noise_scale + vec2(v_seed, v_seed * 0.37 + TIME * scroll)).rg - 0.5;
	vec2 uv = q + n * distort;
	// Each particle picks one of the two masks (a second hash of its seed).
	vec4 m = fract(v_seed * 91.7) < alt_ratio ? texture(alt_mask_tex, uv) : texture(mask_tex, uv);
	float d = m.r * m.a;
	float e = mix(erode_start, erode_end, v_age);
	if (d <= e) {
		discard;
	}
	vec3 col = COLOR.rgb;
	if (d < e + rim) {
		col = rim_color.rgb;
	} else if (d > max(heart, e + rim + 0.15)) {
		col = heart_color.rgb;
	}
	vec3 c = ps2_to_gamma(col);
	c = ps2_apply_fog(c, v_fog);
	ALBEDO = ps2_to_linear(c);
	// Thinner toward the rim, solid in the heart: overlapping flames blend
	// into each other instead of stacking as hard cut-outs.
	ALPHA = opacity * clamp((d - e) / edge_fade + 0.35, 0.0, 1.0);
}
