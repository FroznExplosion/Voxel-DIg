#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require
#define TG_PLANET
#define TG_CAVE_MAX_LEVEL 0

// The planet pass (Docs/PlanetPlan.md section 4): after the voxel march, the bodies and the ponds, every pixel the voxels did
// not draw is traced against the planet's height map (six faces of heights, VoxelPlanet), and the sea
// (waves near the camera, a sphere at the sea's radius past 300 m; section 17) is drawn over whatever is
// behind it, voxels, bodies and ponds included. Then the
// atmosphere's haze along the ray (the same model as shaders/planet_sky.gdshader). From orbit this pass
// is the whole planet; on the ground it is the land past the voxel rings and the sea.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "terrain_gen.glslinc"  // and planet.glslinc: the exact ground at a shore

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
// Heights (15 bits, signed: y, level-0 voxels; bit 15: generated land, whatever was dug), two a uint: face f, texel (i, j) at f S S + j S + i; then the max of
// each 16 x 16 tile (VoxelPlanet::map_data).
layout(set = 0, binding = 5, std430) restrict readonly buffer Map { uint map[]; };
// The simulated water (voxel_water.glsl): the sea let into a channel is drawn here too, splashes, the waves' height.
layout(set = 0, binding = 6, std430) restrict readonly buffer Tiles { uvec4 tiles[]; };
layout(set = 0, binding = 7, std430) restrict readonly buffer Cols { uint cols[]; };
layout(rg16f, set = 0, binding = 8) uniform restrict readonly image2D in_sky;  // open sky (voxel_sky.glsl)
#include "sky_here.glslinc"
layout(set = 0, binding = 9) uniform sampler3D cloud_noise;

layout(set = 0, binding = 10, std140) uniform SpaceBodies {  // as voxel_air.glsl
	vec4 space_at[16];
	vec4 space_turn[16];
	vec4 space_air[16];
	vec4 space_more[16];
	vec4 space_sun;
	vec4 space_misc;
	vec4 space_stars;
	vec4 space_shade;
	vec4 space_eye;
	vec4 space_glow[17];
	vec4 space_ring[12];
	vec4 space_pole;
	vec4 space_curtain;
	vec4 space_meteor[8];
};
#include "space_shade.gdshaderinc"
layout(set = 0, binding = 11) uniform samplerCubeArray space_colour;
layout(set = 0, binding = 12) uniform samplerCubeArray space_shape;
#include "space_bodies.gdshaderinc"
#include "space_sky.gdshaderinc"

layout(push_constant, std430) uniform Params {
	vec4 sun_dir;       // towards the sun; w: time (s)
	vec4 sun_color;     // w: flags (bit 0: the voxel march drew first: keep its pixels)
	vec4 sky_color;     // ambient from above; w: map size S
	vec4 ground_color;  // ambient from below; w: the highest ground's radius (m)
	ivec2 size;
	uint seed;
	uint water;         // bits 0-7: the water columns' width (voxels); bit 8: simulated water in the slots,
	                    // 9: the camera is in the sea, 10: splashes, 11: the sea has waves
	vec4 chart;         // the rings' chart (core/planet.h): the water columns' grid
	vec4 air;           // the clouds: clouds.glslinc
	vec4 dark;          // x: 1 when in_sky holds this frame's; y: the light left where no sky is seen; z: the sky at the camera
} pc;

#include "planet_water.glslinc"

vec3 g_N, g_U, g_V;  // the chart's axes

#define MAP_S int(pc.sky_color.w)
#include "planet_map.glslinc"
#include "atmosphere.glslinc"
#include "clouds.glslinc"

// The sun over the map's hills from p, 0 to 1 (its edge as wide as the sun's disc makes it, and more: the texels are 3 m).
float sun_over_hills(vec3 p, vec3 up, vec3 sun) {
	float open = 1.0;
	p += up * 1.5;
	float t = 6.0;
	for (int i = 0; i < 28 && t < 1500.0; i++) {
		vec3 q = p + sun * t;
		float r = length(q);
		if (r > pc.ground_color.w) {
			break;
		}
		float alt = r - ground_radius(q / r);
		open = min(open, 0.5 + alt / (0.05 * t + 1.0));
		if (open <= 0.0) {
			return 0.0;
		}
		t += clamp(alt * 0.7, 5.0 + t * 0.04, 120.0);
	}
	return clamp(open, 0.0, 1.0);
}

