// Engine-agnostic. NO Godot headers here. Integer arithmetic only (Docs/Phase1Plan.md decision 3).
#include "core/terrain_gen.h"

#include "core/planet.h"

#include <cstring>
#include <algorithm>
#include <cstdlib>

namespace vox {

namespace {

uint32_t hash4(uint32_t seed, int32_t x, int32_t z, uint32_t salt) {
	uint32_t h = seed * 0x9E3779B1u ^ uint32_t(x) * 0x85EBCA77u ^ uint32_t(z) * 0xC2B2AE3Du ^ salt * 0x27D4EB2Fu;
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	h *= 0x297A2D39u;
	h ^= h >> 15;
	return h;
}

// Floor division for any sign.
inline int32_t fdiv(int32_t a, int32_t b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

// Value noise on a lattice of 2^cell_log2 voxels, smoothstep-blended, in 0..65535.
int32_t value_noise(uint32_t seed, int32_t x, int32_t z, int cell_log2, uint32_t salt) {
	const int32_t ix = x >> cell_log2, iz = z >> cell_log2;  // arithmetic shift: floor
	const int32_t mask = (1 << cell_log2) - 1;
	int64_t wx = x & mask, wz = z & mask;
	// Weights in 0..65536.
	wx = cell_log2 <= 16 ? wx << (16 - cell_log2) : wx >> (cell_log2 - 16);
	wz = cell_log2 <= 16 ? wz << (16 - cell_log2) : wz >> (cell_log2 - 16);
	const int64_t sx = (wx * wx * (3 * 65536 - 2 * wx)) >> 32;
	const int64_t sz = (wz * wz * (3 * 65536 - 2 * wz)) >> 32;
	const int64_t v00 = hash4(seed, ix, iz, salt) & 0xFFFF;
	const int64_t v10 = hash4(seed, ix + 1, iz, salt) & 0xFFFF;
	const int64_t v01 = hash4(seed, ix, iz + 1, salt) & 0xFFFF;
	const int64_t v11 = hash4(seed, ix + 1, iz + 1, salt) & 0xFFFF;
	const int64_t a = v00 + (((v10 - v00) * sx) >> 16);
	const int64_t b = v01 + (((v11 - v01) * sx) >> 16);
	return int32_t(a + (((b - a) * sz) >> 16));
}

uint32_t hash5(uint32_t seed, int32_t x, int32_t y, int32_t z, uint32_t salt) {
	uint32_t h = seed * 0x9E3779B1u ^ uint32_t(x) * 0x85EBCA77u ^ uint32_t(y) * 0x165667B1u ^ uint32_t(z) * 0xC2B2AE3Du ^ salt * 0x27D4EB2Fu;
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	h *= 0x297A2D39u;
	h ^= h >> 15;
	return h;
}

inline int64_t smooth_weight(int32_t v, int cell_log2) {
	int64_t w = v & ((1 << cell_log2) - 1);
	w = w << (16 - cell_log2);  // cell_log2 <= 16
	return (w * w * (3 * 65536 - 2 * w)) >> 32;
}

// 3D value noise on a lattice of 2^cell_log2 voxels, smoothstep-blended (trilinear), in 0..65535.
// Blended along z, then y, then x (so a row along x needs one blend per voxel: NoiseBlock::row).
// Each blend is convex with floor rounding: a value never leaves the range of its cell's eight
// corners, which is what lets classify_brick prove a brick cave-free.
inline int64_t lerp16(int64_t a, int64_t b, int64_t w) {
	return a + (((b - a) * w) >> 16);
}

int32_t value_noise3(uint32_t seed, int32_t x, int32_t y, int32_t z, int cell_log2, uint32_t salt) {
	const int32_t ix = x >> cell_log2, iy = y >> cell_log2, iz = z >> cell_log2;
	const int64_t sx = smooth_weight(x, cell_log2), sy = smooth_weight(y, cell_log2), sz = smooth_weight(z, cell_log2);
	int64_t f[2];
	for (int dx = 0; dx < 2; ++dx) {
		int64_t e[2];
		for (int dy = 0; dy < 2; ++dy) {
			const int64_t v0 = hash5(seed, ix + dx, iy + dy, iz, salt) & 0xFFFF;
			const int64_t v1 = hash5(seed, ix + dx, iy + dy, iz + 1, salt) & 0xFFFF;
			e[dy] = lerp16(v0, v1, sz);
		}
		f[dx] = lerp16(e[0], e[1], sy);
	}
	return int32_t(lerp16(f[0], f[1], sx));
}

// value_noise3 with the corner hashes of one brick's cells computed once (fill_brick): the same
// integer maths, so the same bits. At most 4 corners per axis (a brick spans <= 2 cells at the levels
// that carve caves).
struct NoiseBlock {
	int cl = 0;
	int32_t base[3] = { 0, 0, 0 };
	int n[3] = { 0, 0, 0 };
	int32_t v[64] = {};
	int32_t mn = 65535, mx = 0;
	void init(uint32_t seed, const int32_t lo[3], const int32_t hi[3], int cell_log2, uint32_t salt) {
		cl = cell_log2;
		for (int k = 0; k < 3; ++k) {
			base[k] = lo[k] >> cl;
			n[k] = std::min(4, (hi[k] >> cl) + 2 - base[k]);
		}
		mn = 65535;
		mx = 0;
		for (int z = 0; z < n[2]; ++z) {
			for (int y = 0; y < n[1]; ++y) {
				for (int x = 0; x < n[0]; ++x) {
					const int32_t h = int32_t(hash5(seed, base[0] + x, base[1] + y, base[2] + z, salt) & 0xFFFF);
					v[x + 4 * (y + 4 * z)] = h;
					mn = std::min(mn, h);
					mx = std::max(mx, h);
				}
			}
		}
	}
	// The range of the noise over a brick: its value at the centre voxel `c` plus the most it can
	// change within `ext` level-0 voxels on each axis (smoothstep slope <= 1.5 times the largest
	// corner difference along that axis, over a cell of 2^cl), plus a margin for integer rounding;
	// clipped to the corners' range. Conservative: a value outside it cannot occur in the brick.
	void range(const int32_t c[3], int32_t ext, int32_t &lo, int32_t &hi) const {
		const int32_t e[3] = { ext, ext, ext };
		range(c, e, lo, hi);
	}
	void range(const int32_t c[3], const int32_t ext[3], int32_t &lo, int32_t &hi) const {
		int64_t edge[3] = { 0, 0, 0 };
		for (int z = 0; z < n[2]; ++z) {
			for (int y = 0; y < n[1]; ++y) {
				for (int x = 0; x < n[0]; ++x) {
					const int32_t w = v[x + 4 * (y + 4 * z)];
					if (x + 1 < n[0]) {
						edge[0] = std::max<int64_t>(edge[0], std::abs(v[x + 1 + 4 * (y + 4 * z)] - w));
					}
					if (y + 1 < n[1]) {
						edge[1] = std::max<int64_t>(edge[1], std::abs(v[x + 4 * (y + 1 + 4 * z)] - w));
					}
					if (z + 1 < n[2]) {
						edge[2] = std::max<int64_t>(edge[2], std::abs(v[x + 4 * (y + 4 * (z + 1))] - w));
					}
				}
			}
		}
		const int64_t cell2 = int64_t(2) << cl;
		int64_t b = 32;
		for (int k = 0; k < 3; ++k) {
			b += (3 * edge[k] * ext[k] + cell2 - 1) / cell2;
		}
		const int64_t vc = at(c[0], c[1], c[2]);
		lo = int32_t(std::max<int64_t>(mn, vc - b));
		hi = int32_t(std::min<int64_t>(mx, vc + b));
	}
	// The z- and y-blended value at each x corner of the block, for the row (y, z): then the noise
	// at any x of the row is lerp16(f[i], f[i + 1], smooth_weight(x)) with i = (x >> cl) - base[0].
	void row(int32_t y, int32_t z, int64_t f[4]) const {
		const int iy = (y >> cl) - base[1], iz = (z >> cl) - base[2];
		const int64_t sy = smooth_weight(y, cl), sz = smooth_weight(z, cl);
		for (int i = 0; i < n[0]; ++i) {
			const int64_t e0 = lerp16(v[i + 4 * (iy + 4 * iz)], v[i + 4 * (iy + 4 * (iz + 1))], sz);
			const int64_t e1 = lerp16(v[i + 4 * (iy + 1 + 4 * iz)], v[i + 4 * (iy + 1 + 4 * (iz + 1))], sz);
			f[i] = lerp16(e0, e1, sy);
		}
	}
	int32_t at(int32_t x, int32_t y, int32_t z) const {
		int64_t f[4];
		row(y, z, f);
		const int ix = (x >> cl) - base[0];
		return int32_t(lerp16(f[ix], f[ix + 1], smooth_weight(x, cl)));
	}
};

// Caves (PerfAndVisuals D11: 3D noise only in a band under the surface; Docs/CavePlan.md).
// Tunnels where two noises are both near their middle (the meeting of two zero-sets is a line);
// they may break the surface (entrances). Chambers where a two-octave noise is high, from 4 m down.
// Only levels up to TerrainGen::cave_max_level() (default 1) carve them: farther rings stay solid.
// Ring 0 carves the whole band; rings 1+ only tunnels in the top CAVE_DEPTH_SHALLOW, so entrances
// show from afar without generating the 40 m band (CavePlan.md decision 5).
constexpr int32_t CAVE_DEPTH_MAX = 800;      // 40 m under the surface (ring 0)
constexpr int32_t CAVE_DEPTH_SHALLOW = 100;  // 5 m (rings 1+: tunnels only)
inline int32_t cave_depth_max(int level) { return level == 0 ? CAVE_DEPTH_MAX : CAVE_DEPTH_SHALLOW; }
constexpr int32_t CHAMBER_DEPTH_MIN = 80;    // 4 m
constexpr int TUNNEL_LOG2 = 9;               // 25.6 m lattice
constexpr int32_t TUNNEL_WIDTH = 1800;       // |noise - 32768| under this on both noises
constexpr int CHAMBER_LOG2_A = 8, CHAMBER_LOG2_B = 6;  // 12.8 m and 3.2 m
constexpr int32_t CHAMBER_THRESHOLD = 50000;

// One brick's cave noises (corners hashed once) and which kinds of cave it may hold: a false flag
// proves no voxel of the brick meets that condition, so fill skips it (and classify keeps the
// brick uniform when both are false). The GLSL port computes the same flags.
} // namespace

// An ore deposit (below): its middle and how far it reaches at most, in quarter voxels.
struct Deposit {
	int32_t c[3] = { 0, 0, 0 };
	int32_t r = 0;  // 0: none
	Value v = 0;
};

struct CaveBlocks {
	NoiseBlock t1, t2, ca, cb;
	bool tunnels = false, chambers = false;
};

namespace {

// `chart`: the planet's (its noise points are the world's, in quarter voxels), or null.
bool cave_blocks(uint32_t seed, int max_level, const PlanetFace *chart, int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax, CaveBlocks &out) {
	out.tunnels = out.chambers = false;
	if (level > max_level) {
		return false;
	}
	const int32_t s = 1 << level, half = s >> 1;
	int32_t lo[3] = { bx * 16 * s + half, by * 16 * s + half, bz * 16 * s + half };
	int32_t hi[3] = { lo[0] + 15 * s, lo[1] + 15 * s, lo[2] + 15 * s };
	const int32_t dmin = hmin - hi[1], dmax = hmax - lo[1];
	if (dmax < 0 || dmin > cave_depth_max(level)) {
		return false;
	}
	int32_t c[3] = { lo[0] + 7 * s, lo[1] + 7 * s, lo[2] + 7 * s };
	int32_t ext[3] = { 8 * s, 8 * s, 8 * s };
	int shift = 0;
	if (chart) {
		// The brick is turned in the noise's space: the box around its corners (and a voxel).
		shift = PLANET_NOISE_SHIFT;
		const double w = 16.0 * s, g0[3] = { bx * w, by * w, bz * w };
		double d[3];
		planet_dir(*chart, g0[0] + 0.5 * w, g0[2] + 0.5 * w, d);
		planet_cave_point(d, g0[1] + 0.5 * w, c);
		for (int k = 0; k < 3; ++k) {
			lo[k] = hi[k] = c[k];
		}
		for (int i = 0; i < 4; ++i) {
			planet_dir(*chart, g0[0] + (i & 1) * w, g0[2] + (i >> 1) * w, d);
			for (int j = 0; j < 2; ++j) {
				int32_t p[3];
				planet_cave_point(d, g0[1] + j * w, p);
				for (int k = 0; k < 3; ++k) {
					lo[k] = std::min(lo[k], p[k] - 4);
					hi[k] = std::max(hi[k], p[k] + 4);
				}
			}
		}
		for (int k = 0; k < 3; ++k) {
			ext[k] = std::max(hi[k] - c[k], c[k] - lo[k]);
		}
	}
	int32_t rl, rh;
	out.t1.init(seed, lo, hi, TUNNEL_LOG2 + shift, 210);
	out.t1.range(c, ext, rl, rh);
	if (rl - 32768 < TUNNEL_WIDTH && rh - 32768 > -TUNNEL_WIDTH) {
		out.t2.init(seed, lo, hi, TUNNEL_LOG2 + shift, 211);
		out.t2.range(c, ext, rl, rh);
		out.tunnels = rl - 32768 < TUNNEL_WIDTH && rh - 32768 > -TUNNEL_WIDTH;
	}
	if (level == 0 && dmax >= CHAMBER_DEPTH_MIN) {
		int32_t al, ah, bl, bh;
		out.ca.init(seed, lo, hi, CHAMBER_LOG2_A + shift, 200);
		out.ca.range(c, ext, al, ah);
		out.cb.init(seed, lo, hi, CHAMBER_LOG2_B + shift, 201);
		out.cb.range(c, ext, bl, bh);
		out.chambers = (2 * ah + bh) / 3 > CHAMBER_THRESHOLD;
	}
	return out.tunnels || out.chambers;
}

struct Octave {
	int cell_log2;
	int32_t amp;  // level-0 voxels (5 cm)
};
// 2^14 voxels = 819 m hills of +-120 m, down to 0.8 m bumps of +-0.25 m.
constexpr Octave OCTAVES[] = { { 14, 2400 }, { 12, 1100 }, { 10, 320 }, { 8, 90 }, { 6, 22 }, { 4, 5 } };
constexpr int32_t BASE_HEIGHT = 1600;      // 80 m
constexpr int32_t MOUNTAIN_AMP = 7000;     // up to +350 m where the mountain mask is high
constexpr int32_t SNOW_LINE = 8400;        // 420 m
constexpr int32_t DIRT_DEPTH = 16;         // 0.8 m

constexpr uint32_t GRASS[2][4] = {
	{ rgb565(86, 140, 60), rgb565(98, 152, 64), rgb565(76, 128, 54), rgb565(104, 146, 70) },     // lush
	{ rgb565(128, 146, 70), rgb565(140, 150, 78), rgb565(116, 134, 64), rgb565(146, 156, 86) },  // dry
};
constexpr uint32_t DIRT[2] = { rgb565(120, 86, 58), rgb565(110, 78, 52) };
constexpr uint32_t ROCK_BANDS[6] = {
	rgb565(150, 128, 108), rgb565(178, 150, 112), rgb565(120, 104, 96),
	rgb565(196, 170, 130), rgb565(134, 112, 90), rgb565(160, 146, 132),
};
constexpr uint32_t CLIFF = rgb565(128, 124, 118);
constexpr uint32_t SNOW[2] = { rgb565(236, 240, 246), rgb565(222, 228, 238) };
constexpr uint32_t SAND[2] = { rgb565(204, 186, 140), rgb565(190, 172, 128) };

// Ore (Docs/PlanetPlan.md section 24; mirrored in shaders/terrain_gen.glslinc tg_ore_*). The planet's space (quarter
// voxels, planet_cave_point) is cut into cells of 12.8 m; some hold one deposit, wholly inside the cell, so a point
// asks its own cell only. A deposit is a lump: solid in its middle, ragged by a noise towards its rim. It takes the
// place of rock alone (a cliff's too), never of soil or a cave's air.
constexpr int ORE_CELL_LOG2 = 10;
constexpr uint32_t ORE_SHARE = 88;         // of 256 cells
constexpr int32_t ORE_REACH = 256;         // the most a deposit reaches from its middle: 3.2 m
constexpr int ORE_MAX_LEVEL = 2;           // coarser rings (from ~100 m away) show plain rock
constexpr int32_t ORE_DEPTH_FAR = 200;     // rings 1+: the top 10 m only (as the caves: deep down nothing is seen from there)
// (Where the noise would have to be over 0.73 there is as good as none: a deposit ends there, at 0.85 of its radius.)
inline int32_t ore_end(int32_t r) { return (r * 218) >> 8; }
constexpr int ORE_NOISE_LOG2 = 5;          // 40 cm
constexpr int32_t ORE_GOLD_Y = 4400;       // gold only below 40 m over the sea
constexpr uint32_t ORE_COLOURS[4] = { rgb565(44, 42, 46), rgb565(168, 84, 52), rgb565(64, 156, 126), rgb565(236, 188, 52) };

Deposit ore_deposit(uint32_t seed, int32_t x, int32_t y, int32_t z) {
	Deposit d;
	const uint32_t h = hash5(seed, x, y, z, 300);
	if ((h & 255u) >= ORE_SHARE) {
		return d;
	}
	const uint32_t p = hash5(seed, x, y, z, 301);
	constexpr int32_t ROOM = (1 << ORE_CELL_LOG2) - 2 * ORE_REACH;
	const int32_t cell[3] = { x, y, z };
	int64_t far2 = 0;
	for (int k = 0; k < 3; ++k) {
		d.c[k] = cell[k] * (1 << ORE_CELL_LOG2) + ORE_REACH + int32_t((p >> (10 * k)) & 1023u) * ROOM / 1024;
		far2 += int64_t(d.c[k]) * d.c[k];
	}
	const uint32_t kind = (h >> 8) & 255u;
	int ore = kind < 96 ? 0 : (kind < 176 ? 1 : (kind < 224 ? 2 : 3));
	constexpr int64_t GOLD_R = (int64_t(PLANET_R0_M / PLANET_VOXEL_M + 0.5) + ORE_GOLD_Y) * (1 << PLANET_NOISE_SHIFT);
	if (ore == 3 && far2 > GOLD_R * GOLD_R) {
		ore = 1;
	}
	d.r = 128 + int32_t((h >> 16) & 127u);  // 1.6 to 3.2 m
	d.r = ore == 3 ? d.r / 2 : d.r;
	d.v = make_value(ORE_COLOURS[ore], GMAT_COAL + uint32_t(ore));
	return d;
}

inline int32_t solid_threshold(int32_t s) {
	return (3 * s + 7) / 8;  // a coarse voxel is ground when >= 3/8 of its height span is
}

} // namespace

bool TerrainGen::cave_at(int level, int32_t px, int32_t py, int32_t pz, int32_t depth) const {
	if (level > cave_max_level_ || depth < 0 || depth > cave_depth_max(level) || sea_sealed(py, depth)) {
		return false;
	}
	if (planet_) {
		// The voxel as fill_brick makes it (the lattice at ring 0 is the brick's).
		const int32_t s = 1 << level, x = px >> level, y = py >> level, z = pz >> level;
		const int32_t bx = x >> 4, by = y >> 4, bz = z >> 4;
		CaveBlocks cv;
		if (!blocks(level, bx, by, bz, py + depth - 16 * s, py + depth + 16 * s, cv)) {
			return false;
		}
		uint8_t hit[BRICK_VOXELS];
		planet_cave_hits(level, bx, by, bz, cv, hit);
		const uint8_t b = hit[dense_index(x & 15, y & 15, z & 15)];
		return (b & 1) != 0 || ((b & 2) != 0 && depth >= CHAMBER_DEPTH_MIN);
	}
	const int32_t t1 = value_noise3(seed_, px, py, pz, TUNNEL_LOG2, 210) - 32768;
	if (t1 > -TUNNEL_WIDTH && t1 < TUNNEL_WIDTH) {
		const int32_t t2 = value_noise3(seed_, px, py, pz, TUNNEL_LOG2, 211) - 32768;
		if (t2 > -TUNNEL_WIDTH && t2 < TUNNEL_WIDTH) {
			return true;
		}
	}
	if (level != 0 || depth < CHAMBER_DEPTH_MIN) {
		return false;
	}
	const int32_t n = (2 * value_noise3(seed_, px, py, pz, CHAMBER_LOG2_A, 200) + value_noise3(seed_, px, py, pz, CHAMBER_LOG2_B, 201)) / 3;
	return n > CHAMBER_THRESHOLD;
}

bool TerrainGen::cave_possible(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax) const {
	CaveBlocks cb;
	return blocks(level, bx, by, bz, hmin, hmax, cb);
}

bool TerrainGen::blocks(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax, CaveBlocks &out) const {
	if (!planet_ || level != 0) {
		return cave_blocks(seed_, cave_max_level_, planet_ ? &chart_ : nullptr, level, bx, by, bz, hmin, hmax, out);
	}
	// Ring 0 on the planet: classify_brick asks, then fill_brick of the same brick, on the same thread. The answer is
	// kept, for it is the dear part of a brick of plain rock (the noises' samples: planet_cave_here).
	struct Last {
		uint32_t seed = 0;
		int32_t at[5] = { 0, 0, 0, 0, 0 };
		float q[4] = { 0, 0, 0, 0 };
		bool have = false, caves = false;
		CaveBlocks cv;
	};
	thread_local Last last;
	const int32_t at[5] = { bx, by, bz, hmin, hmax };
	if (!last.have || last.seed != seed_ || !std::equal(at, at + 5, last.at) || !std::equal(chart_q_, chart_q_ + 4, last.q)) {
		last.have = true;
		last.seed = seed_;
		std::copy(at, at + 5, last.at);
		std::copy(chart_q_, chart_q_ + 4, last.q);
		last.caves = cave_blocks(seed_, cave_max_level_, &chart_, 0, bx, by, bz, hmin, hmax, last.cv) && planet_cave_here(bx, by, bz, last.cv);
		if (!last.caves) {
			last.cv.tunnels = last.cv.chambers = false;
		}
	}
	if (last.caves) {
		out = last.cv;
	} else {
		out.tunnels = out.chambers = false;
	}
	return last.caves;
}

// The planet's cave noises (Docs/PlanetPlan.md section 16), sampled at world points. Ring 0 (this side
// only) samples them every CAVE_STEP voxels, at grid points the neighbouring bricks share, and blends
// between them: four noises at every voxel's own point would cost ~20 times as much, and over 4 voxels
// a noise bends by far less than a tunnel's width. Rings 1+ (the GPU's) sample every voxel.
constexpr int CAVE_STEP_LOG2 = 2;
constexpr int CAVE_LAT = (16 >> CAVE_STEP_LOG2) + 1;

// Ring 0's samples of a brick (planet_cave_hits blends between them).
void TerrainGen::planet_cave_lattice(int32_t bx, int32_t by, int32_t bz, const CaveBlocks &cv, CaveLattice &lat) const {
	constexpr int L = CAVE_LAT, STEP = 1 << CAVE_STEP_LOG2;
	std::memset(lat, 0, sizeof(lat));
	for (int z = 0; z < L; ++z) {
		for (int x = 0; x < L; ++x) {
			double d[3];
			planet_dir(chart_, bx * 16.0 + x * STEP, bz * 16.0 + z * STEP, d);
			for (int y = 0; y < L; ++y) {
				int32_t p[3];
				planet_cave_point(d, by * 16.0 + y * STEP, p);
				const int i = x + L * (y + L * z);
				if (cv.tunnels) {
					lat[0][i] = cv.t1.at(p[0], p[1], p[2]);
					lat[1][i] = cv.t2.at(p[0], p[1], p[2]);
				}
				if (cv.chambers) {
					lat[2][i] = cv.ca.at(p[0], p[1], p[2]);
					lat[3][i] = cv.cb.at(p[0], p[1], p[2]);
				}
			}
		}
	}
}

// May a voxel of a ring 0 brick be carved, by the samples around it? Every blend lies between the samples it is made
// of (mix rounds towards the lower one, never past it), so where no box of eight samples can, no voxel is: most
// bricks the noises' bounds (cave_blocks) could not clear are solid rock, and were filled voxel by voxel to find out.
bool TerrainGen::planet_cave_here(int32_t bx, int32_t by, int32_t bz, const CaveBlocks &cv) const {
	constexpr int L = CAVE_LAT;
	CaveLattice lat;
	planet_cave_lattice(bx, by, bz, cv, lat);
	for (int z = 0; z + 1 < L; ++z) {
		for (int y = 0; y + 1 < L; ++y) {
			for (int x = 0; x + 1 < L; ++x) {
				int32_t mn[4], mx[4];
				for (int k = 0; k < 4; ++k) {
					mn[k] = INT32_MAX;
					mx[k] = INT32_MIN;
					for (int c = 0; c < 8; ++c) {
						const int32_t v = lat[k][(x + (c & 1)) + L * ((y + ((c >> 1) & 1)) + L * (z + (c >> 2)))];
						mn[k] = std::min(mn[k], v);
						mx[k] = std::max(mx[k], v);
					}
				}
				auto around = [&](int k) { return mn[k] - 32768 < TUNNEL_WIDTH && mx[k] - 32768 > -TUNNEL_WIDTH; };
				if ((cv.tunnels && around(0) && around(1)) || (cv.chambers && (2 * mx[2] + mx[3]) / 3 > CHAMBER_THRESHOLD)) {
					return true;
				}
			}
		}
	}
	return false;
}

void TerrainGen::planet_cave_hits(int level, int32_t bx, int32_t by, int32_t bz, const CaveBlocks &cv, uint8_t *hit) const {
	const int32_t s = 1 << level;
	auto bits_of = [](int32_t t1, int32_t t2, int32_t a, int32_t b) {
		const bool tunnel = std::abs(t1 - 32768) < TUNNEL_WIDTH && std::abs(t2 - 32768) < TUNNEL_WIDTH;
		return uint8_t((tunnel ? 1 : 0) | ((2 * a + b) / 3 > CHAMBER_THRESHOLD ? 2 : 0));
	};
	if (level > 0) {
		for (int z = 0; z < 16; ++z) {
			for (int x = 0; x < 16; ++x) {
				double d[3];
				planet_dir(chart_, (bx * 16.0 + x + 0.5) * s, (bz * 16.0 + z + 0.5) * s, d);
				for (int y = 0; y < 16; ++y) {
					int32_t p[3];
					planet_cave_point(d, (by * 16.0 + y + 0.5) * s, p);
					hit[dense_index(x, y, z)] = cv.tunnels ? bits_of(cv.t1.at(p[0], p[1], p[2]), cv.t2.at(p[0], p[1], p[2]), 0, 0) : uint8_t(0);
				}
			}
		}
		return;
	}
	constexpr int L = CAVE_LAT, STEP = 1 << CAVE_STEP_LOG2;
	CaveLattice lat;
	planet_cave_lattice(bx, by, bz, cv, lat);
	// Blended along z, then y, then x, at the voxels' centres (odd eighths of a step).
	constexpr int SH = CAVE_STEP_LOG2 + 1;
	auto mix = [](int32_t a, int32_t b, int32_t w) { return a + (((b - a) * w) >> SH); };
	for (int z = 0; z < 16; ++z) {
		const int iz = z >> CAVE_STEP_LOG2;
		const int32_t wz = 2 * (z & (STEP - 1)) + 1;
		for (int y = 0; y < 16; ++y) {
			const int iy = y >> CAVE_STEP_LOG2;
			const int32_t wy = 2 * (y & (STEP - 1)) + 1;
			int32_t f[4][L];
			for (int k = 0; k < 4; ++k) {
				for (int x = 0; x < L; ++x) {
					const int i = x + L * (iy + L * iz);
					f[k][x] = mix(mix(lat[k][i], lat[k][i + L * L], wz), mix(lat[k][i + L], lat[k][i + L + L * L], wz), wy);
				}
			}
			for (int x = 0; x < 16; ++x) {
				const int ix = x >> CAVE_STEP_LOG2;
				const int32_t wx = 2 * (x & (STEP - 1)) + 1;
				hit[dense_index(x, y, z)] = bits_of(mix(f[0][ix], f[0][ix + 1], wx), mix(f[1][ix], f[1][ix + 1], wx),
						mix(f[2][ix], f[2][ix + 1], wx), mix(f[3][ix], f[3][ix + 1], wx));
			}
		}
	}
}

int32_t TerrainGen::height(int32_t x, int32_t z, int level) const {
	if (planet_) {
		// The column's centre (brick_column samples level-L columns at their centre; level 0 at x).
		const double a = double(x) + (level == 0 ? 0.5 : 0.0), b = double(z) + (level == 0 ? 0.5 : 0.0);
		if (std::abs(a) > PLANET_T_MAX * PLANET_FACE_HALF || std::abs(b) > PLANET_T_MAX * PLANET_FACE_HALF) {
			return PLANET_AIR_HEIGHT;
		}
		double d[3];
		planet_dir(chart_, a, b, d);
		int32_t p[3];
		planet_noise_point(d, p);
		return planet_height(p, level);
	}
	int64_t h = BASE_HEIGHT;
	uint32_t salt = 1;
	for (const Octave &o : OCTAVES) {
		if (o.cell_log2 >= level + 1) {
			h += (int64_t(value_noise(seed_, x, z, o.cell_log2, salt) - 32768) * o.amp) >> 15;
		}
		salt++;
	}
	// Mountains where a very low frequency mask is high, sharpened by the 2^13 octave.
	const int64_t mask = value_noise(seed_, x, z, 16, 100);
	if (mask > 34000) {
		const int64_t ridge = value_noise(seed_, x, z, 13, 101);
		h += ((mask - 34000) * MOUNTAIN_AMP / (65535 - 34000)) * (32768 + ridge) >> 16;
	}
	return int32_t(h);
}

// The planet (Docs/PlanetPlan.md section 3): more land than the flat world (its base is nearer the
// sea), lower mountains (a 2 km planet). Mirrored in shaders/planet.glslinc tg_planet_height.
constexpr int32_t PLANET_BASE_HEIGHT = 2900;   // 145 m: the sea at 180 m covers about half
constexpr int32_t PLANET_MOUNTAIN_AMP = 4000;  // up to +200 m
// The flat world's octaves with the two finest calmer: 3D value noise on the sphere is steeper than the
// 2D noise along a row (up to ~sqrt(3)), and with 22 and 5 neighbouring columns differed by 2 voxels
// all over gentle ground (cliff rock speckled on the grass).
constexpr Octave PLANET_OCTAVES[] = { { 14, 2400 }, { 12, 1100 }, { 10, 320 }, { 8, 90 }, { 6, 14 }, { 4, 2 } };

int32_t TerrainGen::planet_height(const int32_t p[3], int level) const {
	int64_t h = PLANET_BASE_HEIGHT;
	uint32_t salt = 1;
	for (const Octave &o : PLANET_OCTAVES) {
		if (o.cell_log2 >= level + 1) {
			h += (int64_t(value_noise3(seed_, p[0], p[1], p[2], o.cell_log2 + PLANET_NOISE_SHIFT, salt) - 32768) * o.amp) >> 15;
		}
		salt++;
	}
	const int64_t mask = value_noise3(seed_, p[0], p[1], p[2], 14 + PLANET_NOISE_SHIFT, 100);
	if (mask > 34000) {
		const int64_t ridge = value_noise3(seed_, p[0], p[1], p[2], 12 + PLANET_NOISE_SHIFT, 101);
		h += ((mask - 34000) * PLANET_MOUNTAIN_AMP / (65535 - 34000)) * (32768 + ridge) >> 16;
	}
	return int32_t(h);
}

// brick_column's heights on the planet, the same bits as height() a column at a time: the noises' corners are
// hashed once for the brick (eight noises of eight corners each at every one of 324 columns before), and the
// grid's tangents once a row. False where a noise's cells are too many for it (coarse levels).
bool TerrainGen::planet_brick_heights(int level, int32_t bx, int32_t bz, BrickColumn &out) const {
	const int32_t s = 1 << level;
	const double half = level == 0 ? 0.5 : double(s >> 1);
	double wa[18], wb[18];
	for (int i = 0; i < 18; ++i) {
		const double a = double((bx * 16 + i - 1) * s) + half, b = double((bz * 16 + i - 1) * s) + half;
		if (std::abs(a) > PLANET_T_MAX * PLANET_FACE_HALF || std::abs(b) > PLANET_T_MAX * PLANET_FACE_HALF) {
			return false;
		}
		wa[i] = planet_warp(a / PLANET_FACE_HALF);
		wb[i] = planet_warp(b / PLANET_FACE_HALF);
	}
	int32_t p[324][3];
	int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	for (int z = 0; z < 18; ++z) {
		for (int x = 0; x < 18; ++x) {
			double d[3], len2 = 0;  // planet_dir
			for (int c = 0; c < 3; ++c) {
				d[c] = chart_.n[c] + wa[x] * chart_.u[c] + wb[z] * chart_.v[c];
				len2 += d[c] * d[c];
			}
			const double inv = 1.0 / std::sqrt(len2);
			for (int c = 0; c < 3; ++c) {
				d[c] *= inv;
			}
			int32_t *q = p[z * 18 + x];
			planet_noise_point(d, q);
			for (int c = 0; c < 3; ++c) {
				lo[c] = std::min(lo[c], q[c]);
				hi[c] = std::max(hi[c], q[c]);
			}
		}
	}
	constexpr int N = int(std::size(PLANET_OCTAVES));
	NoiseBlock oct[N], mask, ridge;
	auto fits = [&](int cl) {
		for (int c = 0; c < 3; ++c) {
			if ((hi[c] >> cl) - (lo[c] >> cl) > 2) {
				return false;  // a NoiseBlock holds four corners an axis
			}
		}
		return true;
	};
	for (int o = 0; o < N; ++o) {
		if (PLANET_OCTAVES[o].cell_log2 >= level + 1) {
			if (!fits(PLANET_OCTAVES[o].cell_log2 + PLANET_NOISE_SHIFT)) {
				return false;
			}
			oct[o].init(seed_, lo, hi, PLANET_OCTAVES[o].cell_log2 + PLANET_NOISE_SHIFT, uint32_t(o + 1));
		}
	}
	mask.init(seed_, lo, hi, 14 + PLANET_NOISE_SHIFT, 100);
	bool have_ridge = false;
	for (int i = 0; i < 324; ++i) {
		const int32_t *q = p[i];
		int64_t h = PLANET_BASE_HEIGHT;  // planet_height
		for (int o = 0; o < N; ++o) {
			if (PLANET_OCTAVES[o].cell_log2 >= level + 1) {
				h += (int64_t(oct[o].at(q[0], q[1], q[2]) - 32768) * PLANET_OCTAVES[o].amp) >> 15;
			}
		}
		const int64_t m = mask.at(q[0], q[1], q[2]);
		if (m > 34000) {
			if (!have_ridge) {
				have_ridge = true;
				ridge.init(seed_, lo, hi, 12 + PLANET_NOISE_SHIFT, 101);
			}
			h += ((m - 34000) * PLANET_MOUNTAIN_AMP / (65535 - 34000)) * (32768 + int64_t(ridge.at(q[0], q[1], q[2]))) >> 16;
		}
		out.h[i] = int32_t(h);
		const int x = i % 18, z = i / 18;
		if (x > 0 && x < 17 && z > 0 && z < 17) {
			out.hmin = std::min(out.hmin, int32_t(h));
			out.hmax = std::max(out.hmax, int32_t(h));
		}
	}
	return true;
}

void TerrainGen::brick_column(int level, int32_t bx, int32_t bz, BrickColumn &out) const {
	out.level = level;
	out.bx = bx;
	out.bz = bz;
	const int32_t s = 1 << level, half = s >> 1;
	out.hmin = INT32_MAX;
	out.hmax = INT32_MIN;
	if (planet_ && planet_brick_heights(level, bx, bz, out)) {
		return;
	}
	for (int z = -1; z <= 16; ++z) {
		for (int x = -1; x <= 16; ++x) {
			const int32_t cx = (bx * 16 + x) * s + half, cz = (bz * 16 + z) * s + half;
			const int32_t h = height(cx, cz, level);
			out.h[(z + 1) * 18 + (x + 1)] = h;
			if (x >= 0 && x < 16 && z >= 0 && z < 16) {
				out.hmin = std::min(out.hmin, h);
				out.hmax = std::max(out.hmax, h);
			}
		}
	}
}

const char *material_name(uint32_t m) {
	switch (m) {
		case GMAT_GRASS: return "turf";
		case GMAT_DIRT: return "dirt";
		case GMAT_ROCK: return "rock";
		case GMAT_SAND: return "sand";
		case GMAT_SNOW: return "snow";
		case GMAT_COAL: return "coal";
		case GMAT_IRON: return "iron ore";
		case GMAT_COPPER: return "copper ore";
		case GMAT_GOLD: return "gold ore";
		case GMAT_GLASS: return "glass";
		default: return "";
	}
}

// The ball around the brick (its cells are up to 1.1 times as wide as high, and skewed) against the deposits of the
// cells it reaches into.
bool TerrainGen::ore_possible(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax) const {
	Deposit found[8];
	return ore_near(level, bx, by, bz, hmin, hmax, found) > 0;
}

int TerrainGen::ore_near(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax, Deposit found[8]) const {
	if (!planet_ || level > ORE_MAX_LEVEL) {
		return 0;
	}
	const int32_t s = 1 << level;
	if (hmax < by * 16 * s || (level > 0 && hmin - (by * 16 + 16) * s > ORE_DEPTH_FAR)) {
		return 0;
	}
	double d[3];
	int32_t c[3];
	planet_dir(chart_, (bx * 16.0 + 8.0) * s, (bz * 16.0 + 8.0) * s, d);
	planet_cave_point(d, (by * 16.0 + 8.0) * s, c);
	const int32_t reach = 60 * s + 4;  // from its middle to its corners: 32 * s along each axis, a tenth more across
	int32_t lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		lo[k] = (c[k] - reach) >> ORE_CELL_LOG2;
		hi[k] = (c[k] + reach) >> ORE_CELL_LOG2;
	}
	int n = 0;  // (two cells an axis at most: 2 * reach is under a cell)
	for (int32_t z = lo[2]; z <= hi[2]; ++z) {
		for (int32_t y = lo[1]; y <= hi[1]; ++y) {
			for (int32_t x = lo[0]; x <= hi[0]; ++x) {
				const Deposit o = ore_deposit(seed_, x, y, z);
				const int64_t dx = c[0] - o.c[0], dy = c[1] - o.c[1], dz = c[2] - o.c[2], r = ore_end(o.r) + reach;
				if (o.r > 0 && dx * dx + dy * dy + dz * dz <= r * r) {
					found[n++] = o;
				}
			}
		}
	}
	return n;
}

void TerrainGen::ore_within(uint32_t seed, const double p[3], double radius, std::vector<OreLump> &out) {
	constexpr double Q = PLANET_VOXEL_M / (1 << PLANET_NOISE_SHIFT);  // metres a quarter voxel
	int32_t lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		lo[k] = int32_t(std::floor((p[k] - radius) / Q)) >> ORE_CELL_LOG2;
		hi[k] = int32_t(std::floor((p[k] + radius) / Q)) >> ORE_CELL_LOG2;
	}
	for (int32_t z = lo[2]; z <= hi[2]; ++z) {
		for (int32_t y = lo[1]; y <= hi[1]; ++y) {
			for (int32_t x = lo[0]; x <= hi[0]; ++x) {
				const Deposit o = ore_deposit(seed, x, y, z);
				if (o.r <= 0) {
					continue;
				}
				OreLump l;
				double d2 = 0;
				for (int k = 0; k < 3; ++k) {
					l.at[k] = o.c[k] * Q;
					d2 += (l.at[k] - p[k]) * (l.at[k] - p[k]);
				}
				if (d2 <= radius * radius) {
					l.radius = ore_end(o.r) * Q;
					l.material = value_material(o.v);
					out.push_back(l);
				}
			}
		}
	}
}

