// Engine-agnostic. NO Godot headers here.
#include "core/rings.h"

#include "core/planet_body.h"

#include "core/bodies.h"
#include "core/far_terrain.h"
#include "core/planet.h"
#include "core/planet_edits.h"

#include <algorithm>
#include <bit>
#include <chrono>
#include <cmath>
#include <unordered_set>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace vox {

NormalPriority::NormalPriority() {
#ifdef _WIN32
	const int p = GetThreadPriority(GetCurrentThread());
	if (p < THREAD_PRIORITY_NORMAL) {
		was_ = p;
		SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_NORMAL);
	}
#endif
}

NormalPriority::~NormalPriority() {
#ifdef _WIN32
	if (was_ != 0) {
		SetThreadPriority(GetCurrentThread(), was_);
	}
#endif
}

// ---------------------------------------------------------------------------------------------
// JobPool

WorkerTeam::WorkerTeam(int threads) {
	for (int i = 1; i < std::max(1, threads); ++i) {
		threads_.emplace_back([this, planet = planet_state()]() {
			set_planet_state(planet);
#ifdef _WIN32
			SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
#endif
			uint64_t seen = 0;
			for (;;) {
				{
					std::unique_lock<std::mutex> lock(mutex_);
					start_cv_.wait(lock, [&]() { return stop_ || gen_ != seen; });
					if (stop_) {
						return;
					}
					seen = gen_;
				}
				work();
				std::lock_guard<std::mutex> lock(mutex_);
				if (--busy_ == 0) {
					done_cv_.notify_one();
				}
			}
		});
	}
}

WorkerTeam::~WorkerTeam() {
	{
		std::lock_guard<std::mutex> lock(mutex_);
		stop_ = true;
	}
	start_cv_.notify_all();
	for (std::thread &t : threads_) {
		t.join();
	}
}

void WorkerTeam::work() {
	for (;;) {
		const size_t b = next_.fetch_add(chunk_);
		if (b >= n_) {
			return;
		}
		(*fn_)(b, std::min(n_, b + chunk_));
	}
}

void WorkerTeam::run(size_t n, size_t chunk, const std::function<void(size_t, size_t)> &fn) {
	if (n == 0) {
		return;
	}
	if (threads_.empty() || n <= chunk) {
		fn(0, n);
		return;
	}
	{
		std::lock_guard<std::mutex> lock(mutex_);
		fn_ = &fn;
		n_ = n;
		chunk_ = std::max<size_t>(1, chunk);
		next_.store(0);
		busy_ = int(threads_.size());
		gen_++;
	}
	start_cv_.notify_all();
	work();
	std::unique_lock<std::mutex> lock(mutex_);
	done_cv_.wait(lock, [&]() { return busy_ == 0; });
	fn_ = nullptr;
}

JobPool::JobPool(int threads, bool lowest) :
		lowest_(lowest) {
	threads = std::max(1, threads);
	for (int i = 0; i < threads; ++i) {
		threads_.emplace_back([this, planet = planet_state()]() {
			set_planet_state(planet);  // whoever makes a pool, it works for their planet
			int is_low = -1;
			auto priority = [&]() {
				const int low = lowest_ ? 1 : 0;
				if (low != is_low) {
					is_low = low;
#ifdef _WIN32
					SetThreadPriority(GetCurrentThread(), low ? THREAD_PRIORITY_LOWEST : THREAD_PRIORITY_BELOW_NORMAL);
#endif
				}
			};
			priority();
			for (;;) {
				std::function<void()> job;
				{
					const NormalPriority while_waiting;  // (the lock is taken again inside the wait)
					std::unique_lock<std::mutex> lock(mutex_);
					cv_.wait(lock, [this]() { return stop_ || queued_ > 0; });
					if (stop_) {
						return;
					}
					for (auto &q : jobs_) {
						if (!q.empty()) {
							job = std::move(q.front());
							q.pop_front();
							break;
						}
					}
					queued_--;
					running_++;
				}
				priority();
				job();
				running_--;
			}
		});
	}
}

JobPool::~JobPool() {
	{
		std::lock_guard<std::mutex> lock(mutex_);
		stop_ = true;
		for (auto &q : jobs_) {
			q.clear();  // unstarted jobs are dropped; running ones finish
		}
		queued_ = 0;
	}
	cv_.notify_all();
	for (std::thread &t : threads_) {
		t.join();
	}
}

void JobPool::push(int priority, std::function<void()> job) {
	{
		std::lock_guard<std::mutex> lock(mutex_);
		jobs_[std::clamp(priority, 0, PRIORITIES - 1)].push_back(std::move(job));
		queued_++;
	}
	cv_.notify_one();
}

size_t JobPool::pending() const {
	std::lock_guard<std::mutex> lock(mutex_);
	return queued_ + size_t(running_.load());
}

// ---------------------------------------------------------------------------------------------
// RingSet

namespace {
inline int32_t floor_div64(double v, int64_t size) {
	return int32_t(std::floor(v / double(size)));
}
inline uint64_t gpu_sector_key(const GpuSectorJob &j) {  // the absolute sector (ring, x, y, z)
	return (uint64_t(uint32_t(j.ring)) << 60) | (uint64_t(uint32_t(j.sx) & 0xFFFFFu) << 40) | (uint64_t(uint32_t(j.sy) & 0xFFFFFu) << 20) |
			uint64_t(uint32_t(j.sz) & 0xFFFFFu);
}

inline uint64_t gpu_job_key(const GpuSectorJob &j) {  // the GPU slot it writes
	return (uint64_t(uint32_t(j.ring)) << 32) | uint64_t(uint32_t(j.sx & 15) + 16u * (uint32_t(j.sy & 15) + 16u * uint32_t(j.sz & 15)));
}

inline uint32_t ring_slot(int32_t x, int32_t y, int32_t z) {
	return uint32_t(x & 15) + 16u * (uint32_t(y & 15) + 16u * uint32_t(z & 15));
}
} // namespace

RingSet::RingSet(int rings, uint32_t seed, int threads, int gpu_from_ring) :
		gen_(seed) {
	rings = std::clamp(rings, 1, MAX_RINGS);
	gpu_from_ = std::clamp(gpu_from_ring, 1, MAX_RINGS);  // ring 0 always on the CPU (physics reads it)
	for (int i = 0; i < rings; ++i) {
		auto r = std::make_unique<Ring>();
		r->level = i;
		r->world = std::make_unique<World>(RING_SECTORS, RING_SECTORS, RING_SECTORS);
		rings_.push_back(std::move(r));
	}
	pool_ = std::make_unique<JobPool>(threads);
	cache_.resize(rings_.size());
}

std::shared_ptr<const RingSet::ColumnHeights> RingSet::column_heights(int ring, int32_t sx, int32_t sz) {
	const uint64_t key = (uint64_t(uint32_t(sx)) << 32) | uint32_t(sz);
	{
		WorkerLock lock(cache_mutex_);
		auto it = cache_[ring].find(key);
		if (it != cache_[ring].end()) {
			return it->second;
		}
	}
	auto h = std::make_shared<ColumnHeights>();
	h->hmax = INT32_MIN;
	for (int j = 0; j < 4; ++j) {
		for (int i = 0; i < 4; ++i) {
			gen_.brick_column(rings_[ring]->level, sx * 4 + i, sz * 4 + j, h->cols[j * 4 + i]);
			h->hmax = std::max(h->hmax, h->cols[j * 4 + i].hmax);
		}
	}
	WorkerLock lock(cache_mutex_);
	auto [it, inserted] = cache_[ring].emplace(key, h);
	return it->second;
}

