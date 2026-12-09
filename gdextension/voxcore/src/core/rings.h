// Engine-agnostic. NO Godot headers here.
//
// The LOD rings (Docs/Phase1Plan.md; SystemDesign.md 4; PerfAndVisuals R10-R13): N cubes of 16^3
// sectors centred on the camera, ring i with voxels of 5 cm x 2^i, in toroidal slots. Each ring is a
// World of 16^3 slots; sector c (absolute, in ring-i sector units) lives in slot c mod 16.
//
// Ring updates never show stale data (decision 5): a ring has a RENDER window (what the march may
// use) apart from its storage. A move first shrinks the render window to drop the trailing slab,
// regenerates the slab into the freed slots on worker threads, then grows the window over it once
// the slab is committed and packed. Window changes are reported in order with the voxel data.
// Hysteresis (R13): a ring moves only when the camera is more than one sector past its centre.
// Nothing here waits on a worker (D4): poll() takes what is finished, within a time budget (D6).
#pragma once

#include "core/terrain_gen.h"
#include "core/world.h"

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>

namespace vox {

constexpr int RING_SECTORS = 16;  // per axis
constexpr int MAX_RINGS = 12;

// A small pool of worker threads (below normal OS priority, so the main and render threads win).
// Jobs run lowest priority value first, FIFO within a priority. Results are posted by the jobs.
class JobPool {
public:
	static constexpr int PRIORITIES = 16;
	explicit JobPool(int threads);
	~JobPool();
	void push(int priority, std::function<void()> job);
	size_t pending() const;

private:
	std::vector<std::thread> threads_;
	mutable std::mutex mutex_;
	std::condition_variable cv_;
	std::deque<std::function<void()>> jobs_[PRIORITIES];
	size_t queued_ = 0;
	bool stop_ = false;
	std::atomic<int> running_{ 0 };
};

struct IVec3s {
	int32_t v[3] = { 0, 0, 0 };
	int32_t &operator[](int i) { return v[i]; }
	int32_t operator[](int i) const { return v[i]; }
	bool operator==(const IVec3s &o) const { return v[0] == o.v[0] && v[1] == o.v[1] && v[2] == o.v[2]; }
};

// A sector the GPU generates (Docs/GpuGenPlan.md step 3): absolute sector of `ring`, and the bottom
// sector layer of the ring's storage when it was scheduled (for the column heights).
struct GpuSectorJob {
	int32_t ring;
	int32_t sx, sy, sz;
	int32_t storage_y_lo;
};

class RingSet {
public:
	// Rings >= gpu_from_ring are generated on the GPU: their Worlds stay empty and their sectors go
	// to a queue (take_gpu_jobs) instead of the workers. gpu_from_ring >= rings: all on the CPU.
	RingSet(int rings, uint32_t seed, int threads, int gpu_from_ring = MAX_RINGS);
	~RingSet();

	int ring_count() const { return int(rings_.size()); }
	World &world(int r) { return *rings_[r]->world; }
	const TerrainGen &generator() const { return gen_; }

	// The camera, in level-0 voxels (5 cm). Decides which rings move; schedules slab jobs.
	void set_camera(double x, double y, double z);
	// Commit finished sector builds, up to `budget_ms` of main-thread time. Returns how many.
	int poll(double budget_ms);

	// Render windows that changed since the last call, in order (ring, lo, hi), to send with the data.
	struct WindowChange {
		int ring;
		IVec3s lo, hi;
	};
	// A ring whose storage is complete for its current move and whose World has nothing left to
	// pack may grow its window: call after packing that ring.
	void after_pack(int ring);
	void take_window_changes(std::vector<WindowChange> &out);
	// Up to `max` queued GPU sector jobs, oldest first. A ring's window grows (after_pack) once every
	// job of its move has been taken: the caller sends them ahead of the window change.
	void take_gpu_jobs(size_t max, std::vector<GpuSectorJob> &out);
	size_t gpu_jobs_queued() const { return gpu_queue_.size() - gpu_head_; }
	int gpu_from_ring() const { return gpu_from_; }
	// The absolute sector layer at the bottom of ring r's storage (for the packer's heights).
	int32_t storage_y_lo(int r) const { return rings_[r]->storage_lo[1]; }

