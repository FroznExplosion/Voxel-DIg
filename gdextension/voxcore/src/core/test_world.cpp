// Engine-agnostic. NO Godot headers here.
#include "core/test_world.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <thread>
#include <vector>

namespace vox {

namespace {

uint32_t hash2(uint32_t seed, int x, int z) {
	uint32_t h = seed * 0x9E3779B1u ^ uint32_t(x) * 0x85EBCA77u ^ uint32_t(z) * 0xC2B2AE3Du;
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	h *= 0x297A2D39u;
	h ^= h >> 15;
	return h;
}

// Value noise on a lattice of `cell` voxels, smoothstep-blended, in [0, 1].
float value_noise(uint32_t seed, int x, int z, int cell) {
	const int cx = (x >= 0 ? x : x - cell + 1) / cell, cz = (z >= 0 ? z : z - cell + 1) / cell;
	const float fx = float(x - cx * cell) / cell, fz = float(z - cz * cell) / cell;
	const float sx = fx * fx * (3 - 2 * fx), sz = fz * fz * (3 - 2 * fz);
	auto v = [&](int i, int j) { return float(hash2(seed, cx + i, cz + j) & 0xFFFF) / 65535.0f; };
	const float a = v(0, 0) + (v(1, 0) - v(0, 0)) * sx;
	const float b = v(0, 1) + (v(1, 1) - v(0, 1)) * sx;
	return a + (b - a) * sz;
}

int height_at(uint32_t seed, int x, int z) {
	// Gentle hills: 12 m base, +-9 m over 80 m, smaller bumps down to ~1 m features.
	float h = 240.0f;
	h += (value_noise(seed, x, z, 1600) - 0.5f) * 360.0f;
	h += (value_noise(seed + 1, x, z, 400) - 0.5f) * 120.0f;
	h += (value_noise(seed + 2, x, z, 100) - 0.5f) * 30.0f;
	h += (value_noise(seed + 3, x, z, 24) - 0.5f) * 6.0f;
	return std::clamp(int(std::floor(h)), 40, 600);
}

// The bottom of the dirt layer under a surface at h: ~0.8 m down, snapped to leaves (4 voxels) so
// the dirt/rock boundary never splits a leaf (full leaves stay uniform: no payload).
int dirt_bottom(int h) {
	const int d = h - 16;
	return (d >= 0 ? d / 4 : (d - 3) / 4) * 4;
}

constexpr uint32_t ROCK_COLOURS[6] = {
	rgb565(150, 128, 108), rgb565(178, 150, 112), rgb565(120, 104, 96),
	rgb565(196, 170, 130), rgb565(134, 112, 90), rgb565(160, 146, 132),
};

// Strata in absolute-height bands of 32 voxels (1.6 m), aligned to bricks: a brick wholly inside
// rock is one band, so it is a uniform node.
Value rock_value(int y) {
	const int band = (y >= 0 ? y : y - 31) / 32;
	return make_value(ROCK_COLOURS[uint32_t(band) % 6], MAT_ROCK);
}

Value grass_value(uint32_t seed, int x, int z) {
	// Patches of four greens in 0.4 m cells: a small palette, visible texture.
	static constexpr uint32_t G[4] = { rgb565(86, 140, 60), rgb565(98, 152, 64), rgb565(76, 128, 54), rgb565(104, 146, 70) };
	return make_value(G[hash2(seed + 7, x >> 3, z >> 3) & 3], MAT_GRASS);
}

Value dirt_value(uint32_t seed, int x, int z) {
	static constexpr uint32_t D[2] = { rgb565(120, 86, 58), rgb565(110, 78, 52) };
	return make_value(D[hash2(seed + 9, x >> 2, z >> 2) & 1], MAT_DIRT);
}

struct TerrainGen final : World::Generator {
	uint32_t seed;
	int sx, sz;                        // size in voxels
	std::vector<int16_t> height;       // per column
	std::vector<int16_t> bmin, bmax;   // per brick column: min / max surface height
	int bnx, bnz;

	int h(int x, int z) const { return height[size_t(z) * sx + x]; }

