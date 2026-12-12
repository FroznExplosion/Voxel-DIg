// Engine-agnostic. NO Godot headers here.
//
// Terrain edits as an ordered log of operations over the deterministic generator (Docs/EditPlan.md,
// PerfAndVisuals D9). An op is a shape and a mode in integer level-0 voxel coordinates; the world is
// the generator plus every op applied in order. An op applies to a voxel of any ring level by its
// centre, so every ring shows the edit without downsampling anything. Integer maths only: the GPU
// generator evaluates the same ops (shaders/edit_ops.glslinc) and must agree to the bit.
#pragma once

#include "core/gpu_layout.h"

#include <climits>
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

// A snapshot of the log: ops [0, size()). Snapshots share the log's storage: fixed chunks of
// CHUNK ops that never move, written once each (an op slot is written before any snapshot that
// includes it is made, and never again), so a worker reads its snapshot while the main thread
// appends (Docs/BackendPlan.md B2: no copy of the whole log per op). Each block of BLOCK ops and
// each chunk keeps the box of its ops' level-0 bounds; `touching` skips whole blocks and chunks by
// them (the ops of one stretch of play lie near one another).
class EditList {
public:
	static constexpr size_t CHUNK = 256;
	static constexpr size_t BLOCK = 16;
	struct Box {
		int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX };
		int32_t hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
		void add(const int32_t l[3], const int32_t h[3]);
		void add(const Box &b) { add(b.lo, b.hi); }
		bool overlaps(const int64_t l[3], const int64_t h[3]) const;
	};
	struct Chunk {
		EditOp ops[CHUNK];
		Box blocks[CHUNK / BLOCK];  // written when the block is complete
		Box all;                    // written when the chunk is complete
	};

	size_t size() const { return n_; }
	bool empty() const { return n_ == 0; }
	const EditOp &operator[](size_t i) const { return chunks_[i / CHUNK]->ops[i % CHUNK]; }
	// Indices of the ops in [first, size()) touching the box [lo, hi) of level-`level` voxels, in
	// log order, appended to `out`.
	void touching(size_t first, int level, const int32_t lo[3], const int32_t hi[3], std::vector<uint32_t> &out) const;

private:
	friend class EditLog;
	std::vector<std::shared_ptr<Chunk>> chunks_;
	size_t n_ = 0;
	Box tail_block_;  // the ops of the last block when it is not complete
	Box tail_chunk_;  // ... of the last chunk when it is not complete
};

// The log: append-only; readers (workers) hold a snapshot that never changes under them.
class EditLog {
public:
	size_t size() const { return cur_.n_; }
	// Null while the log is empty.
	std::shared_ptr<const EditList> snapshot() const { return snap_; }
	void append(const EditOp &op);
	void clear() {
		cur_ = EditList();
		snap_.reset();
		mask_words_ = 0;
	}
	// uint64 words of every Mask op so far (the GPU's mask buffer must hold them).
	uint64_t mask_words() const { return mask_words_; }
	// Serialised form (save files): a small header and the ops, little-endian.
	std::vector<uint8_t> save() const;
	bool load(const uint8_t *data, size_t size);

private:
	EditList cur_;
	std::shared_ptr<const EditList> snap_;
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
