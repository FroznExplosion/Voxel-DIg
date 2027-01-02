#[compute]
#version 450

// Makes the sun's map round the camera (sun_map.glslinc), on the planet: a ray a texel from the sun's side through the same voxels and loose
// pieces as every other ray. Another ray from where it starts goes on to the sun: behind a mountain the whole texel is dark.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "planet.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

struct Object {  // as voxel_objects.glsl
	vec4 rot[3];
	vec4 prev_rot[3];
	uvec4 dims;
	uvec4 offs;
	vec4 inv[3];
	vec4 up;
};
layout(set = 0, binding = 1, std430) restrict readonly buffer Objects { Object objects[]; };
layout(set = 0, binding = 2, std430) restrict readonly buffer Pool { uint pool[]; };
layout(set = 0, binding = 3, std430) restrict readonly buffer Map { uint map[]; };
#define SUN_MAP_BINDING 4
#define SUN_MAP_ACCESS
#include "sun_map.glslinc"

#define VOXEL_SET 1
#include "voxel_layout.glslinc"
struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// VoxelRenderer::run_sun_map, SunMapPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 chart;
	uint objects;
	uint map_s;
	uint pad0, pad1;
} pc;

#define MAP_S int(pc.map_s)
#include "planet_map.glslinc"
#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
float g_ray_end = 0.0;
#define RAY_END g_ray_end
#define RAY_CAP 256u
#define RAY_KEEP
#define RAY_LOST
#define PIECE_KEEP
#include "object_grid.glslinc"
#include "light_ray.glslinc"

#define UNDER 0.7  // metres under the ground's top (the map's): a spot in a cave

void main() {
	const ivec2 q = ivec2(gl_GlobalInvocationID.xy);
	const vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	const vec3 from = sun_start(q), rel = from - cam, way = -sun_way.xyz;
	float dist = 2.0 * SUN_DEEP, glass = 1e4;
	vec3 tint = vec3(1.0);
	g_ray_end = 1500.0;
	bool dark = ground_in_the_way(rel, vec3(0.0), IN_AIR, sun_way.xyz) || g_lost;
	if (!dark) {
		// In stretches: a ray never goes into a finer ring than it is in (planet_walk.glslinc), so it starts anew where the next one's voxels begin. All
		// the way in the coarse voxels it started in, it went through a cave's roof a metre thick.
#ifdef GLASS
		vec3 through = vec3(1.0);
#endif
		const float ends[3] = float[3](SUN_DEEP - 44.0, SUN_DEEP - 21.0, 2.0 * SUN_DEEP);
		float at = 0.0;
		for (int k = 0; k < 3; k++) {
			g_ray_end = ends[k] - at;
			const bool met = ground_in_the_way(rel + way * at, vec3(0.0), IN_AIR, way);
#ifdef GLASS
			if (g_glass_t >= 0.0) {
				through *= glass_left();
				glass = min(glass, at + g_glass_t);
			}
#endif
			if (met) {
				dist = at + g_hit.t;
				break;
			}
			dark = dark || g_lost;
			at = ends[k];
		}
#ifdef GLASS
		tint = sqrt(through);
#endif
		if (piece_in_the_way(rel, way, way)) {
			dist = min(dist, g_piece_t);
		}
	}
	float listed = 0.0;
	if (dark) {
		dist = 0.0;
	} else if (dist < 2.0 * SUN_DEEP) {
		const vec3 p = from + way * dist;
		if (ground_radius(normalize(p)) - length(p) > UNDER) {
			const uint k = atomicAdd(sun_count, 1u);
			if (k < uint(SUN_LIST)) {
				sun_list[k] = uint(q.x) | (uint(q.y) << 16);
			}
			listed = 1.0;
		}
	}
	sun_texels[q.y * SUN_EDGE + q.x] = uvec2(packHalf2x16(vec2(dist, glass)), packUnorm4x8(vec4(tint, listed)));
}
