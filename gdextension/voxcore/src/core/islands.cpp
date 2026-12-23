// Engine-agnostic. NO Godot headers here.
#include "core/islands.h"

#include "core/rings.h"

#include <algorithm>
#include <bit>
#include <chrono>

namespace vox {

bool Island::test(int32_t x, int32_t y, int32_t z) const {
	if (x < lo[0] || y < lo[1] || z < lo[2] || x >= hi[0] || y >= hi[1] || z >= hi[2]) {
		return false;
	}
	const uint32_t dx = uint32_t(x - lo[0]);
	const size_t row = size_t(z - lo[2]) * size_t(hi[1] - lo[1]) + size_t(y - lo[1]);
	return ((bits[row * words_per_row + (dx >> 6)] >> (dx & 63)) & 1u) != 0;
}

void Island::set(int32_t x, int32_t y, int32_t z) {
	const uint32_t dx = uint32_t(x - lo[0]);
	const size_t row = size_t(z - lo[2]) * size_t(hi[1] - lo[1]) + size_t(y - lo[1]);
	bits[row * words_per_row + (dx >> 6)] |= uint64_t(1) << (dx & 63);
}

namespace {

// The runs of `r` that hold a bit of `s` (s within r): Kogge-Stone occluded fills both ways.
inline uint64_t spread_runs(uint64_t s, uint64_t r) {
	uint64_t g = s, p = r;
	g |= p & (g << 1);
	p &= p << 1;
	g |= p & (g << 2);
	p &= p << 2;
	g |= p & (g << 4);
	p &= p << 4;
	g |= p & (g << 8);
	p &= p << 8;
	g |= p & (g << 16);
	p &= p << 16;
	g |= p & (g << 32);
	uint64_t h = s;
	p = r;
	h |= p & (h >> 1);
	p &= p >> 1;
	h |= p & (h >> 2);
	p &= p >> 2;
	h |= p & (h >> 4);
	p &= p >> 4;
	h |= p & (h >> 8);
	p &= p >> 8;
	h |= p & (h >> 16);
	p &= p >> 16;
	h |= p & (h >> 32);
	return g | h;
}

struct SectorState {
	int32_t s[3];
	bool ok = false;
	SectorOccupancy occ;
	uint64_t vis[OCC_ROWS];   // visited by any fill of this detection
	uint64_t done[OCC_ROWS];  // visited by an earlier, finished fill
};

struct Item {
	SectorState *sec;
	uint16_t row;
	uint64_t seeds;
};

struct LogEntry {
	SectorState *sec;
	uint16_t row;
	uint64_t bits;
};

uint64_t skey(int32_t x, int32_t y, int32_t z) {
	return (uint64_t(uint32_t(x) & 0x1FFFFF) << 42) | (uint64_t(uint32_t(y) & 0x1FFFFF) << 21) | uint64_t(uint32_t(z) & 0x1FFFFF);
}

class Filler {
public:
	Filler(const OccupancyFetch &fetch, const IslandLimits &lim, IslandResult &res) : fetch_(fetch), lim_(lim), res_(res) {}

	SectorState *sector(int32_t x, int32_t y, int32_t z) {
		const uint64_t k = skey(x, y, z);
		auto it = map_.find(k);
		if (it != map_.end()) {
			return it->second->ok ? it->second.get() : nullptr;
		}
		auto st = std::make_unique<SectorState>();
		st->s[0] = x;
		st->s[1] = y;
		st->s[2] = z;
		IVec3s sv;
		sv[0] = x;
		sv[1] = y;
		sv[2] = z;
		const auto t0 = std::chrono::steady_clock::now();
		st->ok = fetch_(sv, st->occ);
		res_.fetch_ms += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		if (st->ok) {
			std::fill(std::begin(st->vis), std::end(st->vis), 0);
			std::fill(std::begin(st->done), std::end(st->done), 0);
			res_.sectors_read++;
		}
		SectorState *p = st->ok ? st.get() : nullptr;
		map_.emplace(k, std::move(st));
		return p;
	}

