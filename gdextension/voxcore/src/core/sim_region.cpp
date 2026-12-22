#include "core/sim_region.h"

#include "core/far_terrain.h"

#include <algorithm>
#include <chrono>
#include <cmath>

namespace vox {

namespace {
int32_t floor_div(int64_t a, int64_t b) {
	return int32_t(a >= 0 ? a / b : -((-a + b - 1) / b));
}
int32_t wrap(int32_t v, int32_t n) {
	return ((v % n) + n) % n;
}
} // namespace

SimRegion::SimRegion(const TerrainGen &gen, int sectors_xz, int sectors_y, int threads) :
		gen_(gen) {
	dims_[0] = dims_[2] = std::max(4, sectors_xz);
	dims_[1] = std::max(4, sectors_y);
	slots_.resize(size_t(dims_[0]) * size_t(dims_[1]) * size_t(dims_[2]));
	pool_ = std::make_unique<JobPool>(std::max(1, threads), true);
}

SimRegion::~SimRegion() {
	pool_.reset();  // workers write into results_
}

uint32_t SimRegion::slot_of(const IVec3s &s) const {
	return uint32_t(wrap(s[0], dims_[0]) + dims_[0] * (wrap(s[1], dims_[1]) + dims_[1] * wrap(s[2], dims_[2])));
}

bool SimRegion::in_window(const IVec3s &s) const {
	for (int a = 0; a < 3; ++a) {
		if (s[a] < lo_[a] || s[a] >= lo_[a] + dims_[a]) {
			return false;
		}
	}
	return started_;
}

void SimRegion::compress(const SectorOccupancy &occ, Bits &out) {
	uint64_t &empty = out.empty, &full = out.full;
	std::vector<uint64_t> &words = out.words;
	empty = full = 0;
	words.clear();
	uint64_t w[64];
	for (int bi = 0; bi < 64; ++bi) {
		const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
		bool all0 = true, all1 = true;
		for (int k = 0; k < 64; ++k) {
			w[k] = 0;
		}
		for (int z = 0; z < 16; ++z) {
			for (int y = 0; y < 16; ++y) {
				const uint64_t row = (occ.rows[occ_row(ly * 16 + y, lz * 16 + z)] >> (lx * 16)) & 0xFFFFu;
				all0 = all0 && row == 0;
				all1 = all1 && row == 0xFFFFu;
				const int idx = z * 16 + y;
				w[idx >> 2] |= row << ((idx & 3) * 16);
			}
		}
		if (all0) {
			empty |= uint64_t(1) << bi;
		} else if (all1) {
			full |= uint64_t(1) << bi;
		} else {
			words.insert(words.end(), w, w + 64);
		}
	}
	words.shrink_to_fit();
}

void SimRegion::schedule(const IVec3s &cam) {
	if (pending_.empty()) {
		return;
	}
	std::vector<std::pair<int64_t, uint64_t>> order;
	order.reserve(pending_.size());
	for (const auto &c : pending_) {
		const int32_t x = int32_t(uint32_t(c.first >> 32)), z = int32_t(uint32_t(c.first));
		const int64_t dx = x - cam[0], dz = z - cam[2];
		// Those an op touched before any other: something is waiting there (water, a piece coming down).
		order.push_back({ !edited_.empty() && edited_.count(c.first) ? -1 : dx * dx + dz * dz, c.first });
	}
	if (order.size() > COLUMNS_PER_FRAME) {
		std::nth_element(order.begin(), order.begin() + COLUMNS_PER_FRAME, order.end());
		order.resize(COLUMNS_PER_FRAME);
	}
	std::sort(order.begin(), order.end());
	const std::shared_ptr<const EditList> ops = ops_;
	for (const auto &o : order) {
		std::vector<IVec3s> secs = std::move(pending_[o.second]);
		pending_.erase(o.second);
		edited_.erase(o.second);
		const int32_t sx = int32_t(uint32_t(o.second >> 32)), sz = int32_t(uint32_t(o.second));
		// Still in the window, and the stamp of now (an op since it was queued is in this log).
		std::vector<std::pair<IVec3s, uint32_t>> list;
		std::sort(secs.begin(), secs.end(), [](const IVec3s &p, const IVec3s &q) { return p[1] < q[1]; });
		for (size_t k = 0; k < secs.size(); ++k) {
			if (k > 0 && secs[k] == secs[k - 1]) {
				continue;
			}
			const Slot &sl = slots_[slot_of(secs[k])];
			if (sl.state == 1 && sl.sector == secs[k]) {
				list.push_back({ secs[k], sl.stamp });
			}
		}
		if (list.empty()) {
			continue;
		}
		// And before the columns the workers have been sent already: after a jump that is the whole region.
		pool_->push(o.first < 0 ? 0 : 1, [this, sx, sz, list, ops]() {
			const auto t0 = std::chrono::steady_clock::now();
			TerrainGen::BrickColumn bc[16];
			for (int lz = 0; lz < 4; ++lz) {
				for (int lx = 0; lx < 4; ++lx) {
					gen_.brick_column(0, sx * 4 + lx, sz * 4 + lz, bc[lz * 4 + lx]);
				}
			}
			auto occ = std::make_unique<SectorOccupancy>();
			std::vector<Result> out;
			for (const auto &e : list) {
				generate_sector_occupancy(gen_, ops.get(), e.first, bc, *occ);
				Result r;
				r.slot = slot_of(e.first);
				r.stamp = e.second;
				r.sector = e.first;
				auto b = std::make_shared<Bits>();
				compress(*occ, *b);
				r.bits = std::move(b);
				out.push_back(std::move(r));
			}
			const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
			std::lock_guard<std::mutex> lock(mutex_);
			build_ms_last_ = ms;
			for (Result &r : out) {
				results_.push_back(std::move(r));
			}
		});
	}
}

void SimRegion::update(const double cam[3], const std::shared_ptr<const EditList> &ops, double budget_ms, std::vector<IVec3s> &changed) {
	const auto t0 = std::chrono::steady_clock::now();
	IVec3s cs;
	for (int a = 0; a < 3; ++a) {
		cs[a] = floor_div(int64_t(std::floor(cam[a])), SECTOR_VOX);
	}
	ops_ = ops;
	std::vector<IVec3s> todo;
	// Follow the camera (a sector of slack each way before moving).
	bool move = !started_;
	IVec3s want;
	for (int a = 0; a < 3; ++a) {
		want[a] = cs[a] - dims_[a] / 2;
		move = move || std::abs(want[a] - lo_[a]) >= 2;
	}
	std::unique_lock<std::mutex> dl(data_mutex_);  // slots change below (workers read them)
	if (move) {
		const IVec3s old = lo_;
		const bool had = started_;
		lo_ = want;
		started_ = true;
		// Each sector that comes in takes the slot of the one it replaces. Its old bits stay allocated
		// until the new ones arrive (freeing thousands at once on a jump took ~20 ms).
		const int32_t wy0 = wrap(lo_[1], dims_[1]);
		for (int32_t z = lo_[2]; z < lo_[2] + dims_[2]; ++z) {
			const uint32_t zoff = uint32_t(wrap(z, dims_[2])) * uint32_t(dims_[0] * dims_[1]);
			for (int32_t x = lo_[0]; x < lo_[0] + dims_[0]; ++x) {
				const bool col_kept = had && x >= old[0] && x < old[0] + dims_[0] && z >= old[2] && z < old[2] + dims_[2];
				if (col_kept && lo_[1] == old[1]) {
					continue;  // the whole column is kept
				}
				const uint32_t base = zoff + uint32_t(wrap(x, dims_[0]));
				std::vector<IVec3s> *col = nullptr;
				int32_t wy = wy0;
				for (int32_t y = lo_[1]; y < lo_[1] + dims_[1]; ++y, wy = wy + 1 == dims_[1] ? 0 : wy + 1) {
					if (col_kept && y >= old[1] && y < old[1] + dims_[1]) {
						continue;  // kept
					}
					IVec3s s;
					s[0] = x;
					s[1] = y;
					s[2] = z;
					Slot &sl = slots_[base + uint32_t(wy) * uint32_t(dims_[0])];
					sl.sector = s;
					sl.stamp++;
					sl.state = 1;
					sl.edited = false;
					if (col == nullptr) {
						col = &pending_[(uint64_t(uint32_t(x)) << 32) | uint32_t(z)];
						col->reserve(size_t(dims_[1]));
					}
					col->push_back(s);
				}
			}
		}
	}
	// New ops: the sectors they touch are worked out again from this log.
	const size_t n = ops ? ops->size() : 0;
	if (n < ops_seen_) {
		ops_seen_ = 0;
	}
	for (size_t i = ops_seen_; i < n; ++i) {
		int32_t lo[3], hi[3];
		(*ops)[i].bounds(lo, hi);
		if (hi[0] <= lo[0] || hi[1] <= lo[1] || hi[2] <= lo[2]) {
			continue;  // an empty op (compaction)
		}
		IVec3s a, b;
		for (int k = 0; k < 3; ++k) {
			a[k] = std::max(floor_div(lo[k], SECTOR_VOX), lo_[k]);
			b[k] = std::min(floor_div(hi[k] - 1, SECTOR_VOX) + 1, lo_[k] + dims_[k]);
		}
		for (int32_t z = a[2]; z < b[2]; ++z) {
			for (int32_t y = a[1]; y < b[1]; ++y) {
				for (int32_t x = a[0]; x < b[0]; ++x) {
					IVec3s s;
					s[0] = x;
					s[1] = y;
					s[2] = z;
					Slot &sl = slots_[slot_of(s)];
					if (sl.state == 0 || !(sl.sector == s)) {
						continue;
					}
					// (A job already queued read the old log: the stamp drops its result.)
					sl.stamp++;
					sl.state = 1;
					sl.edited = true;
					todo.push_back(s);
				}
			}
		}
	}
	ops_seen_ = n;
	dl.unlock();
	for (const IVec3s &t : todo) {
		const uint64_t key = (uint64_t(uint32_t(t[0])) << 32) | uint32_t(t[2]);
		pending_[key].push_back(t);
		edited_.insert(key);
	}
	schedule(cs);
	// Finished sectors.
	std::vector<Result> got;
	{
		std::lock_guard<std::mutex> lock(mutex_);
		got.swap(results_);
	}
	size_t i = 0;
	for (; i < got.size(); ++i) {
		if (i % 16 == 0 && i > 0 && std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() > budget_ms) {
			break;
		}
		Result &r = got[i];
		Slot &sl = slots_[r.slot];
		if (sl.stamp != r.stamp || !(sl.sector == r.sector)) {
			continue;  // moved past, or an op came in since: a newer job is on its way
		}
		std::lock_guard<std::mutex> dl(data_mutex_);
		sl.bits = std::move(r.bits);
		sl.state = 2;
		built_total_++;
		if (sl.edited) {
			changed.push_back(sl.sector);
			sl.edited = false;
		}
	}
	if (i < got.size()) {
		std::lock_guard<std::mutex> lock(mutex_);
		for (; i < got.size(); ++i) {
			results_.push_back(std::move(got[i]));
		}
	}
}

void SimRegion::decompress(const Bits &b, SectorOccupancy &out) {
	std::fill(std::begin(out.rows), std::end(out.rows), uint64_t(0));
	size_t at = 0;
	for (int bi = 0; bi < 64; ++bi) {
		const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
		if ((b.empty >> bi) & 1u) {
			continue;
		}
		const bool full = (b.full >> bi) & 1u;
		const uint64_t *w = full ? nullptr : b.words.data() + at;
		if (!full) {
			at += 64;
		}
		for (int z = 0; z < 16; ++z) {
			for (int y = 0; y < 16; ++y) {
				const int idx = z * 16 + y;
				const uint64_t row = full ? 0xFFFFu : (w[idx >> 2] >> ((idx & 3) * 16)) & 0xFFFFu;
				out.rows[occ_row(ly * 16 + y, lz * 16 + z)] |= row << (lx * 16);
			}
		}
	}
}

bool SimRegion::get(const IVec3s &sector, SectorOccupancy &out) const {
	if (!in_window(sector)) {
		return false;
	}
	const Slot &sl = slots_[slot_of(sector)];
	if (sl.state != 2 || !(sl.sector == sector) || !sl.bits) {
		return false;
	}
	decompress(*sl.bits, out);
	return true;
}

bool SimRegion::get_current(const IVec3s &sector, size_t ops_needed, SectorOccupancy &out) const {
	std::shared_ptr<const Bits> b;
	{
		std::lock_guard<std::mutex> lock(data_mutex_);
		if (ops_seen_ < ops_needed || !in_window(sector)) {
			return false;
		}
		const Slot &sl = slots_[slot_of(sector)];
		if (sl.state != 2 || !(sl.sector == sector)) {
			return false;
		}
		b = sl.bits;
	}
	if (!b) {
		return false;
	}
	decompress(*b, out);
	return true;
}

bool SimRegion::solid(int32_t x, int32_t y, int32_t z, bool &held) const {
	IVec3s s;
	s[0] = floor_div(x, SECTOR_VOX);
	s[1] = floor_div(y, SECTOR_VOX);
	s[2] = floor_div(z, SECTOR_VOX);
	held = false;
	if (!in_window(s)) {
		return false;
	}
	const Slot &sl = slots_[slot_of(s)];
	if (sl.state != 2 || !(sl.sector == s) || !sl.bits) {
		return false;
	}
	held = true;
	const Bits &bb = *sl.bits;
	const int vx = x - s[0] * SECTOR_VOX, vy = y - s[1] * SECTOR_VOX, vz = z - s[2] * SECTOR_VOX;
	const int bi = (vx >> 4) + 4 * (vy >> 4) + 16 * (vz >> 4);
	if ((bb.empty >> bi) & 1u) {
		return false;
	}
	if ((bb.full >> bi) & 1u) {
		return true;
	}
	// The mixed bricks before this one.
	const uint64_t mixed = ~(bb.empty | bb.full);
	const int rank = std::popcount(mixed & ((uint64_t(1) << bi) - 1));
	const uint64_t *w = bb.words.data() + size_t(rank) * 64;
	const int idx = (vz & 15) * 16 + (vy & 15);
	return ((w[idx >> 2] >> ((idx & 3) * 16 + (vx & 15))) & 1u) != 0;
}

bool SimRegion::raycast(const double origin[3], const double dir[3], double max_dist, int32_t hit[3], int32_t before[3], double &left) const {
	left = 0.0;
	const double len = std::sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
	if (len <= 0.0 || !started_) {
		return false;
	}
	double d[3], t_max[3], t_delta[3];
	int32_t v[3], step[3];
	for (int a = 0; a < 3; ++a) {
		d[a] = dir[a] / len;
		v[a] = int32_t(std::floor(origin[a]));
		step[a] = d[a] > 0 ? 1 : -1;
		t_delta[a] = d[a] != 0.0 ? std::abs(1.0 / d[a]) : 1e30;
		const double edge = d[a] > 0 ? double(v[a] + 1) - origin[a] : origin[a] - double(v[a]);
		t_max[a] = d[a] != 0.0 ? edge * t_delta[a] : 1e30;
	}
	int32_t prev[3] = { v[0], v[1], v[2] };
	double t = 0.0;
	while (t <= max_dist) {
		bool held = false;
		if (solid(v[0], v[1], v[2], held)) {
			for (int a = 0; a < 3; ++a) {
				hit[a] = v[a];
				before[a] = prev[a];
			}
			return true;
		}
		if (!held) {
			left = t;
			return false;
		}
		for (int a = 0; a < 3; ++a) {
			prev[a] = v[a];
		}
		const int a = t_max[0] < t_max[1] ? (t_max[0] < t_max[2] ? 0 : 2) : (t_max[1] < t_max[2] ? 1 : 2);
		v[a] += step[a];
		t = t_max[a];
		t_max[a] += t_delta[a];
	}
	left = max_dist;
	return false;
}

SimRegion::Stats SimRegion::stats() const {
	Stats st;
	for (int a = 0; a < 3; ++a) {
		st.sectors[a] = dims_[a];
	}
	for (const Slot &sl : slots_) {
		st.held += sl.state == 2 ? 1u : 0u;
		st.building += sl.state == 1 ? 1u : 0u;
		st.heap_bytes += sl.bits ? sl.bits->words.capacity() * 8 + sizeof(Bits) : 0;
	}
	st.heap_bytes += slots_.size() * sizeof(Slot);
	st.ready = started_ && st.held == slots_.size();
	std::lock_guard<std::mutex> lock(mutex_);
	st.built_total = built_total_;
	st.build_ms_last = build_ms_last_;
	return st;
}

} // namespace vox
