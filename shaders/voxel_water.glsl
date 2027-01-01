#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require

// The water pass (Docs/WaterPlan.md step 2, 3.4; PerfAndVisuals V15): ring-0 water drawn over the
// ring march's output (after the objects pass, before the composite). Per pixel a 2D DDA walks the
// water columns (column_vox level-0 voxels wide) along the ray in x and z, a dry tile (64 x 64 voxels)
// in one step; the first column whose water box the ray enters before what the march wrote (its
// depth: terrain or a body) is the water's surface. There the pixel is the terrain seen through the
// water (tinted by the depth travelled in it, absorption) mixed with the sky by fresnel, animated
// normals on top faces and a sun glint, then fogged as the march fogs. Depth, normal and velocity
// become the water surface's, so TAA and the upscaler see it (it does not move: velocity is the
// camera's, as for terrain).
//
// The generated sea (WaterPlan 3.2 and 3.4, step 4): a plane at the sea level, out to the last ring,
// where the ray meets it before what the march drew and the generated column there is under the level
// at the level of the ring that drew it (its top as that ring's voxels make it: the coast matches the
// coarse terrain). Simulated sea columns (sources up to the level) coincide with it. With the camera in
// the sea (the CPU's test, flag bit 2) the pixel is tinted by the water up to the surface or the ground.
//
// Buffers (layout authority: core/gpu_layout.h, "Water"):
//   tiles[64 * 64] uvec4 {tx, tz, flags (bit 0: water, bits 8-31: pool slot), column_vox}, entry
//         (tx & 63) + 64 * (tz & 63): a window of 205 m around the camera (the simulation region);
//         then tiles[4096], tiles[4097]: the box of all drawn water (level-0 voxels, lo.xyz, hi.xyz);
//   tiles[4098 + 2 i], tiles[4099 + 2 i] (i < 8): the splashes (WaterPlan section 16; gpu_layout.h);
//   far: wet tiles the table does not draw, out to 410 m, as 8 x 8 cells of 40 cm (a span each: the
//         lowest bottom to the highest top of the columns over it), in a 256 x 256 tile table
//         {key, slot + 1}, with their box; walked like the columns after them (flag bit 3).
//   cols: n * n * 8 uints per pool slot (gpu_layout.h water_slot_uints), column (lx, lz) at (lz * n + lx) * 2, two spans,
//         each bits 0-19 bottom (signed), 20-29 depth, 30-31 kind; 0 = none. Then at n * n * 2 + lz * n + lx
//         the column's motion word: bits 0-3 water falls in over its +x, -x, +z, -z edge, 4-11 the fall's
//         height over the landing span's top (voxels), 12-13 the sheet's thickness - 1 (quarters of a
//         column), 14 the landing span, 16-19 foam, 20-25 / 26-31 surface velocity x / z (signed, 0.25 m/s).
//         Then at n * n * 3 + lz * n + lx its bank word (gpu_layout.h): voxels beside water drawn wet.
//
// Waterfalls and foam (WaterPlan section 11): where water pours over a drop into a column, a sheet is
// drawn against that edge from the landing water up to the top of the water pouring in, streaked and
// white with air. Foam (the motion word's, blended between columns) whitens the top where water lands
// or runs fast; the top's ripples drift with the surface velocity (two phases, so they never stretch).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "terrain_gen.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict readonly buffer Tiles { uvec4 tiles[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Cols { uint cols[]; };
layout(set = 0, binding = 7, std430) restrict readonly buffer Far { uint far[]; };
layout(rgba16f, set = 0, binding = 8) uniform restrict readonly image2D in_lamp;  // the carried lamp's light (voxel_lamp.glsl)
#include "lamp.glslinc"
layout(rg16f, set = 0, binding = 9) uniform restrict readonly image2D in_sky;  // open sky (voxel_sky.glsl)
#include "sky_here.glslinc"

// Far water (gpu_layout.h, "Far water"; WaterPlan section 13).
#define FAR_EDGE 256
#define FAR_TABLE (FAR_EDGE * FAR_EDGE)
#define FAR_CELL 8
#define FAR_CELLS 8
#define FAR_BOX (FAR_TABLE * 2)
#define FAR_POOL (FAR_BOX + 8)
// Distant water (gpu_layout.h, WaterPlan section 19): entries of 8 x 8 tiles, a cell a tile.
#define DIST_EDGE 256
#define DIST_TILES 8
#define DIST_BASE (FAR_POOL + 2048 * 64)
#define DIST_BOX (DIST_BASE + DIST_EDGE * DIST_EDGE * 2)
#define DIST_POOL (DIST_BOX + 8)


layout(push_constant, std430) uniform Params {
	ivec4 cam;           // camera position in level-0 voxels, floored; w = column_vox
	vec4 cam_frac;       // camera position minus cam; w = voxel size (m)
	vec4 sun_dir;        // towards the sun; w = time (s)
	vec4 sun_color;      // w: unused
	vec4 sky_color;      // ambient from above; w = debug view
	vec4 ground_color;   // ambient from below; w = how far water is looked for (level-0 voxels)
	ivec2 size;
	uint frame;
	uint flags;          // FLAG_*; bits 8-15: the light left where no sky is seen, 16-23: the sky at the camera (x 255)
	ivec4 sea;           // x: sea level (level-0 voxels), y: terrain seed, z: ring count, w: flags (bit 0
	                     // simulated water in the slots, bit 1 the sea, bit 2 the camera in the sea)
} pc;

#define FLAG_LAMP 1u  // the lamp is lit
#define FLAG_SKY 2u   // in_sky holds this frame's

#define DEBUG_SHADED 0
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3

