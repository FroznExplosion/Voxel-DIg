#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require

// GPU terrain generation, the brick passes (Docs/GpuGenPlan.md, "After step 4"): bricks in parallel.
// The old pass gave a sector one workgroup that walked its 64 bricks in turn, so a frame cost about
// its slowest sector. Now, per chunk, three dispatches of this shader (pc.mode):
//   0 MEASURE  one workgroup per (sector job, brick): classify it; if it is mixed or an edit op
//              touches it, compute its 16^3 values (generator, caves, ops) and encode it in shared
//              memory as core/world.cpp encode_brick does; write its record (kind, value, sizes).
//   2 ALLOC    one workgroup per sector job (thread 0): walk its 64 records, take a brick slot and
//              room in the sector's leaf and payload pages for each stored brick (pages popped from
//              the GPU stacks), write the refs, the sector node and the slot's page list.
//   1 WRITE    one workgroup per stored brick: compute the same values again (deterministic), encode,
//              and write the brick, its leaves, palette and voxel bytes where ALLOC put them.
// The FREE pass (gen_passes.glsl) has returned the slots' old pages before; SETTLE follows. Records:
// BUF_GEN_RECS (gpu_layout.h), REC_UINTS per brick: {kind 0 empty / 1 uniform / 2 stored /
// 3 overflow, value (uniform or fill), stored leaves, palette size, voxel words, leaf base, data base,
// brick slot}. Palette order may differ between MEASURE and WRITE; the palette's size may not.
//
// Thread t owns 16 voxels of leaf t >> 2: the z = t & 3 slice (x, y in 0..3), voxel index in the
// leaf i | (t & 3) << 4. Shared memory stays under the 32 KiB guaranteed on the Legion Go.

layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

#include "gen_common.glslinc"

#define HASH_SIZE 512u
#define REC_UINTS 8u

shared int s_hs[18 * 18];
shared uint s_part[256];   // per thread: which of its 16 voxels are solid
shared uint s_uv[256];     // per thread: its value if all 16 are solid and equal, else 0
shared uvec2 s_occ[64];    // per leaf
shared uint s_lval[64];    // per leaf: its value if full of one value, else 0
shared uint s_loff[64];    // per stored voxel leaf: byte offset of its voxels after the palette
shared uint s_keys[HASH_SIZE];
shared uint s_pidx[HASH_SIZE];
shared uint s_pal[256];
shared uint s_bytes[1024];
shared uint s_pcount, s_pal_over;
shared uint s_lm0, s_lm1, s_fm0, s_fm1, s_notsame, s_best, s_nbytes;
// The ops touching the brick, in log order (collected from the sector's list).
#define BRICK_OPS 256u
shared uint s_bop_raw[BRICK_OPS];
shared uint s_bops[BRICK_OPS];
shared uint s_nbops;
shared uint s_bkind, s_bval;
shared uvec2 s_stored, s_leaf_mask, s_fill_mask;
// ALLOC (thread 0) and its sector node.
shared uint s_ref[64];
shared uint s_bpage, s_nbr, s_lpage, s_lfill, s_ppage, s_pfill, s_nl, s_np;
shared uint s_sm0, s_sm1, s_snotsame, s_skind;

#if TG_CAVE_MAX_LEVEL > 0  // compiled out while the GPU rings carve no caves (register pressure)
// The cave noises' lattice corners over the whole sector (terrain_gen.glslinc caves), hashed once by
// all threads: brick bounds and per-voxel noise read them. Noise k: tunnels 210, 211, chambers 200, 201.
#define CAVE_CORNERS 300
shared int s_cv[CAVE_CORNERS];
const int CV_LOG2[4] = int[4](TG_TUNNEL_LOG2 + TG_CAVE_SHIFT, TG_TUNNEL_LOG2 + TG_CAVE_SHIFT, TG_CHAMBER_LOG2_A + TG_CAVE_SHIFT, TG_CHAMBER_LOG2_B + TG_CAVE_SHIFT);
const uint CV_SALT[4] = uint[4](210u, 211u, 200u, 201u);
ivec3 g_cv_base[4];
ivec3 g_cv_n[4];
int g_cv_off[4];

