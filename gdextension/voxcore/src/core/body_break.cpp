// Engine-agnostic. NO Godot headers here.
#include "core/body_break.h"

#include "core/bodies.h"

#include <algorithm>
#include <bit>
#include <climits>
#include <cmath>

namespace vox {

std::shared_ptr<BodyGrid> body_grid_of(const int32_t dims[3], const int32_t shift[3], DeltaWriter &w, double mass);  // body_grid.cpp

namespace {
float lattice(int32_t x, int32_t y, int32_t z, uint32_t salt) {
	uint32_t h = uint32_t(x) * 0x9E3779B1u ^ uint32_t(y) * 0x85EBCA77u ^ uint32_t(z) * 0xC2B2AE3Du ^ salt * 0x27D4EB2Fu;
	h = (h ^ (h >> 15)) * 0x2C1B3C6Du;
	h = (h ^ (h >> 12)) * 0x297A2D39u;
	h ^= h >> 15;
	return float(h) * (2.f / 4294967296.f) - 1.f;
}
struct Part {
	int32_t b[3];
	bool whole;  // all of the brick's voxels
	uint32_t words[BRICK_VOXELS / 32];
};
} // namespace

void break_grid(const BodyGrid &g, const BreakPattern &p, std::vector<Fragment> &out) {
	const int n = int(p.seeds.size() / 3);
	// Nearest: the least of k + g . x, for g = -2 s^2 seed.
	std::vector<float> G(size_t(n) * 3), K(size_t(n), 0.f);
	for (int i = 0; i < n; ++i) {
		for (int k = 0; k < 3; ++k) {
			const float s2 = p.scale[k] * p.scale[k], at = p.seeds[size_t(i * 3 + k)] + float(g.shift[k]);
			G[size_t(i * 3 + k)] = -2.f * s2 * at;
			K[size_t(i)] += s2 * at * at;
		}
	}
	std::vector<std::vector<Part>> parts{ size_t(n) };
	std::vector<int> near;
	std::vector<uint32_t> words(size_t(n) * (BRICK_VOXELS / 32));
	const int32_t nb[3] = { g.bricks(0), g.bricks(1), g.bricks(2) };
	const uint32_t brick_n = g.delta->bricks();
	for (uint32_t bi = 0; bi < brick_n; ++bi) {
		int32_t b[3];
		g.delta->brick_at(bi, b);
		uint32_t set[BRICK_VOXELS / 32];
		g.delta->brick_bits(bi, set);
		// The seeds that can be nearest somewhere in it.
		const float c[3] = { b[0] * 16 + 8.f, b[1] * 16 + 8.f, b[2] * 16 + 8.f };
		int best = 0;
		float least = 1e30f;
		auto f = [&](int i, const float x[3]) { return K[size_t(i)] + G[size_t(i * 3)] * x[0] + G[size_t(i * 3 + 1)] * x[1] + G[size_t(i * 3 + 2)] * x[2]; };
		for (int i = 0; i < n; ++i) {
			const float v = f(i, c);
			if (v < least) {
				least = v;
				best = i;
			}
		}
		near.clear();
		for (int i = 0; i < n; ++i) {
			float r = 0.f;
			for (int k = 0; k < 3; ++k) {
				r += std::fabs(G[size_t(i * 3 + k)] - G[size_t(best * 3 + k)]) * (8.f + p.rough);
			}
			if (i == best || f(i, c) - r <= least) {
				near.push_back(i);
			}
		}
		auto put = [&](int i, const uint32_t *w) {
			Part q;
			std::copy(b, b + 3, q.b);
			std::copy(w, w + BRICK_VOXELS / 32, q.words);
			parts[size_t(i)].push_back(q);
		};
		if (near.size() == 1) {
			put(best, set);
			continue;
		}
		for (int i : near) {
			std::fill_n(words.begin() + i * (BRICK_VOXELS / 32), BRICK_VOXELS / 32, 0u);
		}
		const float inv = 1.f / p.grain;
		const int32_t lx = int32_t(std::floor(float(b[0] * 16) * inv));
		constexpr int LX = 18;
		for (int row = 0; row < BRICK_VOX * BRICK_VOX; ++row) {
			uint32_t m = (set[row >> 1] >> ((row & 1) * 16)) & 0xFFFFu;
			if (!m) {
				continue;
			}
			const float y = b[1] * 16 + (row & 15) + 0.5f, z = b[2] * 16 + (row >> 4) + 0.5f;
			float at[LX][3] = {};
			if (p.rough > 0.f) {
				const float fy = y * inv, fz = z * inv;
				const int32_t iy = int32_t(std::floor(fy)), iz = int32_t(std::floor(fz));
				float ty = fy - iy, tz = fz - iz;
				ty = ty * ty * (3.f - 2.f * ty);
				tz = tz * tz * (3.f - 2.f * tz);
				const int count = std::min(LX, int(std::floor((b[0] * 16 + 15.5f) * inv)) - lx + 2);
				for (int i = 0; i < count; ++i) {
					for (int k = 0; k < 3; ++k) {
						const uint32_t s = p.noise * 3u + uint32_t(k);
						const float a0 = lattice(lx + i, iy, iz, s), a1 = lattice(lx + i, iy + 1, iz, s), b0 = lattice(lx + i, iy, iz + 1, s), b1 = lattice(lx + i, iy + 1, iz + 1, s);
						const float u = a0 + (a1 - a0) * ty, v = b0 + (b1 - b0) * ty;
						at[i][k] = (u + (v - u) * tz) * p.rough;
					}
				}
			}
			while (m) {
				const int xi = std::countr_zero(m);
				m &= m - 1;
				float x[3] = { b[0] * 16 + xi + 0.5f, y, z };
				if (p.rough > 0.f) {
					const float fx = x[0] * inv;
					const int32_t ix = int32_t(std::floor(fx));
					float tx = fx - ix;
					tx = tx * tx * (3.f - 2.f * tx);
					for (int k = 0; k < 3; ++k) {
						x[k] += at[ix - lx][k] + (at[ix - lx + 1][k] - at[ix - lx][k]) * tx;
					}
				}
				int who = near[0];
				float v = f(who, x);
				for (size_t i = 1; i < near.size(); ++i) {
					const float o = f(near[i], x);
					if (o < v) {
						v = o;
						who = near[i];
					}
				}
				words[size_t(who) * (BRICK_VOXELS / 32) + size_t(row >> 1)] |= 1u << (((row & 1) * 16) + xi);
			}
		}
		for (int i : near) {
			const uint32_t *w = words.data() + size_t(i) * (BRICK_VOXELS / 32);
			if (std::any_of(w, w + BRICK_VOXELS / 32, [](uint32_t a) { return a != 0; })) {
				put(i, w);
			}
		}
	}
	(void)nb;
	std::vector<Value> dense(BRICK_VOXELS);
	for (const std::vector<Part> &ps : parts) {
		if (ps.empty()) {
			continue;
		}
		int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
		double sum[3] = {}, count = 0.0;
		for (const Part &q : ps) {
			for (int row = 0; row < BRICK_VOX * BRICK_VOX; ++row) {
				const uint32_t m = (q.words[row >> 1] >> ((row & 1) * 16)) & 0xFFFFu;
				if (!m) {
					continue;
				}
				const int32_t y = q.b[1] * 16 + (row & 15), z = q.b[2] * 16 + (row >> 4), c = std::popcount(m);
				lo[0] = std::min(lo[0], q.b[0] * 16 + std::countr_zero(m));
				hi[0] = std::max(hi[0], q.b[0] * 16 + 32 - std::countl_zero(m));
				lo[1] = std::min(lo[1], y);
				hi[1] = std::max(hi[1], y + 1);
				lo[2] = std::min(lo[2], z);
				hi[2] = std::max(hi[2], z + 1);
				count += c;
				sum[0] += c * (q.b[0] * 16 + 8.0);
				sum[1] += c * (y + 0.5);
				sum[2] += c * (z + 0.5);
			}
		}
		Fragment fr;
		int32_t dims[3], shift[3];
		for (int k = 0; k < 3; ++k) {
			fr.lo[k] = lo[k] - g.shift[k];
			fr.mid[k] = sum[k] / count - g.shift[k];
			dims[k] = hi[k] - lo[k];
			shift[k] = lo[k] & 15;
		}
		DeltaWriter w;
		double mass = 0.0;
		for (const Part &q : ps) {
			const EditDelta::Brick from = g.brick(q.b[0], q.b[1], q.b[2]);
			Value last = 0;
			double kg = 0.0;
			for (int i = 0; i < BRICK_VOXELS / 32; ++i) {
				for (uint32_t m = q.words[i]; m; m &= m - 1) {
					const uint32_t bit = uint32_t(i * 32 + std::countr_zero(m));
					Value v = 0;
					from.get(bit, v);
					dense[bit] = v;
					if (v != last) {
						last = v;
						kg = double(material_density(value_material(v)));
					}
					mass += kg;
				}
			}
			w.add(q.b[0] - (lo[0] >> 4), q.b[1] - (lo[1] >> 4), q.b[2] - (lo[2] >> 4), q.words, dense.data());
		}
		auto grid = body_grid_of(dims, shift, w, mass);
		grid->hull = p.hull;
		fr.grid = grid;
		out.push_back(std::move(fr));
	}
}

} // namespace vox