int floor_div(int a, int b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

// A box (camera-relative level-0 voxels) along the ray: the entry t (or a large value), the entry
// face's axis and the exit t.
float box_hit(vec3 o, vec3 inv_d, vec3 lo, vec3 hi, out int axis, out float t_exit) {
	vec3 t0 = (lo - o) * inv_d;
	vec3 t1 = (hi - o) * inv_d;
	vec3 tn = min(t0, t1);
	vec3 tf = max(t0, t1);
	float enter = max(max(tn.x, tn.y), tn.z);
	t_exit = min(min(tf.x, tf.y), tf.z);
	axis = (tn.x >= tn.y && tn.x >= tn.z) ? 0 : ((tn.y >= tn.z) ? 1 : 2);
	return enter <= t_exit ? enter : 1e30;
}

// The water box of span `s` in column `col` (absolute column coords), camera-relative level-0 voxels.
float span_hit(vec3 o, vec3 inv_d, ivec2 col, int C, uint s, float down, out int axis, out float t_exit) {
	int bottom = int(s << 12) >> 12;  // sign-extend bits 0-19
	int depth = int((s >> 20u) & 0x3FFu);
	vec3 lo = vec3(float(col.x * C - pc.cam.x), float(bottom - pc.cam.y), float(col.y * C - pc.cam.z));
	vec3 hi = lo + vec3(float(C), float(depth) - down, float(C));
	return box_hit(o, inv_d, lo, hi, axis, t_exit);
}

// Column `col`'s spans and motion word in the pool; false where no water is drawn. g_bank: its bank word
// (gpu_layout.h water cols; 0: none), g_tile: its tile's flags and width words.
uint g_bank = 0u;
uvec2 g_tile = uvec2(0u);
bool column_at(ivec2 col, int C, out uint base, out uint motion) {
	int n = 64 / C;
	ivec2 tile = ivec2(floor_div(col.x, n), floor_div(col.y, n));
	uvec4 h = tiles[uint(tile.x & 63) + 64u * uint(tile.y & 63)];
	base = 0u;
	motion = 0u;
	g_bank = 0u;
	if (int(h.x) != tile.x || int(h.y) != tile.y || (h.z & 1u) == 0u || int(h.w & 255u) != C) {
		return false;
	}
	ivec2 l = col - tile * n;
	uint slot = ((h.z >> 8u) & 0xFFFu) * uint(n * n * 8);
	uint i = uint(l.y * n + l.x);
	base = slot + i * 2u;
	motion = cols[slot + uint(n * n * 2) + i];
	g_bank = cols[slot + uint(n * n * 3) + i];
	g_tile = h.zw;
	return (cols[base] | cols[base + 1u] | g_bank) != 0u;
}

// A bank word's top and depth, and whether it is the sea's.
int bank_top(uint b, uvec2 tile) {
	return (int(tile.y) >> 8) + int((b >> 16u) & 1023u);
}

int bank_depth(uint b) {
	int d = int(b >> 26u);
	return d <= 32 ? d : 32 + (d - 32) * (d - 32);
}

bool bank_sea(uint b, uvec2 tile) {
	return b != 0u && (tile.x & 2u) != 0u && bank_top(b, tile) == pc.sea.x;
}

// Is there bank water at voxel v of a column (0 .. C-1 each way)?
bool bank_in(uint b, ivec2 v, int C) {
	int cs = max(C / 4, 1);
	ivec2 q = clamp(v, ivec2(0), ivec2(C - 1)) / cs;
	return ((b >> uint(q.y * (C / cs) + q.x)) & 1u) != 0u;
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash12(i), hash12(i + vec2(1.0, 0.0)), f.x), mix(hash12(i + vec2(0.0, 1.0)), hash12(i + vec2(1.0, 1.0)), f.x), f.y);
}

// The top's ripple slopes at world xz (metres), drifted by `off`.
vec2 ripple(vec2 w, float time) {
	float nx = 0.045 * sin(w.x * 2.3 + time * 1.3) + 0.025 * sin((w.x + w.y) * 5.9 + time * 2.1);
	float nz = 0.045 * cos(w.y * 2.6 + time * 1.1) + 0.025 * cos((w.x - w.y) * 4.8 - time * 1.7);
	return vec2(nx, nz);
}

// Foam's pattern at world xz (metres): bubbles in clumps, 0..1.
float foam_pattern(vec2 w) {
	return 0.65 * vnoise(w * 7.0) + 0.35 * vnoise(w * 19.0 + 3.1);
}

// Splashes (WaterPlan section 16; gpu_layout.h WATER_SPLASH_BASE): where something went into the water,
// a crown of spray rising and falling back, a jet in the middle, and rings running out over the top.
#define SPLASHES 8
#define SPLASH_BASE 4098
#define WAVES_AT (SPLASH_BASE + 2 * SPLASHES)

// Splash i: its centre on the surface (camera-relative level-0 voxels), strength, age (s) and radius
// (voxels); false when there is none or it is over.
bool splash_get(int i, float time, out vec3 c, out float strength, out float age, out float radius) {
	uvec4 a = tiles[SPLASH_BASE + 2 * i];
	uvec4 b = tiles[SPLASH_BASE + 2 * i + 1];
	strength = uintBitsToFloat(a.w);
	age = time - uintBitsToFloat(b.x);
	age += age < 0.0 ? 3600.0 : 0.0;  // the clock wraps each hour
	radius = uintBitsToFloat(b.y);
	c = vec3(ivec3(a.xyz) - pc.cam.xyz);
	return strength > 0.0 && age < 4.0;
}

// The rings on the top at p (camera-relative voxels): their slopes added to `sl`, their foam to `foam`.
void splash_rings(vec3 p, float time, float vs, inout vec2 sl, inout float foam) {
	for (int i = 0; i < SPLASHES; i++) {
		vec3 c;
		float strength, age, radius;
		if (!splash_get(i, time, c, strength, age, radius) || abs(p.y - c.y) > 40.0) {
			continue;
		}
		vec2 d = (p.xz - c.xz) * vs;
		float dist = length(d);
		float r0 = radius * vs;
		float R = r0 + 1.4 * age;  // a shallow-water wave, ~1.4 m/s
		float w = 0.15 + 0.12 * age;
		float amp = strength * exp(-0.8 * age) / (1.0 + 0.4 * R);
		float x1 = (dist - R) / w;
		float x2 = (dist - 0.6 * R) / w;
		float g1 = exp(-x1 * x1);
		float g2 = exp(-x2 * x2);
		vec2 dir = dist > 1e-3 ? d / dist : vec2(0.0);
		sl += dir * amp * (-1.4 * x1 * g1 - 0.7 * x2 * g2);
		foam = max(foam, clamp(g1 * amp * 2.6, 0.0, 1.0));
		// White water where it went in, fading in a second.
		foam = max(foam, clamp((1.0 - dist / (r0 * 1.3 + 0.2)) * 2.0, 0.0, 1.0) * min(strength, 1.0) * exp(-2.0 * age));
	}
}

