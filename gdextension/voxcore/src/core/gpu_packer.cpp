// Engine-agnostic. NO Godot headers here.
#include "core/gpu_packer.h"

#include <algorithm>
#include <bit>
#include <chrono>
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
		case BUF_RINGS: return uint64_t(rings) * GPU_ELEM_BYTES[b];
		case BUF_GEN_STATE: return gen.first_ring ? uint64_t(gen.state_uints()) * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_JOBS: return gen.first_ring ? uint64_t(2 * GEN_MAX_SECTORS) * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_OPS: return gen.first_ring ? uint64_t(GEN_MAX_OPS) * 2 * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_DELTAS: return gen.first_ring ? (uint64_t(GEN_MAX_OPS) + GEN_PIECE_UINTS + 2ull * GEN_DELTA_UINTS) * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_RECS: return gen.first_ring ? uint64_t(GEN_MAX_SECTORS) * 64 * GEN_REC_UINTS * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_OPLIST: return gen.first_ring ? uint64_t(GEN_OPLIST_MAX) * GPU_ELEM_BYTES[b] : 0;
		case BUF_GEN_SCRATCH: return gen.first_ring ? uint64_t(gen.slots) * GEN_SCRATCH_COLUMN * GPU_ELEM_BYTES[b] : 0;  // 256 columns x 16 per 4096 slots
		default: return 0;
	}
}

