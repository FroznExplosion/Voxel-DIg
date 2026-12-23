// Engine-agnostic. NO Godot headers here.
//
// The simulation region (Docs/BackendPlan.md B6, SystemDesign.md 2.2): full-detail (level-0)
// occupancy of a box of sectors around the camera, 192 m across by default, on the CPU only. Ring 0
// (51 m) is what is drawn and edited in place; the region reaches four times further for what needs
// the real voxels but not their colours: collision for the player and falling bodies, aiming,
// and later water. Sectors are worked out from the generator and the edit log on its own workers
// (the same maths as core/far_terrain, which keeps serving past the region), nearest columns first,
// and kept compact: per brick empty, full, or its bits (512 bytes). An op makes the sectors it
// touches be worked out again from the new log; until then they are not served (the caller falls
// back to ring 0 or far sectors), so nothing stale is read.
#pragma once

#include "core/edit_ops.h"
#include "core/occupancy.h"
#include "core/rings.h"
#include "core/terrain_gen.h"

#include <memory>
#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace vox {

class SimRegion {
public:
	// `sectors_xz` across, `sectors_y` high, around the camera.
	SimRegion(const TerrainGen &gen, int sectors_xz, int sectors_y, int threads = 2);
	~SimRegion();

	// Main thread, once a frame: follow the camera (level-0 voxels), take finished sectors (within
	// `budget_ms`), and send sectors new ops touch to be worked out again. Sectors rebuilt for an op
	// are appended to `changed` when they come back (their collision must be rebuilt).
	void update(const double cam[3], const std::shared_ptr<const EditList> &ops, double budget_ms, std::vector<IVec3s> &changed);
	// The sector's occupancy when the region holds it, current. Main thread.
	bool get(const IVec3s &sector, SectorOccupancy &out) const;
	// The same from any thread (island detection on a worker, B8), when the region has seen at least
	// the first `ops_needed` ops of the log (else a sector may not yet show one of them).
	bool get_current(const IVec3s &sector, size_t ops_needed, SectorOccupancy &out) const;
	// Is level-0 voxel (x, y, z) solid; false when the region does not hold it (`held` says which).
	bool solid(int32_t x, int32_t y, int32_t z, bool &held) const;
	// The first solid voxel along a ray inside the region (level-0 voxel units). False when it leaves
	// the region or meets a sector not held (`left` then: where the walk stopped, in voxels).
	bool raycast(const double origin[3], const double dir[3], double max_dist, int32_t hit[3], int32_t before[3], double &left) const;

	struct Stats {
		int sectors[3] = { 0, 0, 0 };
		uint32_t held = 0;          // sectors current
		uint32_t building = 0;      // sectors waiting for a worker
		bool ready = false;         // every sector of the window held
		uint64_t heap_bytes = 0;    // brick bits held
		uint64_t built_total = 0;
		double build_ms_last = 0;   // one column job
	};
	Stats stats() const;

private:
	struct Bits {
		uint64_t empty = 0, full = 0;  // per brick (bit = brick index lx + 4 ly + 16 lz)
		std::vector<uint64_t> words;   // 64 per mixed brick, in brick order: rows (y, z) of 16 bits
	};
	struct Slot {
		IVec3s sector;
		uint32_t stamp = 0;     // bumped whenever its contents must be worked out again
		uint8_t state = 0;      // 0 none, 1 building, 2 held
		bool edited = false;    // rebuilt for an op: report it when it comes back
		std::shared_ptr<const Bits> bits;  // never changed once made: workers may hold it
	};
	struct Result {
		uint32_t slot, stamp;
		IVec3s sector;
		std::shared_ptr<const Bits> bits;
	};
	// Slots (state, sector, bits) and ops_seen_ change on the main thread under data_mutex_; the
	// main thread reads them without it, other threads with it (get_current).
	mutable std::mutex data_mutex_;
	const TerrainGen gen_;  // a copy: the workers may outlast the rings it came from
	int dims_[3];
	IVec3s lo_;                 // the window's low sector
	bool started_ = false;
	std::vector<Slot> slots_;
	std::unique_ptr<JobPool> pool_;
	mutable std::mutex mutex_;
	std::vector<Result> results_;
	std::shared_ptr<const EditList> ops_;
	size_t ops_seen_ = 0;
	uint64_t built_total_ = 0;
	double build_ms_last_ = 0;
	// Sectors waiting to be sent, by column (x, z): a few columns a frame, nearest first (a jump
	// rebuilds the whole region; sending it at once took ~15 ms of the main thread).
	std::unordered_map<uint64_t, std::vector<IVec3s>> pending_;
	std::unordered_set<uint64_t> edited_;  // those of them an op touched: they go first
	static constexpr size_t COLUMNS_PER_FRAME = 128;

	uint32_t slot_of(const IVec3s &s) const;
	bool in_window(const IVec3s &s) const;
	// Send up to COLUMNS_PER_FRAME pending columns to the workers, nearest the camera first.
	void schedule(const IVec3s &cam);
	static void compress(const SectorOccupancy &occ, Bits &out);
	static void decompress(const Bits &b, SectorOccupancy &out);
};

} // namespace vox
