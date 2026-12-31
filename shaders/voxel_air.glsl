#[compute]
#version 450

// Clouds, ground fog and glass on the planet (Docs/PlanetPlan.md section 25), over everything the other passes drew.
//
// MARCH (pc.air.w = 0), at half the width and height: from the eye to what a pixel shows, through the fog that lies on the
// ground and the shell of clouds: the light they send here and how much they let through. One ray a texel, its steps moved
// by blue noise, averaged over the frames here (each texel looks up where its cloud, or its ground, was last frame).
// APPLY (1), whole size: laid over the picture, by the texels around that end at the same distance; then glass
// (what the march found before the pixel: tint, face): what is behind it in its colour, the sky mirrored in it.
// Godot draws the sky after us, and only where nothing is: where a cloud or glass is before the sky, this draws the same sky
// under it (planet_sky.gdshader: change both together).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "planet.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict readonly buffer Map { uint map[]; };
layout(set = 0, binding = 6) uniform sampler3D cloud_noise;
layout(rgba16f, set = 0, binding = 7) uniform restrict image2D air_now;  // light, share let through
layout(rgba16f, set = 0, binding = 8) uniform restrict readonly image2D air_before;
layout(rg32f, set = 0, binding = 9) uniform restrict image2D way_now;  // metres to what the texel shows (0: sky), to its cloud or fog
layout(rg32f, set = 0, binding = 10) uniform restrict readonly image2D way_before;
layout(rgba16f, set = 0, binding = 11) uniform restrict readonly image2D in_glass;  // voxel_planet_march.glsl out_glass
layout(rgba8, set = 0, binding = 12) uniform restrict readonly image2D in_glass_normal;

layout(push_constant, std430) uniform Params {
	vec4 sun_dir;       // towards the sun; w: frame
	vec4 sun_color;     // w: AIR_*
	vec4 sky_color;     // w: map size S
	vec4 ground_color;  // w: the highest ground's radius (m)
	vec4 air;           // clouds.glslinc; w: 0 MARCH, 1 APPLY
	ivec2 size;
	vec2 dark;          // x: the light left where no sky is seen; y: the sky at the camera
} pc;

#define AIR_BEFORE 1  // air_before is last frame's
#define AIR_GLASS 2   // in_glass is this frame's
#define AIR_THICK 4   // there are clouds or fog

#define MAP_S int(pc.sky_color.w)
#include "planet_map.glslinc"
#include "atmosphere.glslinc"
#include "clouds.glslinc"
#include "blue_noise.glslinc"

#define FOG_HIGH 14.0     // metres over the ground: gone by there
#define FOG_FAR 1400.0    // so far it is followed
#define FOG_THICK 0.035   // per metre, the densest

struct Ray {
	vec3 cam, rd;
	float near;  // metres to the near plane
};

Ray ray_of(ivec2 px) {
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 pn = scene.data.inv_projection_matrix * vec4(ndc, 1.0, 1.0), pm = scene.data.inv_projection_matrix * vec4(ndc, 0.5, 1.0);
	const vec3 vn = pn.xyz / pn.w;
	Ray r;
	r.cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	r.rd = normalize(mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (pm.xyz / pm.w - vn));
	r.near = length(vn);
	return r;
}

