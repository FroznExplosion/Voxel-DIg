// Engine-agnostic. NO Godot headers here.
#include "core/world.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>

namespace vox {

// ---------------------------------------------------------------------------------------------
// Brick encoding

void Brick::clear() {
	leaf_mask = 0;
	fill_mask = 0;
	fill_value = 0;
	leaf_occ.clear();
	leaf_data.clear();
	palette.clear();
	voxels.clear();
	direct = false;
}

size_t Brick::heap_bytes() const {
	return sizeof(Brick) + leaf_occ.capacity() * 8 + leaf_data.capacity() * 4 + palette.capacity() * 4 + voxels.capacity();
}

namespace {

// Voxel (vx, vy, vz) of leaf (lx, ly, lz) in a dense brick.
inline int leaf_voxel_dense(int li, int vi) {
	const int lx = li & 3, ly = (li >> 2) & 3, lz = li >> 4;
	const int vx = vi & 3, vy = (vi >> 2) & 3, vz = vi >> 4;
	return dense_index(lx * 4 + vx, ly * 4 + vy, lz * 4 + vz);
}

// Dense offsets of the 64 voxels of each of the 64 leaves, so encode and decode do no index math.
struct LeafTable {
	uint16_t off[64][64];
	LeafTable() {
		for (int li = 0; li < 64; ++li) {
			for (int vi = 0; vi < 64; ++vi) {
				off[li][vi] = uint16_t(leaf_voxel_dense(li, vi));
			}
		}
	}
};
const LeafTable g_leaf;

// A small open-addressed value -> palette index map, on the stack.
struct PaletteMap {
	static constexpr int CAP = 1024;  // > 4 x 256, so probes stay short
	uint32_t key[CAP];
	uint16_t idx[CAP];
	PaletteMap() { std::memset(key, 0, sizeof(key)); }
	// Returns the index, inserting if new; -1 when the palette would exceed 256.
	int find_or_add(Value v, std::vector<uint32_t> &palette) {
		uint32_t h = (v * 2654435761u) >> 22;  // 10 bits
		for (;;) {
			const uint32_t k = key[h];
			if (k == v + 1) {
				return idx[h];
			}
			if (k == 0) {
				if (palette.size() >= 256) {
					return -1;
				}
				key[h] = v + 1;
				idx[h] = uint16_t(palette.size());
				palette.push_back(v);
				return idx[h];
			}
			h = (h + 1) & (CAP - 1);
		}
	}
};

} // namespace

NodeKind encode_brick(const Value *d, Brick &b, Value &uniform) {
	b.clear();
	uint64_t occ[64];
	Value first[64];
	bool leaf_uniform[64];
	bool all_uniform_same = true;
	Value brick_value = 0;
	for (int li = 0; li < 64; ++li) {
		uint64_t m = 0;
		Value f = 0;
		bool same = true;
		const uint16_t *off = g_leaf.off[li];
		for (int vi = 0; vi < 64; ++vi) {
			const Value v = d[off[vi]];
			if (v) {
				if (!m) {
					f = v;
				} else if (v != f) {
					same = false;
				}
				m |= bit64(vi);
			}
		}
		occ[li] = m;
		first[li] = f;
		leaf_uniform[li] = (m == ~uint64_t(0)) && same;
		if (m) {
			b.leaf_mask |= bit64(li);
		}
		if (!leaf_uniform[li] || (li > 0 && f != brick_value)) {
			all_uniform_same = false;
		}
		if (li == 0) {
			brick_value = f;
		}
	}
	if (b.leaf_mask == 0) {
		return NodeKind::Empty;
	}
	if (all_uniform_same && leaf_uniform[0]) {
		uniform = brick_value;
		b.clear();
		return NodeKind::Uniform;
	}

	// The fill value: the most common value among full one-value leaves. Those leaves get no entry.
	{
		Value cand[8];
		int count[8];
		int nc = 0;
		for (int li = 0; li < 64; ++li) {
			if (!leaf_uniform[li]) {
				continue;
			}
			int k = 0;
			while (k < nc && cand[k] != first[li]) {
				++k;
			}
			if (k == nc) {
				if (nc == 8) {
					continue;
				}
				cand[nc] = first[li];
				count[nc++] = 0;
			}
			count[k]++;
		}
		int best = -1;
		for (int k = 0; k < nc; ++k) {
			if (best < 0 || count[k] > count[best]) {
				best = k;
			}
		}
		if (best >= 0) {
			b.fill_value = cand[best];
			for (int li = 0; li < 64; ++li) {
				if (leaf_uniform[li] && first[li] == b.fill_value) {
					b.fill_mask |= bit64(li);
				}
			}
		}
	}
	const int n = std::popcount(b.stored_mask());
	b.leaf_occ.reserve(n);
	b.leaf_data.reserve(n);

	// Palette over the voxels of non-uniform leaves; overflow past 256 entries -> direct mode.
	PaletteMap map;
	for (int li = 0; li < 64 && !b.direct; ++li) {
		if (!occ[li] || leaf_uniform[li]) {
			continue;
		}
		const uint16_t *off = g_leaf.off[li];
		for (uint64_t m = occ[li]; m; m &= m - 1) {
			if (map.find_or_add(d[off[std::countr_zero(m)]], b.palette) < 0) {
				b.direct = true;
				b.palette.clear();
				break;
			}
		}
	}

	PaletteMap index;  // second map, rebuilt in the same order, gives the same indices
	std::vector<uint32_t> scratch;
	for (int li = 0; li < 64; ++li) {
		if (!occ[li] || (b.fill_mask & bit64(li))) {
			continue;
		}
		b.leaf_occ.push_back(occ[li]);
		if (leaf_uniform[li]) {
			b.leaf_data.push_back(UNIFORM_FLAG | first[li]);
			continue;
		}
		b.leaf_data.push_back(uint32_t(b.voxels.size()));
		const uint16_t *off = g_leaf.off[li];
		for (uint64_t m = occ[li]; m; m &= m - 1) {
			const Value v = d[off[std::countr_zero(m)]];
			if (b.direct) {
				b.voxels.push_back(uint8_t(v & 0xFF));
				b.voxels.push_back(uint8_t((v >> 8) & 0xFF));
				b.voxels.push_back(uint8_t((v >> 16) & 0xFF));
			} else {
				b.voxels.push_back(uint8_t(index.find_or_add(v, scratch)));
			}
		}
	}
	return NodeKind::Mixed;
}

void decode_brick(const Brick &b, Value *d) {
	std::memset(d, 0, sizeof(Value) * BRICK_VOXELS);
	for (uint64_t fm = b.fill_mask; fm; fm &= fm - 1) {
		const uint16_t *off = g_leaf.off[std::countr_zero(fm)];
		for (int vi = 0; vi < 64; ++vi) {
			d[off[vi]] = b.fill_value;
		}
	}
	int p = 0;
	for (uint64_t lm = b.stored_mask(); lm; lm &= lm - 1, ++p) {
		const int li = std::countr_zero(lm);
		const uint64_t occ = b.leaf_occ[p];
		const uint32_t data = b.leaf_data[p];
		const uint16_t *off = g_leaf.off[li];
		if (data & UNIFORM_FLAG) {
			const Value v = data & VALUE_MASK;
			for (int vi = 0; vi < 64; ++vi) {
				d[off[vi]] = v;
			}
			continue;
		}
		uint32_t at = data;
		for (uint64_t m = occ; m; m &= m - 1) {
			const int vi = std::countr_zero(m);
			if (b.direct) {
				d[off[vi]] = uint32_t(b.voxels[at]) | (uint32_t(b.voxels[at + 1]) << 8) | (uint32_t(b.voxels[at + 2]) << 16);
				at += 3;
			} else {
				d[off[vi]] = b.palette[b.voxels[at]];
				at += 1;
			}
		}
	}
}

// ---------------------------------------------------------------------------------------------
// World

World::World(int nx, int ny, int nz) :
		nx_(nx), ny_(ny), nz_(nz) {
	const size_t slots = size_t(nx) * ny * nz;
	top_.assign(slots, 0);
	dirty_bits_.assign(slots, 0);
	sectors_.reserve(1024);
	bricks_.reserve(4096);
}

bool World::in_bounds(int x, int y, int z) const {
	const IVec3 s = size_voxels();
	return x >= 0 && y >= 0 && z >= 0 && x < s.x && y < s.y && z < s.z;
}

void World::sector_occupancy(uint32_t slot, SectorOccupancy &out) const {
	const uint32_t t = top_[slot];
	if (t == 0 || (t & UNIFORM_FLAG)) {
		std::memset(out.rows, t ? 0xFF : 0x00, sizeof(out.rows));
		return;
	}
	std::memset(out.rows, 0, sizeof(out.rows));
	const Sector &s = sectors_[t - 1];
	for (uint64_t bm = s.brick_mask; bm; bm &= bm - 1) {
		const int bi = std::countr_zero(bm);
		const int ox = (bi & 3) * BRICK_VOX, oy = ((bi >> 2) & 3) * BRICK_VOX, oz = (bi >> 4) * BRICK_VOX;
		const uint32_t ref = s.refs[popc_below(s.brick_mask, bi)];
		if (ref & UNIFORM_FLAG) {
			const uint64_t m = uint64_t(0xFFFF) << ox;
			for (int z = oz; z < oz + BRICK_VOX; ++z) {
				for (int y = oy; y < oy + BRICK_VOX; ++y) {
					out.rows[occ_row(y, z)] |= m;
				}
			}
			continue;
		}
		const Brick &b = bricks_[ref];
		const uint64_t stored = b.stored_mask();
		for (uint64_t lm = b.leaf_mask; lm; lm &= lm - 1) {
			const int li = std::countr_zero(lm);
			const uint64_t occ = (b.fill_mask & bit64(li)) ? ~uint64_t(0) : b.leaf_occ[popc_below(stored, li)];
			const int lx = ox + (li & 3) * LEAF_VOX, ly = oy + ((li >> 2) & 3) * LEAF_VOX, lz = oz + (li >> 4) * LEAF_VOX;
			// Leaf bit v = x | y << 2 | z << 4: each (y, z) of the leaf is 4 consecutive bits along x.
			for (int z = 0; z < LEAF_VOX; ++z) {
				for (int y = 0; y < LEAF_VOX; ++y) {
					const uint64_t bits = (occ >> ((y << 2) | (z << 4))) & 0xF;
					out.rows[occ_row(ly + y, lz + z)] |= bits << lx;
				}
			}
		}
	}
}

Value World::get(int x, int y, int z) const {
	if (!in_bounds(x, y, z)) {
		return 0;
	}
	const uint32_t t = top_[top_slot(x >> 6, y >> 6, z >> 6)];
	if (t == 0) {
		return 0;
	}
	if (t & UNIFORM_FLAG) {
		return t & VALUE_MASK;
	}
	const Sector &s = sectors_[t - 1];
	const int bi = child_index((x >> 4) & 3, (y >> 4) & 3, (z >> 4) & 3);
	if (!(s.brick_mask & bit64(bi))) {
		return 0;
	}
	const uint32_t ref = s.refs[popc_below(s.brick_mask, bi)];
	if (ref & UNIFORM_FLAG) {
		return ref & VALUE_MASK;
	}
	const Brick &b = bricks_[ref];
	const int li = child_index((x >> 2) & 3, (y >> 2) & 3, (z >> 2) & 3);
	if (!(b.leaf_mask & bit64(li))) {
		return 0;
	}
	if (b.fill_mask & bit64(li)) {
		return b.fill_value;
	}
	const int p = popc_below(b.stored_mask(), li);
	const uint64_t occ = b.leaf_occ[p];
	const int vi = child_index(x & 3, y & 3, z & 3);
	if (!(occ & bit64(vi))) {
		return 0;
	}
	const uint32_t data = b.leaf_data[p];
	if (data & UNIFORM_FLAG) {
		return data & VALUE_MASK;
	}
	const int k = popc_below(occ, vi);
	if (b.direct) {
		const uint32_t at = data + 3 * k;
		return uint32_t(b.voxels[at]) | (uint32_t(b.voxels[at + 1]) << 8) | (uint32_t(b.voxels[at + 2]) << 16);
	}
	return b.palette[b.voxels[data + k]];
}

void World::mark_dirty(uint32_t slot, uint64_t bits) {
	if (!bits) {
		return;
	}
	if (dirty_bits_[slot] == 0) {
		dirty_queue_.push_back(slot);
	}
	dirty_bits_[slot] |= bits;
}

bool World::pop_dirty_slot(uint32_t &slot, uint64_t &brick_bits) {
	if (dirty_head_ >= dirty_queue_.size()) {
		dirty_queue_.clear();
		dirty_head_ = 0;
		return false;
	}
	slot = dirty_queue_[dirty_head_++];
	brick_bits = dirty_bits_[slot];
	dirty_bits_[slot] = 0;
	if (dirty_head_ >= dirty_queue_.size()) {
		dirty_queue_.clear();
		dirty_head_ = 0;
	}
	return true;
}

void World::mark_all_dirty() {
	for (uint32_t slot = 0; slot < top_.size(); ++slot) {
		mark_dirty(slot, ~uint64_t(0));
	}
}

uint32_t World::alloc_sector() {
	if (!free_sectors_.empty()) {
		const uint32_t id = free_sectors_.back();
		free_sectors_.pop_back();
		return id;
	}
	sectors_.emplace_back();
	return uint32_t(sectors_.size() - 1);
}

void World::free_sector(uint32_t id) {
	Sector &s = sectors_[id];
	for (uint32_t ref : s.refs) {
		if (!(ref & UNIFORM_FLAG)) {
			free_brick(ref);
		}
	}
	s.brick_mask = 0;
	std::vector<uint32_t>().swap(s.refs);
	free_sectors_.push_back(id);
}

uint32_t World::alloc_brick() {
	if (!free_bricks_.empty()) {
		const uint32_t id = free_bricks_.back();
		free_bricks_.pop_back();
		return id;
	}
	bricks_.emplace_back();
	return uint32_t(bricks_.size() - 1);
}

void World::free_brick(uint32_t id) {
	// Give the memory back: the pool keeps the slot, not the payload.
	bricks_[id] = Brick();
	free_bricks_.push_back(id);
}

uint32_t World::expand_slot(uint32_t slot) {
	const uint32_t t = top_[slot];
	if (t != 0 && !(t & UNIFORM_FLAG)) {
		return t - 1;
	}
	const uint32_t id = alloc_sector();
	Sector &s = sectors_[id];
	if (t & UNIFORM_FLAG) {
		s.brick_mask = ~uint64_t(0);
		s.refs.assign(64, t);
	} else {
		s.brick_mask = 0;
		s.refs.clear();
	}
	top_[slot] = id + 1;
	return id;
}

void World::normalize_slot(uint32_t slot) {
	const uint32_t t = top_[slot];
	if (t == 0 || (t & UNIFORM_FLAG)) {
		return;
	}
	Sector &s = sectors_[t - 1];
	if (s.brick_mask == 0) {
		free_sector(t - 1);
		top_[slot] = 0;
		return;
	}
	if (s.brick_mask == ~uint64_t(0)) {
		const uint32_t r0 = s.refs[0];
		if (!(r0 & UNIFORM_FLAG)) {
			return;
		}
		for (uint32_t r : s.refs) {
			if (r != r0) {
				return;
			}
		}
		free_sector(t - 1);
		top_[slot] = r0;
	}
}

void World::set_slot_uniform(uint32_t slot, Value v) {
	const uint32_t t = top_[slot];
	if (t != 0 && !(t & UNIFORM_FLAG)) {
		free_sector(t - 1);
	}
	top_[slot] = v ? (UNIFORM_FLAG | v) : 0;
	mark_dirty(slot, ~uint64_t(0));
}

void World::put_ref(Sector &s, int bi, bool present, uint32_t ref) {
	const bool had = (s.brick_mask & bit64(bi)) != 0;
	const int p = popc_below(s.brick_mask, bi);
	if (had) {
		const uint32_t old = s.refs[p];
		if (!(old & UNIFORM_FLAG) && old != ref) {
			free_brick(old);
		}
		if (present) {
			s.refs[p] = ref;
		} else {
			s.refs.erase(s.refs.begin() + p);
			s.brick_mask &= ~bit64(bi);
		}
	} else if (present) {
		s.refs.insert(s.refs.begin() + p, ref);
		s.brick_mask |= bit64(bi);
	}
}

void World::store_brick(uint32_t slot, int bi, NodeKind kind, Value uniform, Brick *mixed) {
	const uint32_t t = top_[slot];
	// Nothing to do if the slot already is exactly what is being written.
	if (kind != NodeKind::Mixed && (t == 0 || (t & UNIFORM_FLAG))) {
		const Value cur = t & VALUE_MASK;
		if ((kind == NodeKind::Empty && t == 0) || (kind == NodeKind::Uniform && t != 0 && cur == uniform)) {
			return;
		}
	}
	const uint32_t sid = expand_slot(slot);
	Sector &s = sectors_[sid];
	if (kind == NodeKind::Empty) {
		put_ref(s, bi, false, 0);
	} else if (kind == NodeKind::Uniform) {
		put_ref(s, bi, true, UNIFORM_FLAG | uniform);
	} else {
		// Reuse the brick already there, if any, else a new one.
		const bool had = (s.brick_mask & bit64(bi)) != 0;
		uint32_t id;
		if (had && !(s.refs[popc_below(s.brick_mask, bi)] & UNIFORM_FLAG)) {
			id = s.refs[popc_below(s.brick_mask, bi)];
		} else {
			id = alloc_brick();
		}
		std::swap(bricks_[id], *mixed);
		put_ref(sectors_[sid], bi, true, id);
	}
	mark_dirty(slot, bit64(bi));
	normalize_slot(slot);
}

void World::read_brick(uint32_t slot, int bi, Value *dense) const {
	const uint32_t t = top_[slot];
	Value fill = 0;
	if (t & UNIFORM_FLAG) {
		fill = t & VALUE_MASK;
	} else if (t != 0) {
		const Sector &s = sectors_[t - 1];
		if (s.brick_mask & bit64(bi)) {
			const uint32_t ref = s.refs[popc_below(s.brick_mask, bi)];
			if (ref & UNIFORM_FLAG) {
				fill = ref & VALUE_MASK;
			} else {
				decode_brick(bricks_[ref], dense);
				return;
			}
		}
	}
	std::fill(dense, dense + BRICK_VOXELS, fill);
}

void World::write_brick(uint32_t slot, int bi, const Value *dense) {
	Brick b;
	Value u = 0;
	const NodeKind kind = encode_brick(dense, b, u);
	store_brick(slot, bi, kind, u, &b);
}

void World::set_brick_uniform(uint32_t slot, int bi, Value v) {
	store_brick(slot, bi, v ? NodeKind::Uniform : NodeKind::Empty, v, nullptr);
}

void World::set(int x, int y, int z, Value v) {
	if (!in_bounds(x, y, z) || get(x, y, z) == v) {
		return;
	}
	const uint32_t slot = top_slot(x >> 6, y >> 6, z >> 6);
	const int bi = child_index((x >> 4) & 3, (y >> 4) & 3, (z >> 4) & 3);
	std::unique_ptr<Value[]> dense(new Value[BRICK_VOXELS]);
	read_brick(slot, bi, dense.get());
	dense[dense_index(x & 15, y & 15, z & 15)] = v;
	write_brick(slot, bi, dense.get());
}

namespace {

struct BrickRange {
	IVec3 lo, hi;  // brick coordinates [lo, hi)
};

BrickRange brick_range(IVec3 lo, IVec3 hi) {
	auto div_floor = [](int a) { return a >= 0 ? a / BRICK_VOX : -((-a + BRICK_VOX - 1) / BRICK_VOX); };
	auto div_ceil = [](int a) { return a >= 0 ? (a + BRICK_VOX - 1) / BRICK_VOX : -((-a) / BRICK_VOX); };
	return { { div_floor(lo.x), div_floor(lo.y), div_floor(lo.z) }, { div_ceil(hi.x), div_ceil(hi.y), div_ceil(hi.z) } };
}

} // namespace

void World::fill_box(IVec3 lo, IVec3 hi, Value v) {
	const IVec3 s = size_voxels();
	lo = { std::max(lo.x, 0), std::max(lo.y, 0), std::max(lo.z, 0) };
	hi = { std::min(hi.x, s.x), std::min(hi.y, s.y), std::min(hi.z, s.z) };
	if (lo.x >= hi.x || lo.y >= hi.y || lo.z >= hi.z) {
		return;
	}
	std::unique_ptr<Value[]> dense(new Value[BRICK_VOXELS]);
	// Whole sectors inside the box are set in one go.
	for (int sz = lo.z / SECTOR_VOX; sz <= (hi.z - 1) / SECTOR_VOX; ++sz) {
		for (int sy = lo.y / SECTOR_VOX; sy <= (hi.y - 1) / SECTOR_VOX; ++sy) {
			for (int sx = lo.x / SECTOR_VOX; sx <= (hi.x - 1) / SECTOR_VOX; ++sx) {
				const uint32_t slot = top_slot(sx, sy, sz);
				const IVec3 so = { sx * SECTOR_VOX, sy * SECTOR_VOX, sz * SECTOR_VOX };
				if (so.x >= lo.x && so.y >= lo.y && so.z >= lo.z && so.x + SECTOR_VOX <= hi.x && so.y + SECTOR_VOX <= hi.y && so.z + SECTOR_VOX <= hi.z) {
					set_slot_uniform(slot, v);
					continue;
				}
				for (int bi = 0; bi < 64; ++bi) {
					const IVec3 bo = { so.x + (bi & 3) * BRICK_VOX, so.y + ((bi >> 2) & 3) * BRICK_VOX, so.z + (bi >> 4) * BRICK_VOX };
					const IVec3 a = { std::max(lo.x, bo.x), std::max(lo.y, bo.y), std::max(lo.z, bo.z) };
					const IVec3 b = { std::min(hi.x, bo.x + BRICK_VOX), std::min(hi.y, bo.y + BRICK_VOX), std::min(hi.z, bo.z + BRICK_VOX) };
					if (a.x >= b.x || a.y >= b.y || a.z >= b.z) {
						continue;
					}
					if (a.x == bo.x && a.y == bo.y && a.z == bo.z && b.x == bo.x + BRICK_VOX && b.y == bo.y + BRICK_VOX && b.z == bo.z + BRICK_VOX) {
						set_brick_uniform(slot, bi, v);
						continue;
					}
					read_brick(slot, bi, dense.get());
					for (int z = a.z; z < b.z; ++z) {
						for (int y = a.y; y < b.y; ++y) {
							for (int x = a.x; x < b.x; ++x) {
								dense[dense_index(x - bo.x, y - bo.y, z - bo.z)] = v;
							}
						}
					}
					write_brick(slot, bi, dense.get());
				}
			}
		}
	}
}

void World::fill_sphere(float cx, float cy, float cz, float r, Value v) {
	if (r <= 0.0f) {
		return;
	}
	const IVec3 s = size_voxels();
	const IVec3 lo = { std::max(0, int(std::floor(cx - r))), std::max(0, int(std::floor(cy - r))), std::max(0, int(std::floor(cz - r))) };
	const IVec3 hi = { std::min(s.x, int(std::ceil(cx + r)) + 1), std::min(s.y, int(std::ceil(cy + r)) + 1), std::min(s.z, int(std::ceil(cz + r)) + 1) };
	if (lo.x >= hi.x || lo.y >= hi.y || lo.z >= hi.z) {
		return;
	}
	const float r2 = r * r;
	const BrickRange br = brick_range(lo, hi);
	std::unique_ptr<Value[]> dense(new Value[BRICK_VOXELS]);
	for (int bz = br.lo.z; bz < br.hi.z; ++bz) {
		for (int by = br.lo.y; by < br.hi.y; ++by) {
			for (int bx = br.lo.x; bx < br.hi.x; ++bx) {
				const IVec3 bo = { bx * BRICK_VOX, by * BRICK_VOX, bz * BRICK_VOX };
				// Voxel centres of this brick span [bo + 0.5, bo + 15.5].
				const float x0 = bo.x + 0.5f, x1 = bo.x + 15.5f, y0 = bo.y + 0.5f, y1 = bo.y + 15.5f, z0 = bo.z + 0.5f, z1 = bo.z + 15.5f;
				const float dxn = std::max({ x0 - cx, 0.0f, cx - x1 }), dyn = std::max({ y0 - cy, 0.0f, cy - y1 }), dzn = std::max({ z0 - cz, 0.0f, cz - z1 });
				if (dxn * dxn + dyn * dyn + dzn * dzn > r2) {
					continue;  // no voxel centre of this brick is inside
				}
				const float dxf = std::max(std::fabs(x0 - cx), std::fabs(x1 - cx)), dyf = std::max(std::fabs(y0 - cy), std::fabs(y1 - cy)), dzf = std::max(std::fabs(z0 - cz), std::fabs(z1 - cz));
				const uint32_t slot = top_slot(bx >> 2, by >> 2, bz >> 2);
				const int bi = child_index(bx & 3, by & 3, bz & 3);
				if (dxf * dxf + dyf * dyf + dzf * dzf <= r2) {
					set_brick_uniform(slot, bi, v);  // every voxel centre is inside
					continue;
				}
				read_brick(slot, bi, dense.get());
				bool changed = false;
				for (int z = 0; z < BRICK_VOX; ++z) {
					const float dz = bo.z + z + 0.5f - cz;
					for (int y = 0; y < BRICK_VOX; ++y) {
						const float dy = bo.y + y + 0.5f - cy;
						const float dyz = dy * dy + dz * dz;
						if (dyz > r2) {
							continue;
						}
						for (int x = 0; x < BRICK_VOX; ++x) {
							const float dx = bo.x + x + 0.5f - cx;
							if (dx * dx + dyz <= r2) {
								Value &d = dense[dense_index(x, y, z)];
								if (d != v) {
									d = v;
									changed = true;
								}
							}
						}
					}
				}
				if (changed) {
					write_brick(slot, bi, dense.get());
				}
			}
		}
	}
}

void World::generate(const Generator &g, int threads) {
	threads = std::max(1, threads);
	const uint32_t slots = uint32_t(top_.size());
	std::atomic<uint32_t> next{ 0 };
	std::mutex pool_mutex;

	auto worker = [&]() {
		std::unique_ptr<Value[]> dense(new Value[BRICK_VOXELS]);
		std::vector<Brick> local;
		local.reserve(64);
		uint32_t refs[64];
		NodeKind kinds[64];
		for (;;) {
			const uint32_t slot = next.fetch_add(1);
			if (slot >= slots) {
				break;
			}
			const int sx = int(slot % nx_), sy = int((slot / nx_) % ny_), sz = int(slot / (nx_ * ny_));
			local.clear();
			bool all_same = true;
			uint32_t first_ref = 0;
			for (int bi = 0; bi < 64; ++bi) {
				const IVec3 o = { sx * SECTOR_VOX + (bi & 3) * BRICK_VOX, sy * SECTOR_VOX + ((bi >> 2) & 3) * BRICK_VOX, sz * SECTOR_VOX + (bi >> 4) * BRICK_VOX };
				Value u = 0;
				NodeKind k = g.classify_brick(o, u);
				if (k == NodeKind::Mixed) {
					g.fill_brick(o, dense.get());
					local.emplace_back();
					k = encode_brick(dense.get(), local.back(), u);
					if (k != NodeKind::Mixed) {
						local.pop_back();
					}
				}
				kinds[bi] = k;
				refs[bi] = k == NodeKind::Empty ? 0 : (k == NodeKind::Uniform ? (UNIFORM_FLAG | u) : uint32_t(local.size() - 1));
				const uint32_t key = k == NodeKind::Mixed ? 0xFFFFFFFFu : refs[bi];
				if (bi == 0) {
					first_ref = key;
				} else if (key != first_ref) {
					all_same = false;
				}
			}
			std::lock_guard<std::mutex> lock(pool_mutex);
			SectorBuild b;
			std::copy(std::begin(kinds), std::end(kinds), std::begin(b.kinds));
			std::copy(std::begin(refs), std::end(refs), std::begin(b.refs));
			b.bricks.swap(local);
			commit_sector(slot, b);
			local.swap(b.bricks);
		}
	};

	std::vector<std::thread> pool;
	for (int i = 1; i < threads; ++i) {
		pool.emplace_back(worker);
	}
	worker();
	for (std::thread &t : pool) {
		t.join();
	}
}

void World::commit_sector(uint32_t slot, SectorBuild &b) {
	bool all_same = true;
	uint32_t first = 0;
	for (int bi = 0; bi < 64; ++bi) {
		const uint32_t key = b.kinds[bi] == NodeKind::Mixed ? 0xFFFFFFFFu : (b.kinds[bi] == NodeKind::Empty ? 0u : b.refs[bi]);
		if (bi == 0) {
			first = key;
		} else if (key != first) {
			all_same = false;
		}
	}
	const uint32_t old = top_[slot];
	if (old != 0 && !(old & UNIFORM_FLAG)) {
		free_sector(old - 1);
	}
	if (all_same && first != 0xFFFFFFFFu) {
		top_[slot] = first;  // 0 or UNIFORM_FLAG|v
	} else {
		const uint32_t sid = alloc_sector();
		Sector &s = sectors_[sid];
		s.brick_mask = 0;
		s.refs.clear();
		for (int bi = 0; bi < 64; ++bi) {
			if (b.kinds[bi] == NodeKind::Empty) {
				continue;
			}
			s.brick_mask |= bit64(bi);
			if (b.kinds[bi] == NodeKind::Uniform) {
				s.refs.push_back(b.refs[bi]);
			} else {
				const uint32_t id = alloc_brick();
				bricks_[id] = std::move(b.bricks[b.refs[bi]]);
				sectors_[sid].refs.push_back(id);
			}
		}
		top_[slot] = sid + 1;
	}
	mark_dirty(slot, ~uint64_t(0));
}

WorldStats World::stats() const {
	WorldStats st;
	st.top_slots = top_.size();
	st.heap_bytes = top_.capacity() * 4 + dirty_bits_.capacity() * 8 + sectors_.capacity() * sizeof(Sector) + bricks_.capacity() * sizeof(Brick);
	st.packed_bytes = top_.size() * GPU_ELEM_BYTES[BUF_SECTORS];
	for (uint32_t t : top_) {
		if (t == 0) {
			continue;
		}
		if (t & UNIFORM_FLAG) {
			st.sectors_uniform++;
			continue;
		}
		const Sector &s = sectors_[t - 1];
		st.sectors_mixed++;
		st.heap_bytes += s.refs.capacity() * 4;
		st.packed_bytes += s.refs.size() * GPU_ELEM_BYTES[BUF_REFS];
		for (uint32_t ref : s.refs) {
			if (ref & UNIFORM_FLAG) {
				st.bricks_uniform++;
				continue;
			}
			const Brick &b = bricks_[ref];
			st.bricks_mixed++;
			st.bricks_direct += b.direct ? 1 : 0;
			st.heap_bytes += b.heap_bytes() - sizeof(Brick);
			st.packed_bytes += GPU_ELEM_BYTES[BUF_BRICKS] + b.leaf_occ.size() * (GPU_ELEM_BYTES[BUF_LEAF_MASKS] + GPU_ELEM_BYTES[BUF_LEAF_DATA]) + uint64_t(b.block_uints()) * 4;
			st.leaves += std::popcount(b.leaf_mask);
			st.leaves_uniform += std::popcount(b.fill_mask);
			st.leaves_fill += std::popcount(b.fill_mask);
			st.palette_entries += b.palette.size();
			for (size_t i = 0; i < b.leaf_occ.size(); ++i) {
				if (b.leaf_data[i] & UNIFORM_FLAG) {
					st.leaves_uniform++;
				} else {
					st.leaves_surface++;
					st.solid_voxels_payload += std::popcount(b.leaf_occ[i]);
				}
			}
		}
	}
	return st;
}

} // namespace vox