	// Fill the component holding `seed` (bits of row `row` of `sec`). True if it is an island.
	bool fill(SectorState *sec, int row, uint64_t seed, size_t &log_begin) {
		log_begin = log_.size();
		queue_.clear();
		size_t head = 0;
		queue_.push_back({ sec, uint16_t(row), seed });
		uint64_t count = 0;
		int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
		bool anchored = false;
		while (head < queue_.size()) {
			const Item it = queue_[head++];
			SectorState *const st = it.sec;
			const uint64_t r = st->occ.rows[it.row] & ~st->vis[it.row];
			uint64_t s = it.seeds & r;
			if (!s) {
				continue;
			}
			s = spread_runs(s, r);
			st->vis[it.row] |= s;
			log_.push_back({ st, it.row, s });
			// Touching a voxel of an earlier fill: that fill was anchored (an island is closed, nothing
			// solid touches it from outside), so this component is too.
			if (((s << 1) | (s >> 1)) & st->occ.rows[it.row] & st->done[it.row]) {
				anchored = true;
				break;
			}
			count += uint64_t(std::popcount(s));
			const int y = it.row & 63, z = it.row >> 6;
			const int32_t ax0 = st->s[0] * 64 + std::countr_zero(s), ax1 = st->s[0] * 64 + 63 - std::countl_zero(s);
			const int32_t ay = st->s[1] * 64 + y, az = st->s[2] * 64 + z;
			lo[0] = std::min(lo[0], ax0);
			hi[0] = std::max(hi[0], ax1);
			lo[1] = std::min(lo[1], ay);
			hi[1] = std::max(hi[1], ay);
			lo[2] = std::min(lo[2], az);
			hi[2] = std::max(hi[2], az);
			if (count > lim_.max_voxels || hi[0] - lo[0] >= lim_.max_extent || hi[1] - lo[1] >= lim_.max_extent || hi[2] - lo[2] >= lim_.max_extent) {
				anchored = true;
				break;
			}
			// x neighbours across the sector's edges.
			if (s >> 63) {
				SectorState *n = sector(st->s[0] + 1, st->s[1], st->s[2]);
				if (!n) {
					anchored = true;
					break;
				}
				if (n->occ.rows[it.row] & n->done[it.row] & 1u) {
					anchored = true;
					break;
				}
				queue_.push_back({ n, it.row, 1u });
			}
			if (s & 1u) {
				SectorState *n = sector(st->s[0] - 1, st->s[1], st->s[2]);
				if (!n) {
					anchored = true;
					break;
				}
				if ((n->occ.rows[it.row] & n->done[it.row]) >> 63) {
					anchored = true;
					break;
				}
				queue_.push_back({ n, it.row, uint64_t(1) << 63 });
			}
			// The four rows beside it (y +- 1, z +- 1), maybe in the next sector.
			for (int d = 0; d < 4; ++d) {
				int ny = y, nz = z;
				int32_t ds[3] = { 0, 0, 0 };
				if (d == 0) {
					ny = y + 1;
				} else if (d == 1) {
					ny = y - 1;
				} else if (d == 2) {
					nz = z + 1;
				} else {
					nz = z - 1;
				}
				if (ny > 63) {
					ny = 0;
					ds[1] = 1;
				} else if (ny < 0) {
					ny = 63;
					ds[1] = -1;
				}
				if (nz > 63) {
					nz = 0;
					ds[2] = 1;
				} else if (nz < 0) {
					nz = 63;
					ds[2] = -1;
				}
				SectorState *n = st;
				if (ds[1] || ds[2]) {
					n = sector(st->s[0], st->s[1] + ds[1], st->s[2] + ds[2]);
					if (!n) {
						anchored = true;
						break;
					}
				}
				const uint16_t nr = uint16_t(occ_row(ny, nz));
				if (n->occ.rows[nr] & n->done[nr] & s) {
					anchored = true;
					break;
				}
				if (n->occ.rows[nr] & ~n->vis[nr] & s) {
					queue_.push_back({ n, nr, s });
				}
			}
			if (anchored) {
				break;
			}
		}
		res_.voxels_visited += count;
		for (size_t i = log_begin; i < log_.size(); ++i) {
			log_[i].sec->done[log_[i].row] |= log_[i].bits;
		}
		if (anchored) {
			return false;
		}
		box_[0] = lo[0];
		box_[1] = lo[1];
		box_[2] = lo[2];
		box_[3] = hi[0] + 1;
		box_[4] = hi[1] + 1;
		box_[5] = hi[2] + 1;
		count_ = uint32_t(count);
		return true;
	}

