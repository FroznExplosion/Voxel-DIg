#[vertex]
#version 450

// One full-screen triangle.
void main() {
	vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}

#[fragment]
#version 450

// Writes the march's output into Godot's own framebuffer (Handoff-Phase0.md spike 1): colour and
// motion vectors as colour attachments, device depth through gl_FragDepth. Depth test
// GREATER_OR_EQUAL (Godot uses reverse Z), so voxels behind Godot's opaque meshes fail and the
// meshes stay; voxels in front replace them. Sky pixels (depth 0) are discarded, so Godot's sky
// pass (after POST_OPAQUE) still draws there.

layout(rgba16f, set = 0, binding = 0) uniform restrict readonly image2D in_color;
layout(r32f, set = 0, binding = 1) uniform restrict readonly image2D in_depth;
layout(rg16f, set = 0, binding = 2) uniform restrict readonly image2D in_velocity;

// What was not there last frame. FSR2 looks for newly seen ground in a last frame's depth that it works out from
// this frame's depth and motion: where the ground was dug away nothing moved, it finds nothing, and the old ground
// showed for 20 frames and more. We keep last frame's own depth: a surface that is not in it, where its motion says
// it was, has no frames before to use, and is given to FSR2 as reactive for this one frame.
#include "scene_data.glslinc"
layout(set = 0, binding = 3, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;
layout(r32f, set = 0, binding = 4) uniform restrict readonly image2D in_prev_depth;
layout(rgba8, set = 0, binding = 5) uniform restrict readonly image2D in_normal;

layout(push_constant, std430) uniform Params {
	ivec2 size;
	float reactive;  // for a new surface; 0: do not look (no last frame, or nothing averages)
	uint pad;
} pc;

#define NEAR_M 0.025     // a depth this near one of last frame's is the same surface: half a voxel,
#define NEAR_SHARE 0.004  // and this much of the distance
#define MOVES_M 0.5      // loose pieces and water (normal's alpha 255) come nearer or go by themselves

// Metres in front of the camera of a depth (0, the sky: very far).
float ahead(mat4 inv_proj, float d) {
	return d <= 0.0 ? 1e7 : -(inv_proj[2][2] * d + inv_proj[3][2]) / (inv_proj[2][3] * d + inv_proj[3][3]);
}

bool is_new(ivec2 px, float d, vec2 motion) {
	const vec2 at = (vec2(px) + 0.5) / vec2(pc.size);
	// Where it was in last frame's picture. (The motion is without the jitter, the pictures are with it.)
	const vec2 was = (at + motion + (scene.prev_data.taa_jitter - scene.data.taa_jitter) * 0.5) * vec2(pc.size);
	const ivec2 q = ivec2(floor(was));
	if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, pc.size))) {
		return false;  // was out of view: FSR2 knows
	}
	// How far from last frame's camera the surface was, had it stood still.
	const vec4 v = scene.data.inv_projection_matrix * vec4(at * 2.0 - 1.0, d, 1.0);
	const mat4 inv_view = scene_mat3x4(scene.data.inv_view_matrix), prev_inv_view = scene_mat3x4(scene.prev_data.inv_view_matrix);
	const vec3 rel = mat3(inv_view) * (v.xyz / v.w) + (inv_view[3].xyz - prev_inv_view[3].xyz);
	const float z = -(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * rel).z;
	const float slack = (imageLoad(in_normal, px).a > 0.999 ? MOVES_M : NEAR_M) + NEAR_SHARE * z;
	// Between the depths around there: a slope or an edge half a pixel on is no new surface.
	float lo = 1e9, hi = 0.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			const float o = ahead(scene.prev_data.inv_projection_matrix, imageLoad(in_prev_depth, clamp(q + ivec2(i, j), ivec2(0), pc.size - 1)).r);
			lo = min(lo, o);
			hi = max(hi, o);
		}
	}
	return z < lo - slack || z > hi + slack;
}

layout(location = 0) out vec4 frag_color;
layout(location = 1) out vec2 frag_velocity;

void main() {
	ivec2 px = ivec2(gl_FragCoord.xy);
	float d = imageLoad(in_depth, px).r;
	if (d <= 0.0) {
		discard;
	}
	gl_FragDepth = d;
	frag_velocity = imageLoad(in_velocity, px).xy;
	// Godot hands the colour's alpha to FSR2 as its reactive mask, and 1 there means "do not use the frames
	// before": with it everywhere FSR2 averaged nothing and every edge shimmered. So 0, but for what is new.
	float alpha = pc.reactive > 0.0 && is_new(px, d, frag_velocity) ? pc.reactive : 0.0;
	frag_color = vec4(imageLoad(in_color, px).rgb, alpha);
}
