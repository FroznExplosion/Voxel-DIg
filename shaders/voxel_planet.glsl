#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require
#define TG_PLANET
#define TG_CAVE_MAX_LEVEL 0

// The planet pass (Docs/PlanetPlan.md section 4): after the voxel march, every pixel the voxels did
// not draw is traced against the planet's height map (six faces of heights, VoxelPlanet), and the sea
// (a sphere at the sea's radius) is drawn over whatever is behind it, voxels included. Then the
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

layout(push_constant, std430) uniform Params {
	vec4 sun_dir;       // towards the sun; w: time (s)
	vec4 sun_color;     // w: flags (bit 0: the voxel march drew first: keep its pixels)
	vec4 sky_color;     // ambient from above; w: map size S
	vec4 ground_color;  // ambient from below; w: the highest ground's radius (m)
	ivec2 size;
	uint seed;
	uint debug;
} pc;

// The atmosphere (as planet_sky.gdshader): density exp(-h / H) over the sea's radius, to ATM_TOP.
#define ATM_TOP 600.0
#define ATM_H 140.0
const vec3 ATM_BETA = vec3(1.1e-4, 2.6e-4, 6.2e-4);  // per metre at the sea (Rayleigh-like ratios)
#define ATM_SUN 35.0  // the sun's strength in the scattering

uint map_raw(int f, int i, int j) {
	int S = int(pc.sky_color.w);
	uint k = uint(f * S * S + j * S + i);
	return (map[k >> 1u] >> (16u * (k & 1u))) & 0xFFFFu;
}

int map_h(int f, int i, int j) {
	return bitfieldExtract(int(map_raw(f, i, j)), 0, 15);
}

// Is there sea at unit direction d: is the generated ground there under the sea's level (Docs/
// PlanetPlan.md section 16; terrain_gen.h)? What was dug, and a cave, under the level inland is dry. From
// the map's land bits; at a shore, where they differ or are nearly level with the sea, the exact height.
bool sea_at(vec3 d) {
	int S = int(pc.sky_color.w);
	int f = pl_face_of(d);
	ivec2 i0 = ivec2(floor(clamp((pl_ts(f, d) * 0.5 + 0.5) * float(S) - 0.5, vec2(0.0), vec2(float(S) - 1.001))));
	uint land = 0u;
	bool near = false;
	for (int k = 0; k < 4; k++) {
		uint r = map_raw(f, i0.x + (k & 1), i0.y + (k >> 1));
		land += r >> 15u;
		near = near || abs(bitfieldExtract(int(r), 0, 15) - PL_SEA_Y) < 30;
	}
	if (!near && (land == 0u || land == 4u)) {
		return land == 0u;
	}
	return tg_planet_height(pc.seed, ivec3(floor(d * 160000.0 + 0.5)), 0) < PL_SEA_Y;  // planet.h PLANET_NOISE_RADIUS
}

// The ground's y (level-0 voxels) under unit direction d, bilinear within its face.
float height_y(vec3 d) {
	int S = int(pc.sky_color.w);
	int f = pl_face_of(d);
	vec2 ts = pl_ts(f, d);
	vec2 uv = clamp((ts * 0.5 + 0.5) * float(S) - 0.5, vec2(0.0), vec2(float(S) - 1.001));
	ivec2 i0 = ivec2(floor(uv));
	vec2 w = uv - vec2(i0);
	float h00 = float(map_h(f, i0.x, i0.y));
	float h10 = float(map_h(f, i0.x + 1, i0.y));
	float h01 = float(map_h(f, i0.x, i0.y + 1));
	float h11 = float(map_h(f, i0.x + 1, i0.y + 1));
	return mix(mix(h00, h10, w.x), mix(h01, h11, w.x), w.y);
}

float ground_radius(vec3 d) {
	return pl_radius_at(height_y(d));
}

// The ray o + t d against a sphere of radius r: (near, far), or (-1, -1) when it misses.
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

vec3 ground_normal(vec3 d) {
	vec3 t1 = normalize(cross(d, abs(d.y) < 0.9 ? vec3(0, 1, 0) : vec3(1, 0, 0)));
	vec3 t2 = cross(d, t1);
	float eps = 2.0 / pc.sky_color.w;  // about a texel's angle
	vec3 p0 = d * ground_radius(d);
	vec3 d1 = normalize(d + t1 * eps);
	vec3 d2 = normalize(d + t2 * eps);
	vec3 p1 = d1 * ground_radius(d1);
	vec3 p2 = d2 * ground_radius(d2);
	vec3 n = normalize(cross(p1 - p0, p2 - p0));
	return dot(n, d) < 0.0 ? -n : n;
}

// Light reaching a point at radius r from the sun: the atmosphere's optical depth towards it (a
// Chapman-like fit) and the planet's shadow.
vec3 sun_transmit(vec3 p) {
	vec3 up = normalize(p);
	float mu = dot(up, normalize(pc.sun_dir.xyz));
	float h = max(length(p) - PL_RADIUS_M, 0.0);
	float depth = exp(-h / ATM_H) * ATM_H / max(mu + 0.15, 0.02);
	float shadow = smoothstep(-0.12, 0.02, mu);
	return exp(-ATM_BETA * depth) * shadow;
}

