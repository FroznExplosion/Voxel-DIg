// Engine-agnostic. NO Godot headers here.
#include "core/body_break.h"

#include "core/bodies.h"

#include <algorithm>
#include <bit>
#include <climits>
#include <cmath>
#include <cstring>
#include <numeric>
#include <unordered_map>

namespace vox {

namespace {

constexpr int WORDS = BRICK_VOXELS / 32;
constexpr int ROWS = BRICK_VOX * BRICK_VOX;  // of a brick, row y + 16 z

uint32_t hash3(int32_t x, int32_t y, int32_t z, uint32_t salt) {
	uint32_t h = uint32_t(x) * 0x9E3779B1u ^ uint32_t(y) * 0x85EBCA77u ^ uint32_t(z) * 0xC2B2AE3Du ^ salt * 0x27D4EB2Fu;
	h = (h ^ (h >> 15)) * 0x2C1B3C6Du;
	h = (h ^ (h >> 12)) * 0x297A2D39u;
	return h ^ (h >> 15);
}
float noise_at(int32_t x, int32_t y, int32_t z, uint32_t salt) {  // -1 to 1
	return float(hash3(x, y, z, salt)) * (2.f / 4294967296.f) - 1.f;
}
inline float smooth(float t) { return t * t * (3.f - 2.f * t); }

// What hangs together of a chunk within one brick.
struct Bit {
	uint32_t brick;  // of g.delta
	int32_t seed;
	uint32_t n;
	uint16_t rows[ROWS];
};

// Seeds in the piece's solid bricks, each the best of some tries: far from the others, for its distance from the hit.
void place_seeds(const BodyGrid &g, const BreakPattern &p, std::vector<float> &out) {
	const uint32_t n = g.delta->bricks();
	const float reach = std::sqrt(float(g.dims[0]) * g.dims[0] + float(g.dims[1]) * g.dims[1] + float(g.dims[2]) * g.dims[2]);
	uint32_t k = 0;
	auto next = [&]() { return hash3(int32_t(k++), 17, 5, p.salt); };
	for (int i = 0; i < p.chunks; ++i) {
		float best[3] = {}, most = -1.f;
		for (int t = 0; t < 16; ++t) {
			int32_t b[3];
			g.delta->brick_at(uint32_t((uint64_t(next()) * n) >> 32), b);
			float x[3], from = 0.f, near = reach * reach;
			for (int a = 0; a < 3; ++a) {
				x[a] = float(b[a] * 16) + float(next() >> 8) * (16.f / 16777216.f);
				const float d = x[a] - float(g.shift[a]) - p.at[a];
				from += d * d;
			}
			for (size_t s = 0; s < out.size(); s += 3) {
				near = std::min(near, (out[s] - x[0]) * (out[s] - x[0]) + (out[s + 1] - x[1]) * (out[s + 1] - x[1]) + (out[s + 2] - x[2]) * (out[s + 2] - x[2]));
			}
			const float score = std::sqrt(near) / (0.35f + std::sqrt(from) / reach);
			if (score > most) {
				most = score;
				std::copy(x, x + 3, best);
			}
		}
		out.insert(out.end(), best, best + 3);
	}
}

// The bricks' voxels by seed, in bits that hang together.
class Splitter {
public:
	Splitter(const BodyGrid &g, const BreakPattern &p, const std::vector<float> &seeds, std::vector<Bit> &bits) :
			g_(g), p_(p), bits_(bits), n_(int(seeds.size() / 3)), G_(seeds.size()), K_(size_t(n_), 0.f), mine_(size_t(n_) * ROWS) {
		// Nearest: the least of K + G . x.
		for (int i = 0; i < n_; ++i) {
			for (int k = 0; k < 3; ++k) {
				const float s = seeds[size_t(i * 3 + k)];
				G_[size_t(i * 3 + k)] = -2.f * s;
				K_[size_t(i)] += s * s;
			}
		}
	}