int cv_at(int k, ivec3 p) {
	const int cl = CV_LOG2[k];
	const ivec3 i = (p >> cl) - g_cv_base[k];
	const ivec3 n = g_cv_n[k];
	const int o = g_cv_off[k];
	const int64_t sx = tg_smooth_weight(p.x, cl), sy = tg_smooth_weight(p.y, cl), sz = tg_smooth_weight(p.z, cl);
	int64_t f[2];
	for (int dx = 0; dx < 2; ++dx) {
		const int x = i.x + dx;
		const int64_t e0 = tg_lerp16(int64_t(s_cv[o + x + n.x * (i.y + n.y * i.z)]), int64_t(s_cv[o + x + n.x * (i.y + n.y * (i.z + 1))]), sz);
		const int64_t e1 = tg_lerp16(int64_t(s_cv[o + x + n.x * (i.y + 1 + n.y * i.z)]), int64_t(s_cv[o + x + n.x * (i.y + 1 + n.y * (i.z + 1))]), sz);
		f[dx] = tg_lerp16(e0, e1, sy);
	}
	return int(tg_lerp16(f[0], f[1], sx));
}

// As tg_noise3_range over a brick, from the shared corners (the brick's own corner subset).
ivec2 cv_range(int k, ivec3 lo, ivec3 hi, ivec3 c, ivec3 ext) {
	const int cl = CV_LOG2[k];
	const ivec3 b0 = (lo >> cl) - g_cv_base[k];
	const ivec3 bn = min(ivec3(4), (hi >> cl) + ivec3(2) - (lo >> cl));
	const ivec3 n = g_cv_n[k];
	const int o = g_cv_off[k];
	int mn = 65535, mx = 0;
	int64_t e0 = 0, e1 = 0, e2 = 0;
	for (int z = 0; z < bn.z; ++z) {
		for (int y = 0; y < bn.y; ++y) {
			for (int x = 0; x < bn.x; ++x) {
				const int at = o + (b0.x + x) + n.x * ((b0.y + y) + n.y * (b0.z + z));
				const int w = s_cv[at];
				mn = min(mn, w);
				mx = max(mx, w);
				if (x + 1 < bn.x) {
					e0 = max(e0, int64_t(abs(s_cv[at + 1] - w)));
				}
				if (y + 1 < bn.y) {
					e1 = max(e1, int64_t(abs(s_cv[at + n.x] - w)));
				}
				if (z + 1 < bn.z) {
					e2 = max(e2, int64_t(abs(s_cv[at + n.x * n.y] - w)));
				}
			}
		}
	}
	const int64_t cell2 = int64_t(2) << cl;
	const int64_t b = int64_t(32) + (int64_t(3) * e0 * int64_t(ext.x) + cell2 - int64_t(1)) / cell2 + (int64_t(3) * e1 * int64_t(ext.y) + cell2 - int64_t(1)) / cell2 +
			(int64_t(3) * e2 * int64_t(ext.z) + cell2 - int64_t(1)) / cell2;
	const int64_t vc = int64_t(cv_at(k, c));
	return ivec2(int(max(int64_t(mn), vc - b)), int(min(int64_t(mx), vc + b)));
}

