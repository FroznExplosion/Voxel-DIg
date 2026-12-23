// Engine-agnostic. NO Godot headers here.
#include "core/body_grid.h"

#include "core/bodies.h"

#include <algorithm>
#include <bit>

namespace vox {

namespace {
std::atomic<uint32_t> g_next_grid{ 1 };
}

namespace {
// Its delta's bricks by place. False when one lies outside dims, or twice in one place.
bool fill_dir(BodyGrid &g) {
	g.dir.assign(size_t(g.bricks(0)) * size_t(g.bricks(1)) * size_t(g.bricks(2)), 0u);
	const uint32_t n = g.delta->bricks();
	for (uint32_t i = 0; i < n; ++i) {
		int32_t b[3];
		g.delta->brick_at(i, b);
		if (b[0] < 0 || b[1] < 0 || b[2] < 0 || b[0] >= g.bricks(0) || b[1] >= g.bricks(1) || b[2] >= g.bricks(2)) {
			return false;
		}
		uint32_t &at = g.dir[size_t(b[0]) + size_t(g.bricks(0)) * (size_t(b[1]) + size_t(g.bricks(1)) * size_t(b[2]))];
		if (at) {
			return false;
		}
		at = 8 + 2 * n + 4 * i;
	}
	return true;
}
} // namespace

std::shared_ptr<const BodyGrid> make_body_grid(const Island &is, const BrickValues &values, EditOp *carve) {
	auto g = std::make_shared<BodyGrid>();
	g->id = g_next_grid++;
	int32_t b0[3], b1[3];
	for (int k = 0; k < 3; ++k) {
		g->dims[k] = is.hi[k] - is.lo[k];
		g->shift[k] = is.lo[k] & 15;
		b0[k] = is.lo[k] >> 4;
		b1[k] = (is.hi[k] - 1) >> 4;
	}
	std::vector<Value> dense(BRICK_VOXELS);
	const std::vector<Value> air(BRICK_VOXELS, Value(0));
	uint32_t words[BRICK_VOXELS / 32];
	DeltaWriter grid, out;
	double mass = 0.0;
	const size_t ny = size_t(g->dims[1]);
	for (int32_t bx = b0[0]; bx <= b1[0]; ++bx) {
		for (int32_t by = b0[1]; by <= b1[1]; ++by) {
			for (int32_t bz = b0[2]; bz <= b1[2]; ++bz) {
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				uint32_t any = 0;
				for (int32_t z = std::max(is.lo[2], bz * 16); z < std::min(is.hi[2], bz * 16 + 16); ++z) {
					for (int32_t y = std::max(is.lo[1], by * 16); y < std::min(is.hi[1], by * 16 + 16); ++y) {
						const uint64_t *row = is.bits.data() + (size_t(z - is.lo[2]) * ny + size_t(y - is.lo[1])) * is.words_per_row;
						const uint32_t m = row_bits16(row, g->dims[0], bx * 16 - is.lo[0]);
						const int r = (y & 15) + 16 * (z & 15);
						words[r >> 1] |= m << ((r & 1) * 16);
						any |= m;
					}
				}
				if (!any) {
					continue;
				}
				values(bx, by, bz, dense.data());
				// The material seldom changes from one voxel to the next.
				Value last = 0;
				double kg = 0.0;
				for (int w = 0; w < BRICK_VOXELS / 32; ++w) {
					for (uint32_t m = words[w]; m; m &= m - 1) {
						const Value v = dense[size_t(w) * 32 + size_t(std::countr_zero(m))];
						if (v != last) {
							last = v;
							kg = double(material_density(value_material(v)));
						}
						mass += kg;
					}
				}
				grid.add(bx - b0[0], by - b0[1], bz - b0[2], words, dense.data());
				if (carve) {
					out.add(bx, by, bz, words, air.data());
				}
			}
		}
	}
	g->voxels = uint32_t(grid.voxels());
	g->density = g->voxels ? float(mass / double(g->voxels)) : 2000.f;
	g->delta = grid.finish(EditMode::Fill).delta;
	fill_dir(*g);
	if (carve) {
		*carve = out.finish(EditMode::Carve);
	}
	return g;
}

std::shared_ptr<BodyGrid> body_grid_of(const int32_t dims[3], const int32_t shift[3], DeltaWriter &w, double mass) {
	auto g = std::make_shared<BodyGrid>();
	g->id = g_next_grid++;
	std::copy(dims, dims + 3, g->dims);
	std::copy(shift, shift + 3, g->shift);
	g->voxels = uint32_t(w.voxels());
	g->density = g->voxels ? float(mass / double(g->voxels)) : 2000.f;
	g->delta = w.finish(EditMode::Fill).delta;
	fill_dir(*g);
	return g;
}

bool BodyGrid::tile(int32_t x, int32_t y, int32_t z, SectorOccupancy &out) const {
	std::fill(std::begin(out.rows), std::end(out.rows), uint64_t(0));
	const int32_t lo[3] = { x + shift[0], y + shift[1], z + shift[2] };  // in the bricks' voxels
	uint64_t any = 0;
	for (int32_t bz = lo[2] >> 4; bz <= std::min((lo[2] + 63) >> 4, bricks(2) - 1); ++bz) {
		for (int32_t by = lo[1] >> 4; by <= std::min((lo[1] + 63) >> 4, bricks(1) - 1); ++by) {
			for (int32_t bx = lo[0] >> 4; bx <= std::min((lo[0] + 63) >> 4, bricks(0) - 1); ++bx) {
				const EditDelta::Brick b = brick(bx, by, bz);
				if (!b.rec) {
					continue;
				}
				const int32_t at = bx * 16 - lo[0];  // -15 to 63
				for (int32_t vz = std::max(bz * 16, lo[2]); vz < std::min(bz * 16 + 16, lo[2] + 64); ++vz) {
					for (int32_t vy = std::max(by * 16, lo[1]); vy < std::min(by * 16 + 16, lo[1] + 64); ++vy) {
						const int r = (vy & 15) + 16 * (vz & 15);
						const uint64_t m = b.rec[0] == 0 ? 0xFFFFu : (b.base[b.rec[2] + uint32_t(r >> 1)] >> ((r & 1) * 16)) & 0xFFFFu;
						const uint64_t row = at >= 0 ? m << at : m >> -at;
						out.rows[occ_row(vy - lo[1], vz - lo[2])] |= row;
						any |= row;
					}
				}
			}
		}
	}
	return any != 0;
}

std::shared_ptr<const BodyGrid> body_grid_from_bricks(const int32_t dims[3], const int32_t shift[3], std::vector<uint32_t> &&gpu) {
	auto g = std::make_shared<BodyGrid>();
	for (int k = 0; k < 3; ++k) {
		if (dims[k] < 1 || dims[k] > 4096 || shift[k] < 0 || shift[k] > 15) {
			return nullptr;
		}
		g->dims[k] = dims[k];
		g->shift[k] = shift[k];
	}
	const uint64_t size = gpu.size();
	if (size < 8 || gpu[0] == 0 || 8 + 6 * uint64_t(gpu[0]) > size || size > UINT32_MAX) {
		return nullptr;
	}
	auto d = std::make_shared<EditDelta>();
	d->gpu = std::move(gpu);
	g->delta = d;
	if (!fill_dir(*g)) {
		return nullptr;
	}
	constexpr uint32_t WORDS = BRICK_VOXELS / 32;
	double mass = 0.0;
	uint64_t voxels = 0;
	uint32_t words[WORDS];
	for (uint32_t i = 0; i < d->bricks(); ++i) {
		const uint32_t *rec = d->gpu.data() + 8 + 2 * size_t(d->bricks()) + 4 * size_t(i);
		if (rec[0] > 3 || (rec[0] != 0 && uint64_t(rec[2]) + WORDS > size)) {
			return nullptr;
		}
		d->brick_bits(i, words);
		int32_t b[3];
		d->brick_at(i, b);
		uint32_t n = 0;
		for (uint32_t w = 0; w < WORDS; ++w) {
			if ((rec[0] == 1 || rec[0] == 3) && (uint64_t(rec[3]) + WORDS > size || d->gpu[rec[3] + w] != n)) {
				return nullptr;
			}
			n += uint32_t(std::popcount(words[w]));
		}
		if (n == 0 || (rec[0] == 1 && uint64_t(rec[1]) + n > size) || (rec[0] == 3 && uint64_t(rec[1]) + 17 + (n + 7) / 8 > size)) {
			return nullptr;
		}
		const EditDelta::Brick br{ d->gpu.data(), rec };
		for (uint32_t w = 0; w < WORDS; ++w) {
			for (uint32_t m = words[w]; m; m &= m - 1) {
				const uint32_t bit = w * 32 + uint32_t(std::countr_zero(m));
				const int32_t p[3] = { b[0] * 16 + int32_t(bit & 15), b[1] * 16 + int32_t((bit >> 4) & 15), b[2] * 16 + int32_t(bit >> 8) };
				for (int k = 0; k < 3; ++k) {
					if (p[k] < shift[k] || p[k] >= shift[k] + dims[k]) {
						return nullptr;
					}
				}
				Value v = 0;
				br.get(bit, v);
				mass += double(material_density(value_material(v)));
			}
		}
		voxels += n;
	}
	if (voxels > UINT32_MAX) {
		return nullptr;
	}
	g->id = g_next_grid++;
	g->voxels = uint32_t(voxels);
	g->density = float(mass / double(voxels));
	d->build_sectors();
	return g;
}

void body_grid_flat(const BodyGrid &g, std::vector<uint64_t> &bits, std::vector<Value> &values) {
	const size_t words = size_t((g.dims[0] + 63) / 64);
	bits.assign(words * size_t(g.dims[1]) * size_t(g.dims[2]), 0);
	values.clear();
	values.reserve(g.voxels);
	size_t row = 0;
	for (int32_t z = 0; z < g.dims[2]; ++z) {
		for (int32_t y = 0; y < g.dims[1]; ++y, row += words) {
			for (int32_t x = 0; x < g.dims[0];) {
				const int32_t cx = x + g.shift[0];
				const EditDelta::Brick b = g.brick(cx >> 4, (y + g.shift[1]) >> 4, (z + g.shift[2]) >> 4);
				const int32_t end = std::min(x + 16 - (cx & 15), g.dims[0]);
				for (; b.rec && x < end; ++x) {
					Value v = 0;
					if (b.get(uint32_t(dense_index((x + g.shift[0]) & 15, (y + g.shift[1]) & 15, (z + g.shift[2]) & 15)), v)) {
						bits[row + size_t(x >> 6)] |= uint64_t(1) << (x & 63);
						values.push_back(v);
					}
				}
				x = end;
			}
		}
	}
}

std::shared_ptr<const BodyGrid> body_grid_from_flat(const int32_t dims[3], std::vector<uint64_t> &&bits, const std::vector<Value> &values) {
	const size_t words = size_t((dims[0] + 63) / 64), rows = size_t(dims[1]) * size_t(dims[2]);
	if (bits.size() != rows * words) {
		return nullptr;
	}
	Island is;
	for (int k = 0; k < 3; ++k) {
		is.hi[k] = dims[k];
	}
	is.words_per_row = uint32_t(words);
	is.bits = std::move(bits);
	std::vector<uint32_t> before(rows);  // set bits in the rows before
	uint32_t n = 0;
	for (size_t r = 0; r < rows; ++r) {
		before[r] = n;
		for (size_t k = 0; k < words; ++k) {
			n += uint32_t(std::popcount(is.bits[r * words + k]));
		}
		if ((dims[0] & 63) && (is.bits[r * words + words - 1] >> (dims[0] & 63))) {
			return nullptr;  // past its side
		}
	}
	if (n == 0 || n != values.size()) {
		return nullptr;
	}
	is.voxels = n;
	return make_body_grid(is, [&](int32_t bx, int32_t by, int32_t bz, Value *dense) {
		for (int32_t z = bz * 16; z < std::min(bz * 16 + 16, dims[2]); ++z) {
			for (int32_t y = by * 16; y < std::min(by * 16 + 16, dims[1]); ++y) {
				const size_t r = size_t(z) * size_t(dims[1]) + size_t(y);
				const uint64_t *row = is.bits.data() + r * words;
				uint32_t at = before[r];
				for (int32_t k = 0; k < (bx * 16) >> 6; ++k) {
					at += uint32_t(std::popcount(row[k]));
				}
				const uint64_t w = row[(bx * 16) >> 6];
				const int first = (bx * 16) & 63;
				at += uint32_t(std::popcount(w & ((uint64_t(1) << first) - 1)));
				for (uint32_t m = uint32_t((w >> first) & 0xFFFFu); m; m &= m - 1) {
					dense[dense_index(std::countr_zero(m), y & 15, z & 15)] = values[at++];
				}
			}
		}
	});
}

} // namespace vox