	void brick(uint32_t bi) {
		int32_t b[3];
		g_.delta->brick_at(bi, b);
		uint32_t set[WORDS];
		g_.delta->brick_bits(bi, set);
		const float c[3] = { b[0] * 16 + 8.f, b[1] * 16 + 8.f, b[2] * 16 + 8.f };
		int best = 0;
		float least = far(0, c);
		for (int i = 1; i < n_; ++i) {
			const float v = far(i, c);
			if (v < least) {
				least = v;
				best = i;
			}
		}
		near_.clear();
		for (int i = 0; i < n_; ++i) {
			float r = 0.f;
			for (int k = 0; k < 3; ++k) {
				r += std::fabs(G_[size_t(i * 3 + k)] - G_[size_t(best * 3 + k)]);
			}
			if (i == best || far(i, c) - r * (8.f + p_.rough) <= least) {
				near_.push_back(i);
			}
		}
		uint16_t rows[ROWS];
		for (int r = 0; r < ROWS; ++r) {
			rows[r] = uint16_t(set[r >> 1] >> ((r & 1) * 16));
		}
		if (near_.size() == 1) {
			take(bi, best, rows);
			return;
		}
		for (int i : near_) {
			std::fill_n(mine_.begin() + size_t(i) * ROWS, size_t(ROWS), uint16_t(0));
		}
		shifts(b);
		for (int r = 0; r < ROWS; ++r) {
			for (uint32_t m = rows[r]; m; m &= m - 1) {
				const int xi = std::countr_zero(m);
				const float x[3] = { b[0] * 16 + xi + 0.5f + shift_[0][r * 16 + xi], b[1] * 16 + (r & 15) + 0.5f + shift_[1][r * 16 + xi], b[2] * 16 + (r >> 4) + 0.5f + shift_[2][r * 16 + xi] };
				int who = near_[0];
				float v = far(who, x);
				for (size_t i = 1; i < near_.size(); ++i) {
					const float o = far(near_[i], x);
					if (o < v) {
						v = o;
						who = near_[i];
					}
				}
				mine_[size_t(who) * ROWS + size_t(r)] |= uint16_t(1u << xi);
			}
		}
		for (int i : near_) {
			take(bi, i, mine_.data() + size_t(i) * ROWS);
		}
	}

private:
	const BodyGrid &g_;
	const BreakPattern &p_;
	std::vector<Bit> &bits_;
	const int n_;
	std::vector<float> G_, K_;
	std::vector<int> near_;
	std::vector<uint16_t> mine_;
	float shift_[3][BRICK_VOXELS];

	float far(int i, const float x[3]) const {
		return K_[size_t(i)] + G_[size_t(i * 3)] * x[0] + G_[size_t(i * 3 + 1)] * x[1] + G_[size_t(i * 3 + 2)] * x[2];
	}

	// The noise over a brick: between its points along x, then y and z, a row at a time.
	void shifts(const int32_t b[3]) {
		const float inv = 1.f / p_.grain;
		int32_t at[3][16];
		float t[3][16];
		for (int k = 0; k < 3; ++k) {
			for (int i = 0; i < 16; ++i) {
				const float f = (float(b[k] * 16 + i) + 0.5f) * inv;
				at[k][i] = int32_t(std::floor(f));
				t[k][i] = smooth(f - float(at[k][i]));
			}
		}
		const int32_t x0 = at[0][0], y0 = at[1][0], z0 = at[2][0];
		const int nx = at[0][15] - x0 + 2, ny = at[1][15] - y0 + 2, nz = at[2][15] - z0 + 2;
		along_.resize(size_t(ny * nz) * 16);
		for (int k = 0; k < 3; ++k) {
			const uint32_t salt = p_.salt * 3u + uint32_t(k);
			line_.resize(size_t(nx));
			for (int z = 0; z < nz; ++z) {
				for (int y = 0; y < ny; ++y) {
					for (int x = 0; x < nx; ++x) {
						line_[size_t(x)] = noise_at(x0 + x, y0 + y, z0 + z, salt) * p_.rough;
					}
					float *o = along_.data() + size_t(z * ny + y) * 16;
					for (int i = 0; i < 16; ++i) {
						const float a = line_[size_t(at[0][i] - x0)];
						o[i] = a + (line_[size_t(at[0][i] - x0 + 1)] - a) * t[0][i];
					}
				}
			}
			for (int z = 0; z < 16; ++z) {
				for (int y = 0; y < 16; ++y) {
					const float *a = along_.data() + size_t((at[2][z] - z0) * ny + at[1][y] - y0) * 16, *c = a + size_t(ny) * 16;
					const float ty = t[1][y], tz = t[2][z];
					float *o = shift_[k] + (z * 16 + y) * 16;
					for (int i = 0; i < 16; ++i) {
						const float u = a[i] + (a[i + 16] - a[i]) * ty, v = c[i] + (c[i + 16] - c[i]) * ty;
						o[i] = u + (v - u) * tz;
					}
				}
			}
		}
	}
	std::vector<float> along_, line_;