// Is there sea at unit direction d: is the generated ground there under the sea's level (Docs/
// PlanetPlan.md section 16; terrain_gen.h)? What was dug, and a cave, under the level inland is dry. From
// the map's land bits; at a shore, where they differ or are nearly level with the sea (`close`: within 3 m of
// it, for the surf), the exact height. bed: the ground's y there.
bool sea_at(vec3 d, bool close, out float bed) {
	int S = int(pc.sky_color.w);
	int f = pl_face_of(d);
	ivec2 i0 = ivec2(floor(clamp((pl_ts(f, d) * 0.5 + 0.5) * float(S) - 0.5, vec2(0.0), vec2(float(S) - 1.001))));
	uint land = 0u;
	bool near = false;
	int band = close ? 70 : 30;
	for (int k = 0; k < 4; k++) {
		uint r = map_raw(f, i0.x + (k & 1), i0.y + (k >> 1));
		land += r >> 15u;
		near = near || abs(bitfieldExtract(int(r), 0, 15) - PL_SEA_Y) < band;
	}
	bed = land == 0u ? float(PL_SEA_Y) - 100.0 : 1e6;
	if (!near && (land == 0u || land == 4u)) {
		return land == 0u;
	}
	int h = tg_planet_height(pc.seed, ivec3(floor(d * PL_NOISE_R + 0.5)), 0);  // planet.h PLANET_NOISE_RADIUS
	bed = float(h);
	return h < PL_SEA_Y;
}

// Is there simulated sea (a source up to the level: a channel dug in from the sea) at direction d? bed: the
// ground's y there, made its floor.
bool sim_sea(vec3 d, bool swash, inout float bed) {
	if ((pc.water & 256u) == 0u || dot(d, g_N) < 0.1) {
		return false;
	}
	int C = int(pc.water & 255u);
	float dn = dot(d, g_N);
	vec2 g = vec2(pl_unwarp(dot(d, g_U) / dn), pl_unwarp(dot(d, g_V) / dn)) * PL_FACE_HALF;
	uint b, m;
	if (!pw_column(ivec2(floor(g / float(C))), C, b, m)) {
		return false;
	}
	ivec2 v = ivec2(floor(g)) - ivec2(floor(g / float(C))) * C;
	bool bank = pw_bank_sea(pw_bank, pw_tile, PL_SEA_Y) && pw_bank_in(pw_bank, v, C);
	for (uint k = 0u; k < 3u; k++) {
		uint s = k < 2u ? cols[b + k] : 0u;
		if (k == 2u ? bank : (s != 0u && ((s >> 30u) & 3u) == 2u && pw_top(s) == PL_SEA_Y)) {
			if (k == 2u && swash) {
				return true;  // a beach beside it: its surf stays
			}
			// Dug out of the land: no surf there (its floor, a column's, would whiten in squares).
			bed = bed < float(PL_SEA_Y) ? min(bed, float(k == 2u ? pw_bank_bottom(pw_bank, pw_tile) : pw_bottom(s))) : float(PL_SEA_Y) - 100.0;
			return true;
		}
	}
	return false;
}

// The first ground along the ray past t_min; -1 if none.
float trace_ground(vec3 o, vec3 d, float t_min) {
	vec2 top = sphere(o, d, pc.ground_color.w + 1.0);
	if (top.y < 0.0) {
		return -1.0;
	}
	float t = max(max(top.x, 0.0), t_min);
	float t_end = top.y;
	float prev = t;
	for (int i = 0; i < 300 && t < t_end; i++) {
		vec3 p = o + d * t;
		float r = length(p);
		float alt = r - ground_radius(p / r);
		if (alt < 0.0) {
			// Overshot: bisect between the last point above and this one.
			float a = prev, b = t;
			for (int k = 0; k < 8; k++) {
				float m = 0.5 * (a + b);
				vec3 q = o + d * m;
				float rq = length(q);
				if (rq - ground_radius(q / rq) < 0.0) {
					b = m;
				} else {
					a = m;
				}
			}
			return b;
		}
		prev = t;
		t += max(alt * 0.4, 0.02 + t * 0.0012);
	}
	return -1.0;
}

