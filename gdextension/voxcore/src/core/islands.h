// Engine-agnostic. NO Godot headers here.
//
// Island detection (Docs/IslandPlan.md step 1, SystemDesign 9 step 3, PerfAndVisuals S3 and D7): which
// solid voxels near an edit no longer connect to the ground. A bounded flood fill over sector
// occupancy rows (64 voxels along x per uint64): runs along x spread with bit operations, rows pass
// their bits to the four rows beside them (y +- 1, z +- 1), and x neighbours across sector edges.
// A component that grows past a voxel budget or a box limit, or reaches a sector the source cannot
// give (outside ring 0), is anchored: the fill stops there. What stays under the bounds is an island.
//
// Units: absolute level-0 voxels (5 cm); sectors are 64 voxels.
#pragma once

#include "core/occupancy.h"

#include <cstdint>
#include <functional>
#include <memory>
#include <unordered_map>
#include <vector>

namespace vox {

struct IVec3s;  // core/rings.h

struct IslandLimits {
	uint32_t max_voxels = 1u << 24;  // 16.8 M: bigger components count as anchored
	int32_t max_extent = 1024;       // voxels (51.2 m) along any axis
	uint32_t max_islands = 16;       // per detection: the rest is looked for once these are out (core/rings take_offered)
	bool shapes = true;              // false: only their boxes and counts
};

// A second look at what the limits called anchored (Docs/Handoff-BigPieces.md step 1), only to say when a
// piece hangs because it is too big: ground passes these too, within a fraction of a ms.
inline IslandLimits look_limits() {
	IslandLimits l;
	l.max_voxels = 1u << 26;
	l.max_extent = 2048;
	l.max_islands = 64;
	l.shapes = false;
	return l;
}

// One island: its box [lo, hi) in absolute level-0 voxels and its occupancy as rows over that box,
// row (y, z) at (z - lo.z) * (hi.y - lo.y) + (y - lo.y), words_per_row uint64 per row (bit x - lo.x).
struct Island {
	int32_t lo[3] = { 0, 0, 0 };
	int32_t hi[3] = { 0, 0, 0 };
	uint32_t voxels = 0;
	uint32_t words_per_row = 0;
	std::vector<uint64_t> bits;
	bool test(int32_t x, int32_t y, int32_t z) const;
	void set(int32_t x, int32_t y, int32_t z);
};

struct IslandResult {
	std::vector<Island> islands;
	uint32_t components = 0;     // components seeded (islands + anchored)
	uint32_t anchored = 0;
	bool cut_short = false;      // stopped at max_islands: there may be more
	uint64_t voxels_visited = 0; // the fill's work
	uint32_t sectors_read = 0;   // occupancy snapshots taken
	double ms = 0;               // all of it, fetches included
	double fetch_ms = 0;         // in `fetch`
};

// Gives a sector's occupancy (absolute sector coords); false when it is not available.
using OccupancyFetch = std::function<bool(const IVec3s &sector, SectorOccupancy &out)>;

// Find the islands among the solid voxels of the box [lo, hi) (absolute level-0 voxels; pass an
// edit's bounds grown by one voxel). Main thread or a worker, as `fetch` allows.
IslandResult find_islands(const OccupancyFetch &fetch, const int32_t lo[3], const int32_t hi[3], const IslandLimits &limits = IslandLimits());

} // namespace vox

namespace vox {
// For probes: synthetic scenes (0 an undercut pillar, 1 the same pillar held by a beam to a second
// one, 2 a floating box across sector edges, 3 a floating slab past the voxel budget, 4 ground only, 5 a floating
// bar past the box limit), all on ground below y = 32, inside sectors x, z in [-2, 2) (3 and 5: [-9, 9)), y in [-1, 3).
bool island_scene_solid(int scene, int32_t x, int32_t y, int32_t z);
IslandResult island_scene_test(int scene, const int32_t lo[3], const int32_t hi[3]);
} // namespace vox
