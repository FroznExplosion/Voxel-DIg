#[compute]
#version 450

// The water pass on the planet (Docs/PlanetPlan.md section 17): ponds, streams and falls, drawn over the
// march's (and the objects pass's) output, before the planet pass, which draws the sea over them and
// hazes everything. As voxel_water.glsl (whose buffers these are: read its header first), with the
// columns of the rings' chart: their sides planes through the planet's centre, their tops spheres.
// The ray walks columns from plane to plane (planet_ray.glslinc). Sea columns (sources up to the
// sea's level) are left to the planet pass, whose waves run over them.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#include "planet.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict readonly buffer Tiles { uvec4 tiles[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Cols { uint cols[]; };
layout(set = 0, binding = 7, std430) restrict readonly buffer Far { uint far[]; };
layout(rgba16f, set = 0, binding = 8) uniform restrict readonly image2D in_lamp;  // the lamps' light as it falls there (voxel_lamp.glsl)
layout(rgba16f, set = 0, binding = 10) uniform restrict readonly image2D in_lamp_left;  // and as it leaves the ground
layout(rg16f, set = 0, binding = 9) uniform restrict readonly image2D in_sky;  // open sky (voxel_sky.glsl)
#include "sky_here.glslinc"

// Far and distant water (gpu_layout.h; as voxel_water.glsl).
#define FAR_EDGE 256
#define FAR_CELL 8
#define FAR_CELLS 8
#define FAR_BOX (FAR_EDGE * FAR_EDGE * 2)
#define FAR_POOL (FAR_BOX + 8)
#define DIST_EDGE 256
#define DIST_TILES 8
#define DIST_BASE (FAR_POOL + 2048 * 64)
#define DIST_BOX (DIST_BASE + DIST_EDGE * DIST_EDGE * 2)
#define DIST_POOL (DIST_BOX + 8)

layout(push_constant, std430) uniform Params {
	ivec4 cam;           // camera position in level-0 voxels, floored; w = column width (voxels)
	vec4 cam_frac;       // camera position minus cam; w = voxel size (m)
	vec4 sun_dir;        // towards the sun; w = time (s)
	vec4 sun_color;
	vec4 sky_color;      // w = debug view
	vec4 chart;          // the rings' chart: a rotation quaternion (core/planet.h)
	ivec2 size;
	uint frame;
	uint flags;          // FLAG_*; bits 8-15: the light left where no sky is seen (x 255)
	ivec4 sea;           // x: sea level (level-0 voxels), z: ring count, w: flags (as voxel_water.glsl)
} pc;

#define EASE_S 0.108  // a tick, and the frame it comes late by: the surface moves for this long

#define FLAG_LAMP 1u  // the lamp is lit
#define FLAG_SKY 2u   // in_sky holds this frame's

#include "planet_ray.glslinc"
#include "planet_water.glslinc"

struct WaterHit {
	bool hit;
	float t, t_out;  // metres along the ray: in at t (0: the camera is in it), out at t_out
	int axis;
	int side;        // as the march's: +1 in through the low side
	uint kind;
	int top;
	float down;      // its surface is this far under `top` (voxels)
	ivec2 col;       // the near water's column
};

// The part of the ray between two planes of grid axis `ax` (level-0 coordinates lo < hi).
void slab(PRay r, int ax, int lo, int hi, inout float enter, inout float leave, inout int axis, inout int side) {
	int s = ax == 0 ? r.sa : r.sb;
	int first = s > 0 ? lo : hi, last = s > 0 ? hi : lo;
	if (float(s) * (float(pc.cam[ax] - first) + pc.cam_frac[ax]) < 0.0) {
		float t = plane_t(r, ax, first);
		if (t <= 0.0 || t >= 1e29) {
			enter = 1e30;
		} else if (t > enter) {
			enter = t;
			axis = ax;
			side = s;
		}
	}
	if (float(s) * (float(pc.cam[ax] - last) + pc.cam_frac[ax]) >= 0.0) {
		leave = -1.0;
	} else {
		float t = plane_t(r, ax, last);
		if (t > 0.0) {
			leave = min(leave, t);
		}
	}
}

