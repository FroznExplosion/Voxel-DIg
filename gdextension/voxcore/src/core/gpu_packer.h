// Engine-agnostic. NO Godot headers here.
//
// The CPU side of the upload ring (PerfAndVisuals D2): it turns dirty sectors of the World into
// byte ranges of the GPU buffers (gpu_layout.h), a sector at a time, until a byte cap for the frame
// is reached. What is left stays dirty for the next frame. GPU buffers are fixed-size pools sized
// once (never reallocated, brickcity's driver-memory lesson); ranges in them come from size-class
// allocators with free lists. Freed ranges are reused only from the next pack, so a batch never
// overwrites data an earlier, not yet applied batch still points to.
#pragma once

#include "core/gpu_layout.h"
#include "core/world.h"

#include <cstddef>
#include <cstdint>
#include <vector>

namespace vox {

// A pool of `capacity` units handed out in size classes (sizes with two mantissa bits: at most 25%
// rounding waste) with a free list per class.
class RangeAlloc {
public:
	static constexpr uint32_t NONE = 0xFFFFFFFFu;
	explicit RangeAlloc(uint32_t capacity = 0) { reset(capacity); }
	void reset(uint32_t capacity);
	uint32_t alloc(uint32_t n);  // offset, or NONE when full
	void free(uint32_t offset, uint32_t n);  // reusable after the next end_frame()
	void end_frame();
	uint32_t capacity() const { return capacity_; }
	uint64_t used_units() const { return used_; }       // what was asked for
	uint64_t reserved_units() const { return reserved_; }  // after rounding to size classes
	uint32_t high_water() const { return top_; }
	static uint32_t class_size(uint32_t n);

private:
	static int class_index(uint32_t size);
	uint32_t capacity_ = 0, top_ = 0;
	uint64_t used_ = 0, reserved_ = 0;
	std::vector<std::vector<uint32_t>> free_;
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
	uint64_t bytes(GpuBuffer b) const;
	uint64_t total_bytes() const;
};

struct UploadRange {
	uint8_t buffer = 0;
	uint32_t offset = 0;  // bytes
	std::vector<uint8_t> bytes;
};

struct UploadBatch {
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

	// Pack dirty sectors of `w` into `out` until `byte_cap` is reached (always at least one sector
	// when any is dirty). Returns the bytes packed.
	size_t pack(World &w, size_t byte_cap, UploadBatch &out);

	struct Stats {
		uint64_t bricks_live = 0;
		uint64_t refs_used = 0, leaves_used = 0, payload_used = 0;          // units asked for
		uint64_t refs_reserved = 0, leaves_reserved = 0, payload_reserved = 0;  // after size classes
		uint64_t gpu_bytes_reserved = 0;  // what the GPU pools hold for live data
		uint64_t overflows = 0;           // bricks that did not fit (drawn magenta)
	};
	Stats stats() const;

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

	// Column height pyramid (CPU copy; changed cells are emitted with the batch).
	HeightsLayout hl_{};
	std::vector<uint32_t> heights_;
	std::vector<uint8_t> column_dirty_;  // per sector column
	std::vector<uint32_t> dirty_columns_;
	void update_heights(const World &w, UploadBatch &out);

	void free_gpu_brick(uint32_t gslot);
	uint32_t pack_brick(const Brick &b, UploadBatch &out);  // returns gpu slot or NONE
	void release_slot(uint32_t slot);
	void end_frame();
};

} // namespace vox
