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
constexpr uint32_t SAVE_VERSION = 2;  // 2: Mask ops (their words follow the op list); 1 still loads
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
		if (oh[k] <= lo[k] || ol[k] >= hi[k]) {
			return false;
		}
	}
	return true;
}

uint64_t EditOp::volume() const {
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

std::vector<uint8_t> EditLog::save() const {
	const size_t n = size();
	std::vector<uint8_t> out(12 + n * SAVE_OP_BYTES);
	// Mask ops: then, per Mask op in order, its word count and its words.
	size_t extra = 0;
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[i];
		if (op.shape == EditShape::Mask) {
			extra += 4 + (op.mask ? op.mask->size() * 8 : 0);
		}
	}
	out.resize(out.size() + extra);
	auto put = [&](size_t at, uint32_t v) { std::memcpy(out.data() + at, &v, 4); };
	put(0, SAVE_MAGIC);
	put(4, SAVE_VERSION);
	put(8, uint32_t(n));
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = cur_[i];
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
		const EditOp &op = cur_[i];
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
		if ((kinds & 0xFF) > 2 || ((kinds >> 8) & 0xFF) > 2) {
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
	clear();
	for (const EditOp &op : list) {
		append(op);
	}
	(void)mask_words;
	return true;
}

bool apply_op_brick(const EditOp &op, int level, const int32_t origin[3], Value *dense) {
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
					v = op.apply(v);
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
