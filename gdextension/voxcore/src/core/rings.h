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

#include "core/body_grid.h"
#include "core/edit_ops.h"
#include "core/gpu_layout.h"
#include "core/islands.h"
#include "core/terrain_gen.h"
#include "core/worker_lock.h"
#include "core/world.h"

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace vox {

constexpr int RING_SECTORS = 16;  // per axis
constexpr int MAX_RINGS = 12;
constexpr int NEAR_SECTORS = 3;  // Stats::rings_near

// A small pool of worker threads (below normal OS priority, so the main and render threads win).
// Jobs run lowest priority value first, FIFO within a priority. Results are posted by the jobs.
class JobPool {
public:
	static constexpr int PRIORITIES = 16;
	// lowest: the threads run below the other pools' (the simulation region yields to the rings).
	explicit JobPool(int threads, bool lowest = false);
	~JobPool();
	void push(int priority, std::function<void()> job);
	size_t pending() const;
	// From each thread's next job on.
	void set_lowest(bool lowest) { lowest_ = lowest; }

private:
	std::atomic<bool> lowest_{ false };
	std::vector<std::thread> threads_;
	mutable std::mutex mutex_;
	std::condition_variable cv_;
	std::deque<std::function<void()>> jobs_[PRIORITIES];
	size_t queued_ = 0;
	bool stop_ = false;
	std::atomic<int> running_{ 0 };
};

// A fork-join team for data-parallel loops (the water's pipes, Docs/WaterPlan.md section 12): `run`
// splits [0, n) into chunks that the calling thread and the helpers take in turn, and returns when all
// are done. The helpers sleep between runs and run below normal OS priority, as the pools'. Results
// must not depend on which thread takes which chunk.
class WorkerTeam {
public:
	explicit WorkerTeam(int threads);  // threads in all, the caller included (helpers: threads - 1)
	~WorkerTeam();
	int size() const { return int(threads_.size()) + 1; }
	void run(size_t n, size_t chunk, const std::function<void(size_t, size_t)> &fn);

private:
	void work();
	std::vector<std::thread> threads_;
	std::mutex mutex_;
	std::condition_variable start_cv_, done_cv_;
	const std::function<void(size_t, size_t)> *fn_ = nullptr;
	size_t n_ = 0, chunk_ = 1;
	std::atomic<size_t> next_{ 0 };
	int busy_ = 0;
	uint64_t gen_ = 0;
	bool stop_ = false;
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
	bool edit = false;  // regenerated for an edit op: not part of a move (jobs_left untouched)
};

class RingSet {
public:
	// Rings >= gpu_from_ring are generated on the GPU: their Worlds stay empty and their sectors go
	// to a queue (take_gpu_jobs) instead of the workers. gpu_from_ring >= rings: all on the CPU.
	RingSet(int rings, uint32_t seed, int threads, int gpu_from_ring = MAX_RINGS);
	// Caves in ring 1 (TerrainGen::set_cave_max_level). Before the first set_camera only.
	void set_cave_max_level(int level) { gen_.set_cave_max_level(level); }
	int cave_max_level() const { return gen_.cave_max_level(); }
	// The planet (Docs/PlanetPlan.md sections 5, 12): the rings are a chart's grid. Before the first
	// set_camera only.
	void set_planet_chart(const float q[4]) { gen_.set_planet_chart(q); }
	bool is_planet() const { return gen_.is_planet(); }
	~RingSet();

	int ring_count() const { return int(rings_.size()); }
	// Being built out of sight (the next area's): the workers yield to those of the rings in play.
	void set_background(bool on) { pool_->set_lowest(on); }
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
		uint64_t restarts = 0;  // rings built anew: the camera had left them
		double gen_ms_total = 0;   // worker time spent generating
		int rings_ready = 0;       // rings with a full render window (wherever the camera is)
		int rings_built = 0;       // rings that have been whole at least once
		int rings_near = 0;        // rings drawn at least NEAR_SECTORS past the camera's sector, every way
		uint32_t near_mask = 0;  // bit r: ring r is one of them
		int rings_centred = 0;     // within a sector of the camera's (in flight they are ahead of it: aim_sector)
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

	// Terrain edits (Docs/EditPlan.md). Main thread. The op joins the log; every stored sector of a
	// CPU ring it touches is queued (ring by ring, in log order) and applied in place within
	// `budget_ms` now, the rest by apply_pending in later frames (Docs/BackendPlan.md B1: a big op
	// is spread over frames). Ring 0 sectors it changes are reported to the collision like
	// regenerated ones; sectors generated later apply it while they are built. Returns the ms spent.
	double add_edit(const EditOp &op, double budget_ms = 2.0);
	// Pieces' ops added since the last take (pieces cut loose, bodies written back), while on: the planet
	// plays them into the next area's rings (Docs/PlanetPlan.md section 17).
	void set_mask_journal(bool on) { journal_on_ = on; }
	void take_mask_journal(std::vector<EditOp> &out) { out.swap(journal_); journal_.clear(); }
	// Apply queued sector edits for up to `budget_ms` (ring 0 first; at least one). Returns the ms.
	double apply_pending(double budget_ms);
	// Every op before this log index is applied to ring 0 (island detection waits for it).
	size_t ring0_applied() const;
	// Sector edits still queued (all CPU rings).
	size_t edits_queued() const;
	const EditLog &edits() const { return edits_; }
	// Replace the log with a saved one. Only before the rings start (the first set_camera): sectors
	// already built keep what they had.
	bool load_edits(const uint8_t *data, size_t size) { return edits_.load(data, size); }
	// The log it starts with. Before the first set_camera().
	void set_edits(EditLog &&log) { edits_ = std::move(log); }
	// The first solid voxel of ring 0 along a ray (level-0 voxel units: origin, direction, at most
	// `max_dist` voxels), inside ring 0's render window. `hit` is that voxel, `before` the air voxel
	// the ray came from. Main thread (reads ring 0's World).
	bool raycast(const double origin[3], const double dir[3], double max_dist, int32_t hit[3], int32_t before[3]) const;
	// Ring 0's voxel (level 0): 1 solid, 0 open, -1 outside ring 0's render window. Main thread.
	int ring0_solid(const int32_t v[3]) const;

	// Islands (Docs/IslandPlan.md): a piece an op cut loose (it no longer reaches the ground), and its voxels.
	struct Detached {
		Island shape;
		std::shared_ptr<const BodyGrid> grid;
	};
	// Does ring 0 hold the op's region (its bounds and one sector around, in the render window)?
	bool op_in_ring0(const EditOp &op) const;
	// Look for the islands of an op that may cut terrain loose (a carve), on a worker, from the generator and
	// the log (core/far_terrain), as FarSectors wakes sectors for collision. Main thread.
	void detach_islands_far(const EditOp &op, const IslandLimits &limits = IslandLimits());
	// Count what a carve about to be added takes, by material, on a worker (core/far_terrain.h count_dig). Main thread.
	void count_dig(const EditOp &op);
	// What the counts finished since the last call came to, added up; false when none has.
	bool take_dug(std::array<uint64_t, 256> &out);
	// The same of fills: the voxels they made, under their own material, and the ground that was there and is theirs now.
	bool take_filled(std::array<uint64_t, 256> &made, std::array<uint64_t, 256> &took);
	// The ore left in the deposits within `radius` metres of world point `p`, counted deposit by deposit on the workers, the
	// log as it is now: what is there, not what the generator put there. How many are looked at. Planet only. Main thread.
	struct OreFound {
		double at[3];
		double radius;
		uint32_t material;
		uint64_t voxels;
	};
	int scan_ore(const PlanetFace &chart, const double p[3], double radius);
	void take_ore(std::vector<OreFound> &out);  // those counted since the last call; a deposit with nothing left is left out
	int ore_scanning() const { return ore_scanning_.load(); }  // deposits not counted yet
	int digs_counting() const { return digs_counting_.load(); }  // jobs: on the workers, or finished and not taken
	double dig_count_ms() const { std::lock_guard<std::mutex> lock(results_mutex_); return dig_ms_; }  // of the workers, all digs so far
	// Finished far detections: each piece leaves the world (one carve op, every ring) and is appended to `out`.
	// A detection whose pieces a later op touches is run again. Main thread.
	void take_far_islands(std::vector<Detached> &out);
	// A renderer draws the bodies (off by default): a found piece then leaves the world only once its grid is
	// on the GPU (BodyGrid::gpu), so it is never missing from the picture. offered_grids: those to send.
	// Something else for the workers (the rings' builds first). Not run any more once these rings go.
	void run(std::function<void()> job) { pool_->push(1, std::move(job)); }
	void set_drawn(bool on) { drawn_ = on; }
	// Every edit is in the rings and sent or handed out to be generated on the GPU (moves of the rings: ring 0's count too).
	bool edits_sent() const;
	// How many more bodies there may be: a cut into more than max_islands pieces waits with the rest until there is
	// room for as many again. Told once a frame, when the pieces that came out are bodies.
	void set_body_room(int n) { body_room_ = n; }
	// Pieces found and still in the world (waiting for the renderer or for room), each with the op that takes it out:
	// for a save. Not those the world changed under since: they are being looked for again.
	void waiting_pieces(std::vector<std::pair<const Detached *, const EditOp *>> &out) const;
	void offered_grids(std::vector<std::shared_ptr<const BodyGrid>> &out) const;
	int far_islands_pending() const { return far_pending_.load(); }

	// Pieces that could not leave the world (Docs/Handoff-BigPieces.md step 1). Each is counted once, however
	// often the ground around it is dug.
	struct Refused {
		uint64_t size_total = 0;        // over IslandLimits (voxels or extent): they hang
		uint32_t size_voxels_max = 0;   // the biggest of them
		uint64_t count_total = 0;       // cuts that left more than max_islands pieces: the rest hang
		uint64_t room_total = 0;        // no room in the log when they were found
		uint64_t room_never_total = 0;  // ... of them, those bigger than all the room: they hang
		int room_waiting = 0;           // kept: looked for again once there is room
		uint64_t pool_total = 0;        // no room in the objects pass's pool when they were found
		uint64_t pool_never_total = 0;  // ... of them, those bigger than all of it: they hang
		int pool_waiting = 0;           // kept: they fall once it has room
		double look_ms_last = 0;        // worker ms of the last look for pieces over the limits
		double look_fetch_ms_last = 0;  // ... of it, reading sectors
		uint32_t look_sectors_last = 0;
		uint64_t looks = 0;
	};
	Refused refused() const;
	int looks_pending() const { return looks_pending_; }  // running, or found and not counted yet
	// uints of pieces' ops the log may hold (EditLog::piece_uints; the GPU's room by default; probes make it
	// smaller).
	uint64_t log_room() const { return log_room_; }
	// The biggest grid the objects pass can hold (probes make it small).
	void set_pool_room(uint64_t uints) { pool_room_ = std::min<uint64_t>(uints, OBJECT_POOL_UINTS); }
	void set_log_room(uint64_t uints) { log_room_ = std::min<uint64_t>(uints, GEN_PIECE_UINTS); }
	// Something of `uints` was refused for lack of room: a compaction would make some.
	void ask_for_room(uint64_t uints);
	bool wants_compaction() const { return room_asked_; }
	// A piece's op the log had no room for, into the journal alone (these rings are being left). False when it is off.
	bool journal_only(const EditOp &op);
	// Where a detection worker may read a sector instead of generating it (the simulation region,
	// B8): true and `out` when it has the sector as of the first `ops_needed` ops. Any thread.
	using RegionFetch = std::function<bool(const IVec3s &sector, size_t ops_needed, SectorOccupancy &out)>;
	void set_region_fetch(RegionFetch f) { region_fetch_ = std::move(f); }

	// Log compaction (Docs/BackendPlan.md B4): ops [0, n) (n = the log's size now) are turned, on a
	// worker, into one Delta op (the voxels they changed); land_compaction puts it in the log in their
	// place once no queued sector edit still needs them. `max_uints`: the most data the Delta may have
	// (the GPU's room). False when one is already running or there is nothing new to compact.
	bool start_compaction(size_t max_uints);
	bool compacting() const { return compacting_.load(); }
	// The built Delta (null while building or when none): the GPU uploads it before landing.
	std::shared_ptr<const EditDelta> compaction_delta() const;
	// Replace ops [0, n) with the Delta (EditLog::compact); the CPU rings >= 1 regenerate the sectors
	// it and the ops it replaced touch (their coarse voxels follow the Delta's sampling now), the GPU
	// rings queue them. False while a queued sector edit still uses an op below n (try next frame),
	// or with no result yet. A build that did not fit is dropped here (true, nothing changed).
	bool land_compaction();
	struct CompactionStats {
		uint64_t done = 0, failed = 0;
		double ms_last = 0;          // the worker's build
		uint32_t bricks_last = 0;    // bricks in the last Delta
		size_t base = 0;             // the log's first live op
	};
	CompactionStats compaction_stats() const;
	// Sectors island detection read from the region / generated (B8).
	uint64_t detect_sectors_from_region() const { return fetch_region_.load(); }
	uint64_t detect_sectors_generated() const { return fetch_generated_.load(); }
	IslandResult last_island_result() const { return last_islands_; }

private:
	struct Build {
		int ring;
		uint64_t move_id;
		size_t ops_seen = 0;  // edit ops applied while building (the log's size when scheduled)
		IVec3s sector;  // absolute
		SectorBuild build;
	};
	struct Ring {
		int level;
		std::unique_ptr<World> world;
		IVec3s storage_lo;   // absolute sector coords of the stored cube [lo, lo+16)
		IVec3s render_lo, render_hi;
		bool started = false;
		bool built = false;  // whole at least once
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
	void evict_columns(int ring, int axis, int32_t from, int32_t n);
	std::atomic<int> digs_counting_{ 0 };
	static constexpr int DIG_JOB_LAYERS = 8;  // of bricks: a big dig is counted by several workers
	double dig_ms_ = 0;                // under results_mutex_
	std::array<uint64_t, 256> dug_{};  // under results_mutex_
	int dug_n_ = 0;                    // ... digs in it
	std::array<uint64_t, 256> filled_{}, filled_took_{};  // under results_mutex_
	int filled_n_ = 0;
	std::vector<OreFound> ore_found_;  // under results_mutex_
	std::atomic<int> ore_scanning_{ 0 };
	std::unique_ptr<JobPool> pool_;
	mutable std::mutex results_mutex_;
	std::vector<std::unique_ptr<Build>> results_;
	std::vector<WindowChange> window_changes_;
	int gpu_from_ = MAX_RINGS;
	std::vector<GpuSectorJob> gpu_queue_;
	std::unordered_set<uint64_t> gpu_edit_pending_;  // sectors with an edit job queued, not yet taken
	size_t gpu_head_ = 0;
	bool track_commits_ = false;
	std::vector<IVec3s> committed_ring0_;
	double cam_[3] = { 0, 0, 0 };
	// Where the camera is going (level-0 voxels a second, smoothed), and for how many calls it has stood still.
	double cam_vel_[3] = { 0, 0, 0 };
	int64_t cam_ns_ = 0;
	int still_ = 0;
	static constexpr int STILL_CALLS = 4;
	static constexpr double LEAD_S = 0.5;
	static constexpr double LEAD_SECTORS = 3.0;
	// Ring 0 in a fast flight (Docs/PlanetPlan.md section 26): only the ground on the way, not 25 m to its sides as well.
	bool narrow_ = false;
	static constexpr double NARROW_FROM = 35.0 / VOXEL_SIZE_M, NARROW_UNTIL = 25.0 / VOXEL_SIZE_M;  // voxels a second
	std::atomic<uint64_t> gen_ns_{ 0 };
	uint64_t committed_ = 0, moves_ = 0, restarts_ = 0;

	void start_ring(Ring &r, const IVec3s &centre);
	void start_box(Ring &r, const IVec3s &lo, const IVec3s &hi);  // empty, then [lo, hi) built
	void try_move(Ring &r);
	// Is what the ring draws the whole of its cube (but for the layers of a move)?
	static bool whole(const Ring &r);
	// Towards the box it should draw (flight_box, or the whole cube around aim_sector): the layers missing on one side.
	void try_reshape(Ring &r);
	void flight_box(const Ring &r, IVec3s &lo, IVec3s &hi) const;
	void evict_outside(int ring, const IVec3s &lo, const IVec3s &hi);
	// Left so far behind that nothing it holds would be kept: built anew around the camera, once the move or build
	// it is at is done (else a flight faster than the builds would throw each away and never have a ring).
	bool left_behind(const Ring &r) const;
	void restart_ring(Ring &r);
	// Schedule the sector columns (or layers) of a slab: sectors with coordinates [from, from + n) on `axis`.
	void schedule_slab(Ring &r, int axis, int32_t from, int32_t n);
	void schedule_box(Ring &r, const IVec3s &lo, const IVec3s &hi);  // jobs_left with it
	void schedule_column(Ring &r, int32_t sx, int32_t sz, int32_t y_lo, int32_t y_hi);
	IVec3s camera_sector(const Ring &r) const;
	// The sector a ring is moved to be centred on: the camera's, or up to LEAD_SECTORS ahead of it in flight.
	IVec3s aim_sector(const Ring &r) const;
	EditLog edits_;
	IslandResult last_islands_;
	struct PendingApply {
		IVec3s sector;  // absolute
		uint32_t op;    // index into the log
		bool regen = false;  // regenerate the sector's bricks from the generator and the log (B4)
	};
	// Log compaction (B4).
	struct Compaction;
	std::unique_ptr<Compaction> compaction_;      // built, waiting to land (under results_mutex_)
	std::atomic<bool> compacting_{ false };       // a build is running or waiting
	size_t compact_n_ = 0;                        // the ops it replaces: [0, n)
	uint64_t compactions_ = 0, compactions_failed_ = 0;
	double compact_ms_last_ = 0;
	uint32_t compact_bricks_last_ = 0;
	void regen_in_place(Ring &r, const IVec3s &sector, const EditList &ops);
	std::vector<std::deque<PendingApply>> apply_queue_;  // per ring, log order
	// Where a detection reads its sectors, each once (the look after it reads them again).
	struct DetectSource;
	struct FarDetect {
		EditOp op;
		IslandLimits limits;
		size_t ops_seen = 0;  // the log's size the detection read
		std::vector<Detached> found;
		std::vector<EditOp> carves;  // ... and the op that takes each out of the world
		IslandResult result;
		bool again = false;  // looked for before and refused: not counted again
		std::shared_ptr<DetectSource> look;  // something counted as ground: to be looked at (start_look)
		int waited = 0;      // calls it has waited for the renderer
		int out = 0;         // pieces of it that left the world
		bool taken = false;  // its result counted; `found` is what is left of it
		bool idle = false;   // ... which waits for the pool, and is not in far_pending_ any more
	};
	std::vector<std::unique_ptr<FarDetect>> offered_;  // done, their pieces not all out of the world yet
	bool drawn_ = false;
	int body_room_ = INT32_MAX;
	static constexpr int DRAWN_WAIT = 120;
	bool take_offered(FarDetect &d, std::vector<Detached> &out);
	// A piece as far as counting it goes.
	struct PieceBox {
		int32_t lo[3], hi[3];
		uint32_t voxels = 0;
	};
	// Pieces refused for lack of room in the log: their cut is looked at again when the smallest fits.
	struct NoRoom {
		EditOp op;
		IslandLimits limits;
		uint64_t uints = 0;  // the smallest's
		std::vector<PieceBox> pieces;
	};
	std::vector<NoRoom> no_room_;
	std::vector<PieceBox> hanging_;     // too big, counted already (the last HANGING_KEPT)
	static constexpr size_t HANGING_KEPT = 64;
	std::vector<PieceBox> undrawable_;  // bigger than the objects pass's pool, likewise
	static bool note_hanging(std::vector<PieceBox> &list, const PieceBox &b);
	uint64_t pool_room_ = OBJECT_POOL_UINTS;
	std::vector<PieceBox> looked_;      // found by looks since the last take (under results_mutex_)
	IslandResult look_last_;            // under results_mutex_ (its islands dropped)
	uint64_t looks_ = 0;                // under results_mutex_: done
	uint64_t looks_counted_ = 0;        // ... whose finds are counted (main thread)
	int looks_pending_ = 0;             // main thread
	Refused refused_;
	uint64_t log_room_ = GEN_PIECE_UINTS;
	bool room_asked_ = false;
	void start_detect(const EditOp &op, const IslandLimits &limits, bool again);
	void start_look(const EditOp &op, const IslandLimits &limits, std::shared_ptr<DetectSource> source);
	void count_looked();
	std::vector<std::unique_ptr<FarDetect>> far_done_;  // under results_mutex_
	bool journal_on_ = false;
	std::vector<EditOp> journal_;
	std::atomic<int> far_pending_{ 0 };
	RegionFetch region_fetch_;
	std::atomic<uint64_t> fetch_region_{ 0 }, fetch_generated_{ 0 };
	// Per ring, while its queue is not empty: sectors committed from a build since, and the log size
	// then (the build has every op before it: queued entries of older ops are skipped).
	std::vector<std::unordered_map<uint64_t, uint32_t>> rebuilt_;
	static uint64_t sector_key(const IVec3s &s) {
		return (uint64_t(uint32_t(s[0]) & 0x1FFFFFu) << 42) | (uint64_t(uint32_t(s[1]) & 0x1FFFFFu) << 21) | uint64_t(uint32_t(s[2]) & 0x1FFFFFu);
	}
	// Apply ops (indices into `ops`) to the stored sector `sector` (absolute) of ring r in place.
	// Returns the bricks changed.
	int apply_edits_in_place(Ring &r, const IVec3s &sector, const EditList &ops, const std::vector<uint32_t> &which);
};

} // namespace vox
