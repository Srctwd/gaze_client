// Game sky: gradient that follows the sun through day / sunset / night, a sun
// disc with glow, drifting clouds and stars. sun_moon_controller.gd feeds
// sky_sun_dir (global) / moon_dir every frame. The gradient itself is in
// sky_gradient.gdshaderinc, which the water reflects too.
shader_type sky;
render_mode use_debanding;

global uniform vec3 ps2_fog_color;   // raw (gamma)
#include "res://world/sky_gradient.gdshaderinc"

uniform vec3 moon_dir = vec3(0.0, -1.0, 0.0);  // toward the moon

uniform float sun_size       = 0.99955; // cos of the disc radius (~1.7 degrees)
uniform float sun_glow       = 0.35;
uniform float cloud_cover    = 0.48;   // 0 = clear, 1 = overcast
uniform float cloud_speed    = 0.004;
uniform float cloud_scale    = 1.2;
uniform float star_density   = 0.9;

// Sine-free hash (Hoskins): sin()-based ones go blocky at large inputs.
float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float hash3(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}
float vnoise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
	           mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
float fbm(vec2 p) {
	float v = 0.0, a = 0.5;
	for (int i = 0; i < 5; i++) {
		v += vnoise(p) * a;
		p = p * 2.03 + vec2(17.1, 9.2);
		a *= 0.5;
	}
	return v;
}
vec3 lin(vec3 c) { return pow(max(c, vec3(0.0)), vec3(2.2)); }

void sky() {
	vec3 d = normalize(EYEDIR);
	vec3 s = normalize(sky_sun_dir);
	float sun_h = s.y;
	float day    = sky_day(s);
	float sunset = sky_sunset(s);
	float toward = sky_toward(d, s);

	vec3 col = lin(sky_gradient(d, s));
	// Below the horizon: fog colour (only seen past the world's edge).
	col = mix(lin(ps2_fog_color), col, smoothstep(-0.12, 0.02, d.y));

	// --- Sun ---------------------------------------------------------------
	float sd = dot(d, s);
	float high = smoothstep(0.0, 0.3, sun_h);
	float above = smoothstep(-0.05, 0.02, sun_h);
	// Halo: white by day, orange only near the horizon; wide and strong at
	// sunrise/sunset, a tight corona at midday.
	vec3 halo_col = mix(vec3(1.0, 0.42, 0.12), vec3(1.0), high);
	col += halo_col * pow(max(sd, 0.0), mix(10.0, 40.0, high)) * sun_glow * above * mix(1.4, 0.6, high);
	col += halo_col * pow(max(sd, 0.0), 1500.0) * 1.2 * above;   // corona hugging the disc
	// Disc: a solid, antialiased edge (a pixel wide) with a little limb
	// darkening, painted over the sky rather than added (adding clipped it to
	// a flat white blob).
	float ang  = sqrt(max(2.0 - 2.0 * sd, 0.0));            // angle from the centre
	float rad  = sqrt(2.0 - 2.0 * sun_size);                // disc radius
	float aa   = max(fwidth(ang), 1e-5);
	float disc = (1.0 - smoothstep(rad - aa, rad + aa, ang)) * above;
	float limb = sqrt(max(1.0 - (ang * ang) / (rad * rad), 0.0));
	vec3 disc_col = mix(vec3(1.0, 0.55, 0.22), vec3(1.0), high) * (0.8 + 0.2 * limb);
	col = mix(col, lin(disc_col) * 1.6, disc);

	// --- Stars -------------------------------------------------------------
	float night = 1.0 - smoothstep(-0.15, 0.05, sun_h);
	if (night > 0.0 && d.y > 0.0) {
		vec3 g = d * 220.0;
		vec3 cell = floor(g);
		float h = hash3(cell);
		if (h > 1.0 - 0.012 * star_density) {
			vec3 c = cell + 0.5 + (vec3(hash3(cell + 1.3), hash3(cell + 2.7), hash3(cell + 5.1)) - 0.5) * 0.6;
			float dist = length(g - c);
			float tw = 0.6 + 0.4 * sin(TIME * (1.5 + h * 3.0) + h * 40.0);
			col += vec3(0.9, 0.95, 1.0) * smoothstep(0.35, 0.0, dist) * tw * night * smoothstep(0.0, 0.25, d.y) * 1.4;
		}
	}

	// --- Moon glow ---------------------------------------------------------
	float md = dot(d, normalize(moon_dir));
	col += vec3(0.55, 0.62, 0.8) * pow(max(md, 0.0), 40.0) * 0.12 * night;

	// --- Clouds: a flat layer projected onto the dome ----------------------
	if (d.y > 0.0) {
		vec2 uv = d.xz / (d.y + 0.12) * cloud_scale;
		vec2 wind = vec2(TIME * cloud_speed, TIME * cloud_speed * 0.4);
		float n  = fbm(uv * 1.3 + wind * 10.0);
		float n2 = fbm(uv * 3.1 - wind * 14.0 + n);
		float dens = smoothstep(1.0 - cloud_cover, 1.0 - cloud_cover + 0.35, n * 0.75 + n2 * 0.35);
		dens *= smoothstep(0.0, 0.18, d.y);             // thin out toward the horizon
		// Lit from the sun: bright tops toward it, grey bellies, warm at sunset.
		float lit = 0.65 + 0.35 * pow(max(sd, 0.0), 4.0);
		vec3 cloud_day   = vec3(1.0, 0.99, 0.97) * lit;
		vec3 cloud_set   = mix(vec3(1.0, 0.62, 0.42), vec3(0.55, 0.45, 0.55), 1.0 - toward);
		vec3 cloud_night = vec3(0.07, 0.08, 0.12);
		vec3 cc = mix(cloud_night, cloud_day, day);
		cc = mix(cc, cloud_set, sunset * 0.7);
		cc *= 1.0 - 0.35 * smoothstep(0.4, 1.0, n2);   // darker where thick
		col = mix(col, lin(cc), dens * 0.9);
	}

	COLOR = col;
}
