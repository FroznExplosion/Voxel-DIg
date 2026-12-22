// Engine-agnostic. NO Godot headers here.
#include "core/far_terrain.h"

#include "core/world.h"

#include <algorithm>
#include <chrono>
#include <bit>
#include <cmath>
#include <unordered_map>
#include <unordered_set>

namespace vox {

void generate_sector_occupancy(const TerrainGen &gen, const EditList *ops, const IVec3s &sector, SectorOccupancy &out) {
	TerrainGen::BrickColumn cols[16];
	for (int lz = 0; lz < 4; ++lz) {
		for (int lx = 0; lx < 4; ++lx) {
			gen.brick_column(0, sector[0] * 4 + lx, sector[2] * 4 + lz, cols[lz * 4 + lx]);
		}
	}
	generate_sector_occupancy(gen, ops, sector, cols, out);
}

void generate_sector_occupancy(const TerrainGen &gen, const EditList *ops, const IVec3s &sector, const TerrainGen::BrickColumn cols[16],
		SectorOccupancy &out) {
	std::fill(std::begin(out.rows), std::end(out.rows), uint64_t(0));
	const int32_t lo[3] = { sector[0] * SECTOR_VOX, sector[1] * SECTOR_VOX, sector[2] * SECTOR_VOX };
	const int32_t hi[3] = { lo[0] + SECTOR_VOX, lo[1] + SECTOR_VOX, lo[2] + SECTOR_VOX };
	std::vector<uint32_t> which;
	if (ops) {
		ops_touching(*ops, 0, 0, lo, hi, which);
	}
	int32_t hmax = INT32_MIN;
	for (int i = 0; i < 16; ++i) {
		hmax = std::max(hmax, cols[i].hmax);
	}
	if (lo[1] > hmax && which.empty()) {
		return;  // above the ground, nothing edited: empty
	}
	Value dense[BRICK_VOXELS];
	for (int bi = 0; bi < 64; ++bi) {
		const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
		const TerrainGen::BrickColumn &col = cols[lz * 4 + lx];
		const int32_t by = sector[1] * 4 + ly;
		const int32_t origin[3] = { lo[0] + lx * BRICK_VOX, lo[1] + ly * BRICK_VOX, lo[2] + lz * BRICK_VOX };
		const int32_t ohi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
		bool edited = false;
		for (uint32_t i : which) {
			edited = edited || (*ops)[i].touches(0, origin, ohi);
		}
		Value u = 0;
		const NodeKind k = gen.classify_brick(col, by, u);
		if (!edited && k != NodeKind::Mixed) {
			if (k == NodeKind::Uniform && u != 0) {
				const uint64_t mask = uint64_t(0xFFFF) << (lx * BRICK_VOX);
				for (int z = 0; z < BRICK_VOX; ++z) {
					for (int y = 0; y < BRICK_VOX; ++y) {
						out.rows[occ_row(ly * BRICK_VOX + y, lz * BRICK_VOX + z)] |= mask;
					}
				}
			}
			continue;
		}
		if (k == NodeKind::Mixed) {
			gen.fill_brick(col, by, dense);
		} else {
			std::fill(dense, dense + BRICK_VOXELS, k == NodeKind::Uniform ? u : Value(0));
		}
		if (edited) {
			apply_ops_brick(*ops, which, 0, origin, dense);
		}
		for (int z = 0; z < BRICK_VOX; ++z) {
			for (int y = 0; y < BRICK_VOX; ++y) {
				uint64_t m = 0;
				for (int x = 0; x < BRICK_VOX; ++x) {
					m |= uint64_t(dense[dense_index(x, y, z)] != 0) << x;
				}
				out.rows[occ_row(ly * BRICK_VOX + y, lz * BRICK_VOX + z)] |= m << (lx * BRICK_VOX);
			}
		}
	}
}

Value world_voxel(const TerrainGen &gen, const EditList *ops, int32_t x, int32_t y, int32_t z) {
	Value v = gen.voxel(0, x, y, z);
	if (ops) {
		const int32_t lo[3] = { x, y, z }, hi[3] = { x + 1, y + 1, z + 1 };
		std::vector<uint32_t> which;
		ops->touching(0, 0, lo, hi, which);
		for (uint32_t i : which) {
			if ((*ops)[i].contains(0, x, y, z)) {
				v = (*ops)[i].apply_at(0, x, y, z, v);
			}
		}
	}
	return v;
}

void generate_brick_values(const TerrainGen &gen, const EditList *ops, int32_t bx, int32_t by, int32_t bz, Value *dense) {
	TerrainGen::BrickColumn col;
	gen.brick_column(0, bx, bz, col);
	Value u = 0;
	const NodeKind k = gen.classify_brick(col, by, u);
	if (k == NodeKind::Mixed) {
		gen.fill_brick(col, by, dense);
	} else {
		std::fill(dense, dense + BRICK_VOXELS, k == NodeKind::Uniform ? u : Value(0));
	}
	if (ops) {
		const int32_t origin[3] = { bx * BRICK_VOX, by * BRICK_VOX, bz * BRICK_VOX };
		const int32_t hi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
		std::vector<uint32_t> which;
		ops->touching(0, 0, origin, hi, which);
		if (!which.empty()) {
			apply_ops_brick(*ops, which, 0, origin, dense);
		}
	}
}

bool build_delta(const TerrainGen &gen, const EditList &ops, size_t n, size_t max_uints, DeltaBuild &out) {
	const auto t0 = std::chrono::steady_clock::now();
	n = std::min(n, ops.size());
	// The level-0 bricks any op may change.
	std::unordered_set<uint64_t> seen;
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = ops[i];
		if (op.shape == EditShape::Delta) {
			if (op.delta) {
				for (uint32_t k = 0; k < op.delta->bricks(); ++k) {
					seen.insert(uint64_t(op.delta->gpu[8 + 2 * k]) | (uint64_t(op.delta->gpu[9 + 2 * k]) << 32));
				}
			}
			continue;
		}
		int32_t lo[3], hi[3];
		op.bounds(lo, hi);
		if (hi[0] <= lo[0] || hi[1] <= lo[1] || hi[2] <= lo[2]) {
			continue;  // an empty op
		}
		for (int32_t z = lo[2] >> 4; z <= (hi[2] - 1) >> 4; ++z) {
			for (int32_t y = lo[1] >> 4; y <= (hi[1] - 1) >> 4; ++y) {
				for (int32_t x = lo[0] >> 4; x <= (hi[0] - 1) >> 4; ++x) {
					seen.insert(EditDelta::key(x, y, z));
				}
			}
		}
	}
	std::vector<uint64_t> keys(seen.begin(), seen.end());
	std::sort(keys.begin(), keys.end());
	out.bricks_seen = uint32_t(keys.size());
	struct Kept {
		uint64_t key;
		uint32_t kind, value;
		std::vector<uint32_t> words, values;
	};
	std::vector<Kept> kept;
	std::unordered_map<uint64_t, TerrainGen::BrickColumn> cols;
	Value g[BRICK_VOXELS], f[BRICK_VOXELS], c[BRICK_VOXELS];
	std::vector<uint32_t> which;
	int32_t solid_lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, solid_hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	int32_t all_lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, all_hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	size_t uints = 8;
	for (uint64_t k : keys) {
		const int32_t b[3] = { int32_t((k >> 42) & 0x1FFFFFu) - (1 << 20), int32_t((k >> 21) & 0x1FFFFFu) - (1 << 20), int32_t(k & 0x1FFFFFu) - (1 << 20) };
		const uint64_t ck = EditDelta::key(b[0], 0, b[2]);
		auto it = cols.find(ck);
		if (it == cols.end()) {
			if (cols.size() > 4096) {
				cols.clear();
			}
			it = cols.emplace(ck, TerrainGen::BrickColumn()).first;
			gen.brick_column(0, b[0], b[2], it->second);
		}
		Value u = 0;
		const NodeKind kind = gen.classify_brick(it->second, b[1], u);
		if (kind == NodeKind::Mixed) {
			gen.fill_brick(it->second, b[1], g);
		} else {
			std::fill(g, g + BRICK_VOXELS, kind == NodeKind::Uniform ? u : Value(0));
		}
		std::copy(g, g + BRICK_VOXELS, f);
		const int32_t origin[3] = { b[0] * BRICK_VOX, b[1] * BRICK_VOX, b[2] * BRICK_VOX };
		const int32_t ohi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
		which.clear();
		ops.touching(0, 0, origin, ohi, which);
		while (!which.empty() && which.back() >= n) {
			which.pop_back();
		}
		apply_ops_brick(ops, which, 0, origin, f);
		// Air that was carved is kept too near the surface, though it was air: the coarser rings' ground
		// (fewer octaves, larger voxels) stands over the 5 cm ground in places, and without this a film
		// of it stayed over every hole. Found by the same ops on a brick of solid: what ends as air.
		constexpr int32_t OVER_GROUND = 256;
		const bool carved_air = origin[1] <= it->second.hmax + OVER_GROUND && std::find(g, g + BRICK_VOXELS, Value(0)) != g + BRICK_VOXELS;
		if (carved_air) {
			std::fill(c, c + BRICK_VOXELS, ~Value(0));
			apply_ops_brick(ops, which, 0, origin, c);
		}
		Kept kb;
		kb.key = k;
		kb.words.assign(BRICK_VOXELS / 32, 0u);
		uint32_t diff = 0;
		bool same = true, carve_only = true, solid = false;
		for (int i = 0; i < BRICK_VOXELS; ++i) {
			if (f[i] != g[i] || (carved_air && f[i] == 0 && c[i] == 0)) {
				kb.words[i >> 5] |= 1u << (i & 31);
				diff++;
				carve_only = carve_only && f[i] == 0;
				solid = solid || f[i] != 0;
			}
			same = same && f[i] == f[0];
		}
		if (diff == 0) {
			continue;
		}
		for (int a = 0; a < 3; ++a) {
			all_lo[a] = std::min(all_lo[a], origin[a]);
			all_hi[a] = std::max(all_hi[a], ohi[a]);
			if (solid) {
				solid_lo[a] = std::min(solid_lo[a], origin[a]);
				solid_hi[a] = std::max(solid_hi[a], ohi[a]);
			}
		}
		if (diff == uint32_t(BRICK_VOXELS) && same) {
			kb.kind = 0;
			kb.value = f[0];
			kb.words.clear();
		} else if (carve_only) {
			kb.kind = 2;
		} else {
			kb.kind = 1;
			for (int i = 0; i < BRICK_VOXELS; ++i) {
				if ((kb.words[i >> 5] >> (i & 31)) & 1u) {
					kb.values.push_back(f[i]);
				}
			}
			// Few distinct values (a fill, paint, carving): a palette and 4-bit indices (kind 3).
			std::vector<uint32_t> pal;
			for (uint32_t v : kb.values) {
				if (std::find(pal.begin(), pal.end(), v) == pal.end()) {
					pal.push_back(v);
					if (pal.size() > 16) {
						break;
					}
				}
			}
			if (pal.size() <= 16) {
				kb.kind = 3;
				std::vector<uint32_t> packed(1 + 16 + (kb.values.size() + 7) / 8, 0u);
				packed[0] = uint32_t(pal.size());
				std::copy(pal.begin(), pal.end(), packed.begin() + 1);
				for (size_t k = 0; k < kb.values.size(); ++k) {
					const uint32_t ix = uint32_t(std::find(pal.begin(), pal.end(), kb.values[k]) - pal.begin());
					packed[17 + k / 8] |= ix << ((k & 7) * 4);
				}
				kb.values = std::move(packed);
			}
		}
		uints += 6 + kb.words.size() + (kb.kind == 1 || kb.kind == 3 ? BRICK_VOXELS / 32 + kb.values.size() : 0);
		if (uints > max_uints) {
			return false;
		}
		kept.push_back(std::move(kb));
	}
	auto d = std::make_shared<EditDelta>();
	const uint32_t nb = uint32_t(kept.size());
	d->gpu.assign(8 + 6 * size_t(nb), 0u);
	d->gpu[0] = nb;
	for (int a = 0; a < 3; ++a) {
		d->gpu[1 + a] = uint32_t(solid_lo[a]);
		d->gpu[4 + a] = uint32_t(solid_hi[a]);
	}
	for (uint32_t i = 0; i < nb; ++i) {
		const Kept &kb = kept[i];
		d->gpu[8 + 2 * i] = uint32_t(kb.key);
		d->gpu[9 + 2 * i] = uint32_t(kb.key >> 32);
		const size_t rec = 8 + 2 * size_t(nb) + 4 * size_t(i);
		d->gpu[rec] = kb.kind;
		if (kb.kind == 0) {
			d->gpu[rec + 1] = kb.value;
			continue;
		}
		d->gpu[rec + 2] = uint32_t(d->gpu.size());
		d->gpu.insert(d->gpu.end(), kb.words.begin(), kb.words.end());
		if (kb.kind == 1 || kb.kind == 3) {
			d->gpu[rec + 3] = uint32_t(d->gpu.size());
			uint32_t at = 0;
			for (uint32_t w : kb.words) {
				d->gpu.push_back(at);
				at += uint32_t(std::popcount(w));
			}
			d->gpu[rec + 1] = uint32_t(d->gpu.size());
			d->gpu.insert(d->gpu.end(), kb.values.begin(), kb.values.end());
		}
	}
	d->build_sectors();
	out.bricks_kept = nb;
	out.op = EditOp();
	out.op.shape = EditShape::Delta;
	out.op.mode = EditMode::Fill;
	for (int a = 0; a < 3; ++a) {
		out.op.a[a] = nb ? all_lo[a] : 0;
		out.op.b[a] = nb ? all_hi[a] : 0;
	}
	out.op.delta = std::move(d);
	out.ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return true;
}

