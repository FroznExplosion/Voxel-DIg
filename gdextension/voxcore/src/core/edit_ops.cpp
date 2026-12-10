#include "core/edit_ops.h"

#include "core/world.h"

#include <algorithm>
#include <cstring>

namespace vox {

namespace {

int32_t floor_div(int32_t a, int32_t b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

constexpr uint32_t SAVE_MAGIC = 0x44455856u;  // "VXED"
constexpr uint32_t SAVE_VERSION = 1;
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

void EditLog::append(const EditOp &op) {
	auto next = std::make_shared<EditList>();
	if (ops_) {
		next->reserve(ops_->size() + 1);
		*next = *ops_;
	}
	next->push_back(op);
	ops_ = std::move(next);
}

std::vector<uint8_t> EditLog::save() const {
	const size_t n = size();
	std::vector<uint8_t> out(12 + n * SAVE_OP_BYTES);
	auto put = [&](size_t at, uint32_t v) { std::memcpy(out.data() + at, &v, 4); };
	put(0, SAVE_MAGIC);
	put(4, SAVE_VERSION);
	put(8, uint32_t(n));
	for (size_t i = 0; i < n; ++i) {
		const EditOp &op = (*ops_)[i];
		const size_t at = 12 + i * SAVE_OP_BYTES;
		put(at, uint32_t(op.shape) | (uint32_t(op.mode) << 8));
		put(at + 4, op.value);
		for (int k = 0; k < 3; ++k) {
			put(at + 8 + 4 * k, uint32_t(op.a[k]));
			put(at + 20 + 4 * k, uint32_t(op.b[k]));
		}
		put(at + 32, uint32_t(op.r));
	}
	return out;
}

bool EditLog::load(const uint8_t *data, size_t size) {
	auto get = [&](size_t at) {
		uint32_t v;
		std::memcpy(&v, data + at, 4);
		return v;
	};
	if (size < 12 || get(0) != SAVE_MAGIC || get(4) != SAVE_VERSION) {
		return false;
	}
	const size_t n = get(8);
	if (size < 12 + n * SAVE_OP_BYTES) {
		return false;
	}
	auto list = std::make_shared<EditList>(n);
	for (size_t i = 0; i < n; ++i) {
		EditOp &op = (*list)[i];
		const size_t at = 12 + i * SAVE_OP_BYTES;
		const uint32_t kinds = get(at);
		if ((kinds & 0xFF) > 1 || ((kinds >> 8) & 0xFF) > 2) {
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
	ops_ = n ? std::shared_ptr<const EditList>(std::move(list)) : nullptr;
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
	for (size_t i = first; i < ops.size(); ++i) {
		if (ops[i].touches(level, lo, hi)) {
			out.push_back(uint32_t(i));
		}
	}
}

} // namespace vox