uint64_t GpuCapacity::total_bytes() const {
	uint64_t t = 0;
	for (int b = 0; b < BUF_ALL; ++b) {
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
		cap_(cap) {
	// With GPU generation the packer owns only the low part of each pool.
	if (cap_.gen.first_ring) {
		cap_.refs = cap.gen.refs_base;
		cap_.bricks = cap.gen.bricks_base;
		cap_.leaves = cap.gen.leaves_base;
		cap_.payload = cap.gen.payload_base;
	}
	refs_.reset(cap_.refs);
	leaves_.reset(cap_.leaves);
	payload_.reset(cap_.payload);
	brick_allocs_.assign(cap_.bricks, BrickAlloc());
	slot_state_.assign(cap.sector_slots, -1);
	if (cap.world_nx > 0 && cap.world_nz > 0 && cap.heights >= heights_layout(cap.world_nx, cap.world_nz).total) {
		add_region(cap.world_nx, int(cap.sector_slots / uint32_t(cap.world_nx * cap.world_nz)), cap.world_nz, 0, 0, 0);
	}
}

int GpuPacker::add_region(int nx, int ny, int nz, uint32_t slot_base, uint32_t heights_base, int32_t empty_height) {
	Region rg;
	rg.nx = nx;
	rg.ny = ny;
	rg.nz = nz;
	rg.slot_base = slot_base;
	rg.heights_base = heights_base;
	rg.empty_height = empty_height;
	rg.hl = heights_layout(nx, nz);
	rg.heights.assign(rg.hl.total, uint32_t(empty_height));
	rg.column_dirty.assign(size_t(nx) * nz, 0);
	regions_.push_back(std::move(rg));
	return int(regions_.size() - 1);
}

void GpuPacker::emit_ring_window(int ring, const int32_t lo[3], const int32_t hi[3], int32_t level, UploadBatch &out) {
	const int32_t v[8] = { lo[0], lo[1], lo[2], level, hi[0], hi[1], hi[2], 0 };
	emit(out, BUF_RINGS, uint32_t(ring), v, 8);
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

size_t GpuPacker::pack(World &w, size_t byte_cap, UploadBatch &out, int region, double time_budget_ms) {
	const size_t start = out.total_bytes;
	const auto t_start = std::chrono::steady_clock::now();
	if (region < 0 || region >= int(regions_.size())) {
		return 0;
	}
	Region &rg = regions_[region];
	uint32_t lslot;
	uint64_t bits;
	while (out.total_bytes - start < byte_cap && !(time_budget_ms > 0.0 && std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t_start).count() > time_budget_ms) && w.pop_dirty_slot(lslot, bits)) {
		const uint32_t t = w.top(lslot);
		const uint32_t slot = rg.slot_base + lslot;  // global sector slot
		out.sectors++;
		{
			const uint32_t col = (lslot % uint32_t(w.nx())) + uint32_t(w.nx()) * (lslot / uint32_t(w.nx() * w.ny()));
			if (col < rg.column_dirty.size() && !rg.column_dirty[col]) {
				rg.column_dirty[col] = 1;
				rg.dirty_columns.push_back(col);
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
	update_heights(w, rg, out);
	return out.total_bytes - start;
}

void GpuPacker::update_heights(const World &w, Region &rg, UploadBatch &out) {
	if (rg.dirty_columns.empty() || rg.heights.empty()) {
		return;
	}
	const int nx = w.nx(), ny = w.ny();
	auto brick_column_height = [&](int bx, int bz) -> uint32_t {
		const int sx = bx >> 2, sz = bz >> 2;
		// Absolute sector layers from the top down; local layer = absolute mod ny.
		for (int32_t ay = rg.y_lo + ny - 1; ay >= rg.y_lo; --ay) {
			const int sy = int(((ay % ny) + ny) % ny);
			const uint32_t t = w.top(w.top_slot(sx, sy, sz));
			if (t == 0) {
				continue;
			}
			if (t & UNIFORM_FLAG) {
				return uint32_t((ay + 1) * SECTOR_VOX);
			}
			const Sector &s = w.sector(t - 1);
			for (int by = 3; by >= 0; --by) {
				const int bi = child_index(bx & 3, by, bz & 3);
				if (!(s.brick_mask & bit64(bi))) {
					continue;
				}
				const uint32_t base = uint32_t((ay * 4 + by) * BRICK_VOX);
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
		return uint32_t(rg.empty_height);
	};
	const HeightsLayout &hl_ = rg.hl;
	const int32_t empty = rg.empty_height;
	auto cell = [&](int level, int x, int z) -> uint32_t & { return rg.heights[hl_.off[level] + uint32_t(z) * hl_.w[level] + x]; };
	auto hmax = [&](uint32_t a, uint32_t b) { return uint32_t(std::max(int32_t(a), int32_t(b))); };
	// Which cells of each level changed, to recompute bottom-up and emit.
	std::vector<uint32_t> touched[HEIGHT_LEVELS];
	for (uint32_t col : rg.dirty_columns) {
		rg.column_dirty[col] = 0;
		const int sx = int(col % uint32_t(nx)), sz = int(col / uint32_t(nx));
		uint32_t m = uint32_t(empty);
		for (int dz = 0; dz < 4; ++dz) {
			for (int dx = 0; dx < 4; ++dx) {
				const uint32_t hgt = brick_column_height(sx * 4 + dx, sz * 4 + dz);
				cell(0, sx * 4 + dx, sz * 4 + dz) = hgt;
				m = hmax(m, hgt);
			}
			emit(out, BUF_HEIGHTS, rg.heights_base + hl_.off[0] + uint32_t(sz * 4 + dz) * hl_.w[0] + sx * 4, &cell(0, sx * 4, sz * 4 + dz), 4);
		}
		cell(1, sx, sz) = m;
		touched[1].push_back(uint32_t(sz) * hl_.w[1] + sx);
	}
	rg.dirty_columns.clear();
	for (int level = 1; level < HEIGHT_LEVELS; ++level) {
		std::sort(touched[level].begin(), touched[level].end());
		touched[level].erase(std::unique(touched[level].begin(), touched[level].end()), touched[level].end());
		for (uint32_t i : touched[level]) {
			const int x = int(i % uint32_t(hl_.w[level])), z = int(i / uint32_t(hl_.w[level]));
			if (level > 1) {
				uint32_t m = uint32_t(empty);
				for (int dz = 0; dz < 4; ++dz) {
					for (int dx = 0; dx < 4; ++dx) {
						const int cx = x * 4 + dx, cz = z * 4 + dz;
						if (cx < hl_.w[level - 1] && cz < hl_.h[level - 1]) {
							m = hmax(m, cell(level - 1, cx, cz));
						}
					}
				}
				cell(level, x, z) = m;
			}
			emit(out, BUF_HEIGHTS, rg.heights_base + hl_.off[level] + i, &cell(level, x, z), 1);
			if (level + 1 < HEIGHT_LEVELS) {
				touched[level + 1].push_back(uint32_t(z / 4) * hl_.w[level + 1] + x / 4);
			}
		}
	}
}

void GpuPacker::fullness(double out[4]) const {
	const bool gen = cap_.gen.first_ring > 0;
	auto part = [](double n, uint32_t cap) { return cap > 0 ? n / double(cap) : 0.0; };
	out[0] = part(refs_.high_water(), refs_.capacity());
	out[1] = part(brick_top_, gen ? cap_.gen.bricks_base : cap_.bricks);
	out[2] = part(leaves_.high_water(), leaves_.capacity());
	out[3] = part(payload_.high_water(), payload_.capacity());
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
