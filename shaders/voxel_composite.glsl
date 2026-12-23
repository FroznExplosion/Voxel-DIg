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

layout(location = 0) out vec4 frag_color;
layout(location = 1) out vec2 frag_velocity;

void main() {
	ivec2 px = ivec2(gl_FragCoord.xy);
	float d = imageLoad(in_depth, px).r;
	if (d <= 0.0) {
		discard;
	}
	gl_FragDepth = d;
	// Alpha 0: Godot hands the colour's alpha to FSR2 as its reactive mask, and 1 there means "do not use the
	// frames before": with it FSR2 averaged nothing and every edge shimmered.
	frag_color = vec4(imageLoad(in_color, px).rgb, 0.0);
	frag_velocity = imageLoad(in_velocity, px).xy;
}
