shader_type sky;
render_mode use_half_res_pass;  // (the auroras: soft, and dear)

// The sky around the planet (Docs/PlanetPlan.md section 4): the atmosphere is a shell over the sea's
// sphere, density exp(-h / atm_h) up to atm_top, light scattered with Rayleigh-like colours. The same
// model as shaders/voxel_planet.glsl (its haze on the ground and the sea): change both together. Past
// the atmosphere, space: black, the sun's disc and stars. The planet itself is drawn by the planet
// pass, so here a ray stops where it meets the sea's sphere.

uniform vec3 sun_dir = vec3(0.4, 0.8, 0.3);
uniform vec3 sun_color : source_color = vec3(1.0, 0.96, 0.9);
uniform float planet_radius = 2000.0;
uniform float atm_top = 600.0;
uniform float atm_h = 140.0;

uniform vec3 beta = vec3(1.1e-4, 2.6e-4, 6.2e-4);

uniform vec4 space_at[16];
uniform vec4 space_turn[16];
uniform vec4 space_air[16];
uniform vec4 space_more[16];
uniform vec4 space_sun = vec4(0.0);
uniform vec4 space_misc = vec4(0.0, 1.0, 0.0015, 0.0);
uniform vec4 space_stars = vec4(0.0, 0.0, 0.0, 1.0);
uniform samplerCubeArray space_colour : filter_linear_mipmap;
uniform samplerCubeArray space_shape : filter_linear_mipmap;
uniform vec4 space_shade = vec4(0.0);
uniform vec4 space_eye = vec4(1.0);
uniform vec4 space_glow[17];
uniform vec4 space_ring[12];
uniform vec4 space_pole = vec4(0.0);
uniform vec4 space_curtain = vec4(0.0);
uniform vec4 space_meteor[8];
#include "res://shaders/space_shade.gdshaderinc"
#include "res://shaders/space_bodies.gdshaderinc"
#include "res://shaders/space_sky.gdshaderinc"

vec2 sphere(vec3 o, vec3 d, float r) {
	float b = dot(o, d);
	float c = dot(o, o) - r * r;
	float disc = b * b - c;
	if (disc < 0.0) {
		return vec2(-1.0);
	}
	float s = sqrt(disc);
	return vec2(-b - s, -b + s);
}

vec3 sun_transmit(vec3 p, vec3 sun) {
	vec3 up = normalize(p);
	float mu = dot(up, sun);
	float h = max(length(p) - planet_radius, 0.0);
	float depth = exp(-h / atm_h) * atm_h / max(mu + 0.15, 0.02);
	float shadow = smoothstep(-0.12, 0.02, mu);
	return exp(-beta * depth) * (shadow * (0.03 + 0.97 * space_shadow(p)));
}

void sky() {
	if (AT_HALF_RES_PASS) {
		COLOR = !AT_CUBEMAP_PASS && space_sun.w > 0.0 && space_pole.w > 0.0 ? space_aurora(POSITION, normalize(EYEDIR), normalize(sun_dir), 1e9) : vec3(0.0);
	} else {
	vec3 o = POSITION;
	vec3 d = normalize(EYEDIR);
	vec3 sun = normalize(sun_dir);
	vec3 ins = vec3(0.0);
	vec3 tr = vec3(1.0);
	vec2 g = sphere(o, d, planet_radius);
	bool blocked = g.x > 0.0;
	vec2 a = sphere(o, d, planet_radius + atm_top);
	if (a.y > 0.0) {
		float t0 = max(a.x, 0.0);
		float t1 = blocked ? g.x : a.y;
		if (t1 > t0) {
			const int N = 16;
			float dt = (t1 - t0) / float(N);
			float mu = dot(d, sun);
			float phase = 0.0596831 * (1.0 + mu * mu);
			for (int i = 0; i < N; i++) {
				vec3 p = o + d * (t0 + (float(i) + 0.5) * dt);
				float h = max(length(p) - planet_radius, 0.0);
				vec3 ext = beta * exp(-h / atm_h) * dt;
				ins += tr * sun_transmit(p, sun) * ext * phase * 35.0;  // voxel_planet.glsl ATM_SUN
				tr *= exp(-ext);
			}
		}
	}
	vec3 col = ins * sun_color;
	if (!blocked) {
		float shows = 1.0;
		if (space_sun.w > 0.0) {
			if (!AT_CUBEMAP_PASS) {
				float met;
				vec4 balls = space_look(o, d, vec3(1.0, 0.96, 0.9), met);
				shows = balls.a;
				vec4 rings = space_rings(o, d, vec3(1.0, 0.96, 0.9), met > 0.0 ? met : 1e9);
				col += tr * (rings.rgb + rings.a * (balls.rgb + space_sunlight(o, d, sun_color, balls.a)));
				shows *= rings.a;
				col += HALF_RES_COLOR.rgb + tr * space_meteors(o, d) * shows;
			}
		} else {
			float mu = dot(d, sun);
			col += tr * sun_color * smoothstep(0.99955, 0.99975, mu) * 30.0;
			col += tr * sun_color * pow(max(mu, 0.0), 800.0) * 2.0;
		}
		float night = clamp(1.0 - dot(ins, vec3(6.0)), 0.0, 1.0) * shows;
		if (night > 0.0) {
			col += space_deep(space_rotate(space_stars, d), night) * tr;
		}
	}
	COLOR = col;
	}
}
