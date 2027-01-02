#include "godot/voxel_planet.h"

#include "core/gpu_layout.h"
#include "core/planet.h"
#include "core/planet_body.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <thread>

using namespace godot;

void VoxelPlanet::_bind_methods() {
	ClassDB::bind_static_method("VoxelPlanet", D_METHOD("set_body", "theme", "radius"), &VoxelPlanet::set_body);
	ClassDB::bind_static_method("VoxelPlanet", D_METHOD("set_recipe", "recipe", "radius"), &VoxelPlanet::set_recipe);
	ClassDB::bind_static_method("VoxelPlanet", D_METHOD("get_body"), &VoxelPlanet::get_body);
	ClassDB::bind_method(D_METHOD("create", "seed", "map_size"), &VoxelPlanet::create);
	ClassDB::bind_method(D_METHOD("get_seed"), &VoxelPlanet::get_seed);
	ClassDB::bind_method(D_METHOD("make_current"), &VoxelPlanet::make_current);
	ClassDB::bind_method(D_METHOD("bake_ball", "edge"), &VoxelPlanet::bake_ball);
	ClassDB::bind_method(D_METHOD("highest"), &VoxelPlanet::highest);
	ClassDB::bind_method(D_METHOD("get_map_size"), &VoxelPlanet::get_map_size);
	ClassDB::bind_method(D_METHOD("get_radius"), &VoxelPlanet::get_radius);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &VoxelPlanet::get_voxel_size);
	ClassDB::bind_method(D_METHOD("get_max_height"), &VoxelPlanet::get_max_height);
	ClassDB::bind_method(D_METHOD("get_bake_ms"), &VoxelPlanet::get_bake_ms);
	ClassDB::bind_method(D_METHOD("edit_sphere", "centre", "radius", "mode"), &VoxelPlanet::edit_sphere);
	ClassDB::bind_method(D_METHOD("edit_pieces", "edits"), &VoxelPlanet::edit_pieces);
	ClassDB::bind_method(D_METHOD("get_edited_texels"), &VoxelPlanet::get_edited_texels);
	ClassDB::bind_method(D_METHOD("map_height", "dir"), &VoxelPlanet::map_height);
	ClassDB::bind_method(D_METHOD("map_texel", "face", "i", "j"), &VoxelPlanet::map_texel);
	ClassDB::bind_method(D_METHOD("map_tile_max", "face", "ti", "tj"), &VoxelPlanet::map_tile_max);
	ClassDB::bind_method(D_METHOD("surface_radius", "dir"), &VoxelPlanet::surface_radius);
	ClassDB::bind_method(D_METHOD("face_of", "p"), &VoxelPlanet::face_of);
	ClassDB::bind_method(D_METHOD("chart_centred", "centre", "u_hint"), &VoxelPlanet::chart_centred);
	ClassDB::bind_method(D_METHOD("chart_axes", "chart"), &VoxelPlanet::chart_axes);
	ClassDB::bind_method(D_METHOD("chart_to_grid", "chart", "p"), &VoxelPlanet::chart_to_grid);
	ClassDB::bind_method(D_METHOD("chart_to_world", "chart", "g"), &VoxelPlanet::chart_to_world);
	ClassDB::bind_method(D_METHOD("to_grid", "face", "p"), &VoxelPlanet::to_grid);
	ClassDB::bind_method(D_METHOD("to_world", "face", "g"), &VoxelPlanet::to_world);
}

void VoxelPlanet::set_body(int theme, double radius) {
	vox::set_planet_body(theme, radius);
}

void VoxelPlanet::set_recipe(const Dictionary &recipe, double radius) {
	vox::PlanetRecipe r = vox::planet_recipe(int(recipe.get("shape", 1)));
	r.look = int(recipe.get("look", r.look));
	r.mark = int(recipe.get("mark", r.mark));
	r.caves = int(recipe.get("caves", r.caves));
	r.air = int(recipe.get("air", r.air));
	r.ore = int(recipe.get("ore", r.ore));
	r.sea = bool(recipe.get("sea", r.sea));
	vox::set_planet_body(r, radius);
}

