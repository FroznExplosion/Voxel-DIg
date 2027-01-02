// Engine-agnostic. NO Godot headers here.
//
// The Phase 1 terrain generator (Docs/Phase1Plan.md, SystemDesign.md 4.2-4.3, PerfAndVisuals D11/D12):
// 2.5D (one surface height per column, strata by absolute height), deterministic, INTEGER ARITHMETIC
// ONLY, so a GPU port gives the same bits. It generates any ring level directly at its own
// resolution: a level-L voxel is 2^L level-0 (5 cm) voxels on each axis.
//
// Coordinates are level-0 voxel units unless named otherwise (int32: +-107,000 km).
#pragma once

#include "core/planet.h"

#include "core/gpu_layout.h"
#include "core/world.h"

#include <vector>

#include <cstdint>

namespace vox {

enum GenMaterial : uint32_t {
	GMAT_GRASS = 1,
	GMAT_DIRT = 2,
	GMAT_ROCK = 3,
	GMAT_SAND = 7,
	GMAT_SNOW = 8,
	GMAT_COAL = 9,
	GMAT_IRON = 10,
	GMAT_COPPER = 11,
	GMAT_GOLD = 12,
	GMAT_ICE = 14,  // (frozen planets: core/planet_body.cpp)
	GMAT_GLASS = 13,  // built, never generated: rays go through it, in its colour (shaders/planet_walk.glslinc GLASS)
};
// What a material is called ("" for one the generator does not make).
const char *material_name(uint32_t m);

// The generated sea (Docs/WaterPlan.md 3.2, step 4): a level-0 voxel is sea water when it is open, under
// SEA_LEVEL and at or above its column's generated surface, and that surface is under SEA_LEVEL. Water
// is a function: stored nowhere, drawn by the water pass, and made source water by WaterSim only where
// something wakes it. Beaches and the sea bed are sand up to SEA_BEACH above the level; no cave is
// open under the level where the surface is under SEA_LEVEL + SEA_SEAL (the sea never meets a cave).
constexpr int32_t SEA_LEVEL = 3600;  // 180 m
constexpr int32_t SEA_BEACH = 30;    // 1.5 m
constexpr int32_t SEA_SEAL = 60;     // 3 m

// A cave voxel whose centre is at y, `depth` under its column's surface, stays solid near the sea.
inline bool sea_sealed(int32_t y, int32_t depth) {
	return y < SEA_LEVEL && y + depth < SEA_LEVEL + SEA_SEAL;
}

class TerrainGen {
public:
	explicit TerrainGen(uint32_t seed = 1) :
			seed_(seed) {}
	uint32_t seed() const { return seed_; }
	// The coarsest level that carves caves: 0 = ring 0 only, 2 = rings 1 and 2 too (the default; ring 2 only
	// near the surface: entrances). Set before generating; the GPU passes are compiled to match
	// (TG_CAVE_MAX_LEVEL, VoxelRenderer).
	void set_cave_max_level(int level) { cave_max_level_ = level < 0 ? 0 : (level > 5 ? 5 : level); }
	int cave_max_level() const { return cave_max_level_; }
	// The planet (Docs/PlanetPlan.md sections 5, 12): columns are those of a chart's grid (core/planet.h:
	// a face's grid turned to any orientation, by its quaternion), their heights planet_height at the
	// column's direction; air past the grid's reach (|t| > T_MAX); the cave noises at the column's point
	// on the sea's sphere (Docs/CavePlan.md). Set before generating;
	// the default is the flat world. set_planet_face(f): face f's chart (-1: the flat world).
	void set_planet_chart(const float q[4]) {
		planet_ = true;
		for (int k = 0; k < 4; ++k) {
			chart_q_[k] = q[k];
		}
		chart_ = planet_chart(q);
	}
	void set_planet_face(int f) {
		if (f < 0) {
			planet_ = false;
			return;
		}
		float q[4];
		planet_face_quat(f, q);
		set_planet_chart(q);
	}
	bool is_planet() const { return planet_; }
	const float *planet_chart_quat() const { return chart_q_; }

