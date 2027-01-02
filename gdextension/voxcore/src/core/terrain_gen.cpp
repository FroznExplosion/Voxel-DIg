// Engine-agnostic. NO Godot headers here. Integer arithmetic only (Docs/Phase1Plan.md decision 3).
#include "core/terrain_gen.h"

#include "core/planet_body.h"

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
// corners.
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
	void init(uint32_t seed, const int32_t lo[3], const int32_t hi[3], int cell_log2, uint32_t salt) {
		cl = cell_log2;
		for (int k = 0; k < 3; ++k) {
			base[k] = lo[k] >> cl;
			n[k] = std::min(4, (hi[k] >> cl) + 2 - base[k]);
		}
		for (int z = 0; z < n[2]; ++z) {
			for (int y = 0; y < n[1]; ++y) {
				for (int x = 0; x < n[0]; ++x) {
					const int32_t h = int32_t(hash5(seed, base[0] + x, base[1] + y, base[2] + z, salt) & 0xFFFF);
					v[x + 4 * (y + 4 * z)] = h;
				}
			}
		}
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

// Caves (Docs/CavePlan.md; mirrored in shaders/terrain_gen.glslinc tg_cave_*). Storeys lie CAVE_STOREY apart, level with the
// sea. Each has, at every point of the map, a floor that rises and sinks gently and an opening over it: galleries along
// the line where one noise is at its middle, caverns where another is high. So a cave is walked along, and where a
// storey meets a hillside it opens into it. Storeys meet where a floor sinks or a cavern is high.
constexpr int32_t CAVE_STOREY = 400;       // 20 m
// By level: how far under the surface: 60 m (less in a small planet: PlanetBody). Ring 2 too: a cavern is wider than ring 1.
inline int32_t cave_depth(int) { return planet_body().cave_depth; }
constexpr int32_t CAVE_OPEN_MIN = 12;      // lower than 60 cm: closed
constexpr int32_t CAVE_UNDER = 560, CAVE_OVER = 740;  // the most a storey reaches under and over its height
constexpr int32_t CAVE_FIRM = 1600;       // 80 m round the flat world's middle without caves, to 55 m closing up
constexpr int CAVE_TRIES = 10;             // storeys looked at under a column's highest
constexpr int CAVE_STEP_LOG2 = 2;
constexpr int32_t GALLERY_WIDTH = 3000;    // |noise - 32768| under this: about 5 m to each side
constexpr int32_t GALLERY_HIGH = 112;      // 5.6 m
constexpr int32_t CAVERN_FULL = 11000;  // (from: PlanetBody::cavern_from)

enum CaveNoise { CN_GATE, CN_LINE, CN_LINE2, CN_CAVERN, CN_CAVERN2, CN_FLOOR, CN_FLOOR2, CN_ROUGH, CN_SPIKE, CN_ROOF, CN_COUNT };
constexpr int CAVE_NOISE_LOG2[CN_COUNT] = { 12, 10, 8, 11, 9, 10, 8, 7, 6, 8 };
inline uint32_t cave_salt(int32_t storey, int k) { return 500u + uint32_t(storey & 63) * 16u + uint32_t(k); }

inline uint32_t cave_pack(int32_t floor, int32_t open, int32_t roof) {
	return uint32_t(std::clamp(floor, -1024, 1023) + 1024) | (uint32_t(std::clamp(open, -512, 1535) + 512) << 11) | (uint32_t(roof) << 22);
}
inline int32_t cave_floor(uint32_t v) { return int32_t(v & 2047u) - 1024; }
inline int32_t cave_open(uint32_t v) { return int32_t((v >> 11) & 2047u) - 512; }
inline int32_t cave_roof(uint32_t v) { return int32_t(v >> 22); }

// An oval's height, 0..256, `v` of the way in from its edge to its middle (0..256); before the edge it falls on below 0.
inline int32_t cave_oval(int32_t v) {
	if (v <= 0) {
		return v;
	}
	const int32_t q = v * (512 - v);  // 256^2 (1 - r^2)
	int32_t root = 0;
	for (int32_t bit = 256; bit > 0; bit >>= 1) {
		if ((root + bit) * (root + bit) <= q) {
			root += bit;
		}
	}
	return root;
}

// How high a storey is open before its walls are roughened; `big`: the caverns' part of it.
inline int32_t cave_opening(int level, int32_t gate, int32_t line, int32_t line2, int32_t cavern, int32_t cavern2, int32_t deep, int32_t &big) {
	int32_t wide = GALLERY_WIDTH * std::clamp((gate - 21000) / 30, 0, 256) / 256;
	if (level > 1) {  // ring 2: what is seen of it from inside a cavern is the cavern; galleries only near the surface
		wide = wide * std::clamp(500 - deep, 0, 256) / 256;
	}
	const int32_t off = std::abs((5 * line + line2) / 6 - 32768);
	const int32_t g = wide > 0 ? std::clamp((wide - off) * 256 / wide, -256, 256) : -256;
	const int32_t c = std::clamp(((5 * cavern + cavern2) / 6 - planet_body().cavern_from) * 256 / CAVERN_FULL, -256, 256);
	const int32_t og = (GALLERY_HIGH * cave_oval(g)) >> 8;
	big = (planet_body().cavern_high * cave_oval(c)) >> 8;
	const int32_t open = og > 0 && big > 0 ? og + big : std::max(og, big);
	big = std::max(big, 0);
	return open - 3 * std::max(0, deep - (level > 2 ? std::min(planet_body().cave_fade, 300) : planet_body().cave_fade));  // (far rings: its mouths)
}

// The rest of a point of a storey.
inline uint32_t cave_finish(int32_t open, int32_t big, int32_t floor, int32_t floor2, int32_t rough, int32_t spike, int32_t roof, int32_t h) {  // h: the ground over the storey's height
	int32_t f = (((floor - 32768) * 140) >> 15) + (((floor2 - 32768) * 24) >> 15) - std::max(open, 0) * 45 / 100;  // as far down from the middle as up
	if (open > 0) {
		open += ((rough - 32768) * (std::min(open, 96) >> 2)) >> 15;
	}
	if (open > 150 && spike > 46000) {  // stone hanging from the roof, and standing under it; some meet
		const int32_t q = (spike - 46000) >> 6;  // 0..305
		const int32_t whole = (open * ((q * q) >> 8)) >> 8, stand = (whole * 102) >> 8;
		// Only from rock that is there: under 3 m of it less and less. (At a cave's mouth they hung from nothing.)
		const int32_t hang = (whole * std::clamp((h - f - open) * 4, 0, 256)) >> 8;
		f += stand;
		open -= hang + stand;
	}
	return cave_pack(f, open, std::clamp((roof - 21000) / 60, 0, 50) * (100 + big / 2) / 100);  // 2.5 m of rock over a gallery, 8 over a cavern
}

} // namespace