// As tg_cave_flags, from the shared corners.
uint cv_flags(int level, int bx, int by, int bz, int hmin, int hmax) {
	if (level > TG_CAVE_MAX_LEVEL) {
		return 0u;
	}
	const int s = 1 << level, hs = s >> 1;
	ivec3 lo = ivec3(bx, by, bz) * (16 * s) + ivec3(hs);
	ivec3 hi = lo + ivec3(15 * s);
	const int dmin = hmin - hi.y, dmax = hmax - lo.y;
	if (dmax < 0 || dmin > tg_cave_depth_max(level)) {
		return 0u;
	}
	ivec3 c = lo + ivec3(7 * s);
	ivec3 ext = ivec3(8 * s);
#ifdef TG_PLANET
	tg_cave_box(vec3(ivec3(bx, by, bz) * (16 * s)), float(16 * s), 4, lo, hi, c, ext);
#endif
	uint flags = 0u;
	ivec2 r = cv_range(0, lo, hi, c, ext);
	if (r.x - 32768 < TG_TUNNEL_WIDTH && r.y - 32768 > -TG_TUNNEL_WIDTH) {
		r = cv_range(1, lo, hi, c, ext);
		if (r.x - 32768 < TG_TUNNEL_WIDTH && r.y - 32768 > -TG_TUNNEL_WIDTH) {
			flags |= 1u;
		}
	}
	if (level == 0 && dmax >= TG_CHAMBER_DEPTH_MIN) {
		const ivec2 a = cv_range(2, lo, hi, c, ext);
		const ivec2 b = cv_range(3, lo, hi, c, ext);
		if ((2 * a.y + b.y) / 3 > TG_CHAMBER_THRESHOLD) {
			flags |= 2u;
		}
	}
	return flags != 0u && level > 0 ? flags | 4u : flags;  // bit 2: the shallow limit (rings 1+)
}

// As tg_cave_at, from the shared corners. (On the planet: rings 1+ only, every voxel at its own point.)
bool cv_cave(uint flags, ivec3 p, int depth) {
	if (tg_sea_sealed(p.y, depth) || (flags & 3u) == 0u || depth < 0 || depth > ((flags & 4u) != 0u ? TG_CAVE_DEPTH_SHALLOW : TG_CAVE_DEPTH_MAX)) {
		return false;
	}
#ifdef TG_PLANET
	p = tg_cave_point(vec3(p));
#endif
	if ((flags & 1u) != 0u) {
		const int a = cv_at(0, p) - 32768;
		if (a > -TG_TUNNEL_WIDTH && a < TG_TUNNEL_WIDTH) {
			const int b = cv_at(1, p) - 32768;
			if (b > -TG_TUNNEL_WIDTH && b < TG_TUNNEL_WIDTH) {
				return true;
			}
		}
	}
	if ((flags & 2u) == 0u || depth < TG_CHAMBER_DEPTH_MIN) {
		return false;
	}
	return (2 * cv_at(2, p) + cv_at(3, p)) / 3 > TG_CHAMBER_THRESHOLD;
}
#endif

uint popc_below(uvec2 m, uint i) {
	if (i < 32u) {
		return uint(bitCount(m.x & ((1u << i) - 1u)));
	}
	return uint(bitCount(m.x)) + uint(bitCount(m.y & ((1u << (i - 32u)) - 1u)));
}

bool mask_bit(uvec2 m, uint i) {
	return (((i < 32u) ? (m.x >> i) : (m.y >> (i - 32u))) & 1u) != 0u;
}

uvec2 bit2(uint i) {
	return i < 32u ? uvec2(1u << i, 0u) : uvec2(0u, 1u << (i - 32u));
}

uint hash_slot(uint v) {
	return (v * 0x9E3779B1u) >> 23u;  // 9 bits: HASH_SIZE
}

void palette_insert(uint v) {
	uint h = hash_slot(v);
	for (uint n = 0u; n < HASH_SIZE; n++) {
		const uint k = s_keys[h];
		if (k == v) {
			return;
		}
		if (k == 0u) {
			const uint prev = atomicCompSwap(s_keys[h], 0u, v);
			if (prev == 0u || prev == v) {
				return;
			}
		}
		h = (h + 1u) & (HASH_SIZE - 1u);
	}
	s_pal_over = 1u;
}

uint palette_index(uint v) {
	uint h = hash_slot(v);
	for (uint n = 0u; n < HASH_SIZE; n++) {
		if (s_keys[h] == v) {
			return s_pidx[h];
		}
		h = (h + 1u) & (HASH_SIZE - 1u);
	}
	return 0u;
}