// Metres from the eye of what a pixel shows; 0: the sky.
float shown_at(ivec2 px) {
	const float d = imageLoad(out_depth, px).r;
	if (d <= 0.0) {
		return 0.0;
	}
	const vec4 v = scene.data.inv_projection_matrix * vec4((vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0, d, 1.0);
	return length(v.xyz / v.w);
}

// Fog lies on the ground, in banks, more of it low down; per metre, at p.
float fog_at(vec3 p) {
	const float r = length(p);
	const vec3 d = p / r;
	const float land = max(ground_radius(d), PL_RADIUS_M), over = r - land;
	if (over < -1.5 || over > FOG_HIGH) {
		return 0.0;  // (under the ground: a cave)
	}
	const vec3 q = cloud_turned(p, pc.air.y * 0.35);
	const float n = textureLod(cloud_noise, q / 900.0, 0.0).r * 0.65 + textureLod(cloud_noise, q / 130.0, 0.0).r * 0.35;
	const float low = 1.0 - smoothstep(5.0, 110.0, land - PL_RADIUS_M);
	const float bank = smoothstep(0.66 - 0.30 * low * pc.air.z, 0.80, n + 0.10 * (pc.air.z - 1.0));
	const float up = 1.0 - clamp(over / (FOG_HIGH * (0.35 + 0.65 * n)), 0.0, 1.0);
	return FOG_THICK * pc.air.z * bank * up * up;
}

// How much light goes on forwards and back from where it came (Henyey-Greenstein, two of them).
float lobes(float mu) {
	const float a = 0.65, b = -0.25;
	const float f = (1.0 - a * a) / pow(1.0 + a * a - 2.0 * a * mu, 1.5), k = (1.0 - b * b) / pow(1.0 + b * b - 2.0 * b * mu, 1.5);
	return mix(k, f, 0.55);
}

struct Air {
	vec3 light;
	float left;
	float far, weight;  // the mean distance of what was met, times its weight
};

void lay(inout Air a, vec3 light, float thick, float t) {
	const float let = exp(-thick);
	a.light += a.left * (1.0 - let) * light;
	a.far += a.left * (1.0 - let) * t;
	a.weight += a.left * (1.0 - let);
	a.left *= let;
}

void march_air(ivec2 h) {
	const ivec2 px = min(h * 2, pc.size - 1);
	const float shown = shown_at(px);
	const Ray ray = ray_of(px);
	const vec3 o = ray.cam, rd = ray.rd, sun = normalize(pc.sun_dir.xyz);
	const float end = shown > 0.0 ? shown : 1e9;
	const float mu = dot(rd, sun);
	const float dither = fract(blue_noise(h) + float(int(pc.sun_dir.w) & 1023) * 0.7548776662);
	Air a;
	a.light = vec3(0.0);
	a.left = 1.0;
	a.far = 0.0;
	a.weight = 0.0;

	// Fog first: it is nearest wherever the eye is under the clouds.
	Air clouds = a;
	const float eye_r = length(o);
	if (pc.air.z > 0.0) {
		const vec2 top = sphere(o, rd, pc.ground_color.w + FOG_HIGH);
		const float t0 = max(top.x, 0.0), t1 = min(min(top.y, end), t0 + FOG_FAR);
		if (top.y > 0.0 && t1 > t0) {
			const int N = 18;
			float from = t0;
			for (int i = 0; i < N && a.left > 0.02; i++) {
				const float u = float(i + 1) / float(N);
				const float to = mix(t0, t1, u * u);  // short steps near the eye
				const float t = mix(from, to, dither);
				const vec3 p = o + rd * t;
				const float d = fog_at(p);
				if (d > 0.0) {
					const vec3 up = normalize(p);
					const float day = smoothstep(-0.12, 0.05, dot(up, sun));
					const vec3 light = pc.sun_color.rgb * sun_transmit(p) * cloud_shadow(p, sun, pc.air) * (0.30 + 0.22 * lobes(mu)) * smoothstep(-0.05, 0.25, dot(up, sun))
							+ pc.sky_color.rgb * (0.10 + 0.90 * day) * 0.75;
					lay(a, light, d * (to - from), t);
				}
				from = to;
			}
		}
	}

	if (pc.air.x > 0.0) {
		// The shell: up to two stretches of the ray are in it; the nearer one, or from under the horizon the far one, too.
		const vec2 out_s = sphere(o, rd, PL_RADIUS_M + CLOUD_HIGH), in_s = sphere(o, rd, PL_RADIUS_M + CLOUD_LOW);
		vec2 part[2] = vec2[2](vec2(0.0), vec2(0.0));
		if (out_s.y > 0.0) {
			if (in_s.y <= 0.0) {
				part[0] = vec2(max(out_s.x, 0.0), out_s.y);  // misses the air under them, or left it
			} else if (in_s.x <= 0.0) {
				part[0] = vec2(in_s.y, out_s.y);  // from under them
			} else {
				part[0] = vec2(max(out_s.x, 0.0), in_s.x);
				part[1] = vec2(in_s.y, out_s.y);
			}
		}
		for (int k = 0; k < 2; k++) {
			const float t0 = part[k].x, t1 = min(part[k].y, end);
			if (t1 <= t0) {
				continue;
			}
			const int N = k == 0 ? 30 : 16;
			const float dt = (t1 - t0) / float(N);
			for (int i = 0; i < N && clouds.left > 0.02; i++) {
				const float t = t0 + (float(i) + dither) * dt;
				const vec3 p = o + rd * t;
				const float d = cloud_at(p, pc.air, true);
				if (d <= 0.0) {
					continue;
				}
				// How much cloud is between here and the sun.
				float thick = 0.0;
				for (int j = 0; j < 4; j++) {
					const float s = 7.0 * exp2(float(j));
					thick += cloud_at(p + sun * s, pc.air, j < 2) * s * (j == 0 ? 1.4 : 1.0);
				}
				const vec3 up = normalize(p);
				const float high = clamp((length(p) - PL_RADIUS_M - CLOUD_LOW) / (CLOUD_HIGH - CLOUD_LOW), 0.0, 1.0);
				const float day = smoothstep(-0.20, 0.10, dot(up, sun));
				// Light that went straight, and light that went many ways round (Wrenninge's octaves, two).
				const float straight = exp(-thick) * lobes(mu) + 0.55 * exp(-thick * 0.22) * lobes(mu * 0.5);
				const vec3 light = pc.sun_color.rgb * sun_transmit(p) * straight * 1.05 + pc.sky_color.rgb * (0.04 + 0.96 * day) * mix(0.40, 1.05, high);
				lay(clouds, light, d * dt, t);
			}
		}
		if (clouds.weight > 0.0) {
			// The haze before them.
			vec3 ins, tr;
			atmosphere(o, rd, clouds.far / clouds.weight, ins, tr);
			clouds.light = clouds.light * tr + ins * (1.0 - clouds.left);
		}
	}
	const float cloud_first = eye_r > PL_RADIUS_M + CLOUD_LOW ? 1.0 : 0.0;  // looking down on both
	vec4 now = vec4(cloud_first > 0.0 ? clouds.light + clouds.left * a.light : a.light + a.left * clouds.light, a.left * clouds.left);
	const float weight = a.weight + clouds.weight;
	const float met = weight > 0.0 ? (a.far + clouds.far) / weight : 0.0;

	// Last frame's here: where the cloud was (the sky behind), or the ground.
	const float t_at = shown > 0.0 ? shown : (met > 0.0 ? met : 3000.0);
	if ((int(pc.sun_color.w) & AIR_BEFORE) != 0) {
		const vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		const vec4 clip = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * (rd * t_at + o - cam_prev), 1.0);
		const vec2 at = ((clip.xy / clip.w) * 0.5 + 0.5) * vec2(pc.size) * 0.5 - 0.5;
		const ivec2 last = (pc.size + 1) / 2 - 1, base = ivec2(floor(at));
		if (clip.w > 0.0 && all(greaterThanEqual(at, vec2(-0.5))) && all(lessThanEqual(at, vec2(last) + 0.5))) {
			vec4 old = vec4(0.0);
			float sum = 0.0;
			for (int j = 0; j < 4; j++) {
				const ivec2 q = clamp(base + ivec2(j & 1, j >> 1), ivec2(0), last);
				const vec2 f = abs(at - vec2(base + ivec2(j & 1, j >> 1)));
				const float was = imageLoad(way_before, q).r;
				const bool same = shown > 0.0 ? was > 0.0 && abs(was - shown) < 0.5 + 0.08 * shown : was <= 0.0;
				const float w = same ? max(1.0 - f.x, 0.0) * max(1.0 - f.y, 0.0) : 0.0;
				old += w * imageLoad(air_before, q);
				sum += w;
			}
			if (sum > 0.05) {
				now = mix(old / sum, now, 0.1);
			}
		}
	}
	imageStore(air_now, h, now);
	imageStore(way_now, h, vec4(shown, met, 0.0, 0.0));
}

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

