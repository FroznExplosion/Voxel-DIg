#[compute]
#version 450

// The primary march over the LOD rings (Docs/Phase1Plan.md step 2; SystemDesign.md 4; R10-R12).
// Ring L is a cube of 16^3 sectors of 2^L level-0 (5 cm) voxels in toroidal slots; the march uses the
// finest ring whose render window holds the point, so near the camera it walks 5 cm voxels and far
// away 6.4 m ones. Positions are camera-relative floats in level-0 voxels; cells are absolute ints at
// their ring's level. Same per-node walk as voxel_march.glsl (exposed faces only, column height skip,
// node cache), and the same outputs for the composite pass.

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "scene_data.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict writeonly image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict buffer Stats { uint stats[]; };
// The sun's part, apart from out_color, while FLAG_SUN_SPLIT is set (voxel_shadow.glsl adds it).
layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D out_sun;

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

// Ring render windows (gpu_layout.h buffer 7): [lo, hi) in absolute sector coordinates of the ring.
struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

layout(push_constant, std430) uniform Params {
	ivec4 cam;           // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;       // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 sun_dir;        // towards the sun; w = step cap
	vec4 sun_color;      // w = 1 to gather stats
	vec4 sky_color;      // ambient from above; w = debug view
	vec4 ground_color;   // ambient from below; w = ring boundary jitter (sectors, R17)
	ivec2 size;
	uint frame;
	uint flags;          // bit 0: ring edge dither (R17); bit 1: FLAG_SUN_SPLIT
} pc;

#define FLAG_SUN_SPLIT 2u  // the direct sun goes to out_sun, not into out_color

#define DEBUG_SHADED 0
#define DEBUG_STEPS 1
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3
#define DEBUG_ALBEDO 4
#define DEBUG_MOTION 5
#define DEBUG_RINGS 6

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u  // heights_layout(16, 16).total: 64^2 + 16^2 + 4^2 + 1

shared uint s_steps;
shared uint s_max;
shared uint s_hits;
shared uint s_motion;

uvec2 morton_decode(uint i) {
	uint x = (i & 1u) | ((i >> 1u) & 2u) | ((i >> 2u) & 4u);
	uint y = ((i >> 1u) & 1u) | ((i >> 2u) & 2u) | ((i >> 3u) & 4u);
	return uvec2(x, y);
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
	if (mat == 1u) return 0.08;  // grass
	if (mat == 2u) return 0.06;  // dirt
	if (mat == 3u) return 0.05;  // rock
	if (mat == 8u) return 0.02;  // snow
	if (mat == 255u) return 0.0;
	return 0.04;
}

vec3 heat(float t) {
	t = clamp(t, 0.0, 1.0);
	if (t >= 1.0) return vec3(1.0);
	const vec3 c[6] = vec3[6](vec3(0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 1.0), vec3(0.0, 1.0, 0.0), vec3(1.0, 1.0, 0.0), vec3(1.0, 0.0, 0.0));
	float x = t * 5.0;
	int i = min(int(x), 4);
	return mix(c[i], c[i + 1], x - float(i));
}

// Camera cell at ring level L: q = floor(cam / 2^L), r = cam - q * 2^L (0..2^L-1).
ivec3 cam_q(int L) {
	return pc.cam.xyz >> L;
}

ivec3 cam_r(int L) {
	return pc.cam.xyz - ((pc.cam.xyz >> L) << L);
}

// The level-L cell holding camera-relative position p (level-0 voxels).
ivec3 cell_at(int L, vec3 p) {
	return cam_q(L) + ivec3(floor((p + vec3(cam_r(L))) / float(1 << L)));
}

bool in_window(int L, ivec3 cell, int shrink) {
	ivec3 sc = cell >> 6;
	return all(greaterThanEqual(sc, rings[L].lo.xyz + shrink)) && all(lessThan(sc, rings[L].hi.xyz - shrink));
}

