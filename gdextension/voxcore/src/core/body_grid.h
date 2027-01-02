// Engine-agnostic. NO Godot headers here.
//
// A loose piece's voxels (Docs/Handoff-BigPieces.md step 3), read by the bodies (core/bodies: collision
// boxes, the walker, writing it back) and, as they are, by the GPU's objects pass (shaders/object_grid.glslinc).
//
// Voxel (0, 0, 0) is the low corner of the piece's box. The bricks are the world's where it was cut: voxel v
// is voxel v + shift of the bricks (shift: 0 to 15), so a brick of rock is a brick of rock here too.
//   dir:    per brick, x then y then z: 0 when it is empty, else where its record starts in delta->gpu;
//   delta:  the bricks' records and data (edit_ops.h EditDelta), keyed from brick (0, 0, 0).
// On the GPU: dir, then delta->gpu.
#pragma once

#include "core/edit_ops.h"
#include "core/islands.h"

#include <atomic>
#include <functional>
#include <memory>
#include <vector>

namespace vox {

struct BodyGrid {
	uint32_t id = 0;  // unique; the renderer keeps grids by it
	int32_t dims[3] = { 0, 0, 0 };
	int32_t shift[3] = { 0, 0, 0 };
	std::vector<uint32_t> dir;
	std::shared_ptr<const EditDelta> delta;
	uint32_t voxels = 0;
	uint8_t breaks = 0;   // times it was broken off a bigger piece (core/body_break): such a one collides as its convex hull
	float mid[3] = { 0, 0, 0 };  // a fragment's middle of mass, voxels from its corner (0: not worked out)
	float density = 2000.f;  // kg/m^3: the mean of its voxels' materials' (bodies.h material_density)

	// What the renderer has of it. Told by its thread, read by the main one: a piece is cut out of the world
	// only once it can be drawn (RingSet::take_far_islands).
	enum Gpu : uint8_t { UNSENT = 0, NO_ROOM = 1, DRAWABLE = 2 };
	mutable std::atomic<uint8_t> gpu{ UNSENT };

	// Its middle of mass, in voxels from its corner; where that is not known the middle of its box.
	void middle(double out[3]) const {
		const bool known = mid[0] != 0.f || mid[1] != 0.f || mid[2] != 0.f;
		for (int k = 0; k < 3; ++k) {
			out[k] = known ? double(mid[k]) : dims[k] * 0.5;
		}
	}
	int32_t bricks(int k) const { return (shift[k] + dims[k] + 15) >> 4; }
	uint64_t gpu_uints() const { return dir.size() + (delta ? delta->gpu.size() : 0); }
	EditDelta::Brick brick(int32_t bx, int32_t by, int32_t bz) const {
		const uint32_t at = dir[size_t(bx) + size_t(bricks(0)) * (size_t(by) + size_t(bricks(1)) * size_t(bz))];
		return at ? EditDelta::Brick{ delta->gpu.data(), delta->gpu.data() + at } : EditDelta::Brick();
	}
	// Is voxel (x, y, z), inside dims, set; its value then.
	bool get(int32_t x, int32_t y, int32_t z, Value &v) const {
		x += shift[0], y += shift[1], z += shift[2];
		return brick(x >> 4, y >> 4, z >> 4).get(uint32_t((x & 15) | ((y & 15) << 4) | ((z & 15) << 8)), v);
	}
	// The 64^3 voxels from (x, y, z) on (multiples of 64), as rows of bits; false when none is set.
	bool tile(int32_t x, int32_t y, int32_t z, SectorOccupancy &out) const;
};

// All 4096 values of a level-0 brick of the world (bit order dense_index).
using BrickValues = std::function<void(int32_t bx, int32_t by, int32_t bz, Value *dense)>;
// The piece's grid, its voxels' values from `values`. `carve` (optional): the op that takes it out of the world.
std::shared_ptr<const BodyGrid> make_body_grid(const Island &is, const BrickValues &values, EditOp *carve = nullptr);

// From its bricks (their brick 0 holds its low corner) and its mass, in voxels of 1 kg/m^3.
std::shared_ptr<BodyGrid> body_grid_of(const int32_t dims[3], const int32_t shift[3], DeltaWriter &w, double mass);

// As saves hold it (core/planet_save): dims, shift and delta->gpu. Null when they do not hold together: every
// record is checked, so a broken file cannot be read past its end.
std::shared_ptr<const BodyGrid> body_grid_from_bricks(const int32_t dims[3], const int32_t shift[3], std::vector<uint32_t> &&gpu);

// As saves before 2026-12-23 hold it: a bit per voxel of dims, row (y, z) at (z * dims.y + y) * words of 64 bits,
// and the set voxels' values in the order of their bits (z, then y, then x).
void body_grid_flat(const BodyGrid &g, std::vector<uint64_t> &bits, std::vector<Value> &values);  // PROBES
// Back from that; null when the three do not belong together.
std::shared_ptr<const BodyGrid> body_grid_from_flat(const int32_t dims[3], std::vector<uint64_t> &&bits, const std::vector<Value> &values);

} // namespace vox