bool far_raycast(const TerrainGen &gen, const EditList *ops, const double origin[3], const double dir[3], double max_dist,
		int32_t hit[3], int32_t before[3]) {
	const double len = std::sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
	if (len <= 0.0) {
		return false;
	}
	const double d[3] = { dir[0] / len, dir[1] / len, dir[2] / len };
	// Where the ray is inside a Fill op's box (placed terrain the height field does not know).
	std::vector<std::pair<double, double>> fills;
	if (ops) {
		for (size_t oi = 0; oi < ops->size(); ++oi) {
			const EditOp &op = (*ops)[oi];
			if (op.mode != EditMode::Fill) {
				continue;
			}
			int32_t lo[3], hi[3];
			op.bounds(lo, hi);
			if (op.shape == EditShape::Delta) {
				if (!op.delta || int32_t(op.delta->gpu[1]) > int32_t(op.delta->gpu[4])) {
					continue;  // places nothing solid
				}
				for (int a = 0; a < 3; ++a) {
					lo[a] = int32_t(op.delta->gpu[1 + a]);
					hi[a] = int32_t(op.delta->gpu[4 + a]);
				}
			}
			double t0 = 0.0, t1 = max_dist;
			for (int a = 0; a < 3 && t0 <= t1; ++a) {
				if (std::abs(d[a]) < 1e-12) {
					if (origin[a] < lo[a] - 1 || origin[a] > hi[a] + 1) {
						t1 = -1.0;
					}
					continue;
				}
				double ta = (lo[a] - 1 - origin[a]) / d[a], tb = (hi[a] + 1 - origin[a]) / d[a];
				if (ta > tb) {
					std::swap(ta, tb);
				}
				t0 = std::max(t0, ta);
				t1 = std::min(t1, tb);
			}
			if (t0 <= t1) {
				fills.push_back({ t0, t1 });
			}
		}
	}
	auto in_fill = [&](double a, double b) {
		for (const auto &f : fills) {
			if (f.first <= b && f.second >= a) {
				return true;
			}
		}
		return false;
	};
	// The voxel walk over [ta, tb]: the first solid voxel.
	auto walk = [&](double ta, double tb) {
		double o[3] = { origin[0] + d[0] * ta, origin[1] + d[1] * ta, origin[2] + d[2] * ta };
		double t_max[3], t_delta[3];
		int32_t v[3], step[3];
		for (int a = 0; a < 3; ++a) {
			v[a] = int32_t(std::floor(o[a]));
			step[a] = d[a] > 0 ? 1 : -1;
			t_delta[a] = d[a] != 0.0 ? std::abs(1.0 / d[a]) : 1e30;
			const double edge = d[a] > 0 ? double(v[a] + 1) - o[a] : o[a] - double(v[a]);
			t_max[a] = d[a] != 0.0 ? edge * t_delta[a] : 1e30;
		}
		int32_t prev[3] = { v[0], v[1], v[2] };
		double t = 0.0;
		while (t <= tb - ta) {
			if (world_voxel(gen, ops, v[0], v[1], v[2]) != 0) {
				for (int a = 0; a < 3; ++a) {
					hit[a] = v[a];
					before[a] = prev[a];
				}
				return true;
			}
			for (int a = 0; a < 3; ++a) {
				prev[a] = v[a];
			}
			const int a = t_max[0] < t_max[1] ? (t_max[0] < t_max[2] ? 0 : 2) : (t_max[1] < t_max[2] ? 1 : 2);
			v[a] += step[a];
			t = t_max[a];
			t_max[a] += t_delta[a];
		}
		return false;
	};
	// The coarse walk: steps of a quarter of the height above ground (4 to 64 voxels); where the ray
	// is near or under the ground, or in a Fill op's box, the voxel walk over that step and a little
	// past it.
	constexpr double PAST = 16.0;
	double t_prev = 0.0;
	double t = 0.0;
	while (t <= max_dist) {
		const double p[3] = { origin[0] + d[0] * t, origin[1] + d[1] * t, origin[2] + d[2] * t };
		const double h = double(gen.height(int32_t(std::floor(p[0])), int32_t(std::floor(p[2])), 0));
		const double above = p[1] - h;
		const double step = std::clamp(above * 0.25, 4.0, 64.0);
		if (above < 4.0 || in_fill(t_prev, t + step)) {
			const double tb = std::min(max_dist, t + PAST);
			if (walk(t_prev, tb)) {
				return true;
			}
			t_prev = tb;
			t = tb + 1.0;
			continue;
		}
		t_prev = t;
		t += step;
	}
	return false;
}

