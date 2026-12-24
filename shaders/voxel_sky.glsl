#[compute]
#version 450

// The sky pass (Docs/Handoff-Lighting.md step 3): how much of the open sky each voxel face sees. It runs before the
// ambient pass (voxel_ambient.glsl), which darkens the ambient light by it.
//
// Two dispatches, at half the width and height:
// - TRACE: a ray from one pixel of each 2 x 2 (another of them each time; every other frame, by tiles, once a face
//   has a few) into the half dome over its face, denser
//   towards its middle as the light falls on it, through the rings and the loose pieces as far as they go
//   (light_ray.glslinc). It meets something or it does not. That is averaged over the frames, here and not by FSR2,
//   which cannot smooth a picture that is all noise: each texel looks up what was found for its own face
//   (surface_id: the very plane) where that was last frame, if it was there (was_there.glslinc).
// - SOFT: what the texels around on the same face found, together.
// Near what was just dug or built the average starts nearly afresh (pc.changed). Where light changes otherwise (a piece
// falls), a second, quick average runs away from the long one, and the long one starts again.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#ifdef PLANET
#include "planet.glslinc"
#endif

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(r32f, set = 0, binding = 1) uniform restrict readonly image2D in_depth;
layout(rgba8, set = 0, binding = 2) uniform restrict readonly image2D in_normal;
layout(rg16f, set = 0, binding = 3) uniform restrict readonly image2D in_velocity;
// (32 bits: 16-bit floats, rounded down at every step of a 48-ray average, sank by 0.02 in some hundred frames.)
// The averages: the long one, the quick one, the rays in the long one, the face (surface_id).
layout(rgba32f, set = 0, binding = 4) uniform restrict image2D sky_now;
layout(rgba32f, set = 0, binding = 7) uniform restrict readonly image2D sky_before;
layout(rg16f, set = 0, binding = 8) uniform restrict writeonly image2D sky_soft;  // open sky, the face

layout(r32f, set = 0, binding = 9) uniform restrict readonly image2D in_prev_depth;

