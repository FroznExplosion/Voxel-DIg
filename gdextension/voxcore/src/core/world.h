// Engine-agnostic. NO Godot headers here.
//
// The CPU-authoritative voxel world (SystemDesign.md 2, D3): a top grid of sectors, each a sparse
// 64-tree of bricks and leaves. Bricks are stored in their GPU encoding (gpu_layout.h), so packing
// for upload is a copy. Edits go brick by brick: decode to a dense 16^3, change, encode. Every brick
// an edit touches is marked dirty for the upload ring (GpuPacker).
#pragma once

#include "core/gpu_layout.h"
#include "core/occupancy.h"

#include <bit>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace vox {

struct IVec3 {
	int x = 0, y = 0, z = 0;
};

inline uint64_t bit64(int i) { return uint64_t(1) << i; }
inline int popc_below(uint64_t m, int i) { return std::popcount(m & (bit64(i) - 1)); }

constexpr int BRICK_VOXELS = BRICK_VOX * BRICK_VOX * BRICK_VOX;  // 4096
// Index of voxel (x, y, z) in a dense brick, 0..15 each.
constexpr int dense_index(int x, int y, int z) { return x + BRICK_VOX * (y + BRICK_VOX * z); }

// One brick in its GPU encoding (gpu_layout.h, buffers 2-5).
struct Brick {
	uint64_t leaf_mask = 0;           // non-empty leaves
	uint64_t fill_mask = 0;           // leaves full of fill_value: no entry (subset of leaf_mask)
	Value fill_value = 0;
	std::vector<uint64_t> leaf_occ;   // per stored leaf (leaf_mask & ~fill_mask), popcount order
	std::vector<uint32_t> leaf_data;  // UNIFORM_FLAG|value, or byte offset into `voxels`
	std::vector<uint32_t> palette;    // values (empty when direct)
	std::vector<uint8_t> voxels;      // palette indices, or 3 bytes per voxel when direct
	bool direct = false;

	void clear();
	size_t heap_bytes() const;  // capacity actually held
	// Uints this brick's data block takes in the payload buffer (gpu_layout.h, buffer 5).
	uint32_t block_uints() const { return 1u + uint32_t(palette.size()) + uint32_t((voxels.size() + 3) / 4); }
	uint64_t stored_mask() const { return leaf_mask & ~fill_mask; }
};

struct Sector {
	uint64_t brick_mask = 0;
	std::vector<uint32_t> refs;  // per non-empty brick: UNIFORM_FLAG|value, or a brick id
};

enum class NodeKind : uint8_t { Empty, Uniform, Mixed };

// Encode a dense 16^3 brick. Returns Empty, Uniform (value in `uniform`) or Mixed (encoded in `out`).
NodeKind encode_brick(const Value *dense, Brick &out, Value &uniform);
void decode_brick(const Brick &b, Value *dense);

// A sector built away from the World (a worker's result), committed into a slot later by the thread
// that owns the World. refs[bi]: UNIFORM_FLAG|value for Uniform, an index into `bricks` for Mixed.
struct SectorBuild {
	NodeKind kinds[64];
	uint32_t refs[64];
	std::vector<Brick> bricks;
};

struct WorldStats {
	uint64_t top_slots = 0;
	uint64_t sectors_mixed = 0;     // sectors with a brick list
	uint64_t sectors_uniform = 0;   // whole sector one value
	uint64_t bricks_mixed = 0;
	uint64_t bricks_uniform = 0;    // uniform refs inside mixed sectors
	uint64_t bricks_direct = 0;     // in overflow (3-byte) mode
	uint64_t leaves = 0;            // non-empty leaves in mixed bricks
	uint64_t leaves_uniform = 0;    // full leaves of one value (no payload), fill leaves included
	uint64_t leaves_fill = 0;       // full leaves of their brick's fill value (no entry at all)
	uint64_t leaves_surface = 0;    // the rest: partly filled or several values
	uint64_t solid_voxels_payload = 0;
	uint64_t palette_entries = 0;
	// Bytes the GPU encoding takes (sizes, not capacities): what the upload ring sends.
	uint64_t packed_bytes = 0;
	// Bytes the CPU actually holds (vector capacities, structs, top grid).
	uint64_t heap_bytes = 0;
};

