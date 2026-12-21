#[compute]
#version 450

// The march over the LOD rings on the planet (Docs/PlanetPlan.md section 5): voxel_rings_march.glsl
// with curved cells. The rings are the grid of one cube face (pc.flags bits 8-10; core/planet.h): a
// cell is a box in grid coordinates (a, y, b), but in the world its sides are planes through the
// planet's centre (a or b constant) and spheres (y constant). The ray is straight in the world (metres,
// planet-centred); a box is left at the nearest of its four plane and two sphere crossings, each worked
// out from the camera's own grid position (differences of grid coordinates, so the float error stays
// a small fraction of a voxel at 2 km from the centre). The next cell is the exit point's grid cell.
// Misses write depth -t (where the ray left the rings): the planet pass traces the far land from there.

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "planet.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict writeonly image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict buffer Stats { uint stats[]; };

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
	uint flags;          // bit 0: ring edge dither (R17)
} pc;

#define DEBUG_SHADED 0
#define DEBUG_STEPS 1
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3
#define DEBUG_ALBEDO 4
#define DEBUG_MOTION 5
#define DEBUG_RINGS 6
#define DEBUG_SEAMS 7  // the planet's face edges: voxels past the home face's edge tinted, the edge row white

#define SLOTS_PER_RING 4096u
// Room over the rings' highest voxel for the planet pass's map (bilinear over 3.5 m texels can stand a
// little over the voxels it was made from).
#define TOP_MARGIN_M 8.0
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

// The ray, as the planet's grid sees it (planet.glslinc). All in metres, planet-centred.
struct PRay {
	vec3 o;          // the camera
	vec3 d;          // unit direction
	float oN;        // o . N (the face's normal)
	float dN, dU, dV;
	float od;        // o . d
	float r_cam;     // |o| = R0 + y_cam * voxel
	// Along a straight ray a face coordinate x = (oU + t dU) / (oN + t dN) only ever grows or only
	// shrinks (the sign of dU oN - oU dN): a box is left through one a side and one b side at most.
	int sa, sb;      // +1: a (b) grows along the ray
	float ka, kb;    // dU - x_cam dN, dV - x_cam' dN: how fast the ray leaves the camera's a (b) plane
	float xa_cam, xb_cam;  // the camera's warped face coordinates (oU / oN, oV / oN)
	float cos_ta, cos_tb;  // cos(THETA t) at the camera, for warp_diff
};

int g_face;

// The level-0 grid coordinate of the camera along an axis: its cell plus its fraction.
float cam_g(int axis) {
	return float(pc.cam[axis]) + pc.cam_frac[axis];
}

// Where the ray crosses the plane of level-0 coordinate A on grid axis 0 (a) or 2 (b); 1e30 if never.
// The plane is p.U = x_A p.N: t = -oN (x_cam - x_A) / (dU - x_A dN). Both differences are taken apart
// so neither loses its digits: x_cam - x_A (the camera's warped face coordinate less the plane's) from
// tan(u) - tan(v) = sin(u - v) / (cos u cos v), u - v from the grid difference; and the denominator as
// k + (x_cam - x_A) dN with k = dU - x_cam dN worked out once a ray. Taken directly, dU - x_A dN for a
// ray near the camera's own plane is two numbers ~0.7 apart by ~1e-5: a crossing a voxel off (a line
// through the view, on that plane).
float plane_t(PRay r, int axis, int A) {
	float ca = cos(PL_THETA * float(A) / PL_FACE_HALF);
	float dt = (float(pc.cam[axis] - A) + pc.cam_frac[axis]) / PL_FACE_HALF;
	float diff = sin(PL_THETA * dt) / ((axis == 0 ? r.cos_ta : r.cos_tb) * ca * PL_TAN_THETA);  // x_cam - x_A
	float den = (axis == 0 ? r.ka : r.kb) + diff * r.dN;
	if (abs(den) < 1e-12) {
		return 1e30;
	}
	return -r.oN * diff / den;
}