struct Object {  // as voxel_objects.glsl
	vec4 rot[3];
	vec4 prev_rot[3];
	uvec4 dims;
	uvec4 offs;
	vec4 inv[3];
	vec4 up;
};
layout(set = 0, binding = 5, std430) restrict readonly buffer Objects { Object objects[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Pool { uint pool[]; };

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// VoxelRenderer::run_sky, SkyPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;      // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;  // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 chart;     // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;     // of the whole picture
	uint frame;
	uint objects;   // loose pieces in objects[]
	uint before;    // 1: sky_before is last frame's
	uint soft;      // 0: TRACE, 1: SOFT
	uint rays;      // the most rays in the long average
	uint pad;
	vec4 changed;   // the middle of what was dug or built just now, level-0 voxels from cam; w: how far round it, 0: nothing
} pc;

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
// The longest rays set the pass's time, and few are that long. One that has come so many steps without an answer is not
// counted: the share stays what it is with every ray walked to its end. (Counted as open, valleys got 0.1 too light.)
#define RAY_CAP 64u
#define RAY_LOST
#include "object_grid.glslinc"
#include "blue_noise.glslinc"
#include "light_ray.glslinc"
#include "ring_cells.glslinc"
#include "surface.glslinc"
#include "was_there.glslinc"

#define QUICK_RAYS 6.0  // in the quick average
#define DUG_RAYS 5.0    // left in the long one near what was just dug
#define SURE_RAYS 8.0   // in the long one: from here on a face gets a ray every other frame

ivec2 half_size() {
	return (pc.size + 1) / 2;
}

vec4 before_at(ivec2 q) {
	return imageLoad(sky_before, clamp(q, ivec2(0), half_size() - 1));
}

void trace(ivec2 h) {
	const uint turn = pc.frame >> 1u;
	const ivec2 px = min(h * 2 + ivec2((turn ^ (turn >> 1u)) & 1u, (turn >> 1u) & 1u), pc.size - 1);
	const float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		imageStore(sky_now, h, vec4(1.0, 1.0, 0.0, SURFACE_NONE));
		return;
	}
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
	const vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
	const vec4 normal = imageLoad(in_normal, px);
	const vec3 n = normalize(normal.xyz * 2.0 - 1.0);
	const uint code = uint(round(normal.a * 255.0));
#ifdef PLANET
	pl_chart(pc.chart, g_N, g_U, g_V);
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
#endif
	const Surface face = surface_at(rel, n, code);
	const float id = surface_id(face);
	const float wide = voxel_wide(length(rel));

	// What was found on this face before.
	vec4 old = vec4(0.0);
	float weights = 0.0;
	const vec2 motion = imageLoad(in_velocity, px).xy;
	if (pc.before != 0u && !is_new(px, depth, motion)) {
		const vec2 at = ((vec2(h) + 0.5) / vec2(half_size()) + motion) * vec2(half_size()) - 0.5;
		if (all(greaterThan(at, vec2(-1.0))) && all(lessThan(at, vec2(half_size())))) {
			const ivec2 base = ivec2(floor(at));
			const vec2 f = at - vec2(base);
			for (int j = 0; j < 2; j++) {
				for (int i = 0; i < 2; i++) {
					const vec4 t = before_at(base + ivec2(i, j));
					const float w = (i == 0 ? 1.0 - f.x : f.x) * (j == 0 ? 1.0 - f.y : f.y) * same_surface(id, t.a, wide);
					old += w * t;
					weights += w;
				}
			}
			const ivec2 mid = ivec2(round(at));
			vec4 around = vec4(0.0);
			float all_w = 0.0;
			for (int j = -1; j <= 1; j++) {
				for (int i = -1; i <= 1; i++) {
					const vec4 t = before_at(mid + ivec2(i, j));
					const float w = same_surface(id, t.a, wide);
					around += w * t;
					all_w += w;
				}
			}
			if (weights < 0.1) {
				old = around;  // it shows another of its pixels now, a texel on
				weights = all_w;
			}
			if (weights > 0.1) {
				old /= weights;
				around /= max(all_w, 1e-4);
				// The two averages further apart around here than chance puts them: the light has changed.
				const float p = clamp(around.r, 0.0, 1.0);
				const float seen = all_w * 1.8 * QUICK_RAYS;
				const float chance = 8.0 / seen + 5.0 * sqrt(p * (1.0 - p) / seen);  // (few misses are not even about their middle)
				if (all_w > 2.0 && old.b >= SURE_RAYS && abs(around.r - around.g) > chance) {
					old.r = around.g;
					old.b = DUG_RAYS;
				}
			} else {
				old = vec4(0.0);
			}
		}
	}
	if (pc.changed.w > 0.0 && distance(face.piece < 0 ? vec3((face.cell << face.L) - pc.cam.xyz) : vec3(0.0), pc.changed.xyz) < pc.changed.w) {
		old.b = min(old.b, DUG_RAYS);
	}
	const ivec2 tile = h >> 3;
	if (old.b >= SURE_RAYS && ((uint(tile.x + tile.y) ^ pc.frame) & 1u) != 0u) {
		imageStore(sky_now, h, vec4(old.rgb, id));
		return;
	}

	// Blue noise over the screen, each texel's own going on by the R2 sequence, as the soft sun's.
	// (By its own turns: every other point of the sequence is not even over the dome.)
	const float k = float((old.b >= SURE_RAYS ? pc.frame >> 1u : pc.frame) & 1023u);
	const float a = 6.28318531 * fract(blue_noise(h + ivec2(29, 37)) + k * 0.5698402910);
	const float r2 = fract(blue_noise(h) + k * 0.7548776662);
	const vec3 side = normalize(cross(n, abs(n.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
	const vec3 way = normalize(sqrt(r2) * (cos(a) * side + sin(a) * cross(n, side)) + sqrt(max(1.0 - r2, 1e-4)) * n);
	const float open = ground_in_the_way(rel, n, code, way) || piece_in_the_way(rel, n, way) ? 0.0 : 1.0;
	if (open > 0.0 && g_lost) {
		imageStore(sky_now, h, vec4(old.rgb, id));  // a ray without an answer (nothing known yet: no rays in it)
		return;
	}

	const float rays = min(old.b + 1.0, float(pc.rays));
	imageStore(sky_now, h, vec4(mix(old.r, open, 1.0 / rays), mix(old.g, open, 1.0 / min(rays, QUICK_RAYS)), rays, id));
}

void soften(ivec2 h) {
	const vec4 here = imageLoad(sky_now, h);
	if (here.a < 0.0) {
		imageStore(sky_soft, h, vec4(1.0, SURFACE_NONE, 0.0, 0.0));
		return;
	}
	const ivec2 px = min(h * 2, pc.size - 1);
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, max(imageLoad(in_depth, px).r, 1e-6), 1.0);
	const float wide = voxel_wide(length(v.xyz / v.w));
	const float narrow = mix(0.08, 0.8, clamp(here.b / float(pc.rays), 0.0, 1.0));  // the more it knows itself, the less it asks
	const int apart = here.b < 6.0 ? 3 : here.b < 16.0 ? 2 : 1;  // and the wider it asks: a face just come into view
	float sum = 0.0, weights = 0.0;
	for (int j = -2; j <= 2; j++) {
		for (int i = -2; i <= 2; i++) {
			const vec4 t = imageLoad(sky_now, clamp(h + ivec2(i, j) * apart, ivec2(0), half_size() - 1));
			const float w = same_surface(here.a, t.a, wide) * exp(-narrow * float(i * i + j * j)) * t.b;
			sum += w * t.r;
			weights += w;
		}
	}
	imageStore(sky_soft, h, weights > 0.0 ? vec4(sum / weights, here.a, 0.0, 0.0) : vec4(1.0, SURFACE_NONE, 0.0, 0.0));
}

void main() {
	const ivec2 h = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(h, half_size()))) {
		return;
	}
	if (pc.soft == 0u) {
		trace(h);
	} else {
		soften(h);
	}
}