	struct Stats {
		int rings = 0;
		int jobs_pending = 0;      // worker jobs, and GPU sector jobs not yet taken
		int builds_waiting = 0;   // built, not yet committed
		uint64_t sectors_committed = 0;
		uint64_t moves = 0;
		double gen_ms_total = 0;   // worker time spent generating
		int rings_ready = 0;       // rings with a full render window
	};
	Stats stats() const;
	// The occupancy of absolute sector `sector` of ring r, when it is inside the ring's render window
	// (committed, current). False when it is not available yet. Main thread (the World's owner).
	bool sector_occupancy(int r, const IVec3s &sector, SectorOccupancy &out) const;
	// Absolute sectors of ring 0 committed since the last call (new or regenerated data), for the
	// terrain collision to rebuild. Recorded only while tracking is on.
	void set_commit_tracking(bool on) { track_commits_ = on; }
	void take_committed(std::vector<IVec3s> &out) { out.insert(out.end(), committed_ring0_.begin(), committed_ring0_.end()); committed_ring0_.clear(); }
	IVec3s render_lo(int r) const { return rings_[r]->render_lo; }
	IVec3s render_hi(int r) const { return rings_[r]->render_hi; }

private:
	struct Build {
		int ring;
		uint64_t move_id;
		IVec3s sector;  // absolute
		SectorBuild build;
	};
	struct Ring {
		int level;
		std::unique_ptr<World> world;
		IVec3s storage_lo;   // absolute sector coords of the stored cube [lo, lo+16)
		IVec3s render_lo, render_hi;
		bool started = false;
		// The move in progress: which slab, how many sector columns still to come.
		uint64_t move_id = 0;
		int jobs_left = 0;
		bool grow_pending = false;
		IVec3s grow_lo, grow_hi;  // the window to grow to when the move completes
	};

	TerrainGen gen_;
	std::vector<std::unique_ptr<Ring>> rings_;
	// Heights of each sector column's 16 brick columns, per ring, kept while the column is in the
	// ring: a vertical move regenerates one sector layer of every column and reuses them.
	struct ColumnHeights {
		TerrainGen::BrickColumn cols[16];
		int32_t hmax;
	};
	std::mutex cache_mutex_;
	std::vector<std::unordered_map<uint64_t, std::shared_ptr<const ColumnHeights>>> cache_;
	std::shared_ptr<const ColumnHeights> column_heights(int ring, int32_t sx, int32_t sz);
	void evict_columns(int ring, int axis, int32_t fixed);
	std::unique_ptr<JobPool> pool_;
	mutable std::mutex results_mutex_;
	std::vector<std::unique_ptr<Build>> results_;
	std::vector<WindowChange> window_changes_;
	int gpu_from_ = MAX_RINGS;
	std::vector<GpuSectorJob> gpu_queue_;
	size_t gpu_head_ = 0;
	bool track_commits_ = false;
	std::vector<IVec3s> committed_ring0_;
	double cam_[3] = { 0, 0, 0 };
	std::atomic<uint64_t> gen_ns_{ 0 };
	uint64_t committed_ = 0, moves_ = 0;

	void start_ring(Ring &r, const IVec3s &centre);
	void try_move(Ring &r);
	// Schedule the sector columns (or layers) of a slab: sectors with coordinate `fixed` on `axis`.
	void schedule_slab(Ring &r, int axis, int32_t fixed);
	void schedule_all(Ring &r);
	void schedule_column(Ring &r, int32_t sx, int32_t sz, int32_t y_lo, int32_t y_hi);
	IVec3s camera_sector(const Ring &r) const;
};

} // namespace vox
