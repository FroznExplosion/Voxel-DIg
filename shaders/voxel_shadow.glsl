#[compute]
#version 450

// The sun pass (Docs/Handoff-SunShadows.md). With VoxelRenderer.sun_shadows on, the marches and the
// objects pass write colour without the direct sun, and the sun's part (albedo * sun * N.L, faded by
// the fog) into its own image. From each pixel with such a part this pass walks the same rings once
// more, towards the sun, and the loose pieces' voxels, and adds the part where nothing solid is in the
// way. It runs after all of them and before the water and the planet pass, so refraction, fog on water
// and haze go over shaded ground.
//
// The ground's ray starts in the empty cell in front of the face that was hit, at the hit's own ring
// level (out_normal's alpha), and never enters a finer ring: no bias, no acne, no gap at the foot of a
// wall. It goes on to the end of the last ring. A loose piece's ray (alpha 255) starts in the finest ring
// there, half a voxel in front of its face, and may start inside the ground.
//
// Where the point lies on the edge between two cells (the inner corner of a step), rounding may name the
// wrong one: the cell is the one the ray is on its way into (start_slack). The ray itself is not moved.
//
// SOFT (pc.soft): each pixel aims its one ray at another point of the sun's disc every frame, and FSR2 (or TAA)
// averages them: a shadow's edge is as wide as the disc makes it, 1 cm a metre from what casts it. With neither
// running (no jitter this frame) nothing averages, and the shadows are hard.
//
// PLANET: the rings are curved (planet_walk.glslinc) and alpha also holds the face's grid axis and side;
// the ray is straight in the world, its grid position worked out from the point it leaves.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#ifdef PLANET
#include "planet.glslinc"
#endif

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(rgba16f, set = 0, binding = 2) uniform restrict readonly image2D in_sun;
layout(r32f, set = 0, binding = 3) uniform restrict readonly image2D in_depth;
layout(rgba8, set = 0, binding = 4) uniform restrict readonly image2D in_normal;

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

// VoxelRenderer::run_shadow, ShadowPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 sun_dir;    // towards the sun; w = step cap
	vec4 chart;      // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;
	uint view;       // 1: the debug view (DEBUG_SHADOW)
	uint objects;    // loose pieces in objects[]
	uint soft;       // 1: soft shadows
	uint frame;
	uvec2 pad;
} pc;

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
#include "object_grid.glslinc"
#include "blue_noise.glslinc"
#ifdef PLANET
#define TOP_MARGIN_M 8.0  // as voxel_planet_march.glsl
ivec3 g_cam;  // the grid position rays start from (planet_ray.glslinc): cell and fraction
vec3 g_frac;
#define PL_CAM g_cam
#define PL_FRAC g_frac
#include "planet_walk.glslinc"
#else
#include "rings_walk.glslinc"
#endif

// How far off a point's worked-out place may be, in level-0 voxels: from the depth image, `dist` metres away.
float start_slack(float dist) {
	return 0.01 + 1e-6 * dist / pc.cam_frac.w;
}

// The finest ring that holds a level-0 cell, and the cell there; the ring count when none does.
int ring_of(inout ivec3 cell) {
	int L = 0;
	while (L < pc.cam.w && !in_window(L, cell, 0)) {
		L++;
		cell = cell >> 1;
	}
	return L;
}

// A loose piece between the point (`rel`: metres from the camera, on a face with normal n) and the sun.
bool piece_in_the_way(vec3 rel, vec3 n, vec3 sun) {
	for (uint i = 0u; i < pc.objects; ++i) {
		const mat3 inv_t = mat3(objects[i].inv[0].xyz, objects[i].inv[1].xyz, objects[i].inv[2].xyz);
		const vec3 corner = vec3(objects[i].rot[0].w, objects[i].rot[1].w, objects[i].rot[2].w);
		const vec3 o = ((rel - corner) * inv_t) / pc.cam_frac.w;
		const vec3 d = sun * inv_t;
		// The face's axis in the piece's grid, when it is one of the grid's (its own faces, and all of
		// a piece's that has not turned yet).
		const vec3 q = normalize(objects[i].rot[0].xyz * n.x + objects[i].rot[1].xyz * n.y + objects[i].rot[2].xyz * n.z);
		const vec3 out_n = max(max(abs(q.x), abs(q.y)), abs(q.z)) > 0.9998 ? round(q) : vec3(0.0);
		const uvec4 dims = objects[i].dims;
		const ObjectGrid g = ObjectGrid(ivec3(dims.xyz), ivec3(dims.w & 15u, (dims.w >> 4u) & 15u, (dims.w >> 8u) & 15u), objects[i].offs.x, objects[i].offs.y);
		float t;
		ivec3 cell;
		int axis, steps;
		uint value;
		if (object_walk(g, o, d, out_n * 0.5 + d * start_slack(length(rel)), 1e30, t, cell, axis, value, steps)) {
			return true;
		}
	}
	return false;
}