// The ray against the sphere of level-0 radial coordinate Y: both roots (stable form), or 1e30s.
vec2 sphere_t(PRay r, int Y) {
	float dy = (float(pc.cam[1] - Y) + pc.cam_frac[1]) * PL_VOXEL_M;  // |o| - rho, exactly
	float rho = r.r_cam - dy;
	float c = dy * (r.r_cam + rho);  // |o|^2 - rho^2
	float disc = r.od * r.od - c;
	if (disc < 0.0) {
		return vec2(1e30);
	}
	float q = -(r.od + (r.od >= 0.0 ? 1.0 : -1.0) * sqrt(disc));
	float t1 = q;
	float t2 = abs(q) > 1e-20 ? c / q : 1e30;
	return vec2(min(t1, t2), max(t1, t2));
}

// The ring-L cell of the ray's point at t, worked out from the camera's own grid position: each axis as
// the camera's coordinate plus how far the ray has moved along it, that difference taken directly (no
// world position: at 2 km from the centre a float32 point is ~0.002 voxel off sideways, and a ray
// crossing a plane at a shallow angle then lands in the next column up to ~10 cm early or late along
// itself, not where plane_t says: a voxel met through its side, lines through the view).
//   a: x(t) - x_cam = t k / (oN + t dN), then atan(T x) - atan(T x_cam) = atan(T dx / (1 + T^2 x x_cam));
//   y: |p| - |o| = (2 t o.d + t^2) / (|p| + |o|).
// Axis `skip` is left 0 (the caller sets it).
ivec3 cell_at_t(int L, PRay r, float t, int skip) {
	ivec3 c = ivec3(0);
	float den = r.oN + t * r.dN;
	for (int axis = 0; axis < 3; axis += 2) {
		if (axis == skip) {
			continue;
		}
		float xc = axis == 0 ? r.xa_cam : r.xb_cam;
		float dx = t * (axis == 0 ? r.ka : r.kb) / den;
		float du = atan(PL_TAN_THETA * dx / (1.0 + PL_TAN_THETA * PL_TAN_THETA * xc * (xc + dx))) / PL_THETA;
		float w = pc.cam_frac[axis] + du * PL_FACE_HALF;
		c[axis] = (pc.cam[axis] + int(floor(w))) >> L;
	}
	if (skip != 1) {
		float q = t * (2.0 * r.od + t);
		float dr = q / (sqrt(max(r.r_cam * r.r_cam + q, 0.0)) + r.r_cam);
		float w = pc.cam_frac[1] + dr / PL_VOXEL_M;
		c[1] = (pc.cam[1] + int(floor(w))) >> L;
	}
	return c;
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
	int side;  // +1: the ray crossed into the cell going up the axis (through its low side); -1: down
	float t;   // metres along the ray
	uint steps;
};