// The brick's rock that is ore, once it is filled. Deposits never touch one another (each is inside its cell).
void TerrainGen::add_ore(const BrickColumn &col, int32_t by, Value *dense) const {
	const int32_t s = 1 << col.level, half = s >> 1;
	Deposit near[8];
	const int n = ore_near(col.level, col.bx, by, col.bz, col.hmin, col.hmax, near);
	if (n == 0) {
		return;
	}
	const int64_t along = 32 * s + 4;  // half a column, in quarter voxels
	double wa[16], wb[16];  // planet_dir, its tangents once a row
	for (int i = 0; i < 16; ++i) {
		wa[i] = planet_warp((col.bx * 16.0 + i + 0.5) * s / PLANET_FACE_HALF);
		wb[i] = planet_warp((col.bz * 16.0 + i + 0.5) * s / PLANET_FACE_HALF);
	}
	for (int z = 0; z < 16; ++z) {
		for (int x = 0; x < 16; ++x) {
			double d[3], len2 = 0;
			int32_t mid[3];
			for (int k = 0; k < 3; ++k) {
				d[k] = chart_.n[k] + wa[x] * chart_.u[k] + wb[z] * chart_.v[k];
				len2 += d[k] * d[k];
			}
			const double inv = 1.0 / std::sqrt(len2);
			for (int k = 0; k < 3; ++k) {
				d[k] *= inv;
			}
			planet_cave_point(d, (by * 16.0 + 8.0) * s, mid);
			for (int i = 0; i < n; ++i) {
				const Deposit &o = near[i];
				const int64_t mx = mid[0] - o.c[0], my = mid[1] - o.c[1], mz = mid[2] - o.c[2], r2 = int64_t(o.r) * o.r, end = ore_end(o.r);
				if (mx * mx + my * my + mz * mz >= (end + along) * (end + along)) {
					continue;
				}
				for (int y = 0; y < 16; ++y) {
					Value &v = dense[dense_index(x, y, z)];
					if (value_material(v) != GMAT_ROCK || (col.level > 0 && col.at(x, z) - ((by * 16 + y) * s + half) > ORE_DEPTH_FAR)) {
						continue;
					}
					int32_t p[3];
					planet_cave_point(d, (by * 16.0 + y + 0.5) * s, p);
					const int64_t dx = p[0] - o.c[0], dy = p[1] - o.c[1], dz = p[2] - o.c[2], d2 = dx * dx + dy * dy + dz * dz;
					if (d2 < end * end && int64_t(value_noise3(seed_, p[0], p[1], p[2], ORE_NOISE_LOG2, 302)) * r2 > d2 * 65536) {
						v = o.v;
					}
				}
			}
		}
	}
}