// The spray along the ray before t_max: a crown (a thin wall of droplets around where it went in,
// rising and falling back) and a jet in its middle a moment later. Returns its opacity; t_spray the
// nearest point seen.
float splash_spray(vec3 o, vec3 rd, float t_max, float time, float vs, out float t_spray) {
	float alpha = 0.0;
	t_spray = 1e30;
	for (int i = 0; i < SPLASHES; i++) {
		vec3 c;
		float strength, age, radius;
		if (!splash_get(i, time, c, strength, age, radius)) {
			continue;
		}
		float life = 0.9 + 0.3 * strength;
		for (int part = 0; part < 2; part++) {
			float a, H, R;
			if (part == 0) {
				a = age / life;
				H = (0.25 + 0.55 * strength) * 4.0 * a * (1.0 - a) / vs;
				R = (radius * vs * 1.1 + 0.9 * age * (0.6 + strength)) / vs;
			} else {
				a = (age - 0.25) / 0.8;
				H = (0.3 + 0.7 * strength) * 4.0 * a * (1.0 - a) / vs;
				R = (0.05 + 0.05 * strength) / vs;
				if (strength < 0.3) {
					continue;
				}
			}
			if (a <= 0.0 || a >= 1.0 || H < 1.0) {
				continue;
			}
			// A vertical cylinder of radius R around the centre, from the surface up H.
			vec2 oc = o.xz - c.xz;
			float A = dot(rd.xz, rd.xz);
			float B = dot(oc, rd.xz);
			float disc = B * B - A * (dot(oc, oc) - R * R);
			if (disc <= 0.0 || A < 1e-8) {
				continue;
			}
			float sq = sqrt(disc);
			for (int k = 0; k < 2; k++) {
				float t = (-B + (k == 0 ? -sq : sq)) / A;
				float y = o.y + rd.y * t - c.y;
				if (t <= 0.0 || t >= t_max || y < 0.0 || y > H) {
					continue;
				}
				vec2 hp = oc + rd.xz * t;
				float ang = atan(hp.y, hp.x);
				float u = y / H;
				float dens = part == 0
						? 0.6 * vnoise(vec2(ang * 9.0 + float(i) * 3.1, y * vs * 14.0 - age * 6.0)) + 0.4 * vnoise(vec2(ang * 23.0, y * vs * 31.0 + float(i)))
						: vnoise(vec2(ang * 4.0 + float(i), y * vs * 20.0 - age * 8.0));
				float drop = smoothstep(0.42, 0.72, dens) * (1.0 - u * u) * (1.0 - 0.6 * a) * min(strength * 1.5, 1.0);
				alpha += (1.0 - alpha) * drop * 0.85;
				t_spray = min(t_spray, t);
			}
		}
	}
	return alpha;
}

// Is the plane point p (camera-relative level-0 voxels) generated sea, as the ring drawing it sees the
// ground? Ring L spans 8 sectors of 64 << L voxels each way from a centre near the camera.
bool sea_here(vec3 p, out int top) {
	top = 1 << 29;  // past the last ring: nothing (not even the waves' run-up)
	vec3 a = abs(p);
	float d = max(a.x, max(a.y, a.z));
	int rings = max(pc.sea.z, 1);
	if (d >= float(512 << (rings - 1))) {
		return false;  // past the last ring: nothing is drawn there
	}
	int L = 0;
	while (L < rings - 1 && d >= float(416 << L)) {
		L++;
	}
	int s = 1 << L;
	ivec2 v = pc.cam.xz + ivec2(floor(p.xz));
	ivec2 col = ivec2(floor_div(v.x, s), floor_div(v.y, s));
	int h = tg_height(uint(pc.sea.y), col.x * s + (s >> 1), col.y * s + (s >> 1), L);
	top = (floor_div(h - tg_solid_threshold(s), s) + 1) * s;  // above its highest solid voxel
	return top < pc.sea.x;
}

// The sea's waves (WaterPlan section 18; core/water.h sea_wave and SEA_SWELLS, change both together):
// four swells, their heights shares of `amp` (metres). Returns the height over the level (metres) at
// world xz (metres); grad its slope. `fade` thins the shorter swells far away (they would shimmer).
float sea_wave(vec2 w, float time, float amp, float fade, out vec2 grad) {
	const float TAU = 6.283185307;
	const vec4 LEN = vec4(31.0, 19.0, 11.0, 6.5);
	const vec4 SHARE = vec4(0.45, 0.28, 0.17, 0.10);
	const vec4 ANGLE = vec4(0.6, 1.05, -0.1, 1.7);
	const vec4 PHASE = vec4(0.0, 1.7, 4.1, 2.9);
	float h = 0.0;
	grad = vec2(0.0);
	for (int i = 0; i < 4; i++) {
		float k = TAU / LEN[i];
		float omega = TAU * round(sqrt(9.81 * k) * 3600.0 / TAU) / 3600.0;  // whole cycles an hour
		vec2 dir = vec2(cos(ANGLE[i]), sin(ANGLE[i]));
		float a = amp * SHARE[i] * clamp(1.0 - fade * 6.5 / LEN[i], 0.0, 1.0);
		float th = mod(k * dot(dir, w), TAU) - mod(omega * time, TAU) + PHASE[i];
		h += a * sin(th);
		grad += a * k * cos(th) * dir;
	}
	return h;
}

// Is p (camera-relative voxels) a sea column the water simulates (a source up to the level)?
bool sim_sea(vec3 p) {
	if ((pc.sea.w & 1) == 0) {
		return false;
	}
	int C = pc.cam.w;
	ivec2 col = ivec2(floor_div(pc.cam.x + int(floor(p.x)), C), floor_div(pc.cam.z + int(floor(p.z)), C));
	uint b, m;
	if (!column_at(col, C, b, m)) {
		return false;
	}
	for (uint k = 0u; k < 2u; k++) {
		uint s = cols[b + k];
		if (s != 0u && ((s >> 30u) & 3u) == 2u && (int(s << 12) >> 12) + int((s >> 20u) & 0x3FFu) == pc.sea.x) {
			return true;
		}
	}
	return bank_sea(g_bank, g_tile) && bank_in(g_bank, pc.cam.xz + ivec2(floor(p.xz)) - col * C, C);
}