void RingSet::evict_columns(int ring, int axis, int32_t from, int32_t n) {
	if (axis == 1) {
		return;  // a vertical move keeps every column
	}
	WorkerLock lock(cache_mutex_);
	auto &m = cache_[ring];
	for (auto it = m.begin(); it != m.end();) {
		const int32_t sx = int32_t(uint32_t(it->first >> 32)), sz = int32_t(uint32_t(it->first));
		const int32_t at = axis == 0 ? sx : sz;
		if (at >= from && at < from + n) {
			it = m.erase(it);
		} else {
			++it;
		}
	}
}

RingSet::~RingSet() {
	pool_.reset();  // joins the workers before the rings they write to go away
}

IVec3s RingSet::camera_sector(const Ring &r) const {
	const int64_t size = int64_t(SECTOR_VOX) << r.level;
	IVec3s c;
	for (int a = 0; a < 3; ++a) {
		c[a] = floor_div64(cam_[a], size);
	}
	return c;
}

IVec3s RingSet::aim_sector(const Ring &r) const {
	const double size = double(int64_t(SECTOR_VOX) << r.level);
	IVec3s c;
	for (int a = 0; a < 3; ++a) {
		c[a] = int32_t(std::floor(cam_[a] / size + std::clamp(cam_vel_[a] * LEAD_S / size, -LEAD_SECTORS, LEAD_SECTORS)));
	}
	return c;
}

void RingSet::set_camera(double x, double y, double z) {
	const int64_t now = std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
	const double dt = cam_ns_ != 0 ? double(now - cam_ns_) * 1e-9 : 0.0;
	const double to[3] = { x, y, z };
	double moved = 0.0;
	for (int a = 0; a < 3; ++a) {
		moved = std::max(moved, std::abs(to[a] - cam_[a]));
	}
	still_ = moved < 0.02 ? still_ + 1 : 0;
	for (int a = 0; a < 3; ++a) {
		// A jump is no speed.
		const double v = dt > 1e-6 && moved < 64.0 * double(SECTOR_VOX) ? (to[a] - cam_[a]) / dt : 0.0;
		cam_vel_[a] += (v - cam_vel_[a]) * std::min(1.0, dt / 0.15);
		if (still_ >= STILL_CALLS || cam_ns_ == 0) {
			cam_vel_[a] = 0.0;
		}
	}
	cam_ns_ = now;
	cam_[0] = x;
	cam_[1] = y;
	cam_[2] = z;
	const double speed = std::sqrt(cam_vel_[0] * cam_vel_[0] + cam_vel_[1] * cam_vel_[1] + cam_vel_[2] * cam_vel_[2]);
	narrow_ = speed > (narrow_ ? NARROW_UNTIL : NARROW_FROM);
	for (auto &rp : rings_) {
		Ring &r = *rp;
		if (!r.started) {
			start_ring(r, camera_sector(r));
		} else if (r.jobs_left > 0 || r.grow_pending) {
			continue;  // one move at a time
		} else if (r.level == 0 && (narrow_ || !whole(r))) {
			try_reshape(r);
		} else if (left_behind(r)) {
			restart_ring(r);
		} else {
			try_move(r);
		}
	}
}

void RingSet::start_ring(Ring &r, const IVec3s &centre) {
	IVec3s lo, hi;
	for (int a = 0; a < 3; ++a) {
		lo[a] = centre[a] - RING_SECTORS / 2;
		hi[a] = lo[a] + RING_SECTORS;
	}
	start_box(r, lo, hi);
}

void RingSet::start_box(Ring &r, const IVec3s &lo, const IVec3s &hi) {
	r.started = true;
	r.storage_lo = lo;
	r.render_lo = lo;
	r.render_hi = lo;  // empty until all of it is built
	r.move_id++;
	r.grow_pending = true;
	r.grow_lo = lo;
	r.grow_hi = hi;
	window_changes_.push_back({ r.level, r.render_lo, r.render_hi });
	schedule_box(r, lo, hi);
}

bool RingSet::whole(const Ring &r) {
	for (int a = 0; a < 3; ++a) {
		if (r.render_hi[a] - r.render_lo[a] < RING_SECTORS) {
			return false;
		}
	}
	return true;
}

// NEAR_SECTORS and one more to every side of the camera, and as far ahead as LEAD_S takes it.
void RingSet::flight_box(const Ring &r, IVec3s &lo, IVec3s &hi) const {
	const double size = double(int64_t(SECTOR_VOX) << r.level);
	const IVec3s cs = camera_sector(r);
	const int side = 2 * (NEAR_SECTORS + 1) + 1;
	for (int a = 0; a < 3; ++a) {
		const int ahead = std::min(RING_SECTORS - side, int(std::ceil(std::abs(cam_vel_[a]) * LEAD_S / size)));
		lo[a] = cs[a] - (NEAR_SECTORS + 1) - (cam_vel_[a] < 0.0 ? ahead : 0);
		hi[a] = cs[a] + (NEAR_SECTORS + 1) + 1 + (cam_vel_[a] > 0.0 ? ahead : 0);
	}
}

void RingSet::evict_outside(int ring, const IVec3s &lo, const IVec3s &hi) {
	WorkerLock lock(cache_mutex_);
	auto &m = cache_[ring];
	for (auto it = m.begin(); it != m.end();) {
		const int32_t sx = int32_t(uint32_t(it->first >> 32)), sz = int32_t(uint32_t(it->first));
		it = sx < lo[0] || sx >= hi[0] || sz < lo[2] || sz >= hi[2] ? m.erase(it) : std::next(it);
	}
}

void RingSet::try_reshape(Ring &r) {
	IVec3s want_lo, want_hi;
	if (narrow_) {
		flight_box(r, want_lo, want_hi);
	} else {
		const IVec3s c = aim_sector(r);
		for (int a = 0; a < 3; ++a) {
			want_lo[a] = c[a] - RING_SECTORS / 2;
			want_hi[a] = want_lo[a] + RING_SECTORS;
		}
	}
	// What is kept: the box and a layer around it (weaving over a sector's edge builds nothing twice). Any box of up to
	// 16 sectors a side has a slot for each.
	IVec3s lo = r.render_lo, hi = r.render_hi;
	const int32_t spare = still_ >= STILL_CALLS ? 0 : 1;
	int axis = -1;
	bool up = false;
	int32_t most = 0;
	for (int a = 0; a < 3; ++a) {
		lo[a] = std::max(lo[a], want_lo[a] - spare);
		hi[a] = std::min(hi[a], want_hi[a] + spare);
		if (lo[a] >= hi[a]) {  // nothing it holds is of use
			restarts_++;
			evict_outside(r.level, want_lo, want_hi);
			start_box(r, want_lo, want_hi);
			return;
		}
		if (want_hi[a] - hi[a] > most) {
			most = want_hi[a] - hi[a];
			axis = a;
			up = true;
		}
		if (lo[a] - want_lo[a] > most) {
			most = lo[a] - want_lo[a];
			axis = a;
			up = false;
		}
	}
	if (axis < 0) {
		return;
	}
	IVec3s new_lo = lo, new_hi = hi, slab_lo, slab_hi;
	if (up) {
		new_hi[axis] = want_hi[axis];
		lo[axis] = new_lo[axis] = std::max(lo[axis], new_hi[axis] - RING_SECTORS);
	} else {
		new_lo[axis] = want_lo[axis];
		hi[axis] = new_hi[axis] = std::min(hi[axis], new_lo[axis] + RING_SECTORS);
	}
	slab_lo = new_lo;
	slab_hi = new_hi;
	(up ? slab_lo : slab_hi)[axis] = up ? hi[axis] : lo[axis];
	r.move_id++;
	moves_++;
	for (int a = 0; a < 3; ++a) {
		r.storage_lo[a] = std::clamp(r.storage_lo[a], new_hi[a] - RING_SECTORS, new_lo[a]);
	}
	r.render_lo = lo;
	r.render_hi = hi;
	r.grow_pending = true;
	r.grow_lo = new_lo;
	r.grow_hi = new_hi;
	evict_outside(r.level, new_lo, new_hi);
	window_changes_.push_back({ r.level, r.render_lo, r.render_hi });
	schedule_box(r, slab_lo, slab_hi);
}

