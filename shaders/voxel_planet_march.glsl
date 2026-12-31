#[compute]
#version 450

// The march over the LOD rings on the planet (Docs/PlanetPlan.md section 5): voxel_rings_march.glsl
// with curved cells. The rings are the grid of one chart (pc.chart; core/planet.h, section 12): a
// cell is a box in grid coordinates (a, y, b), but in the world its sides are planes through the
// planet's centre (a or b constant) and spheres (y constant). The ray is straight in the world (metres,
// planet-centred); a box is left at the nearest of its four plane and two sphere crossings, each worked
// out from the camera's own grid position (differences of grid coordinates, so the float error stays
// a small fraction of a voxel at 2 km from the centre). The next cell is the exit point's grid cell.
// Misses write depth -t (where the ray left the rings): the planet pass traces the far land from there.

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "planet.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict writeonly image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict buffer Stats { uint stats[]; };
// The sun's part, apart from out_color, while FLAG_SUN_SPLIT is set (voxel_shadow.glsl adds it).
layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D out_sun;

// The planet's height map (planet_map.glslinc): far ground is lit by it.
layout(set = 0, binding = 8, std430) restrict readonly buffer Map { uint map[]; };

#ifdef GLASS
// What glass before the pixel leaves of the light behind it (rgb), metres to the glass (a; 0: none), and its face (voxel_air.glsl).
layout(rgba16f, set = 0, binding = 9) uniform restrict writeonly image2D out_glass;
layout(rgba8, set = 0, binding = 10) uniform restrict writeonly image2D out_glass_normal;
#endif

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

// Ring render windows (gpu_layout.h buffer 7): [lo, hi) in absolute sector coordinates of the ring.
struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

layout(push_constant, std430) uniform Params {
	ivec4 cam;           // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;       // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 sun_dir;        // towards the sun; w = step cap
	vec4 sun_color;      // w = 1 to gather stats
	vec4 sky_color;      // ambient from above; w = debug view
	vec4 ground_color;   // ambient from below; w = ring boundary jitter (sectors, R17)
	ivec2 size;
	uint frame;
	uint flags;          // bit 0: ring edge dither (R17); bit 1: FLAG_SUN_SPLIT; bits 8-23: MAP_S (0: no smooth shading)
	vec4 chart;          // the rings' chart: a rotation quaternion (core/planet.h)
} pc;

#define MAP_S int((pc.flags >> 8u) & 0xFFFFu)
#include "planet_map.glslinc"
// Voxels are lit face by face up to SMOOTH_FROM metres away, as the smooth ground they are the steps of from SMOOTH_TO on.
#define SMOOTH_FROM 30.0
#define SMOOTH_TO 140.0
#define SMOOTH_CODE 64u  // in out_normal's alpha: the sun's ray starts over the voxel's top (light_ray.glslinc)

#define FLAG_SUN_SPLIT 2u  // the direct sun goes to out_sun, not into out_color

#define DEBUG_SHADED 0
#define DEBUG_STEPS 1
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3
#define DEBUG_ALBEDO 4
#define DEBUG_MOTION 5
#define DEBUG_RINGS 6

#define SLOTS_PER_RING 4096u
// Room over the rings' highest voxel for the planet pass's map (bilinear over 3.5 m texels can stand a
// little over the voxels it was made from).
#define TOP_MARGIN_M 8.0
#define HEIGHTS_PER_RING 4369u  // heights_layout(16, 16).total: 64^2 + 16^2 + 4^2 + 1

shared uint s_steps;
shared uint s_max;
shared uint s_hits;
shared uint s_motion;

uvec2 morton_decode(uint i) {
	uint x = (i & 1u) | ((i >> 1u) & 2u) | ((i >> 2u) & 4u);
	uint y = ((i >> 1u) & 1u) | ((i >> 2u) & 2u) | ((i >> 3u) & 4u);
	return uvec2(x, y);
}

uint hash3(ivec3 p) {
	uint h = uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ uint(p.z) * 83492791u;
	h ^= h >> 13u;
	h *= 0x5bd1e995u;
	h ^= h >> 15u;
	return h;
}

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), greaterThan(c, vec3(0.04045)));
}

float material_variation(uint mat) {
	if (mat == 1u) return 0.08;  // grass
	if (mat == 2u) return 0.06;  // dirt
	if (mat == 3u) return 0.05;  // rock
	if (mat == 8u) return 0.02;  // snow
	if (mat >= 9u && mat <= 12u) return 0.22;  // ore: it glitters
	if (mat == 255u) return 0.0;
	return 0.04;
}

