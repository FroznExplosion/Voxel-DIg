#[compute]
#version 450

// The sun pass (Docs/Handoff-SunShadows.md). With VoxelRenderer.sun_shadows on, the march and the
// objects pass write colour without the direct sun, and the sun's part (albedo * sun * N.L, faded by
// the fog) into its own image. From each pixel with such a part this pass walks the same rings once
// more, towards the sun (rings_walk.glslinc), and adds the part where nothing solid is in the way. It
// runs after both of them and before the water and the planet pass, so refraction, fog on water and haze
// go over shaded ground.
//
// The ray starts in the empty cell in front of the face that was hit, at the hit's own ring level
// (out_normal's alpha), and never enters a finer ring: no bias, no acne, no gap at the foot of a wall. It
// goes on to the end of the last ring.
//
// SUN_ADD_ONLY: the part is added everywhere (the planet, whose curved walk comes in step 3). Loose
// pieces (alpha 255) neither cast nor receive yet.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(rgba16f, set = 0, binding = 2) uniform restrict readonly image2D in_sun;

#ifndef SUN_ADD_ONLY
#include "scene_data.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;
layout(r32f, set = 0, binding = 3) uniform restrict readonly image2D in_depth;
layout(rgba8, set = 0, binding = 4) uniform restrict readonly image2D in_normal;

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };
#endif

// VoxelRenderer::run_shadow, ShadowPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 sun_dir;    // towards the sun; w = step cap
	ivec2 size;
	uint view;       // 1: the debug view (DEBUG_SHADOW)
	uint pad;
} pc;

#ifndef SUN_ADD_ONLY
#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
#include "rings_walk.glslinc"

bool in_shadow(ivec2 px, float depth, vec4 normal) {
	vec3 n = round(normal.xyz * 2.0 - 1.0);  // an axis
	int L = int(round(normal.a * 255.0));
	vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
	mat3 inv_rot = mat3(scene_mat3x4(scene.data.inv_view_matrix));
	vec3 p = pc.cam_frac.xyz + inv_rot * (v.xyz / v.w) / pc.cam_frac.w;  // level-0 voxels from cam
	ivec3 cell = cell_at(L, p + n * 0.5 * float(1 << L));
	return march(p, normalize(pc.sun_dir.xyz), uint(pc.sun_dir.w), 0, L, cell).hit;
}
#endif

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	vec3 sun = imageLoad(in_sun, px).rgb;
	bool lit = any(greaterThan(sun, vec3(0.0)));
	if (!lit && pc.view == 0u) {
		return;  // sky, night, or facing away
	}
#ifndef SUN_ADD_ONLY
	float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		return;
	}
	vec4 normal = imageLoad(in_normal, px);
	bool terrain = normal.a < 0.99;
	bool dark = lit && terrain && in_shadow(px, depth, normal);
	if (pc.view != 0u) {
		vec3 c = !terrain ? vec3(0.3) : !lit ? vec3(0.0, 0.0, 1.0) : dark ? vec3(1.0, 0.0, 0.0) : vec3(1.0);
		imageStore(out_color, px, vec4(c, 1.0));
		return;
	}
	if (dark) {
		return;
	}
#endif
	vec4 color = imageLoad(out_color, px);
	imageStore(out_color, px, vec4(color.rgb + sun, color.a));
}