bool RingSet::left_behind(const Ring &r) const {
	const IVec3s cs = camera_sector(r);
	for (int a = 0; a < 3; ++a) {
		if (std::abs(cs[a] - (r.storage_lo[a] + RING_SECTORS / 2)) > RING_SECTORS) {
			return true;
		}
	}
	return false;
}

void RingSet::restart_ring(Ring &r) {
	restarts_++;
	{
		WorkerLock lock(cache_mutex_);
		cache_[r.level].clear();
	}
	start_ring(r, camera_sector(r));
}

void RingSet::schedule_box(Ring &r, const IVec3s &lo, const IVec3s &hi) {
	r.jobs_left = (hi[0] - lo[0]) * (hi[1] - lo[1]) * (hi[2] - lo[2]);
	for (int32_t sz = lo[2]; sz < hi[2]; ++sz) {
		for (int32_t sx = lo[0]; sx < hi[0]; ++sx) {
			schedule_column(r, sx, sz, lo[1], hi[1]);
		}
	}
}

void RingSet::schedule_slab(Ring &r, int axis, int32_t from, int32_t n) {
	IVec3s lo = r.storage_lo, hi;
	for (int a = 0; a < 3; ++a) {
		hi[a] = lo[a] + RING_SECTORS;
	}
	lo[axis] = from;
	hi[axis] = from + n;
	schedule_box(r, lo, hi);
}

void RingSet::schedule_column(Ring &r, int32_t sx, int32_t sz, int32_t y_lo, int32_t y_hi) {
	const int ring = r.level;
	const int level = r.level;
	const uint64_t move_id = r.move_id;
	if (ring >= gpu_from_) {
		for (int32_t sy = y_lo; sy < y_hi; ++sy) {
			gpu_queue_.push_back({ ring, sx, sy, sz, r.storage_lo[1] });
		}
		return;
	}
	std::shared_ptr<const EditList> ops = edits_.snapshot();
	const size_t ops_seen = edits_.size();
	pool_->push(level, [this, ring, level, move_id, sx, sz, y_lo, y_hi, ops, ops_seen]() {
		const auto t0 = std::chrono::steady_clock::now();
		// The planet: sectors over its highest possible ground are air (no heights needed), unless an
		// edit touches them (checked below as for any sector).
		const bool over_planet = gen_.is_planet() && int64_t(y_lo) * (int64_t(SECTOR_VOX) << level) > PLANET_MAX_Y;
		std::shared_ptr<const ColumnHeights> ch = over_planet ? nullptr : column_heights(ring, sx, sz);
		const TerrainGen::BrickColumn *cols = ch ? ch->cols : nullptr;  // (an edit over the planet: made below)
		const int32_t hmax = ch ? ch->hmax : PLANET_MAX_Y;
		std::unique_ptr<Value[]> dense(new Value[BRICK_VOXELS]);
		std::vector<std::unique_ptr<Build>> out;
		std::vector<uint32_t> which;
		for (int32_t sy = y_lo; sy < y_hi; ++sy) {
			auto b = std::make_unique<Build>();
			b->ring = ring;
			b->move_id = move_id;
			b->ops_seen = ops_seen;
			b->sector[0] = sx;
			b->sector[1] = sy;
			b->sector[2] = sz;
			// Edit ops touching this sector (Docs/EditPlan.md): applied brick by brick below.
			which.clear();
			if (ops) {
				const int32_t lo[3] = { sx * SECTOR_VOX, sy * SECTOR_VOX, sz * SECTOR_VOX };
				const int32_t hi[3] = { lo[0] + SECTOR_VOX, lo[1] + SECTOR_VOX, lo[2] + SECTOR_VOX };
				ops_touching(*ops, 0, level, lo, hi, which);
			}
			const int64_t sector_bottom = int64_t(sy) * (int64_t(SECTOR_VOX) << level);
			if (sector_bottom > hmax && which.empty()) {
				std::fill(std::begin(b->build.kinds), std::end(b->build.kinds), NodeKind::Empty);
				std::fill(std::begin(b->build.refs), std::end(b->build.refs), 0u);
			} else {
				if (!cols) {
					ch = column_heights(ring, sx, sz);
					cols = ch->cols;
				}
				for (int bi = 0; bi < 64; ++bi) {
					const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
					const TerrainGen::BrickColumn &col = cols[lz * 4 + lx];
					Value u = 0;
					NodeKind k = gen_.classify_brick(col, sy * 4 + ly, u);
					bool edited = false;
					if (!which.empty()) {
						const int32_t origin[3] = { (sx * 4 + lx) * BRICK_VOX, (sy * 4 + ly) * BRICK_VOX, (sz * 4 + lz) * BRICK_VOX };
						const int32_t ohi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
						for (uint32_t i : which) {
							edited = edited || (*ops)[i].touches(level, origin, ohi);
						}
						if (edited) {
							if (k == NodeKind::Mixed) {
								gen_.fill_brick(col, sy * 4 + ly, dense.get());
							} else {
								std::fill(dense.get(), dense.get() + BRICK_VOXELS, k == NodeKind::Uniform ? u : Value(0));
							}
							apply_ops_brick(*ops, which, level, origin, dense.get());
							b->build.bricks.emplace_back();
							k = encode_brick(dense.get(), b->build.bricks.back(), u);
							if (k != NodeKind::Mixed) {
								b->build.bricks.pop_back();
							}
						}
					}
					if (k == NodeKind::Mixed && !edited) {
						gen_.fill_brick(col, sy * 4 + ly, dense.get());
						b->build.bricks.emplace_back();
						k = encode_brick(dense.get(), b->build.bricks.back(), u);
						if (k != NodeKind::Mixed) {
							b->build.bricks.pop_back();
						}
					}
					b->build.kinds[bi] = k;
					b->build.refs[bi] = k == NodeKind::Empty ? 0u : (k == NodeKind::Uniform ? (UNIFORM_FLAG | u) : uint32_t(b->build.bricks.size() - 1));
				}
			}
			out.push_back(std::move(b));
		}
		gen_ns_ += uint64_t(std::chrono::duration<double, std::nano>(std::chrono::steady_clock::now() - t0).count());
		WorkerLock lock(results_mutex_);
		for (auto &b : out) {
			results_.push_back(std::move(b));
		}
	});
}