	void take(uint32_t bi, int seed, const uint16_t *rows) {
		uint16_t left[ROWS];
		std::memcpy(left, rows, sizeof(left));
		bool full = true;
		for (int r = 0; r < ROWS && full; ++r) {
			full = left[r] == 0xFFFFu;
		}
		for (int first = 0; first < ROWS;) {
			if (!left[first]) {
				first++;
				continue;
			}
			bits_.emplace_back();
			Bit &o = bits_.back();
			o.brick = bi;
			o.seed = seed;
			if (full) {
				std::memcpy(o.rows, left, sizeof(left));
				o.n = BRICK_VOXELS;
				return;
			}
			std::fill(o.rows, o.rows + ROWS, uint16_t(0));
			o.rows[first] = uint16_t(left[first] & (~left[first] + 1u));
			for (bool more = true; more;) {
				more = false;
				for (int pass = 0; pass < 2; ++pass) {
					for (int q = first; q < ROWS; ++q) {
						const int r = pass ? ROWS - 1 - (q - first) : q;
						if (!left[r]) {
							continue;
						}
						uint32_t m = o.rows[r];
						m |= (r & 15) ? o.rows[r - 1] : 0u;
						m |= (r & 15) != 15 ? o.rows[r + 1] : 0u;
						m |= r >= 16 ? o.rows[r - 16] : 0u;
						m |= r < ROWS - 16 ? o.rows[r + 16] : 0u;
						m &= left[r];
						if (!m) {
							continue;
						}
						for (uint32_t was = 0; was != m;) {
							was = m;
							m |= ((m << 1) | (m >> 1)) & left[r];
						}
						if (m != o.rows[r]) {
							o.rows[r] = uint16_t(m);
							more = true;
						}
					}
				}
			}
			o.n = 0;
			for (int r = first; r < ROWS; ++r) {
				o.n += uint32_t(std::popcount(o.rows[r]));
				left[r] = uint16_t(left[r] & ~o.rows[r]);
			}
		}
	}
};

// Voxels of `a` with one of `b` beside them on their + side along `k`; `next`: b is in the next brick that way.
uint32_t touching(const Bit &a, const Bit &b, int k, bool next) {
	uint32_t n = 0;
	const int step = k == 1 ? 1 : 16;
	for (int r = 0; r < ROWS; ++r) {
		if (k == 0) {
			n += uint32_t(std::popcount(next ? uint32_t((a.rows[r] >> 15) & b.rows[r] & 1u) : uint32_t((a.rows[r] << 1) & b.rows[r])));
			continue;
		}
		const bool last = (k == 1 ? r & 15 : r >> 4) == 15;
		if (last == next) {
			n += uint32_t(std::popcount(uint32_t(a.rows[r] & b.rows[next ? r - 15 * step : r + step])));
		}
	}
	return n;
}

int32_t root(std::vector<int32_t> &up, int32_t i) {
	while (up[size_t(i)] != i) {
		up[size_t(i)] = up[size_t(up[size_t(i)])];
		i = up[size_t(i)];
	}
	return i;
}

} // namespace

void break_grid(const BodyGrid &g, const BreakPattern &p, std::vector<Fragment> &out) {
	const uint32_t bricks = g.delta ? g.delta->bricks() : 0;
	if (bricks == 0) {
		return;
	}
	std::vector<float> seeds;
	place_seeds(g, p, seeds);
	std::vector<Bit> bits;
	bits.reserve(size_t(bricks) * 3 / 2);
	std::vector<uint32_t> first(size_t(bricks) + 1);  // a brick's bits: [first[i], first[i + 1])
	{
		Splitter s(g, p, seeds, bits);
		for (uint32_t i = 0; i < bricks; ++i) {
			first[i] = uint32_t(bits.size());
			s.brick(i);
		}
		first[bricks] = uint32_t(bits.size());
	}

	// Bits of one seed that touch are one part; how much parts of two seeds touch.
	std::vector<int32_t> up(bits.size());
	std::iota(up.begin(), up.end(), 0);
	struct Edge {
		int32_t a, b;
		uint32_t n;
	};
	std::vector<Edge> edges;
	auto meet = [&](uint32_t i, uint32_t j, uint32_t n) {
		if (n == 0) {
			return;
		}
		if (bits[i].seed == bits[j].seed) {
			up[size_t(root(up, int32_t(i)))] = root(up, int32_t(j));
		} else {
			edges.push_back({ int32_t(i), int32_t(j), n });
		}
	};
	auto index = [&](int32_t x, int32_t y, int32_t z) {
		return size_t(x) + size_t(g.bricks(0)) * (size_t(y) + size_t(g.bricks(1)) * size_t(z));
	};
	for (uint32_t bi = 0; bi < bricks; ++bi) {
		int32_t b[3];
		g.delta->brick_at(bi, b);
		for (uint32_t i = first[bi]; i < first[bi + 1]; ++i) {
			for (uint32_t j = first[bi]; j < first[bi + 1]; ++j) {
				if (i != j && bits[i].seed != bits[j].seed) {
					meet(i, j, touching(bits[i], bits[j], 0, false) + touching(bits[i], bits[j], 1, false) + touching(bits[i], bits[j], 2, false));
				}
			}
		}
		for (int k = 0; k < 3; ++k) {
			int32_t o[3] = { b[0], b[1], b[2] };
			o[k]++;
			const uint32_t at = o[k] < g.bricks(k) ? g.dir[index(o[0], o[1], o[2])] : 0u;
			if (!at) {
				continue;
			}
			const uint32_t oi = (at - 8 - 2 * bricks) / 4;
			for (uint32_t i = first[bi]; i < first[bi + 1]; ++i) {
				for (uint32_t j = first[oi]; j < first[oi + 1]; ++j) {
					meet(i, j, touching(bits[i], bits[j], k, true));
				}
			}
		}
	}
	// Parts too small, smallest first, and past `most`: each to the one it touches most.
	std::unordered_map<int32_t, uint32_t> size;
	for (size_t i = 0; i < bits.size(); ++i) {
		size[root(up, int32_t(i))] += bits[i].n;
	}
	std::unordered_map<int32_t, std::unordered_map<int32_t, uint32_t>> beside;
	for (const Edge &e : edges) {
		const int32_t a = root(up, e.a), b = root(up, e.b);
		beside[a][b] += e.n;
		beside[b][a] += e.n;
	}
	std::vector<int32_t> alone;  // small, and touching nothing: the piece did not hang together
	while (size.size() > 1) {
		int32_t small = -1;
		for (const auto &s : size) {
			if (std::find(alone.begin(), alone.end(), s.first) == alone.end() &&
					(small < 0 || s.second < size[small] || (s.second == size[small] && s.first < small))) {
				small = s.first;
			}
		}
		if (small < 0 || (size[small] >= p.least && int(size.size()) <= p.most)) {
			break;
		}
		int32_t to = -1;
		uint32_t most = 0;
		for (const auto &s : beside[small]) {
			if (s.second > most || (s.second == most && s.first < to)) {
				most = s.second;
				to = s.first;
			}
		}
		if (to < 0) {
			alone.push_back(small);
			continue;
		}
		up[size_t(small)] = to;
		size[to] += size[small];
		size.erase(small);
		for (const auto &s : beside[small]) {
			beside[s.first].erase(small);
			if (s.first != to) {
				beside[to][s.first] += s.second;
				beside[s.first][to] += s.second;
			}
		}
		beside.erase(small);
	}
	// Small ones that touch nothing go with the biggest, so none is lost.
	int32_t main = -1;
	for (const auto &s : size) {
		if (main < 0 || s.second > size[main] || (s.second == size[main] && s.first < main)) {
			main = s.first;
		}
	}
	for (int32_t a : alone) {
		if (a != main && size.count(a) && size[a] < p.least) {
			up[size_t(a)] = main;
		}
	}

	std::vector<std::vector<uint32_t>> parts;
	std::unordered_map<int32_t, size_t> of;
	for (size_t i = 0; i < bits.size(); ++i) {
		const auto it = of.try_emplace(root(up, int32_t(i)), parts.size());
		if (it.second) {
			parts.emplace_back();
		}
		parts[it.first->second].push_back(uint32_t(i));
	}
	for (const std::vector<uint32_t> &part : parts) {
		// Its bits, those of one brick together (they are in the bricks' order).
		int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
		auto rows_of = [&](size_t &i, uint16_t rows[ROWS]) {
			const uint32_t bi = bits[part[i]].brick;
			std::memcpy(rows, bits[part[i]].rows, sizeof(uint16_t) * ROWS);
			uint32_t n = bits[part[i]].n;
			for (++i; i < part.size() && bits[part[i]].brick == bi; ++i) {
				n += bits[part[i]].n;
				for (int r = 0; r < ROWS; ++r) {
					rows[r] |= bits[part[i]].rows[r];
				}
			}
			return n;
		};
		uint16_t rows[ROWS];
		for (size_t i = 0; i < part.size();) {
			int32_t b[3];
			g.delta->brick_at(bits[part[i]].brick, b);
			rows_of(i, rows);
			uint32_t any = 0;
			for (int r = 0; r < ROWS; ++r) {
				if (rows[r]) {
					any |= rows[r];
					lo[1] = std::min(lo[1], b[1] * 16 + (r & 15));
					hi[1] = std::max(hi[1], b[1] * 16 + (r & 15) + 1);
					lo[2] = std::min(lo[2], b[2] * 16 + (r >> 4));
					hi[2] = std::max(hi[2], b[2] * 16 + (r >> 4) + 1);
				}
			}
			lo[0] = std::min(lo[0], b[0] * 16 + std::countr_zero(any));
			hi[0] = std::max(hi[0], b[0] * 16 + 32 - std::countl_zero(any));
		}
		DeltaWriter w;
		double mass = 0.0, sum[3] = {};
		std::vector<Value> dense(BRICK_VOXELS);
		uint32_t words[WORDS], whole[WORDS];
		for (size_t i = 0; i < part.size();) {
			const uint32_t bi = bits[part[i]].brick;
			int32_t b[3];
			g.delta->brick_at(bi, b);
			const uint32_t n = rows_of(i, rows);
			for (int k = 0; k < WORDS; ++k) {
				words[k] = uint32_t(rows[k * 2]) | (uint32_t(rows[k * 2 + 1]) << 16);
			}
			const EditDelta::Brick from = g.brick(b[0], b[1], b[2]);
			const int32_t to[3] = { b[0] - (lo[0] >> 4), b[1] - (lo[1] >> 4), b[2] - (lo[2] >> 4) };
			const double o[3] = { b[0] * 16.0, b[1] * 16.0, b[2] * 16.0 };
			g.delta->brick_bits(bi, whole);
			if (from.rec[0] == 0 && n == uint32_t(BRICK_VOXELS)) {
				const double m = double(material_density(value_material(from.rec[1]))) * n;
				mass += m;
				for (int k = 0; k < 3; ++k) {
					sum[k] += m * (o[k] + 8.0);
				}
				w.copy(to[0], to[1], to[2], from, words, n);
				continue;
			}
			Value last = 0;
			double kg = 0.0, bm = 0.0, bs[3] = {};
			for (int k = 0; k < WORDS; ++k) {
				for (uint32_t m = words[k]; m; m &= m - 1) {
					const int bit = k * 32 + std::countr_zero(m);
					Value v = 0;
					from.get(uint32_t(bit), v);
					dense[size_t(bit)] = v;
					if (v != last) {
						last = v;
						kg = double(material_density(value_material(v)));
					}
					bm += kg;
					bs[0] += kg * (bit & 15);
					bs[1] += kg * ((bit >> 4) & 15);
					bs[2] += kg * (bit >> 8);
				}
			}
			mass += bm;
			for (int k = 0; k < 3; ++k) {
				sum[k] += bs[k] + bm * (o[k] + 0.5);
			}
			if (std::memcmp(words, whole, sizeof(words)) == 0) {
				w.copy(to[0], to[1], to[2], from, words, n);
			} else {
				w.add(to[0], to[1], to[2], words, dense.data());
			}
		}
		Fragment fr;
		int32_t dims[3], shift[3];
		for (int k = 0; k < 3; ++k) {
			fr.lo[k] = lo[k] - g.shift[k];
			fr.mid[k] = sum[k] / mass - g.shift[k];
			dims[k] = hi[k] - lo[k];
			shift[k] = lo[k] & 15;
		}
		const std::shared_ptr<BodyGrid> grid = body_grid_of(dims, shift, w, mass);
		for (int k = 0; k < 3; ++k) {
			grid->mid[k] = float(fr.mid[k] - fr.lo[k]);
		}
		grid->breaks = uint8_t(std::min(255, g.breaks + 1));
		fr.grid = grid;
		out.push_back(std::move(fr));
	}
}

} // namespace vox
