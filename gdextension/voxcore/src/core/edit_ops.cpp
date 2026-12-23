#include "core/edit_ops.h"

#include "core/world.h"

#include <algorithm>
#include <bit>
#include <cstring>

namespace vox {

namespace {

int32_t floor_div(int32_t a, int32_t b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

constexpr uint32_t SAVE_MAGIC = 0x44455856u;  // "VXED"
// 4: pieces are Delta ops (EditOp::r tells the compacted head from them), kind 2 has a value. Before: 3 had one
// Delta, the head, and 2 and 3 a Mask op per value of a piece (its words after the ops). 1 to 3 still load.
constexpr uint32_t SAVE_VERSION = 4;
constexpr size_t SAVE_OP_BYTES = 36;

} // namespace

void EditOp::bounds(int32_t lo[3], int32_t hi[3]) const {
	for (int k = 0; k < 3; ++k) {
		if (shape == EditShape::Sphere) {
			lo[k] = a[k] - r - 1;
			hi[k] = a[k] + r + 1;
		} else {
			lo[k] = std::min(a[k], b[k]);
			hi[k] = std::max(a[k], b[k]);
		}
	}
}

void EditOp::bounds_at(int level, int32_t lo[3], int32_t hi[3]) const {
	int32_t l0[3], h0[3];
	bounds(l0, h0);
	const int32_t s = int32_t(1) << level;
	for (int k = 0; k < 3; ++k) {
		lo[k] = floor_div(l0[k], s);
		hi[k] = floor_div(h0[k] - 1, s) + 1;
	}
}

bool EditOp::contains(int level, int32_t x, int32_t y, int32_t z) const {
	const int64_t s = int64_t(1) << level;
	// Doubled level-0 coordinates: the voxel's centre is (2x + 1) s / 2.
	const int64_t p[3] = { (2 * int64_t(x) + 1) * s, (2 * int64_t(y) + 1) * s, (2 * int64_t(z) + 1) * s };
	if (shape == EditShape::Delta) {
		if (!delta) {
			return false;
		}
		int32_t v[3];
		for (int k = 0; k < 3; ++k) {
			v[k] = int32_t(p[k] >> 1);
			if (v[k] < a[k] || v[k] >= b[k]) {
				return false;
			}
		}
		Value unused;
		return delta->lookup(v[0], v[1], v[2], unused);
	}
	if (shape == EditShape::Sphere) {
		int64_t d2 = 0;
		for (int k = 0; k < 3; ++k) {
			const int64_t d = p[k] - 2 * int64_t(a[k]);
			d2 += d * d;
		}
		const int64_t rr = 2 * int64_t(r);
		return d2 <= rr * rr;
	}
	for (int k = 0; k < 3; ++k) {
		const int64_t lo = 2 * int64_t(std::min(a[k], b[k])), hi = 2 * int64_t(std::max(a[k], b[k]));
		if (p[k] < lo || p[k] >= hi) {
			return false;
		}
	}
	return true;
}

bool EditOp::touches(int level, const int32_t lo[3], const int32_t hi[3]) const {
	int32_t ol[3], oh[3];
	bounds_at(level, ol, oh);
	for (int k = 0; k < 3; ++k) {
		if (oh[k] <= ol[k] || oh[k] <= lo[k] || ol[k] >= hi[k]) {
			return false;  // (an empty op, left by compaction, touches nothing)
		}
	}
	if (shape == EditShape::Delta && delta) {
		// Only the level-L sectors holding its bricks (when the box spans a few).
		int32_t sl[3], sh[3];
		int64_t n = 1;
		for (int k = 0; k < 3; ++k) {
			sl[k] = std::max(lo[k], ol[k]) >> 6;
			sh[k] = ((std::min(hi[k], oh[k]) - 1) >> 6) + 1;
			n *= int64_t(sh[k] - sl[k]);
		}
		if (n > 64) {
			return true;
		}
		for (int32_t z = sl[2]; z < sh[2]; ++z) {
			for (int32_t y = sl[1]; y < sh[1]; ++y) {
				for (int32_t x = sl[0]; x < sh[0]; ++x) {
					if (delta->touches_sector(level, x, y, z)) {
						return true;
					}
				}
			}
		}
		return false;
	}
	return true;
}

Value EditOp::apply_at(int level, int32_t x, int32_t y, int32_t z, Value old) const {
	if (shape != EditShape::Delta) {
		return apply(old);
	}
	const int64_t s = int64_t(1) << level;
	Value v = old;
	if (delta) {
		delta->lookup(int32_t(((2 * int64_t(x) + 1) * s) >> 1), int32_t(((2 * int64_t(y) + 1) * s) >> 1), int32_t(((2 * int64_t(z) + 1) * s) >> 1), v);
	}
	return v;
}

int64_t EditDelta::find(int32_t bx, int32_t by, int32_t bz) const {
	const uint32_t n = bricks();
	const uint64_t want = key(bx, by, bz);
	uint32_t lo = 0, hi = n;
	while (lo < hi) {
		const uint32_t mid = (lo + hi) / 2;
		const uint64_t k = uint64_t(gpu[8 + 2 * mid]) | (uint64_t(gpu[9 + 2 * mid]) << 32);
		if (k < want) {
			lo = mid + 1;
		} else {
			hi = mid;
		}
	}
	if (lo < n && (uint64_t(gpu[8 + 2 * lo]) | (uint64_t(gpu[9 + 2 * lo]) << 32)) == want) {
		return int64_t(lo);
	}
	return -1;
}

void EditDelta::brick_at(uint32_t i, int32_t b[3]) const {
	const uint64_t k = uint64_t(gpu[8 + 2 * size_t(i)]) | (uint64_t(gpu[9 + 2 * size_t(i)]) << 32);
	b[0] = int32_t((k >> 42) & 0x1FFFFFu) - (1 << 20);
	b[1] = int32_t((k >> 21) & 0x1FFFFFu) - (1 << 20);
	b[2] = int32_t(k & 0x1FFFFFu) - (1 << 20);
}

void EditDelta::brick_bits(uint32_t i, uint32_t words[128]) const {
	const uint32_t *rec = gpu.data() + 8 + 2 * size_t(bricks()) + 4 * size_t(i);
	if (rec[0] == 0) {
		std::fill(words, words + BRICK_VOXELS / 32, ~0u);
	} else {
		std::copy(gpu.data() + rec[2], gpu.data() + rec[2] + BRICK_VOXELS / 32, words);
	}
}

EditDelta::Brick EditDelta::brick(int32_t bx, int32_t by, int32_t bz) const {
	const int64_t i = find(bx, by, bz);
	return i < 0 ? Brick() : Brick{ gpu.data(), gpu.data() + 8 + 2 * size_t(bricks()) + 4 * size_t(i) };
}

bool EditDelta::Brick::get(uint32_t bit, Value &v) const {
	if (!rec) {
		return false;
	}
	if (rec[0] == 0) {
		v = rec[1];
		return true;
	}
	const uint32_t word = base[rec[2] + (bit >> 5)];
	if (((word >> (bit & 31)) & 1u) == 0) {
		return false;
	}
	if (rec[0] == 2) {
		v = rec[1];
		return true;
	}
	const uint32_t idx = base[rec[3] + (bit >> 5)] + uint32_t(std::popcount(word & ((1u << (bit & 31)) - 1u)));
	v = rec[0] == 1 ? base[rec[1] + idx] : base[rec[1] + 1 + ((base[rec[1] + 17 + (idx >> 3)] >> ((idx & 7) * 4)) & 15u)];
	return true;
}

bool EditDelta::lookup(int32_t x, int32_t y, int32_t z, Value &v) const {
	return brick(x >> 4, y >> 4, z >> 4).get(uint32_t(dense_index(x & 15, y & 15, z & 15)), v);
}

bool EditDelta::touches_sector(int level, int32_t sx, int32_t sy, int32_t sz) const {
	if (level < 0 || level >= int(sectors.size())) {
		return true;
	}
	return std::binary_search(sectors[level].begin(), sectors[level].end(), key(sx, sy, sz));
}

void EditDelta::build_sectors() {
	sectors.assign(8, {});
	const uint32_t n = bricks();
	for (uint32_t i = 0; i < n; ++i) {
		int32_t b[3];
		brick_at(i, b);
		for (int L = 0; L < 8; ++L) {
			sectors[L].push_back(key(b[0] >> (2 + L), b[1] >> (2 + L), b[2] >> (2 + L)));
		}
	}
	for (auto &v : sectors) {
		std::sort(v.begin(), v.end());
		v.erase(std::unique(v.begin(), v.end()), v.end());
	}
}

void DeltaWriter::add(int32_t bx, int32_t by, int32_t bz, const uint32_t *words, const Value *dense) {
	const int32_t o[3] = { bx * BRICK_VOX, by * BRICK_VOX, bz * BRICK_VOX };
	uint32_t n = 0;
	bool same = true;
	Value first = 0;
	Value pal[16];
	uint32_t n_pal = 0;  // 17: too many
	for (int row = 0; row < BRICK_VOX * BRICK_VOX; ++row) {
		uint32_t m = (words[row >> 1] >> ((row & 1) * 16)) & 0xFFFFu;
		if (m == 0) {
			continue;
		}
		const int32_t y = o[1] + (row & 15), z = o[2] + (row >> 4);
		auto grow = [&](int32_t lo[3], int32_t hi[3], uint32_t bits) {
			lo[0] = std::min(lo[0], o[0] + std::countr_zero(bits));
			hi[0] = std::max(hi[0], o[0] + 32 - std::countl_zero(bits));
			lo[1] = std::min(lo[1], y);
			hi[1] = std::max(hi[1], y + 1);
			lo[2] = std::min(lo[2], z);
			hi[2] = std::max(hi[2], z + 1);
		};
		grow(lo_, hi_, m);
		uint32_t solid = 0;
		while (m) {
			const int x = std::countr_zero(m);
			m &= m - 1;
			const Value v = dense[row * BRICK_VOX + x];
			solid |= (v != 0 ? 1u : 0u) << x;
			if (n++ == 0) {
				first = v;
			}
			same = same && v == first;
			if (n_pal <= 16 && std::find(pal, pal + n_pal, v) == pal + n_pal) {
				if (n_pal < 16) {
					pal[n_pal] = v;
				}
				n_pal++;
			}
		}
		if (solid) {
			grow(solid_lo_, solid_hi_, solid);
		}
	}
	if (n == 0) {
		return;
	}
	voxels_ += n;
	keys_.push_back(EditDelta::key(bx, by, bz));
	if (n == uint32_t(BRICK_VOXELS) && same) {
		recs_.insert(recs_.end(), { 0u, first, 0u, 0u });
		return;
	}
	const uint32_t at_words = uint32_t(data_.size());
	data_.insert(data_.end(), words, words + BRICK_VOXELS / 32);
	if (same) {
		recs_.insert(recs_.end(), { 2u, first, at_words, 0u });
		return;
	}
	const uint32_t at_prefix = uint32_t(data_.size());
	uint32_t before = 0;
	for (int w = 0; w < BRICK_VOXELS / 32; ++w) {
		data_.push_back(before);
		before += uint32_t(std::popcount(words[w]));
	}
	const uint32_t at_values = uint32_t(data_.size());
	// Few values (a fill, paint, natural ground): a palette and 4-bit indices.
	const bool packed = n_pal <= 16;
	if (packed) {
		data_.resize(data_.size() + 1 + 16 + (n + 7) / 8, 0u);
		data_[at_values] = n_pal;
		std::copy(pal, pal + n_pal, data_.begin() + at_values + 1);
	}
	uint32_t k = 0;
	for (int w = 0; w < BRICK_VOXELS / 32; ++w) {
		uint32_t m = words[w];
		while (m) {
			const Value v = dense[w * 32 + std::countr_zero(m)];
			m &= m - 1;
			if (packed) {
				data_[at_values + 17 + (k >> 3)] |= uint32_t(std::find(pal, pal + n_pal, v) - pal) << ((k & 7) * 4);
			} else {
				data_.push_back(v);
			}
			k++;
		}
	}
	recs_.insert(recs_.end(), { packed ? 3u : 1u, at_values, at_words, at_prefix });
}

void DeltaWriter::copy(int32_t bx, int32_t by, int32_t bz, const EditDelta::Brick &from, const uint32_t *words, uint32_t n) {
	const int32_t o[3] = { bx * BRICK_VOX, by * BRICK_VOX, bz * BRICK_VOX };
	int32_t lo[3] = { BRICK_VOX, BRICK_VOX, BRICK_VOX }, hi[3] = { 0, 0, 0 };
	uint32_t any = 0;
	for (int row = 0; row < BRICK_VOX * BRICK_VOX; ++row) {
		const uint32_t m = (words[row >> 1] >> ((row & 1) * 16)) & 0xFFFFu;
		if (m) {
			any |= m;
			lo[1] = std::min(lo[1], row & 15);
			hi[1] = std::max(hi[1], (row & 15) + 1);
			lo[2] = std::min(lo[2], row >> 4);
			hi[2] = std::max(hi[2], (row >> 4) + 1);
		}
	}
	if (!any) {
		return;
	}
	lo[0] = std::countr_zero(any);
	hi[0] = 32 - std::countl_zero(any);
	for (int k = 0; k < 3; ++k) {
		lo_[k] = std::min(lo_[k], o[k] + lo[k]);
		hi_[k] = std::max(hi_[k], o[k] + hi[k]);
		solid_lo_[k] = std::min(solid_lo_[k], o[k] + lo[k]);
		solid_hi_[k] = std::max(solid_hi_[k], o[k] + hi[k]);
	}
	voxels_ += n;
	keys_.push_back(EditDelta::key(bx, by, bz));
	uint32_t rec[4] = { from.rec[0], from.rec[1], 0u, 0u };
	auto take = [&](uint32_t at, uint32_t size) {
		const uint32_t to = uint32_t(data_.size());
		data_.insert(data_.end(), from.base + at, from.base + at + size);
		return to;
	};
	if (rec[0] != 0) {
		rec[2] = take(from.rec[2], BRICK_VOXELS / 32);
	}
	if (rec[0] == 1 || rec[0] == 3) {
		rec[3] = take(from.rec[3], BRICK_VOXELS / 32);
		rec[1] = take(from.rec[1], rec[0] == 1 ? n : 17 + (n + 7) / 8);
	}
	recs_.insert(recs_.end(), rec, rec + 4);
}

EditOp DeltaWriter::finish(EditMode mode) {
	const uint32_t n = bricks();
	const uint32_t head = 8 + 6 * n;
	auto d = std::make_shared<EditDelta>();
	d->gpu.reserve(uints());
	d->gpu.assign(8 + 2 * size_t(n), 0u);
	d->gpu[0] = n;
	EditOp op;
	op.shape = EditShape::Delta;
	op.mode = mode;
	for (int k = 0; k < 3; ++k) {
		d->gpu[1 + k] = uint32_t(solid_lo_[k]);
		d->gpu[4 + k] = uint32_t(solid_hi_[k]);
		op.a[k] = n ? lo_[k] : 0;
		op.b[k] = n ? hi_[k] : 0;
	}
	for (uint32_t i = 0; i < n; ++i) {
		d->gpu[8 + 2 * i] = uint32_t(keys_[i]);
		d->gpu[9 + 2 * i] = uint32_t(keys_[i] >> 32);
		uint32_t *rec = &recs_[4 * size_t(i)];
		rec[1] += rec[0] == 1 || rec[0] == 3 ? head : 0;  // where the values are, not a value
		rec[2] += rec[0] != 0 ? head : 0;
		rec[3] += rec[0] == 1 || rec[0] == 3 ? head : 0;
	}
	d->gpu.insert(d->gpu.end(), recs_.begin(), recs_.end());
	d->gpu.insert(d->gpu.end(), data_.begin(), data_.end());
	d->build_sectors();
	op.delta = std::move(d);
	return op;
}

uint32_t row_bits16(const uint64_t *row, int32_t n, int32_t at) {
	const int32_t lo = std::max(at, 0), hi = std::min(at + 16, n);
	if (lo >= hi) {
		return 0;
	}
	const int32_t w = lo >> 6, s = lo & 63;
	uint64_t v = row[w] >> s;
	if (s > 48 && (w + 1) * 64 < n) {
		v |= row[w + 1] << (64 - s);
	}
	return uint32_t(v & ((uint64_t(1) << (hi - lo)) - 1)) << (lo - at);
}

EditOp bits_op(const int32_t a[3], const int32_t b[3], const uint64_t *bits, EditMode mode, Value value) {
	const int32_t nx = b[0] - a[0], ny = b[1] - a[1];
	const size_t wpr = size_t((nx + 63) / 64);
	std::vector<Value> dense(BRICK_VOXELS, mode == EditMode::Carve ? Value(0) : value);
	uint32_t words[BRICK_VOXELS / 32];
	DeltaWriter w;
	for (int32_t bx = a[0] >> 4; bx <= (b[0] - 1) >> 4; ++bx) {
		for (int32_t by = a[1] >> 4; by <= (b[1] - 1) >> 4; ++by) {
			for (int32_t bz = a[2] >> 4; bz <= (b[2] - 1) >> 4; ++bz) {
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				for (int32_t z = std::max(a[2], bz * 16); z < std::min(b[2], bz * 16 + 16); ++z) {
					for (int32_t y = std::max(a[1], by * 16); y < std::min(b[1], by * 16 + 16); ++y) {
						const uint64_t *row = bits + (size_t(z - a[2]) * size_t(ny) + size_t(y - a[1])) * wpr;
						const int r = (y & 15) + 16 * (z & 15);
						words[r >> 1] |= row_bits16(row, nx, bx * 16 - a[0]) << ((r & 1) * 16);
					}
				}
				w.add(bx, by, bz, words, dense.data());  // (nothing when none is set)
			}
		}
	}
	return w.finish(mode);
}

uint64_t EditOp::volume() const {
	if (shape == EditShape::Delta) {
		return delta ? uint64_t(delta->bricks()) * BRICK_VOXELS : 0;
	}
	if (shape == EditShape::Sphere) {
		const double rr = double(r);
		return uint64_t(4.18879 * rr * rr * rr);
	}
	uint64_t v = 1;
	for (int k = 0; k < 3; ++k) {
		v *= uint64_t(std::abs(int64_t(b[k]) - int64_t(a[k])));
	}
	return v;
}

void EditList::Box::add(const int32_t l[3], const int32_t h[3]) {
	for (int k = 0; k < 3; ++k) {
		lo[k] = std::min(lo[k], l[k]);
		hi[k] = std::max(hi[k], h[k]);
	}
}

bool EditList::Box::overlaps(const int64_t l[3], const int64_t h[3]) const {
	// Level-0 bounds against a level-0 box, one voxel of slack: an op touches a coarser voxel by its
	// centre (EditOp::touches decides; this only rules out).
	for (int k = 0; k < 3; ++k) {
		if (int64_t(lo[k]) > h[k] + 1 || int64_t(hi[k]) + 1 < l[k]) {
			return false;
		}
	}
	return true;
}

void EditList::touching(size_t first, int level, const int32_t lo[3], const int32_t hi[3], std::vector<uint32_t> &out) const {
	int64_t l0[3], h0[3];
	for (int k = 0; k < 3; ++k) {
		l0[k] = int64_t(lo[k]) << level;
		h0[k] = int64_t(hi[k]) << level;
	}
	const size_t full_chunks = n_ / CHUNK;
	for (size_t c = first / CHUNK; c * CHUNK < n_; ++c) {
		const Chunk &ch = *chunks_[c];
		const bool complete = c < full_chunks;
		if (!(complete ? ch.all : tail_chunk_).overlaps(l0, h0)) {
			continue;
		}
		const size_t end_c = std::min(n_, (c + 1) * CHUNK);
		for (size_t bstart = std::max(c * CHUNK, first - first % BLOCK); bstart < end_c; bstart += BLOCK) {
			const size_t bend = std::min(end_c, bstart + BLOCK);
			const bool block_complete = bend - bstart == BLOCK;
			if (!(block_complete ? ch.blocks[(bstart % CHUNK) / BLOCK] : tail_block_).overlaps(l0, h0)) {
				continue;
			}
			for (size_t i = std::max(bstart, first); i < bend; ++i) {
				if (ch.ops[i % CHUNK].touches(level, lo, hi)) {
					out.push_back(uint32_t(i));
				}
			}
		}
	}
}

void EditLog::append(const EditOp &op) {
	EditList &l = cur_;
	const size_t i = l.n_;
	if (i % EditList::CHUNK == 0) {
		l.chunks_.push_back(std::make_shared<EditList::Chunk>());
		l.tail_chunk_ = EditList::Box();
	}
	if (i % EditList::BLOCK == 0) {
		l.tail_block_ = EditList::Box();
	}
	EditList::Chunk &ch = *l.chunks_.back();
	ch.ops[i % EditList::CHUNK] = op;
	int32_t lo[3], hi[3];
	op.bounds(lo, hi);
	l.tail_block_.add(lo, hi);
	l.tail_chunk_.add(lo, hi);
	l.n_ = i + 1;
	// A finished block or chunk: its box goes into the shared chunk (no snapshot reads it before).
	if (l.n_ % EditList::BLOCK == 0) {
		ch.blocks[(i % EditList::CHUNK) / EditList::BLOCK] = l.tail_block_;
	}
	if (l.n_ % EditList::CHUNK == 0) {
		ch.all = l.tail_chunk_;
	}
	snap_ = std::make_shared<const EditList>(l);
	piece_uints_ += op.piece_uints();
}

void EditLog::compact(size_t n, const EditOp &delta) {
	if (n == 0 || n > cur_.n_) {
		return;
	}
	EditList next = cur_;
	EditOp head = delta;
	head.r = 1;
	EditOp empty;
	empty.shape = EditShape::Box;  // a = b = 0: touches nothing
	const size_t last_c = (n - 1) / EditList::CHUNK;
	for (size_t c = 0; c <= last_c; ++c) {
		// New chunks (old snapshots keep theirs): empty ops below n - 1, the Delta at n - 1, and in
		// the chunk holding n - 1 the ops after it as they were. Later appends go to the new chunk.
		auto ch = std::make_shared<EditList::Chunk>();
		const size_t c0 = c * EditList::CHUNK;
		for (size_t k = 0; k < EditList::CHUNK; ++k) {
			const size_t i = c0 + k;
			ch->ops[k] = i + 1 < n ? empty : (i + 1 == n ? head : (i < cur_.n_ ? cur_[i] : EditOp()));
		}
		// Boxes of the ops written so far (blocks and the chunk when complete; else the tails).
		const size_t end = std::min(cur_.n_, c0 + EditList::CHUNK);
		EditList::Box chunk_box;
		for (size_t b0 = c0; b0 < end; b0 += EditList::BLOCK) {
			EditList::Box box;
			for (size_t i = b0; i < std::min(end, b0 + EditList::BLOCK); ++i) {
				if (i + 1 < n) {
					continue;
				}
				int32_t lo[3], hi[3];
				ch->ops[i - c0].bounds(lo, hi);
				box.add(lo, hi);
			}
			chunk_box.add(box);
			if (b0 + EditList::BLOCK <= end) {
				ch->blocks[(b0 - c0) / EditList::BLOCK] = box;
			} else {
				next.tail_block_ = box;
			}
		}
		if (end == c0 + EditList::CHUNK) {
			ch->all = chunk_box;
		} else {
			next.tail_chunk_ = chunk_box;
		}
		next.chunks_[c] = std::move(ch);
	}
	piece_uints_ = 0;
	for (size_t i = n; i < next.n_; ++i) {
		piece_uints_ += next[i].piece_uints();
	}
	base_ = n - 1;
	cur_ = std::move(next);
	snap_ = std::make_shared<const EditList>(cur_);
}

EditLog EditLog::fork() const {
	EditLog out;
	if (base_ > 0) {
		for (size_t i = base_; i < cur_.n_; ++i) {
			out.append(cur_[i]);
		}
		return out;
	}
	out = *this;
	if (cur_.n_ % EditList::CHUNK != 0) {
		out.cur_.chunks_.back() = std::make_shared<EditList::Chunk>(*cur_.chunks_.back());
		out.snap_ = std::make_shared<const EditList>(out.cur_);
	}
	return out;
}

std::vector<uint8_t> EditLog::save() const {
	// From the first live op (the empty ones compaction leaves are not written).
	const size_t first = base_;
	const size_t n = size() - first;
	std::vector<uint8_t> out(12 + n * SAVE_OP_BYTES);
	// Then per Delta op in order its uint count and its uints.
	size_t extra = 0;
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[first + i];
		if (op.shape == EditShape::Delta) {
			extra += 4 + (op.delta ? op.delta->gpu.size() * 4 : 0);
		}
	}
	out.resize(out.size() + extra);
	auto put = [&](size_t at, uint32_t v) { std::memcpy(out.data() + at, &v, 4); };
	put(0, SAVE_MAGIC);
	put(4, SAVE_VERSION);
	put(8, uint32_t(n));
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[first + i];
		const size_t at = 12 + i * SAVE_OP_BYTES;
		put(at, uint32_t(op.shape) | (uint32_t(op.mode) << 8));
		put(at + 4, op.value);
		for (int k = 0; k < 3; ++k) {
			put(at + 8 + 4 * k, uint32_t(op.a[k]));
			put(at + 20 + 4 * k, uint32_t(op.b[k]));
		}
		put(at + 32, uint32_t(op.r));
	}
	size_t at = 12 + n * SAVE_OP_BYTES;
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[first + i];
		if (op.shape != EditShape::Delta) {
			continue;
		}
		const size_t uints = op.delta ? op.delta->gpu.size() : 0;
		put(at, uint32_t(uints));
		if (uints) {
			std::memcpy(out.data() + at + 4, op.delta->gpu.data(), uints * 4);
		}
		at += 4 + uints * 4;
	}
	return out;
}