void RingSet::try_move(Ring &r) {
	const IVec3s cs = aim_sector(r);
	// The axis it is furthest behind on.
	int a = 0;
	int32_t diff = 0;
	for (int b = 0; b < 3; ++b) {
		const int32_t d = cs[b] - (r.storage_lo[b] + RING_SECTORS / 2);
		if (std::abs(d) > std::abs(diff)) {
			a = b;
			diff = d;
		}
	}
	// Hysteresis: more than one sector past centre. Once the camera stands still, none: where a ring rests, and
	// with it which ground is drawn how coarsely, then depends on the place alone, not on the way there.
	const int32_t slack = still_ >= STILL_CALLS ? 0 : 1;
	if (std::abs(diff) <= slack) {
		return;
	}
	// Behind by several sectors (a fast flight): as many layers in one move, so it takes one round of the
	// workers and not one a layer. The rest of the ring stays drawn meanwhile.
	const int32_t n = std::min<int32_t>(std::abs(diff) - slack, RING_SECTORS - 1);
	r.move_id++;
	moves_++;
	r.grow_pending = true;
	int32_t from;
	if (diff > 0) {
		// Drop the layers at lo, regenerate them as those at the old hi.
		evict_columns(r.level, a, r.storage_lo[a], n);
		r.storage_lo[a] += n;
		r.render_lo[a] = r.storage_lo[a];
		from = r.storage_lo[a] + RING_SECTORS - n;
	} else {
		evict_columns(r.level, a, r.storage_lo[a] + RING_SECTORS - n, n);
		r.render_hi[a] = r.storage_lo[a] + RING_SECTORS - n;
		r.storage_lo[a] -= n;
		from = r.storage_lo[a];
	}
	window_changes_.push_back({ r.level, r.render_lo, r.render_hi });
	r.grow_lo = r.storage_lo;
	for (int b = 0; b < 3; ++b) {
		r.grow_hi[b] = r.storage_lo[b] + RING_SECTORS;
	}
	schedule_slab(r, a, from, n);
}

int RingSet::poll(double budget_ms) {
	const auto t0 = std::chrono::steady_clock::now();
	std::vector<std::unique_ptr<Build>> taken;
	{
		WorkerLock lock(results_mutex_);
		taken.swap(results_);
	}
	int n = 0;
	size_t i = 0;
	for (; i < taken.size(); ++i) {
		if (n > 0 && std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() > budget_ms) {
			break;
		}
		Build &b = *taken[i];
		Ring &r = *rings_[b.ring];
		if (b.move_id == r.move_id) {
			r.world->commit_sector(ring_slot(b.sector[0], b.sector[1], b.sector[2]), b.build);
			if (b.ops_seen < edits_.size()) {
				// Ops made while it was being built.
				const std::shared_ptr<const EditList> ops = edits_.snapshot();
				const int32_t lo[3] = { b.sector[0] * SECTOR_VOX, b.sector[1] * SECTOR_VOX, b.sector[2] * SECTOR_VOX };
				const int32_t hi[3] = { lo[0] + SECTOR_VOX, lo[1] + SECTOR_VOX, lo[2] + SECTOR_VOX };
				std::vector<uint32_t> which;
				ops_touching(*ops, b.ops_seen, r.level, lo, hi, which);
				if (!which.empty()) {
					apply_edits_in_place(r, b.sector, *ops, which);
				}
			}
			if (size_t(b.ring) < apply_queue_.size() && !apply_queue_[b.ring].empty()) {
				rebuilt_[b.ring][sector_key(b.sector)] = uint32_t(edits_.size());
			}
			if (track_commits_ && b.ring == 0) {
				committed_ring0_.push_back(b.sector);
			}
			r.jobs_left--;
			committed_++;
			n++;
		}
	}
	if (i < taken.size()) {
		WorkerLock lock(results_mutex_);
		for (; i < taken.size(); ++i) {
			results_.push_back(std::move(taken[i]));
		}
	}
	return n;
}

int RingSet::apply_edits_in_place(Ring &r, const IVec3s &sector, const EditList &ops, const std::vector<uint32_t> &which) {
	const uint32_t slot = ring_slot(sector[0], sector[1], sector[2]);
	Value dense[BRICK_VOXELS];
	int changed = 0;
	for (int bi = 0; bi < 64; ++bi) {
		const int lx = bi & 3, ly = (bi >> 2) & 3, lz = bi >> 4;
		const int32_t origin[3] = { (sector[0] * 4 + lx) * BRICK_VOX, (sector[1] * 4 + ly) * BRICK_VOX, (sector[2] * 4 + lz) * BRICK_VOX };
		const int32_t hi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
		bool touched = false;
		for (uint32_t i : which) {
			touched = touched || ops[i].touches(r.level, origin, hi);
		}
		if (!touched) {
			continue;
		}
		r.world->read_brick(slot, bi, dense);
		apply_ops_brick(ops, which, r.level, origin, dense);
		r.world->write_brick(slot, bi, dense);
		changed++;
	}
	return changed;
}

double RingSet::add_edit(const EditOp &op, double budget_ms) {
	const auto t0 = std::chrono::steady_clock::now();
	edits_.append(op);
	if (journal_on_ && op.is_piece()) {
		journal_.push_back(op);
	}
	const uint32_t index = uint32_t(edits_.size() - 1);
	if (apply_queue_.size() < rings_.size()) {
		apply_queue_.resize(rings_.size());
		rebuilt_.resize(rings_.size());
	}
	for (size_t ri = 0; ri < rings_.size(); ++ri) {
		Ring &r = *rings_[ri];
		if (!r.started) {
			continue;
		}
		int32_t lo[3], hi[3];
		op.bounds_at(r.level, lo, hi);
		IVec3s slo, shi;
		bool empty = false;
		for (int a = 0; a < 3; ++a) {
			slo[a] = std::max(int32_t(lo[a] >> 6), r.storage_lo[a]);
			shi[a] = std::min(int32_t(((hi[a] - 1) >> 6) + 1), r.storage_lo[a] + RING_SECTORS);
			empty = empty || slo[a] >= shi[a];
		}
		if (empty) {
			continue;
		}
		const bool gpu = r.level >= gpu_from_;
		for (int32_t z = slo[2]; z < shi[2]; ++z) {
			for (int32_t y = slo[1]; y < shi[1]; ++y) {
				for (int32_t x = slo[0]; x < shi[0]; ++x) {
					if (op.delta && !op.delta->touches_sector(r.level, x, y, z)) {
						continue;
					}
					if (gpu) {
						// GPU rings regenerate the sectors it touches, with every op so far (EditPlan
						// step 2). A sector of a slab still queued gets it anyway: its op list is made
						// when it is sent. Already queued for an earlier op: that job carries this too.
						const GpuSectorJob j{ r.level, x, y, z, r.storage_lo[1], true };
						if (gpu_edit_pending_.insert(gpu_sector_key(j)).second) {
							gpu_queue_.push_back(j);
						}
						continue;
					}
					IVec3s s;
					s[0] = x;
					s[1] = y;
					s[2] = z;
					apply_queue_[ri].push_back({ s, index });
				}
			}
		}
	}
	const double spent = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return spent + apply_pending(std::max(0.0, budget_ms - spent));
}

