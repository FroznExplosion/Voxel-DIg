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
	Mask = 2,    // only in saves before version 4 (a box of bits, one value): read as a Delta
	Delta = 3,   // [a, b) and `delta`: level-0 voxels with the values they take. A loose piece (cut out,
	             // or written back where it settled), or the log's head compacted (r = 1).
};

// Level-0 voxels and the value each takes, by 16^3 brick. A loose piece's own (Docs/Handoff-BigPieces.md
// step 2), or a compacted stretch of the log (Docs/BackendPlan.md B4): the voxels that differ from the
// generator (and, near the surface, the air that was carved where the generator has air too: a coarser ring
// may have ground there). The GPU gets `gpu` as is (gen_common.glslinc eop_delta_lookup), so the layout is
// uints, offsets relative to its start:
//   [0] n bricks, [1..3] solid lo, [4..6] solid hi (level-0 voxels: where it places solid voxels,
//   for the heights pyramid; lo > hi when none), [7] 0,
//   [8 .. 8 + 2n) keys (uint64 as lo, hi; ascending), then n records of 4 uints
//   {kind, value or values offset, words offset, prefix offset}, then the data.
//   kind 0: every voxel of the brick is `value`; kind 1: the voxels whose bit is set (128 words,
//   bit dense_index) take values[prefix[w] + popcount below the bit] (prefix: 128 uints);
//   kind 2: the voxels whose bit is set are all `value` (0: carved);
//   kind 3: as kind 1 with a palette: value offset -> {count, up to 16 values}, the values 4-bit
//   indices, 8 to a uint, at values offset + 1 + 16.
// A coarser voxel takes the delta by the level-0 voxel holding its centre. DeltaWriter makes them.
struct EditDelta {
	std::vector<uint32_t> gpu;
	// Level-L sectors (L = 0..7) holding any of its bricks: a sector the delta cannot touch is ruled
	// out without a lookup (CPU; the GPU gets per-sector op lists made from it).
	std::vector<std::vector<uint64_t>> sectors;  // sorted, per level
	uint32_t bricks() const { return gpu.empty() ? 0u : gpu[0]; }
	static uint64_t key(int32_t bx, int32_t by, int32_t bz) {
		return (uint64_t(uint32_t(bx + (1 << 20)) & 0x1FFFFFu) << 42) | (uint64_t(uint32_t(by + (1 << 20)) & 0x1FFFFFu) << 21) |
				uint64_t(uint32_t(bz + (1 << 20)) & 0x1FFFFFu);
	}
	// The record of brick (bx, by, bz), or -1.
	int64_t find(int32_t bx, int32_t by, int32_t bz) const;
	void brick_at(uint32_t i, int32_t b[3]) const;       // record i's brick
	void brick_bits(uint32_t i, uint32_t words[128]) const;  // ... which of its voxels it sets (bit dense_index)
	// One brick's record, found once for many of its voxels.
	struct Brick {
		const uint32_t *base = nullptr, *rec = nullptr;
		bool get(uint32_t bit, Value &v) const;  // bit dense_index: is it set; its value then
	};
	Brick brick(int32_t bx, int32_t by, int32_t bz) const;
	// Is the level-0 voxel in the delta; its value then.
	bool lookup(int32_t x, int32_t y, int32_t z, Value &v) const;
	bool touches_sector(int level, int32_t sx, int32_t sy, int32_t sz) const;
	void build_sectors();  // fills `sectors` from the keys
};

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
	int32_t r = 0;               // sphere: radius; Delta: 1 for the log's compacted head, 0 for a piece
	std::shared_ptr<const EditDelta> delta;  // Delta only

	bool is_head() const { return shape == EditShape::Delta && r != 0; }
	bool is_piece() const { return shape == EditShape::Delta && r == 0; }
	// What a piece takes of the log's room for them (the GPU's: gpu_layout.h GEN_PIECE_UINTS).
	uint64_t piece_uints() const { return is_piece() && delta ? delta->gpu.size() : 0; }

	// The op's bounds in level-0 voxels, [lo, hi).
	void bounds(int32_t lo[3], int32_t hi[3]) const;
	// Bounds in voxels of level `level` (every voxel whose centre may be inside), [lo, hi).
	void bounds_at(int level, int32_t lo[3], int32_t hi[3]) const;
	// Is the centre of voxel (x, y, z) of level `level` inside the shape?
	bool contains(int level, int32_t x, int32_t y, int32_t z) const;
	// The voxel's value after the op (voxel (x, y, z) of `level`, inside: contains() said so).
	Value apply_at(int level, int32_t x, int32_t y, int32_t z, Value old) const;
	// The same for shapes whose value does not depend on the voxel (not Delta).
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

// Makes a Delta brick by brick, in the order of their keys (x, then y, then z).
class DeltaWriter {
public:
	// The brick's voxels whose bit (dense_index) is set in `words` (128) take their value in `dense` (4096).
	void add(int32_t bx, int32_t by, int32_t bz, const uint32_t *words, const Value *dense);
	// A brick as another delta has it, all of it: `words` are its set voxels (`n` of them, none of them air).
	void copy(int32_t bx, int32_t by, int32_t bz, const EditDelta::Brick &from, const uint32_t *words, uint32_t n);
	uint32_t bricks() const { return uint32_t(keys_.size()); }
	uint64_t voxels() const { return voxels_; }
	size_t uints() const { return 8 + 6 * keys_.size() + data_.size(); }
	// A piece's op, its box tight around its voxels (empty when it has none). The writer is done then.
	EditOp finish(EditMode mode);

private:
	std::vector<uint64_t> keys_;
	std::vector<uint32_t> recs_, data_;  // offsets in recs_ from the start of data_
	uint64_t voxels_ = 0;
	int32_t lo_[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi_[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	int32_t solid_lo_[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, solid_hi_[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
};

// 16 bits of a row of `n` bits from bit `at` on (0 where that is outside it).
uint32_t row_bits16(const uint64_t *row, int32_t n, int32_t at);
// The set bits of the box [a, b), all of one value, as a piece's op. Row (y, z) at
// ((z - a.z) * (b.y - a.y) + (y - a.y)) * ((b.x - a.x + 63) / 64), bit x - a.x (as core/islands.h Island).
EditOp bits_op(const int32_t a[3], const int32_t b[3], const uint64_t *bits, EditMode mode, Value value);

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
		piece_uints_ = 0;
		base_ = 0;
	}
	// uints of every live piece (the GPU's room for them must hold them).
	uint64_t piece_uints() const { return piece_uints_; }
	// Is there anything live but a compacted head?
	bool can_compact() const { return size() > base_ + (size() > base_ && cur_[base_].is_head() ? 1 : 0); }
	// Replace ops [0, n) (at most size()) with one op at n - 1 (a Delta: the world those ops made, the
	// log's head from then on), the rest with empty ops (B4). Snapshots taken before keep
	// the old ops. Indices do not move.
	void compact(size_t n, const EditOp &delta);
	// A log of the same live ops (from base() on, so it starts at 0) that can be appended to whatever
	// becomes of this one: they share no storage still being written.
	EditLog fork() const;
	// The first op that is not an empty one left by compact (the head's index), 0 before any.
	size_t base() const { return base_; }
	// Serialised form (save files): a small header and the ops, little-endian.
	std::vector<uint8_t> save() const;
	bool load(const uint8_t *data, size_t size);

private:
	EditList cur_;
	std::shared_ptr<const EditList> snap_;
	uint64_t piece_uints_ = 0;
	size_t base_ = 0;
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