namespace {

// The voxels the line from a to b (grid points) crosses, in order, a's first: `visit(v)` returns true
// to stop. Whether it stopped.
template <class Visit>
bool walk_line(const double a[3], const double b[3], Visit &&visit) {
	int32_t v[3], step[3];
	double t_max[3], t_delta[3];  // in parts of the line, 0..1
	for (int k = 0; k < 3; ++k) {
		const double d = b[k] - a[k];
		v[k] = int32_t(std::floor(a[k]));
		step[k] = d > 0 ? 1 : -1;
		t_delta[k] = d != 0.0 ? std::abs(1.0 / d) : 1e30;
		t_max[k] = d != 0.0 ? (d > 0 ? double(v[k] + 1) - a[k] : a[k] - double(v[k])) * t_delta[k] : 1e30;
	}
	while (true) {
		if (visit(v)) {
			return true;
		}
		const int k = t_max[0] < t_max[1] ? (t_max[0] < t_max[2] ? 0 : 2) : (t_max[1] < t_max[2] ? 1 : 2);
		if (t_max[k] > 1.0) {
			return false;
		}
		v[k] += step[k];
		t_max[k] += t_delta[k];
	}
}

} // namespace

bool planet_raycast(const RingSet &set, const EditList *ops, const PlanetFace &chart, const double origin[3], const double dir[3],
		double max_m, int32_t hit[3], int32_t before[3], bool &far) {
	const TerrainGen &gen = set.generator();
	far = false;
	auto grid_at = [&](double t, double g[3]) {
		const double p[3] = { origin[0] + dir[0] * t, origin[1] + dir[1] * t, origin[2] + dir[2] * t };
		return planet_to_grid(chart, p, g);
	};
	// The last open voxel, kept from piece to piece (a hit may be a piece's first voxel).
	int32_t prev[3];
	bool have_prev = false;
	auto open = [&](const int32_t v[3]) {
		std::copy(v, v + 3, prev);
		have_prev = true;
	};
	auto found = [&](const int32_t v[3]) {
		std::copy(v, v + 3, hit);
		std::copy(have_prev ? prev : v, (have_prev ? prev : v) + 3, before);
	};
	// Past ring 0, voxels a brick at a time (the last one kept): a ray stays in one for many steps, and
	// one voxel costs its whole brick's heights and caves.
	std::vector<Value> dense;
	int32_t brick[3] = { INT32_MIN, 0, 0 };
	auto solid = [&](const int32_t v[3]) {
		const int32_t b[3] = { v[0] >> 4, v[1] >> 4, v[2] >> 4 };
		if (dense.empty() || b[0] != brick[0] || b[1] != brick[1] || b[2] != brick[2]) {
			dense.resize(BRICK_VOXELS);
			generate_brick_values(gen, ops, b[0], b[1], b[2], dense.data());
			std::copy(b, b + 3, brick);
		}
		return dense[dense_index(v[0] & 15, v[1] & 15, v[2] & 15)] != 0;
	};
	double ga[3], gb[3];
	if (!grid_at(0.0, ga)) {
		return false;  // the camera is never on the far side of its own area's grid
	}

	// 1. Ring 0's voxels, until the ray leaves its window.
	constexpr double PIECE_M = 2.0;
	double t = 0.0;
	while (t < max_m) {
		const double tb = std::min(max_m, t + PIECE_M);
		if (!grid_at(tb, gb)) {
			break;
		}
		int state = 0;
		walk_line(ga, gb, [&](const int32_t v[3]) {
			state = set.ring0_solid(v);
			if (state > 0) {
				found(v);
			} else if (state == 0) {
				open(v);
			}
			return state != 0;
		});
		if (state > 0) {
			return true;
		}
		if (state < 0) {
			break;  // this piece again from its start, from the generator
		}
		std::copy(gb, gb + 3, ga);
		t = tb;
	}
	if (t >= max_m) {
		return false;
	}

	// 2. Past it: the generator and the ops. The Fill ops the ray passes near (placed terrain the
	// heights do not know): spheres and boxes by the stretch of ray inside a ball around them, a Delta
	// (the log's head compacted: its box may span the whole area) by its sectors.
	struct FillOp {
		const EditOp *op;
		double t0, t1;
	};
	std::vector<FillOp> fills;
	for (size_t oi = 0; ops && oi < ops->size(); ++oi) {
		const EditOp &op = (*ops)[oi];
		if (op.mode != EditMode::Fill) {
			continue;
		}
		if (op.shape == EditShape::Delta) {
			if (op.delta && int32_t(op.delta->gpu[1]) <= int32_t(op.delta->gpu[4])) {
				fills.push_back({ &op, 0.0, max_m });
			}
			continue;
		}
		int32_t lo[3], hi[3];
		op.bounds(lo, hi);
		if (lo[0] >= hi[0] || lo[1] >= hi[1] || lo[2] >= hi[2]) {
			continue;  // an empty op compaction left
		}
		const double gc[3] = { (lo[0] + hi[0]) * 0.5, (lo[1] + hi[1]) * 0.5, (lo[2] + hi[2]) * 0.5 };
		double c[3], r = 0.0;
		planet_to_world(chart, gc, c);
		for (int i = 0; i < 8; ++i) {
			const double g[3] = { double(i & 1 ? hi[0] : lo[0]), double(i & 2 ? hi[1] : lo[1]), double(i & 4 ? hi[2] : lo[2]) };
			double w[3];
			planet_to_world(chart, g, w);
			r = std::max(r, std::sqrt((w[0] - c[0]) * (w[0] - c[0]) + (w[1] - c[1]) * (w[1] - c[1]) + (w[2] - c[2]) * (w[2] - c[2])));
		}
		r += 0.2;
		double along = 0.0, d2 = 0.0;
		for (int k = 0; k < 3; ++k) {
			along += (c[k] - origin[k]) * dir[k];
			d2 += (c[k] - origin[k]) * (c[k] - origin[k]);
		}
		const double half2 = r * r - (d2 - along * along);
		if (half2 > 0.0) {
			const double h = std::sqrt(half2);
			if (along + h >= t && along - h <= max_m) {
				fills.push_back({ &op, along - h, along + h });
			}
		}
	}
	// Might a Fill op have put something in the piece from ga (at ta) to gb (at tb)?
	auto near_fill = [&](double ta, double tb) {
		int32_t lo[3], hi[3];
		for (int k = 0; k < 3; ++k) {
			lo[k] = int32_t(std::floor(std::min(ga[k], gb[k]))) - 1;
			hi[k] = int32_t(std::floor(std::max(ga[k], gb[k]))) + 2;
		}
		for (const FillOp &f : fills) {
			if (f.t0 > tb || f.t1 < ta) {
				continue;
			}
			if (f.op->shape != EditShape::Delta) {
				return true;
			}
			for (int32_t z = lo[2] >> 6; z <= (hi[2] - 1) >> 6; ++z) {
				for (int32_t y = lo[1] >> 6; y <= (hi[1] - 1) >> 6; ++y) {
					for (int32_t x = lo[0] >> 6; x <= (hi[0] - 1) >> 6; ++x) {
						if (f.op->delta->touches_sector(0, x, y, z)) {
							return true;
						}
					}
				}
			}
		}
		return false;
	};
	auto above_at = [&](const double g[3]) {
		return g[1] - double(gen.height(int32_t(std::floor(g[0])), int32_t(std::floor(g[2])), 0));
	};
	// Pieces of a quarter of the height above the ground (4 to 64 voxels), as far_raycast's; one that
	// starts or ends near the ground, or passes a Fill op's voxels, is walked voxel by voxel.
	constexpr double NEAR = 4.0;
	double above = above_at(ga);
	while (t < max_m) {
		const double tb = std::min(max_m, t + std::clamp(above * 0.25, 4.0, 64.0) * PLANET_VOXEL_M);
		if (!grid_at(tb, gb)) {
			return false;  // past the grid's reach (its far side)
		}
		const double above_b = above_at(gb);
		if (above < NEAR || above_b < NEAR || near_fill(t, tb)) {
			const bool hit_it = walk_line(ga, gb, [&](const int32_t v[3]) {
				if (solid(v)) {
					found(v);
					return true;
				}
				open(v);
				return false;
			});
			if (hit_it) {
				far = true;
				return true;
			}
		} else {
			// Skipped: its end is open, and the next piece starts there.
			const int32_t v[3] = { int32_t(std::floor(gb[0])), int32_t(std::floor(gb[1])), int32_t(std::floor(gb[2])) };
			open(v);
		}
		std::copy(gb, gb + 3, ga);
		above = above_b;
		t = tb;
	}
	return false;
}