// Room for `n` units in the sector's current page of a pool, popping a new page when it does not
// fit (a brick never crosses a page). Thread 0 only. Returns the pool element, or NONE.
uint take_leaves(uint list, uint n) {
	if (s_lpage == NONE || s_lfill + n > GEN_LEAF_PAGE) {
		if (s_nl >= GEN_MAX_LEAF_PAGES) {
			return NONE;
		}
		const uint p = pop_page(H_LEAF_COUNT, leaf_stack());
		if (p == NONE) {
			return NONE;
		}
		gen_state[list + 4u + s_nl] = p;
		s_nl++;
		s_lpage = p;
		s_lfill = 0u;
	}
	const uint at = pc.leaves_base + s_lpage * GEN_LEAF_PAGE + s_lfill;
	s_lfill += n;
	return at;
}

uint take_payload(uint list, uint n) {
	if (s_ppage == NONE || s_pfill + n > GEN_PAYLOAD_PAGE) {
		if (s_np >= GEN_MAX_PAYLOAD_PAGES) {
			return NONE;
		}
		const uint p = pop_page(H_PAY_COUNT, payload_stack());
		if (p == NONE) {
			return NONE;
		}
		gen_state[list + 4u + GEN_MAX_LEAF_PAGES + s_np] = p;
		s_np++;
		s_ppage = p;
		s_pfill = 0u;
	}
	const uint at = pc.payload_base + s_ppage * GEN_PAYLOAD_PAGE + s_pfill;
	s_pfill += n;
	return at;
}

bool ensure_brick_page() {
	if (s_bpage == NONE) {
		s_bpage = pop_page(H_BRICK_COUNT, brick_stack());
	}
	return s_bpage != NONE;
}