// An ore deposit (below): its middle and how far it reaches at most, in quarter voxels.
struct Deposit {
	int32_t c[3] = { 0, 0, 0 };
	int32_t r = 0;  // 0: none
	Value v = 0;
};

namespace {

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
	if ((h & 255u) >= planet_body().ore_share) {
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
	const int64_t GOLD_R = (int64_t(PLANET_R0_M / PLANET_VOXEL_M + 0.5) + ORE_GOLD_Y) * (1 << PLANET_NOISE_SHIFT);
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

// The storeys of a brick column (its heights are there), from the top down.
void TerrainGen::brick_caves(BrickColumn &col) const {
	col.n_caves = 0;
	if (col.level > cave_max_level_ || col.hmin < -100000) {
		return;
	}
	const int32_t s = 1 << col.level, step = s << CAVE_STEP_LOG2;
	constexpr int N = CAVE_LAT * CAVE_LAT;
	int32_t p[N][3], lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	const int shift = planet_ ? PLANET_NOISE_SHIFT : 0;
	for (int z = 0; z < CAVE_LAT; ++z) {
		for (int x = 0; x < CAVE_LAT; ++x) {
			int32_t *q = p[x + CAVE_LAT * z];
			const int32_t wx = col.bx * 16 * s + x * step, wz = col.bz * 16 * s + z * step;
			if (planet_) {
				double d[3];
				planet_dir(chart_, double(wx), double(wz), d);
				planet_noise_point(d, q);
			} else {
				q[0] = wx;
				q[1] = 0;
				q[2] = wz;
			}
			for (int k = 0; k < 3; ++k) {
				lo[k] = std::min(lo[k], q[k]);
				hi[k] = std::max(hi[k], q[k]);
			}
		}
	}
	const int32_t top = fdiv(col.hmax + CAVE_UNDER, CAVE_STOREY), bottom = std::max(fdiv(col.hmin - cave_depth(col.level) - CAVE_OVER, CAVE_STOREY), top - CAVE_TRIES);
	for (int32_t storey = top; storey > bottom && col.n_caves < CAVE_LAYERS; --storey) {
		int32_t v[CN_COUNT][N];
		auto sample = [&](int k) {
			const int cl = CAVE_NOISE_LOG2[k] + shift;
			bool fits = true;  // a NoiseBlock holds four corners an axis
			for (int c = 0; c < 3; ++c) {
				fits = fits && (hi[c] >> cl) - (lo[c] >> cl) <= 2;
			}
			NoiseBlock nb;
			if (fits) {
				nb.init(seed_, lo, hi, cl, cave_salt(storey, k));
			}
			for (int i = 0; i < N; ++i) {
				v[k][i] = fits ? nb.at(p[i][0], p[i][1], p[i][2]) : value_noise3(seed_, p[i][0], p[i][1], p[i][2], cl, cave_salt(storey, k));
			}
		};
		CaveLayer &l = col.caves[col.n_caves];
		l.base = storey * CAVE_STOREY;
		for (int k = CN_GATE; k <= CN_CAVERN2; ++k) {
			sample(k);
		}
		int32_t open[N], big[N], most = -1000;
		for (int i = 0; i < N; ++i) {
			const int32_t h = col.h[(i / CAVE_LAT * 4 + 1) * 18 + (i % CAVE_LAT) * 4 + 1];
			open[i] = cave_opening(col.level, v[CN_GATE][i], v[CN_LINE][i], v[CN_LINE2][i], v[CN_CAVERN][i], v[CN_CAVERN2][i], h - l.base, big[i]);
			if (!planet_) {  // the flat world's start is on firm ground
				open[i] -= std::max(0, CAVE_FIRM - std::max(std::abs(p[i][0]), std::abs(p[i][2])));
			}
			most = std::max(most, open[i]);
		}
		if (most <= CAVE_OPEN_MIN * 3 / 4) {
			continue;  // (roughening opens no more than a quarter)
		}
		for (int k = CN_FLOOR; k < CN_COUNT; ++k) {
			sample(k);
		}
		l.lo = INT32_MAX;
		l.hi = INT32_MIN;
		most = -1000;
		for (int i = 0; i < N; ++i) {
			l.at[i] = cave_finish(open[i], big[i], v[CN_FLOOR][i], v[CN_FLOOR2][i], v[CN_ROUGH][i], v[CN_SPIKE][i], v[CN_ROOF][i], col.h[(i / CAVE_LAT * 4 + 1) * 18 + (i % CAVE_LAT) * 4 + 1] - l.base);
			const int32_t f = l.base + cave_floor(l.at[i]), o = cave_open(l.at[i]);
			most = std::max(most, o);
			l.lo = std::min(l.lo, f - 2);
			l.hi = std::max(l.hi, f + o + 2);
		}
		if (most > CAVE_OPEN_MIN && l.hi > col.hmin - cave_depth(col.level) && l.lo < col.hmax) {
			col.n_caves++;
		}
	}
}

bool TerrainGen::cave_possible(const BrickColumn &col, int32_t by) const {
	const int32_t s = 1 << col.level, y0 = by * 16 * s, y1 = y0 + 16 * s;
	if (y0 > col.hmax || y1 < col.hmin - cave_depth(col.level)) {
		return false;
	}
	for (int k = 0; k < col.n_caves; ++k) {
		if (col.caves[k].lo < y1 && col.caves[k].hi > y0) {
			return true;
		}
	}
	return false;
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

int32_t body_noise3(uint32_t seed, const int32_t p[3], int cell_log2, uint32_t salt) {
	return value_noise3(seed, p[0], p[1], p[2], cell_log2, salt);
}

uint32_t body_hash5(uint32_t seed, int32_t x, int32_t y, int32_t z, uint32_t salt) {
	return hash5(seed, x, y, z, salt);
}

int32_t TerrainGen::planet_height(const int32_t p[3], int level) const {
	if (planet_body().theme != THEME_HOME) {
		return theme_height(seed_, p, level);
	}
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
	if (planet_body().theme != THEME_HOME) {
		for (int i = 0; i < 324; ++i) {
			const int32_t h = out.h[i] = theme_height(seed_, p[i], level);
			const int x = i % 18, z = i / 18;
			if (x > 0 && x < 17 && z > 0 && z < 17) {
				out.hmin = std::min(out.hmin, h);
				out.hmax = std::max(out.hmax, h);
			}
		}
		return true;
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
	brick_heights(level, bx, bz, out);
	brick_caves(out);
}

void TerrainGen::brick_heights(int level, int32_t bx, int32_t bz, BrickColumn &out) const {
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
		case GMAT_ICE: return "ice";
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
	if (planet_ && planet_body().theme != THEME_HOME) {
		return theme_band(uint32_t(band) % 6u);
	}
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
	return top ? planet_top(p, h, slope * 4 > s * 5) : planet_body().theme != THEME_HOME ? theme_under(seed_, p) : make_value(DIRT[value_noise3(seed_, p[0], p[1], p[2], 2 + PLANET_NOISE_SHIFT, 114) > 32768 ? 1 : 0], GMAT_DIRT);
}

Value TerrainGen::planet_top(const int32_t p[3], int32_t h, bool steep) const {
	if (planet_body().theme != THEME_HOME) {
		return theme_top(seed_, p, h, steep);
	}
	auto blob = [&](int cell_log2, uint32_t salt) { return value_noise3(seed_, p[0], p[1], p[2], cell_log2 + PLANET_NOISE_SHIFT, salt) > 32768 ? 1u : 0u; };
	if (steep) {
		return make_value(CLIFF, GMAT_ROCK);  // bare rock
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

NodeKind TerrainGen::classify_brick(const BrickColumn &col, int32_t by, Value &uniform) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s);
	const int32_t y0 = by * 16 * s;  // level-0 bottom of the brick
	if (col.hmax < y0 + th) {
		return NodeKind::Empty;
	}
	const int32_t top = y0 + 16 * s;
	// Every voxel solid, none at the surface, none in the dirt layer, no cave: one rock band.
	if (col.hmin >= top + th && top <= col.hmin - DIRT_DEPTH && 2 * col.hmin - (2 * (top - s) + s) > 4 &&
			!cave_possible(col, by) && !ore_possible(col.level, col.bx, by, col.bz, col.hmin, col.hmax)) {
		uniform = value_for(col.level, col.bx * 16 * s, col.bz * 16 * s, y0, col.hmin, 0, false);
		return NodeKind::Uniform;
	}
	return NodeKind::Mixed;
}

void TerrainGen::fill_brick(const BrickColumn &col, int32_t by, Value *dense) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s), half = s >> 1;
	const bool caves = cave_possible(col, by);
	const int32_t top_y = (by * 16 + 16) * s;
	if (planet_ && !caves && col.hmin >= top_y + th && top_y <= col.hmin - DIRT_DEPTH && 2 * col.hmin - (2 * (top_y - s) + s) > 4) {
		// One rock band (classify_brick) but for the ore: most of the bricks a deposit may reach into.
		std::fill(dense, dense + BRICK_VOXELS, value_for(col.level, col.bx * 16 * s, col.bz * 16 * s, by * 16 * s, col.hmin, 0, false));
		add_ore(col, by, dense);
		return;
	}
	for (int z = 0; z < 16; ++z) {
		for (int x = 0; x < 16; ++x) {
			const int32_t h = col.at(x, z);
			const int32_t slope = std::max({ std::abs(col.at(x + 1, z) - h), std::abs(col.at(x - 1, z) - h), std::abs(col.at(x, z + 1) - h), std::abs(col.at(x, z - 1) - h) });
			const int32_t wx = (col.bx * 16 + x) * s, wz = (col.bz * 16 + z) * s;
			// The planet's surface and dirt have one value a column (several noises each): worked out once.
			Value top_v = 0, dirt_v = 0;
			bool have_top = false, have_dirt = false;
			// The storeys open over this column: [floor, roof) and the rock they need over them.
			int32_t open[CAVE_LAYERS][3];
			int n_open = 0;
			if (caves) {
				auto mix = [](int32_t a, int32_t b, int32_t w) { return a + (((b - a) * w) >> (CAVE_STEP_LOG2 + 1)); };
				const int ix = x >> CAVE_STEP_LOG2, iz = z >> CAVE_STEP_LOG2;
				const int32_t fx = 2 * (x & 3) + 1, fz = 2 * (z & 3) + 1;
				for (int k = 0; k < col.n_caves; ++k) {
					const CaveLayer &l = col.caves[k];
					const uint32_t *q = l.at + ix + CAVE_LAT * iz;
					auto at = [&](int32_t (*part)(uint32_t)) {
						return mix(mix(part(q[0]), part(q[1]), fx), mix(part(q[CAVE_LAT]), part(q[CAVE_LAT + 1]), fx), fz);
					};
					const int32_t o = at(cave_open);
					if (o > CAVE_OPEN_MIN) {
						open[n_open][0] = l.base + at(cave_floor);
						open[n_open][1] = open[n_open][0] + o;
						open[n_open++][2] = at(cave_roof);
					}
				}
			}
			auto cave = [&](int32_t y) {  // y: the voxel's centre
				const int32_t depth = h - y;
				if (depth < 0 || depth > cave_depth(col.level) || sea_sealed(y, depth)) {
					return false;
				}
				for (int k = 0; k < n_open; ++k) {
					if (y >= open[k][0] && y < open[k][1] && depth >= open[k][2]) {
						return true;
					}
				}
				return false;
			};
			for (int y = 0; y < 16; ++y) {
				const int32_t y_lo = (by * 16 + y) * s;
				Value v = 0;
				if (h >= y_lo + th) {
					const bool surface = h < y_lo + s + th;  // the voxel above is air
					// A cave voxel is air, judged at the voxel's centre.
					if (n_open == 0 || !cave(y_lo + half)) {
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