// Max-height pyramid of ring L (gpu_layout.h buffer 6), absolute heights in ring-L voxels.
int column_height(int L, int level, ivec2 xz) {
	uint base = uint(L) * HEIGHTS_PER_RING;
	if (level == 0) return int(heights[base + uint((xz.x >> 4) & 63) + 64u * uint((xz.y >> 4) & 63)]);
	if (level == 1) return int(heights[base + 4096u + uint((xz.x >> 6) & 15) + 16u * uint((xz.y >> 6) & 15)]);
	if (level == 2) return int(heights[base + 4352u + uint((xz.x >> 8) & 3) + 4u * uint((xz.y >> 8) & 3)]);
	return int(heights[base + 4368u]);
}

uint top_child(uvec2 m) {
	for (int y = 3; y >= 0; y--) {
		uvec2 row = m & (uvec2(0x000F000Fu) << uint(4 * y));
		if (row.x != 0u) {
			return uint(findLSB(row.x));
		}
		if (row.y != 0u) {
			return 32u + uint(findLSB(row.y));
		}
	}
	return 0u;
}

struct Hit {
	bool hit;
	uint value;
	ivec3 cell;
	int level;
	int axis;
	float t;
	uint steps;
};

Hit march(vec3 o, vec3 d, uint step_cap, int jitter) {
	Hit h;
	h.hit = false;
	h.value = 0u;
	h.steps = 0u;
	h.axis = 1;
	h.t = 0.0;
	h.level = 0;
	int nrings = pc.cam.w;
	vec3 inv_d = 1.0 / max(abs(d), vec3(1e-9)) * sign(d + vec3(1e-30));
	// The finest ring holding the ray origin (a jittered shrink of each window hides ring lines, R17).
	int L = 0;
	ivec3 cell = cell_at(0, o);
	while (L < nrings && !in_window(L, cell, L + 1 < nrings ? jitter : 0)) {
		L++;
		cell = cell_at(L, o);
	}
	if (L >= nrings) {
		return h;
	}
	h.level = L;
	bool in_solid = true;  // until the first empty node: only faces between air and solid are hit
	float t = 0.0;
	ivec3 cur_sc = ivec3(0x7FFFFFFF);
	uvec4 s = uvec4(0u);
	ivec3 cur_bc = ivec3(0x7FFFFFFF);
	uint r = 0u;
	uvec4 b = uvec4(0u);
	uvec4 f = uvec4(0u);
	bool coarse = true;
	for (uint i = 0u; i < step_cap; i++) {
		h.steps = i + 1u;
		// Left this ring's window: go to the next coarser ring that holds the cell.
		if (!in_window(L, cell, L + 1 < nrings ? jitter : 0)) {
			do {
				L++;
				cell = cell >> 1;
			} while (L < nrings && !in_window(L, cell, L + 1 < nrings ? jitter : 0));
			if (L >= nrings) {
				break;
			}
			cur_sc = ivec3(0x7FFFFFFF);
			cur_bc = ivec3(0x7FFFFFFF);
			coarse = true;
		}
		int sz = 1 << L;
		ivec3 q = cam_q(L);
		ivec3 rr = cam_r(L);
		ivec3 wlo = rings[L].lo.xyz * 64;  // window in ring-L cells
		ivec3 whi = rings[L].hi.xyz * 64;
		ivec3 blo;  // the box to leave, in ring-L cells [blo, bhi)
		ivec3 bhi;
		bool skip = false;
		if (!in_solid && coarse) {
			for (int lv = 3; lv >= 0; lv--) {
				int ch = column_height(L, lv, cell.xz);
				if (cell.y >= ch) {
					int cs = 16 << (2 * lv);
					ivec2 c0 = (cell.xz >> (4 + 2 * lv)) << (4 + 2 * lv);
					blo = ivec3(c0.x, ch, c0.y);
					bhi = ivec3(c0.x + cs, whi.y, c0.y + cs);
					blo = max(blo, wlo);  // never skip past this ring's window: a coarser ring
					bhi = min(bhi, whi);  // may hold ground there
					skip = true;
					break;
				}
			}
		}
		if (!skip) {
			int size;
			int solid_size = 1;
			uint value = 0u;
			ivec3 sc = cell >> 6;
			if (sc != cur_sc) {
				uint slot = uint(L) * SLOTS_PER_RING + uint(sc.x & 15) + 16u * (uint(sc.y & 15) + 16u * uint(sc.z & 15));
				s = sectors[slot];
				cur_sc = sc;
				cur_bc = ivec3(0x7FFFFFFF);
			}
			if (s.w == 0u) {
				size = 64;
			} else if ((s.w & UNIFORM_FLAG) != 0u) {
				value = s.w & VALUE_MASK;
				size = 0;
				solid_size = 64;
			} else {
				uint bi = child_index(uvec3((cell >> 4) & 3));
				if (!mask_bit(s.xy, bi)) {
					size = 16;
				} else {
					ivec3 bc = cell >> 4;
					if (bc != cur_bc) {
						r = refs[s.z + popc_below(s.xy, bi)];
						if ((r & UNIFORM_FLAG) == 0u) {
							b = bricks[2u * r];
							f = bricks[2u * r + 1u];
						}
						cur_bc = bc;
					}
					if ((r & UNIFORM_FLAG) != 0u) {
						value = r & VALUE_MASK;
						size = 0;
						solid_size = 16;
					} else {
						uint li = child_index(uvec3((cell >> 2) & 3));
						if (!mask_bit(b.xy, li)) {
							size = 4;
						} else if (mask_bit(f.xy, li)) {
							value = f.z;
							size = 0;
							solid_size = 4;
						} else {
							uint lidx = b.z + popc_below(b.xy & ~f.xy, li);
							uvec2 m = leaf_masks[lidx];
							uint vi = child_index(uvec3(cell & 3));
							if (!mask_bit(m, vi)) {
								size = 1;
							} else {
								value = fetch_voxel(b, lidx, m, vi);
								size = 0;
								if (all(equal(m, uvec2(0xFFFFFFFFu)))) {
									solid_size = 4;
								}
							}
						}
					}
				}
			}
			if (size == 0) {
				if (value == 0u) {
					size = 1;
					in_solid = false;
				} else if (in_solid) {
					size = solid_size;
				} else {
					h.hit = true;
					h.value = value;
					h.cell = cell;
					h.level = L;
					h.t = t;
					return h;
				}
			} else {
				in_solid = false;
			}
			coarse = size >= 16;
			blo = cell & ~(size - 1);
			bhi = blo + size;
		}
		// Leave the box through its far face. Box corners as camera-relative level-0 floats.
		vec3 lo0 = vec3((blo - q) * sz - rr);
		vec3 hi0 = vec3((bhi - q) * sz - rr);
		vec3 tm = (mix(lo0, hi0, greaterThan(d, vec3(0.0))) - o) * inv_d;
		int axis = (tm.x < tm.y) ? ((tm.x < tm.z) ? 0 : 2) : ((tm.y < tm.z) ? 1 : 2);
		t = max(t, tm[axis]);
		ivec3 nc = cell_at(L, o + d * t);
		nc = clamp(nc, blo, bhi - 1);
		nc[axis] = d[axis] > 0.0 ? bhi[axis] : blo[axis] - 1;
		cell = nc;
		h.axis = axis;
	}
	h.t = t;
	return h;
}