// planet_sky.gdshader's sky(), with its own sun_color (a colour as people see it, there made linear).
#define SKY_SUN vec3(1.0, 0.9131, 0.7874)
vec3 sky_behind(vec3 o, vec3 d) {
	const vec3 sun = normalize(pc.sun_dir.xyz);
	vec3 ins = vec3(0.0), tr = vec3(1.0);
	const vec2 g = sphere(o, d, PL_RADIUS_M);
	const bool blocked = g.x > 0.0;
	const vec2 a = sphere(o, d, PL_RADIUS_M + ATM_TOP);
	const float mu = dot(d, sun);
	if (a.y > 0.0) {
		const float t0 = max(a.x, 0.0), t1 = blocked ? g.x : a.y;
		if (t1 > t0) {
			const float dt = (t1 - t0) / 16.0;
			for (int i = 0; i < 16; i++) {
				const vec3 p = o + d * (t0 + (float(i) + 0.5) * dt);
				const vec3 ext = ATM_BETA * exp(-max(length(p) - PL_RADIUS_M, 0.0) / ATM_H) * dt;
				ins += tr * sun_transmit(p) * ext * 0.0596831 * (1.0 + mu * mu) * ATM_SUN;
				tr *= exp(-ext);
			}
		}
	}
	vec3 col = ins * SKY_SUN;
	if (!blocked) {
		col += tr * SKY_SUN * (smoothstep(0.99955, 0.99975, mu) * 30.0 + pow(max(mu, 0.0), 800.0) * 2.0);
		const vec3 cell = floor(d * 420.0);
		col += vec3(step(0.9975, hash(cell)) * (0.4 + 0.6 * hash(cell + 7.0))) * tr * clamp(1.0 - dot(ins, vec3(6.0)), 0.0, 1.0) * 1.5;
	}
	return col;
}