	Island make_island(size_t log_begin) const {
		Island is;
		for (int a = 0; a < 3; ++a) {
			is.lo[a] = box_[a];
			is.hi[a] = box_[3 + a];
		}
		is.voxels = count_;
		if (!lim_.shapes) {
			return is;
		}
		is.words_per_row = uint32_t((is.hi[0] - is.lo[0] + 63) / 64);
		is.bits.assign(size_t(is.hi[1] - is.lo[1]) * size_t(is.hi[2] - is.lo[2]) * is.words_per_row, 0);
		for (size_t i = log_begin; i < log_.size(); ++i) {
			const LogEntry &e = log_[i];
			const int32_t y = e.sec->s[1] * 64 + (e.row & 63), z = e.sec->s[2] * 64 + (e.row >> 6);
			uint64_t m = e.bits;
			while (m) {
				const int b = std::countr_zero(m);
				m &= m - 1;
				is.set(e.sec->s[0] * 64 + b, y, z);
			}
		}
		return is;
	}

private:
	const OccupancyFetch &fetch_;
	const IslandLimits &lim_;
	IslandResult &res_;
	std::unordered_map<uint64_t, std::unique_ptr<SectorState>> map_;
	std::vector<Item> queue_;
	std::vector<LogEntry> log_;
	int32_t box_[6] = {};
	uint32_t count_ = 0;
};

} // namespace

IslandResult find_islands(const OccupancyFetch &fetch, const int32_t lo[3], const int32_t hi[3], const IslandLimits &limits) {
	const auto t0 = std::chrono::steady_clock::now();
	IslandResult res;
	Filler f(fetch, limits, res);
	bool full = false;
	for (int32_t z = lo[2]; z < hi[2] && !full; ++z) {
		for (int32_t y = lo[1]; y < hi[1] && !full; ++y) {
			for (int32_t sx = lo[0] >> 6; sx <= (hi[0] - 1) >> 6 && !full; ++sx) {
				SectorState *st = f.sector(sx, y >> 6, z >> 6);
				if (!st) {
					continue;
				}
				const int b0 = std::max(lo[0] - sx * 64, 0), b1 = std::min(hi[0] - sx * 64, 64);  // [b0, b1)
				const uint64_t range = (b1 >= 64 ? ~uint64_t(0) : ((uint64_t(1) << b1) - 1)) & ~((uint64_t(1) << b0) - 1);
				const int row = occ_row(y & 63, z & 63);
				for (;;) {
					const uint64_t seeds = st->occ.rows[row] & ~st->vis[row] & range;
					if (!seeds) {
						break;
					}
					size_t log_begin = 0;
					res.components++;
					if (f.fill(st, row, seeds & (~seeds + 1), log_begin)) {
						res.islands.push_back(f.make_island(log_begin));
						if (res.islands.size() >= limits.max_islands) {
							full = true;
							res.cut_short = true;
							break;
						}
					} else {
						// Stopped early: what it did not reach stays unvisited. A later seed of the same
						// component fills again but stops as soon as it touches this fill's voxels.
						res.anchored++;
					}
				}
			}
		}
	}
	res.ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return res;
}

} // namespace vox

namespace vox {

bool island_scene_solid(int scene, int32_t x, int32_t y, int32_t z) {
	if (y < 32) {
		return true;  // ground
	}
	const bool pillar = x >= 10 && x < 20 && z >= 10 && z < 20 && y < 150 && !(y >= 40 && y < 44);
	switch (scene) {
		case 0: return pillar;
		case 1: {
			const bool pillar2 = x >= 60 && x < 70 && z >= 10 && z < 20 && y < 150;
			const bool beam = x >= 10 && x < 70 && z >= 10 && z < 20 && y >= 140 && y < 150;
			return pillar || pillar2 || beam;
		}
		case 2: return x >= 50 && x < 80 && y >= 100 && y < 110 && z >= -5 && z < 5;
		case 3: return x >= -300 && x < 300 && y >= 100 && y < 150 && z >= -300 && z < 300;  // 18 M voxels
		case 5: return x >= -520 && x < 520 && y >= 100 && y < 104 && z >= -2 && z < 2;
		default: return false;
	}
}

IslandResult island_scene_test(int scene, const int32_t lo[3], const int32_t hi[3]) {
	// Sectors x, z in [-2, 2) ([-9, 9) in the two past the limits), y in [-1, 3) exist; farther ones are not available (anchors).
	const int32_t side = scene == 3 || scene == 5 ? 9 : 2;
	const OccupancyFetch fetch = [scene, side](const IVec3s &s, SectorOccupancy &out) {
		if (s[0] < -side || s[0] >= side || s[2] < -side || s[2] >= side || s[1] < -1 || s[1] >= 3) {
			return false;
		}
		for (int z = 0; z < 64; ++z) {
			for (int y = 0; y < 64; ++y) {
				uint64_t m = 0;
				for (int x = 0; x < 64; ++x) {
					if (island_scene_solid(scene, s[0] * 64 + x, s[1] * 64 + y, s[2] * 64 + z)) {
						m |= uint64_t(1) << x;
					}
				}
				out.rows[occ_row(y, z)] = m;
			}
		}
		return true;
	};
	return find_islands(fetch, lo, hi);
}

} // namespace vox