Value TerrainGen::value_for(int level, int32_t x, int32_t z, int32_t y_lo, int32_t h, int32_t slope, bool surface) const {
	const int32_t s = 1 << level;
	// Depth of the voxel centre under the surface, in half level-0 voxels.
	const int32_t depth2 = 2 * h - (2 * y_lo + s);
	if (planet_ && (surface || depth2 <= 4 || y_lo + s > h - DIRT_DEPTH)) {
		return planet_value_for(level, x, z, h, slope, surface || depth2 <= 4);
	}
	if (surface || depth2 <= 4) {
		if (slope * 4 > s * 5) {
			return make_value(CLIFF, GMAT_ROCK);  // steep: bare rock
		}
		if (h < SEA_LEVEL + SEA_BEACH) {
			return make_value(SAND[hash4(seed_, x >> 3, z >> 3, 12) & 1], GMAT_SAND);
		}
		if (h > SNOW_LINE + int32_t(hash4(seed_, x >> 6, z >> 6, 7) & 255) * 4) {
			return make_value(SNOW[hash4(seed_, x >> 3, z >> 3, 8) & 1], GMAT_SNOW);
		}
		const int dry = value_noise(seed_, x, z, 11, 9) > 40000 ? 1 : 0;
		return make_value(GRASS[dry][hash4(seed_, x >> 3, z >> 3, 10) & 3], GMAT_GRASS);
	}
	if (y_lo + s > h - DIRT_DEPTH) {
		return make_value(DIRT[hash4(seed_, x >> 2, z >> 2, 11) & 1], GMAT_DIRT);
	}
	// Strata by absolute height, in bands that never split a brick at this level.
	const int32_t band = fdiv(y_lo, std::max<int32_t>(32, 16 * s));
	return make_value(ROCK_BANDS[uint32_t(band) % 6u], GMAT_ROCK);
}