	// Surface height at level-0 column (x, z), in level-0 voxels: voxels with y < height are ground.
	// `level` drops octaves finer than twice that level's voxel (filtering by omission), so far rings
	// do not alias; level 0 has every octave.
	int32_t height(int32_t x, int32_t z, int level = 0) const;
	// The planet's surface (Docs/PlanetPlan.md section 3): height (y, level-0 voxels) where the noise
	// point `p` (planet_noise_point: level-0 voxels on the sea's sphere) is. The flat terrain's octaves
	// as 3D noise on the sphere, so the faces meet without a seam. Octaves finer than `level` dropped.
	int32_t planet_height(const int32_t p[3], int level = 0) const;
	// The ground's own colour and material there.
	Value planet_top(const int32_t p[3], int32_t h, bool steep) const;
	// Is level-0 column (x, z) generated sea (its surface under SEA_LEVEL)?
	bool sea_column(int32_t x, int32_t z) const { return height(x, z, 0) < SEA_LEVEL; }

	// Caves (Docs/CavePlan.md): storeys of galleries, one over the other, each a floor and how high it is open over it
	// at every point of the map. A brick column has them at 5 x 5 points, CAVE_STEP voxels apart.
	static constexpr int CAVE_LAT = 5, CAVE_LAYERS = 5;
	struct CaveLayer {
		int32_t base = 0;            // the storey's height (level-0 voxels)
		int32_t lo = 0, hi = 0;      // nothing of it is open outside [lo, hi)
		uint32_t at[CAVE_LAT * CAVE_LAT];  // cave_pack: the floor over base, the opening, the rock it needs over it
	};

	// The heights a brick column needs at `level`: 18 x 18 level-L columns (the brick's 16 x 16 and a
	// border of one for slopes), sampled at level-L column centres.
	struct BrickColumn {
		int level = 0;
		int32_t bx = 0, bz = 0;  // brick coordinates at that level
		int32_t h[18 * 18];      // level-0 voxels
		int32_t hmin = 0, hmax = 0;  // over the inner 16 x 16
		int n_caves = 0;
		CaveLayer caves[CAVE_LAYERS];
		int32_t at(int x, int z) const { return h[(z + 1) * 18 + (x + 1)]; }  // x, z in -1..16
	};
	void brick_column(int level, int32_t bx, int32_t bz, BrickColumn &out) const;

	// Brick (bx, by, bz) at `level`: empty, one value, or mixed (then fill writes 16^3 values).
	NodeKind classify_brick(const BrickColumn &col, int32_t by, Value &uniform) const;
	void fill_brick(const BrickColumn &col, int32_t by, Value *dense) const;

	// Ore (Docs/PlanetPlan.md section 24): deposits in the planet's rock, placed at points of the world as the
	// caves are, so every grid shows the same ones. May brick (bx, by, bz) at `level` hold any (false proves not)?
	bool ore_possible(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax) const;

	// The planet's deposits whose middles are within `radius` metres of world point `p` (metres from the planet's centre):
	// where the generator puts them, whether rock is there or not, dug out or not (RingSet::scan_ore counts what is left).
	struct OreLump {
		double at[3];    // world metres
		double radius;   // the most it reaches, metres
		uint32_t material;
	};
	static void ore_within(uint32_t seed, const double p[3], double radius, std::vector<OreLump> &out);

	// One voxel at `level` (for probes): the value fill_brick would write.
	Value voxel(int level, int32_t x, int32_t y, int32_t z) const;  // level-L voxel coordinates

private:
	uint32_t seed_;
	int cave_max_level_ = 5;
	bool planet_ = false;
	float chart_q_[4] = { 0, 0, 0, 1 };
	PlanetFace chart_ = {};
	// The deposits that may reach into a brick; how many.
	int ore_near(int level, int32_t bx, int32_t by, int32_t bz, int32_t hmin, int32_t hmax, struct Deposit found[8]) const;
	void add_ore(const BrickColumn &col, int32_t by, Value *dense) const;
	void brick_heights(int level, int32_t bx, int32_t bz, BrickColumn &out) const;
	void brick_caves(BrickColumn &col) const;
	// May brick `by` of the column hold any (false proves not)?
	bool cave_possible(const BrickColumn &col, int32_t by) const;
	bool planet_brick_heights(int level, int32_t bx, int32_t bz, BrickColumn &out) const;
	Value value_for(int level, int32_t x, int32_t z, int32_t y_lo, int32_t h, int32_t slope, bool surface) const;
	// value_for on the planet near the surface (top: the surface layer; else dirt).
	Value planet_value_for(int level, int32_t x, int32_t z, int32_t h, int32_t slope, bool top) const;
};

} // namespace vox
