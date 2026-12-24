// Engine-agnostic. NO Godot headers here.
//
// The CPU side of the upload ring (PerfAndVisuals D2): it turns dirty sectors of the World into
// byte ranges of the GPU buffers (gpu_layout.h), a sector at a time, until a byte cap for the frame
// is reached. What is left stays dirty for the next frame. GPU buffers are fixed-size pools sized
// once (never reallocated, brickcity's driver-memory lesson); ranges in them come from RangeAlloc. Freed ranges are reused only from the next pack, so a batch never
// overwrites data an earlier, not yet applied batch still points to.
#pragma once

#include "core/gpu_layout.h"
#include "core/world.h"

#include <cstddef>
#include <cstdint>
#include <map>
#include <set>
#include <utility>
#include <vector>

namespace vox {

// A pool of `capacity` units handed out in ranges of exactly what is asked for: the smallest free range
// that fits, the lowest of those, and what is left of it stays free. Freed ranges join their free neighbours.
// (Size classes with a free list each, never joined, filled up with blocks of sizes nobody asked for any more:
// a move to other ground could miss with half the pool free, and what missed was drawn magenta.)
class RangeAlloc {
public:
	static constexpr uint32_t NONE = 0xFFFFFFFFu;
	explicit RangeAlloc(uint32_t capacity = 0) { reset(capacity); }
	void reset(uint32_t capacity);
	uint32_t alloc(uint32_t n);  // offset, or NONE when nothing free is that long
	void free(uint32_t offset, uint32_t n);  // reusable after the next end_frame()
	void end_frame();
	uint32_t capacity() const { return capacity_; }
	uint64_t used_units() const { return used_; }
	uint32_t high_water() const { return top_; }  // the end of the highest range ever handed out
	size_t free_ranges() const { return by_offset_.size(); }

private:
	void add_free(uint32_t offset, uint32_t n);
	uint32_t capacity_ = 0, top_ = 0;
	uint64_t used_ = 0;
	std::map<uint32_t, uint32_t> by_offset_;              // free: offset -> units
	std::set<std::pair<uint32_t, uint32_t>> by_size_;     // the same: units, offset
	std::vector<std::pair<uint32_t, uint32_t>> pending_;  // offset, n
};

struct GpuCapacity {
	uint32_t sector_slots = 0;  // = the world's top-grid slots
	int world_nx = 0, world_nz = 0;  // sectors, for the heights pyramid
	uint32_t refs = 0;          // uints
	uint32_t bricks = 0;        // brick slots
	uint32_t leaves = 0;        // leaf masks and leaf data entries
	uint32_t payload = 0;       // uints
	uint32_t heights = 0;       // the heights pyramid (gpu_layout.h, buffer 6)
	uint32_t rings = 0;         // ring windows (buffer 7)
	// GPU generation (gpu_layout.h): the refs, bricks, leaves and payload counts above are whole
	// pools; the packer allocates below gen.*_base, the GPU pages from there up.
	GenLayout gen;
	uint64_t bytes(GpuBuffer b) const;
	uint64_t total_bytes() const;
};

struct UploadRange {
	uint8_t buffer = 0;
	uint32_t offset = 0;  // bytes
	std::vector<uint8_t> bytes;
};

// GPU generation work, applied after the batch's ranges (gpu_layout.h BUF_GEN_JOBS): column jobs
// then sector jobs, as ivec4s. The renderer runs, in order: column heights, free the sectors' old
// pages, generate the sectors, settle the stacks, rebuild the height pyramids of `ring_mask`.
struct GenChunk {
	std::vector<int32_t> jobs;
	uint32_t n_col = 0, n_sec = 0;
	uint32_t ring_mask = 0;
	std::vector<uint32_t> op_list;  // BUF_GEN_OPLIST (gpu_layout.h); empty: no ops
};

struct UploadBatch {
	std::vector<GenChunk> gen;
	std::vector<UploadRange> ranges;
	size_t total_bytes = 0;
	uint32_t sectors = 0;
	uint32_t bricks = 0;
	void coalesce();  // sort by buffer and offset, merge ranges that touch
};

class GpuPacker {
public:
	explicit GpuPacker(const GpuCapacity &cap);
	const GpuCapacity &capacity() const { return cap_; }

