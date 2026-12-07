#[compute]
#version 450

// The primary march (SystemDesign.md 5, pass 4; PerfAndVisuals R1-R6). One thread per pixel, 8x8
// tiles walked in Morton order (R6). Each ray walks top grid -> sector -> brick -> leaf -> voxel with
// 64-bit masks, leaving every empty node through its far face (so empty space costs one step per
// node), up to a step cap (R5). It writes, per pixel at the internal resolution:
//   color    shaded colour (or a debug view), linear HDR
//   depth    Godot device depth (reverse Z) of the hit, 0 for sky
//   normal   face normal from the last step axis, *0.5+0.5, a = 1 on hits
//   velocity Godot's motion vector: prev_uv - cur_uv with jitter removed (scene_forward_clustered)
// The composite pass (voxel_composite.glsl) writes these into Godot's colour, velocity and depth.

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
// Debug statistics: [0] sum of steps, [1] max steps, [2] rays, [3] hits,
// [4] sum over hits of the motion vector length in 1/16 internal pixels,
// [5] sum over workgroups of the group's max steps (a wave runs as long as its slowest ray), [6] groups.
layout(set = 0, binding = 5, std430) restrict buffer Stats { uint stats[]; };

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

layout(push_constant, std430) uniform Params {
	ivec4 grid;          // sectors in x, y, z; w = debug view
	vec4 origin;         // world position of voxel corner (0,0,0) in metres; w = voxel size
	vec4 sun_dir;        // towards the sun; w = step cap
	vec4 sun_color;      // w = 1 to gather stats, else 0
	vec4 sky_color;      // ambient from above; w = leaf LOD distance in voxels (FLAG_LOD)
	vec4 ground_color;   // ambient from below
	ivec2 size;          // internal resolution
	uint frame;
	uint flags;          // MarchExperiments.md switches (FLAG_*)
} pc;

#define DEBUG_SHADED 0
#define DEBUG_STEPS 1
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3
#define DEBUG_ALBEDO 4
#define DEBUG_MOTION 5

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

// Per-material colour variation (V1): +-amount of value, hashed per voxel. Material ids are the
// test world's (scripts/world, core/test_world.cpp); later a material table replaces this.
float material_variation(uint mat) {
	if (mat == 1u) return 0.08;  // grass
	if (mat == 2u) return 0.06;  // dirt
	if (mat == 3u) return 0.05;  // rock strata
	if (mat == 4u) return 0.03;  // concrete
	if (mat == 255u) return 0.0; // the packer's overflow colour stays flat
	return 0.04;
}

// Step-count heat map: black, blue, cyan, green, yellow, red, then white at the step cap.
vec3 heat(float t) {
	t = clamp(t, 0.0, 1.0);
	if (t >= 1.0) return vec3(1.0);
	const vec3 c[6] = vec3[6](vec3(0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 1.0), vec3(0.0, 1.0, 0.0), vec3(1.0, 1.0, 0.0), vec3(1.0, 0.0, 0.0));
	float x = t * 5.0;
	int i = min(int(x), 4);
	return mix(c[i], c[i + 1], x - float(i));
}

// MarchExperiments.md: switches in pc.flags. A specialised pipeline (switch S) is compiled with
// STATIC_FLAGS, STATIC_DEBUG_VIEW and STATIC_STATS defined, so the compiler drops every path that is
// off; the generic pipeline reads them from the push constants.
#ifdef STATIC_FLAGS
#define MARCH_FLAGS uint(STATIC_FLAGS)
#define MARCH_DEBUG_VIEW int(STATIC_DEBUG_VIEW)
#define MARCH_STATS (STATIC_STATS != 0)
#else
#define MARCH_FLAGS pc.flags
#define MARCH_DEBUG_VIEW pc.grid.w
#define MARCH_STATS (pc.sun_color.w > 0.5)
#endif
#define FLAG_EXPOSED 1u   // hits only where a ray crosses from air into solid
#define FLAG_COLUMN 2u    // column max-height skip (heights pyramid)
#define FLAG_LOD 4u       // non-empty leaf (and further, brick) counts as a hit past a distance
#define FLAG_ROWMAJOR 8u  // threads row-major in the 8x8 tile instead of Morton order
#define FLAG_CACHE 32u    // keep the current sector and brick nodes between steps