// The haze between o and o + d t: (in-scattered light, transmittance).
void atmosphere(vec3 o, vec3 d, float t_end, out vec3 inscatter, out vec3 transmit) {
	inscatter = vec3(0.0);
	transmit = vec3(1.0);
	vec2 a = sphere(o, d, PL_RADIUS_M + ATM_TOP);
	if (a.y <= 0.0) {
		return;
	}
	float t0 = max(a.x, 0.0);
	float t1 = min(a.y, t_end);
	if (t1 <= t0) {
		return;
	}
	const int N = 10;
	float dt = (t1 - t0) / float(N);
	float mu = dot(d, normalize(pc.sun_dir.xyz));
	float phase = 0.0596831 * (1.0 + mu * mu);  // Rayleigh, 3 / (16 pi)
	for (int i = 0; i < N; i++) {
		vec3 p = o + d * (t0 + (float(i) + 0.5) * dt);
		float h = max(length(p) - PL_RADIUS_M, 0.0);
		vec3 ext = ATM_BETA * exp(-h / ATM_H) * dt;
		inscatter += transmit * sun_transmit(p) * ext * phase * ATM_SUN;
		transmit *= exp(-ext);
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
	// The sea: a sphere at the sea's radius, seen from above it.
	float t_sea = -1.0;
	if (length(o) > PL_RADIUS_M) {
		vec2 s = sphere(o, rd, PL_RADIUS_M);
		if (s.x > 0.0 && s.x < t_solid && sea_at(normalize(o + rd * s.x))) {
			t_sea = s.x;
		}
	}
	if (t_sea < 0.0 && t_ground < 0.0) {
		if (vdepth <= 0.0) {
			imageStore(out_depth, px, vec4(0.0));  // sky: Godot's sky pass draws it
			imageStore(out_velocity, px, vec4(0.0));
		} else {
			// Voxels with nothing in front: haze only.
			vec3 ins, tr;
			atmosphere(o, rd, t_vox, ins, tr);
			vec4 c = imageLoad(out_color, px);
			imageStore(out_color, px, vec4(c.rgb * tr + ins, c.a));
		}
		return;
	}

	vec3 sun = normalize(pc.sun_dir.xyz);
	vec3 color;
	vec3 n;
	float t_hit;
	if (t_sea >= 0.0) {
		t_hit = t_sea;
		vec3 p = o + rd * t_sea;
		vec3 up = normalize(p);
		n = up;
		// What lies under the water along the ray: voxels, or the map's ground.
		vec3 below;
		float under;
		if (vdepth > 0.0) {
			below = imageLoad(out_color, px).rgb;
			under = t_vox - t_sea;
		} else {
			float tb = t_ground;
			under = tb > 0.0 ? tb - t_sea : 60.0;
			below = srgb(vec3(190, 172, 128)) * 0.4;
		}
		float clarity = exp(-under * 0.25);
		vec3 deep = vec3(0.012, 0.05, 0.09);
		vec3 water = mix(deep, below * vec3(0.45, 0.75, 0.8), clarity);
		vec3 lit = sun_transmit(p) * pc.sun_color.rgb;
		float fres = 0.02 + 0.98 * pow(1.0 - max(dot(-rd, n), 0.0), 5.0);
		// The sky it reflects: the atmosphere along the reflected ray (as the sky shader draws it).
		vec3 sky, sky_tr;
		atmosphere(p + n * 0.5, reflect(rd, n), 1e30, sky, sky_tr);
		float glint = pow(max(dot(reflect(rd, n), sun), 0.0), 400.0) * 6.0;
		color = mix(water * (0.35 + 0.65 * max(dot(n, sun), 0.0)), sky, fres) + lit * glint;
	} else {
		t_hit = t_ground;
		vec3 p = o + rd * t_ground;
		vec3 d = normalize(p);
		float y = (length(p) - PL_R0_M) / PL_VOXEL_M;
		n = ground_normal(d);
		vec3 albedo = ground_albedo(p, y, n, d);
		float ndl = max(dot(n, sun), 0.0);
		vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, d) * 0.5 + 0.5) * smoothstep(-0.25, 0.1, dot(d, sun));
		color = albedo * (sun_transmit(p) * pc.sun_color.rgb * ndl + ambient);
	}
	vec3 ins, tr;
	atmosphere(o, rd, t_hit, ins, tr);
	color = color * tr + ins;

	vec3 rel = o + rd * t_hit - cam;
	vec4 clip = proj * vec4(rot * rel, 1.0);
	float depth = clip.z / clip.w;
	vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
	mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
	vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam - cam_prev), 1.0);
	vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
	vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;

	imageStore(out_color, px, vec4(color, 1.0));
	imageStore(out_depth, px, vec4(depth));
	imageStore(out_normal, px, vec4(n * 0.5 + 0.5, 1.0));
	imageStore(out_velocity, px, vec4(prev_uv - cur_uv, 0.0, 0.0));
}
