#[compute]
#version 450

// The sun pass (Docs/Handoff-SunShadows.md). With VoxelRenderer.sun_shadows on, the march and the
// objects pass write colour without the direct sun, and the sun's part (albedo * sun * N.L, faded by
// the fog) into its own image. This pass adds that part back, after both of them and before the water and
// the planet pass, so refraction, fog on water and haze go over the finished ground.
// Step 1: it is added everywhere, no ray is walked yet: the picture is the one without the split.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform restrict image2D out_color;
layout(rgba16f, set = 0, binding = 1) uniform restrict readonly image2D in_sun;

layout(push_constant, std430) uniform Params {
	ivec2 size;
	ivec2 pad;
} pc;

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	vec3 sun = imageLoad(in_sun, px).rgb;
	if (all(lessThanEqual(sun, vec3(0.0)))) {
		return;  // sky, night, or facing away
	}
	vec4 color = imageLoad(out_color, px);
	imageStore(out_color, px, vec4(color.rgb + sun, color.a));
}