// The march from t_start; it stops past t_end (the ray has left the sphere over all the rings' ground).
// started_out: t_start was outside every ring (or behind the face), the march never began.
Hit march(PRay ray, float t_start, float t_end, uint step_cap, int jitter, out bool started_out) {
	started_out = true;
	Hit h;
	h.hit = false;
	h.value = 0u;
	h.steps = 0u;
	h.axis = 1;
	h.side = -1;
	h.t = t_start;
	h.level = 0;
	int nrings = pc.cam.w;
	float t = t_start;
	vec3 p0 = ray.o + ray.d * t;
	if (dot(p0, PL_N[g_face]) <= 1.0) {
		return h;  // behind the face: no grid here
	}
	int L = 0;
	ivec3 cell0 = cell_at_t(0, ray, t, -1);
	ivec3 cell = cell0;
	while (L < nrings && !in_window(L, cell, L + 1 < nrings ? jitter : 0)) {
		L++;
		cell = cell0 >> L;
	}
	if (L >= nrings) {
		return h;
	}
	started_out = false;
	h.level = L;
	bool in_solid = true;
	ivec3 cur_sc = ivec3(0x7FFFFFFF);
	uvec4 s = uvec4(0u);
	ivec3 cur_bc = ivec3(0x7FFFFFFF);
	uint r = 0u;
	uvec4 b = uvec4(0u);
	uvec4 f = uvec4(0u);
	bool coarse = true;
	// The crossings last worked out, by their level-0 coordinate: stepping one cell changes one side
	// of the box, so most of the four curved crossings are the previous step's (each costs a tan, a
	// sin and a cos, or a sqrt).
	int ka = 0x7FFFFFFF, kb = 0x7FFFFFFF;
	float ca = 0.0, cb = 0.0;
	int ky0 = 0x7FFFFFFF, ky1 = 0x7FFFFFFF;
	vec2 cy0 = vec2(0.0), cy1 = vec2(0.0);
	for (uint i = 0u; i < step_cap; i++) {
		h.steps = i + 1u;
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
		ivec3 wlo = rings[L].lo.xyz * 64;
		ivec3 whi = rings[L].hi.xyz * 64;
		ivec3 blo;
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
					blo = max(blo, wlo);
					bhi = min(bhi, whi);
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
		// Leave the box [blo, bhi) (ring-L cells) through the nearest of its six curved sides.
		int axis = 1;
		int side = 1;
		float t_exit = 1e30;
		int A = (ray.sa > 0 ? bhi.x : blo.x) << L;
		if (A != ka) {
			ka = A;
			ca = plane_t(ray, 0, A);
		}
		// A side the ray moves towards, worked out a hair behind it (rounding where the ray passes along
		// an edge of the box and two sides tie), is left now. Skipping it left the ray in the wrong
		// cell: light dashes along voxel edges. Not further behind: a ray whose way along a slows to
		// nothing before the next plane never meets it, and its "crossing" is behind the camera (a
		// streak in the sky, along the camera's own plane). A side the ray moves away from is never
		// tested.
		float eps = 0.002 + 1e-4 * t;
		if (ca > t - eps && max(ca, t) < t_exit) {
			t_exit = max(ca, t);
			axis = 0;
			side = ray.sa;
		}
		int B = (ray.sb > 0 ? bhi.z : blo.z) << L;
		if (B != kb) {
			kb = B;
			cb = plane_t(ray, 2, B);
		}
		if (cb > t - eps && max(cb, t) < t_exit) {
			t_exit = max(cb, t);
			axis = 2;
			side = ray.sb;
		}
		int Yo = bhi.y << L, Yi = blo.y << L;
		vec2 so = Yo == ky0 ? cy0 : Yo == ky1 ? cy1 : sphere_t(ray, Yo);
		vec2 si = Yi == ky0 ? cy0 : Yi == ky1 ? cy1 : sphere_t(ray, Yi);
		ky0 = Yo;
		cy0 = so;
		ky1 = Yi;
		cy1 = si;
		// The same for the spheres, each only the way the ray goes at t: the outer sphere's far root while
		// it goes up (o.d + t > 0), the inner sphere's near root while it goes down. Near the tangent
		// both roots are ~t: allowed both ways, a grazing ray stepped down and up again to the step cap.
		bool inward = ray.od + t < 0.0;
		if ((so.y > t || (!inward && so.y > t - eps)) && max(so.y, t) < t_exit) {
			t_exit = max(so.y, t);
			axis = 1;
			side = 1;
		}
		if ((si.x > t || (inward && si.x > t - eps)) && max(si.x, t) < t_exit) {
			t_exit = max(si.x, t);
			axis = 1;
			side = -1;
		}
		if (t_exit >= 1e29) {
			break;
		}
		t = t_exit;
		if (t > t_end) {
			break;  // above every ring's ground from here on: the planet pass goes on from t
		}
		ivec3 nc;
		if (all(equal(bhi - blo, ivec3(1)))) {
			nc = cell;  // a single cell: only the exit axis changes
		} else {
			nc = cell_at_t(L, ray, t, axis);
			nc = clamp(nc, blo, bhi - 1);
			// Never back along an axis: a and b only go one way along a ray, y the way it goes at t.
			// Worked out a hair behind (it and the crossings are separate sums), the cell went back,
			// that side was again a hair behind and left at once: back and forth to the step cap.
			if (axis != 0) {
				nc.x = ray.sa > 0 ? max(nc.x, cell.x) : min(nc.x, cell.x);
			}
			if (axis != 2) {
				nc.z = ray.sb > 0 ? max(nc.z, cell.z) : min(nc.z, cell.z);
			}
			if (axis != 1) {
				nc.y = ray.od + t < 0.0 ? min(nc.y, cell.y) : max(nc.y, cell.y);
			}
		}
		nc[axis] = side > 0 ? bhi[axis] : blo[axis] - 1;
		cell = nc;
		h.axis = axis;
		h.side = side;
	}
	h.t = t;
	return h;
}