vec3 srgb(vec3 c) {
	return pow(c / 255.0, vec3(2.2));
}

uint hash3(ivec3 p) {
	uint h = uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ uint(p.z) * 83492791u;
	h ^= h >> 13u;
	h *= 0x5bd1e995u;
	h ^= h >> 15u;
	return h;
}

// The ground's colour where the map is (as TerrainGen::value_for, without the per-voxel variation).
vec3 ground_albedo(vec3 p, float y, vec3 n, vec3 up) {
	float slope = 1.0 - dot(n, up);
#ifdef TG_THEME
	const int row = th_row(pc.seed, ivec3(floor(up * PL_NOISE_R + 0.5)), int(floor(y)), slope > 0.42);
	vec3 mean = vec3(0.0);
	for (int k = 0; k < 4; k++) {
		const uint v = TH_TOPS[row * 4 + k];
		mean += vec3((v >> 11u) & 31u, (v >> 5u) & 63u, v & 31u) / vec3(31.0, 63.0, 31.0) * 255.0;
	}
	return srgb(mean * 0.25);
#endif
	if (slope > 0.42) {
		return srgb(vec3(128, 124, 118));
	}
	if (y < float(PL_SEA_Y + 30)) {
		return srgb(vec3(204, 186, 140));
	}
	if (y > 8400.0 + float(hash3(ivec3(floor(p / 3.2))) & 255u) * 4.0) {
		return srgb(vec3(236, 240, 246));
	}
	float k = float(hash3(ivec3(floor(p / 1.6))) & 255u) / 255.0;
	return mix(srgb(vec3(86, 140, 60)), srgb(vec3(104, 146, 70)), k);
}

// How much of the swell stands up from the sphere at t metres: past ~300 m it is in the normals only.
float wave_stand(float t) {
	return 1.0 - smoothstep(180.0, 300.0, t);
}

// The point at t along the ray over the waves (metres; negative under them). alt: |o| less the sea's radius.
float over_waves(vec3 o, vec3 rd, float alt, float od, float t, float amp) {
	float q = t * (2.0 * od + t);
	float r = PL_RADIUS_M + alt;
	float a = alt + q / (sqrt(max(r * r + q, 0.0)) + r);
	vec3 p = o + rd * t, g;
	return a - pw_swell(p, normalize(p), pc.sun_dir.w, amp * wave_stand(t), t, g);
}

// The sea's surface along the ray from over it, before t_max; -1 if none. The waves near the camera are
// a height over the sphere, stepped between their crests and troughs, then halved in on.
// Rays start on the camera's near plane: with the eyes a few cm over the water that is under it already,
// and the sea is right there.
float trace_sea(vec3 cam, vec3 o, vec3 rd, float t_max, float amp) {
	float alt = length(o) - PL_RADIUS_M;
	float od = dot(o, rd);
	if (alt < amp && over_waves(o, rd, alt, od, 0.0, amp) <= 0.0) {
		return over_waves(cam, rd, length(cam) - PL_RADIUS_M, dot(cam, rd), 0.0, amp) > 0.0 ? 1e-4 : -1.0;
	}
	vec2 flat_s = sphere(o, rd, PL_RADIUS_M);
	float t_flat = flat_s.x > 0.0 && flat_s.x < t_max ? flat_s.x : -1.0;
	if (alt < -amp) {
		return -1.0;
	}
	if (amp <= 0.0) {
		return t_flat;
	}
	vec2 hi = sphere(o, rd, PL_RADIUS_M + amp), lo = sphere(o, rd, PL_RADIUS_M - amp);
	if (hi.y <= 0.0) {
		return -1.0;
	}
	float t0 = max(hi.x, 0.0);
	if (t0 > 300.0) {
		return t_flat;
	}
	float t1 = min(min(lo.x > 0.0 ? lo.x : hi.y, 300.0), t_max);
	float prev = t0;
	if (t0 < t1) {
		if (t0 > 0.0 && over_waves(o, rd, alt, od, t0, amp) <= 0.0) {
			return t0;
		}
		const int N = 28;
		for (int i = 1; i <= N; i++) {
			float u = float(i) / float(N);
			float t = mix(t0, t1, t0 > 0.0 ? u : u * u);
			if (over_waves(o, rd, alt, od, t, amp) <= 0.0) {
				float a = prev, b = t;
				for (int k = 0; k < 6; k++) {
					float m = 0.5 * (a + b);
					if (over_waves(o, rd, alt, od, m, amp) > 0.0) {
						a = m;
					} else {
						b = m;
					}
				}
				return b;
			}
			prev = t;
		}
	}
	return t_flat > 299.0 ? t_flat : -1.0;
}

