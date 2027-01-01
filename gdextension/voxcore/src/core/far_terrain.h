// Engine-agnostic. NO Godot headers here.
//
// Full-resolution terrain where ring 0 does not reach (Status.md 2026-12-12): the world is the generator
// plus the edit log everywhere, so any level-0 sector can be worked out again on the CPU.
//
//   - FarSectors: level-0 occupancy of sectors outside ring 0, generated on a worker when first
//     asked ("waking" a sector) and cached (LRU, at most `max_sectors`). Collision reads it where ring
//     0 has nothing, so a falling piece lands on far terrain instead of falling through it. New ops in
//     the log drop the cached sectors they touch and report them, so their collision is rebuilt.
//   - far_raycast: the first solid level-0 voxel along a ray at any distance, from the generator and
//     the ops (a coarse walk over the height field and the Fill ops' boxes, then a voxel walk where
//     the ray may be in the ground). For aiming edits past ring 0.
#pragma once

#include "core/edit_ops.h"
#include "core/occupancy.h"
#include "core/rings.h"
#include "core/terrain_gen.h"

#include <array>
#include <cstdint>
#include <list>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace vox {

// Level-0 occupancy of one sector: generator + every op in `ops` touching it. Any thread.
void generate_sector_occupancy(const TerrainGen &gen, const EditList *ops, const IVec3s &sector, SectorOccupancy &out);
// The same with the sector column's 16 level-0 brick columns already made (a column of sectors).
void generate_sector_occupancy(const TerrainGen &gen, const EditList *ops, const IVec3s &sector, const TerrainGen::BrickColumn cols[16],
		SectorOccupancy &out);

// A level-0 voxel: generator + ops (in order). Any thread.
Value world_voxel(const TerrainGen &gen, const EditList *ops, int32_t x, int32_t y, int32_t z);
// Level-0 brick (bx, by, bz) from the generator and the log: 16^3 values (dense_index order). Much
// cheaper per voxel than world_voxel (one height column per brick).
void generate_brick_values(const TerrainGen &gen, const EditList *ops, int32_t bx, int32_t by, int32_t bz, Value *dense);

// What a carve takes (Docs/PlanetPlan.md section 24): the solid level-0 voxels inside `op`, by material, in the world
// the generator and `before` (the log up to it) make. The same wherever it is and whatever the rings hold. A worker job.
using DigCount = std::array<uint64_t, 256>;
// A fill takes too: what was ground inside it is its material now. `made` (fills only): every voxel inside it, under its
// own material.
// Of the op's layers of bricks (z, from its lowest on) only [first, end).
void count_dig(const TerrainGen &gen, const EditList *before, const EditOp &op, int first, int end, DigCount &out, DigCount *made = nullptr);
int dig_layers(const EditOp &op);

// Log compaction (Docs/BackendPlan.md B4): one Delta op equal, at level 0, to ops [0, n) of `ops`
// over the generator (the level-0 voxels they leave different from it, with their values). A worker
// job. False when its data would pass `max_uints` (it is not made then).
struct DeltaBuild {
	EditOp op;
	uint32_t bricks_seen = 0;   // level-0 bricks the ops touch
	uint32_t bricks_kept = 0;   // ... that differ from the generator
	double ms = 0;
};
bool build_delta(const TerrainGen &gen, const EditList &ops, size_t n, size_t max_uints, DeltaBuild &out);

// The first solid level-0 voxel along the ray (level-0 voxel units: origin, unit-length direction or
// not, at most `max_dist` voxels). `hit` is that voxel, `before` the open one the ray came from.
bool far_raycast(const TerrainGen &gen, const EditList *ops, const double origin[3], const double dir[3], double max_dist,
		int32_t hit[3], int32_t before[3]);

// The planet's ray (Docs/PlanetPlan.md section 14): straight in the world, a curve in the rings' grid.
// Followed in short pieces, each between two points of the ray mapped to `chart`'s grid (a 4 m piece
// is under 0.03 voxel off the curve): through ring 0's voxels while inside its window, then through
// the generator and the ops as far_raycast does. `origin` in world metres, `dir` of unit length,
// `max_m` metres. `far`: the hit is past ring 0. Main thread (reads ring 0).
bool planet_raycast(const RingSet &set, const EditList *ops, const PlanetFace &chart, const double origin[3], const double dir[3],
		double max_m, int32_t hit[3], int32_t before[3], bool &far);

class FarSectors {
public:
	FarSectors(const TerrainGen &gen, int threads = 1, size_t max_sectors = 256);
	~FarSectors();

	// The sector's occupancy if it has been generated against the current log; otherwise false, and
	// its generation is queued (once). Main thread (thread-safe).
	bool get(const IVec3s &sector, SectorOccupancy &out);
	// Main thread, once a frame: drop cached sectors that ops added since the last call touch, and
	// append them to `changed` (their collision must be rebuilt). `ops` is the log's snapshot.
	void update(const std::shared_ptr<const EditList> &ops, std::vector<IVec3s> &changed);

	struct Stats {
		size_t cached = 0, queued = 0;
		uint64_t generated_total = 0;
		double gen_ms_last = 0;
	};
	Stats stats() const;

private:
	struct Key {
		size_t operator()(const IVec3s &s) const {
			return size_t(uint32_t(s[0]) * 73856093u ^ uint32_t(s[1]) * 19349663u ^ uint32_t(s[2]) * 83492791u);
		}
	};
	struct Entry {
		std::unique_ptr<SectorOccupancy> occ;
		uint64_t epoch = 0;  // the log epoch it was made against
		std::list<IVec3s>::iterator lru;
	};
	const TerrainGen gen_;  // a copy: the workers may outlast the rings it came from
	std::unique_ptr<JobPool> pool_;
	mutable std::mutex mutex_;
	std::unordered_map<IVec3s, Entry, Key> cache_;
	std::list<IVec3s> lru_;  // front: most recently used
	std::unordered_set<IVec3s, Key> queued_;
	std::shared_ptr<const EditList> ops_;
	size_t ops_seen_ = 0;
	uint64_t epoch_ = 0;     // bumped when an op drops sectors (a job made before it is stale)
	size_t max_sectors_;
	Stats stats_;
};

} // namespace vox
