// Engine-agnostic. NO Godot headers here.
#include "core/gpu_packer.h"

#include <algorithm>
#include <bit>
#include <cstring>

namespace vox {

// ---------------------------------------------------------------------------------------------
// RangeAlloc

uint32_t RangeAlloc::class_size(uint32_t n) {
	if (n <= 4) {
		return n;
	}
	const int msb = 31 - std::countl_zero(n);
	const int shift = msb - 2;
	return ((n + (1u << shift) - 1) >> shift) << shift;
}

int RangeAlloc::class_index(uint32_t size) {
	if (size <= 3) {
		return int(size) - 1;
	}
	const int msb = 31 - std::countl_zero(size);
	return 3 + (msb - 2) * 4 + int((size >> (msb - 2)) - 4);
}

void RangeAlloc::reset(uint32_t capacity) {
	capacity_ = capacity;
	top_ = 0;
	used_ = reserved_ = 0;
	free_.assign(128, {});
	pending_.clear();
}

uint32_t RangeAlloc::alloc(uint32_t n) {
	if (n == 0) {
		return 0;
	}
	const uint32_t size = class_size(n);
	std::vector<uint32_t> &list = free_[class_index(size)];
	uint32_t off;
	if (!list.empty()) {
		off = list.back();
		list.pop_back();
	} else {
		if (uint64_t(top_) + size > capacity_) {
			return NONE;
		}
		off = top_;
		top_ += size;
	}
	used_ += n;
	reserved_ += size;
	return off;
}

void RangeAlloc::free(uint32_t offset, uint32_t n) {
	if (n == 0 || offset == NONE) {
		return;
	}
	pending_.emplace_back(offset, n);
	used_ -= n;
	reserved_ -= class_size(n);
}

void RangeAlloc::end_frame() {
	for (const auto &[off, n] : pending_) {
		free_[class_index(class_size(n))].push_back(off);
	}
	pending_.clear();
}

// ---------------------------------------------------------------------------------------------
// GpuCapacity, UploadBatch

uint64_t GpuCapacity::bytes(GpuBuffer b) const {
	switch (b) {
		case BUF_SECTORS: return uint64_t(sector_slots) * GPU_ELEM_BYTES[b];
		case BUF_REFS: return uint64_t(refs) * GPU_ELEM_BYTES[b];
		case BUF_BRICKS: return uint64_t(bricks) * GPU_ELEM_BYTES[b];
		case BUF_LEAF_MASKS: return uint64_t(leaves) * GPU_ELEM_BYTES[b];
		case BUF_LEAF_DATA: return uint64_t(leaves) * GPU_ELEM_BYTES[b];
		case BUF_PAYLOAD: return uint64_t(payload) * GPU_ELEM_BYTES[b];
		default: return 0;
	}
}

uint64_t GpuCapacity::total_bytes() const {
	uint64_t t = 0;
	for (int b = 0; b < BUF_COUNT; ++b) {
		t += bytes(GpuBuffer(b));
	}
	return t;
}

void UploadBatch::coalesce() {
	if (ranges.size() < 2) {
		return;
	}
	std::stable_sort(ranges.begin(), ranges.end(), [](const UploadRange &a, const UploadRange &b) {
		return a.buffer != b.buffer ? a.buffer < b.buffer : a.offset < b.offset;
	});
	std::vector<UploadRange> merged;
	merged.reserve(ranges.size());
	for (UploadRange &r : ranges) {
		if (!merged.empty()) {
			UploadRange &m = merged.back();
			if (m.buffer == r.buffer && uint64_t(m.offset) + m.bytes.size() == r.offset) {
				m.bytes.insert(m.bytes.end(), r.bytes.begin(), r.bytes.end());
				continue;
			}
		}
		merged.push_back(std::move(r));
	}
	ranges.swap(merged);
}

// ---------------------------------------------------------------------------------------------
// GpuPacker

namespace {

template <class T>
void emit(UploadBatch &out, GpuBuffer buf, uint32_t elem_index, const T *data, size_t count) {
	UploadRange r;
	r.buffer = buf;
	r.offset = elem_index * GPU_ELEM_BYTES[buf];
	r.bytes.resize(count * sizeof(T));
	std::memcpy(r.bytes.data(), data, r.bytes.size());
	out.total_bytes += r.bytes.size();
	out.ranges.push_back(std::move(r));
}

} // namespace

GpuPacker::GpuPacker(const GpuCapacity &cap) :
		cap_(cap), refs_(cap.refs), leaves_(cap.leaves), payload_(cap.payload) {
	brick_allocs_.assign(cap.bricks, BrickAlloc());
	slot_state_.assign(cap.sector_slots, -1);
}

void GpuPacker::end_frame() {
	refs_.end_frame();
	leaves_.end_frame();
	payload_.end_frame();
	free_brick_slots_.insert(free_brick_slots_.end(), pending_brick_slots_.begin(), pending_brick_slots_.end());
	pending_brick_slots_.clear();
}

void GpuPacker::free_gpu_brick(uint32_t gslot) {
	BrickAlloc &a = brick_allocs_[gslot];
	leaves_.free(a.leaf_off, a.leaf_n);
	payload_.free(a.payload_off, a.payload_n);
	a = BrickAlloc();
	pending_brick_slots_.push_back(gslot);
	bricks_live_--;
}

uint32_t GpuPacker::pack_brick(const Brick &b, UploadBatch &out) {
	uint32_t gslot;
	if (!free_brick_slots_.empty()) {
		gslot = free_brick_slots_.back();
		free_brick_slots_.pop_back();
	} else if (brick_top_ < cap_.bricks) {
		gslot = brick_top_++;
	} else {
		return RangeAlloc::NONE;
	}
	const uint32_t n = uint32_t(b.leaf_occ.size());
	const uint32_t pn = b.block_uints();
	const uint32_t loff = leaves_.alloc(n);
	const uint32_t poff = loff == RangeAlloc::NONE ? RangeAlloc::NONE : payload_.alloc(pn);
	if (loff == RangeAlloc::NONE || poff == RangeAlloc::NONE) {
		leaves_.free(loff, loff == RangeAlloc::NONE ? 0 : n);
		pending_brick_slots_.push_back(gslot);
		return RangeAlloc::NONE;
	}
	brick_allocs_[gslot] = { loff, n, poff, pn };
	bricks_live_++;

	// Leaf masks as uvec2 {lo, hi}: a little-endian uint64 already is.
	emit(out, BUF_LEAF_MASKS, loff, b.leaf_occ.data(), n);

	// Leaf data: payload offsets are relative to the voxel bytes on the CPU; on the GPU to the
	// block start, after the count and palette (gpu_layout.h, buffer 5).
	const uint32_t header_bytes = (1u + uint32_t(b.palette.size())) * 4u;
	std::vector<uint32_t> data(b.leaf_data);
	for (uint32_t &d : data) {
		if (!(d & UNIFORM_FLAG)) {
			d += header_bytes;
		}
	}
	emit(out, BUF_LEAF_DATA, loff, data.data(), n);

	std::vector<uint32_t> block(pn, 0);
	block[0] = uint32_t(b.palette.size());
	std::copy(b.palette.begin(), b.palette.end(), block.begin() + 1);
	if (!b.voxels.empty()) {
		std::memcpy(reinterpret_cast<uint8_t *>(block.data()) + header_bytes, b.voxels.data(), b.voxels.size());
	}
	emit(out, BUF_PAYLOAD, poff, block.data(), pn);

	const uint32_t node[8] = { uint32_t(b.leaf_mask), uint32_t(b.leaf_mask >> 32), loff, poff | (b.direct ? DIRECT_FLAG : 0u),
		uint32_t(b.fill_mask), uint32_t(b.fill_mask >> 32), b.fill_value, 0u };
	emit(out, BUF_BRICKS, gslot, node, 8);
	out.bricks++;
	return gslot;
}

void GpuPacker::release_slot(uint32_t slot) {
	const int32_t si = slot_state_[slot];
	if (si < 0) {
		return;
	}
	SectorState &st = states_[si];
	for (uint32_t g : st.gpu_brick) {
		if (g != RangeAlloc::NONE) {
			free_gpu_brick(g);
		}
	}
	refs_.free(st.refs_off, st.refs_n);
	free_states_.push_back(si);
	slot_state_[slot] = -1;
}

size_t GpuPacker::pack(World &w, size_t byte_cap, UploadBatch &out) {
	end_frame();
	const size_t start = out.total_bytes;
	uint32_t slot;
	uint64_t bits;
	while (out.total_bytes - start < byte_cap && w.pop_dirty_slot(slot, bits)) {
		const uint32_t t = w.top(slot);
		out.sectors++;
		if (t == 0 || (t & UNIFORM_FLAG)) {
			release_slot(slot);
			const uint32_t node[4] = { 0, 0, 0, t };
			emit(out, BUF_SECTORS, slot, node, 4);
			continue;
		}
		const Sector &s = w.sector(t - 1);
		int32_t si = slot_state_[slot];
		if (si < 0) {
			if (!free_states_.empty()) {
				si = free_states_.back();
				free_states_.pop_back();
			} else {
				si = int32_t(states_.size());
				states_.emplace_back();
			}
			SectorState &fresh = states_[si];
			fresh.refs_off = RangeAlloc::NONE;
			fresh.refs_n = 0;
			std::fill(std::begin(fresh.gpu_brick), std::end(fresh.gpu_brick), RangeAlloc::NONE);
			slot_state_[slot] = si;
		}
		uint32_t refs[64];
		uint32_t nrefs = 0;
		for (int bi = 0; bi < 64; ++bi) {
			uint32_t &g = states_[si].gpu_brick[bi];
			const bool present = (s.brick_mask & bit64(bi)) != 0;
			const uint32_t ref = present ? s.refs[popc_below(s.brick_mask, bi)] : 0;
			const bool mixed = present && !(ref & UNIFORM_FLAG);
			const bool dirty = (bits & bit64(bi)) != 0;
			if (dirty || !mixed || g == RangeAlloc::NONE) {
				if (g != RangeAlloc::NONE && (dirty || !mixed)) {
					free_gpu_brick(g);
					g = RangeAlloc::NONE;
				}
				if (mixed && g == RangeAlloc::NONE) {
					g = pack_brick(w.brick(ref), out);
					if (g == RangeAlloc::NONE) {
						overflows_++;
					}
				}
			}
			if (present) {
				refs[nrefs++] = mixed ? (g == RangeAlloc::NONE ? (UNIFORM_FLAG | OVERFLOW_VALUE) : g) : ref;
			}
		}
		SectorState &st = states_[si];
		if (st.refs_n != nrefs) {
			refs_.free(st.refs_off, st.refs_n);
			st.refs_off = refs_.alloc(nrefs);
			st.refs_n = st.refs_off == RangeAlloc::NONE ? 0 : nrefs;
		}
		if (st.refs_off == RangeAlloc::NONE) {
			// No room for the sector's refs: draw the whole sector as the overflow colour.
			overflows_++;
			const uint32_t node[4] = { 0, 0, 0, UNIFORM_FLAG | OVERFLOW_VALUE };
			emit(out, BUF_SECTORS, slot, node, 4);
			continue;
		}
		emit(out, BUF_REFS, st.refs_off, refs, nrefs);
		const uint32_t node[4] = { uint32_t(s.brick_mask), uint32_t(s.brick_mask >> 32), st.refs_off, SECTOR_HAS_BRICKS };
		emit(out, BUF_SECTORS, slot, node, 4);
	}
	return out.total_bytes - start;
}

GpuPacker::Stats GpuPacker::stats() const {
	Stats s;
	s.bricks_live = bricks_live_;
	s.refs_used = refs_.used_units();
	s.leaves_used = leaves_.used_units();
	s.payload_used = payload_.used_units();
	s.refs_reserved = refs_.reserved_units();
	s.leaves_reserved = leaves_.reserved_units();
	s.payload_reserved = payload_.reserved_units();
	s.gpu_bytes_reserved = uint64_t(cap_.sector_slots) * 16 + s.refs_reserved * 4 + bricks_live_ * 32 + s.leaves_reserved * 12 + s.payload_reserved * 4;
	s.overflows = overflows_;
	return s;
}

} // namespace vox
