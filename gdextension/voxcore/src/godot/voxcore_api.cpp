#include "godot/voxcore_api.h"

#include "core/edit_ops.h"

#include "core/physics_smoke.h"
#include "core/islands.h"
#include "core/physics_world.h"
#include "core/rings.h"
#include "core/terrain_gen.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <memory>
#include <random>
#include <thread>

#include <godot_cpp/core/class_db.hpp>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <psapi.h>
#include <dxgi1_4.h>
#endif

namespace godot {

void VoxCore::_bind_methods() {
	ClassDB::bind_static_method("VoxCore", D_METHOD("jolt_smoke_test", "steps", "drop_height"), &VoxCore::jolt_smoke_test, DEFVAL(60), DEFVAL(1.0f));
	ClassDB::bind_static_method("VoxCore", D_METHOD("version"), &VoxCore::version);
	ClassDB::bind_static_method("VoxCore", D_METHOD("memory", "adapter"), &VoxCore::memory);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_height", "seed", "x", "z", "level", "planet_chart"), &VoxCore::gen_height, DEFVAL(Quaternion(0, 0, 0, 0)));
	ClassDB::bind_static_method("VoxCore", D_METHOD("planet_face_chart", "face"), &VoxCore::planet_face_chart);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_voxel", "seed", "level", "x", "y", "z"), &VoxCore::gen_voxel);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_check_bricks", "seed", "level", "count"), &VoxCore::gen_check_bricks);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_bench", "seed"), &VoxCore::gen_bench);
	ClassDB::bind_static_method("VoxCore", D_METHOD("gen_brick_dense", "seed", "level", "bx", "by", "bz", "planet_chart"), &VoxCore::gen_brick_dense, DEFVAL(Quaternion(0, 0, 0, 0)));
	ClassDB::bind_static_method("VoxCore", D_METHOD("player_course_test"), &VoxCore::player_course_test);
	ClassDB::bind_static_method("VoxCore", D_METHOD("collision_box_test", "seed", "count"), &VoxCore::collision_box_test);
	ClassDB::bind_static_method("VoxCore", D_METHOD("island_test", "scene", "lo", "hi"), &VoxCore::island_test);
	ClassDB::bind_static_method("VoxCore", D_METHOD("edit_index_test", "seed", "ops", "queries"), &VoxCore::edit_index_test);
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

// The generator on a planet chart (core/planet.h), or the flat world for the zero quaternion.
static void use_chart(vox::TerrainGen &g, const Quaternion &q) {
	if (q.x != 0 || q.y != 0 || q.z != 0 || q.w != 0) {
		const float c[4] = { float(q.x), float(q.y), float(q.z), float(q.w) };
		g.set_planet_chart(c);
	}
}

Quaternion VoxCore::planet_face_chart(int face) {
	float q[4];
	vox::planet_face_quat(face < 0 ? 0 : (face > 5 ? 5 : face), q);
	return Quaternion(q[0], q[1], q[2], q[3]);
}

