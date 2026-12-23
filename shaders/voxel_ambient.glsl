#[compute]
#version 450

// The ambient pass (Docs/Handoff-Lighting.md): takes away the part of the ambient light that something hides
// from the voxels. It runs after the marches and the objects pass and before the sun pass, the water and the
// planet pass, so that sunlight, refraction, fog on water and haze go over what it leaves.
//
// While it runs the sun's part is apart (FLAG_SUN_SPLIT; img_sun_) whatever the shadows are, and the colour image
// holds the ambient part and, in the flat world, the fog over it (the planet's haze comes later). That fog is
// worked out here again, from the depth, and what is left of the colour is the ambient part. So the marches store
// nothing for it (one more number carried through the flat one took it 1% longer), and light that nothing hides is
// not touched: a share of 1 gives the picture back to the bit. With the sun's shadows off this pass also adds the
// sun's part.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(rgba16f, set = 0, binding = 2) uniform restrict readonly image2D in_sun;
layout(r32f, set = 0, binding = 3) uniform restrict readonly image2D in_depth;

// VoxelRenderer::run_ambient, AmbientPush.
layout(push_constant, std430) uniform Params {
	vec4 sun_dir;    // towards the sun; w = the share of the ambient light that is left (tests: VoxelRenderer.ambient_share)
	vec4 sun_color;  // w = 1: add the sun's part (its shadows are off)
	ivec2 size;
	uint fogged;     // 1: the flat world, whose march puts Godot's fog over the colour
	uint pad;
} pc;

// What the fog adds to the colour of a point `rel` metres from the camera: voxel_rings_march.glsl's fog.
vec3 fog_part(vec3 rel) {
	float dist = length(rel);
	float fog = 1.0 - exp(min(0.0, -dist * scene.data.fog_density));
	if (abs(scene.data.fog_height_density) >= 0.0001) {
		float y = scene_mat3x4(scene.data.inv_view_matrix)[3].y + rel.y;
		fog = max(fog, 1.0 - exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
	}
	vec3 c = scene.data.fog_light_color;
	if (scene.data.fog_sun_scatter > 0.001) {
		c += pc.sun_color.rgb * pow(max(dot(rel / dist, normalize(pc.sun_dir.xyz)), 0.0), 8.0) * scene.data.fog_sun_scatter;
	}
	return c * fog;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		return;  // sky
	}
	vec4 color = imageLoad(out_color, px);
	float share = pc.sun_dir.w;
	vec3 fog = vec3(0.0);
	if (pc.fogged != 0u && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
		vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
		vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
		fog = fog_part(mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w));
	}
	color.rgb -= (1.0 - share) * max(color.rgb - fog, vec3(0.0));
	if (pc.sun_color.w > 0.5) {
		color.rgb += imageLoad(in_sun, px).rgb;
	}
	imageStore(out_color, px, color);
}
