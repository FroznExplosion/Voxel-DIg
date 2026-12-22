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
constexpr uint32_t SAVE_VERSION = 3;  // 3: Delta ops (their uints follow the masks); 2: Mask ops; 1 and 2 still load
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

bool EditOp::mask_bit(int32_t x, int32_t y, int32_t z) const {
	if (!mask) {
		return false;
	}
	const uint32_t dx = uint32_t(x - a[0]);
	const size_t row = size_t(z - a[2]) * size_t(b[1] - a[1]) + size_t(y - a[1]);
	const size_t w = row * mask_words_per_row() + (dx >> 6);
	return w < mask->size() && (((*mask)[w] >> (dx & 63)) & 1u) != 0;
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
	if (shape == EditShape::Mask) {
		// The level-0 voxel holding the centre (floor of p / 2), inside the box, with its bit set.
		int32_t v[3];
		for (int k = 0; k < 3; ++k) {
			v[k] = int32_t(p[k] >> 1);
			if (v[k] < a[k] || v[k] >= b[k]) {
				return false;
			}
		}
		return mask_bit(v[0], v[1], v[2]);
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

bool EditDelta::lookup(int32_t x, int32_t y, int32_t z, Value &v) const {
	const int64_t i = find(x >> 4, y >> 4, z >> 4);
	if (i < 0) {
		return false;
	}
	const uint32_t *rec = gpu.data() + 8 + 2 * size_t(bricks()) + 4 * size_t(i);
	if (rec[0] == 0) {
		v = rec[1];
		return true;
	}
	const uint32_t bit = uint32_t(dense_index(x & 15, y & 15, z & 15));
	const uint32_t word = gpu[rec[2] + (bit >> 5)];
	if (((word >> (bit & 31)) & 1u) == 0) {
		return false;
	}
	if (rec[0] == 2) {
		v = 0;
		return true;
	}
	const uint32_t idx = gpu[rec[3] + (bit >> 5)] + uint32_t(std::popcount(word & ((1u << (bit & 31)) - 1u)));
	v = rec[0] == 1 ? gpu[rec[1] + idx] : gpu[rec[1] + 1 + ((gpu[rec[1] + 17 + (idx >> 3)] >> ((idx & 7) * 4)) & 15u)];
	return true;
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
		const uint64_t k = uint64_t(gpu[8 + 2 * i]) | (uint64_t(gpu[9 + 2 * i]) << 32);
		const int32_t b[3] = { int32_t((k >> 42) & 0x1FFFFFu) - (1 << 20), int32_t((k >> 21) & 0x1FFFFFu) - (1 << 20), int32_t(k & 0x1FFFFFu) - (1 << 20) };
		for (int L = 0; L < 8; ++L) {
			sectors[L].push_back(key(b[0] >> (2 + L), b[1] >> (2 + L), b[2] >> (2 + L)));
		}
	}
	for (auto &v : sectors) {
		std::sort(v.begin(), v.end());
		v.erase(std::unique(v.begin(), v.end()), v.end());
	}
}

uint64_t EditOp::volume() const {
	if (shape == EditShape::Delta) {
		return delta ? uint64_t(delta->bricks()) * BRICK_VOXELS : 0;
	}
	if (shape == EditShape::Mask) {
		uint64_t n = 0;
		if (mask) {
			for (uint64_t w : *mask) {
				n += uint64_t(std::popcount(w));
			}
		}
		return n;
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
	if (op.shape == EditShape::Mask && op.mask) {
		mask_words_ += op.mask->size();
	}
}

void EditLog::compact(size_t n, const EditOp &delta) {
	if (n == 0 || n > cur_.n_) {
		return;
	}
	EditList next = cur_;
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
			ch->ops[k] = i + 1 < n ? empty : (i + 1 == n ? delta : (i < cur_.n_ ? cur_[i] : EditOp()));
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
	mask_words_ = 0;
	for (size_t i = n; i < next.n_; ++i) {
		if (next[i].shape == EditShape::Mask && next[i].mask) {
			mask_words_ += next[i].mask->size();
		}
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
	// Mask ops: then, per Mask op in order, its word count and its words; then per Delta op its uint
	// count and its uints.
	size_t extra = 0;
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[first + i];
		if (op.shape == EditShape::Mask) {
			extra += 4 + (op.mask ? op.mask->size() * 8 : 0);
		} else if (op.shape == EditShape::Delta) {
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
		if (op.shape != EditShape::Mask) {
			continue;
		}
		const size_t words = op.mask ? op.mask->size() : 0;
		put(at, uint32_t(words));
		if (words) {
			std::memcpy(out.data() + at + 4, op.mask->data(), words * 8);
		}
		at += 4 + words * 8;
	}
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
	}
	size_t at = 12 + n * SAVE_OP_BYTES;
	uint64_t mask_words = 0;
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = list[i];
		if (op.shape != EditShape::Mask) {
			continue;
		}
		if (at + 4 > size) {
			return false;
		}
		const size_t words = get(at);
		const size_t want = size_t(op.b[1] - op.a[1]) * size_t(op.b[2] - op.a[2]) * op.mask_words_per_row();
		if (words != want || at + 4 + words * 8 > size || op.b[0] <= op.a[0] || op.b[1] <= op.a[1] || op.b[2] <= op.a[2]) {
			return false;
		}
		auto m = std::make_shared<EditMask>(words);
		std::memcpy(m->data(), data + at + 4, words * 8);
		op.mask = std::move(m);
		mask_words += words;
		at += 4 + words * 8;
	}
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = list[i];
		if (op.shape != EditShape::Delta) {
			continue;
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
	(void)mask_words;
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
				dense[w * 32 + b] = rec[0] == 2 ? Value(0) : (rec[0] == 1 ? d.gpu[rec[1] + at] : d.gpu[rec[1] + 1 + ((d.gpu[rec[1] + 17 + (at >> 3)] >> ((at & 7) * 4)) & 15u)]);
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