vec3 heat(float t) {
	t = clamp(t, 0.0, 1.0);
	if (t >= 1.0) return vec3(1.0);
	const vec3 c[6] = vec3[6](vec3(0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 1.0), vec3(0.0, 1.0, 0.0), vec3(1.0, 1.0, 0.0), vec3(1.0, 0.0, 0.0));
	float x = t * 5.0;
	int i = min(int(x), 4);
	return mix(c[i], c[i + 1], x - float(i));
}

#include "planet_walk.glslinc"

void main() {
	uint lid = gl_LocalInvocationIndex;
	if (lid == 0u) {
		s_steps = 0u;
		s_max = 0u;
		s_hits = 0u;
		s_motion = 0u;
	}
	barrier();

	uint tiles_x = (uint(pc.size.x) + 7u) / 8u;
	uvec2 tile = uvec2(gl_WorkGroupID.x % tiles_x, gl_WorkGroupID.x / tiles_x);
	ivec2 px = ivec2(tile * 8u + morton_decode(lid));
	bool inside = px.x < pc.size.x && px.y < pc.size.y;
	uint step_cap = uint(pc.sun_dir.w);
	int debug_view = int(pc.sky_color.w);
	bool gather = pc.sun_color.w > 0.5;
	uint steps = 0u;
	bool hit = false;
	uint motion16 = 0u;

	if (inside) {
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
		pl_chart(pc.chart, g_N, g_U, g_V);
		vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
		PRay ray = pray_make(cam_now, rd);
		float t_near = length(vn);

		// R17 (setting ring_edge, flags bit 0): each pixel switches rings a little early or late (0 or
		// 1 sector), resolved by TAA. Off: a hard edge.
		int jitter = (pc.flags & 1u) != 0u ? int((hash3(ivec3(px, int(pc.frame & 7u))) & 1u)) : 0;
		// The sphere over the highest ground any ring holds (each ring's whole-ring column maximum,
		// edits included), with room for the far map's coarser ground: no voxel is outside it, and the
		// planet pass's map is under it wherever the rings are. A ray that misses it never marches; one
		// that leaves it stops there.
		int ytop = -0x3FFFFFFF;
		for (int L = 0; L < pc.cam.w; L++) {
			ytop = max(ytop, column_height(L, 3, ivec2(0)) << L);
		}
		float dy_top = (cam_g(1) - float(ytop)) * PL_VOXEL_M - TOP_MARGIN_M;  // |o| - R_top
		float c_top = dy_top * (2.0 * ray.r_cam - dy_top);                     // |o|^2 - R_top^2
		float disc_top = ray.od * ray.od - c_top;
		float t_start = t_near, t_end = 1e30;
		bool skip = false;
		if (disc_top < 0.0) {
			skip = c_top > 0.0;  // outside and missing it (inside: cannot happen but for rounding)
		} else {
			float q = -(ray.od + (ray.od >= 0.0 ? 1.0 : -1.0) * sqrt(disc_top));
			float r1 = q, r2 = abs(q) > 1e-20 ? c_top / q : 1e30;
			float t0 = min(r1, r2), t1 = max(r1, r2);
			if (t1 <= t_near) {
				skip = true;  // behind the camera, or left before the near plane
			} else {
				t_start = max(t_near, t0);
				t_end = t1;
			}
		}
		Hit h;
		bool started_out = true;
		if (skip) {
			h.hit = false;
			h.steps = 0u;
			h.t = t_near;
		} else {
			h = march(ray, t_start, t_end, step_cap, jitter, started_out);
		}
		if (!h.hit && started_out) {
			// Never inside a ring past t_start: the part before it is over every ring's ground, so the
			// planet pass can trace the whole ray (the ground beyond the rings may be on it).
			h.t = t_near;
		}
		steps = h.steps;
		hit = h.hit;
#ifdef GLASS
		if (!skip && g_glass_t >= 0.0) {
			Hit g = h;
			g.cell = g_glass_cell;
			g.level = g_glass_level;
			g.axis = g_glass_axis;
			g.side = g_glass_side;
			imageStore(out_glass, px, vec4(glass_left(), max(g_glass_t, 0.01)));
			imageStore(out_glass_normal, px, vec4((g_glass_t <= t_start ? -rd : hit_normal(g, cam_now + rd * g_glass_t)) * 0.5 + 0.5, 1.0));
		} else {
			imageStore(out_glass, px, vec4(1.0, 1.0, 1.0, 0.0));
		}
#endif

		vec4 color = vec4(0.0);
		bool split = (pc.flags & FLAG_SUN_SPLIT) != 0u;
		vec3 sun_part = vec3(0.0);
		float depth = 0.0;
		vec4 normal_out = vec4(0.0);
		vec2 motion = vec2(0.0);
		if (h.hit) {
			vec3 rel = rd * h.t;  // metres from the camera
			vec3 n = hit_normal(h, cam_now + rel);
			vec3 up = normalize(cam_now + rel);
			vec4 clip = proj * vec4(rot * rel, 1.0);
			depth = clip.z / clip.w;
			vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
			mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
			vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam_now - cam_prev), 1.0);
			vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
			vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
			motion = prev_uv - cur_uv;
			motion16 = uint(min(length(motion * vec2(pc.size)) * 16.0, 65535.0));

			uint mat = value_material(h.value);
			vec3 albedo = srgb_to_linear(value_rgb(h.value));
			float var = (float(hash3(h.cell * 3 + h.level) & 0xFFFFu) / 65535.0 * 2.0 - 1.0) * material_variation(mat);
			albedo = clamp(albedo * (1.0 + var), 0.0, 1.0);
			// Far away a voxel is a pixel or two, and its faces' light a grain of dark and bright lines: the slope's own
			// light instead. Only where this is the map's ground (not in a cave, under an overhang, on a wall dug).
			vec3 ns = n;
			float smoothed = MAP_S > 0 ? smoothstep(SMOOTH_FROM, SMOOTH_TO, h.t) : 0.0;
			if (smoothed > 0.0) {
				float off = abs(length(cam_now + rel) - ground_radius(up));
				float near = 1.5 + PL_VOXEL_M * 1.5 * float(1 << h.level);
				smoothed *= 1.0 - smoothstep(near, 2.0 * near, off);
				if (smoothed > 0.0) {
					ns = normalize(mix(n, ground_normal(up), smoothed));
				}
			}
			float ndl = max(dot(ns, normalize(pc.sun_dir.xyz)), 0.0);
			vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(ns, up) * 0.5 + 0.5);
			// Night: the sun under the horizon here (the planet's shadow), the sky's light with it.
			float day = smoothstep(-0.12, 0.05, dot(up, normalize(pc.sun_dir.xyz)));
			ndl *= day;
			ambient *= 0.15 + 0.85 * day;
			vec3 sun = pc.sun_color.rgb * ndl;
			if (split) {
				sun_part = albedo * sun;
				sun = vec3(0.0);
			}
			color = vec4(albedo * (sun + ambient), 1.0);
			// a: the ring level, the face's grid axis and its side (the sun pass starts there).
			normal_out = vec4(n * 0.5 + 0.5, float(h.level | (h.axis << 3) | (h.side > 0 ? 32 : 0) | (smoothed > 0.4 ? int(SMOOTH_CODE) : 0)) / 255.0);
			// Haze: the planet pass (voxel_planet.glsl), along the ray through the atmosphere.
			if (debug_view == DEBUG_NORMALS) {
				color = vec4(n * 0.5 + 0.5, 1.0);
			} else if (debug_view == DEBUG_DEPTH) {
				float lin = length(rel);
				color = vec4(vec3(fract(lin / 50.0) * 0.5 + 0.5 * exp(-lin / 500.0)), 1.0);
			} else if (debug_view == DEBUG_ALBEDO) {
				color = vec4(albedo, 1.0);
			} else if (debug_view == DEBUG_MOTION) {
				color = vec4(clamp(abs(motion * vec2(pc.size)) / 8.0, 0.0, 1.0), 0.0, 1.0);
			} else if (debug_view == DEBUG_RINGS) {
				color = vec4(heat(float(h.level) / float(max(pc.cam.w - 1, 1))) * (0.5 + 0.5 * ndl), 1.0);
			}
		}
		if (!h.hit) {
			depth = -max(h.t, 1e-3);  // a miss: where the ray left the rings, for the planet pass
		}
		if (debug_view == DEBUG_STEPS) {
			color = vec4(heat(float(steps) / float(max(step_cap, 1u))), 1.0);
			if (!h.hit) {
				depth = 1e-7;
			}
		}
		imageStore(out_color, px, color);
		if (split) {
			imageStore(out_sun, px, vec4(sun_part, 0.0));
		}
		imageStore(out_depth, px, vec4(depth));
		imageStore(out_normal, px, normal_out);
		imageStore(out_velocity, px, vec4(motion, 0.0, 0.0));
	}

	if (gather) {
		if (inside) {
			atomicAdd(s_steps, steps);
			atomicMax(s_max, steps);
			atomicAdd(s_hits, hit ? 1u : 0u);
			atomicAdd(s_motion, motion16);
		}
		barrier();
		if (lid == 0u) {
			atomicAdd(stats[0], s_steps);
			atomicMax(stats[1], s_max);
			atomicAdd(stats[2], uint(min(pc.size.x - int(tile.x * 8u), 8) * min(pc.size.y - int(tile.y * 8u), 8)));
			atomicAdd(stats[3], s_hits);
			atomicAdd(stats[4], s_motion);
			atomicAdd(stats[5], s_max);
			atomicAdd(stats[6], 1u);
		}
	}
}
