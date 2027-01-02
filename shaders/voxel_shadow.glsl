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
	vec2 clouds;     // clouds.glslinc air.xy
} pc;

#ifdef PLANET
// (voxel_air.glsl's block: what of it is needed here is the end.)
layout(set = 0, binding = 8, std140) uniform SpaceBodies {
	vec4 space_balls[64];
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
#endif

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
#include "object_grid.glslinc"
#include "blue_noise.glslinc"
#define RAY_CAP uint(pc.sun_dir.w)
#include "light_ray.glslinc"
layout(set = 0, binding = 7) uniform sampler3D cloud_noise;
#ifndef PLANET
#define FLAT_AIR
#endif
#include "clouds.glslinc"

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
		if (pc.view == 0u) {
			const vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
#ifdef FLAT_AIR
			g_air_cam = cam;
#endif
			part *= cloud_shadow(cam + rel, sun, vec4(pc.clouds, 0.0, 0.0));
#ifdef PLANET
			part *= space_shadow(cam + rel);
#endif
		}
		dark = ground_in_the_way(rel, n, uint(round(normal.a * 255.0)), sun) || piece_in_the_way(rel, n, sun);
#ifdef GLASS
		part *= glass_left();
#endif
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