int VoxCore::gen_height(int seed, int x, int z, int level, const Quaternion &planet_chart) {
	vox::TerrainGen g{ uint32_t(seed) };
	use_chart(g, planet_chart);
	return g.height(x, z, level);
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
								grass_top += (m == vox::GMAT_GRASS || m == vox::GMAT_SAND || m == vox::GMAT_SNOW || m == vox::GMAT_ROCK) ? 1 : 0;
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
	d["surface_grass_sand_snow_or_cliff"] = grass_top;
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

PackedInt32Array VoxCore::gen_brick_dense(int seed, int level, int bx, int by, int bz, const Quaternion &planet_chart) {
	vox::TerrainGen g{ uint32_t(seed) };
	use_chart(g, planet_chart);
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

Dictionary VoxCore::island_test(int scene, Vector3i lo, Vector3i hi) {
	const int32_t l[3] = { lo.x, lo.y, lo.z }, h[3] = { hi.x, hi.y, hi.z };
	const vox::IslandResult r = vox::island_scene_test(scene, l, h);
	Dictionary d;
	d["components"] = int64_t(r.components);
	d["anchored"] = int64_t(r.anchored);
	d["visited"] = int64_t(r.voxels_visited);
	d["sectors_read"] = int64_t(r.sectors_read);
	d["ms"] = r.ms;
	d["fetch_ms"] = r.fetch_ms;
	Array islands;
	for (const vox::Island &is : r.islands) {
		Dictionary e;
		e["lo"] = Vector3i(is.lo[0], is.lo[1], is.lo[2]);
		e["hi"] = Vector3i(is.hi[0], is.hi[1], is.hi[2]);
		e["voxels"] = int64_t(is.voxels);
		// Every voxel of the box: in the island exactly when the scene has it solid (an island's box
		// holds nothing else that is solid in these scenes).
		int64_t wrong = 0;
		for (int z = is.lo[2]; z < is.hi[2]; ++z) {
			for (int y = is.lo[1]; y < is.hi[1]; ++y) {
				for (int x = is.lo[0]; x < is.hi[0]; ++x) {
					wrong += is.test(x, y, z) != vox::island_scene_solid(scene, x, y, z) ? 1 : 0;
				}
			}
		}
		e["wrong"] = wrong;
		islands.push_back(e);
	}
	d["islands"] = islands;
	return d;
}

Dictionary VoxCore::player_course_test() {
	const vox::CourseResult r = vox::player_course_test();
	Dictionary d;
	d["ok"] = r.ok;
	d["fail"] = String(r.fail);
	d["settle_y"] = r.settle_y;
	d["after_step_y"] = r.after_step_y;
	d["wall_x"] = r.wall_x;
	d["slope_gentle_y"] = r.slope_gentle_y;
	d["slope_steep_x"] = r.slope_steep_x;
	d["unstick_y"] = r.unstick_y;
	d["boxes"] = r.boxes;
	d["frames"] = r.frames;
	d["step_ms_mean"] = r.step_ms_mean;
	d["step_ms_max"] = r.step_ms_max;
	return d;
}

Dictionary VoxCore::collision_box_test(int seed, int count) {
	// Generated level-0 sectors at the surface (as ring 0 holds them), random columns near the origin.
	const vox::TerrainGen g{ uint32_t(seed) };
	std::unique_ptr<vox::Value[]> dense(new vox::Value[vox::BRICK_VOXELS]);
	std::unique_ptr<vox::SectorOccupancy> occ(new vox::SectorOccupancy());
	vox::World w(1, 1, 1);
	int exact = 0, sectors = 0;
	int64_t boxes[2] = { 0, 0 };
	int max_boxes[2] = { 0, 0 };
	double ms[2] = { 0, 0 }, occ_ms = 0;
	uint32_t r = 777u;
	for (int i = 0; i < count; ++i) {
		r = r * 1664525u + 1013904223u;
		const int32_t sx = int32_t(r % 400u) - 200;
		r = r * 1664525u + 1013904223u;
		const int32_t sz = int32_t(r % 400u) - 200;
		// The sector holding the surface at its centre column.
		const int32_t h = g.height(sx * 64 + 32, sz * 64 + 32, 0);
		const int32_t sy = int32_t(std::floor(double(h) / 64.0));
		vox::SectorBuild b;
		for (int bi = 0; bi < 64; ++bi) {
			const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
			vox::TerrainGen::BrickColumn col;
			g.brick_column(0, sx * 4 + lx, sz * 4 + lz, col);
			vox::Value u = 0;
			vox::NodeKind k = g.classify_brick(col, sy * 4 + ly, u);
			if (k == vox::NodeKind::Mixed) {
				g.fill_brick(col, sy * 4 + ly, dense.get());
				b.bricks.emplace_back();
				k = vox::encode_brick(dense.get(), b.bricks.back(), u);
				if (k != vox::NodeKind::Mixed) {
					b.bricks.pop_back();
				}
			}
			b.kinds[bi] = k;
			b.refs[bi] = k == vox::NodeKind::Empty ? 0u : (k == vox::NodeKind::Uniform ? (vox::UNIFORM_FLAG | u) : uint32_t(b.bricks.size() - 1));
		}
		w.commit_sector(0, b);
		auto t0 = std::chrono::steady_clock::now();
		w.sector_occupancy(0, *occ);
		occ_ms += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		// The occupancy must match the voxels: every one, each brick generated once (g.voxel() makes a whole
		// brick for one voxel: minutes for this many).
		bool same = true;
		for (int bi = 0; bi < 64 && same; ++bi) {
			const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
			vox::TerrainGen::BrickColumn col;
			g.brick_column(0, sx * 4 + lx, sz * 4 + lz, col);
			g.fill_brick(col, sy * 4 + ly, dense.get());
			for (int z = 0; z < 16; ++z) {
				for (int y = 0; y < 16; ++y) {
					for (int x = 0; x < 16; ++x) {
						const bool solid = dense[vox::dense_index(x, y, z)] != 0;
						same = same && solid == bool((occ->rows[vox::occ_row(ly * 16 + y, lz * 16 + z)] >> (lx * 16 + x)) & 1u);
					}
				}
			}
		}
		sectors++;
		bool ok = same;
		for (int o = 0; o < 2; ++o) {
			std::vector<vox::VoxBox> bx;
			t0 = std::chrono::steady_clock::now();
			vox::decompose_boxes(*occ, bx, vox::BoxOrder(o));
			ms[o] += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
			boxes[o] += int64_t(bx.size());
			max_boxes[o] = std::max(max_boxes[o], int(bx.size()));
			ok = ok && vox::boxes_cover_exactly(*occ, bx);
		}
		exact += ok ? 1 : 0;
	}
	Dictionary d;
	d["sectors"] = sectors;
	d["exact"] = exact;
	d["boxes_xzy_mean"] = sectors ? double(boxes[0]) / sectors : 0.0;
	d["boxes_xyz_mean"] = sectors ? double(boxes[1]) / sectors : 0.0;
	d["boxes_xzy_max"] = max_boxes[0];
	d["boxes_xyz_max"] = max_boxes[1];
	d["decompose_ms_xzy"] = sectors ? ms[0] / sectors : 0.0;
	d["decompose_ms_xyz"] = sectors ? ms[1] / sectors : 0.0;
	d["occupancy_ms"] = sectors ? occ_ms / sectors : 0.0;
	return d;
}

// The edit log's index (Docs/BackendPlan.md B2): `ops` ops along a wandering path (a session's
// digging: clusters, a few big ones, some far), then `queries` sector boxes at every ring level near
// and far from the path, each answered by EditList::touching and by testing every op. Mismatches
// must be 0. Times: appending (the log no longer copies itself), and both lookups.
Dictionary VoxCore::edit_index_test(int seed, int ops, int queries) {
	std::mt19937 rng{ static_cast<uint32_t>(seed) };
	auto uni = [&](int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); };
	vox::EditLog log;
	std::vector<std::array<int32_t, 3>> path;
	int32_t p[3] = { 0, 12000, 0 };
	const auto t0 = std::chrono::steady_clock::now();
	double append_max = 0.0;
	for (int i = 0; i < ops; ++i) {
		for (int k = 0; k < 3; ++k) {
			p[k] += uni(-40, 40);  // the player wanders ~2 m an op
		}
		if (uni(0, 999) == 0) {
			p[0] += uni(-40000, 40000);  // a trip far away
			p[2] += uni(-40000, 40000);
		}
		path.push_back({ p[0], p[1], p[2] });
		vox::EditOp op;
		op.mode = vox::EditMode(uni(0, 2));
		op.value = 5;
		if (uni(0, 3) == 0) {
			op.shape = vox::EditShape::Box;
			for (int k = 0; k < 3; ++k) {
				op.a[k] = p[k] + uni(-60, 0);
				op.b[k] = p[k] + uni(1, 60);
			}
		} else {
			op.shape = vox::EditShape::Sphere;
			for (int k = 0; k < 3; ++k) {
				op.a[k] = p[k] + uni(-20, 20);
			}
			op.r = uni(0, 99) == 0 ? uni(100, 320) : uni(5, 60);
		}
		const auto a0 = std::chrono::steady_clock::now();
		log.append(op);
		append_max = std::max(append_max, std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - a0).count());
	}
	const double append_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	const std::shared_ptr<const vox::EditList> list = log.snapshot();
	int mismatches = 0;
	int64_t found = 0;
	double idx_ms = 0.0, brute_ms = 0.0;
	std::vector<uint32_t> a, b;
	for (int q = 0; q < queries; ++q) {
		const int level = uni(0, 7);
		const auto &c = path[size_t(uni(0, int(path.size()) - 1))];
		int32_t lo[3], hi[3];
		for (int k = 0; k < 3; ++k) {
			const int32_t at = (c[k] + (uni(0, 3) == 0 ? uni(-20000, 20000) : uni(-200, 200))) >> level;
			lo[k] = (at >> 6) << 6;  // a sector of that level
			hi[k] = lo[k] + 64;
		}
		const size_t first = uni(0, 4) == 0 ? size_t(uni(0, ops - 1)) : 0;
		a.clear();
		b.clear();
		const auto q0 = std::chrono::steady_clock::now();
		list->touching(first, level, lo, hi, a);
		const auto q1 = std::chrono::steady_clock::now();
		for (size_t i = first; i < list->size(); ++i) {
			if ((*list)[i].touches(level, lo, hi)) {
				b.push_back(uint32_t(i));
			}
		}
		const auto q2 = std::chrono::steady_clock::now();
		idx_ms += std::chrono::duration<double, std::milli>(q1 - q0).count();
		brute_ms += std::chrono::duration<double, std::milli>(q2 - q1).count();
		mismatches += a != b ? 1 : 0;
		found += int64_t(a.size());
	}
	Dictionary d;
	d["mismatches"] = mismatches;
	d["found_mean"] = double(found) / std::max(1, queries);
	d["append_ms_total"] = append_ms;
	d["append_ms_max"] = append_max;
	d["index_us_mean"] = idx_ms * 1000.0 / std::max(1, queries);
	d["brute_us_mean"] = brute_ms * 1000.0 / std::max(1, queries);
	return d;
}