// The part of the ray between the spheres of radial coordinates lo < hi (the first stretch of it).
// `down`: voxels the upper one is under `hi`.
void shell(PRay r, int lo, int hi, float down, inout float enter, inout float leave, inout int axis, inout int side) {
	vec2 sh = sphere_t(r, hi, down), sl = sphere_t(r, lo);
	if (float(pc.cam.y - hi) + pc.cam_frac.y + down > 0.0) {
		if (sh.x <= 0.0 || sh.x >= 1e29) {
			enter = 1e30;
			return;
		}
		if (sh.x > enter) {
			enter = sh.x;
			axis = 1;
			side = -1;
		}
	}
	leave = min(leave, sh.y);
	if (float(pc.cam.y - lo) + pc.cam_frac.y >= 0.0) {
		if (sl.x > enter) {
			leave = min(leave, sl.x);
		} else if (sl.y < 1e29 && sl.y > enter) {
			enter = sl.y;  // came in under it: back in from below
			axis = 1;
			side = 1;
		}
	} else if (sl.y > enter) {
		enter = sl.y;
		axis = 1;
		side = 1;
	}
}

// Where the ray leaves the cell box [lo, hi) of grid columns after t, and the column it goes to.
void leave_box(PRay r, inout ivec3 c, ivec2 lo, ivec2 hi, inout float t, inout int axis, inout int side, float t_max) {
	float eps = 0.002 + 1e-4 * t;
	float best = 1e30;
	float ta = plane_t(r, 0, r.sa > 0 ? hi.x : lo.x);
	int ax = -1;
	if (ta > t - eps && ta < 1e29) {
		best = max(ta, t);
		ax = 0;
	}
	float tb = plane_t(r, 2, r.sb > 0 ? hi.y : lo.y);
	if (tb > t - eps && max(tb, t) < best) {
		best = max(tb, t);
		ax = 2;
	}
	if (ax < 0) {
		t = t_max + 1.0;  // it never does
		return;
	}
	ivec3 nc = cell_at_t(0, r, best, ax);
	nc.xz = clamp(nc.xz, lo, hi - 1);
	side = ax == 0 ? r.sa : r.sb;
	nc[ax] = side > 0 ? hi[ax >> 1] : lo[ax >> 1] - 1;
	axis = ax;
	t = best;
	c = nc;
}

// In through a side at a: no side at all where the surface only goes up by part of a voxel (or one) from the
// column before, `was` its surfaces and `top` this one (voxels over the camera's): one surface, seen as such.
void level_step(PRay r, float a, float top, vec3 was, inout WaterHit h) {
	if (h.axis == 1 || a <= 0.0) {
		return;
	}
	float y = grid_rel(r, a).y;
	for (int i = 0; i < 3; i++) {
		if (abs(top - was[i]) < 1.1 && y > was[i] - 0.05) {
			h.axis = 1;
			h.side = -1;
			return;
		}
	}
}