struct Hit {
	bool hit;
	bool inside;  // FLAG_EXPOSED gave up skipping solid: the camera is deep in the ground
	uint value;
	ivec3 cell;
	int axis;
	float t;
	uint steps;
};

// Height (voxels, exclusive) above which the column cell of `level` holding (x, z) is empty.
uint column_height(int level, ivec2 xz) {
	ivec2 w = pc.grid.xz * 4;
	uint off = 0u;
	for (int l = 0; l < level; l++) {
		off += uint(w.x * w.y);
		w = (w + 3) / 4;
	}
	ivec2 c = xz >> (4 + 2 * level);
	return heights[off + uint(c.x + c.y * w.x)];
}

// The index of a set child in the highest occupied row (y) of a 4^3 mask (child = x | y << 2 | z << 4).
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

// A colour for a whole non-empty leaf seen from far away (FLAG_LOD): its TOP voxel, so a surface leaf
// shows its grass, not the dirt under it (user, 2026-12-07). Fill leaves are one value.
uint leaf_lod_value(uvec4 b, uvec4 f, uint li) {
	if (mask_bit(f.xy, li)) {
		return f.z;
	}
	uint lidx = b.z + popc_below(b.xy & ~f.xy, li);
	uvec2 m = leaf_masks[lidx];
	return fetch_voxel(b, lidx, m, top_child(m));
}

