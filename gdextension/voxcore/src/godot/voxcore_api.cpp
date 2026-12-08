#include "godot/voxcore_api.h"

#include "core/physics_smoke.h"
#include "core/terrain_gen.h"

#include <chrono>
#include <memory>

#include <godot_cpp/core/class_db.hpp>

namespace godot {

void VoxCore::_bind_methods() {
	ClassDB::bind_static_method("VoxCore", D_METHOD("jolt_smoke_test", "steps", "drop_height"), &VoxCore::jolt_smoke_test, DEFVAL(60), DEFVAL(1.0f));
	ClassDB::bind_static_method("VoxCore", D_METHOD("version"), &VoxCore::version);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_height", "seed", "x", "z", "level"), &VoxCore::gen_height);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_voxel", "seed", "level", "x", "y", "z"), &VoxCore::gen_voxel);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_check_bricks", "seed", "level", "count"), &VoxCore::gen_check_bricks);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_bench", "seed"), &VoxCore::gen_bench);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_brick_dense", "seed", "level", "bx", "by", "bz"), &VoxCore::gen_brick_dense);
}

Dictionary VoxCore::jolt_smoke_test(int steps, float drop_height) {
	const vox::JoltSmokeResult r = vox::jolt_smoke_test(steps, drop_height);
	Dictionary d;
	d["ok"] = r.ok;
	d["rest_y"] = r.rest_y;
	d["speed"] = r.speed;
	d["sleeping"] = r.sleeping;
	d["steps"] = r.steps;
	d["step_ms_mean"] = r.step_ms_mean;
	return d;
}

int VoxCore::gen_height(int seed, int x, int z, int level) {
	return vox::TerrainGen(uint32_t(seed)).height(x, z, level);
}

int VoxCore::gen_voxel(int seed, int level, int x, int y, int z) {
	return int(vox::TerrainGen(uint32_t(seed)).voxel(level, x, y, z));
}

Dictionary VoxCore::gen_check_bricks(int seed, int level, int count) {
	const vox::TerrainGen g{ uint32_t(seed) };
	std::unique_ptr<vox::Value[]> dense(new vox::Value[vox::BRICK_VOXELS]);
	int empty = 0, uniform = 0, mixed = 0, bad = 0, surface_cols = 0, grass_top = 0;
	uint32_t r = 12345u;
	for (int i = 0; i < count; ++i) {
		r = r * 1664525u + 1013904223u;
		const int32_t bx = int32_t(r % 200u) - 100;
		r = r * 1664525u + 1013904223u;
		const int32_t bz = int32_t(r % 200u) - 100;
		vox::TerrainGen::BrickColumn col;
		g.brick_column(level, bx, bz, col);
		// Every brick of the column that holds any surface, plus one above and one below.
		const int32_t s = 1 << level;
		const int32_t lo = (col.hmin / s) / 16 - 1, hi = (col.hmax / s) / 16 + 1;
		for (int32_t by = lo; by <= hi; ++by) {
			vox::Value u = 0;
			const vox::NodeKind k = g.classify_brick(col, by, u);
			g.fill_brick(col, by, dense.get());
			if (k == vox::NodeKind::Empty) {
				empty++;
				for (int v = 0; v < vox::BRICK_VOXELS; ++v) {
					bad += dense[v] != 0 ? 1 : 0;
				}
			} else if (k == vox::NodeKind::Uniform) {
				uniform++;
				for (int v = 0; v < vox::BRICK_VOXELS; ++v) {
					bad += dense[v] != u ? 1 : 0;
				}
			} else {
				mixed++;
			}
			// Surface material: the top solid voxel of each column in this brick (if its top is here).
			for (int z = 0; z < 16; ++z) {
				for (int x = 0; x < 16; ++x) {
					for (int y = 15; y >= 0; --y) {
						const vox::Value v = dense[vox::dense_index(x, y, z)];
						if (v) {
							if (y < 15 || by == hi) {
								surface_cols++;
								const uint32_t m = vox::value_material(v);
								grass_top += (m == vox::GMAT_GRASS || m == vox::GMAT_SNOW || m == vox::GMAT_ROCK) ? 1 : 0;
							}
							break;
						}
					}
				}
			}
		}
	}
	Dictionary d;
	d["empty"] = empty;
	d["uniform"] = uniform;
	d["mixed"] = mixed;
	d["mismatched_voxels"] = bad;
	d["surface_columns"] = surface_cols;
	d["surface_grass_snow_or_cliff"] = grass_top;
	return d;
}

Dictionary VoxCore::gen_bench(int seed) {
	const vox::TerrainGen g{ uint32_t(seed) };
	using clk = std::chrono::steady_clock;
	volatile int64_t sink = 0;
	const int N = 200000;
	auto t0 = clk::now();
	for (int i = 0; i < N; ++i) {
		sink = sink + g.height(i * 37, i * 91, 0);
	}
	const double ns_height = std::chrono::duration<double, std::nano>(clk::now() - t0).count() / N;
	std::unique_ptr<vox::Value[]> dense(new vox::Value[vox::BRICK_VOXELS]);
	const int B = 400;
	t0 = clk::now();
	for (int i = 0; i < B; ++i) {
		vox::TerrainGen::BrickColumn col;
		g.brick_column(0, i, i * 3, col);
		g.fill_brick(col, col.hmin / 16, dense.get());
	}
	const double us_brick = std::chrono::duration<double, std::micro>(clk::now() - t0).count() / B;
	Dictionary d;
	d["ns_per_height"] = ns_height;
	d["us_per_brick_column_and_fill"] = us_brick;
	return d;
}

String VoxCore::version() {
	return "voxcore 0.1 (Phase 0)";
}

PackedInt32Array VoxCore::gen_brick_dense(int seed, int level, int bx, int by, int bz) {
	const vox::TerrainGen g{ uint32_t(seed) };
	vox::TerrainGen::BrickColumn col;
	g.brick_column(level, bx, bz, col);
	PackedInt32Array out;
	out.resize(vox::BRICK_VOXELS);
	vox::Value u = 0;
	const vox::NodeKind k = g.classify_brick(col, by, u);
	if (k == vox::NodeKind::Mixed) {
		std::unique_ptr<vox::Value[]> dense(new vox::Value[vox::BRICK_VOXELS]);
		g.fill_brick(col, by, dense.get());
		for (int i = 0; i < vox::BRICK_VOXELS; ++i) {
			out.set(i, int32_t(dense[i]));
		}
	} else {
		out.fill(k == vox::NodeKind::Uniform ? int32_t(u) : 0);
	}
	return out;
}

} // namespace godot