bool EditLog::load(const uint8_t *data, size_t size) {
	auto get = [&](size_t at) {
		uint32_t v;
		std::memcpy(&v, data + at, 4);
		return v;
	};
	if (size < 12 || get(0) != SAVE_MAGIC || get(4) < 1 || get(4) > SAVE_VERSION) {
		return false;
	}
	const uint32_t version = get(4);
	const size_t n = get(8);
	if (size < 12 + n * SAVE_OP_BYTES) {
		return false;
	}
	std::vector<EditOp> list(n);
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = list[i];
		const size_t at = 12 + i * SAVE_OP_BYTES;
		const uint32_t kinds = get(at);
		if ((kinds & 0xFF) > 3 || ((kinds >> 8) & 0xFF) > 2) {
			return false;
		}
		op.shape = EditShape(kinds & 0xFF);
		op.mode = EditMode((kinds >> 8) & 0xFF);
		op.value = get(at + 4);
		for (int k = 0; k < 3; ++k) {
			op.a[k] = int32_t(get(at + 8 + 4 * k));
			op.b[k] = int32_t(get(at + 20 + 4 * k));
		}
		op.r = int32_t(get(at + 32));
		if (op.shape == EditShape::Delta && version < 4) {
			op.r = 1;  // the only one there was
		}
	}
	size_t at = 12 + n * SAVE_OP_BYTES;
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = list[i];
		if (op.shape != EditShape::Mask) {
			continue;
		}
		if (at + 4 > size) {
			return false;
		}
		const size_t words = get(at);
		if (version >= 4 || op.mode == EditMode::Paint || op.b[0] <= op.a[0] || op.b[1] <= op.a[1] || op.b[2] <= op.a[2]) {
			return false;
		}
		const size_t want = size_t(op.b[1] - op.a[1]) * size_t(op.b[2] - op.a[2]) * size_t((op.b[0] - op.a[0] + 63) / 64);
		if (words != want || at + 4 + words * 8 > size) {
			return false;
		}
		std::vector<uint64_t> bits(words);
		std::memcpy(bits.data(), data + at + 4, words * 8);
		op = bits_op(op.a, op.b, bits.data(), op.mode, op.value);
		at += 4 + words * 8;
	}
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = list[i];
		if (op.shape != EditShape::Delta || op.delta) {
			continue;  // (one with its data was a Mask op above)
		}
		if (at + 4 > size) {
			return false;
		}
		const size_t uints = get(at);
		if (uints < 8 || at + 4 + uints * 4 > size) {
			return false;
		}
		auto d = std::make_shared<EditDelta>();
		d->gpu.resize(uints);
		std::memcpy(d->gpu.data(), data + at + 4, uints * 4);
		if (8 + 6 * size_t(d->gpu[0]) > uints) {
			return false;
		}
		d->build_sectors();
		op.delta = std::move(d);
		at += 4 + uints * 4;
	}
	clear();
	for (const EditOp &op : list) {
		append(op);
	}
	return true;
}

