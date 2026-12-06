// Engine-agnostic. NO Godot headers here.
//
// The Phase 0 test world (Handoff-Phase0.md 4.5): about 256 x 256 m of simple noise terrain at 5 cm,
// strata colours, a few tall columns, a hollow box "building", and a quarry pit that shows the
// strata. CPU-generated, deterministic from the seed. NOT the Phase 1 generator: that one must be
// identical on CPU and GPU and works in rings.
#pragma once

#include "core/world.h"

namespace vox {

// Material ids of the test world (the march shader's colour variation reads them).
enum TestMaterial : uint32_t {
	MAT_AIR = 0,
	MAT_GRASS = 1,
	MAT_DIRT = 2,
	MAT_ROCK = 3,
	MAT_CONCRETE = 4,
	MAT_BRICK = 5,
	MAT_WOOD = 6,
};

struct TestWorldInfo {
	IVec3 building_lo, building_hi;  // voxels
	IVec3 quarry_lo, quarry_hi;
	IVec3 spawn;                     // a good first camera position, voxels
	int ground_at_spawn = 0;
};

// Sectors 80 x 16 x 80 (256 x 51.2 x 256 m).
constexpr int TEST_WORLD_NX = 80, TEST_WORLD_NY = 16, TEST_WORLD_NZ = 80;

// Generate into `w` (which must be TEST_WORLD_N* sectors). Uses `threads` threads.
TestWorldInfo generate_test_world(World &w, uint32_t seed, int threads);

// The terrain surface height (voxels) of column (x, z), for probes.
int test_world_height(uint32_t seed, int x, int z);

} // namespace vox
