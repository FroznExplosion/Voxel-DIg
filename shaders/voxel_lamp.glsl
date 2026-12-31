#[compute]
#version 450

// The lamp pass (Docs/Lamp.md): the light of the lantern the player carries, on the ground and on loose pieces. It runs
// only while the lantern is lit, in two dispatches:
// - LIGHT, after the marches and the objects pass and before the sky and ambient passes: what the lamp gives each
//   pixel, into its own image. The voxel's own colour is worked out from the ambient light on it, which the colour
//   image holds whole until the ambient pass darkens it (so the marches store nothing for this). With FLAG_SHADOWS a ray goes
//   from each pixel in reach to the lamp, through the same voxels as the sun's (light_ray.glslinc), and ends there.
// - ADD, after the ambient and sun passes and before the water: that light on top. A cave with no light of its own
//   shows what the lamp shows. Also the sun's part when neither of those passes ran to add it.
//
// No bounced light: a little of the lamp's light (FILL) goes round corners, so that its shadows are not holes.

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
// The lamp's light as it leaves the voxel; a: as it falls on it (without LAMP_TINT).
layout(rgba16f, set = 0, binding = 7) uniform restrict image2D lamp_image;

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// VoxelRenderer::run_lamp, LampPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 lamp;       // the lamp, metres from the camera along the world's axes; w = its reach (m)
	vec4 sky_color;  // ambient from above, as the marches have it here (the planet's night in it); w = the lamp's strength
	vec4 ground_color;  // ambient from below
	vec4 chart;      // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;
	uint flags;      // FLAG_*
	uint objects;    // loose pieces in objects[]
} pc;

#define FLAG_ADD 1u      // the second dispatch
#define FLAG_ADD_SUN 2u  // with it, the sun's part
#define FLAG_SHADOWS 4u
#define FLAG_FOGGED 8u   // the flat world, whose march puts Godot's fog over the colour

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
float g_ray_end = 0.0;  // metres: where a ray stops, just short of the lamp
#define RAY_END g_ray_end
#define RAY_CAP 256u
#include "object_grid.glslinc"
#include "light_ray.glslinc"
#include "lamp.glslinc"

#define HALF_AT_M 1.6  // so far away the light is half as strong as at the flame
#define FILL 0.05

void main() {
	const ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	if ((pc.flags & FLAG_ADD) != 0u) {
		vec3 more = imageLoad(lamp_image, px).rgb;
		if ((pc.flags & FLAG_ADD_SUN) != 0u) {
			more += imageLoad(in_sun, px).rgb;
		}
		if (any(greaterThan(more, vec3(0.0)))) {
			const vec4 c = imageLoad(out_color, px);
			imageStore(out_color, px, vec4(c.rgb + more, c.a));
		}
		return;
	}
	const float depth = imageLoad(in_depth, px).r;
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, max(depth, 1e-9), 1.0);
	const vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
	const vec3 to_lamp = pc.lamp.xyz - rel;
	const float dist = length(to_lamp);
	if (depth <= 0.0 || dist >= pc.lamp.w || dist < 1e-4) {
		imageStore(lamp_image, px, vec4(0.0));
		return;
	}
	const vec4 normal = imageLoad(in_normal, px);
	const vec3 n = normalize(normal.xyz * 2.0 - 1.0);
	const vec3 way = to_lamp / dist;
	const float slope = dot(n, way);
	// Weaker with the square of the distance, all gone at its reach.
	const float far = dist / pc.lamp.w;
	const float edge = 1.0 - far * far * far * far;
	const float strong = pc.sky_color.w * edge * edge / (1.0 + dist * dist / (HALF_AT_M * HALF_AT_M));
	float lit = max(slope, 0.0);
	vec3 through = vec3(1.0);  // glass in between
	if (lit > 0.0 && (pc.flags & FLAG_SHADOWS) != 0u) {
		const uint code = uint(round(normal.a * 255.0));
#ifdef PLANET
		const int L = code == 255u ? 0 : int(code & 7u);
#else
		const int L = code == 255u ? 0 : int(code);
#endif
		// A coarser ring's voxels (ground still on its way) may stand where the lamp is.
		g_ray_end = dist - pc.cam_frac.w * (L == 0 ? 0.1 : 2.0 * float(1 << L));
		if (g_ray_end > 0.0 && (ground_in_the_way(rel, n, code, way) || piece_in_the_way(rel, n, way))) {
			lit = 0.0;
		}
#ifdef GLASS
		through = g_ray_end > 0.0 ? glass_left() : through;
#endif
	}
	const float falls = strong * mix(lit, slope * 0.5 + 0.5, FILL);

	// The voxel's own colour, from its ambient light (voxel_rings_march.glsl, voxel_planet_march.glsl). A loose piece's too.
#ifdef PLANET
	const vec3 up = normalize(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel);
#else
	const vec3 up = vec3(0.0, 1.0, 0.0);
#endif
	const vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, up) * 0.5 + 0.5);
	vec3 color = imageLoad(out_color, px).rgb;
	float clear = 1.0;  // what the fog leaves (its sun scatter, at most 0.001 so near, not counted)
	if ((pc.flags & FLAG_FOGGED) != 0u && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
		clear = exp(min(0.0, -length(rel) * scene.data.fog_density));
		if (abs(scene.data.fog_height_density) >= 0.0001) {
			const float y = scene_mat3x4(scene.data.inv_view_matrix)[3].y + rel.y;
			clear = min(clear, exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
		}
		color -= scene.data.fog_light_color * (1.0 - clear);
	}
	const vec3 albedo = clamp(color / max(ambient * clear, vec3(1e-4)), 0.0, 1.0);
	imageStore(lamp_image, px, vec4(albedo * LAMP_TINT * through * falls * clear, falls));
}