	NodeKind classify_brick(IVec3 o, Value &uniform) const override {
		const size_t bc = size_t(o.z / BRICK_VOX) * bnx + o.x / BRICK_VOX;
		const int hmin = bmin[bc], hmax = bmax[bc];
		if (o.y > hmax) {
			return NodeKind::Empty;
		}
		if (o.y + BRICK_VOX - 1 < dirt_bottom(hmin)) {
			uniform = rock_value(o.y);
			return NodeKind::Uniform;
		}
		return NodeKind::Mixed;
	}

	void fill_brick(IVec3 o, Value *dense) const override {
		for (int z = 0; z < BRICK_VOX; ++z) {
			for (int x = 0; x < BRICK_VOX; ++x) {
				const int wx = o.x + x, wz = o.z + z;
				const int hh = h(wx, wz);
				const int db = dirt_bottom(hh);
				const Value g = grass_value(seed, wx, wz), d = dirt_value(seed, wx, wz);
				for (int y = 0; y < BRICK_VOX; ++y) {
					const int wy = o.y + y;
					Value v = 0;
					if (wy <= hh) {
						v = wy >= hh - 1 ? g : (wy >= db ? d : rock_value(wy));
					}
					dense[dense_index(x, y, z)] = v;
				}
			}
		}
	}
};

} // namespace

int test_world_height(uint32_t seed, int x, int z) {
	return height_at(seed, x, z);
}

TestWorldInfo generate_test_world(World &w, uint32_t seed, int threads) {
	TerrainGen gen;
	gen.seed = seed;
	const IVec3 size = w.size_voxels();
	gen.sx = size.x;
	gen.sz = size.z;
	gen.bnx = size.x / BRICK_VOX;
	gen.bnz = size.z / BRICK_VOX;
	gen.height.resize(size_t(size.x) * size.z);
	gen.bmin.assign(size_t(gen.bnx) * gen.bnz, INT16_MAX);
	gen.bmax.assign(size_t(gen.bnx) * gen.bnz, INT16_MIN);

	TestWorldInfo info;
	// The quarry pit (24 x 24 m, 8 m deep) and the building plot, decided before the heights so the
	// heightmap can flatten the plot.
	const int cx = size.x / 2, cz = size.z / 2;
	info.building_lo = { cx + 200, 0, cz - 120 };
	info.building_hi = { cx + 200 + 320, 0, cz - 120 + 240 };  // 16 x 12 m
	info.quarry_lo = { cx - 700, 0, cz + 200 };
	info.quarry_hi = { cx - 700 + 480, 0, cz + 200 + 480 };

	// Heights, row by row on all threads.
	{
		std::atomic<int> next{ 0 };
		auto rows = [&]() {
			for (int z = next.fetch_add(1); z < size.z; z = next.fetch_add(1)) {
				for (int x = 0; x < size.x; ++x) {
					gen.height[size_t(z) * size.x + x] = int16_t(height_at(seed, x, z));
				}
			}
		};
		std::vector<std::thread> pool;
		for (int i = 1; i < threads; ++i) {
			pool.emplace_back(rows);
		}
		rows();
		for (auto &t : pool) {
			t.join();
		}
	}
	// A flat plot for the building, at the plot's mean height, with a 4 m apron.
	{
		const int a = 80;
		long long sum = 0, n = 0;
		for (int z = info.building_lo.z; z < info.building_hi.z; ++z) {
			for (int x = info.building_lo.x; x < info.building_hi.x; ++x) {
				sum += gen.h(x, z);
				++n;
			}
		}
		const int plot = int(sum / std::max(1LL, n));
		for (int z = info.building_lo.z - a; z < info.building_hi.z + a; ++z) {
			for (int x = info.building_lo.x - a; x < info.building_hi.x + a; ++x) {
				const int dx = std::max({ info.building_lo.x - x, 0, x - info.building_hi.x + 1 });
				const int dz = std::max({ info.building_lo.z - z, 0, z - info.building_hi.z + 1 });
				const float t = std::min(1.0f, float(std::max(dx, dz)) / a);
				int16_t &hh = gen.height[size_t(z) * size.x + x];
				hh = int16_t(std::lround(plot + (hh - plot) * t * t));
			}
		}
		info.building_lo.y = plot + 1;
		info.building_hi.y = plot + 1 + 240;  // 12 m tall
	}
	for (int z = 0; z < size.z; ++z) {
		for (int x = 0; x < size.x; ++x) {
			const size_t bc = size_t(z / BRICK_VOX) * gen.bnx + x / BRICK_VOX;
			const int16_t hh = gen.h(x, z);
			gen.bmin[bc] = std::min(gen.bmin[bc], hh);
			gen.bmax[bc] = std::max(gen.bmax[bc], hh);
		}
	}

	w.generate(gen, threads);

	// The quarry: a stepped pit showing the strata.
	{
		int top = 0;
		for (int z = info.quarry_lo.z; z < info.quarry_hi.z; z += 8) {
			for (int x = info.quarry_lo.x; x < info.quarry_hi.x; x += 8) {
				top = std::max(top, gen.h(x, z));
			}
		}
		const int floor_y = top - 160 - 60;  // ~11 m under the highest rim point
		info.quarry_lo.y = floor_y;
		info.quarry_hi.y = top + 1;
		for (int step = 0; step < 4; ++step) {
			const int inset = step * 40;
			w.fill_box({ info.quarry_lo.x + inset, floor_y + step * 50, info.quarry_lo.z + inset },
					{ info.quarry_hi.x - inset, top + 1, info.quarry_hi.z - inset }, 0);
		}
	}

	// The building: concrete foundation, brick walls 0.4 m thick, floors every 3 m, a door, windows.
	{
		const IVec3 lo = info.building_lo, hi = info.building_hi;
		const Value concrete = make_value(rgb565(170, 170, 165), MAT_CONCRETE);
		const Value brick = make_value(rgb565(160, 70, 52), MAT_BRICK);
		const Value wood = make_value(rgb565(150, 110, 70), MAT_WOOD);
		w.fill_box({ lo.x - 4, lo.y - 40, lo.z - 4 }, { hi.x + 4, lo.y, hi.z + 4 }, concrete);
		w.fill_box(lo, hi, brick);
		w.fill_box({ lo.x + 8, lo.y, lo.z + 8 }, { hi.x - 8, hi.y, hi.z - 8 }, 0);  // hollow
		for (int f = 1; f <= 3; ++f) {
			const int y = lo.y + f * 60;
			w.fill_box({ lo.x + 8, y - 4, lo.z + 8 }, { hi.x - 8, y, hi.z - 8 }, f == 3 ? concrete : wood);
		}
		// Door in the -z wall.
		w.fill_box({ lo.x + 140, lo.y, lo.z - 1 }, { lo.x + 180, lo.y + 44, lo.z + 9 }, 0);
		// Windows: three storeys, five along x, four along z.
		for (int f = 0; f < 4; ++f) {
			const int y0 = lo.y + f * 60 + 20;
			for (int i = 0; i < 5; ++i) {
				if (f == 0 && i == 2) {
					continue;  // the door
				}
				const int x0 = lo.x + 30 + i * 60;
				w.fill_box({ x0, y0, lo.z - 1 }, { x0 + 24, y0 + 24, lo.z + 9 }, 0);
				w.fill_box({ x0, y0, hi.z - 9 }, { x0 + 24, y0 + 24, hi.z + 1 }, 0);
			}
			for (int i = 0; i < 4; ++i) {
				const int z0 = lo.z + 30 + i * 52;
				w.fill_box({ lo.x - 1, y0, z0 }, { lo.x + 9, y0 + 24, z0 + 24 }, 0);
				w.fill_box({ hi.x - 9, y0, z0 }, { hi.x + 1, y0 + 24, z0 + 24 }, 0);
			}
		}
	}

	// Tall columns: 1 m square concrete, up to 45 m, along a line west of the building.
	{
		const Value col = make_value(rgb565(200, 196, 188), MAT_CONCRETE);
		const int heights[5] = { 500, 700, 900, 620, 800 };  // voxels above ground
		for (int i = 0; i < 5; ++i) {
			const int x0 = cx - 100 + i * 120, z0 = cz - 400;
			const int g = gen.h(x0 + 10, z0 + 10);
			w.fill_box({ x0, g - 20, z0 }, { x0 + 20, std::min(size.y, g + heights[i]), z0 + 20 }, col);
		}
	}

	info.spawn = { cx - 200, 0, cz + 100 };
	info.ground_at_spawn = gen.h(info.spawn.x, info.spawn.z);
	info.spawn.y = info.ground_at_spawn + 60;
	return info;
}

} // namespace vox