// The planet's surface materials (Docs/PlanetPlan.md section 10): as value_for, but every patch (grass
// shades, sand, snow, dry land, dirt) is picked from the column's point on the sphere (the noise point
// planet_height uses), never from the face's grid: patches counted on the grid are squares on it,
// diamonds where the grid is skewed near a cube corner, and they jumped at the faces' edges. Grass
// shades: two smooth 3D noises (~0.4 m cells) thresholded together, four irregular blobs. Mirrored in
// shaders/terrain_gen.glslinc tg_value_for.
Value TerrainGen::planet_value_for(int level, int32_t x, int32_t z, int32_t h, int32_t slope, bool top) const {
	const int32_t s = 1 << level;
	double d[3];
	planet_dir(chart_, double(x) + 0.5 * double(s), double(z) + 0.5 * double(s), d);
	int32_t p[3];
	planet_noise_point(d, p);
	auto blob = [&](int cell_log2, uint32_t salt) { return value_noise3(seed_, p[0], p[1], p[2], cell_log2 + PLANET_NOISE_SHIFT, salt) > 32768 ? 1u : 0u; };
	if (top) {
		if (slope * 4 > s * 5) {
			return make_value(CLIFF, GMAT_ROCK);  // steep: bare rock
		}
		if (h < SEA_LEVEL + SEA_BEACH) {
			return make_value(SAND[blob(3, 112)], GMAT_SAND);
		}
		if (h > SNOW_LINE + int32_t(value_noise3(seed_, p[0], p[1], p[2], 6 + PLANET_NOISE_SHIFT, 7) >> 8) * 4) {
			return make_value(SNOW[blob(3, 113)], GMAT_SNOW);
		}
		const int dry = value_noise3(seed_, p[0], p[1], p[2], 11 + PLANET_NOISE_SHIFT, 9) > 40000 ? 1 : 0;
		return make_value(GRASS[dry][blob(3, 110) | (blob(3, 111) << 1)], GMAT_GRASS);
	}
	return make_value(DIRT[blob(2, 114)], GMAT_DIRT);
}

