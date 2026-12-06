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
		case BUF_HEIGHTS: return uint64_t(heights) * GPU_ELEM_BYTES[b];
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
	if (cap.world_nx > 0 && cap.world_nz > 0) {
		hl_ = heights_layout(cap.world_nx, cap.world_nz);
		if (cap.heights >= hl_.total) {
			heights_.assign(hl_.total, 0);
			column_dirty_.assign(size_t(cap.world_nx) * cap.world_nz, 0);
		}
	}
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
		{
			const uint32_t col = (slot % uint32_t(w.nx())) + uint32_t(w.nx()) * (slot / uint32_t(w.nx() * w.ny()));
			if (col < column_dirty_.size() && !column_dirty_[col]) {
				column_dirty_[col] = 1;
				dirty_columns_.push_back(col);
			}
		}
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
	update_heights(w, out);
	return out.total_bytes - start;
}

void GpuPacker::update_heights(const World &w, UploadBatch &out) {
	if (dirty_columns_.empty() || heights_.empty()) {
		return;
	}
	const int nx = w.nx(), ny = w.ny();
	auto brick_column_height = [&](int bx, int bz) -> uint32_t {
		const int sx = bx >> 2, sz = bz >> 2;
		for (int sy = ny - 1; sy >= 0; --sy) {
			const uint32_t t = w.top(w.top_slot(sx, sy, sz));
			if (t == 0) {
				continue;
			}
			if (t & UNIFORM_FLAG) {
				return uint32_t(sy + 1) * SECTOR_VOX;
			}
			const Sector &s = w.sector(t - 1);
			for (int by = 3; by >= 0; --by) {
				const int bi = child_index(bx & 3, by, bz & 3);
				if (!(s.brick_mask & bit64(bi))) {
					continue;
				}
				const uint32_t base = uint32_t(sy * 4 + by) * BRICK_VOX;
				const uint32_t ref = s.refs[popc_below(s.brick_mask, bi)];
				if (ref & UNIFORM_FLAG) {
					return base + BRICK_VOX;
				}
				// Voxel-exact top of a mixed brick: the highest occupied voxel row of its leaves.
				// (Brick-granular heights left the whole surface band unskippable.)
				const Brick &b = w.brick(ref);
				const uint64_t stored = b.stored_mask();
				uint32_t top = 0;
				for (uint64_t lm = b.leaf_mask; lm; lm &= lm - 1) {
					const int li = std::countr_zero(lm);
					const uint32_t ly = uint32_t((li >> 2) & 3);
					uint32_t row = 0;
					if (b.fill_mask & bit64(li)) {
						row = 4;
					} else {
						const uint64_t occ = b.leaf_occ[popc_below(stored, li)];
						// Voxel vi = x | y << 2 | z << 4: row y holds bits 4y..4y+3 of each 16-bit z slice.
						for (int y = 3; y >= 0; --y) {
							if (occ & (0x000F000F000F000Full << (4 * y))) {
								row = uint32_t(y) + 1;
								break;
							}
						}
					}
					top = std::max(top, ly * 4 + row);
				}
				return base + top;
			}
		}
		return 0;
	};
	auto cell = [&](int level, int x, int z) -> uint32_t & { return heights_[hl_.off[level] + uint32_t(z) * hl_.w[level] + x]; };
	// Which cells of each level changed, to recompute bottom-up and emit.
	std::vector<uint32_t> touched[HEIGHT_LEVELS];
	for (uint32_t col : dirty_columns_) {
		column_dirty_[col] = 0;
		const int sx = int(col % uint32_t(nx)), sz = int(col / uint32_t(nx));
		uint32_t m = 0;
		for (int dz = 0; dz < 4; ++dz) {
			for (int dx = 0; dx < 4; ++dx) {
				const uint32_t hgt = brick_column_height(sx * 4 + dx, sz * 4 + dz);
				cell(0, sx * 4 + dx, sz * 4 + dz) = hgt;
				m = std::max(m, hgt);
			}
			emit(out, BUF_HEIGHTS, hl_.off[0] + uint32_t(sz * 4 + dz) * hl_.w[0] + sx * 4, &cell(0, sx * 4, sz * 4 + dz), 4);
		}
		cell(1, sx, sz) = m;
		touched[1].push_back(uint32_t(sz) * hl_.w[1] + sx);
	}
	dirty_columns_.clear();
	for (int level = 1; level < HEIGHT_LEVELS; ++level) {
		std::sort(touched[level].begin(), touched[level].end());
		touched[level].erase(std::unique(touched[level].begin(), touched[level].end()), touched[level].end());
		for (uint32_t i : touched[level]) {
			const int x = int(i % uint32_t(hl_.w[level])), z = int(i / uint32_t(hl_.w[level]));
			if (level > 1) {
				uint32_t m = 0;
				for (int dz = 0; dz < 4; ++dz) {
					for (int dx = 0; dx < 4; ++dx) {
						const int cx = x * 4 + dx, cz = z * 4 + dz;
						if (cx < hl_.w[level - 1] && cz < hl_.h[level - 1]) {
							m = std::max(m, cell(level - 1, cx, cz));
						}
					}
				}
				cell(level, x, z) = m;
			}
			emit(out, BUF_HEIGHTS, hl_.off[level] + i, &cell(level, x, z), 1);
			if (level + 1 < HEIGHT_LEVELS) {
				touched[level + 1].push_back(uint32_t(z / 4) * hl_.w[level + 1] + x / 4);
			}
		}
	}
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