// The simulated water near the camera, a column at a time, a dry tile in one step. t_sea: where the ray went
// into the sea (1e30: nowhere): what is past that is under it, and other water there (a pocket under a
// ledge) has no surface of its own to see.
void near_walk(PRay ray, float t_end, inout WaterHit h, out float t_sea) {
	t_sea = 1e30;
	ivec3 blo = ivec3(tiles[4096].xyz), bhi = ivec3(tiles[4097].xyz);
	if (any(greaterThan(blo, bhi))) {
		return;
	}
	float t = 0.0, t_max = t_end;
	int axis = 1, side = -1;
	slab(ray, 0, blo.x, bhi.x, t, t_max, axis, side);
	slab(ray, 2, blo.z, bhi.z, t, t_max, axis, side);
	shell(ray, blo.y - 1, bhi.y + 1, 0.0, t, t_max, axis, side);
	if (t >= t_max) {
		return;
	}
	int C = pc.cam.w, n = 64 / C;
	ivec3 c = cell_at_t(0, ray, t, -1);
	c.xz = clamp(c.xz, blo.xz, max(bhi.xz - 1, blo.xz));
	vec3 last = vec3(-1e9);  // the surfaces in the column before (voxels over the camera's)
	for (int i = 0; i < 320 && t <= t_max; i++) {
		ivec2 col = ivec2(pw_floor_div(c.x, C), pw_floor_div(c.z, C));
		ivec2 tile = ivec2(pw_floor_div(col.x, n), pw_floor_div(col.y, n));
		uvec4 hd = tiles[uint(tile.x & 63) + 64u * uint(tile.y & 63)];
		if (int(hd.x) != tile.x || int(hd.y) != tile.y || (hd.z & 1u) == 0u || int(hd.w & 255u) != C) {
			leave_box(ray, c, tile * 64, tile * 64 + 64, t, axis, side, t_max);
			last = vec3(-1e9);
			continue;
		}
		ivec2 l = col - tile * n;
		uint slot = ((hd.z >> 8u) & 0xFFFu) * uint(n * n * 8);
		uint base = slot + uint(l.y * n + l.x) * 2u;
		uint s0 = cols[base], s1 = cols[base + 1u];
		uint bank = cols[slot + uint(n * n * 3) + uint(l.y * n + l.x)];
		bool sea_bank = pw_bank_sea(bank, hd.zw, pc.sea.x);  // the planet pass draws it
		ivec3 c_in = c;
		float t_in = t;
		int ax_in = axis, side_in = side;
		ivec2 clo = col * C;
		leave_box(ray, c, clo, clo + C, t, axis, side, t_max);
		if ((s0 | s1 | bank) == 0u) {
			continue;
		}
		float best = 1e30;
		// How far under their tops the surfaces are drawn now (gpu_layout.h): on their way from a tick ago.
		float way = clamp(mod(pc.sun_dir.w - float(hd.z >> 20u) / 64.0, 60.0) / EASE_S, 0.0, 1.0);
		uint ew = cols[slot + uint(n * n * 4) + uint(l.y * n + l.x)], eb = cols[slot + uint(n * n * 5) + uint(l.y * n + l.x)];
		vec3 down = mix(vec3(ew & 255u, (ew >> 16u) & 255u, eb & 255u), vec3((ew >> 8u) & 255u, ew >> 24u, (eb >> 8u) & 255u), way) / 16.0;
		vec3 was = last;
		last = vec3(s0 != 0u ? float(pw_top(s0) - pc.cam.y) - down.x : -1e9, s1 != 0u ? float(pw_top(s1) - pc.cam.y) - down.y : -1e9,
				bank != 0u ? float(pw_bank_top(bank, hd.zw) - pc.cam.y) - down.z : -1e9);
		for (uint k = 0u; k < 2u; k++) {
			uint s = k == 0u ? s0 : s1;
			if (s == 0u) {
				continue;
			}
			if ((eb & (65536u << k)) != 0u) {
				// A film, voxel by voxel of its floor (gpu_layout.h), to the first it is met on.
				uint at = uint(l.y * n + l.x), c0 = cols[slot + uint(n * n * 6) + at], c1 = cols[slot + uint(n * n * 7) + at];
				int B = pw_bottom(s), up_to = pw_top(s);
				float tc = t_in;
				ivec3 cw = c_in;
				int cax = ax_in, csd = side_in;
				// (Over or under all of it: most rays.)
				float fa = t_in, fb = t;
				int fx = ax_in, fs = side_in;
				shell(ray, B - 14, up_to, down[k], fa, fb, fx, fs);
				for (int m = 0; m < 8 && fa < fb && tc < min(fb, best); m++) {
					ivec2 v = clamp(cw.xz - clo, ivec2(0), ivec2(3)), lo = clo + v;
					int q = v.y * 4 + v.x;
					int under = int(((q < 8 ? c0 : c1) >> uint(4 * (q & 7))) & 15u);
					float a = tc;
					int ax = cax, sd = csd;
					leave_box(ray, cw, lo, lo + 1, tc, cax, csd, t_max);
					if (under < 15) {
						float b = tc;
						shell(ray, B - under, up_to - under, down[k], a, b, ax, sd);
						if (a < b && a < best) {
							best = a;
							h.t_out = b;
							h.axis = ax;
							h.side = sd;
							h.kind = (s >> 30u) & 3u;
							h.top = up_to - under;
							h.down = down[k];
							break;
						}
					}
					if (any(lessThan(cw.xz, clo)) || any(greaterThanEqual(cw.xz, clo + C))) {
						break;
					}
				}
				last[k] = -1e9;
				continue;
			}
			float a = t_in, b = t;
			int ax = ax_in, sd = side_in;
			shell(ray, pw_bottom(s), pw_top(s), down[k], a, b, ax, sd);
			if ((s >> 30u) == 2u && pw_top(s) == pc.sea.x) {
				// A sea column is the planet pass's, but for a side it has where the sea ends (core/water motion).
				uint edge = ax == 1 ? 0u : 1u << uint((ax == 0 ? 0 : 2) + (sd > 0 ? 1 : 0));
				if (!(a < b && a > 0.0 && (cols[slot + uint(n * n * 2) + uint(l.y * n + l.x)] & edge) != 0u)) {
					t_sea = a < b ? min(t_sea, a) : t_sea;
					continue;
				}
			}
			if (a < b && a < best) {
				best = a;
				h.t_out = b;
				h.axis = ax;
				h.side = sd;
				h.kind = (s >> 30u) & 3u;
				h.top = pw_top(s);
				h.down = down[k];
				level_step(ray, a, last[k], was, h);
			}
		}
		// Sheets falling in over the column's edges (voxel_water.glsl).
		uint mo = cols[slot + uint(n * n * 2) + uint(l.y * n + l.x)];
		uint land = cols[base + ((mo >> 14u) & 1u)];
		if ((mo & 15u) != 0u && land != 0u) {
			int top = pw_top(land), fall = int((mo >> 4u) & 255u);
			float ldown = down[(mo >> 14u) & 1u];
			int th = max(C * int(((mo >> 12u) & 3u) + 1u) / 4, 1);
			for (int e = 0; e < 4; e++) {
				if ((mo & (1u << uint(e))) == 0u) {
					continue;
				}
				ivec2 lo = clo, hi = clo + C;
				if (e == 0) {
					lo.x = hi.x - th;
				} else if (e == 1) {
					hi.x = lo.x + th;
				} else if (e == 2) {
					lo.y = hi.y - th;
				} else {
					hi.y = lo.y + th;
				}
				float a = t_in, b = t;
				int ax = ax_in, sd = side_in;
				slab(ray, 0, lo.x, hi.x, a, b, ax, sd);
				slab(ray, 2, lo.y, hi.y, a, b, ax, sd);
				shell(ray, top - int(ceil(ldown)), top + fall, 0.0, a, b, ax, sd);
				if (a < b && a < best) {
					best = a;
					h.t_out = b;
					h.axis = ax;
					h.side = sd;
					h.kind = 4u;
					h.top = top + fall;
					h.down = 0.0;
				}
			}
		}
		if (bank != 0u) {
			// Its bank: from cell to cell of it, to the first with water.
			int cs = max(C / 4, 1);
			int bot = pw_bank_bottom(bank, hd.zw), top = pw_bank_top(bank, hd.zw);
			float tb = t_in;
			int bax = ax_in, bsd = side_in;
			for (int m = 0; m < 8 && tb <= t_max && tb < best; m++) {
				ivec2 lo = clo + clamp((c_in.xz - clo) / cs, ivec2(0), ivec2(C / cs - 1)) * cs;
				float a = tb;
				int ax = bax, sd = bsd;
				leave_box(ray, c_in, lo, lo + cs, tb, bax, bsd, t_max);
				if (pw_bank_in(bank, lo - clo, C)) {
					float b = tb;
					shell(ray, bot, top, down.z, a, b, ax, sd);
					if (a < b && sea_bank) {
						t_sea = min(t_sea, a);
						break;
					}
					if (a < b && a < best) {
						best = a;
						h.t_out = b;
						h.axis = ax;
						h.side = sd;
						h.kind = 1u;
						h.top = top;
						h.down = down.z;
						if (ax == ax_in && a == t_in) {
							level_step(ray, a, last.z, was, h);
						}
						break;
					}
				}
				if (any(lessThan(c_in.xz, clo)) || any(greaterThanEqual(c_in.xz, clo + C))) {
					break;
				}
			}
		}
		if (t_sea <= best && t_sea < 1e30) {
			return;
		}
		if (best < t_end) {
			h.hit = true;
			h.t = best;
			h.col = col;
			return;
		}
	}
}

