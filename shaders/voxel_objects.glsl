#[compute]
#version 450

// The objects pass (Docs/IslandPlan.md step 4; SystemDesign.md 9): voxel bodies (pieces cut loose,
// core/bodies) drawn over the ring march's output, before the composite. Each body is a grid of
// level-0 (5 cm) voxels at a rigid pose. Per pixel: every object's box is ray-tested in object space,
// then a DDA walks its grid; the nearest hit nearer than what the march wrote (reverse Z: greater is
// nearer) replaces colour, depth, normal and velocity. Shading, fog and debug views as in
// voxel_rings_march.glsl.
//
// Buffers (VoxelRenderer::run_objects, layout documented there too):
//   objects[]: one Object per body (below);
//   pool[]: uints. Per object, from its offsets: bits (each 64-bit row word as two uints, low first;
//           row (y, z) at (z * dims.y + y) * words_per_row), then a prefix per row (set bits in all
//           rows before it), then values in bit order (z, then y, then x). As core/bodies BodyGrid.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;

struct Object {
	vec4 rot[3];       // rows of the object-to-world matrix; w: the grid corner relative to the camera (m)
	vec4 prev_rot[3];  // the same last frame; w: last frame's corner relative to THIS frame's camera (m)
	uvec4 dims;        // voxels x, y, z; w: 64-bit words per row
	uvec4 offs;        // pool offsets of bits, prefix, values; w: its id
	vec4 inv[3];       // rows of the inverse of rot (on the planet rot is the grid's own slightly stretched
	                   // frame there, times the rotation; in the flat world inv is just its transpose)
	vec4 up;           // away from the ground here; w: 1 on the planet (lit by its sun, hazed later)
};
layout(set = 0, binding = 5, std430) restrict readonly buffer Objects { Object objects[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Pool { uint pool[]; };
// The sun's part, apart from out_color, while FLAG_SUN_SPLIT is set (as voxel_rings_march.glsl).
layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D out_sun;

layout(push_constant, std430) uniform Params {
	ivec4 cam;           // w: object count
	vec4 cam_frac;       // w: voxel size (m)
	vec4 sun_dir;        // w: unused
	vec4 sun_color;      // w: unused
	vec4 sky_color;      // ambient from above; w = debug view
	vec4 ground_color;   // ambient from below
	ivec2 size;
	uint frame;
	uint flags;          // bit 1: FLAG_SUN_SPLIT
} pc;

#define FLAG_SUN_SPLIT 2u

#define DEBUG_SHADED 0
#define DEBUG_STEPS 1
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3
#define DEBUG_ALBEDO 4
#define DEBUG_MOTION 5
#define DEBUG_RINGS 6

vec3 value_rgb(uint v) {
	return vec3(float((v >> 11u) & 31u) / 31.0, float((v >> 5u) & 63u) / 63.0, float(v & 31u) / 31.0);
}

uint value_material(uint v) {
	return (v >> 16u) & 0xFFu;
}

uint hash3(ivec3 p) {
	uint h = uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ uint(p.z) * 83492791u;
	h ^= h >> 13u;
	h *= 0x5bd1e995u;
	h ^= h >> 15u;
	return h;
}

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), greaterThan(c, vec3(0.04045)));
}

float material_variation(uint mat) {
	if (mat == 1u) return 0.08;
	if (mat == 2u) return 0.06;
	if (mat == 3u) return 0.05;
	if (mat == 8u) return 0.02;
	if (mat == 255u) return 0.0;
	return 0.04;
}

bool voxel_set(Object ob, ivec3 c, out uint row, out uint word) {
	row = uint(c.z) * ob.dims.y + uint(c.y);
	word = row * ob.dims.w + (uint(c.x) >> 6u);
	uint w = pool[ob.offs.x + word * 2u + ((uint(c.x) >> 5u) & 1u)];
	return ((w >> (uint(c.x) & 31u)) & 1u) != 0u;
}