// The sea's surface along the ray (camera-relative voxels) before t_max: the waves' height field,
// marched between their crests and troughs, then refined. Rays from under the troughs are the
// under-water path's.
bool sea_trace(vec3 o, vec3 rd, float t_max, float amp_m, float vs, float time, out float t_out) {
	t_out = 1e30;
	float y0 = float(pc.sea.x - pc.cam.y);
	float amp = amp_m / vs;
	float top = y0 + amp;
	float bot = y0 - amp;
	float t0 = 0.0;
	float t1 = t_max;
	if (o.y > top) {
		if (rd.y >= -1e-7) {
			return false;
		}
		t0 = (top - o.y) / rd.y;
	} else if (o.y < bot) {
		return false;
	}
	if (rd.y < -1e-7) {
		t1 = min(t1, (bot - o.y) / rd.y);
	}
	if (amp <= 0.0) {
		if (rd.y >= -1e-7 || o.y < y0) {
			return false;
		}
		t_out = (y0 - o.y) / rd.y;
		return t_out < t_max;
	}
	// Past ~300 m the swell is drawn by its normals only (a flat plane at the level).
	const float FAR_T = 6000.0;
	if (t0 > FAR_T) {
		if (rd.y >= -1e-7 || o.y < y0) {
			return false;
		}
		t_out = (y0 - o.y) / rd.y;
		return t_out < t_max;
	}
	t1 = min(t1, max(FAR_T, t0));
	if (t0 >= t1) {
		return false;
	}
	vec2 g;
	vec2 cam_m = vec2(pc.cam.xz) * vs;
	float prev_t = t0;
	float prev_f = o.y + rd.y * t0 - (y0 + sea_wave(cam_m + (o.xz + rd.xz * t0) * vs, time, amp_m, t0 * vs / 60.0, g) / vs);
	if (prev_f <= 0.0) {
		t_out = t0;
		return true;
	}
	const int N = 24;
	for (int i = 1; i <= N; i++) {
		float u = float(i) / float(N);
		float t = mix(t0, t1, u * u);  // finer near the camera
		float f = o.y + rd.y * t - (y0 + sea_wave(cam_m + (o.xz + rd.xz * t) * vs, time, amp_m, t * vs / 60.0, g) / vs);
		if (f <= 0.0) {
			float a = prev_t, b = t;
			for (int j = 0; j < 6; j++) {
				float m = 0.5 * (a + b);
				float fm = o.y + rd.y * m - (y0 + sea_wave(cam_m + (o.xz + rd.xz * m) * vs, time, amp_m, m * vs / 60.0, g) / vs);
				if (fm > 0.0) {
					a = m;
				} else {
					b = m;
				}
			}
			t_out = b;
			return true;
		}
		prev_t = t;
		prev_f = f;
	}
	if (t1 >= FAR_T && rd.y < -1e-7 && o.y >= y0) {
		t_out = (y0 - o.y) / rd.y;  // past the traced part: the level
		return t_out < t_max;
	}
	return false;
}