void main() {
	uint lid = gl_LocalInvocationIndex;
	if (lid == 0u) {
		s_steps = 0u;
		s_max = 0u;
		s_hits = 0u;
		s_motion = 0u;
	}
	barrier();

	uint tiles_x = (uint(pc.size.x) + 7u) / 8u;
	uvec2 tile = uvec2(gl_WorkGroupID.x % tiles_x, gl_WorkGroupID.x / tiles_x);
	ivec2 px = ivec2(tile * 8u + morton_decode(lid));
	bool inside = px.x < pc.size.x && px.y < pc.size.y;
	uint step_cap = uint(pc.sun_dir.w);
	int debug_view = int(pc.sky_color.w);
	bool gather = pc.sun_color.w > 0.5;
	uint steps = 0u;
	bool hit = false;
	uint motion16 = 0u;

	if (inside) {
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
		float vs = pc.cam_frac.w;
		vec3 o = pc.cam_frac.xyz + (inv_rot * vn) / vs;  // the near-plane point, level-0 voxels

		// R17 (setting ring_edge, flags bit 0): each pixel switches rings a little early or late (0 or
		// 1 sector), resolved by TAA. Off: a hard edge.
		int jitter = (pc.flags & 1u) != 0u ? int((hash3(ivec3(px, int(pc.frame & 7u))) & 1u)) : 0;
		Hit h = march(o, rd, step_cap, jitter);
		steps = h.steps;
		hit = h.hit;

		vec4 color = vec4(0.0);
		bool split = (pc.flags & FLAG_SUN_SPLIT) != 0u;
		vec3 sun_part = vec3(0.0);
		float depth = 0.0;
		vec4 normal_out = vec4(0.0);
		vec2 motion = vec2(0.0);
		if (h.hit) {
			vec3 n = vec3(0.0);
			n[h.axis] = rd[h.axis] > 0.0 ? -1.0 : 1.0;
			vec3 rel = (o + rd * h.t - pc.cam_frac.xyz) * vs;  // metres from the camera
			vec4 clip = proj * vec4(rot * rel, 1.0);
			depth = clip.z / clip.w;
			vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
			vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
			mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
			vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam_now - cam_prev), 1.0);
			vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
			vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
			motion = prev_uv - cur_uv;
			motion16 = uint(min(length(motion * vec2(pc.size)) * 16.0, 65535.0));

			uint mat = value_material(h.value);
			vec3 albedo = srgb_to_linear(value_rgb(h.value));
			float var = (float(hash3(h.cell * 3 + h.level) & 0xFFFFu) / 65535.0 * 2.0 - 1.0) * material_variation(mat);
			albedo = clamp(albedo * (1.0 + var), 0.0, 1.0);
			float ndl = max(dot(n, normalize(pc.sun_dir.xyz)), 0.0);
			vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, n.y * 0.5 + 0.5);
			vec3 sun = pc.sun_color.rgb * ndl;
			if (split) {
				sun_part = albedo * sun;
				sun = vec3(0.0);
			}
			color = vec4(albedo * (sun + ambient), 1.0);
			normal_out = vec4(n * 0.5 + 0.5, 1.0);
			// Fog and haze (V4): Godot's own Environment fog, from its scene data and with its formula
			// (scene_forward_clustered.glsl fog_process: exponential distance fog, height fog, sun
			// scatter), so voxels, Godot's meshes and the sky fade together and the edge of the last
			// ring dissolves into the horizon. Godot does not fog our pixels itself: they are
			// composited after its mesh shading.
			if ((scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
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
				color = vec4(heat(float(h.level) / float(max(pc.cam.w - 1, 1))) * (0.5 + 0.5 * ndl), 1.0);
			}
		}
		if (debug_view == DEBUG_STEPS) {
			color = vec4(heat(float(steps) / float(max(step_cap, 1u))), 1.0);
			if (!h.hit) {
				depth = 1e-7;
			}
		}
		imageStore(out_color, px, color);
		if (split) {
			imageStore(out_sun, px, vec4(sun_part, 0.0));
		}
		imageStore(out_depth, px, vec4(depth));
		imageStore(out_normal, px, normal_out);
		imageStore(out_velocity, px, vec4(motion, 0.0, 0.0));
	}

	if (gather) {
		if (inside) {
			atomicAdd(s_steps, steps);
			atomicMax(s_max, steps);
			atomicAdd(s_hits, hit ? 1u : 0u);
			atomicAdd(s_motion, motion16);
		}
		barrier();
		if (lid == 0u) {
			atomicAdd(stats[0], s_steps);
			atomicMax(stats[1], s_max);
			atomicAdd(stats[2], uint(min(pc.size.x - int(tile.x * 8u), 8) * min(pc.size.y - int(tile.y * 8u), 8)));
			atomicAdd(stats[3], s_hits);
			atomicAdd(stats[4], s_motion);
			atomicAdd(stats[5], s_max);
			atomicAdd(stats[6], 1u);
		}
	}
}