uint voxel_value(Object ob, ivec3 c, uint row) {
	uint n = pool[ob.offs.y + row];
	uint first = row * ob.dims.w;
	uint last = first + (uint(c.x) >> 6u);
	for (uint k = first; k < last; ++k) {
		n += bitCount(pool[ob.offs.x + k * 2u]) + bitCount(pool[ob.offs.x + k * 2u + 1u]);
	}
	uint lo = pool[ob.offs.x + last * 2u];
	uint hi = pool[ob.offs.x + last * 2u + 1u];
	uint b = uint(c.x) & 63u;
	if (b >= 32u) {
		n += bitCount(lo) + bitCount(hi & ((1u << (b - 32u)) - 1u));
	} else {
		n += bitCount(lo & ((1u << b) - 1u));
	}
	return pool[ob.offs.z + n];
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	mat4 proj = scene.data.projection_matrix;
	mat4 inv_proj = scene.data.inv_projection_matrix;
	mat3 inv_rot = mat3(scene_mat3x4(scene.data.inv_view_matrix));
	mat3 rot = mat3(scene_mat3x4(scene.data.view_matrix));
	vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	vec4 pn = inv_proj * vec4(ndc, 1.0, 1.0);
	vec4 pm = inv_proj * vec4(ndc, 0.5, 1.0);
	vec3 vn = pn.xyz / pn.w;
	vec3 vm = pm.xyz / pm.w;
	vec3 rd = normalize(inv_rot * (vm - vn));
	vec3 ro = inv_rot * vn;  // the near-plane point, metres from the camera
	float vs = pc.cam_frac.w;
	float depth0 = imageLoad(out_depth, px).r;

	float best_t = 1e30;
	int best = -1;
	ivec3 best_cell = ivec3(0);
	int best_axis = 0;
	uint best_value = 0u;
	vec3 best_dl = vec3(0.0);
	int count = pc.cam.w;
	for (int i = 0; i < count; ++i) {
		Object ob = objects[i];
		mat3 inv_t = mat3(ob.inv[0].xyz, ob.inv[1].xyz, ob.inv[2].xyz);  // columns = rows of the inverse
		vec3 corner = vec3(ob.rot[0].w, ob.rot[1].w, ob.rot[2].w);
		// Object space, in voxels: inverse (p - corner) / vs. t stays in voxel lengths of the world.
		vec3 ol = ((ro - corner) * inv_t) / vs;
		vec3 dl = rd * inv_t;
		vec3 dims = vec3(ob.dims.xyz);
		vec3 inv = 1.0 / dl;
		vec3 t0 = (vec3(0.0) - ol) * inv;
		vec3 t1 = (dims - ol) * inv;
		vec3 tmin3 = min(t0, t1);
		vec3 tmax3 = max(t0, t1);
		float tn = max(max(tmin3.x, tmin3.y), max(tmin3.z, 0.0));
		float tf = min(min(tmax3.x, tmax3.y), tmax3.z);
		if (tn >= tf || tn * vs >= best_t) {
			continue;
		}
		// DDA from the entry point (t in voxels along the unit direction).
		vec3 p = ol + dl * (tn + 1e-4);
		ivec3 c = clamp(ivec3(floor(p)), ivec3(0), ivec3(ob.dims.xyz) - 1);
		ivec3 st = ivec3(sign(dl));
		vec3 tdelta = abs(inv);
		vec3 tnext = ((vec3(c) + max(vec3(st), vec3(0.0))) - ol) * inv;
		int axis = tmin3.x >= tmin3.y && tmin3.x >= tmin3.z ? 0 : (tmin3.y >= tmin3.z ? 1 : 2);
		float t = tn;
		int limit = int(ob.dims.x + ob.dims.y + ob.dims.z) + 3;
		for (int s = 0; s < limit; ++s) {
			if (t * vs >= best_t) {
				break;
			}
			uint row, word;
			if (voxel_set(ob, c, row, word)) {
				best_t = t * vs;
				best = i;
				best_cell = c;
				best_axis = axis;
				best_value = voxel_value(ob, c, row);
				best_dl = dl;
				break;
			}
			if (tnext.x < tnext.y && tnext.x < tnext.z) {
				axis = 0;
				t = tnext.x;
				tnext.x += tdelta.x;
				c.x += st.x;
			} else if (tnext.y < tnext.z) {
				axis = 1;
				t = tnext.y;
				tnext.y += tdelta.y;
				c.y += st.y;
			} else {
				axis = 2;
				t = tnext.z;
				tnext.z += tdelta.z;
				c.z += st.z;
			}
			if (any(lessThan(c, ivec3(0))) || any(greaterThanEqual(c, ivec3(ob.dims.xyz)))) {
				break;
			}
		}
	}
	if (best < 0) {
		return;
	}
	Object ob = objects[best];
	vec3 rel = ro + rd * best_t;  // metres from the camera
	vec4 clip = proj * vec4(rot * rel, 1.0);
	float depth = clip.z / clip.w;
	if (depth <= depth0) {
		return;  // the terrain is nearer
	}
	// Normal: the face entered, in object space, rotated to the world.
	vec3 nl = vec3(0.0);
	nl[best_axis] = best_dl[best_axis] > 0.0 ? -1.0 : 1.0;
	mat3 inv_t = mat3(ob.inv[0].xyz, ob.inv[1].xyz, ob.inv[2].xyz);
	vec3 n = normalize(inv_t * nl);
	// Velocity: the same object point at last frame's pose.
	vec3 local = (rel - vec3(ob.rot[0].w, ob.rot[1].w, ob.rot[2].w)) * inv_t;
	mat3 pr_world = transpose(mat3(ob.prev_rot[0].xyz, ob.prev_rot[1].xyz, ob.prev_rot[2].xyz));
	vec3 prev_rel = vec3(ob.prev_rot[0].w, ob.prev_rot[1].w, ob.prev_rot[2].w) + pr_world * local;
	vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
	mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
	vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (prev_rel + cam_now - cam_prev), 1.0);
	vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
	vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
	vec2 motion = prev_uv - cur_uv;

	uint mat = value_material(best_value);
	vec3 albedo = srgb_to_linear(value_rgb(best_value));
	float var = (float(hash3(best_cell * 3 + ivec3(int(ob.offs.w))) & 0xFFFFu) / 65535.0 * 2.0 - 1.0) * material_variation(mat);
	albedo = clamp(albedo * (1.0 + var), 0.0, 1.0);
	float ndl = max(dot(n, normalize(pc.sun_dir.xyz)), 0.0);
	vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, ob.up.xyz) * 0.5 + 0.5);
	bool planet = ob.up.w > 0.5;
	if (planet) {  // night, as voxel_planet_march.glsl
		float day = smoothstep(-0.12, 0.05, dot(ob.up.xyz, normalize(pc.sun_dir.xyz)));
		ndl *= day;
		ambient *= 0.15 + 0.85 * day;
	}
	bool split = (pc.flags & FLAG_SUN_SPLIT) != 0u;
	vec3 sun = pc.sun_color.rgb * ndl;
	vec3 sun_part = vec3(0.0);
	if (split) {
		sun_part = albedo * sun;
		sun = vec3(0.0);
	}
	vec4 color = vec4(albedo * (sun + ambient), 1.0);
	if (!planet && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG, as voxel_rings_march.glsl
		float dist = length(rel);
		float fog = 1.0 - exp(min(0.0, -dist * scene.data.fog_density));
		if (abs(scene.data.fog_height_density) >= 0.0001) {
			float y = cam_now.y + rel.y;
			fog = max(fog, 1.0 - exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
		}
		vec3 fog_color = scene.data.fog_light_color;
		if (scene.data.fog_sun_scatter > 0.001) {
			fog_color += pc.sun_color.rgb * pow(max(dot(rd, normalize(pc.sun_dir.xyz)), 0.0), 8.0) * scene.data.fog_sun_scatter;
		}
		color.rgb = mix(color.rgb, fog_color, fog);
		sun_part *= 1.0 - fog;
	}
	int debug_view = int(pc.sky_color.w);
	if (debug_view == DEBUG_NORMALS) {
		color = vec4(n * 0.5 + 0.5, 1.0);
	} else if (debug_view == DEBUG_DEPTH) {
		float lin = length(rel);
		color = vec4(vec3(fract(lin / 50.0) * 0.5 + 0.5 * exp(-lin / 500.0)), 1.0);
	} else if (debug_view == DEBUG_ALBEDO) {
		color = vec4(albedo, 1.0);
	} else if (debug_view == DEBUG_MOTION) {
		color = vec4(clamp(abs(motion * vec2(pc.size)) / 8.0, 0.0, 1.0), 0.0, 1.0);
	} else if (debug_view == DEBUG_RINGS) {
		color = vec4(vec3(1.0, 0.0, 1.0) * (0.5 + 0.5 * ndl), 1.0);  // objects: magenta
	} else if (debug_view == DEBUG_STEPS) {
		return;
	}
	imageStore(out_color, px, color);
	if (split) {
		imageStore(out_sun, px, vec4(sun_part, 0.0));
	}
	imageStore(out_depth, px, vec4(depth));
	imageStore(out_normal, px, vec4(n * 0.5 + 0.5, 1.0));  // a: 255, no ring level (voxel_shadow.glsl)
	imageStore(out_velocity, px, vec4(motion, 0.0, 0.0));
}