FarSectors::FarSectors(const TerrainGen &gen, int threads, size_t max_sectors) :
		gen_(gen), max_sectors_(max_sectors) {
	pool_ = std::make_unique<JobPool>(std::max(1, threads));
}

FarSectors::~FarSectors() {
	pool_.reset();  // workers write into the cache
}

bool FarSectors::get(const IVec3s &sector, SectorOccupancy &out) {
	std::lock_guard<std::mutex> lock(mutex_);
	auto it = cache_.find(sector);
	if (it != cache_.end() && it->second.epoch == epoch_) {
		out = *it->second.occ;
		lru_.splice(lru_.begin(), lru_, it->second.lru);
		return true;
	}
	if (queued_.count(sector)) {
		return false;
	}
	queued_.insert(sector);
	const std::shared_ptr<const EditList> ops = ops_;
	const uint64_t epoch = epoch_;
	pool_->push(0, [this, sector, ops, epoch]() {
		const auto t0 = std::chrono::steady_clock::now();
		auto occ = std::make_unique<SectorOccupancy>();
		generate_sector_occupancy(gen_, ops.get(), sector, *occ);
		const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		std::lock_guard<std::mutex> lock(mutex_);
		queued_.erase(sector);
		stats_.gen_ms_last = ms;
		if (epoch != epoch_) {
			return;  // an op came in meanwhile: asked again next time
		}
		stats_.generated_total++;
		auto e = cache_.find(sector);
		if (e == cache_.end()) {
			lru_.push_front(sector);
			Entry ne;
			ne.lru = lru_.begin();
			e = cache_.emplace(sector, std::move(ne)).first;
		} else {
			lru_.splice(lru_.begin(), lru_, e->second.lru);
		}
		e->second.occ = std::move(occ);
		e->second.epoch = epoch;
		while (cache_.size() > max_sectors_) {
			cache_.erase(lru_.back());
			lru_.pop_back();
		}
	});
	return false;
}

