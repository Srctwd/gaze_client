// The sky's colour gradient through day / sunset / night, without the sun
// disc, clouds or stars. Shared by sky.gdshader (the sky itself) and
// water.gdshader (what the water reflects: the PS2 way, no mirrored render).
// The includer declares `global uniform vec3 ps2_fog_color;` first (ps2_common
// does), so the horizon meets the fogged terrain without a seam.

global uniform vec3 sky_sun_dir;   // toward the sun (sun_moon_controller.gd)

// Raw (gamma) colours.
const vec3  SKY_DAY_ZENITH     = vec3(0.18, 0.40, 0.78);
const vec3  SKY_DAY_HORIZON    = vec3(0.60, 0.74, 0.92);
const vec3  SKY_SUNSET_ZENITH  = vec3(0.22, 0.26, 0.52);
const vec3  SKY_SUNSET_HORIZON = vec3(1.00, 0.52, 0.26);
const vec3  SKY_NIGHT_ZENITH   = vec3(0.01, 0.015, 0.045);
const vec3  SKY_NIGHT_HORIZON  = vec3(0.05, 0.07, 0.14);
const float SKY_HORIZON_FOG    = 0.75;   // how much the horizon band takes the fog colour

float sky_day(vec3 s)    { return smoothstep(-0.10, 0.25, s.y); }                // 0 night .. 1 day
float sky_sunset(vec3 s) { return 1.0 - smoothstep(0.0, 0.35, abs(s.y + 0.02)); } // sun near the horizon
// 1 looking (horizontally) toward the sun, 0 away from it.
float sky_toward(vec3 d, vec3 s) {
	return pow(max(dot(normalize(vec3(d.x, 0.0, d.z) + 1e-4), normalize(vec3(s.x, 0.0, s.z) + 1e-4)), 0.0), 3.0);
}

// Raw (gamma) sky colour toward the unit direction `d`; at and below the
// horizon it's the horizon colour.
vec3 sky_gradient(vec3 d, vec3 s) {
	float day = sky_day(s), sunset = sky_sunset(s), toward = sky_toward(d, s);
	vec3 zen = mix(SKY_NIGHT_ZENITH, SKY_DAY_ZENITH, day);
	vec3 hor = mix(SKY_NIGHT_HORIZON, SKY_DAY_HORIZON, day);
	zen = mix(zen, SKY_SUNSET_ZENITH, sunset * 0.5);
	hor = mix(hor, SKY_SUNSET_HORIZON, sunset * (0.25 + 0.75 * toward));
	hor = mix(hor, ps2_fog_color, SKY_HORIZON_FOG * (1.0 - sunset * toward * 0.6));
	return mix(hor, zen, pow(clamp(d.y, 0.0, 1.0), 0.55));
}