class World {
public:
	// Dimensions in sectors (64^3 voxels, 3.2 m each).
	World(int nx, int ny, int nz);

	int nx() const { return nx_; }
	int ny() const { return ny_; }
	int nz() const { return nz_; }
	IVec3 size_voxels() const { return { nx_ * SECTOR_VOX, ny_ * SECTOR_VOX, nz_ * SECTOR_VOX }; }
	bool in_bounds(int x, int y, int z) const;
	uint32_t top_slot(int sx, int sy, int sz) const { return uint32_t(sx + nx_ * (sy + ny_ * sz)); }

	Value get(int x, int y, int z) const;
	void set(int x, int y, int z, Value v);
	// Box [lo, hi) in voxels. v = 0 carves.
	void fill_box(IVec3 lo, IVec3 hi, Value v);
	// Every voxel whose centre is within r of c (voxel units). v = 0 carves.
	void fill_sphere(float cx, float cy, float cz, float r, Value v);

	// Generation: the generator says per brick whether it is empty, one value, or mixed (then fills
	// it). Runs on `threads` threads, a sector at a time.
	struct Generator {
		virtual ~Generator() = default;
		virtual NodeKind classify_brick(IVec3 origin, Value &uniform) const = 0;
		virtual void fill_brick(IVec3 origin, Value *dense) const = 0;
	};
	void generate(const Generator &g, int threads);
	// Replace whatever the slot holds with a built sector (collapsing it to empty or uniform when it
	// is all one value). Marks every brick of the slot dirty. Moves the bricks out of `b`.
	void commit_sector(uint32_t slot, SectorBuild &b);

	// Read and write one brick as a dense 16^3 (sector slot, brick index in the sector).
	void read_brick(uint32_t slot, int bi, Value *dense) const;
	void write_brick(uint32_t slot, int bi, const Value *dense);
	void set_brick_uniform(uint32_t slot, int bi, Value v);
	// The sector slot's occupancy as bits (occupancy.h), from the masks only (no payload decode).
	void sector_occupancy(uint32_t slot, SectorOccupancy &out) const;

	// For the packer.
	uint32_t top(uint32_t slot) const { return top_[slot]; }  // 0, UNIFORM_FLAG|v, or sector id + 1
	const Sector &sector(uint32_t id) const { return sectors_[id]; }
	const Brick &brick(uint32_t id) const { return bricks_[id]; }
	// Dirty bricks, per sector slot, in the order they were first touched.
	bool pop_dirty_slot(uint32_t &slot, uint64_t &brick_bits);
	size_t dirty_slot_count() const { return dirty_queue_.size() - dirty_head_; }
	void mark_all_dirty();

	WorldStats stats() const;

private:
	int nx_, ny_, nz_;
	std::vector<uint32_t> top_;
	std::vector<Sector> sectors_;
	std::vector<uint32_t> free_sectors_;
	std::vector<Brick> bricks_;
	std::vector<uint32_t> free_bricks_;

	std::vector<uint64_t> dirty_bits_;
	std::vector<uint32_t> dirty_queue_;
	size_t dirty_head_ = 0;

	void mark_dirty(uint32_t slot, uint64_t bits);
	uint32_t alloc_sector();
	void free_sector(uint32_t id);
	uint32_t alloc_brick();
	void free_brick(uint32_t id);
	// Make the slot a sector with a brick list (expanding empty or uniform). Returns the sector id.
	uint32_t expand_slot(uint32_t slot);
	// Collapse the slot back to empty or uniform if its sector allows.
	void normalize_slot(uint32_t slot);
	// Set the slot to empty (v = 0) or uniform, freeing whatever it held.
	void set_slot_uniform(uint32_t slot, Value v);
	// Put a ref (UNIFORM_FLAG|v, brick id, or `none`) at brick bi of a sector.
	void put_ref(Sector &s, int bi, bool present, uint32_t ref);
	// Write brick (slot, bi) from an encode result.
	void store_brick(uint32_t slot, int bi, NodeKind kind, Value uniform, Brick *mixed);
};

} // namespace vox
