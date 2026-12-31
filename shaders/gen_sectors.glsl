#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require

// GPU terrain generation, the main pass (Docs/GpuGenPlan.md step 3): ONE WORKGROUP PER SECTOR JOB.
// For each of the sector's 64 bricks: classify it from its column's height range (as
// TerrainGen::classify_brick); for a mixed one compute its 16^3 values (as fill_brick: bit-exact,
// gpu_gen_probe), encode it as core/world.cpp encode_brick does (leaf masks, full one-value leaves,
// a fill value, a palette, voxel bytes) and write it into pages popped from the GPU stacks. Then
// the sector's refs and its node. The encoding may differ from the CPU's byte for byte (palette
// order); the values may not. The FREE pass has already returned the slot's old pages.
//
// Thread t owns 16 voxels of leaf t >> 2: the z = t & 3 slice (x, y in 0..3), voxel index in the
// leaf i | (t & 3) << 4. Shared memory stays under the 32 KiB guaranteed on the Legion Go.

layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

#include "gen_common.glslinc"

#define HASH_SIZE 512u

shared int s_hs[18 * 18];
shared uint s_part[256];   // per thread: which of its 16 voxels are solid
shared uint s_uv[256];     // per thread: its value if all 16 are solid and equal, else 0
shared uvec2 s_occ[64];    // per leaf
shared uint s_lval[64];    // per leaf: its value if full of one value, else 0
shared uint s_loff[64];    // per non-uniform stored leaf: byte offset of its voxels after the palette
shared uint s_keys[HASH_SIZE];
shared uint s_pidx[HASH_SIZE];
shared uint s_pal[256];
shared uint s_bytes[1024];
shared uint s_ref[64];     // per brick: NONE (empty), UNIFORM_FLAG | value, or a brick slot
shared uint s_pcount, s_pal_over;
shared uint s_lm0, s_lm1, s_fm0, s_fm1, s_sm0, s_sm1;  // leaf / fill / sector masks, built with atomics
shared uint s_notsame, s_best, s_nbytes;
// The ops touching the current brick, in log order (collected per brick from the sector's list).
#define BRICK_OPS 256u
shared uint s_bop_raw[BRICK_OPS];
shared uint s_bops[BRICK_OPS];
shared uint s_nbops;
shared uint s_kind[64], s_kval[64], s_cflags[64];  // each brick's classification, made in parallel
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
shared uint s_bkind, s_bval;  // this brick after encoding: 0 empty, 1 uniform, 2 stored, 3 overflow
shared uvec2 s_stored, s_leaf_mask, s_fill_mask;
shared uint s_leaf_base, s_data_base, s_header_bytes, s_words;
shared uint s_bpage, s_nbr, s_lpage, s_lfill, s_ppage, s_pfill, s_nl, s_np;
shared int s_colmax;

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

