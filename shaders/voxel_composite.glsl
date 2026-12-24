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
// Reactive is not enough where the ground was just dug or built (pc.dug): FSR2 still keeps old colours like the new
// ones around, and a noisy hole is like many. There the surface's motion points out of the picture, where FSR2
// finds no frames before at all. (Not for what an ordinary move uncovers: FSR2 sees that itself, and smoother.)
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
	uint dug;        // 1: the ground was dug or built in the last frames
} pc;

#include "was_there.glslinc"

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
	if (alpha > 0.0 && pc.dug != 0u) {
		frag_velocity = vec2(4.0);
	}
	frag_color = vec4(imageLoad(in_color, px).rgb, alpha);
}