// March in voxel units from o along d (normalised), from t0 to t1.
Hit march(vec3 o, vec3 d, float t0, float t1, uint step_cap, int entry_axis) {
	Hit h;
	h.hit = false;
	h.inside = false;
	h.value = 0u;
	h.steps = 0u;
	h.axis = entry_axis;
	h.t = t0;
	const uint flags = MARCH_FLAGS;
	float lod_leaf = ((flags & FLAG_LOD) != 0u) ? pc.sky_color.w : 1e30;
	float lod_brick = lod_leaf * 4.0;
	ivec3 dims = pc.grid.xyz * 64;
	vec3 inv_d = 1.0 / max(abs(d), vec3(1e-9)) * sign(d + vec3(1e-30));
	ivec3 cell = clamp(ivec3(floor(o + d * t0)), ivec3(0), dims - 1);
	if (entry_axis >= 0) {
		// Entered through a face of the grid: snap that axis to the boundary cell.
		cell[entry_axis] = d[entry_axis] > 0.0 ? 0 : dims[entry_axis] - 1;
	}
	// A ray that starts inside the grid may start inside solid: with FLAG_EXPOSED it skips solid
	// until it reaches air, so only faces between air and solid are ever hit.
	bool in_solid = (flags & FLAG_EXPOSED) != 0u && entry_axis < 0;
	float t = t0;
	bool cache = (flags & FLAG_CACHE) != 0u;
	// Cached nodes (FLAG_CACHE): the sector and brick the last step was in.
	ivec3 cur_sc = ivec3(-1);
	uvec4 s = uvec4(0u);
	ivec3 cur_bc = ivec3(-1);
	uint r = 0u;
	uvec4 b = uvec4(0u);
	uvec4 f = uvec4(0u);
	bool coarse = true;  // the last step left an empty sector or brick (or a column)
	// FLAG_LOD picks the level per SECTOR (3.2 m chunk), from the camera's distance to the sector's
	// centre, so LOD boundaries follow the chunk grid instead of a circle that slides with the camera.
	float sector_dist = 0.0;
	for (uint i = 0u; i < step_cap; i++) {
		h.steps = i + 1u;
		vec3 lo;
		vec3 hi;
		bool skip_column = false;
		if ((flags & FLAG_COLUMN) != 0u && !in_solid && coarse) {
			for (int level = 3; level >= 0; level--) {
				uint ch = column_height(level, cell.xz);
				if (uint(cell.y) >= ch) {
					int cs = 16 << (2 * level);
					ivec2 c0 = (cell.xz / cs) * cs;
					lo = vec3(float(c0.x), float(ch), float(c0.y));
					hi = vec3(float(c0.x + cs), float(dims.y), float(c0.y + cs));
					skip_column = true;
					break;
				}
			}
		}
		if (!skip_column) {
			int size;
			int solid_size = 1;
			uint value = 0u;
			ivec3 sc = cell >> 6;
			if (!cache || sc != cur_sc) {
				uint slot = uint(sc.x + pc.grid.x * (sc.y + pc.grid.y * sc.z));
				s = sectors[slot];
				cur_sc = sc;
				cur_bc = ivec3(-1);
			}
			sector_dist = length(vec3(sc * 64 + 32) - o);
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
					if (!cache || bc != cur_bc) {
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
						if (sector_dist > lod_brick) {
							// Far: the whole brick is one hit, coloured by the top voxel of its top leaf.
							value = leaf_lod_value(b, f, top_child(b.xy));
							size = 0;
							solid_size = 16;
						} else if (!mask_bit(b.xy, li)) {
							size = 4;
						} else if (mask_bit(f.xy, li)) {
							value = f.z;  // a full leaf of the brick's fill value: no entry
							size = 0;
							solid_size = 4;
						} else if (sector_dist > lod_leaf) {
							value = leaf_lod_value(b, f, li);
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
									solid_size = 4;  // a full leaf: skip it whole when inside solid
								}
							}
						}
					}
				}
			}
			if (size == 0) {
				if (value == 0u) {
					size = 1;  // uniform air (never stored, but safe)
					in_solid = false;
				} else if (in_solid) {
					// Still inside the ground: skip the solid node. Only faces touching air are ever
					// drawn, so from inside the terrain you see the surfaces beyond it (user, 2026-12-07).
					size = solid_size;
				} else {
					h.hit = true;
					h.value = value;
					h.cell = cell;
					h.t = t;
					return h;
				}
			} else {
				in_solid = false;
			}
			coarse = size >= 16;
			lo = vec3(cell & ~(size - 1));
			hi = lo + float(size);
		}
		// Leave the box [lo, hi) containing `cell` through its far face.
		vec3 tm = (mix(lo, hi, greaterThan(d, vec3(0.0))) - o) * inv_d;
		int axis = (tm.x < tm.y) ? ((tm.x < tm.z) ? 0 : 2) : ((tm.y < tm.z) ? 1 : 2);
		t = tm[axis];
		if (t >= t1) {
			break;
		}
		ivec3 nc = ivec3(floor(o + d * t));
		nc = clamp(nc, ivec3(lo), ivec3(hi) - 1);
		nc[axis] = d[axis] > 0.0 ? int(hi[axis]) : int(lo[axis]) - 1;
		if (nc[axis] < 0 || nc[axis] >= dims[axis]) {
			break;
		}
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
	uvec2 local = ((MARCH_FLAGS & FLAG_ROWMAJOR) != 0u) ? uvec2(lid & 7u, lid >> 3u) : morton_decode(lid);
	ivec2 px = ivec2(tile * 8u + local);
	bool inside = px.x < pc.size.x && px.y < pc.size.y;
	uint step_cap = uint(pc.sun_dir.w);
	const int debug_view = MARCH_DEBUG_VIEW;
	uint steps = 0u;
	bool hit = false;
	uint motion16 = 0u;

	if (inside) {
		mat4 proj = scene.data.projection_matrix;
		mat4 inv_proj = scene.data.inv_projection_matrix;
		mat4 inv_view = scene_mat3x4(scene.data.inv_view_matrix);
		mat4 view = scene_mat3x4(scene.data.view_matrix);

		// Ray through the pixel centre, from Godot's own (jittered) projection, so voxels and meshes
		// sample the same sub-pixel positions. Reverse Z: device depth 1 is the near plane.
		vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
		vec4 pn = inv_proj * vec4(ndc, 1.0, 1.0);
		vec4 pm = inv_proj * vec4(ndc, 0.5, 1.0);
		vec3 vn = pn.xyz / pn.w;
		vec3 vm = pm.xyz / pm.w;
		vec3 ro = (inv_view * vec4(vn, 1.0)).xyz;
		vec3 rd = normalize(mat3(inv_view) * (vm - vn));

		float vs = pc.origin.w;
		vec3 o = (ro - pc.origin.xyz) / vs;
		vec3 dims = vec3(pc.grid.xyz * 64);
		// Clip the ray to the grid box.
		vec3 inv = 1.0 / max(abs(rd), vec3(1e-9)) * sign(rd + vec3(1e-30));
		vec3 ta = (vec3(0.0) - o) * inv;
		vec3 tb = (dims - o) * inv;
		vec3 tmin3 = min(ta, tb);
		vec3 tmax3 = max(ta, tb);
		float t_enter = max(max(tmin3.x, tmin3.y), max(tmin3.z, 0.0));
		float t_exit = min(min(tmax3.x, tmax3.y), tmax3.z);
		int entry_axis = -1;
		if (t_enter > 0.0) {
			entry_axis = (tmin3.x >= tmin3.y && tmin3.x >= tmin3.z) ? 0 : ((tmin3.y >= tmin3.z) ? 1 : 2);
		}

		vec4 color = vec4(0.0);
		float depth = 0.0;
		vec4 normal_out = vec4(0.0);
		vec2 motion = vec2(0.0);
		Hit h;
		h.hit = false;
		h.inside = false;
		h.steps = 0u;
		if (t_enter < t_exit) {
			h = march(o, rd, t_enter, t_exit, step_cap, entry_axis);
		}
		steps = h.steps;
		hit = h.hit;

		if (h.hit) {
			int axis = max(h.axis, 0);
			vec3 n = vec3(0.0);
			n[axis] = rd[axis] > 0.0 ? -1.0 : 1.0;
			vec3 world = pc.origin.xyz + (o + rd * h.t) * vs;

			vec4 clip = proj * view * vec4(world, 1.0);
			depth = clip.z / clip.w;
			mat4 prev_view = scene_mat3x4(scene.prev_data.view_matrix);
			vec4 prev_clip = scene.prev_data.projection_matrix * prev_view * vec4(world, 1.0);
			vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
			vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
			motion = prev_uv - cur_uv;
			motion16 = uint(min(length(motion * vec2(pc.size)) * 16.0, 65535.0));

			uint mat = value_material(h.value);
			vec3 albedo = srgb_to_linear(value_rgb(h.value));
			float var = (float(hash3(h.cell) & 0xFFFFu) / 65535.0 * 2.0 - 1.0) * material_variation(mat);
			albedo = clamp(albedo * (1.0 + var), 0.0, 1.0);
			float ndl = max(dot(n, normalize(pc.sun_dir.xyz)), 0.0);
			vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, n.y * 0.5 + 0.5);
			color = vec4(albedo * (pc.sun_color.rgb * ndl + ambient), 1.0);
			if (h.inside) {
				color.rgb = albedo * 0.12;
			}
			normal_out = vec4(n * 0.5 + 0.5, 1.0);

			if (debug_view == DEBUG_NORMALS) {
				color = vec4(n * 0.5 + 0.5, 1.0);
			} else if (debug_view == DEBUG_DEPTH) {
				float lin = length(world - ro);
				color = vec4(vec3(fract(lin / 10.0) * 0.5 + 0.5 * exp(-lin / 100.0)), 1.0);
			} else if (debug_view == DEBUG_ALBEDO) {
				color = vec4(albedo, 1.0);
			} else if (debug_view == DEBUG_MOTION) {
				// Motion in internal pixels: red/green = +x/+y up to 8 px, blue = jitter only.
				vec2 mpx = motion * vec2(pc.size);
				color = vec4(clamp(abs(mpx) / 8.0, 0.0, 1.0), length(scene.data.taa_jitter * vec2(pc.size)) > 0.01 ? 0.5 : 0.0, 1.0);
			}
		}
		if (debug_view == DEBUG_STEPS) {
			color = vec4(heat(float(steps) / float(max(step_cap, 1u))), 1.0);
			if (!h.hit) {
				// Sky pixels too, so a miss that used the whole step cap shows (R5). A tiny depth
				// keeps the composite from discarding them.
				depth = 1e-7;
			}
		}

		imageStore(out_color, px, color);
		imageStore(out_depth, px, vec4(depth));
		imageStore(out_normal, px, normal_out);
		imageStore(out_velocity, px, vec4(motion, 0.0, 0.0));
	}

	if (MARCH_STATS) {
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