// Water past the table: summaries, a span a cell (voxel_water.glsl far_walk).
void far_walk(uint tbl, uint boxo, uint pool, int FC, int CELLS, int EDGE, PRay ray, float t_lim, inout WaterHit h) {
	ivec3 blo = ivec3(int(far[boxo]), int(far[boxo + 1u]), int(far[boxo + 2u]));
	ivec3 bhi = ivec3(int(far[boxo + 4u]), int(far[boxo + 5u]), int(far[boxo + 6u]));
	if (any(greaterThan(blo, bhi))) {
		return;
	}
	float t = 0.0, t_max = t_lim;
	int axis = 1, side = -1;
	slab(ray, 0, blo.x, bhi.x, t, t_max, axis, side);
	slab(ray, 2, blo.z, bhi.z, t, t_max, axis, side);
	shell(ray, blo.y - 1, bhi.y + 1, 0.0, t, t_max, axis, side);
	if (t >= t_max) {
		return;
	}
	int EV = FC * CELLS;
	ivec3 c = cell_at_t(0, ray, t, -1);
	c.xz = clamp(c.xz, blo.xz, max(bhi.xz - 1, blo.xz));
	for (int i = 0; i < 512 && t <= t_max; i++) {
		ivec2 cell = ivec2(pw_floor_div(c.x, FC), pw_floor_div(c.z, FC));
		ivec2 ent = ivec2(pw_floor_div(cell.x, CELLS), pw_floor_div(cell.y, CELLS));
		uint e = uint(ent.x & (EDGE - 1)) + uint(EDGE) * uint(ent.y & (EDGE - 1));
		uint key = (uint(ent.x) & 0xFFFFu) | (uint(ent.y) << 16u);
		uint slot1 = far[tbl + e * 2u + 1u];
		if (far[tbl + e * 2u] != key || slot1 == 0u) {
			leave_box(ray, c, ent * EV, ent * EV + EV, t, axis, side, t_max);
			continue;
		}
		ivec2 l = cell - ent * CELLS;
		uint s = far[pool + (slot1 - 1u) * uint(CELLS * CELLS) + uint(l.y * CELLS + l.x)];
		float a = t;
		int ax = axis, sd = side;
		leave_box(ray, c, cell * FC, cell * FC + FC, t, axis, side, t_max);
		if (s == 0u || (((s >> 30u) & 3u) == 2u && pw_top(s) == pc.sea.x)) {
			continue;
		}
		float b = t;
		shell(ray, pw_bottom(s), pw_top(s), 0.0, a, b, ax, sd);
		if (a < b && a < t_lim) {
			h.hit = true;
			h.t = a;
			h.t_out = b;
			h.axis = ax;
			h.side = sd;
			h.kind = (s >> 30u) & 3u;
			h.top = pw_top(s);
			h.down = 0.0;
			return;
		}
	}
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
	vec3 rd = normalize(inv_rot * (pm.xyz / pm.w - pn.xyz / pn.w));
	vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	pl_chart(pc.chart, g_N, g_U, g_V);
	PRay ray = pray_make(cam, rd);
	if (ray.oN <= 1.0) {
		return;  // behind the grid
	}
	// What is there already: its distance (a miss: none).
	float dz = imageLoad(out_depth, px).r;
	float t_terrain = 1e30;
	if (dz > 1e-6) {
		vec4 pv = inv_proj * vec4(ndc, dz, 1.0);
		t_terrain = length(pv.xyz / pv.w);
	}
	WaterHit h;
	h.hit = false;
	h.t = h.t_out = 0.0;
	h.axis = 1;
	h.side = -1;
	h.kind = 1u;
	h.top = 0;
	h.down = 0.0;
	h.col = ivec2(0);
	bool near_hit = false;
	float t_sea = 1e30;
	if ((pc.sea.w & 1) != 0) {
		near_walk(ray, t_terrain, h, t_sea);
		near_hit = h.hit;
	}
	float t_end = t_terrain;
	// Far water shows through up to two voxels of a coarse ring's ground (voxel_water.glsl).
	float t_ground = t_terrain;
	if (t_terrain < 1e29) {
		int L = 0;
		while (L < max(pc.sea.z, 1) - 1 && t_terrain >= float(416 << L) * PL_VOXEL_M) {
			L++;
		}
		t_ground = t_terrain + (L >= 3 ? 2.0 * float(1 << L) * PL_VOXEL_M : 0.0);
	}
	for (int k = 0; k < 2; k++) {
		if ((pc.sea.w & (k == 0 ? 8 : 32)) == 0) {
			continue;
		}
		WaterHit f = h;
		f.hit = false;
		float lim = h.hit ? h.t : min(t_ground, t_sea);
		if (k == 0) {
			far_walk(0u, uint(FAR_BOX), uint(FAR_POOL), FAR_CELL, FAR_CELLS, FAR_EDGE, ray, lim, f);
		} else {
			far_walk(uint(DIST_BASE), uint(DIST_BOX), uint(DIST_POOL), 64, DIST_TILES, DIST_EDGE, ray, lim, f);
		}
		if (f.hit) {
			h = f;
			near_hit = false;
			t_end = max(t_terrain, h.t + 1.0);
		}
	}
	if (!h.hit) {
		return;
	}

	bool under = h.t <= 0.0;  // the camera is in the water
	vec3 rel = rd * h.t;
	vec3 wpos = cam + rel;
	vec3 up = normalize(wpos);
	float time = pc.sun_dir.w;
	vec3 face = up;
	if (h.axis != 1) {
		vec3 m = h.axis == 0 ? g_U : g_V;
		face = normalize(m - up * dot(m, up)) * (h.side > 0 ? -1.0 : 1.0);
	} else if (h.side > 0) {
		face = -up;
	}
	bool top_face = h.axis == 1 && h.side < 0;

	// Foam and the surface's velocity, blended between columns (voxel_water.glsl).
	float foam = 0.0, fall_h = 0.0;
	vec2 vel = vec2(0.0);
	if (near_hit) {
		int C = pc.cam.w;
		vec3 g = grid_rel(ray, h.t);
		vec2 u = (vec2(pc.cam.xz - h.col * C) + g.xz) / float(C) - 0.5;
		ivec2 c0 = ivec2(floor(u));
		vec2 f = u - vec2(c0);
		float wsum = 0.0;
		for (int j = 0; j < 4; j++) {
			uint b, m;
			if (!pw_column(h.col + c0 + ivec2(j & 1, j >> 1), C, b, m)) {
				continue;
			}
			float w = ((j & 1) != 0 ? f.x : 1.0 - f.x) * ((j >> 1) != 0 ? f.y : 1.0 - f.y) + 1e-4;
			wsum += w;
			foam += w * float((m >> 16u) & 15u) / 15.0;
			vel += w * vec2(float(int(m << 6u) >> 26), float(int(m) >> 26)) * 0.25;
		}
		if (wsum > 0.0) {
			foam /= wsum;
			vel /= wsum;
		}
		uint b, m;
		pw_column(h.col, C, b, m);
		fall_h = float((m >> 4u) & 255u) * PL_VOXEL_M;
	}
	float speed = length(vel);
	vec3 flow = normalize(g_U - up * dot(g_U, up)) * vel.x + normalize(g_V - up * dot(g_V, up)) * vel.y;
	// The voxel seen, by its middle: all of it is one tint and one ripple.
	vec3 vmid = wpos;
	float near = 1.0 - smoothstep(30.0, 70.0, h.t);  // past this a voxel is under a pixel
	if (!under && near > 0.0) {
		vec3 g = grid_rel(ray, h.t);
		g[h.axis] += float(h.side) * 0.02;
		vec3 dg = floor(g) + 0.5 - g;
		dg[h.axis] += float(h.side) * 0.02;
		vec3 ut = normalize(g_U - up * dot(g_U, up)), vt = normalize(g_V - up * dot(g_V, up));
		vmid += (ut * dg.x + up * dg.y + vt * dg.z) * PL_VOXEL_M;
	}
	// What falls runs down the sheet; the side of running water runs down a little too.
	vec3 run = h.kind == 4u ? up * -3.2 : (h.axis == 1 ? flow : flow - up * min(speed, 1.5));
	float runs = h.kind == 4u ? 3.2 : speed;

	vec3 N = face;
	float sheet_air = 0.0;
	if (top_face) {
		float fade = 1.0 / (1.0 + h.t / 40.0);
		vec3 sl = pw_ripple(vmid, time) * (0.7 + min(speed, 4.0) * 0.2) * fade;
		if ((pc.sea.w & 16) != 0) {
			pw_splash_rings(rel, time, g_N, g_U, g_V, cam, sl, foam);
		}
		N = normalize(up + sl - up * dot(sl, up));
	} else if (h.kind == 4u && h.axis != 1) {
		sheet_air = clamp(fall_h * 0.05, 0.05, 0.4);  // whiter the further it fell
	}
	float tint = under ? 0.5 : mix(0.5, pw_tint(vmid, run, time), near);

	vec3 sun = normalize(pc.sun_dir.xyz);
	// The sky and the sun as they come here: in a cave the water is as dark as the ground behind it.
	const float open = (pc.flags & FLAG_SKY) != 0u ? open_here(px) : 1.0;
	const float grey = mix(float((pc.flags >> 8u) & 255u) / 255.0, 1.0, open);
	const float daylight = smoothstep(-0.12, 0.05, dot(up, sun));
	const float day = daylight * grey;  // of what is added evenly
	vec3 sun_c = pc.sun_color.rgb * daylight * open;
	vec3 sky_c = pc.sky_color.rgb * (0.15 + 0.85 * daylight) * grey;
	float sun_up = max(dot(up, sun), 0.0);
	// The lamp's light on the ground behind stands for its light on the water before it.
	const vec3 lamp = (pc.flags & FLAG_LAMP) != 0u ? imageLoad(in_lamp, px).rgb : vec3(0.0);
	vec3 behind = t_terrain < 1e29 ? imageLoad(out_color, px).rgb : vec3(0.02, 0.08, 0.1) * day;
	float over = (float(h.top - pc.cam.y) - pc.cam_frac.y - h.down) * PL_VOXEL_M;  // the surface over the camera (m)
	float t_water = h.kind == 4u ? min(h.t_out, t_end) : t_end;
	bool exits_top = false;
	if (under && h.kind != 4u && dot(rd, up) > 1e-4) {
		float t_top = sphere_t(ray, h.top, h.down).y;
		if (t_top < t_water) {
			t_water = max(t_top, 0.0);
			exits_top = true;
		}
	}
	float thick = clamp(t_water - h.t, 0.0, 1000.0);
	vec3 absorb = exp(-thick * vec3(0.95, 0.32, 0.22));
	float cam_depth = under ? max(over, 0.0) : 0.0;
	vec3 light = sun_c * sun_up * 0.55 + sky_c * 0.75 + lamp;
	vec3 deep = vec3(0.022, 0.11, 0.13) * light * exp(-cam_depth * vec3(0.30, 0.07, 0.05)) + vec3(0.002, 0.006, 0.008) * day;
	if (exits_top) {
		vec3 wp = cam + rd * t_water;
		float window = smoothstep(0.64, 0.70, dot(rd, normalize(wp)) + dot(pw_ripple(wp, time), rd));
		vec3 sky_in = mix(sky_c * 1.3 + vec3(0.1) * day, sun_c, pow(max(dot(rd, sun), 0.0), 60.0) * 0.6);
		behind = mix(deep * 0.8, sky_in, window);
	} else if (t_terrain < 1e29 && t_terrain <= t_water + 0.05 && h.kind != 4u) {
		vec3 gp = cam + rd * t_terrain;
		if ((pc.flags & FLAG_LAMP) != 0u) {  // the lamps' light comes down through the water, and loses what water takes
			const float down = max(pl_radius_at(float(h.top) - h.down) - length(gp), 0.0);
			behind -= imageLoad(in_lamp_left, px).rgb * (1.0 - exp(-down * vec3(0.95, 0.32, 0.22)));
			behind = max(behind, vec3(0.0));
		}
		behind += behind * pw_caustic(gp, pl_radius_at(float(h.top) - h.down) - length(gp), time, t_terrain) * sun_up * day;
	}
	vec3 refr = behind * absorb + deep * (1.0 - absorb);
	vec3 color = refr;
	if (!under) {
		// Its body: a colour of its own however thin it is, so its tops and all its sides are seen, over the
		// ground that shows through. Running water has light voxels moving with it.
		float moving = clamp(runs * 0.6, 0.0, 1.0);
		vec3 body = mix(vec3(0.020, 0.115, 0.190), vec3(0.075, 0.300, 0.390), tint);
		body = mix(body, vec3(0.42, 0.66, 0.72), step(0.7, tint) * moving * (0.35 + 0.35 * tint));
		vec3 lit = sun_c * (0.30 + 0.60 * max(dot(face, sun), 0.0)) + sky_c * (top_face ? 0.85 : 0.65) + vec3(0.02) * day + lamp;
		float solid = (top_face ? 0.38 : 0.58) + 0.12 * moving + (h.kind == 4u ? 0.08 : 0.0);
		color = mix(refr, body * lit, solid);
		float fres = 0.02 + 0.98 * pow(1.0 - max(dot(N, -rd), 0.0), 5.0);
		vec3 refl = reflect(rd, N);
		vec3 sky = mix(sky_c * 1.25 + vec3(0.12) * day, sky_c * 1.6, clamp(dot(refl, up), 0.0, 1.0));
		float glint = pow(max(dot(refl, sun), 0.0), 400.0) * (top_face ? 1.2 : 0.5);
		color = mix(color, sky, top_face ? fres * 0.6 : min(fres, 0.3) * 0.5) + sun_c * glint;
		vec3 white = 0.85 * (sun_c * max(dot(N, sun), 0.0) * 0.8 + sky_c * 0.9 + vec3(0.04) * day + lamp);
		float froth = 0.0;
		if (top_face && foam > 0.01) {
			float fp = mix(pw_foam(vmid), tint, 0.5);
			froth = clamp((fp - (1.0 - foam)) * 3.0, 0.0, 1.0) * min(foam * 4.0, 1.0);
		}
		color = mix(color, white, max(froth * 0.8, sheet_air * step(0.45, tint)));
	}
	if (int(pc.sky_color.w) == 2) {
		color = N * 0.5 + 0.5;
	}
	imageStore(out_color, px, vec4(color, 1.0));
	bool under_sky = under && dz <= 1e-6;  // the water's colour stays where the march saw sky
	if (under_sky) {
		rel = rd * clamp(t_water, 0.2, 1000.0);
		N = exits_top ? -up : -rd;
	}
	if (!under || under_sky) {
		vec4 clip = proj * vec4(rot * rel, 1.0);
		vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
		vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam - cam_prev), 1.0);
		vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
		vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
		imageStore(out_depth, px, vec4(clip.z / clip.w));
		imageStore(out_normal, px, vec4(N * 0.5 + 0.5, 1.0));
		imageStore(out_velocity, px, vec4(prev_uv - cur_uv, 0.0, 0.0));
	}
}