double RingSet::apply_pending(double budget_ms) {
	const auto t0 = std::chrono::steady_clock::now();
	const std::shared_ptr<const EditList> ops = edits_.snapshot();
	bool first = true;
	std::vector<uint32_t> which(1);
	for (size_t ri = 0; ri < apply_queue_.size(); ++ri) {
		std::deque<PendingApply> &q = apply_queue_[ri];
		Ring &r = *rings_[ri];
		while (!q.empty()) {
			if (!first && std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() >= budget_ms) {
				return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
			}
			first = false;
			const PendingApply p = q.front();
			q.pop_front();
			bool stored = true;
			for (int a = 0; a < 3; ++a) {
				stored = stored && p.sector[a] >= r.storage_lo[a] && p.sector[a] < r.storage_lo[a] + RING_SECTORS;
			}
			// A sector the ring has moved past since: its slot holds another sector now (which, when
			// built, applies the log itself). A sector rebuilt since the op was queued has it already.
			if (!stored) {
				continue;
			}
			if (!rebuilt_[ri].empty()) {
				const auto it = rebuilt_[ri].find(sector_key(p.sector));
				if (it != rebuilt_[ri].end() && it->second > p.op) {
					continue;
				}
			}
			if (p.regen) {
				regen_in_place(r, p.sector, *ops);
				continue;
			}
			which[0] = p.op;
			if (apply_edits_in_place(r, p.sector, *ops, which) > 0 && track_commits_ && r.level == 0) {
				committed_ring0_.push_back(p.sector);
			}
		}
		rebuilt_[ri].clear();
	}
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

size_t RingSet::ring0_applied() const {
	if (apply_queue_.empty() || apply_queue_[0].empty()) {
		return edits_.size();
	}
	return apply_queue_[0].front().op;
}

bool RingSet::edits_sent() const {
	if (edits_queued() > 0 || !gpu_edit_pending_.empty()) {
		return false;
	}
	for (const auto &r : rings_) {
		if (r->started && r->world && r->world->dirty_slot_count() > 0) {
			return false;
		}
	}
	return true;
}

size_t RingSet::edits_queued() const {
	size_t n = 0;
	for (const auto &q : apply_queue_) {
		n += q.size();
	}
	return n;
}

bool RingSet::raycast(const double origin[3], const double dir[3], double max_dist, int32_t hit[3], int32_t before[3]) const {
	if (rings_.empty()) {
		return false;
	}
	const Ring &r = *rings_[0];
	const double len = std::sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
	if (len <= 0.0) {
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
		bool inside = true;
		for (int a = 0; a < 3; ++a) {
			const int32_t s = v[a] >> 6;
			inside = inside && s >= r.render_lo[a] && s < r.render_hi[a];
		}
		if (!inside) {
			return false;  // left ring 0's window: nothing editable past it
		}
		if (r.world->get(v[0] & 1023, v[1] & 1023, v[2] & 1023) != 0) {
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
}

int RingSet::ring0_solid(const int32_t v[3]) const {
	if (rings_.empty()) {
		return -1;
	}
	const Ring &r = *rings_[0];
	for (int a = 0; a < 3; ++a) {
		const int32_t s = v[a] >> 6;
		if (s < r.render_lo[a] || s >= r.render_hi[a]) {
			return -1;
		}
	}
	return r.world->get(v[0] & 1023, v[1] & 1023, v[2] & 1023) != 0 ? 1 : 0;
}

bool RingSet::sector_occupancy(int r, const IVec3s &sector, SectorOccupancy &out) const {
	if (r < 0 || r >= int(rings_.size())) {
		return false;
	}
	const Ring &ring = *rings_[r];
	for (int a = 0; a < 3; ++a) {
		if (sector[a] < ring.render_lo[a] || sector[a] >= ring.render_hi[a]) {
			return false;
		}
	}
	ring.world->sector_occupancy(ring_slot(sector[0], sector[1], sector[2]), out);
	return true;
}

void RingSet::after_pack(int ring) {
	Ring &r = *rings_[ring];
	if (r.grow_pending && r.jobs_left == 0 && r.world->dirty_slot_count() == 0) {
		r.render_lo = r.grow_lo;
		r.render_hi = r.grow_hi;
		r.grow_pending = false;
		r.built = true;
		window_changes_.push_back({ r.level, r.render_lo, r.render_hi });
	}
}

void RingSet::take_gpu_jobs(size_t max, std::vector<GpuSectorJob> &out) {
	// A slot may be queued more than once (a move's slab, then edit ops touching it): two copies in
	// one frame would generate the same slot concurrently and free its pages twice. One copy is
	// enough: its op list is made when it is sent, with every op so far.
	std::unordered_set<uint64_t> seen;
	for (const GpuSectorJob &j : out) {
		seen.insert(gpu_job_key(j));
	}
	while (max > 0 && gpu_head_ < gpu_queue_.size()) {
		const GpuSectorJob &j = gpu_queue_[gpu_head_++];
		if (j.edit) {
			gpu_edit_pending_.erase(gpu_sector_key(j));
		}
		if (!j.edit) {
			rings_[j.ring]->jobs_left--;
			committed_++;
		}
		if (j.edit) {
			// Queued for an op before a move took its slot for another sector: that one is generated
			// with every op anyway.
			const Ring &r = *rings_[j.ring];
			if (j.sx < r.storage_lo[0] || j.sx >= r.storage_lo[0] + RING_SECTORS || j.sy < r.storage_lo[1] ||
					j.sy >= r.storage_lo[1] + RING_SECTORS || j.sz < r.storage_lo[2] || j.sz >= r.storage_lo[2] + RING_SECTORS) {
				continue;
			}
		}
		if (!seen.insert(gpu_job_key(j)).second) {
			continue;
		}
		out.push_back(j);
		--max;
	}
	if (gpu_head_ == gpu_queue_.size()) {
		gpu_queue_.clear();
		gpu_head_ = 0;
	}
}

void RingSet::take_window_changes(std::vector<WindowChange> &out) {
	out.insert(out.end(), window_changes_.begin(), window_changes_.end());
	window_changes_.clear();
}

RingSet::Stats RingSet::stats() const {
	Stats s;
	s.rings = int(rings_.size());
	s.jobs_pending = int(pool_->pending() + gpu_jobs_queued());
	{
		WorkerLock lock(results_mutex_);
		s.builds_waiting = int(results_.size());
	}
	s.sectors_committed = committed_;
	s.moves = moves_;
	s.restarts = restarts_;
	s.gen_ms_total = double(gen_ns_.load()) / 1e6;
	for (const auto &r : rings_) {
		bool full = true;
		for (int a = 0; a < 3; ++a) {
			full = full && (r->render_hi[a] - r->render_lo[a] >= RING_SECTORS - 1);
		}
		const IVec3s cs = camera_sector(*r);
		bool around = r->started;
		for (int a = 0; a < 3; ++a) {
			around = around && r->render_lo[a] <= cs[a] - NEAR_SECTORS && r->render_hi[a] > cs[a] + NEAR_SECTORS;
		}
		s.rings_ready += full || (narrow_ && r->level == 0 && around) ? 1 : 0;
		s.rings_built += r->built ? 1 : 0;
		s.rings_near += around ? 1 : 0;
		bool centred = true;
		for (int a = 0; a < 3; ++a) {
			centred = centred && std::abs(cs[a] - (r->storage_lo[a] + RING_SECTORS / 2)) <= 1;
		}
		s.rings_centred += centred ? 1 : 0;
		s.near_mask |= around ? 1u << r->level : 0u;
	}
	return s;
}

} // namespace vox

namespace vox {

bool RingSet::op_in_ring0(const EditOp &op) const {
	if (rings_.empty() || !rings_[0]->started) {
		return false;
	}
	const Ring &r = *rings_[0];
	int32_t lo[3], hi[3];
	op.bounds(lo, hi);
	for (int a = 0; a < 3; ++a) {
		if ((lo[a] >> 6) - 1 < r.render_lo[a] || ((hi[a] - 1) >> 6) + 1 >= r.render_hi[a]) {
			return false;
		}
	}
	return true;
}

void RingSet::detach_islands_far(const EditOp &op, const IslandLimits &limits) {
	start_detect(op, limits, false);
}

void RingSet::count_dig(const EditOp &op) {
	const std::shared_ptr<const EditList> before = edits_.snapshot();
	const int layers = dig_layers(op);
	for (int first = 0; first < layers; first += DIG_JOB_LAYERS) {
		digs_counting_++;
		pool_->push(2, [this, op, before, first]() {  // after the rings' builds and what the dig cut loose
			const auto t0 = std::chrono::steady_clock::now();
			std::array<uint64_t, 256> n{};
			std::array<uint64_t, 256> made{};
			vox::count_dig(gen_, before.get(), op, first, first + DIG_JOB_LAYERS, n, &made);
			WorkerLock lock(results_mutex_);
			dig_ms_ += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
			std::array<uint64_t, 256> &to = op.mode == EditMode::Fill ? filled_took_ : dug_;
			for (size_t m = 0; m < n.size(); ++m) {
				to[m] += n[m];
				filled_[m] += made[m];
			}
			(op.mode == EditMode::Fill ? filled_n_ : dug_n_)++;
		});
	}
}

bool RingSet::take_dug(std::array<uint64_t, 256> &out) {
	if (digs_counting_.load() == 0) {
		return false;
	}
	WorkerLock lock(results_mutex_);
	if (dug_n_ == 0) {
		return false;
	}
	out = dug_;
	dug_.fill(0);
	digs_counting_ -= dug_n_;
	dug_n_ = 0;
	return true;
}

bool RingSet::take_filled(std::array<uint64_t, 256> &made, std::array<uint64_t, 256> &took) {
	if (digs_counting_.load() == 0) {
		return false;
	}
	WorkerLock lock(results_mutex_);
	if (filled_n_ == 0) {
		return false;
	}
	made = filled_;
	took = filled_took_;
	filled_.fill(0);
	filled_took_.fill(0);
	digs_counting_ -= filled_n_;
	filled_n_ = 0;
	return true;
}

int RingSet::scan_ore(const PlanetFace &chart, const double p[3], double radius) {
	std::vector<TerrainGen::OreLump> lumps;
	TerrainGen::ore_within(gen_.seed(), p, radius, lumps);
	const std::shared_ptr<const EditList> log = edits_.snapshot();
	int n = 0;
	for (const TerrainGen::OreLump &l : lumps) {
		EditOp op;  // the ball it lies in, as a dig would take it
		if (!planet_sphere_op(chart, l.at, l.radius + 0.1, EditMode::Carve, 0, op)) {
			continue;  // past this grid's reach
		}
		ore_scanning_++;
		++n;
		pool_->push(2, [this, op, log, l]() {
			std::array<uint64_t, 256> c{};
			vox::count_dig(gen_, log.get(), op, 0, dig_layers(op), c);
			WorkerLock lock(results_mutex_);
			if (c[l.material] > 0) {
				ore_found_.push_back({ { l.at[0], l.at[1], l.at[2] }, l.radius, l.material, c[l.material] });
			}
			ore_scanning_--;
		});
	}
	return n;
}

void RingSet::take_ore(std::vector<OreFound> &out) {
	WorkerLock lock(results_mutex_);
	out.swap(ore_found_);
	ore_found_.clear();
}

struct RingSet::DetectSource {
	RingSet *set;
	std::shared_ptr<const EditList> ops;
	std::unordered_map<uint64_t, std::unique_ptr<SectorOccupancy>> held;
	// The simulation region's copy when it has seen this log (B8), else worked out here.
	bool operator()(const IVec3s &s, SectorOccupancy &o) {
		std::unique_ptr<SectorOccupancy> &h = held[sector_key(s)];
		if (!h) {
			h = std::make_unique<SectorOccupancy>();
			if (set->region_fetch_ && set->region_fetch_(s, ops ? ops->size() : 0, *h)) {
				set->fetch_region_++;
			} else {
				generate_sector_occupancy(set->gen_, ops.get(), s, *h);
				set->fetch_generated_++;
			}
		}
		o = *h;
		return true;
	}
};

void RingSet::start_detect(const EditOp &op, const IslandLimits &limits, bool again) {
	const std::shared_ptr<const EditList> ops = edits_.snapshot();
	far_pending_++;
	pool_->push(1, [this, op, limits, ops, again]() {  // after ring 0's builds
		auto d = std::make_unique<FarDetect>();
		d->op = op;
		d->limits = limits;
		d->again = again;
		d->ops_seen = ops ? ops->size() : 0;
		int32_t lo[3], hi[3];
		op.bounds(lo, hi);
		for (int k = 0; k < 3; ++k) {
			lo[k] -= 1;
			hi[k] += 1;
		}
		auto source = std::make_shared<DetectSource>();
		source->set = this;
		source->ops = ops;
		const OccupancyFetch fetch = [&source](const IVec3s &s, SectorOccupancy &o) { return (*source)(s, o); };
		d->result = find_islands(fetch, lo, hi, limits);
		d->look = d->result.anchored > 0 ? source : nullptr;
		const BrickValues values = [&](int32_t bx, int32_t by, int32_t bz, Value *dense) { generate_brick_values(gen_, ops.get(), bx, by, bz, dense); };
		for (Island &is : d->result.islands) {
			Detached det;
			d->carves.emplace_back();
			det.grid = make_body_grid(is, values, &d->carves.back());
			det.shape = std::move(is);
			if (det.shape.voxels >= BodySet::SPECK_VOXELS) {
				det.shape.bits = {};  // only specks are looked at voxel by voxel after this (up to 130 MB of a slanted piece's box)
			}
			d->found.push_back(std::move(det));
		}
		d->result.islands.clear();
		WorkerLock lock(results_mutex_);
		far_done_.push_back(std::move(d));
	});
}

// Was any of what a detection called ground a piece over the limits? Only to say so: after everything else.
void RingSet::start_look(const EditOp &op, const IslandLimits &limits, std::shared_ptr<DetectSource> source) {
	looks_pending_++;
	pool_->push(JobPool::PRIORITIES - 1, [this, op, limits, source]() {
		int32_t lo[3], hi[3];
		op.bounds(lo, hi);
		for (int k = 0; k < 3; ++k) {
			lo[k] -= 1;
			hi[k] += 1;
		}
		const OccupancyFetch fetch = [&source](const IVec3s &s, SectorOccupancy &o) { return (*source)(s, o); };
		IslandResult seen = find_islands(fetch, lo, hi, look_limits());
		WorkerLock lock(results_mutex_);
		looks_++;
		for (const Island &is : seen.islands) {
			bool over = is.voxels > limits.max_voxels;
			PieceBox b;
			for (int k = 0; k < 3; ++k) {
				b.lo[k] = is.lo[k];
				b.hi[k] = is.hi[k];
				over = over || is.hi[k] - is.lo[k] > limits.max_extent;
			}
			b.voxels = is.voxels;
			if (over) {
				looked_.push_back(b);
			}
		}
		seen.islands.clear();
		look_last_ = std::move(seen);
	});
}

namespace {
template <class A, class B>
bool boxes_meet(const A &a, const B &b) {
	for (int k = 0; k < 3; ++k) {
		if (a.lo[k] >= b.hi[k] || b.lo[k] >= a.hi[k]) {
			return false;
		}
	}
	return true;
}
} // namespace

void RingSet::count_looked() {
	std::vector<PieceBox> seen;
	{
		WorkerLock lock(results_mutex_);
		seen.swap(looked_);
		looks_pending_ -= int(looks_ - looks_counted_);
		looks_counted_ = looks_;
	}
	for (const PieceBox &b : seen) {
		if (note_hanging(hanging_, b)) {
			refused_.size_total++;
			refused_.size_voxels_max = std::max(refused_.size_voxels_max, b.voxels);
		}
	}
}

// True when this piece is not in `list` yet (one dug at again is).
bool RingSet::note_hanging(std::vector<PieceBox> &list, const PieceBox &b) {
	for (PieceBox &h : list) {
		if (boxes_meet(b, h)) {
			h = b;
			return false;
		}
	}
	if (list.size() >= HANGING_KEPT) {
		list.erase(list.begin());
	}
	list.push_back(b);
	return true;
}

RingSet::Refused RingSet::refused() const {
	Refused r = refused_;
	for (const auto &d : offered_) {
		r.pool_waiting += d->idle ? int(d->found.size()) : 0;
	}
	for (const NoRoom &n : no_room_) {
		r.room_waiting += int(n.pieces.size());
	}
	WorkerLock lock(results_mutex_);
	r.look_ms_last = look_last_.ms;
	r.look_fetch_ms_last = look_last_.fetch_ms;
	r.look_sectors_last = look_last_.sectors_read;
	r.looks = looks_;
	return r;
}

void RingSet::ask_for_room(uint64_t uints) {
	// Not when it would not fit an empty log, nor once the log was too much for one Delta.
	room_asked_ = room_asked_ || (uints <= log_room_ && compactions_failed_ == 0);
}

bool RingSet::journal_only(const EditOp &op) {
	if (journal_on_) {
		journal_.push_back(op);
	}
	return journal_on_;
}

void RingSet::take_far_islands(std::vector<Detached> &out) {
	count_looked();
	// Room again (a compaction landed) for pieces refused before: their cuts are looked at once more.
	for (size_t i = 0; i < no_room_.size();) {
		if (edits_.piece_uints() + no_room_[i].uints <= log_room_) {
			const NoRoom n = std::move(no_room_[i]);
			no_room_.erase(no_room_.begin() + std::ptrdiff_t(i));
			start_detect(n.op, n.limits, true);
		} else {
			ask_for_room(no_room_[i].uints);
			++i;
		}
	}
	std::vector<std::unique_ptr<FarDetect>> done;
	{
		WorkerLock lock(results_mutex_);
		done.swap(far_done_);
	}
	for (auto &d : done) {
		offered_.push_back(std::move(d));
	}
	for (size_t i = 0; i < offered_.size();) {
		if (take_offered(*offered_[i], out)) {
			far_pending_ -= offered_[i]->idle ? 0 : 1;
			offered_.erase(offered_.begin() + std::ptrdiff_t(i));
		} else {
			++i;
		}
	}
}

// One detection's pieces out of the world. True when it is done with (false: some wait to be drawable).
bool RingSet::take_offered(FarDetect &d, std::vector<Detached> &out) {
	auto waits_for_pool = [this](const Detached &det) { return drawn_ && det.grid->gpu.load() == BodyGrid::NO_ROOM; };
	if (drawn_ && !d.found.empty()) {
		// All of them at once: what is cut out first would otherwise look like a change under the others.
		bool sending = false, any = false;
		for (const Detached &det : d.found) {
			const bool never = det.grid->gpu_uints() > pool_room_;
			sending = sending || (!never && det.grid->gpu.load() == BodyGrid::UNSENT);
			any = any || never || !waits_for_pool(det);
		}
		// Nothing drawn for a while (a minimised window): they fall unseen rather than hang.
		if (sending && ++d.waited < DRAWN_WAIT) {
			return false;
		}
		if (!any && d.taken) {
			return false;  // every one left waits for the pool
		}
	}
	const std::shared_ptr<const EditList> ops = edits_.snapshot();
	std::vector<uint32_t> later;
	for (const Detached &det : d.found) {
		if (ops && ops->size() > d.ops_seen) {
			ops->touching(d.ops_seen, 0, det.shape.lo, det.shape.hi, later);
		}
		if (!later.empty()) {
			start_detect(d.op, d.limits, d.again || d.taken);  // the world changed under it: look again
			return true;
		}
	}
	if (!d.taken) {
		d.taken = true;
		last_islands_ = d.result;
		const IslandLimits wide = look_limits();
		if (d.look && !d.again && (d.limits.max_voxels < wide.max_voxels || d.limits.max_extent < wide.max_extent)) {
			start_look(d.op, d.limits, std::move(d.look));
		}
	}
	NoRoom none;
	std::vector<Detached> left;
	std::vector<EditOp> left_carves;
	for (size_t k = 0; k < d.found.size(); ++k) {
		Detached &det = d.found[k];
		PieceBox box;
		std::copy(det.shape.lo, det.shape.lo + 3, box.lo);
		std::copy(det.shape.hi, det.shape.hi + 3, box.hi);
		box.voxels = det.shape.voxels;
		if (det.grid->gpu_uints() > pool_room_) {
			// It could never be drawn: it stays in the world.
			const int n = note_hanging(undrawable_, box) && !d.again ? 1 : 0;
			refused_.pool_total += n;
			refused_.pool_never_total += n;
			continue;
		}
		if (waits_for_pool(det)) {
			// Dug at while it waits, it is found again by that op: the same piece.
			bool known = d.again || d.idle;
			for (const auto &o : offered_) {
				known = known || (o.get() != &d && o->idle && std::any_of(o->found.begin(), o->found.end(), [&box](const Detached &p) { return boxes_meet(p.shape, box); }));
			}
			refused_.pool_total += known ? 0 : 1;
			left.push_back(std::move(det));
			left_carves.push_back(std::move(d.carves[k]));
			continue;
		}
		const uint64_t uints = d.carves[k].piece_uints();
		if (edits_.piece_uints() + uints > log_room_) {
			// The GPU's room for pieces is full: the piece stays in the world, to be looked for again.
			bool known = d.again;
			for (const NoRoom &n : no_room_) {
				known = known || std::any_of(n.pieces.begin(), n.pieces.end(), [&box](const PieceBox &p) { return boxes_meet(p, box); });
			}
			refused_.room_total += known ? 0 : 1;
			if (uints > log_room_) {
				refused_.room_never_total += known ? 0 : 1;
				continue;
			}
			none.uints = none.pieces.empty() ? uints : std::min(none.uints, uints);
			none.pieces.push_back(box);
			continue;
		}
		d.out++;
		body_room_--;
		add_edit(d.carves[k], 0.0);  // applied within the per-frame edit budget (B8: little main-thread time)
		out.push_back(std::move(det));
	}
	const bool none_refused = !none.pieces.empty();  // they are looked for again with room
	if (none_refused) {
		none.op = d.op;
		none.limits = d.limits;
		ask_for_room(none.uints);
		no_room_.push_back(std::move(none));
	}
	d.found = std::move(left);
	d.carves = std::move(left_carves);
	if (d.found.empty()) {
		if (d.result.cut_short) {
			// A cut into more than max_islands pieces: the next ones, now that these are out. None came out: the same
			// would be found again.
			if (d.out == 0) {
				refused_.count_total += none_refused ? 0 : 1;
			} else if (body_room_ >= int(d.limits.max_islands)) {
				start_detect(d.op, d.limits, d.again);
			} else {
				far_pending_ -= d.idle ? 0 : 1;  // when others have settled
				d.idle = true;
				return false;
			}
		}
		return true;
	}
	// The rest wait for others to settle and leave the pool. Nothing else waits for them (is_settled).
	d.ops_seen = edits_.size();
	far_pending_ -= d.idle ? 0 : 1;
	d.idle = true;
	d.waited = 0;  // once there is room, sending it is a wait of its own
	return false;
}

void RingSet::offered_grids(std::vector<std::shared_ptr<const BodyGrid>> &out) const {
	for (const auto &d : offered_) {
		for (const Detached &det : d->found) {
			if (det.grid->gpu_uints() <= pool_room_) {
				out.push_back(det.grid);
			}
		}
	}
}

void RingSet::waiting_pieces(std::vector<std::pair<const Detached *, const EditOp *>> &out) const {
	const std::shared_ptr<const EditList> ops = edits_.snapshot();
	std::vector<uint32_t> later;
	for (const auto &d : offered_) {
		for (size_t k = 0; k < d->found.size(); ++k) {
			later.clear();
			if (ops && ops->size() > d->ops_seen) {
				ops->touching(d->ops_seen, 0, d->found[k].shape.lo, d->found[k].shape.hi, later);
			}
			if (later.empty()) {
				out.push_back({ &d->found[k], &d->carves[k] });
			}
		}
	}
}

struct RingSet::Compaction {
	bool ok = false;
	DeltaBuild build;
};

bool RingSet::start_compaction(size_t max_uints) {
	const size_t n = edits_.size();
	if (compacting_.load() || !edits_.can_compact()) {
		return false;
	}
	compacting_ = true;
	compact_n_ = n;
	const std::shared_ptr<const EditList> ops = edits_.snapshot();
	pool_->push(2, [this, ops, n, max_uints]() {
		auto c = std::make_unique<Compaction>();
		c->ok = build_delta(gen_, *ops, n, max_uints, c->build);
		WorkerLock lock(results_mutex_);
		compaction_ = std::move(c);
	});
	return true;
}

std::shared_ptr<const EditDelta> RingSet::compaction_delta() const {
	WorkerLock lock(results_mutex_);
	if (!compaction_ || !compaction_->ok) {
		return nullptr;
	}
	return compaction_->build.op.delta;
}

bool RingSet::land_compaction() {
	std::unique_ptr<Compaction> c;
	{
		WorkerLock lock(results_mutex_);
		if (!compaction_) {
			return false;
		}
		if (compaction_->ok) {
			for (const auto &q : apply_queue_) {
				if (!q.empty() && q.front().op < compact_n_) {
					return false;  // a sector still waits for an op it replaces
				}
			}
		}
		c = std::move(compaction_);
	}
	compacting_ = false;
	room_asked_ = false;  // what still has no room asks again
	if (!c->ok) {
		compactions_failed_++;
		return true;
	}
	const size_t n = compact_n_;
	const std::shared_ptr<const EditList> old_ops = edits_.snapshot();
	edits_.compact(n, c->build.op);
	compactions_++;
	compact_ms_last_ = c->build.ms;
	compact_bricks_last_ = c->build.bricks_kept;
	const uint32_t delta_index = uint32_t(n - 1);
	if (apply_queue_.size() < rings_.size()) {
		apply_queue_.resize(rings_.size());
		rebuilt_.resize(rings_.size());
	}
	// Rings >= 1: the sectors the replaced ops (or the Delta) reach, inside each ring's storage.
	for (size_t ri = 1; ri < rings_.size(); ++ri) {
		Ring &r = *rings_[ri];
		if (!r.started) {
			continue;
		}
		std::unordered_set<uint64_t> sectors;
		std::vector<IVec3s> list;
		auto add_box = [&](const int32_t lo[3], const int32_t hi[3]) {
			IVec3s slo, shi;
			for (int a = 0; a < 3; ++a) {
				slo[a] = std::max(int32_t(lo[a] >> 6), r.storage_lo[a]);
				shi[a] = std::min(int32_t(((hi[a] - 1) >> 6) + 1), r.storage_lo[a] + RING_SECTORS);
				if (slo[a] >= shi[a]) {
					return;
				}
			}
			for (int32_t z = slo[2]; z < shi[2]; ++z) {
				for (int32_t y = slo[1]; y < shi[1]; ++y) {
					for (int32_t x = slo[0]; x < shi[0]; ++x) {
						IVec3s sct;
						sct[0] = x;
						sct[1] = y;
						sct[2] = z;
						if (sectors.insert(sector_key(sct)).second) {
							list.push_back(sct);
						}
					}
				}
			}
		};
		for (size_t i = 0; i < n && old_ops; ++i) {
			int32_t lo[3], hi[3];
			(*old_ops)[i].bounds_at(r.level, lo, hi);
			if (hi[0] > lo[0] && hi[1] > lo[1] && hi[2] > lo[2]) {
				add_box(lo, hi);
			}
		}
		for (const IVec3s &sct : list) {
			if (r.level >= gpu_from_) {
				const GpuSectorJob j{ r.level, sct[0], sct[1], sct[2], r.storage_lo[1], true };
				if (gpu_edit_pending_.insert(gpu_sector_key(j)).second) {
					gpu_queue_.push_back(j);
				}
			} else {
				PendingApply p;
				p.sector = sct;
				p.op = delta_index;
				p.regen = true;
				apply_queue_[ri].push_back(p);
			}
		}
	}
	return true;
}

RingSet::CompactionStats RingSet::compaction_stats() const {
	CompactionStats st;
	st.done = compactions_;
	st.failed = compactions_failed_;
	st.ms_last = compact_ms_last_;
	st.bricks_last = compact_bricks_last_;
	st.base = edits_.base();
	return st;
}

void RingSet::regen_in_place(Ring &r, const IVec3s &sector, const EditList &ops) {
	const uint32_t slot = ring_slot(sector[0], sector[1], sector[2]);
	Value dense[BRICK_VOXELS];
	std::vector<uint32_t> which;
	for (int lz = 0; lz < 4; ++lz) {
		for (int lx = 0; lx < 4; ++lx) {
			TerrainGen::BrickColumn col;
			gen_.brick_column(r.level, sector[0] * 4 + lx, sector[2] * 4 + lz, col);
			for (int ly = 0; ly < 4; ++ly) {
				const int bi = lx + 4 * ly + 16 * lz;
				const int32_t by = sector[1] * 4 + ly;
				const int32_t origin[3] = { (sector[0] * 4 + lx) * BRICK_VOX, by * BRICK_VOX, (sector[2] * 4 + lz) * BRICK_VOX };
				const int32_t hi[3] = { origin[0] + BRICK_VOX, origin[1] + BRICK_VOX, origin[2] + BRICK_VOX };
				which.clear();
				ops.touching(0, r.level, origin, hi, which);
				Value u = 0;
				const NodeKind k = gen_.classify_brick(col, by, u);
				if (k == NodeKind::Mixed) {
					gen_.fill_brick(col, by, dense);
				} else {
					std::fill(dense, dense + BRICK_VOXELS, k == NodeKind::Uniform ? u : Value(0));
				}
				if (!which.empty()) {
					apply_ops_brick(ops, which, r.level, origin, dense);
				}
				r.world->write_brick(slot, bi, dense);
			}
		}
	}
}

} // namespace vox