#ifdef PLANET
// The ground between the point and the sun, on the planet. `code`: the normal image's alpha.
bool ground_in_the_way(vec3 rel, vec3 n, uint code, vec3 sun) {
	pl_chart(pc.chart, g_N, g_U, g_V);
	const vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	const bool piece = code == 255u;
	if (piece) {
		rel += n * (0.5 * pc.cam_frac.w);
	}
	// The point's grid position, by the ray from the camera to it (float32 world positions are too coarse).
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
	const float dist = length(rel);
	vec3 g = grid_rel(pray_make(cam, rel / dist), dist);
	int L = 0;
	ivec3 cell;
	if (piece) {
		const ivec3 f = ivec3(floor(g));
		g_cam = pc.cam.xyz + f;
		g_frac = g - vec3(f);
		cell = g_cam;
		L = ring_of(cell);
		if (L >= pc.cam.w) {
			return false;
		}
	} else {
		L = int(code & 7u);
		// The face's axis as a mask (written by a variable index, the pass took 2-4% longer).
		const uint axis = (code >> 3u) & 3u;
		const bvec3 on = equal(uvec3(axis), uvec3(0u, 1u, 2u));
		const int low = (code & 32u) != 0u ? 1 : 0;  // the low side of the cell that was hit
		// On the face exactly, in the cell in front of it.
		const int size = 1 << L;
		const ivec3 base = pc.cam.xyz & ~(size - 1);
		const ivec3 plane = base + ivec3(round((vec3(pc.cam.xyz - base) + g) / float(size))) * size;
		const ivec3 f = ivec3(floor(g));
		g_cam = mix(pc.cam.xyz + f, plane, on);
		g_frac = mix(g - vec3(f), vec3(0.0), on);
		const PRay r = pray_make(cam + rel, sun);
		const vec3 way = vec3(float(r.sa), r.od >= 0.0 ? 1.0 : -1.0, float(r.sb));
		cell = mix((pc.cam.xyz + ivec3(floor(g + way * start_slack(dist)))) >> L, (plane >> L) - low, on);
	}
	const PRay ray = pray_make(cam + rel, sun);
	// To the sphere over all the rings' ground, as the march.
	int ytop = -0x3FFFFFFF;
	for (int k = 0; k < pc.cam.w; k++) {
		ytop = max(ytop, column_height(k, 3, ivec2(0)) << k);
	}
	const float dy_top = (cam_g(1) - float(ytop)) * PL_VOXEL_M - TOP_MARGIN_M;
	const float c_top = dy_top * (2.0 * ray.r_cam - dy_top);
	const float disc = ray.od * ray.od - c_top;
	if (disc < 0.0 || (c_top > 0.0 && ray.od > 0.0)) {
		return false;
	}
	const float t_end = -ray.od + sqrt(disc);
	return march(ray, 0.0, t_end, uint(pc.sun_dir.w), 0, L, cell, piece).hit;
}
#else
bool ground_in_the_way(vec3 rel, vec3 n, uint code, vec3 sun) {
	vec3 p = pc.cam_frac.xyz + rel / pc.cam_frac.w;  // level-0 voxels from cam
	const uint cap = uint(pc.sun_dir.w);
	const vec3 a = round(n);
	const vec3 slack = sun * start_slack(length(rel));
	if (code != 255u) {
		const int L = int(code);
		return march(p, sun, cap, 0, L, cell_at(L, p + a * 0.5 * float(1 << L) + slack), false).hit;
	}
	// A piece's face along the grid starts as the ground's does (it looks the same as it comes loose).
	ivec3 cell = cell_at(0, p + (dot(a, n) > 0.9998 ? a : n) * 0.5 + slack);
	if (dot(a, n) <= 0.9998) {
		p += n * 0.5;
	}
	const int L = ring_of(cell);
	return L < pc.cam.w && march(p, sun, cap, 0, L, cell, true).hit;
}
#endif

// The sun as this pixel sees it this frame: its middle, or with soft shadows a point of its disc. Blue noise
// over the screen (neighbours far apart), each pixel's own going on by the R2 sequence (even over the disc in
// any few frames).
vec3 sun_seen(ivec2 px, vec3 sun) {
	if (pc.soft == 0u || scene.data.taa_jitter == vec2(0.0)) {
		return sun;
	}
	const float SUN_RADIUS = 0.004712;  // 0.27 degrees, as a tangent
	const float n = float(pc.frame & 1023u);
	const float u = fract(blue_noise(px) + n * 0.7548776662);
	const float v = fract(blue_noise(px + ivec2(29, 37)) + n * 0.5698402910);
	const vec3 side = normalize(cross(sun, abs(sun.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
	const float r = SUN_RADIUS * sqrt(u), a = 6.28318531 * v;
	return normalize(sun + r * (cos(a) * side + sin(a) * cross(sun, side)));
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	vec3 part = imageLoad(in_sun, px).rgb;
	bool lit = any(greaterThan(part, vec3(0.0)));
	if (!lit && pc.view == 0u) {
		return;  // sky, night, or facing away
	}
	float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		return;
	}
	bool dark = false;
	if (lit) {
		vec4 normal = imageLoad(in_normal, px);
		vec3 n = normalize(normal.xyz * 2.0 - 1.0);
		vec3 sun = sun_seen(px, normalize(pc.sun_dir.xyz));
		vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
		vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
		vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
		dark = ground_in_the_way(rel, n, uint(round(normal.a * 255.0)), sun) || piece_in_the_way(rel, n, sun);
	}
	if (pc.view != 0u) {
		vec3 c = !lit ? vec3(0.0, 0.0, 1.0) : dark ? vec3(1.0, 0.0, 0.0) : vec3(1.0);
		imageStore(out_color, px, vec4(c, 1.0));
		return;
	}
	if (dark) {
		return;
	}
	vec4 color = imageLoad(out_color, px);
	imageStore(out_color, px, vec4(color.rgb + part, color.a));
}