// The air over a pixel, from the texels around that end where it does.
vec4 air_over(ivec2 px, float shown, out float met) {
	const vec2 at = vec2(px) * 0.5;
	const ivec2 base = ivec2(floor(at)), last = (pc.size + 1) / 2 - 1;
	const vec2 f = at - vec2(base);
	vec4 sum = vec4(0.0);
	float weights = 0.0;
	met = 0.0;
	for (int j = 0; j < 4; j++) {
		const ivec2 q = clamp(base + ivec2(j & 1, j >> 1), ivec2(0), last);
		const vec2 way = imageLoad(way_now, q).rg;
		const float apart = (shown > 0.0) != (way.r > 0.0) ? 1e3 : abs(way.r - shown) / (0.3 + 0.05 * shown);
		const float w = ((j & 1) == 0 ? 1.0 - f.x : f.x) * ((j >> 1) == 0 ? 1.0 - f.y : f.y) / (1.0 + apart * apart) + 1e-7 / (1.0 + apart);
		sum += w * imageLoad(air_now, q);
		met += w * way.g;
		weights += w;
	}
	met /= weights;
	return sum / weights;
}

void apply(ivec2 px) {
	const int flags = int(pc.sun_color.w);
	const float shown = shown_at(px);
	const Ray ray = ray_of(px);
	float met = 0.0;
	const vec4 air = (flags & AIR_THICK) != 0 ? air_over(px, shown, met) : vec4(0.0, 0.0, 0.0, 1.0);
	const vec4 glass = (flags & AIR_GLASS) != 0 ? imageLoad(in_glass, px) : vec4(1.0, 1.0, 1.0, 0.0);
	// Water or a loose piece before the glass hides it.
	const bool pane = glass.a > 0.0 && (shown <= 0.0 || shown > glass.a - 0.02);
	if (air.a > 0.998 && !pane) {
		return;
	}
	const vec3 eye = ray.cam + ray.rd * ray.near;
	vec3 color = shown > 0.0 ? imageLoad(out_color, px).rgb : sky_behind(eye, ray.rd);
	color = color * air.a + air.rgb;
	if (pane) {
		const vec3 n = normalize(imageLoad(in_glass_normal, px).xyz * 2.0 - 1.0);
		const vec3 p = ray.cam + ray.rd * glass.a, up = normalize(p), sun = normalize(pc.sun_dir.xyz);
		const float open = mix(pc.dark.x, 1.0, pc.dark.y);
		const float facing = clamp(-dot(ray.rd, n), 0.0, 1.0);
		const float mirror = 0.04 + 0.96 * pow(1.0 - facing, 5.0);
		vec3 seen = reflect(ray.rd, n);
		const float skyward = smoothstep(-0.05, 0.15, dot(seen, up));
		vec3 ins, tr;
		atmosphere(p + up * 0.5, seen, 1e9, ins, tr);
		seen = mix(pc.ground_color.rgb * 0.5, ins + pc.sun_color.rgb * tr * pow(max(dot(seen, sun), 0.0), 600.0) * 5.0, skyward) * open;
		// A little light its own body throws about, so that a pane before the dark is still there to see.
		const float day = smoothstep(-0.12, 0.05, dot(up, sun));
		const vec3 body = (vec3(1.0) - glass.rgb * 0.6) * glass.rgb * pc.sky_color.rgb * (0.15 + 0.85 * day) * open * 0.10;
		color = mix(color * glass.rgb + body, seen, mirror);
	}
	imageStore(out_color, px, vec4(color, 1.0));
	if (shown > 0.0) {
		return;
	}
	// The sky is ours now: it needs a place, for Godot's depth test and for FSR2. The clouds' shell, not the mean of
	// what the ray met: that is another number each frame.
	const vec2 shell = sphere(ray.cam, ray.rd, PL_RADIUS_M + CLOUD_LOW), over = sphere(ray.cam, ray.rd, PL_RADIUS_M + CLOUD_HIGH);
	const float t = shell.y > 0.0 ? (shell.x > 0.0 ? max(over.x, 1.0) : shell.y) : (over.y > 0.0 ? max(over.x, 0.5 * over.y) : 5000.0);
	const vec3 rel = ray.rd * t;
	const vec4 clip = scene.data.projection_matrix * vec4(mat3(scene_mat3x4(scene.data.view_matrix)) * rel, 1.0);
	const vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
	const vec4 prev = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * (rel + ray.cam - cam_prev), 1.0);
	imageStore(out_depth, px, vec4(max(clip.z / clip.w, 1e-9)));
	imageStore(out_normal, px, vec4(-ray.rd * 0.5 + 0.5, 1.0));
	imageStore(out_velocity, px, vec4((prev.xy / prev.w - scene.prev_data.taa_jitter) * 0.5 - (clip.xy / clip.w - scene.data.taa_jitter) * 0.5, 0.0, 0.0));
}

void main() {
	const ivec2 at = ivec2(gl_GlobalInvocationID.xy);
	if (pc.air.w < 0.5) {
		if (all(lessThan(at, (pc.size + 1) / 2))) {
			march_air(at);
		}
	} else if (all(lessThan(at, pc.size))) {
		apply(at);
	}
}
