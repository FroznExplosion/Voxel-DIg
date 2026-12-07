// Engine-agnostic. NO Godot headers here. Integer arithmetic only (Docs/Phase1Plan.md decision 3).
#include "core/terrain_gen.h"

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

struct Octave {
	int cell_log2;
	int32_t amp;  // level-0 voxels (5 cm)
};
// 2^14 voxels = 819 m hills of +-120 m, down to 0.8 m bumps of +-0.25 m.
constexpr Octave OCTAVES[] = { { 14, 2400 }, { 12, 1100 }, { 10, 320 }, { 8, 90 }, { 6, 22 }, { 4, 5 } };
constexpr int32_t BASE_HEIGHT = 1600;      // 80 m
constexpr int32_t MOUNTAIN_AMP = 7000;     // up to +350 m where the mountain mask is high
constexpr int32_t SNOW_LINE = 7000;        // 350 m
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

inline int32_t solid_threshold(int32_t s) {
	return (3 * s + 7) / 8;  // a coarse voxel is ground when >= 3/8 of its height span is
}

} // namespace

int32_t TerrainGen::height(int32_t x, int32_t z, int level) const {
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

void TerrainGen::brick_column(int level, int32_t bx, int32_t bz, BrickColumn &out) const {
	out.level = level;
	out.bx = bx;
	out.bz = bz;
	const int32_t s = 1 << level, half = s >> 1;
	out.hmin = INT32_MAX;
	out.hmax = INT32_MIN;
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

Value TerrainGen::value_for(int level, int32_t x, int32_t z, int32_t y_lo, int32_t h, int32_t slope, bool surface) const {
	const int32_t s = 1 << level;
	// Depth of the voxel centre under the surface, in half level-0 voxels.
	const int32_t depth2 = 2 * h - (2 * y_lo + s);
	if (surface || depth2 <= 4) {
		if (slope * 4 > s * 5) {
			return make_value(CLIFF, GMAT_ROCK);  // steep: bare rock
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

NodeKind TerrainGen::classify_brick(const BrickColumn &col, int32_t by, Value &uniform) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s);
	const int32_t y0 = by * 16 * s;  // level-0 bottom of the brick
	if (col.hmax < y0 + th) {
		return NodeKind::Empty;
	}
	const int32_t top = y0 + 16 * s;
	// Every voxel solid, none at the surface, none in the dirt layer: one rock band.
	if (col.hmin >= top + th && top <= col.hmin - DIRT_DEPTH && 2 * col.hmin - (2 * (top - s) + s) > 4) {
		uniform = value_for(col.level, col.bx * 16 * s, col.bz * 16 * s, y0, col.hmin, 0, false);
		return NodeKind::Uniform;
	}
	return NodeKind::Mixed;
}

void TerrainGen::fill_brick(const BrickColumn &col, int32_t by, Value *dense) const {
	const int32_t s = 1 << col.level, th = solid_threshold(s);
	for (int z = 0; z < 16; ++z) {
		for (int x = 0; x < 16; ++x) {
			const int32_t h = col.at(x, z);
			const int32_t slope = std::max({ std::abs(col.at(x + 1, z) - h), std::abs(col.at(x - 1, z) - h), std::abs(col.at(x, z + 1) - h), std::abs(col.at(x, z - 1) - h) });
			const int32_t wx = (col.bx * 16 + x) * s, wz = (col.bz * 16 + z) * s;
			for (int y = 0; y < 16; ++y) {
				const int32_t y_lo = (by * 16 + y) * s;
				Value v = 0;
				if (h >= y_lo + th) {
					const bool surface = h < y_lo + s + th;  // the voxel above is air
					v = value_for(col.level, wx, wz, y_lo, h, slope, surface);
				}
				dense[dense_index(x, y, z)] = v;
			}
		}
	}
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