bool apply_op_brick(const EditOp &op, int level, const int32_t origin[3], Value *dense) {
	if (op.shape == EditShape::Delta && level == 0 && op.delta && (origin[0] & 15) == 0 && (origin[1] & 15) == 0 && (origin[2] & 15) == 0) {
		// One record for the whole brick.
		const EditDelta &d = *op.delta;
		const int64_t i = d.find(origin[0] >> 4, origin[1] >> 4, origin[2] >> 4);
		if (i < 0) {
			return false;
		}
		const uint32_t *rec = d.gpu.data() + 8 + 2 * size_t(d.bricks()) + 4 * size_t(i);
		if (rec[0] == 0) {
			std::fill(dense, dense + BRICK_VOXELS, Value(rec[1]));
			return true;
		}
		uint32_t at = 0;
		for (uint32_t w = 0; w < BRICK_VOXELS / 32; ++w) {
			uint32_t m = d.gpu[rec[2] + w];
			while (m) {
				const uint32_t b = uint32_t(std::countr_zero(m));
				m &= m - 1;
				dense[w * 32 + b] = rec[0] == 2 ? Value(rec[1]) : (rec[0] == 1 ? d.gpu[rec[1] + at] : d.gpu[rec[1] + 1 + ((d.gpu[rec[1] + 17 + (at >> 3)] >> ((at & 7) * 4)) & 15u)]);
				at++;
			}
		}
		return true;
	}
	int32_t ol[3], oh[3];
	op.bounds_at(level, ol, oh);
	int32_t lo[3], up[3];
	for (int k = 0; k < 3; ++k) {
		lo[k] = std::max(ol[k], origin[k]);
		up[k] = std::min(oh[k], origin[k] + BRICK_VOX);
		if (lo[k] >= up[k]) {
			return false;
		}
	}
	for (int32_t z = lo[2]; z < up[2]; ++z) {
		for (int32_t y = lo[1]; y < up[1]; ++y) {
			for (int32_t x = lo[0]; x < up[0]; ++x) {
				if (op.contains(level, x, y, z)) {
					Value &v = dense[dense_index(x - origin[0], y - origin[1], z - origin[2])];
					v = op.apply_at(level, x, y, z, v);
				}
			}
		}
	}
	return true;
}

bool apply_ops_brick(const EditList &ops, size_t first, int level, const int32_t origin[3], Value *dense) {
	bool any = false;
	for (size_t i = first; i < ops.size(); ++i) {
		any = apply_op_brick(ops[i], level, origin, dense) || any;
	}
	return any;
}

bool apply_ops_brick(const EditList &ops, const std::vector<uint32_t> &which, int level, const int32_t origin[3], Value *dense) {
	bool any = false;
	for (uint32_t i : which) {
		any = apply_op_brick(ops[i], level, origin, dense) || any;
	}
	return any;
}

void ops_touching(const EditList &ops, size_t first, int level, const int32_t lo[3], const int32_t hi[3], std::vector<uint32_t> &out) {
	ops.touching(first, level, lo, hi, out);
}

} // namespace vox