// MEASURE (mode 0) and WRITE (mode 1): one workgroup per (sector job, brick).
void brick_pass(const bool write) {
	const uint t = gl_LocalInvocationIndex;
	const uint wg = gl_WorkGroupID.x;
	const uint j = wg >> 6u, bi = wg & 63u;
	if (j >= pc.n_sec) {
		return;
	}
	const uint rec = (j * 64u + bi) * REC_UINTS;
	if (write && gen_recs[rec] != 2u) {
		return;  // only stored bricks have anything to write
	}
	const ivec4 job = gen_jobs[pc.n_col + j];  // {column job, sy, global slot, op list + 1}
	const ivec4 col = gen_jobs[uint(job.x)];   // {sx, sz, ring, storage_y_lo}
	const int sy = job.y;
	const int level = col.z;
	const int s = 1 << level;
	const uint ol = (pc.op_lists != 0u && job.w > 0) ? uint(job.w - 1) : 0u;
	const uint n_ops = (pc.op_lists != 0u && job.w > 0) ? gen_oplist[ol] : 0u;
	const uint lx = bi & 3u, ly = (bi >> 2u) & 3u, lz = bi >> 4u;
	const int bx = col.x * 4 + int(lx), by = sy * 4 + int(ly), bz = col.y * 4 + int(lz);
	const uint cbase = column_scratch(col, lx | (lz << 2u));
	const int hmin = gen_scratch[cbase + 324u], hmax = gen_scratch[cbase + 325u];

	// Classify (cave flags from the brick's noise corners, hashed by all threads).
	uint cflags = 0u;
#if TG_CAVE_MAX_LEVEL > 0
	if (level <= TG_CAVE_MAX_LEVEL) {
		ivec3 blo = ivec3(bx, by, bz) * (16 * s) + ivec3(s >> 1);
		ivec3 bhi = blo + ivec3(15 * s);
#ifdef TG_PLANET
		ivec3 bc, bext;
		tg_cave_box(vec3(ivec3(bx, by, bz) * (16 * s)), float(16 * s), 4, blo, bhi, bc, bext);
#endif
		int off = 0;
		for (int k = 0; k < 4; ++k) {
			g_cv_base[k] = blo >> CV_LOG2[k];
			g_cv_n[k] = min(ivec3(4), (bhi >> CV_LOG2[k]) + ivec3(2) - g_cv_base[k]);
			g_cv_off[k] = off;
			off += g_cv_n[k].x * g_cv_n[k].y * g_cv_n[k].z;
		}
		for (int i = int(t); i < min(off, CAVE_CORNERS); i += 256) {
			int k = 0;
			while (k < 3 && i >= g_cv_off[k + 1]) {
				k++;
			}
			const int jj = i - g_cv_off[k];
			const ivec3 n = g_cv_n[k];
			const ivec3 c = g_cv_base[k] + ivec3(jj % n.x, (jj / n.x) % n.y, jj / (n.x * n.y));
			s_cv[i] = int(tg_hash5(pc.seed, c.x, c.y, c.z, CV_SALT[k]) & 0xFFFFu);
		}
		barrier();
		cflags = cv_flags(level, bx, by, bz, hmin, hmax);
	}
#endif
	cflags |= tg_ore_flag(pc.seed, level, bx, by, bz, hmin, hmax);
	uint u;
	const uint kind = tg_classify_flags(pc.seed, level, bx, by, bz, hmin, hmax, cflags, u);

	// This brick's ops: collected in parallel, then put back in log order (rank by index).
	uint nb = 0u;
	if (n_ops > 0u) {
		if (t == 0u) {
			s_nbops = 0u;
		}
		barrier();
		const ivec3 blo = ivec3(bx, by, bz) * 16;
		for (uint k = t; k < n_ops; k += 256u) {
			const uint oi = gen_oplist[ol + 1u + k];
			if (eop_touches(oi, level, blo, blo + ivec3(16))) {
				const uint at = atomicAdd(s_nbops, 1u);
				if (at < BRICK_OPS) {
					s_bop_raw[at] = oi;
				}
			}
		}
		barrier();
		nb = s_nbops;
		if (nb <= BRICK_OPS && t < nb) {
			const uint mine = s_bop_raw[t];
			uint rank = 0u;
			for (uint k = 0u; k < nb; k++) {
				rank += s_bop_raw[k] < mine ? 1u : 0u;
			}
			s_bops[rank] = mine;
		}
		barrier();
	}
	const bool edited = nb > 0u;
	if (kind != 2u && !edited) {
		if (t == 0u) {
			gen_recs[rec] = kind;
			gen_recs[rec + 1u] = u;
		}
		return;
	}
	for (uint i = t; i < 18u * 18u; i += 256u) {
		s_hs[i] = gen_scratch[cbase + i];
	}
	barrier();
	// Values of this thread's 16 voxels (as TerrainGen::fill_brick, then the ops).
	const uint li = t >> 2u, q = t & 3u;
	const uvec3 lc = uvec3(li & 3u, (li >> 2u) & 3u, li >> 4u);
	uint v[16];
	uint part = 0u, first = 0u;
	bool same = true;
	const int z = int(lc.z * 4u + q);
	for (uint i = 0u; i < 16u; i++) {
		const int x = int(lc.x * 4u + (i & 3u)), y = int(lc.y * 4u + (i >> 2u));
		const int h = s_hs[(z + 1) * 18 + (x + 1)];
		const int slope = max(max(abs(s_hs[(z + 1) * 18 + (x + 2)] - h), abs(s_hs[(z + 1) * 18 + x] - h)),
				max(abs(s_hs[(z + 2) * 18 + (x + 1)] - h), abs(s_hs[z * 18 + (x + 1)] - h)));
		v[i] = kind == 2u ? tg_fill_voxel(pc.seed, level, bx, by, bz, x, y, z, h, slope, cflags & TG_ORE_FLAG) : (kind == 1u ? u : 0u);
#if TG_CAVE_MAX_LEVEL > 0
		if ((cflags & 3u) != 0u && kind == 2u && v[i] != 0u) {
			const int hs2 = s >> 1, ylo = (by * 16 + y) * s;
			if (cv_cave(cflags, ivec3((bx * 16 + x) * s + hs2, ylo + hs2, (bz * 16 + z) * s + hs2), h - (ylo + hs2))) {
				v[i] = 0u;
			}
		}
#endif
		if (edited) {
			const ivec3 at = ivec3(bx * 16 + x, by * 16 + y, bz * 16 + z);
			// More ops than BRICK_OPS on one brick: the sector's whole list (slow, still exact).
			const bool own = nb <= BRICK_OPS;
			const uint cnt = own ? nb : n_ops;
			for (uint k = 0u; k < cnt; k++) {
				const uint oi = own ? s_bops[k] : gen_oplist[ol + 1u + k];
				v[i] = eop_value(oi, level, at, v[i]);
			}
		}
		if (v[i] != 0u) {
			part |= 1u << i;
			if (first == 0u) {
				first = v[i];
			} else if (v[i] != first) {
				same = false;
			}
		}
	}
	s_part[t] = part;
	s_uv[t] = (part == 0xFFFFu && same) ? first : 0u;
	s_keys[t] = 0u;
	s_keys[t + 256u] = 0u;
	for (uint w = t; w < 1024u; w += 256u) {
		s_bytes[w] = 0u;
	}
	if (t == 0u) {
		s_pcount = 0u;
		s_pal_over = 0u;
		s_lm0 = 0u;
		s_lm1 = 0u;
		s_fm0 = 0u;
		s_fm1 = 0u;
		s_notsame = 0u;
		s_best = 0u;
	}
	barrier();
	if (t < 64u) {
		const uint b4 = t * 4u;
		s_occ[t] = uvec2(s_part[b4] | (s_part[b4 + 1u] << 16u), s_part[b4 + 2u] | (s_part[b4 + 3u] << 16u));
		const uint a = s_uv[b4];
		s_lval[t] = (a != 0u && s_uv[b4 + 1u] == a && s_uv[b4 + 2u] == a && s_uv[b4 + 3u] == a) ? a : 0u;
	}
	barrier();
	// The brick's shape (as encode_brick): empty, one value, or leaves with a fill value (the most
	// common one-value leaf; ties: the lowest leaf). One thread per leaf.
	if (t < 64u) {
		const uint lv = s_lval[t];
		if (s_occ[t] != uvec2(0u)) {
			if (t < 32u) {
				atomicOr(s_lm0, 1u << t);
			} else {
				atomicOr(s_lm1, 1u << (t - 32u));
			}
		}
		if (lv == 0u || lv != s_lval[0]) {
			atomicOr(s_notsame, 1u);
		}
		if (lv != 0u) {
			uint c = 0u;
			for (uint k = 0u; k < 64u; k++) {
				c += s_lval[k] == lv ? 1u : 0u;
			}
			atomicMax(s_best, (c << 8u) | (255u - t));
		}
	}
	barrier();
	if (t < 64u && s_best != 0u && s_lval[t] == s_lval[255u - (s_best & 255u)]) {
		if (t < 32u) {
			atomicOr(s_fm0, 1u << t);
		} else {
			atomicOr(s_fm1, 1u << (t - 32u));
		}
	}
	barrier();
	if (t == 0u) {
		const uvec2 leaf_mask = uvec2(s_lm0, s_lm1);
		if (leaf_mask == uvec2(0u)) {
			s_bkind = 0u;
		} else if (s_notsame == 0u) {
			s_bkind = 1u;
			s_bval = s_lval[0];
		} else {
			s_bkind = 2u;
			const uvec2 fill_mask = uvec2(s_fm0, s_fm1);
			s_stored = leaf_mask & ~fill_mask;
			s_bval = s_best != 0u ? s_lval[255u - (s_best & 255u)] : 0u;
			s_leaf_mask = leaf_mask;
			s_fill_mask = fill_mask;
		}
	}
	barrier();
	const uint bkind = s_bkind;
	if (bkind != 2u) {
		if (t == 0u && !write) {
			gen_recs[rec] = bkind;
			gen_recs[rec + 1u] = s_bval;
		}
		return;  // (WRITE never gets here: MEASURE saw the same values)
	}
	const bool voxel_leaf = s_lval[li] == 0u && s_occ[li] != uvec2(0u);
	// Palette over the voxels of the leaves that are neither empty nor one full value.
	if (voxel_leaf) {
		uint last = 0u;
		for (uint i = 0u; i < 16u; i++) {
			if (v[i] != 0u && v[i] != last) {
				palette_insert(v[i]);
				last = v[i];
			}
		}
	}
	barrier();
	for (uint k = t; k < HASH_SIZE; k += 256u) {
		if (s_keys[k] != 0u) {
			const uint idx = atomicAdd(s_pcount, 1u);
			s_pidx[k] = idx;
			if (idx < 256u) {
				s_pal[idx] = s_keys[k];
			}
		}
	}
	// Byte offsets of the stored voxel leaves (one thread per leaf).
	if (t < 64u) {
		const uvec2 stored = s_stored;
		uint off = 0u;
		for (uint k = 0u; k < t; k++) {
			if (mask_bit(stored, k) && s_lval[k] == 0u) {
				const uvec2 o = s_occ[k];
				off += uint(bitCount(o.x) + bitCount(o.y));
			}
		}
		s_loff[t] = off;
		if (t == 63u) {
			const uvec2 o = s_occ[63];
			s_nbytes = off + ((mask_bit(stored, 63u) && s_lval[63] == 0u) ? uint(bitCount(o.x) + bitCount(o.y)) : 0u);
		}
	}
	barrier();
	const uint npal = s_pcount;
	const uvec2 stored = s_stored;
	const uint words = (s_nbytes + 3u) / 4u;
	if (!write) {
		if (t == 0u) {
			const bool over = npal > 256u || s_pal_over != 0u;
			gen_recs[rec] = over ? 3u : 2u;
			gen_recs[rec + 1u] = s_bval;
			gen_recs[rec + 2u] = uint(bitCount(stored.x) + bitCount(stored.y));
			gen_recs[rec + 3u] = npal;
			gen_recs[rec + 4u] = words;
		}
		return;
	}
	// WRITE: where ALLOC put it.
	const uint lb = gen_recs[rec + 5u], db = gen_recs[rec + 6u], gslot = gen_recs[rec + 7u];
	const uint header_bytes = (1u + npal) * 4u;
	if (t == 0u) {
		bricks[2u * gslot] = uvec4(s_leaf_mask, lb, db);
		bricks[2u * gslot + 1u] = uvec4(s_fill_mask, s_bval, 0u);
		payload[db] = npal;
	}
	if (t < 64u && mask_bit(stored, t)) {
		const uint at = lb + popc_below(stored, t);
		leaf_masks[at] = s_occ[t];
		leaf_data[at] = s_lval[t] != 0u ? (UNIFORM_FLAG | s_lval[t]) : (header_bytes + s_loff[t]);
	}
	if (t < npal) {
		payload[db + 1u + t] = s_pal[t];
	}
	if (voxel_leaf && mask_bit(stored, li)) {
		const uvec2 o = s_occ[li];
		for (uint i = 0u; i < 16u; i++) {
			if (v[i] != 0u) {
				const uint pos = s_loff[li] + popc_below(o, i | (q << 4u));
				atomicOr(s_bytes[pos >> 2u], palette_index(v[i]) << ((pos & 3u) * 8u));
			}
		}
	}
	barrier();
	const uint words_at = db + 1u + npal;
	for (uint w = t; w < words; w += 256u) {
		payload[words_at + w] = s_bytes[w];
	}
}

