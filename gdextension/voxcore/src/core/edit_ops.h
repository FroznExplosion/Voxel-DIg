// Engine-agnostic. NO Godot headers here.
//
// Terrain edits as an ordered log of operations over the deterministic generator (Docs/EditPlan.md,
// PerfAndVisuals D9). An op is a shape and a mode in integer level-0 voxel coordinates; the world is
// the generator plus every op applied in order. An op applies to a voxel of any ring level by its
// centre, so every ring shows the edit without downsampling anything. Integer maths only: the GPU
// generator evaluates the same ops (shaders/edit_ops.glslinc) and must agree to the bit.
#pragma once

#include "core/gpu_layout.h"

#include <cstdint>
#include <memory>
#include <vector>

namespace vox {

enum class EditShape : uint8_t {
	Sphere = 0,  // a = centre (a level-0 voxel corner point), r = radius, in level-0 voxels
	Box = 1,     // [a, b) in level-0 voxels
	Mask = 2,    // [a, b) (a < b) and one bit per level-0 voxel (`mask`): an island (Docs/IslandPlan.md)
};

// A Mask op's bits: row (y, z) of the box at ((z - a.z) * (b.y - a.y) + (y - a.y)) * words_per_row,
// bit x - a.x (as core/islands.h Island).
using EditMask = std::vector<uint64_t>;

enum class EditMode : uint8_t {
	Carve = 0,  // set air
	Fill = 1,   // set `value`
	Paint = 2,  // solid voxels take `value`, air stays air
};

struct EditOp {
	EditShape shape = EditShape::Sphere;
	EditMode mode = EditMode::Carve;
	Value value = 0;
	int32_t a[3] = { 0, 0, 0 };
	int32_t b[3] = { 0, 0, 0 };  // box: hi corner
	int32_t r = 0;               // sphere: radius
	std::shared_ptr<const EditMask> mask;  // Mask only

	uint32_t mask_words_per_row() const { return uint32_t((b[0] - a[0] + 63) / 64); }
	bool mask_bit(int32_t x, int32_t y, int32_t z) const;  // level-0 voxel inside the box

	// The op's bounds in level-0 voxels, [lo, hi).
	void bounds(int32_t lo[3], int32_t hi[3]) const;
	// Bounds in voxels of level `level` (every voxel whose centre may be inside), [lo, hi).
	void bounds_at(int level, int32_t lo[3], int32_t hi[3]) const;
	// Is the centre of voxel (x, y, z) of level `level` inside the shape?
	bool contains(int level, int32_t x, int32_t y, int32_t z) const;
	// The voxel's value after the op.
	Value apply(Value old) const {
		switch (mode) {
			case EditMode::Carve: return 0;
			case EditMode::Fill: return value;
			default: return old != 0 ? value : 0;
		}
	}
	// Does the op touch the box [lo, hi) of level-`level` voxels?
	bool touches(int level, const int32_t lo[3], const int32_t hi[3]) const;
	// Level-0 voxels it may change (for budgets and the gate's count).
	uint64_t volume() const;
};

using EditList = std::vector<EditOp>;

// The log: append-only; readers (workers) hold a snapshot that never changes under them.
class EditLog {
public:
	size_t size() const { return ops_ ? ops_->size() : 0; }
	std::shared_ptr<const EditList> snapshot() const { return ops_; }
	void append(const EditOp &op);
	void clear() {
		ops_.reset();
		mask_words_ = 0;
	}
	// uint64 words of every Mask op so far (the GPU's mask buffer must hold them).
	uint64_t mask_words() const { return mask_words_; }
	// Serialised form (save files): a small header and the ops, little-endian.
	std::vector<uint8_t> save() const;
	bool load(const uint8_t *data, size_t size);

private:
	std::shared_ptr<const EditList> ops_;
	uint64_t mask_words_ = 0;
};

// Apply ops [first, end) of `ops` that touch the brick to its dense values. The brick's voxels are
// level-`level` voxels starting at `origin` (absolute, in that level's voxels). Returns whether any
// op touched it.
bool apply_ops_brick(const EditList &ops, size_t first, int level, const int32_t origin[3], Value *dense);
// The same for the ops listed in `which` (indices into `ops`, in log order).
bool apply_ops_brick(const EditList &ops, const std::vector<uint32_t> &which, int level, const int32_t origin[3], Value *dense);
// One op on one brick. Returns whether it touched it.
bool apply_op_brick(const EditOp &op, int level, const int32_t origin[3], Value *dense);
// Indices of the ops in [first, end) touching the box [lo, hi) of level-`level` voxels.
void ops_touching(const EditList &ops, size_t first, int level, const int32_t lo[3], const int32_t hi[3], std::vector<uint32_t> &out);

} // namespace vox