void main() {
#ifdef TG_PLANET
	tg_set_chart(pc.chart);
#endif
	const uint t = gl_LocalInvocationIndex;
	const uint wg = gl_WorkGroupID.x;
	if (wg >= pc.n_sec) {
		return;
	}
	const ivec4 job = gen_jobs[pc.n_col + wg];  // {column job, sy, global slot, 0}
	const uint cj = uint(job.x);
	const int sy = job.y;
	const uint slot = uint(job.z);
	const ivec4 col = gen_jobs[cj];             // {sx, sz, ring, storage_y_lo}
	const int level = col.z;
	const int s = 1 << level;
	const uint list = slot_list(slot);
	// Edit ops touching this sector (EditPlan step 2): gen_oplist[ol] = count, then the indices.
	const uint ol = (pc.op_lists != 0u && job.w > 0) ? uint(job.w - 1) : 0u;
	const uint n_ops = (pc.op_lists != 0u && job.w > 0) ? gen_oplist[ol] : 0u;

	if (t == 0u) {
		s_bpage = NONE;
		s_nbr = 0u;
		s_lpage = NONE;
		s_lfill = 0u;
		s_ppage = NONE;
		s_pfill = 0u;
		s_nl = 0u;
		s_np = 0u;
		s_colmax = -0x7FFFFFFF - 1;
	}
	barrier();
	if (t < 16u) {
		atomicMax(s_colmax, gen_scratch[column_scratch(col, t) + 325u]);
	}
	if (t < 64u) {
		s_ref[t] = NONE;
	}
	barrier();
	// Above every column of the sector: all air (as RingSet::schedule_column).
	if (n_ops == 0u && int64_t(sy) * int64_t(64 * s) > int64_t(s_colmax)) {
		if (t == 0u) {
			sectors[slot] = uvec4(0u);
			atomicAdd(gen_state[H_SECTORS_MADE], 1u);
		}
		return;
	}

	// The cave noises' corners over the sector (levels that carve caves only).
#if TG_CAVE_MAX_LEVEL > 0
	const bool cave_level = level <= TG_CAVE_MAX_LEVEL;
	if (cave_level) {
		ivec3 slo = ivec3(col.x, sy, col.y) * (64 * s) + ivec3(s >> 1);
		ivec3 shi = slo + ivec3(63 * s);
#ifdef TG_PLANET
		ivec3 sc, sext;
		tg_cave_box(vec3(ivec3(col.x, sy, col.y) * (64 * s)), float(64 * s), 8, slo, shi, sc, sext);
#endif
		int off = 0;
		for (int k = 0; k < 4; ++k) {
			g_cv_base[k] = slo >> CV_LOG2[k];
			g_cv_n[k] = (shi >> CV_LOG2[k]) + ivec3(2) - g_cv_base[k];
			g_cv_off[k] = off;
			off += g_cv_n[k].x * g_cv_n[k].y * g_cv_n[k].z;
		}
		for (int i = int(t); i < min(off, CAVE_CORNERS); i += 256) {
			int k = 0;
			while (k < 3 && i >= g_cv_off[k + 1]) {
				k++;
			}
			const int j = i - g_cv_off[k];
			const ivec3 n = g_cv_n[k];
			const ivec3 c = g_cv_base[k] + ivec3(j % n.x, (j / n.x) % n.y, j / (n.x * n.y));
			s_cv[i] = int(tg_hash5(pc.seed, c.x, c.y, c.z, CV_SALT[k]) & 0xFFFFu);
		}
		barrier();
	}
#else
	const bool cave_level = false;
#endif
	// Classify the 64 bricks, one thread each (cave bounds from the shared corners). The flags only
	// need to be conservative: they choose which voxels are tested, not what a voxel's value is.
	if (t < 64u) {
		const uint bcol = (t & 3u) | ((t >> 4u) << 2u);
		const uint cb = column_scratch(col, bcol);
		const int kbx = col.x * 4 + int(t & 3u), kby = sy * 4 + int((t >> 2u) & 3u), kbz = col.y * 4 + int(t >> 4u);
		const int khmin = gen_scratch[cb + 324u], khmax = gen_scratch[cb + 325u];
#if TG_CAVE_MAX_LEVEL > 0
		uint kf = cave_level ? cv_flags(level, kbx, kby, kbz, khmin, khmax) : 0u;
#else
		uint kf = 0u;
#endif
		kf |= tg_ore_flag(pc.seed, level, kbx, kby, kbz, khmin, khmax);
		uint ku;
		s_kind[t] = tg_classify_flags(pc.seed, level, kbx, kby, kbz, khmin, khmax, kf, ku);
		s_kval[t] = ku;
		s_cflags[t] = kf;
	}
	barrier();
	const uint li = t >> 2u, q = t & 3u;
	const uvec3 lc = uvec3(li & 3u, (li >> 2u) & 3u, li >> 4u);
	for (uint bc = 0u; bc < 16u; bc++) {
		const int bx = col.x * 4 + int(bc & 3u), bz = col.y * 4 + int(bc >> 2u);
		const uint cbase = column_scratch(col, bc);
		bool loaded = false;
		for (uint ly = 0u; ly < 4u; ly++) {
			const uint bi = (bc & 3u) | (ly << 2u) | ((bc >> 2u) << 4u);
			const int by = sy * 4 + int(ly);
			const uint u = s_kval[bi];
			const uint kind = s_kind[bi];
			const uint cflags = s_cflags[bi];
			// This brick's ops: collected in parallel, then put back in log order (rank by index).
			uint nb = 0u;
			if (n_ops > 0u) {
				barrier();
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
					s_ref[bi] = kind == 0u ? NONE : (UNIFORM_FLAG | u);
				}
				continue;
			}
			if (!loaded) {
				barrier();
				for (uint i = t; i < 18u * 18u; i += 256u) {
					s_hs[i] = gen_scratch[cbase + i];
				}
				loaded = true;
			}
			barrier();
			// Values of this thread's 16 voxels (as TerrainGen::fill_brick).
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
			}
			barrier();
			if (t < 64u) {
				const uint b4 = t * 4u;
				s_occ[t] = uvec2(s_part[b4] | (s_part[b4 + 1u] << 16u), s_part[b4 + 2u] | (s_part[b4 + 3u] << 16u));
				const uint a = s_uv[b4];
				s_lval[t] = (a != 0u && s_uv[b4 + 1u] == a && s_uv[b4 + 2u] == a && s_uv[b4 + 3u] == a) ? a : 0u;
			}
			barrier();
			// The brick's shape (as encode_brick): empty, one value, or leaves with a fill value. One
			// thread per leaf (a single thread walking the 64 leaves was most of the pass's time). The
			// fill value is the most common one-value leaf (ties: the lowest leaf); the CPU may pick
			// another, which changes the bytes, never the values.
			if (t == 0u) {
				s_lm0 = 0u;
				s_lm1 = 0u;
				s_fm0 = 0u;
				s_fm1 = 0u;
				s_notsame = 0u;
				s_best = 0u;
			}
			barrier();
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
				if (t == 0u) {
					s_ref[bi] = bkind == 0u ? NONE : (UNIFORM_FLAG | s_bval);
				}
				continue;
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
			barrier();
			// Byte offsets of the stored voxel leaves (one thread per leaf), then sizes and pages.
			if (t < 64u) {
				const uvec2 stored = s_stored;
				uint off = 0u;
				for (uint k = 0u; k <= t; k++) {
					if (mask_bit(stored, k) && s_lval[k] == 0u) {
						const uvec2 o = s_occ[k];
						const uint n = uint(bitCount(o.x) + bitCount(o.y));
						if (k < t) {
							off += n;
						} else if (t == 63u) {
							s_nbytes = off + n;
						}
					}
				}
				s_loff[t] = off;
				if (t == 63u && !(mask_bit(stored, 63u) && s_lval[63] == 0u)) {
					s_nbytes = off;
				}
			}
			barrier();
			if (t == 0u) {
				const uint npal = s_pcount;
				const uvec2 stored = s_stored;
				const uint nbytes = s_nbytes;
				const uint n_leaf = uint(bitCount(stored.x) + bitCount(stored.y));
				const uint header = 1u + npal;
				const uint words = (nbytes + 3u) / 4u;
				uint lb = NONE, db = NONE, gslot = NONE;
				if (npal <= 256u && s_pal_over == 0u && ensure_brick_page()) {
					gslot = pc.bricks_base + s_bpage * GEN_BRICK_PAGE + s_nbr;
					s_nbr++;
					lb = take_leaves(list, n_leaf);
					if (lb != NONE) {
						db = take_payload(list, header + words);
					}
				}
				if (db == NONE) {
					s_bkind = 3u;
					s_ref[bi] = UNIFORM_FLAG | OVERFLOW_VALUE;
					atomicAdd(gen_state[H_OVERFLOW_BRICKS], 1u);
				} else {
					s_leaf_base = lb;
					s_data_base = db;
					s_header_bytes = header * 4u;
					s_words = words;
					bricks[2u * gslot] = uvec4(s_leaf_mask, lb, db);
					bricks[2u * gslot + 1u] = uvec4(s_fill_mask, s_bval, 0u);
					payload[db] = npal;
					s_ref[bi] = gslot;
					atomicAdd(gen_state[H_BRICKS_MADE], 1u);
				}
			}
			barrier();
			if (s_bkind != 3u) {
				const uvec2 stored = s_stored;
				if (t < 64u && mask_bit(stored, t)) {
					const uint at = s_leaf_base + popc_below(stored, t);
					leaf_masks[at] = s_occ[t];
					leaf_data[at] = s_lval[t] != 0u ? (UNIFORM_FLAG | s_lval[t]) : (s_header_bytes + s_loff[t]);
				}
				if (t < s_pcount) {
					payload[s_data_base + 1u + t] = s_pal[t];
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
				const uint words_at = s_data_base + 1u + s_pcount;
				for (uint w = t; w < s_words; w += 256u) {
					payload[words_at + w] = s_bytes[w];
				}
			}
			barrier();
		}
	}
	barrier();
	// The sector node (as World::commit_sector): all air, all one value, or a brick list.
	if (t == 0u) {
		s_sm0 = 0u;
		s_sm1 = 0u;
		s_notsame = 0u;
	}
	barrier();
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
			atomicOr(s_notsame, 1u);
		}
	}
	barrier();
	if (t == 0u) {
		const uvec2 mask = uvec2(s_sm0, s_sm1);
		const uint r0 = s_ref[0];
		s_stored = mask;
		s_bkind = 0u;
		if (mask == uvec2(0u)) {
			sectors[slot] = uvec4(0u);
		} else if (s_notsame == 0u) {
			sectors[slot] = uvec4(0u, 0u, 0u, r0);
		} else {
			s_bkind = 1u;
			sectors[slot] = uvec4(mask, pc.refs_base + (slot - pc.slot_base) * 64u, SECTOR_HAS_BRICKS);
		}
		gen_state[list] = s_bpage == NONE ? 0u : s_bpage + 1u;
		gen_state[list + 1u] = s_nl;
		gen_state[list + 2u] = s_np;
		atomicAdd(gen_state[H_SECTORS_MADE], 1u);
	}
	barrier();
	if (s_bkind == 1u && t < 64u && s_ref[t] != NONE) {
		refs[pc.refs_base + (slot - pc.slot_base) * 64u + popc_below(s_stored, t)] = s_ref[t];
	}
}