void FarSectors::update(const std::shared_ptr<const EditList> &ops, std::vector<IVec3s> &changed) {
	std::lock_guard<std::mutex> lock(mutex_);
	const size_t n = ops ? ops->size() : 0;
	if (n < ops_seen_) {
		ops_seen_ = 0;  // a new log (loaded)
	}
	if (n == ops_seen_) {
		ops_ = ops;
		return;
	}
	// New ops: drop the cached sectors they touch (their collision is rebuilt from a new snapshot);
	// the rest are still right, so they move to the new epoch.
	const uint64_t next = epoch_ + 1;
	for (auto it = cache_.begin(); it != cache_.end();) {
		const int32_t lo[3] = { it->first[0] * SECTOR_VOX, it->first[1] * SECTOR_VOX, it->first[2] * SECTOR_VOX };
		const int32_t hi[3] = { lo[0] + SECTOR_VOX, lo[1] + SECTOR_VOX, lo[2] + SECTOR_VOX };
		bool touched = false;
		for (size_t i = ops_seen_; i < n && !touched; ++i) {
			touched = (*ops)[i].touches(0, lo, hi);
		}
		if (touched) {
			changed.push_back(it->first);
			lru_.erase(it->second.lru);
			it = cache_.erase(it);
		} else {
			if (it->second.epoch == epoch_) {
				it->second.epoch = next;
			}
			++it;
		}
	}
	epoch_ = next;  // jobs in flight were made against the old log: their results are dropped
	ops_ = ops;
	ops_seen_ = n;
}

FarSectors::Stats FarSectors::stats() const {
	std::lock_guard<std::mutex> lock(mutex_);
	Stats s = stats_;
	s.cached = cache_.size();
	s.queued = queued_.size();
	return s;
}

} // namespace vox