// The world normal of the side the ray came in through: the cell's low side on `axis` when side > 0.
vec3 hit_normal(Hit h, vec3 p) {
	int L = h.level;
	if (h.axis == 1) {
		return normalize(p) * (h.side > 0 ? -1.0 : 1.0);
	}
	int A = (h.side > 0 ? h.cell[h.axis] : h.cell[h.axis] + 1) << L;
	float xa = pl_warp(float(A) / PL_FACE_HALF);
	vec3 m = normalize((h.axis == 0 ? PL_U[g_face] : PL_V[g_face]) - xa * PL_N[g_face]);
	return m * (h.side > 0 ? -1.0 : 1.0);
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
		g_face = int((pc.flags >> 8u) & 7u);
		vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
		PRay ray;
		ray.o = cam_now;
		ray.d = rd;
		ray.oN = dot(cam_now, PL_N[g_face]);
		ray.dN = dot(rd, PL_N[g_face]);
		ray.dU = dot(rd, PL_U[g_face]);
		ray.dV = dot(rd, PL_V[g_face]);
		ray.od = dot(cam_now, rd);
		ray.r_cam = PL_R0_M + cam_g(1) * PL_VOXEL_M;
		float oU = dot(cam_now, PL_U[g_face]), oV = dot(cam_now, PL_V[g_face]);
		// x = (oU + t dU) / (oN + t dN): dx/dt = oN k / (oN + t dN)^2, so k's sign is a's way.
		ray.xa_cam = oU / ray.oN;
		ray.xb_cam = oV / ray.oN;
		ray.ka = ray.dU - ray.xa_cam * ray.dN;
		ray.kb = ray.dV - ray.xb_cam * ray.dN;
		ray.sa = ray.ka >= 0.0 ? 1 : -1;
		ray.sb = ray.kb >= 0.0 ? 1 : -1;
		ray.cos_ta = cos(PL_THETA * cam_g(0) / PL_FACE_HALF);
		ray.cos_tb = cos(PL_THETA * cam_g(2) / PL_FACE_HALF);
		float t_near = length(vn);

		// R17 (setting ring_edge, flags bit 0): each pixel switches rings a little early or late (0 or
		// 1 sector), resolved by TAA. Off: a hard edge.
		int jitter = (pc.flags & 1u) != 0u ? int((hash3(ivec3(px, int(pc.frame & 7u))) & 1u)) : 0;
		// The sphere over the highest ground any ring holds (each ring's whole-ring column maximum,
		// edits included), with room for the far map's coarser ground: no voxel is outside it, and the
		// planet pass's map is under it wherever the rings are. A ray that misses it never marches; one
		// that leaves it stops there.
		int ytop = -0x3FFFFFFF;
		for (int L = 0; L < pc.cam.w; L++) {
			ytop = max(ytop, column_height(L, 3, ivec2(0)) << L);
		}
		float dy_top = (cam_g(1) - float(ytop)) * PL_VOXEL_M - TOP_MARGIN_M;  // |o| - R_top
		float c_top = dy_top * (2.0 * ray.r_cam - dy_top);                     // |o|^2 - R_top^2
		float disc_top = ray.od * ray.od - c_top;
		float t_start = t_near, t_end = 1e30;
		bool skip = false;
		if (disc_top < 0.0) {
			skip = c_top > 0.0;  // outside and missing it (inside: cannot happen but for rounding)
		} else {
			float q = -(ray.od + (ray.od >= 0.0 ? 1.0 : -1.0) * sqrt(disc_top));
			float r1 = q, r2 = abs(q) > 1e-20 ? c_top / q : 1e30;
			float t0 = min(r1, r2), t1 = max(r1, r2);
			if (t1 <= t_near) {
				skip = true;  // behind the camera, or left before the near plane
			} else {
				t_start = max(t_near, t0);
				t_end = t1;
			}
		}
		Hit h;
		bool started_out = true;
		if (skip) {
			h.hit = false;
			h.steps = 0u;
			h.t = t_near;
		} else {
			h = march(ray, t_start, t_end, step_cap, jitter, started_out);
		}
		if (!h.hit && started_out) {
			// Never inside a ring past t_start: the part before it is over every ring's ground, so the
			// planet pass can trace the whole ray (the ground beyond the rings may be on it).
			h.t = t_near;
		}
		steps = h.steps;
		hit = h.hit;

		vec4 color = vec4(0.0);
		float depth = 0.0;
		vec4 normal_out = vec4(0.0);
		vec2 motion = vec2(0.0);
		if (h.hit) {
			vec3 rel = rd * h.t;  // metres from the camera
			vec3 n = hit_normal(h, cam_now + rel);
			vec3 up = normalize(cam_now + rel);
			vec4 clip = proj * vec4(rot * rel, 1.0);
			depth = clip.z / clip.w;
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
			vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, up) * 0.5 + 0.5);
			// Night: the sun under the horizon here (the planet's shadow), the sky's light with it.
			float day = smoothstep(-0.12, 0.05, dot(up, normalize(pc.sun_dir.xyz)));
			ndl *= day;
			ambient *= 0.15 + 0.85 * day;
			color = vec4(albedo * (pc.sun_color.rgb * ndl + ambient), 1.0);
			normal_out = vec4(n * 0.5 + 0.5, 1.0);
			// Haze: the planet pass (voxel_planet.glsl), along the ray through the atmosphere.
			if (debug_view == DEBUG_NORMALS) {
				color = vec4(n * 0.5 + 0.5, 1.0);
			} else if (debug_view == DEBUG_DEPTH) {
				float lin = length(rel);
				color = vec4(vec3(fract(lin / 50.0) * 0.5 + 0.5 * exp(-lin / 500.0)), 1.0);
			} else if (debug_view == DEBUG_ALBEDO) {
				color = vec4(albedo, 1.0);
			} else if (debug_view == DEBUG_MOTION) {
				color = vec4(clamp(abs(motion * vec2(pc.size)) / 8.0, 0.0, 1.0), 0.0, 1.0);
			} else if (debug_view == DEBUG_SEAMS) {
				// The hit cell's level-0 extent against the face's edge at +-FACE_HALF.
				int L = h.level;
				ivec2 lo = h.cell.xz << L, hi = lo + (1 << L);
				const int E = int(PL_FACE_HALF);
				bool past = any(greaterThanEqual(lo, ivec2(E))) || any(lessThan(hi, ivec2(-E + 1)));
				bool edge = any(equal(lo, ivec2(E))) || any(equal(hi, ivec2(-E)));
				if (edge) {
					color.rgb = vec3(1.0);
				} else if (past) {
					color.rgb = mix(color.rgb, vec3(1.0, 0.45, 0.1), 0.45);
				}
			} else if (debug_view == DEBUG_RINGS) {
				color = vec4(heat(float(h.level) / float(max(pc.cam.w - 1, 1))) * (0.5 + 0.5 * ndl), 1.0);
			}
		}
		if (!h.hit) {
			depth = -max(h.t, 1e-3);  // a miss: where the ray left the rings, for the planet pass
		}
		if (debug_view == DEBUG_STEPS) {
			color = vec4(heat(float(steps) / float(max(step_cap, 1u))), 1.0);
			if (!h.hit) {
				depth = 1e-7;
			}
		}
		imageStore(out_color, px, color);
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