// ALLOC (mode 2): one workgroup per sector job.
void alloc_pass() {
	const uint t = gl_LocalInvocationIndex;
	const uint j = gl_WorkGroupID.x;
	if (j >= pc.n_sec) {
		return;
	}
	const ivec4 job = gen_jobs[pc.n_col + j];
	const uint slot = uint(job.z);
	const uint list = slot_list(slot);
	if (t == 0u) {
		s_bpage = NONE;
		s_nbr = 0u;
		s_lpage = NONE;
		s_lfill = 0u;
		s_ppage = NONE;
		s_pfill = 0u;
		s_nl = 0u;
		s_np = 0u;
		for (uint b = 0u; b < 64u; b++) {
			const uint rec = (j * 64u + b) * REC_UINTS;
			const uint kind = gen_recs[rec];
			uint ref = NONE;
			if (kind == 1u) {
				ref = UNIFORM_FLAG | gen_recs[rec + 1u];
			} else if (kind == 2u) {
				uint lb = NONE, db = NONE, gslot = NONE;
				if (ensure_brick_page()) {
					gslot = pc.bricks_base + s_bpage * GEN_BRICK_PAGE + s_nbr;
					s_nbr++;
					lb = take_leaves(list, gen_recs[rec + 2u]);
					if (lb != NONE) {
						db = take_payload(list, 1u + gen_recs[rec + 3u] + gen_recs[rec + 4u]);
					}
				}
				if (db == NONE) {
					gen_recs[rec] = 3u;  // WRITE skips it
					ref = UNIFORM_FLAG | OVERFLOW_VALUE;
					atomicAdd(gen_state[H_OVERFLOW_BRICKS], 1u);
				} else {
					gen_recs[rec + 5u] = lb;
					gen_recs[rec + 6u] = db;
					gen_recs[rec + 7u] = gslot;
					ref = gslot;
					atomicAdd(gen_state[H_BRICKS_MADE], 1u);
				}
			} else if (kind == 3u) {
				ref = UNIFORM_FLAG | OVERFLOW_VALUE;
				atomicAdd(gen_state[H_OVERFLOW_BRICKS], 1u);
			}
			s_ref[b] = ref;
		}
		gen_state[list] = s_bpage == NONE ? 0u : s_bpage + 1u;
		gen_state[list + 1u] = s_nl;
		gen_state[list + 2u] = s_np;
		s_sm0 = 0u;
		s_sm1 = 0u;
		s_snotsame = 0u;
	}
	barrier();
	// The sector node (as World::commit_sector): all air, all one value, or a brick list.
	if (t < 64u) {
		const uint r = s_ref[t];
		if (r != NONE) {
			if (t < 32u) {
				atomicOr(s_sm0, 1u << t);
			} else {
				atomicOr(s_sm1, 1u << (t - 32u));
			}
		}
		if (r == NONE || (r & UNIFORM_FLAG) == 0u || r != s_ref[0]) {
			atomicOr(s_snotsame, 1u);
		}
	}
	barrier();
	const uvec2 mask = uvec2(s_sm0, s_sm1);
	if (t == 0u) {
		s_skind = 0u;
		if (mask == uvec2(0u)) {
			sectors[slot] = uvec4(0u);
		} else if (s_snotsame == 0u) {
			sectors[slot] = uvec4(0u, 0u, 0u, s_ref[0]);
		} else {
			s_skind = 1u;
			sectors[slot] = uvec4(mask, pc.refs_base + (slot - pc.slot_base) * 64u, SECTOR_HAS_BRICKS);
		}
		atomicAdd(gen_state[H_SECTORS_MADE], 1u);
	}
	barrier();
	if (s_skind == 1u && t < 64u && s_ref[t] != NONE) {
		refs[pc.refs_base + (slot - pc.slot_base) * 64u + popc_below(mask, t)] = s_ref[t];
	}
}

void main() {
#ifdef TG_PLANET
	tg_set_chart(pc.chart);
#endif
	if (pc.mode == 2u) {
		alloc_pass();
	} else {
		brick_pass(pc.mode == 1u);
	}
}