Dictionary VoxelPlanet::get_body() {
	const vox::PlanetBody &b = vox::planet_body();
	Dictionary d;
	d["theme"] = b.theme;
	d["radius"] = b.radius_m;
	d["sea"] = b.sea;
	d["air"] = b.air;
	d["air_top"] = b.air_top;
	d["air_high"] = b.air_high;
	d["air_beta"] = Vector3(float(b.air_beta[0]), float(b.air_beta[1]), float(b.air_beta[2]));
	d["face_half"] = vox::PLANET_FACE_HALF;
	d["core_radius"] = vox::planet_radius_at(vox::PLANET_FLOOR_Y);
	d["landmark"] = Vector3(float(b.mark[0]), float(b.mark[1]), float(b.mark[2])).normalized();
	d["landmark_radius"] = b.mark_r * vox::PLANET_VOXEL_M;
	d["defines"] = String(vox::planet_body_defines().c_str());
	return d;
}

float VoxelPlanet::create(int seed, int map_size) {
	const auto t0 = std::chrono::steady_clock::now();
	std::lock_guard<std::mutex> lock(map_mutex_);
	columns_.clear();
	seed_ = seed;
	gen_ = vox::TerrainGen(uint32_t(seed));
	map_size_ = std::clamp(map_size, 64, 4096) & ~15;
	const int S = map_size_;
	const int T = S / 16;
	const size_t texels = size_t(6) * S * S;
	const size_t tiles = size_t(6) * T * T;
	std::vector<int16_t> h(texels);
	// The texel spacing in level-0 cells is 2 FACE_HALF / S: octaves finer than twice it are dropped.
	int level = 0;
	while ((2 * vox::PLANET_FACE_HALF / S) > (1 << (level + 1))) {
		level++;
	}
	const int threads = std::max(1, int(std::thread::hardware_concurrency()));
	std::atomic<int> next{ 0 };
	std::atomic<int32_t> hi{ INT32_MIN };
	const vox::PlanetState planet = vox::planet_state();
	planet_ = planet;
	auto work = [&]() {
		vox::set_planet_state(planet);
		int32_t local_hi = INT32_MIN;
		for (int row = next++; row < 6 * S; row = next++) {
			const int f = row / S, j = row % S;
			for (int i = 0; i < S; ++i) {
				const double a = ((i + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF;
				const double b = ((j + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF;
				double d[3];
				vox::planet_dir(f, a, b, d);
				int32_t p[3];
				vox::planet_noise_point(d, p);
				const int32_t y = std::clamp(gen_.planet_height(p, level), -H_MAX, H_MAX);
				h[size_t(f) * S * S + size_t(j) * S + i] = int16_t(y);
				local_hi = std::max(local_hi, y);
			}
		}
		int32_t cur = hi.load();
		while (local_hi > cur && !hi.compare_exchange_weak(cur, local_hi)) {
		}
	};
	std::vector<std::thread> pool;
	for (int k = 1; k < threads; ++k) {
		pool.emplace_back(work);
	}
	work();
	for (std::thread &t : pool) {
		t.join();
	}
	max_y_ = hi.load();
	std::vector<int16_t> tmax(tiles);
	for (int f = 0; f < 6; ++f) {
		for (int tj = 0; tj < T; ++tj) {
			for (int ti = 0; ti < T; ++ti) {
				int16_t m = INT16_MIN;
				for (int j = 0; j < 16; ++j) {
					for (int i = 0; i < 16; ++i) {
						m = std::max(m, h[size_t(f) * S * S + size_t(tj * 16 + j) * S + size_t(ti * 16 + i)]);
					}
				}
				tmax[size_t(f) * T * T + size_t(tj) * T + ti] = m;
			}
		}
	}
	map_.assign((texels + tiles + 1) / 2, 0u);
	auto put = [&](size_t k, int16_t v) {
		map_[k >> 1] |= uint32_t(encode(v, v >= vox::PLANET_SEA_Y)) << (16 * (k & 1));
	};
	for (size_t k = 0; k < texels; ++k) {
		put(k, h[k]);
	}
	for (size_t k = 0; k < tiles; ++k) {
		put(texels + k, tmax[k]);
	}
	full_version_ = ++version_;
	chunk_version_.assign((map_.size() + CHUNK_UINTS - 1) / CHUNK_UINTS, version_);
	bake_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return float(bake_ms_);
}

void VoxelPlanet::make_current() const {
	vox::set_planet_state(planet_);
}

// A direction on a cube map's face, as Vulkan lays them out.
static void cube_way(int f, double u, double v, double d[3]) {
	const double w[6][3] = { { 1, -v, -u }, { -1, -v, u }, { u, 1, v }, { u, -1, -v }, { u, -v, 1 }, { -u, -v, -1 } };
	const double len = std::sqrt(1.0 + u * u + v * v);
	for (int k = 0; k < 3; ++k) {
		d[k] = w[f][k] / len;
	}
}

Array VoxelPlanet::bake_ball(int edge) const {
	const vox::PlanetUse use(planet_);
	const vox::PlanetState planet = planet_;
	const int E = std::clamp(edge, 16, 1024);
	std::vector<PackedByteArray> colour(6), shape(6);
	for (int f = 0; f < 6; ++f) {
		colour[f].resize(int64_t(E) * E * 4);
		shape[f].resize(int64_t(E) * E * 4);
	}
	std::vector<uint8_t *> cp(6), sp(6);
	for (int f = 0; f < 6; ++f) {
		cp[f] = colour[f].ptrw();
		sp[f] = shape[f].ptrw();
	}
	int level = 0;
	while ((2 * vox::PLANET_FACE_HALF / E) > (1 << (level + 1))) {
		level++;
	}
	std::atomic<int> next{ 0 };
	auto work = [&]() {
		vox::set_planet_state(planet);
		auto radius = [&](const double d[3], int32_t p[3], int32_t &h) {
			vox::planet_noise_point(d, p);
			h = gen_.planet_height(p, level);
			return vox::planet_radius_at(double(planet.body.sea ? std::max(h, vox::PLANET_SEA_Y) : h));
		};
		const double eps = 1.6 / E;
		for (int row = next++; row < 6 * E; row = next++) {
			const int f = row / E, j = row % E;
			for (int i = 0; i < E; ++i) {
				double d[3], a[3], b[3];
				cube_way(f, (i + 0.5) / E * 2.0 - 1.0, (j + 0.5) / E * 2.0 - 1.0, d);
				int32_t p[3], q[3], h, x;
				const double r = radius(d, p, h);
				// Its slope, from two places beside it.
				const int least = std::fabs(d[1]) < 0.9 ? 1 : 0;
				double t1[3] = { least == 1 ? -d[2] : 0.0, least == 1 ? 0.0 : d[2], least == 1 ? d[0] : -d[1] };
				const double l1 = std::sqrt(t1[0] * t1[0] + t1[1] * t1[1] + t1[2] * t1[2]);
				double t2[3];
				for (double &c : t1) {
					c /= l1;
				}
				t2[0] = d[1] * t1[2] - d[2] * t1[1];
				t2[1] = d[2] * t1[0] - d[0] * t1[2];
				t2[2] = d[0] * t1[1] - d[1] * t1[0];
				double la = 0.0, lb = 0.0;
				for (int k = 0; k < 3; ++k) {
					a[k] = d[k] + t1[k] * eps;
					b[k] = d[k] + t2[k] * eps;
					la += a[k] * a[k];
					lb += b[k] * b[k];
				}
				for (int k = 0; k < 3; ++k) {
					a[k] /= std::sqrt(la);
					b[k] /= std::sqrt(lb);
				}
				const double sa = (radius(a, q, x) - r) / (r * eps), sb = (radius(b, q, x) - r) / (r * eps);
				double n[3], ln = 0.0;
				for (int k = 0; k < 3; ++k) {
					n[k] = d[k] - sa * t1[k] - sb * t2[k];
					ln += n[k] * n[k];
				}
				ln = std::sqrt(ln);
				vox::Value v = gen_.planet_top(p, h, std::hypot(sa, sb) > 0.85);
				int rgb[3] = { int((v >> 11) & 31) * 255 / 31, int((v >> 5) & 63) * 255 / 63, int(v & 31) * 255 / 31 };
				if (planet.body.sea && h < vox::PLANET_SEA_Y) {
					rgb[0] = 22, rgb[1] = 62, rgb[2] = 92;
				}
				uint8_t *c = cp[f] + (size_t(j) * E + i) * 4, *s = sp[f] + (size_t(j) * E + i) * 4;
				for (int k = 0; k < 3; ++k) {
					c[k] = uint8_t(rgb[k]);
					s[k] = uint8_t(std::clamp(int(std::lround((n[k] / ln * 0.5 + 0.5) * 255.0)), 0, 255));
				}
				c[3] = 255;
				s[3] = uint8_t(std::clamp(int(std::lround((r / planet.radius_m - 0.7) * 255.0)), 0, 255));
			}
		}
	};
	std::vector<std::thread> pool;
	for (int k = 1; k < std::max(1, int(std::thread::hardware_concurrency()) / 2); ++k) {
		pool.emplace_back(work);
	}
	work();
	for (std::thread &t : pool) {
		t.join();
	}
	Array out;
	for (int f = 0; f < 6; ++f) {
		out.push_back(colour[f]);
	}
	for (int f = 0; f < 6; ++f) {
		out.push_back(shape[f]);
	}
	return out;
}

void VoxelPlanet::set16(size_t k, int16_t v) {
	uint32_t &w = map_[k >> 1];
	const uint32_t shift = 16 * (k & 1);
	w = (w & ~(0xFFFFu << shift)) | (uint32_t(encode(v, ((w >> shift) & 0x8000u) != 0u)) << shift);
	chunk_version_[(k >> 1) / CHUNK_UINTS] = version_;
}

int VoxelPlanet::edit_sphere(Vector3 centre, float radius, int mode) {
	if (map_size_ <= 0 || radius <= 0.0f || (mode != 0 && mode != 1)) {
		return 0;
	}
	const double c[3] = { double(centre.x), double(centre.y), double(centre.z) };
	const double r = radius;
	const double c2 = c[0] * c[0] + c[1] * c[1] + c[2] * c[2];
	const double dist = std::sqrt(c2);
	if (dist <= r) {
		return 0;  // around the planet's centre
	}
	const int S = map_size_;
	// The voxels' ball is round in cells, and an area's cells are wider than they are tall (5.4 cm at the
	// sea by 5): the same shape here, sideways by angle (cells to a radian near an area's centre).
	const double cells_rad = vox::PLANET_FACE_HALF * std::tan(vox::PLANET_THETA) / vox::PLANET_THETA;
	const double rc = r / vox::PLANET_VOXEL_M;
	const double yc = (dist - vox::PLANET_R0_M) / vox::PLANET_VOXEL_M;
	const double n[3] = { c[0] / dist, c[1] / dist, c[2] / dist };
	// Texels the ball may cover: its angle over the narrowest texel's (0.59 of a face's mean).
	const int reach = int(std::ceil(rc / cells_rad / (0.5 * 1.5707963 / S))) + 1;
	std::lock_guard<std::mutex> lock(map_mutex_);
	version_++;
	int changed = 0;
	std::vector<std::pair<float, float>> stretch(1);
	for (int f = 0; f < 6; ++f) {
		double g[3];
		if (!vox::planet_to_grid(f, c, g)) {
			continue;
		}
		const int ci = int(std::floor((g[0] / vox::PLANET_FACE_HALF * 0.5 + 0.5) * S));
		const int cj = int(std::floor((g[2] / vox::PLANET_FACE_HALF * 0.5 + 0.5) * S));
		const int i0 = std::max(0, ci - reach), i1 = std::min(S - 1, ci + reach);
		const int j0 = std::max(0, cj - reach), j1 = std::min(S - 1, cj + reach);
		TileBox tiles;
		for (int j = j0; j <= j1; ++j) {
			for (int i = i0; i <= i1; ++i) {
				double d[3];
				vox::planet_dir(f, ((i + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF, ((j + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF, d);
				const double e[3] = { d[0] - n[0], d[1] - n[1], d[2] - n[2] };
				const double half2 = rc * rc - (e[0] * e[0] + e[1] * e[1] + e[2] * e[2]) * cells_rad * cells_rad;
				if (half2 <= 0.0) {
					continue;
				}
				const double half = std::sqrt(half2);
				stretch[0] = { float(yc - half), float(yc + half) };
				changed += edit_texel(f, i, j, d, stretch, mode == 1, tiles) ? 1 : 0;
			}
		}
		refresh_tiles(f, tiles);
	}
	return changed;
}

bool VoxelPlanet::edit_texel(int f, int i, int j, const double d[3], const std::vector<std::pair<float, float>> &stretches, bool fill, TileBox &tiles) {
	// A remnant thinner than this is no ground: the voxels' ball is rounded to whole cells, so a skin
	// could be left over a hole.
	constexpr float SKIN = 3.0f;
	const size_t k = size_t(f) * map_size_ * map_size_ + size_t(j) * map_size_ + i;
	const auto [it, fresh] = columns_.try_emplace(uint32_t(k));
	std::vector<std::pair<float, float>> &runs = it->second;
	if (fresh) {
		int32_t p[3];
		vox::planet_noise_point(d, p);
		runs.push_back({ -1.0e9f, float(gen_.planet_height(p, 0)) });
	}
	for (const auto &[lo, hi] : stretches) {
		std::vector<std::pair<float, float>> out;
		if (!fill) {
			for (const auto &run : runs) {
				if (run.second <= lo || run.first >= hi) {
					out.push_back(run);
					continue;
				}
				if (lo - run.first >= SKIN) {
					out.push_back({ run.first, lo });
				}
				if (run.second - hi >= SKIN) {
					out.push_back({ hi, run.second });
				}
			}
		} else {
			std::pair<float, float> add{ lo, hi };
			for (const auto &run : runs) {
				if (run.second < add.first || run.first > add.second) {
					out.push_back(run);
				} else {
					add.first = std::min(add.first, run.first);
					add.second = std::max(add.second, run.second);
				}
			}
			out.insert(std::lower_bound(out.begin(), out.end(), add), add);
		}
		runs = std::move(out);
	}
	// What stands on the ground, or was the ground. A bridge, or a ball in the air, is not in the map: it knows one height a texel,
	// and would fill the air under it (a wall, seen from close by on a small rock).
	constexpr float STEP = 10.0f;
	int32_t was_p[3];
	vox::planet_noise_point(d, was_p);
	const float was = float(gen_.planet_height(was_p, 0));
	float top = -1.0e6f;
	for (const auto &run : runs) {
		if (run.first <= std::max(was, top) + STEP) {
			top = run.second;
		}
	}
	const int16_t y = int16_t(std::clamp<long>(std::lround(top), -H_MAX, H_MAX));
	if (y == get16(k)) {
		return false;
	}
	set16(k, y);
	if (int32_t(y) > max_y_) {
		max_y_ = y;
	}
	tiles.lo[0] = std::min(tiles.lo[0], i / 16);
	tiles.hi[0] = std::max(tiles.hi[0], i / 16);
	tiles.lo[1] = std::min(tiles.lo[1], j / 16);
	tiles.hi[1] = std::max(tiles.hi[1], j / 16);
	return true;
}

void VoxelPlanet::refresh_tiles(int f, const TileBox &tiles) {
	const int S = map_size_, T = S / 16;
	for (int tj = tiles.lo[1]; tj <= tiles.hi[1]; ++tj) {
		for (int ti = tiles.lo[0]; ti <= tiles.hi[0]; ++ti) {
			int16_t m = INT16_MIN;
			for (int j = tj * 16; j < tj * 16 + 16; ++j) {
				for (int i = ti * 16; i < ti * 16 + 16; ++i) {
					m = std::max(m, get16(size_t(f) * S * S + size_t(j) * S + i));
				}
			}
			const size_t k = size_t(6) * S * S + size_t(f) * T * T + size_t(tj) * T + ti;
			if (m != get16(k)) {
				set16(k, m);
			}
		}
	}
}

int VoxelPlanet::edit_piece(const vox::EditOp &op, const float chart[4]) {
	if (map_size_ <= 0 || !op.is_piece() || !op.delta || op.mode == vox::EditMode::Paint) {
		return 0;
	}
	const int S = map_size_;
	const vox::PlanetFace F = vox::planet_chart(chart);
	std::lock_guard<std::mutex> lock(map_mutex_);
	bool any = false;
	int changed = 0;
	std::vector<std::pair<float, float>> stretches;
	for (int f = 0; f < 6; ++f) {
		// Its footprint on this face, a texel of room round it.
		int lo[2] = { S, S }, hi[2] = { -1, -1 };
		for (int n = 0; n < 9; ++n) {
			const double g[3] = { op.a[0] + (op.b[0] - op.a[0]) * (n % 3) * 0.5, double(op.b[1]), op.a[2] + (op.b[2] - op.a[2]) * (n / 3) * 0.5 };
			double w[3], q[3];
			vox::planet_to_world(F, g, w);
			if (!vox::planet_to_grid(f, w, q)) {
				continue;
			}
			for (int k = 0; k < 2; ++k) {
				const int t = int(std::floor((q[2 * k] / vox::PLANET_FACE_HALF * 0.5 + 0.5) * S));
				lo[k] = std::min(lo[k], t - 1);
				hi[k] = std::max(hi[k], t + 1);
			}
		}
		TileBox tiles;
		for (int j = std::max(0, lo[1]); j <= std::min(S - 1, hi[1]); ++j) {
			for (int i = std::max(0, lo[0]); i <= std::min(S - 1, hi[0]); ++i) {
				double d[3], g[3];
				vox::planet_dir(f, ((i + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF, ((j + 0.5) / S * 2.0 - 1.0) * vox::PLANET_FACE_HALF, d);
				if (!vox::planet_to_grid(F, d, g)) {
					continue;
				}
				const int32_t x = int32_t(std::floor(g[0])), z = int32_t(std::floor(g[2]));
				if (x < op.a[0] || x >= op.b[0] || z < op.a[2] || z >= op.b[2]) {
					continue;
				}
				// Its voxels in the column under the texel's middle.
				stretches.clear();
				vox::Value v;
				for (int32_t y = op.a[1]; y < op.b[1]; ++y) {
					if (!op.delta->lookup(x, y, z, v)) {
						continue;
					}
					if (stretches.empty() || stretches.back().second != float(y)) {
						stretches.push_back({ float(y), float(y) });
					}
					stretches.back().second = float(y + 1);
				}
				if (stretches.empty()) {
					continue;
				}
				if (!any) {
					any = true;
					version_++;
				}
				changed += edit_texel(f, i, j, d, stretches, op.mode == vox::EditMode::Fill, tiles) ? 1 : 0;
			}
		}
		refresh_tiles(f, tiles);
	}
	return changed;
}

int VoxelPlanet::edit_pieces(const Ref<VoxelMaskEdits> &e) {
	int n = 0;
	if (e.is_valid()) {
		for (const vox::EditOp &op : e->ops) {
			n += edit_piece(op, e->chart);
		}
	}
	return n;
}

void VoxelPlanet::take_map(uint64_t &version, bool &full, std::vector<MapUpload> &out) const {
	out.clear();
	std::lock_guard<std::mutex> lock(map_mutex_);
	full = version < full_version_;
	if (full) {
		out.push_back({ 0u, map_ });
	} else if (version != version_) {
		bool joined = false;
		for (size_t n = 0; n < chunk_version_.size(); ++n) {
			if (chunk_version_[n] <= version) {
				joined = false;
				continue;
			}
			const size_t a = n * CHUNK_UINTS, b = std::min(map_.size(), a + CHUNK_UINTS);
			if (!joined) {
				out.push_back({ uint32_t(a), {} });
			}
			out.back().data.insert(out.back().data.end(), map_.begin() + a, map_.begin() + b);
			joined = true;
		}
	}
	version = version_;
}

int VoxelPlanet::map_texel(int f, int i, int j) const {
	const int S = map_size_;
	if (f < 0 || f > 5 || i < 0 || j < 0 || i >= S || j >= S) {
		return INT16_MIN;
	}
	return get16(size_t(f) * S * S + size_t(j) * S + i);
}

int VoxelPlanet::map_tile_max(int f, int ti, int tj) const {
	const int S = map_size_, T = S / 16;
	if (f < 0 || f > 5 || ti < 0 || tj < 0 || ti >= T || tj >= T) {
		return INT16_MIN;
	}
	return get16(size_t(6) * S * S + size_t(f) * T * T + size_t(tj) * T + ti);
}

int VoxelPlanet::map_height(Vector3 dir) const {
	const double d[3] = { double(dir.x), double(dir.y), double(dir.z) };
	const int f = vox::planet_face_of(d);
	double g[3];
	if (map_size_ <= 0 || !vox::planet_to_grid(f, d, g)) {
		return INT16_MIN;
	}
	const int S = map_size_;
	const int i = std::clamp(int(std::floor((g[0] / vox::PLANET_FACE_HALF * 0.5 + 0.5) * S)), 0, S - 1);
	const int j = std::clamp(int(std::floor((g[2] / vox::PLANET_FACE_HALF * 0.5 + 0.5) * S)), 0, S - 1);
	return map_texel(f, i, j);
}

float VoxelPlanet::get_radius() const {
	return float(vox::PLANET_RADIUS_M);
}

float VoxelPlanet::get_voxel_size() const {
	return float(vox::PLANET_VOXEL_M);
}

float VoxelPlanet::get_max_height() const {
	return float((max_y_ - vox::PLANET_SEA_Y) * vox::PLANET_VOXEL_M);
}

float VoxelPlanet::surface_radius(Vector3 dir) const {
	double d[3] = { dir.x, dir.y, dir.z };
	const double len = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
	if (len <= 0.0) {
		return float(vox::PLANET_RADIUS_M);
	}
	for (double &c : d) {
		c /= len;
	}
	int32_t p[3];
	vox::planet_noise_point(d, p);
	return float(vox::planet_radius_at(double(gen_.planet_height(p, 0))));
}

int VoxelPlanet::face_of(Vector3 p) const {
	const double d[3] = { p.x, p.y, p.z };
	return vox::planet_face_of(d);
}

Vector3 VoxelPlanet::to_grid(int face, Vector3 p) const {
	const double w[3] = { p.x, p.y, p.z };
	double g[3];
	if (face < 0 || face > 5 || !vox::planet_to_grid(face, w, g)) {
		return Vector3(NAN, NAN, NAN);
	}
	return Vector3(real_t(g[0]), real_t(g[1]), real_t(g[2]));
}

Vector3 VoxelPlanet::to_world(int face, Vector3 g) const {
	if (face < 0 || face > 5) {
		return Vector3();
	}
	const double gg[3] = { g.x, g.y, g.z };
	double w[3];
	vox::planet_to_world(face, gg, w);
	return Vector3(real_t(w[0]), real_t(w[1]), real_t(w[2]));
}

static vox::PlanetFace chart_of(const Quaternion &q) {
	const float c[4] = { float(q.x), float(q.y), float(q.z), float(q.w) };
	return vox::planet_chart(c);
}

Quaternion VoxelPlanet::chart_centred(Vector3 centre, Vector3 u_hint) const {
	double n[3] = { double(centre.x), double(centre.y), double(centre.z) };
	double ln = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
	if (ln <= 0.0) {
		n[0] = 0;
		n[1] = 1;
		n[2] = 0;
		ln = 1;
	}
	for (double &x : n) {
		x /= ln;
	}
	double u[3] = { double(u_hint.x), double(u_hint.y), double(u_hint.z) };
	double un = u[0] * n[0] + u[1] * n[1] + u[2] * n[2];
	for (int k = 0; k < 3; ++k) {
		u[k] -= un * n[k];
	}
	double lu = std::sqrt(u[0] * u[0] + u[1] * u[1] + u[2] * u[2]);
	if (lu < 1e-6) {
		// No usable hint: any tangent direction (the world axis least along n).
		const int k = std::fabs(n[0]) < 0.9 ? 0 : 1;
		double a[3] = { 0, 0, 0 };
		a[k] = 1;
		const double an = a[0] * n[0] + a[1] * n[1] + a[2] * n[2];
		for (int j = 0; j < 3; ++j) {
			u[j] = a[j] - an * n[j];
		}
		lu = std::sqrt(u[0] * u[0] + u[1] * u[1] + u[2] * u[2]);
	}
	for (double &x : u) {
		x /= lu;
	}
	float q[4];
	vox::planet_chart_quat(u, n, q);
	return Quaternion(q[0], q[1], q[2], q[3]);
}

Array VoxelPlanet::chart_axes(Quaternion q) const {
	const vox::PlanetFace c = chart_of(q);
	Array a;
	a.push_back(Vector3(float(c.n[0]), float(c.n[1]), float(c.n[2])));
	a.push_back(Vector3(float(c.u[0]), float(c.u[1]), float(c.u[2])));
	a.push_back(Vector3(float(c.v[0]), float(c.v[1]), float(c.v[2])));
	return a;
}

Vector3 VoxelPlanet::chart_to_grid(Quaternion q, Vector3 p) const {
	const double w[3] = { double(p.x), double(p.y), double(p.z) };
	double g[3];
	if (!vox::planet_to_grid(chart_of(q), w, g)) {
		return Vector3(NAN, NAN, NAN);
	}
	return Vector3(float(g[0]), float(g[1]), float(g[2]));
}

Vector3 VoxelPlanet::chart_to_world(Quaternion q, Vector3 g) const {
	const double gg[3] = { double(g.x), double(g.y), double(g.z) };
	double w[3];
	vox::planet_to_world(chart_of(q), gg, w);
	return Vector3(float(w[0]), float(w[1]), float(w[2]));
}