NodeKind TerrainGen::classify_brick(const BrickColumn &col, int32_t by, Value &uniform) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s);
	const int32_t y0 = by * 16 * s;  // level-0 bottom of the brick
	if (col.hmax < y0 + th) {
		return NodeKind::Empty;
	}
	const int32_t top = y0 + 16 * s;
	// Every voxel solid, none at the surface, none in the dirt layer, no cave: one rock band.
	if (col.hmin >= top + th && top <= col.hmin - DIRT_DEPTH && 2 * col.hmin - (2 * (top - s) + s) > 4 &&
			!cave_possible(col.level, col.bx, by, col.bz, col.hmin, col.hmax) && !ore_possible(col.level, col.bx, by, col.bz, col.hmin, col.hmax)) {
		uniform = value_for(col.level, col.bx * 16 * s, col.bz * 16 * s, y0, col.hmin, 0, false);
		return NodeKind::Uniform;
	}
	return NodeKind::Mixed;
}

void TerrainGen::fill_brick(const BrickColumn &col, int32_t by, Value *dense) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s), half = s >> 1;
	CaveBlocks cv;
	const bool caves = blocks(col.level, col.bx, by, col.bz, col.hmin, col.hmax, cv);
	const int32_t top_y = (by * 16 + 16) * s;
	if (planet_ && !caves && col.hmin >= top_y + th && top_y <= col.hmin - DIRT_DEPTH && 2 * col.hmin - (2 * (top_y - s) + s) > 4) {
		// One rock band (classify_brick) but for the ore: most of the bricks a deposit may reach into.
		std::fill(dense, dense + BRICK_VOXELS, value_for(col.level, col.bx * 16 * s, col.bz * 16 * s, by * 16 * s, col.hmin, 0, false));
		add_ore(col, by, dense);
		return;
	}
	// Where the cave noises carve (before the depth band), row by row along x: one blend per voxel
	// and noise. Bit 0: a tunnel; bit 1: a chamber. As cave_at.
	uint8_t hit[BRICK_VOXELS];
	if (caves && planet_) {
		planet_cave_hits(col.level, col.bx, by, col.bz, cv, hit);
	} else if (caves) {
		int64_t w[16];
		for (int x = 0; x < 16; ++x) {
			w[x] = smooth_weight((col.bx * 16 + x) * s + half, TUNNEL_LOG2);
		}
		int64_t wa[16], wb[16];
		for (int x = 0; x < 16; ++x) {
			wa[x] = smooth_weight((col.bx * 16 + x) * s + half, CHAMBER_LOG2_A);
			wb[x] = smooth_weight((col.bx * 16 + x) * s + half, CHAMBER_LOG2_B);
		}
		for (int z = 0; z < 16; ++z) {
			const int32_t pz = (col.bz * 16 + z) * s + half;
			for (int y = 0; y < 16; ++y) {
				const int32_t py = (by * 16 + y) * s + half;
				int64_t f1[4], f2[4], fa[4], fb[4];
				if (cv.tunnels) {
					cv.t1.row(py, pz, f1);
					cv.t2.row(py, pz, f2);
				}
				if (cv.chambers) {
					cv.ca.row(py, pz, fa);
					cv.cb.row(py, pz, fb);
				}
				for (int x = 0; x < 16; ++x) {
					const int32_t px = (col.bx * 16 + x) * s + half;
					uint8_t bits = 0;
					if (cv.tunnels) {
						const int i1 = (px >> TUNNEL_LOG2) - cv.t1.base[0];
						const int64_t a = lerp16(f1[i1], f1[i1 + 1], w[x]) - 32768;
						if (a > -TUNNEL_WIDTH && a < TUNNEL_WIDTH) {
							const int i2 = (px >> TUNNEL_LOG2) - cv.t2.base[0];
							const int64_t b = lerp16(f2[i2], f2[i2 + 1], w[x]) - 32768;
							bits |= (b > -TUNNEL_WIDTH && b < TUNNEL_WIDTH) ? 1 : 0;
						}
					}
					if (cv.chambers) {
						const int ia = (px >> CHAMBER_LOG2_A) - cv.ca.base[0], ib = (px >> CHAMBER_LOG2_B) - cv.cb.base[0];
						const int64_t na = lerp16(fa[ia], fa[ia + 1], wa[x]), nb = lerp16(fb[ib], fb[ib + 1], wb[x]);
						bits |= (2 * na + nb) / 3 > CHAMBER_THRESHOLD ? 2 : 0;
					}
					hit[dense_index(x, y, z)] = bits;
				}
			}
		}
	}
	auto cave = [&](int x, int y, int z, int32_t depth) {
		if (depth < 0 || depth > cave_depth_max(col.level) || sea_sealed((by * 16 + y) * s + half, depth)) {
			return false;
		}
		const uint8_t b = hit[dense_index(x, y, z)];
		return (b & 1) != 0 || ((b & 2) != 0 && depth >= CHAMBER_DEPTH_MIN);
	};
	for (int z = 0; z < 16; ++z) {
		for (int x = 0; x < 16; ++x) {
			const int32_t h = col.at(x, z);
			const int32_t slope = std::max({ std::abs(col.at(x + 1, z) - h), std::abs(col.at(x - 1, z) - h), std::abs(col.at(x, z + 1) - h), std::abs(col.at(x, z - 1) - h) });
			const int32_t wx = (col.bx * 16 + x) * s, wz = (col.bz * 16 + z) * s;
			// The planet's surface and dirt have one value a column (several noises each): worked out once.
			Value top_v = 0, dirt_v = 0;
			bool have_top = false, have_dirt = false;
			for (int y = 0; y < 16; ++y) {
				const int32_t y_lo = (by * 16 + y) * s;
				Value v = 0;
				if (h >= y_lo + th) {
					const bool surface = h < y_lo + s + th;  // the voxel above is air
					// A cave voxel is air, judged at the voxel's centre.
					if (!caves || !cave(x, y, z, h - (y_lo + half))) {
						const bool top = surface || 2 * h - (2 * y_lo + s) <= 4;  // as value_for
						if (planet_ && top) {
							v = have_top ? top_v : (top_v = planet_value_for(col.level, wx, wz, h, slope, true));
							have_top = true;
						} else if (planet_ && y_lo + s > h - DIRT_DEPTH) {
							v = have_dirt ? dirt_v : (dirt_v = planet_value_for(col.level, wx, wz, h, slope, false));
							have_dirt = true;
						} else {
							v = value_for(col.level, wx, wz, y_lo, h, slope, surface);
						}
					}
				}
				dense[dense_index(x, y, z)] = v;
			}
		}
	}
	add_ore(col, by, dense);
}

Value TerrainGen::voxel(int level, int32_t x, int32_t y, int32_t z) const {
	BrickColumn col;
	const int32_t bx = fdiv(x, 16), bz = fdiv(z, 16);
	brick_column(level, bx, bz, col);
	Value dense[BRICK_VOXELS];
	const int32_t by = fdiv(y, 16);
	Value u = 0;
	const NodeKind k = classify_brick(col, by, u);
	if (k == NodeKind::Empty) {
		return 0;
	}
	if (k == NodeKind::Uniform) {
		return u;
	}
	fill_brick(col, by, dense);
	return dense[dense_index(x - bx * 16, y - by * 16, z - bz * 16)];
}

} // namespace vox