// The same from the eye to a pixel where either may be in a cave: what of the way is under the ground has no light of the sky in its air, and too
// little air to hide anything. (Laid over the whole way wherever some sky was seen, it stood in caves as a blue fog.)
void atmosphere_dug(vec3 o, vec3 d, float t_end, float least, out vec3 inscatter, out vec3 transmit) {
	inscatter = vec3(0.0);
	transmit = vec3(1.0);
	const int N = 12;
	const float mu = dot(d, normalize(pc.sun_dir.xyz)), phase = 0.0596831 * (1.0 + mu * mu);
	float from = 0.0;
	for (int i = 0; i < N; i++) {
		const float u = float(i + 1) / float(N), to = t_end * u * u;
		const vec3 p = o + d * (0.5 * (from + to));
		const float r = length(p);
		const float open = smoothstep(-5.0, -0.5, r - ground_radius(p / r));
		const vec3 ext = ATM_BETA * exp(-max(r - PL_RADIUS_M, 0.0) / ATM_H) * ((to - from) * mix(least, 1.0, open));
		inscatter += transmit * sun_transmit(p) * ext * phase * ATM_SUN;
		transmit *= exp(-ext);
		from = to;
	}
	inscatter *= pc.sun_color.rgb;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	bool keep_voxels = (uint(pc.sun_color.w) & 1u) != 0u;
	// The voxel march's depth: > 0 a voxel; < 0 a miss, -(metres) where its ray left the rings (the
	// map is traced from there: nearer, the rings hold the ground and found none).
	float raw = keep_voxels ? imageLoad(out_depth, px).r : 0.0;
	float vdepth = max(raw, 0.0);
	float t_from = raw < 0.0 ? -raw : 0.0;

	mat4 proj = scene.data.projection_matrix;
	mat4 inv_proj = scene.data.inv_projection_matrix;
	mat3 inv_rot = mat3(scene_mat3x4(scene.data.inv_view_matrix));
	mat3 rot = mat3(scene_mat3x4(scene.data.view_matrix));
	vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	vec4 pn = inv_proj * vec4(ndc, 1.0, 1.0);
	vec4 pm = inv_proj * vec4(ndc, 0.5, 1.0);
	vec3 vn = pn.xyz / pn.w;
	vec3 vm = pm.xyz / pm.w;
	vec3 rd = normalize(inv_rot * (vm - vn));
	vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	vec3 o = cam + inv_rot * vn;  // the near-plane point (planet-centred metres)

	// What is already there: the voxels' distance along the ray.
	float t_vox = 1e30;
	if (vdepth > 0.0) {
		vec4 v = inv_proj * vec4(ndc, vdepth, 1.0);
		t_vox = length(v.xyz / v.w - vn);
	}
	float t_ground = vdepth > 0.0 ? -1.0 : trace_ground(o, rd, t_from);
	float t_solid = vdepth > 0.0 ? t_vox : (t_ground >= 0.0 ? t_ground : 1e30);
	vec3 sun = normalize(pc.sun_dir.xyz);
	float time = pc.sun_dir.w;
	pl_chart(pc.chart, g_N, g_U, g_V);
	float amp = (pc.water & 2048u) != 0u ? uintBitsToFloat(tiles[PW_WAVES_AT].x) : 0.0;
	bool in_sea = (pc.water & 512u) != 0u;

	// What stands there without the sea: voxels (bodies, ponds), or the map's ground.
	vec3 color = vec3(0.0);
	vec3 n = -rd;
	float t_hit = t_solid;
	bool keep = vdepth > 0.0;  // depth, normal and velocity stay as they are
	if (vdepth > 0.0) {
		color = imageLoad(out_color, px).rgb;
	} else if (t_ground >= 0.0) {
		vec3 p = o + rd * t_ground;
		vec3 d = normalize(p);
		float y = (length(p) - PL_R0_M) / PL_VOXEL_M;
		n = ground_normal(d);
		vec3 albedo = ground_albedo(p, y, n, d);
		float ndl = max(dot(n, sun), 0.0);
		vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, d) * 0.5 + 0.5) * smoothstep(-0.25, 0.1, dot(d, sun));
		// Lit as the voxels it goes on from are (voxel_planet_march.glsl): the haze is laid over both.
		float day = smoothstep(-0.12, 0.05, dot(d, sun));
		float lit = ndl * day;
		if (lit > 0.0 && length(cam) < pc.ground_color.w + 1500.0) {
			lit *= sun_over_hills(p, d, sun);
		}
		const float seen = space_shadow(p);
		lit *= lit > 0.0 ? cloud_shadow(p, sun, pc.air) * seen : 1.0;
		// (The sky's light comes as it is at the camera.)
		ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, d) * 0.5 + 0.5) * (0.15 + 0.85 * day) * (space_shade.w > 0.0 ? space_soft(seen) / max(space_eye.y, 0.01) : 1.0) * (1.0 + space_moonlight(space_glow[16], p, n, sun));
		color = albedo * (pc.sun_color.rgb * lit + ambient);
	}
	bool drawn = t_solid < 1e29;
	// The sky's and the sun's light as it comes to a voxel here: in a cave neither water nor haze shines.
	const bool under_ground = pc.dark.x > 0.0 && vdepth > 0.0;
	const float open = under_ground ? open_here(px) : 1.0;
	const float grey = mix(pc.dark.y, 1.0, open);

	if (in_sea) {
		// Under the sea (as voxel_water.glsl): the water up to what is there, or to the surface seen from below.
		vec3 up = normalize(o);
		const float daylight = smoothstep(-0.12, 0.05, dot(up, sun));
		const float day = daylight * grey;
		vec3 g;
		float depth0 = max(pw_swell(o, up, time, amp, 0.0, g) - (length(o) - PL_RADIUS_M), 0.0);
		float t_top = sphere(o, rd, length(o) + depth0).y;
		bool exits = t_top < t_solid && dot(rd, normalize(o + rd * t_top)) > 0.0;
		float t_w = min(t_solid, t_top);
		vec3 sun_c = pc.sun_color.rgb * daylight * open * space_shadow(o), sky_c = pc.sky_color.rgb * (0.15 + 0.85 * daylight) * grey;
		float sun_up = max(dot(up, sun), 0.0);
		vec3 light = sun_c * sun_up * 0.55 + sky_c * 0.75;
		vec3 deep = vec3(0.022, 0.11, 0.13) * light * exp(-depth0 * vec3(0.30, 0.07, 0.05)) + vec3(0.002, 0.006, 0.008) * day;
		if (exits) {
			vec3 wp = o + rd * t_w;
			vec3 wu = normalize(wp);
			pw_swell(wp, wu, time, amp, t_w, g);
			float window = smoothstep(0.64, 0.70, dot(rd, wu) + dot(pw_ripple(wp, time) - g, rd));
			vec3 sky_in = mix(sky_c * 1.3 + vec3(0.1) * day, sun_c, pow(max(dot(rd, sun), 0.0), 60.0) * 0.6);
			color = mix(deep * 0.8, sky_in, window);
			n = -wu;
		} else {
			vec3 gp = o + rd * t_w;
			color += color * pw_caustic(gp, PL_RADIUS_M - length(gp), time, t_w) * sun_up * day;
		}
		vec3 absorb = exp(-min(t_w, 1000.0) * vec3(0.95, 0.32, 0.22));
		color = color * absorb + deep * (1.0 - absorb);
		keep = keep && !exits;
		t_hit = clamp(t_w, 0.2, 1000.0);
		drawn = true;
	} else {
		// The sea from over it.
		float t_sea = trace_sea(cam, o, rd, t_solid, amp);
		float bed = 0.0;
		if (t_sea > 0.0) {
			vec3 d = normalize(o + rd * t_sea);
			bool here = sea_at(d, t_sea < 300.0, bed);
			// The generated sea, a channel the sea was let into, or a beach the waves run up (where the sand is
			// higher than they are, it is in front of them).
			bool swash = t_sea < 300.0 && amp > 0.0 && bed < float(PL_SEA_Y) + amp / PL_VOXEL_M;
			if (swash && vdepth > 0.0) {
				// Where the ground seen there was dug away no beach is left: no surf, and only a ledge as
				// high as the sea is washed over, not a hole.
				vec3 gp = o + rd * t_solid;
				int gh = tg_planet_height(pc.seed, ivec3(floor(normalize(gp) * PL_NOISE_R + 0.5)), 0);
				if (length(gp) < pl_radius_at(float(gh) - 2.5)) {
					swash = here || length(gp) > pl_radius_at(float(PL_SEA_Y) - 0.5);
					bed = here ? min(bed, (length(gp) - PL_R0_M) / PL_VOXEL_M) : float(PL_SEA_Y) - 100.0;
				}
			}
			bool sim = sim_sea(d, swash, bed);
			if (!sim && !here && !swash) {
				t_sea = -1.0;
			}
		}
		if (t_sea > 0.0) {
			vec3 p = o + rd * t_sea;
			vec3 up = normalize(p);
			vec3 swell;
			float h = pw_swell(p, up, time, amp, t_sea, swell);
			vec3 sl = pw_ripple(p, time) / (1.0 + t_sea / 40.0) - swell;
			float foam = 0.0;
			if (amp > 0.0 && t_sea < 300.0) {
				// Surf: crests breaking over shallow ground, a white edge where they run up the sand.
				float depth_m = (float(PL_SEA_Y) - bed) * PL_VOXEL_M + h;
				float shallow = 1.0 - smoothstep(0.3, 3.0, depth_m);
				foam = max(shallow * (smoothstep(0.25, 0.85, h / (amp * 0.7)) * 0.95 + 0.12), (1.0 - smoothstep(0.0, 0.25, depth_m)) * 0.85);
				foam *= 1.0 - smoothstep(200.0, 300.0, t_sea);
			}
			if ((pc.water & 1024u) != 0u) {
				pw_splash_rings(p - cam, time, g_N, g_U, g_V, cam, sl, foam);
			}
			n = normalize(up + sl - up * dot(sl, up));
			// What lies under the water along the ray: voxels, or the map's ground.
			float under = drawn ? t_solid - t_sea : 60.0;
			vec3 below = color;
			if (vdepth <= 0.0) {
				below = srgb(vec3(190, 172, 128)) * 0.4;
			} else {
				vec3 gp = o + rd * t_solid;
				below += below * pw_caustic(gp, PL_RADIUS_M - length(gp), time, t_solid) * max(dot(up, sun), 0.0) * open;
			}
			float clarity = exp(-under * 0.25);
			vec3 water = mix(vec3(0.012, 0.05, 0.09) * grey, below * vec3(0.45, 0.75, 0.8), clarity);
			// The water's own colour in the shallows too: dark soil under a hand of water looked dry.
			water += vec3(0.012, 0.055, 0.062) * grey * clarity * (1.0 - exp(-under * 3.0));
			vec3 lit = sun_transmit(p) * pc.sun_color.rgb * open * cloud_shadow(p, sun, pc.air);
			float fres = 0.02 + 0.98 * pow(1.0 - max(dot(-rd, n), 0.0), 5.0);
			// The sky it reflects: the atmosphere along the reflected ray (as the sky shader draws it).
			vec3 refl = reflect(rd, n);
			refl = normalize(refl + up * (abs(dot(refl, up)) - dot(refl, up)));  // never down into the sea
			vec3 sky, sky_tr;
			atmosphere(p + up * 0.5, refl, 1e30, sky, sky_tr);
			sky *= grey;
			float glint = pow(max(dot(refl, sun), 0.0), 400.0) * 6.0;
			color = mix(water * (0.35 + 0.65 * max(dot(n, sun), 0.0)), sky, fres) + lit * glint;
			if (foam > 0.01) {
				const float day = smoothstep(-0.12, 0.05, dot(up, sun)) * grey;
				vec3 white = 0.85 * (lit * max(dot(n, sun), 0.0) * 0.8 + (pc.sky_color.rgb * 0.9 + vec3(0.04)) * day);
				float froth = clamp((pw_foam(p + vec3(0.21, 0.13, 0.17) * time) - (1.0 - foam)) * 3.0, 0.0, 1.0) * min(foam * 4.0, 1.0);
				color = mix(color, white, froth * 0.9);
			}
			t_hit = t_sea;
			keep = false;
			drawn = true;
		}
		// Spray thrown up by splashes, over whatever is behind it.
		if ((pc.water & 1024u) != 0u) {
			float t_spray;
			float spray = pw_splash_spray(rd, drawn ? t_hit + length(o - cam) : 1e30, time, g_N, g_U, g_V, cam, t_spray);
			vec3 up = normalize(cam);
			vec3 white = 0.9 * (pc.sun_color.rgb * space_shadow(cam) * open * max(dot(sun, up), 0.0) * 0.8 + (pc.sky_color.rgb * 0.9 + vec3(0.04)) * grey);
			if (drawn) {
				color = mix(color, white, spray);
			} else if (spray > float(hash3(ivec3(px, int(time * 60.0))) & 255u) / 255.0) {
				color = white;  // before the sky, which Godot draws later: some pixels each frame
				t_hit = t_spray;
				n = up;
				drawn = true;
			}
		}
		if (!drawn && space_sun.w > 0.0) {
			// Another planet or a moon. (The sky draws it too, but the sky's pixels have no motion of their own: flown towards
			// it was smeared.)
			float met;
			const vec4 ball = space_look(o, rd, vec3(1.0, 0.96, 0.9), met);
			if (met > 0.0) {
				color = ball.rgb;
				n = -rd;
				t_hit = met;
				drawn = true;
			}
		}
		if (drawn) {
			vec3 ins, tr;
			if (under_ground && min(open, pc.dark.z) < 1.0 && t_hit < 1500.0) {
				atmosphere_dug(o, rd, t_hit, pc.dark.y, ins, tr);
			} else {
				atmosphere(o, rd, t_hit, ins, tr);
			}
			color = color * tr + ins;
			if (space_sun.w > 0.0) {
				// What of a ring is before it, and seen from over them the auroras.
				const vec4 rings = space_rings(o, rd, vec3(1.0, 0.96, 0.9), t_hit);
				color = color * rings.a + rings.rgb;
				if (length(o) > space_misc.w + space_curtain.x) {
					color += space_aurora(o, rd, sun, t_hit);
				}
			}
		}
	}
	if (!drawn) {
		imageStore(out_depth, px, vec4(0.0));  // sky: Godot's sky pass draws it
		// So far away only the turn of the view moves it: said so, or the smoothing (FSR2) drags the stars along.
		vec4 now = proj * vec4(rot * rd, 1.0);
		vec4 was = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * rd, 1.0);
		imageStore(out_velocity, px, vec4((was.xy / was.w - scene.prev_data.taa_jitter) * 0.5 - (now.xy / now.w - scene.data.taa_jitter) * 0.5, 0.0, 0.0));
		return;
	}
	imageStore(out_color, px, vec4(color, 1.0));
	if (keep) {
		return;
	}

	vec3 rel = o + rd * t_hit - cam;
	vec4 clip = proj * vec4(rot * rel, 1.0);
	float depth = clip.z / clip.w;
	vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
	mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
	vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam - cam_prev), 1.0);
	vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
	vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;

	imageStore(out_depth, px, vec4(depth));
	imageStore(out_normal, px, vec4(n * 0.5 + 0.5, 1.0));
	imageStore(out_velocity, px, vec4(prev_uv - cur_uv, 0.0, 0.0));
}