	// Several worlds can share the pools (the LOD rings): each is a REGION with its own range of
	// sector slots and of the heights buffer. Region 0 is made from the capacity's world_nx/nz.
	// Heights are absolute: a world's local sector layer sy holds absolute layer
	// y_lo + ((sy - y_lo) mod ny); a column with nothing in it gets `empty_height`.
	int add_region(int nx, int ny, int nz, uint32_t slot_base, uint32_t heights_base, int32_t empty_height);
	void set_region_y_lo(int region, int32_t y_lo) { regions_[region].y_lo = y_lo; }

	// Once a frame, before the pack calls: frees from the previous frame become reusable.
	void begin_frame() { end_frame(); }
	// Pack dirty sectors of `w` (region `region`) into `out` until `byte_cap` is reached (always at
	// least one sector when any is dirty). Returns the bytes packed.
	// `time_budget_ms` > 0 also stops packing (after a whole sector) once that much time has passed.
	size_t pack(World &w, size_t byte_cap, UploadBatch &out, int region = 0, double time_budget_ms = 0.0);
	// The LOD rings' render windows (gpu_layout.h buffer 7), in the same ordered stream as the data.
	static void emit_ring_window(int ring, const int32_t lo[3], const int32_t hi[3], int32_t level, UploadBatch &out);

	struct Stats {
		uint64_t bricks_live = 0;
		uint64_t refs_used = 0, leaves_used = 0, payload_used = 0;  // units
		uint64_t gpu_bytes_reserved = 0;  // what the GPU pools hold for live data
		uint64_t overflows = 0;           // bricks that did not fit (drawn magenta)
	};
	Stats stats() const;
	// How full each pool is, 0..1: refs, brick slots, leaves, payload (what was ever handed out: what a
	// pool must have room for).
	void fullness(double out[4]) const;

	// Drawn where a brick did not fit its pool, so a too-small pool is visible, never silent.
	static constexpr Value OVERFLOW_VALUE = make_value(rgb565(255, 0, 255), 255);

private:
	struct BrickAlloc {
		uint32_t leaf_off = RangeAlloc::NONE, leaf_n = 0;
		uint32_t payload_off = RangeAlloc::NONE, payload_n = 0;
	};
	struct SectorState {
		uint32_t refs_off = RangeAlloc::NONE, refs_n = 0;
		uint32_t gpu_brick[64];
	};

	GpuCapacity cap_;
	RangeAlloc refs_, leaves_, payload_;
	std::vector<uint32_t> free_brick_slots_, pending_brick_slots_;
	uint32_t brick_top_ = 0;
	std::vector<BrickAlloc> brick_allocs_;
	std::vector<int32_t> slot_state_;  // top slot -> index in states_, or -1
	std::vector<SectorState> states_;
	std::vector<int32_t> free_states_;
	uint64_t bricks_live_ = 0, overflows_ = 0;

	// Per region: slots, and the column height pyramid (CPU copy; changed cells go out with the batch).
	struct Region {
		int nx = 0, ny = 0, nz = 0;
		uint32_t slot_base = 0, heights_base = 0;
		int32_t y_lo = 0, empty_height = 0;
		HeightsLayout hl{};
		std::vector<uint32_t> heights;
		std::vector<uint8_t> column_dirty;  // per sector column
		std::vector<uint32_t> dirty_columns;
	};
	std::vector<Region> regions_;
	void update_heights(const World &w, Region &rg, UploadBatch &out);

	void free_gpu_brick(uint32_t gslot);
	uint32_t pack_brick(const Brick &b, UploadBatch &out);  // returns gpu slot or NONE
	void release_slot(uint32_t slot);
	void end_frame();
};

} // namespace vox