Dictionary VoxCore::memory(const String &adapter) {
	Dictionary d;
#ifdef _WIN32
	PROCESS_MEMORY_COUNTERS pmc{};
	pmc.cb = sizeof(pmc);
	if (K32GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) {
		d["ram"] = int64_t(pmc.WorkingSetSize);
	}
	MEMORYSTATUSEX ms{};
	ms.dwLength = sizeof(ms);
	if (GlobalMemoryStatusEx(&ms)) {
		d["pc_ram_used"] = int64_t(ms.ullTotalPhys - ms.ullAvailPhys);
		d["pc_ram"] = int64_t(ms.ullTotalPhys);
	}
	FILETIME made, ended, kernel, user, now;
	if (GetProcessTimes(GetCurrentProcess(), &made, &ended, &kernel, &user)) {
		GetSystemTimeAsFileTime(&now);
		auto ticks = [](const FILETIME &f) { return (uint64_t(f.dwHighDateTime) << 32) | f.dwLowDateTime; };
		static uint64_t last_busy = 0, last_now = 0;
		const uint64_t busy = ticks(kernel) + ticks(user), at = ticks(now);
		if (last_now != 0 && at > last_now) {
			d["cpu"] = double(busy - last_busy) / double(at - last_now) / std::max(1u, std::thread::hardware_concurrency());
		}
		last_busy = busy;
		last_now = at;
	}
	// The card by its name, asked for once.
	static IDXGIAdapter3 *card = nullptr;
	static uint64_t card_ram = 0;
	static bool looked = false;
	if (!looked) {
		looked = true;
		using Make = HRESULT(WINAPI *)(REFIID, void **);
		const HMODULE lib = LoadLibraryW(L"dxgi.dll");
		const Make make = lib ? reinterpret_cast<Make>(reinterpret_cast<void *>(GetProcAddress(lib, "CreateDXGIFactory1"))) : nullptr;
		IDXGIFactory1 *factory = nullptr;
		if (make && SUCCEEDED(make(__uuidof(IDXGIFactory1), reinterpret_cast<void **>(&factory)))) {
			IDXGIAdapter1 *a = nullptr;
			for (UINT i = 0; card == nullptr && factory->EnumAdapters1(i, &a) == S_OK; ++i) {
				DXGI_ADAPTER_DESC1 desc{};
				a->GetDesc1(&desc);
				if (String(desc.Description) == adapter && SUCCEEDED(a->QueryInterface(__uuidof(IDXGIAdapter3), reinterpret_cast<void **>(&card)))) {
					card_ram = desc.DedicatedVideoMemory;
				}
				a->Release();
			}
			factory->Release();
		}
	}
	DXGI_QUERY_VIDEO_MEMORY_INFO vi{};
	if (card && SUCCEEDED(card->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &vi))) {
		d["vram"] = int64_t(vi.CurrentUsage);
		d["vram_budget"] = int64_t(vi.Budget);
		d["vram_all"] = int64_t(card_ram);
	}
#endif
	return d;
}

} // namespace godot