// A far level's walk (sections 13 and 19): the summaries in its table (at `tbl`, its box at `boxo`,
// its pool at `pool`), walked a cell (FC voxels) at a time, an entry (CELLS cells across) without
// water in one step, only through its box, before t_lim. On a hit: true, and the hit's t, face axis,
// exit t, kind and top.
bool far_walk(uint tbl, uint boxo, uint pool, int FC, int CELLS, int EDGE, vec3 o, vec3 rd, vec3 inv_d, float t_lim,
		inout float t_hit, inout int axis, inout float t_out, inout uint kind, inout int wtop) {
	ivec3 blo = ivec3(int(far[boxo]), int(far[boxo + 1u]), int(far[boxo + 2u]));
	ivec3 bhi = ivec3(int(far[boxo + 4u]), int(far[boxo + 5u]), int(far[boxo + 6u]));
	vec3 lo = vec3(blo - pc.cam.xyz), hi = vec3(bhi - pc.cam.xyz);
	vec3 b0 = (lo - o) * inv_d, b1 = (hi - o) * inv_d;
	float enter = max(max(min(b0.x, b1.x), min(b0.y, b1.y)), min(b0.z, b1.z));
	float leave = min(min(max(b0.x, b1.x), max(b0.y, b1.y)), max(b0.z, b1.z));
	if (any(greaterThan(blo, bhi)) || enter > leave || leave < 0.0 || enter >= t_lim) {
		return false;
	}
	vec2 d2 = rd.xz;
	int EV = FC * CELLS;  // voxels along an entry
	ivec2 fq = ivec2(floor_div(pc.cam.x, FC), floor_div(pc.cam.z, FC));
	vec2 fr = vec2(pc.cam.xz - fq * FC);
	float ft = max(enter, 0.0);
	float ft_walk = min(t_lim, leave + 1.0);
	for (int i = 0; i < 512 && ft <= ft_walk; i++) {
		vec2 u = (o.xz + d2 * ft + fr) / float(FC);
		ivec2 cell = fq + ivec2(floor(u));
		ivec2 ent = ivec2(floor_div(cell.x, CELLS), floor_div(cell.y, CELLS));
		uint e = uint(ent.x & (EDGE - 1)) + uint(EDGE) * uint(ent.y & (EDGE - 1));
		uint key = (uint(ent.x) & 0xFFFFu) | (uint(ent.y) << 16u);
		uint slot1 = far[tbl + e * 2u + 1u];
		if (far[tbl + e * 2u] != key || slot1 == 0u) {
			vec2 tlo = vec2(ent * EV - pc.cam.xz);
			vec2 tnext = mix(tlo, tlo + float(EV), greaterThan(d2, vec2(0.0)));
			vec2 tt = (tnext - o.xz) * inv_d.xz;
			ft = max(min(tt.x, tt.y), ft) + 1e-3;
			continue;
		}
		ivec2 l = cell - ent * CELLS;
		uint s = far[pool + (slot1 - 1u) * uint(CELLS * CELLS) + uint(l.y * CELLS + l.x)];
		vec2 cell_lo = vec2(cell - fq) * float(FC) - fr;
		vec2 next = mix(cell_lo, cell_lo + float(FC), greaterThan(d2, vec2(0.0)));
		vec2 tm = (next - o.xz) * inv_d.xz;
		float t_cell = max(min(tm.x, tm.y), ft);
		if (s != 0u) {
			int ax;
			float te;
			float tn = span_hit(o, inv_d, cell, FC, s, 0.0, ax, te);
			if (te > 0.0 && tn < t_lim) {
				t_hit = max(tn, 0.0);
				axis = ax;
				t_out = te;
				kind = (s >> 30u) & 3u;
				wtop = (int(s << 12) >> 12) + int((s >> 20u) & 0x3FFu);
				return true;
			}
		}
		ft = t_cell + 1e-3;
	}
	return false;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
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
	float vs = pc.cam_frac.w;
	vec3 o = pc.cam_frac.xyz + (inv_rot * vn) / vs;

	// What the march (and the objects pass) wrote: its distance along this ray.
	float max_t = pc.ground_color.w;
	float dz = imageLoad(out_depth, px).r;
	float t_terrain = 1e30;
	if (dz > 1e-6) {
		vec4 pv = inv_proj * vec4(ndc, dz, 1.0);
		t_terrain = (length(pv.xyz / pv.w) - length(vn)) / vs;
	}
	float t_end = min(t_terrain, max_t);

	// 2D DDA over columns of C voxels, camera-relative: column = q + floor((p.xz + r) / C).
	int C = pc.cam.w;
	int n = 64 / C;
	ivec2 q = ivec2(floor_div(pc.cam.x, C), floor_div(pc.cam.z, C));
	vec2 r = vec2(pc.cam.xz - q * C);
	vec2 d2 = rd.xz;
	vec3 inv_d = 1.0 / max(abs(rd), vec3(1e-9)) * sign(rd + vec3(1e-30));
	ivec2 stp = ivec2(d2.x >= 0.0 ? 1 : -1, d2.y >= 0.0 ? 1 : -1);
	vec2 t_delta = vec2(float(C)) * abs(inv_d.xz);

	// The box of all drawn water: rays that miss it skip the walk; the rest walk only through it.
	float t = 0.0;
	float t_walk = t_end;
	if ((pc.sea.w & 1) != 0) {
		ivec3 blo = ivec3(tiles[4096].xyz), bhi = ivec3(tiles[4097].xyz);
		vec3 lo = vec3(blo - pc.cam.xyz), hi = vec3(bhi - pc.cam.xyz);
		vec3 b0 = (lo - o) * inv_d, b1 = (hi - o) * inv_d;
		float enter = max(max(min(b0.x, b1.x), min(b0.y, b1.y)), min(b0.z, b1.z));
		float leave = min(min(max(b0.x, b1.x), max(b0.y, b1.y)), max(b0.z, b1.z));
		if (any(greaterThan(blo, bhi)) || enter > leave || leave < 0.0) {
			t_walk = -1.0;  // no walk
		} else {
			t = max(enter, 0.0);
			t_walk = min(t_end, leave + 1.0);
		}
	}
	// The sea's waves (section 18): their height (metres), from the list after the splashes.
	float sea_amp = (pc.sea.w & 2) != 0 ? uintBitsToFloat(tiles[WAVES_AT].x) : 0.0;
	bool sea_waves_on = sea_amp > 0.0 && (pc.sea.w & 4) == 0;
	float t_sea_in = 1e30;  // where the ray went into the sea: other water past that has no surface to see
	bool hit = false;
	float t_hit = 0.0;
	float t_out = 0.0;
	int axis = 1;
	uint kind = 1u;
	int wtop = 0;  // the hit water's top (level-0 voxels): its surface over the camera or the ground
	for (int i = 0; i < 256 && t <= t_walk && (pc.sea.w & 1) != 0; i++) {
		vec2 u = (o.xz + d2 * t + r) / float(C);
		ivec2 col = q + ivec2(floor(u));
		// Next column boundary along each axis from here.
		vec2 cell_lo = vec2(col - q) * float(C) - r;  // the column's low corner, camera-relative
		vec2 next = mix(cell_lo, cell_lo + float(C), greaterThan(d2, vec2(0.0)));
		vec2 tm = (next - o.xz) * inv_d.xz;
		float t_col = max(min(tm.x, tm.y), t);
		ivec2 tile = ivec2(floor_div(col.x, n), floor_div(col.y, n));
		uvec4 h = tiles[uint(tile.x & 63) + 64u * uint(tile.y & 63)];
		bool wet = int(h.x) == tile.x && int(h.y) == tile.y && (h.z & 1u) != 0u && int(h.w & 255u) == C;
		if (!wet) {
			// Leave the whole tile.
			vec2 tlo = vec2(tile * (n * C) - pc.cam.xz);
			vec2 tnext = mix(tlo, tlo + float(n * C), greaterThan(d2, vec2(0.0)));
			vec2 tt = (tnext - o.xz) * inv_d.xz;
			t = max(min(tt.x, tt.y), t) + 1e-3;
			continue;
		}
		ivec2 l = col - tile * n;
		uint slot = ((h.z >> 8u) & 0xFFFu) * uint(n * n * 8);
		uint base = slot + uint(l.y * n + l.x) * 2u;
		float best = 1e30;
		// How far under their tops the surfaces are drawn now (gpu_layout.h; voxel_planet_water.glsl).
		uint ew = cols[slot + uint(n * n * 4) + uint(l.y * n + l.x)], eb = cols[slot + uint(n * n * 5) + uint(l.y * n + l.x)];
		vec3 down = mix(vec3(ew & 255u, (ew >> 16u) & 255u, eb & 255u), vec3((ew >> 8u) & 255u, ew >> 24u, (eb >> 8u) & 255u),
				clamp(mod(pc.sun_dir.w - float(h.z >> 20u) / 64.0, 60.0) / 0.108, 0.0, 1.0)) / 16.0;
		for (uint k = 0u; k < 2u; k++) {
			uint s = cols[base + k];
			if (s == 0u) {
				continue;
			}
			if ((eb & (65536u << k)) != 0u) {
				// A film, voxel by voxel of its floor (gpu_layout.h).
				uint at = uint(l.y * n + l.x);
				int B = int(s << 12) >> 12;
				float thick = float((s >> 20u) & 0x3FFu) - (k == 0u ? down.x : down.y);
				// Its whole column first: most rays miss it. Then from voxel to voxel along the ray, seven at most.
				vec3 clo = vec3(ivec3(col.x * C, B - 14, col.y * C) - pc.cam.xyz);
				int cax;
				float ct;
				float cn = box_hit(o, inv_d, clo, clo + vec3(4.0, 14.0 + thick, 4.0), cax, ct);
				float tc = max(cn, 0.0);
				for (int m = 0; m < 7 && ct > 0.0 && tc < min(ct, best); m++) {
					vec2 at2 = o.xz + d2 * (tc + 1e-3);
					ivec2 v = clamp(ivec2(floor(at2 - clo.xz)), ivec2(0), ivec2(3));
					vec2 edge = clo.xz + vec2(v) + vec2(greaterThan(d2, vec2(0.0)));
					vec2 tv = (edge - o.xz) * inv_d.xz;
					int q = v.y * 4 + v.x;
					int under = int((cols[slot + uint(n * n * (q < 8 ? 6 : 7)) + at] >> uint(4 * (q & 7))) & 15u);
					if (under < 15) {
						vec3 lo = vec3(clo.x + float(v.x), float(B - under - pc.cam.y), clo.z + float(v.y));
						int ax;
						float te;
						float tn = box_hit(o, inv_d, lo, lo + vec3(1.0, thick, 1.0), ax, te);
						if (te > 0.0 && tn < best) {
							best = tn;
							axis = ax;
							t_out = te;
							kind = (s >> 30u) & 3u;
							wtop = B - under + 1;
							break;
						}
					}
					tc = max(min(tv.x, tv.y), tc) + 1e-4;
				}
				continue;
			}
			int ax;
			float te;
			float tn = span_hit(o, inv_d, col, C, s, k == 0u ? down.x : down.y, ax, te);
			if (sea_waves_on && (s >> 30u) == 2u && (int(s << 12) >> 12) + int((s >> 20u) & 0x3FFu) == pc.sea.x) {
				t_sea_in = te > 0.0 ? min(t_sea_in, tn) : t_sea_in;
				continue;  // a sea column: the sea's waves draw it (section 18)
			}
			if (te > 0.0 && tn < best) {
				best = tn;
				axis = ax;
				t_out = te;
				kind = (s >> 30u) & 3u;
				wtop = (int(s << 12) >> 12) + int((s >> 20u) & 0x3FFu);
			}
		}
		// Its bank: the nearest of its cells with water.
		uint bank = cols[slot + uint(n * n * 3) + uint(l.y * n + l.x)];
		if (bank != 0u) {
			bool sb = sea_waves_on && bank_sea(bank, h.zw);
			int cs = max(C / 4, 1), e = C / cs;
			int btop = bank_top(bank, h.zw), bdep = bank_depth(bank);
			// Its whole column first: most rays miss it.
			vec3 blo = vec3(ivec3(col.x * C, btop - bdep, col.y * C) - pc.cam.xyz);
			int bax;
			float bte;
			float btn = box_hit(o, inv_d, blo, blo + vec3(float(C), float(bdep) - down.z, float(C)), bax, bte);
			for (int j = 0; j < e * e && bte > 0.0 && btn < best; j++) {
				if ((bank & (1u << uint(j))) == 0u) {
					continue;
				}
				vec3 lo = vec3(ivec3(col.x * C + (j % e) * cs, btop - bdep, col.y * C + (j / e) * cs) - pc.cam.xyz);
				int ax;
				float te;
				float tn = box_hit(o, inv_d, lo, lo + vec3(float(cs), float(bdep) - down.z, float(cs)), ax, te);
				if (te > 0.0 && sb) {
					t_sea_in = min(t_sea_in, tn);
				} else if (te > 0.0 && tn < best) {
					best = tn;
					axis = ax;
					t_out = te;
					kind = 1u;
					wtop = btop;
				}
			}
		}
		// Water falling in over the column's edges: a sheet against each, from the landing span's top
		// up the fall's height.
		uint mo = cols[slot + uint(n * n * 2) + uint(l.y * n + l.x)];
		uint land = cols[base + ((mo >> 14u) & 1u)];
		if ((mo & 15u) != 0u && land != 0u) {
			int top = (int(land << 12) >> 12) + int((land >> 20u) & 0x3FFu);
			float th = float(max(C * int(((mo >> 12u) & 3u) + 1u) / 4, 1));
			vec3 lo = vec3(float(col.x * C - pc.cam.x), float(top - pc.cam.y), float(col.y * C - pc.cam.z));
			vec3 hi = lo + vec3(float(C), float((mo >> 4u) & 255u), float(C));
			for (int e = 0; e < 4; e++) {
				if ((mo & (1u << uint(e))) == 0u) {
					continue;
				}
				vec3 a = lo, b = hi;
				if (e == 0) {
					a.x = hi.x - th;
				} else if (e == 1) {
					b.x = lo.x + th;
				} else if (e == 2) {
					a.z = hi.z - th;
				} else {
					b.z = lo.z + th;
				}
				int ax;
				float te;
				float tn = box_hit(o, inv_d, a, b, ax, te);
				if (te > 0.0 && tn < best) {
					best = tn;
					axis = ax;
					t_out = te;
					kind = 4u;  // a falling sheet
					wtop = top + int((mo >> 4u) & 255u);
				}
			}
		}
		if (t_sea_in < 1e29 && t_sea_in <= best) {
			break;
		}
		if (best < 1e29 && best < t_end) {
			hit = true;
			t_hit = max(best, 0.0);
			break;
		}
		t = t_col + 1e-3;
	}
	// Far water (WaterPlan section 13): the summaries of wet tiles the table does not draw, out to
	// 410 m; then distant water (section 19), a span a tile, out to the last ring. Not t_end: that
	// stops at the table's reach.
	// Far away the rings' ground is coarse (a ring's voxels are 2^L of ring 0's): a pond in a small pit
	// is under its coarse rim. Far water shows through ground up to two of that ring's voxels in front.
	float t_ground = t_terrain;
	if (t_terrain < 1e29) {
		int L = 0;
		while (L < max(pc.sea.z, 1) - 1 && t_terrain >= float(416 << L)) {
			L++;
		}
		t_ground = t_terrain + (L >= 3 ? 2.0 * float(1 << L) : 0.0);
	}
	if ((pc.sea.w & 8) != 0) {
		float t_lim = min(hit ? t_hit : min(t_ground, t_sea_in), float((FAR_EDGE / 2 - 1) * 64));
		if (far_walk(0u, uint(FAR_BOX), uint(FAR_POOL), FAR_CELL, FAR_CELLS, FAR_EDGE, o, rd, inv_d, t_lim, t_hit, axis, t_out, kind, wtop)) {
			hit = true;
			t_end = max(t_terrain, t_hit + 20.0);  // seen through to the ground behind it (a metre at least)
		}
	}
	if ((pc.sea.w & 32) != 0) {
		float t_lim = min(hit ? t_hit : min(t_ground, t_sea_in), float((DIST_EDGE / 2 - 1) * DIST_TILES * 64));
		if (far_walk(uint(DIST_BASE), uint(DIST_BOX), uint(DIST_POOL), 64, DIST_TILES, DIST_EDGE, o, rd, inv_d, t_lim, t_hit, axis, t_out, kind, wtop)) {
			hit = true;
			t_end = max(t_terrain, t_hit + 20.0);
		}
	}
	// The generated sea.
	bool sea_under = false;
	float t_surf = 1e30;
	int sea_bed = pc.sea.x;  // the generated sea's top where the ray meets it (shallows foam)
	if ((pc.sea.w & 2) != 0) {
		if ((pc.sea.w & 4) != 0) {
			sea_under = true;
		} else {
			float ts;
			float lim = min(t_terrain, hit ? t_hit : 1e30);
			if (sea_trace(o, rd, lim, sea_amp, vs, pc.sun_dir.w, ts)) {
				vec3 sp = o + rd * ts;
				// Generated sea, a sea column the water simulates, or a beach the waves run up (ground
				// under the crests' height: where the sand is higher the march's depth hides the water).
				bool here = sea_here(sp, sea_bed);
				bool swash = sea_bed < pc.sea.x + int(ceil(sea_amp / vs));
				if (swash && t_terrain < 1e29) {
					// Where the ground seen there was dug away no beach is left: no surf, and only a ledge
					// as high as the sea is washed over, not a hole.
					vec3 gp = o + rd * t_terrain;
					int gh = 0;
					sea_here(gp, gh);
					if (gp.y + float(pc.cam.y) < float(gh) - 2.5) {
						swash = here || gp.y + float(pc.cam.y) > float(pc.sea.x) - 0.5;
						sea_bed = here ? min(sea_bed, int(floor(gp.y)) + pc.cam.y) : pc.sea.x - 100;
					}
				}
				bool sim = sim_sea(sp);
				if (sim && !here && !swash) {
					sea_bed = pc.sea.x - 100;  // dug out of the land: no surf
				}
				if (here || swash || sim) {
					t_surf = ts;
					hit = true;
					t_hit = ts;
					axis = 1;
					kind = 2u;
					wtop = pc.sea.x;
					t_end = t_terrain;
				}
			}
		}
	}
	// Spray thrown up by splashes (bit 4), in front of the water or the ground (not from under water).
	float spray = 0.0;
	float t_spray = 1e30;
	if ((pc.sea.w & 16) != 0 && !sea_under && !(hit && t_hit <= 0.0)) {
		spray = splash_spray(o, rd, hit ? t_hit : t_terrain, pc.sun_dir.w, vs, t_spray);
	}
	// The lamp's light on the ground behind stands for its light on the water before it.
	const vec3 lamp = (pc.flags & FLAG_LAMP) != 0u ? LAMP_TINT * imageLoad(in_lamp, px).a : vec3(0.0);
	// The sky and the sun as they come here: in a cave the water is as dark as the ground behind it.
	const float least = float((pc.flags >> 8u) & 255u) / 255.0;
	const float open = (pc.flags & FLAG_SKY) != 0u ? open_here(px) : 1.0;
	const vec3 sun_c = pc.sun_color.rgb * open, sky_c = pc.sky_color.rgb * mix(least, 1.0, open);
	const float grey = mix(least, 1.0, open);  // of what is added evenly
	vec3 spray_white = 0.9 * (sun_c * max(normalize(pc.sun_dir.xyz).y, 0.0) * 0.8 + sky_c * 0.9 + vec3(0.04) * grey + lamp);
	if (!hit && !sea_under) {
		if (spray > 0.004) {
			imageStore(out_color, px, vec4(mix(imageLoad(out_color, px).rgb, spray_white, spray), 1.0));
		}
		return;
	}
	if (sea_under) {
		hit = true;
		t_hit = 0.0;
		kind = 2u;
		wtop = pc.sea.x;
		t_end = t_terrain;  // up to the surface: below
	}

	bool under = t_hit <= 0.0;  // the camera is in the water
	vec3 face = vec3(0.0);
	face[axis] = rd[axis] > 0.0 ? -1.0 : 1.0;
	vec3 p = o + rd * t_hit;               // camera-relative level-0 voxels
	vec3 rel = (p - pc.cam_frac.xyz) * vs; // metres from the camera
	vec3 wpos = (vec3(pc.cam.xyz) + p) * vs;
	float time = pc.sun_dir.w;

	// The motion words around the hit, blended between column centres (simulated water only): foam
	// 0..1 and the surface velocity (m/s).
	float foam = 0.0;
	vec2 vel = vec2(0.0);
	float fall_h = 0.0;
	if ((pc.sea.w & 1) != 0 && (kind != 2u || t_hit != t_surf)) {
		vec2 u = (vec2(pc.cam.xz) + p.xz) / float(C) - 0.5;
		ivec2 c0 = ivec2(floor(u));
		vec2 f = u - vec2(c0);
		float wsum = 0.0;
		for (int j = 0; j < 4; j++) {
			ivec2 cc = c0 + ivec2(j & 1, j >> 1);
			uint b, m;
			if (!column_at(cc, C, b, m)) {
				continue;
			}
			float w = ((j & 1) != 0 ? f.x : 1.0 - f.x) * ((j >> 1) != 0 ? f.y : 1.0 - f.y) + 1e-4;
			wsum += w;
			foam += w * float((m >> 16u) & 15u) / 15.0;
			vel += w * vec2(float(int(m << 6u) >> 26), float(int(m) >> 26)) * 0.25;
		}
		if (wsum > 0.0) {
			foam /= wsum;
			vel /= wsum;
		}
		uint b, m;
		column_at(q + ivec2(floor((p.xz - face.xz * 0.01 + r) / float(C))), C, b, m);  // inside the box hit
		fall_h = float((m >> 4u) & 255u) * vs;
	}
	float speed = length(vel);
	// Ripples and foam drift with the water: two phases half a period apart, each restarting while the
	// other carries the look, so the pattern never stretches.
	const float PERIOD = 1.2;
	float ph0 = fract(time / PERIOD);
	float ph1 = fract(time / PERIOD + 0.5);
	float w0 = 1.0 - abs(2.0 * ph0 - 1.0);
	vec2 off0 = vel * ph0 * PERIOD;
	vec2 off1 = vel * ph1 * PERIOD + vec2(0.37, 0.71);

	// Animated normals on top faces; a falling sheet is streaked; other sides stay flat.
	vec3 N = face;
	float sheet_air = 0.0;
	if (face.y > 0.5) {
		// Ripples fade with distance (a pixel far away covers many of them: they would shimmer).
		float fade = 1.0 / (1.0 + length(rel) / 40.0);
		float rough = 1.0 + min(speed, 4.0) * 0.35;
		vec2 sl = mix(ripple(wpos.xz - off1, time), ripple(wpos.xz - off0, time), w0) * rough * fade;
		if (kind == 2u && t_hit == t_surf && sea_amp > 0.0) {
			// The swell's slope, and foam on its crests where the sea is shallow (waves breaking).
			vec2 g;
			float dist_m = length(rel);
			float hw = sea_wave(wpos.xz, time, sea_amp, dist_m / 60.0, g);
			sl -= g;
			// The water's depth over the generated ground here (on the beach: the wave over the sand).
			float depth_m = float(pc.sea.x - sea_bed) * vs + hw;
			if (depth_m < 3.0 && sea_bed < (1 << 28)) {
				float shallow = 1.0 - smoothstep(0.3, 3.0, depth_m);
				float crest = smoothstep(0.25, 0.85, hw / sea_amp);
				float film = 1.0 - smoothstep(0.0, 0.25, depth_m);  // the run-up's thin edge: white
				foam = max(foam, max(shallow * (crest * 0.95 + 0.12), film * 0.85));
			}
		}
		if ((pc.sea.w & 16) != 0) {
			splash_rings(p, time, vs, sl, foam);
		}
		N = normalize(vec3(sl.x, 1.0, sl.y));
	}
	if (kind == 4u && face.y < 0.5) {
		// Streaks running down the sheet: across it the edge's horizontal coordinate, down it the
		// height drifting at the speed of a fall.
		float across = face.x != 0.0 ? wpos.z : wpos.x;
		float down = wpos.y + time * 3.5;
		float st = 0.6 * vnoise(vec2(across * 14.0, down * 1.2)) + 0.4 * vnoise(vec2(across * 31.0, down * 2.7 + 5.0));
		vec3 tang = face.x != 0.0 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
		N = normalize(face + tang * (st - 0.5) * 0.8);
		// Clear water with white streaks of air, whiter the further it has fallen.
		sheet_air = clamp(smoothstep(0.45, 0.8, st) * 0.85 + fall_h * 0.04 - 0.05, 0.0, 0.9);
	}

	vec3 behind = imageLoad(out_color, px).rgb;
	vec3 sun = normalize(pc.sun_dir.xyz);
	float sun_up = max(sun.y, 0.0);
	float top_y = float(wtop - pc.cam.y);  // the water's surface, camera-relative voxels
	// Under water (WaterPlan section 14): the ray leaves the water at its surface going up; there the
	// surface is seen from below.
	float t_water = kind == 4u ? min(t_out, t_end) : t_end;
	bool exits_top = false;
	if (under && kind != 4u && rd.y > 1e-4) {
		float t_top = (top_y - o.y) / rd.y;
		if (t_top < t_water) {
			t_water = max(t_top, 0.0);
			exits_top = true;
		}
	}
	float thick = max(t_water - t_hit, 0.0) * vs;  // metres of water along the ray
	vec3 absorb = exp(-thick * vec3(0.95, 0.32, 0.22));
	// The water's own light: what it scatters of the sun and the sky, dimmer the deeper the camera is.
	float cam_depth = under ? max((top_y - o.y) * vs, 0.0) : 0.0;
	vec3 light = sun_c * sun_up * 0.55 + sky_c * 0.75 + lamp;
	vec3 deep = vec3(0.022, 0.11, 0.13) * light * exp(-cam_depth * vec3(0.30, 0.07, 0.05)) + vec3(0.002, 0.006, 0.008) * grey;
	if (exits_top) {
		// The surface from below: the sky inside Snell's window (48.6 degrees from straight up), its
		// edge rippling; outside it the water's light reflected back.
		vec3 wp = (vec3(pc.cam.xyz) + o + rd * t_water) * vs;
		float wob = 0.03 * sin(wp.x * 3.1 + time * 1.7) + 0.03 * sin(wp.z * 2.7 - time * 1.3);
		float window = smoothstep(0.64, 0.70, rd.y + wob);
		vec3 sky_in = mix(sky_c * 1.3 + vec3(0.1) * grey, sun_c, pow(max(dot(rd, sun), 0.0), 60.0) * 0.6);
		behind = mix(deep * 0.8, sky_in, window);
	} else if (t_terrain < 1e29 && t_terrain <= t_water + 1.0 && kind != 4u) {
		// Caustics: the sun's light focused by the ripples onto the ground under water, fading with depth.
		vec3 gp = o + rd * t_terrain;
		float d_m = (top_y - gp.y) * vs;
		if (d_m > 0.0 && sun_up > 0.0) {
			vec2 cw = (vec2(pc.cam.xz) + gp.xz) * vs;
			float c1 = 1.0 - abs(vnoise(cw * 2.6 + vec2(time * 0.35, time * 0.21)) * 2.0 - 1.0);
			float c2 = 1.0 - abs(vnoise(cw * 3.4 - vec2(time * 0.27, -time * 0.31) + 7.0) * 2.0 - 1.0);
			float caustic = pow(c1 * c2, 6.0) * 2.5;
			float fade = exp(-d_m * 0.35) * (1.0 - exp(-d_m * 4.0)) / (1.0 + t_terrain * vs / 30.0);
			behind += behind * caustic * sun_up * open * fade;
		}
	}
	vec3 refr = behind * absorb + deep * (1.0 - absorb);
	vec3 color;
	if (under) {
		color = refr;
	} else {
		float cosv = max(dot(N, -rd), 0.0);
		float fres = 0.02 + 0.98 * pow(1.0 - cosv, 5.0);
		vec3 refl = reflect(rd, N);
		vec3 sky = mix(sky_c * 1.25 + vec3(0.12) * grey, sky_c * 1.6, clamp(refl.y, 0.0, 1.0));
		float glint = pow(max(dot(refl, sun), 0.0), 400.0) * (face.y > 0.5 ? 5.0 : 1.0);
		color = mix(refr, sky, fres) + sun_c * glint;
		// Foam and air: white, lit by the sun and the sky like a rough surface.
		vec3 white = 0.85 * (sun_c * max(dot(N, sun), 0.0) * 0.8 + sky_c * 0.9 + vec3(0.04) * grey + lamp);
		float froth = 0.0;
		if (face.y > 0.5 && foam > 0.01) {
			float fp = mix(foam_pattern(wpos.xz - off1), foam_pattern(wpos.xz - off0), w0);
			froth = clamp((fp - (1.0 - foam)) * 3.0, 0.0, 1.0) * min(foam * 4.0, 1.0);
		}
		color = mix(color, white, max(froth * 0.9, sheet_air * 0.85));
		// Fog as the march does (voxel_rings_march.glsl): the water surface at its own distance.
		if ((scene.data.flags & 16u) != 0u) {
			vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
			float dist = length(rel);
			float fog = 1.0 - exp(min(0.0, -dist * scene.data.fog_density));
			if (abs(scene.data.fog_height_density) >= 0.0001) {
				float y = cam_now.y + rel.y;
				fog = max(fog, 1.0 - exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
			}
			vec3 fog_color = scene.data.fog_light_color;
			if (scene.data.fog_sun_scatter > 0.001) {
				fog_color += pc.sun_color.rgb * pow(max(dot(rd, sun), 0.0), 8.0) * scene.data.fog_sun_scatter;
			}
			const float air = (pc.flags & FLAG_SKY) != 0u ? air_light(open, float((pc.flags >> 16u) & 255u) / 255.0, least) : 1.0;
			color = mix(color, fog_color * air, fog);
		}
	}
	color = mix(color, spray_white, spray);
	int debug_view = int(pc.sky_color.w);
	if (debug_view == DEBUG_NORMALS) {
		color = N * 0.5 + 0.5;
	} else if (debug_view == DEBUG_DEPTH) {
		color = mix(behind, vec3(0.0, 0.3, 1.0), 0.5);
	}
	imageStore(out_color, px, vec4(color, 1.0));
	// Under water where the march saw sky (depth 0, which the composite drops for Godot's sky): the
	// point where the ray leaves the water gets the depth, so the water's colour stays (section 14).
	bool under_sky = under && dz <= 1e-6;
	if (under_sky) {
		rel = ((o + rd * max(t_water, 1.0)) - pc.cam_frac.xyz) * vs;
		N = exits_top ? vec3(0.0, -1.0, 0.0) : -rd;
	}
	if (!under || under_sky) {
		vec4 clip = proj * vec4(rot * rel, 1.0);
		vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
		vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
		vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam_now - cam_prev), 1.0);
		vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
		vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
		imageStore(out_depth, px, vec4(clip.z / clip.w));
		imageStore(out_normal, px, vec4(N * 0.5 + 0.5, 1.0));
		imageStore(out_velocity, px, vec4(prev_uv - cur_uv, 0.0, 0.0));
	}
}
