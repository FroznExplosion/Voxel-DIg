// Engine-agnostic. NO Godot headers here.
#include "core/occupancy.h"

#include <algorithm>
#include <bit>
#include <cstring>
#include <memory>

namespace vox {

bool SectorOccupancy::all_empty() const {
	for (uint64_t r : rows) {
		if (r) {
			return false;
		}
	}
	return true;
}

bool SectorOccupancy::all_solid() const {
	for (uint64_t r : rows) {
		if (r != ~uint64_t(0)) {
			return false;
		}
	}
	return true;
}

uint64_t SectorOccupancy::count() const {
	uint64_t n = 0;
	for (uint64_t r : rows) {
		n += uint64_t(std::popcount(r));
	}
	return n;
}

void decompose_boxes(const SectorOccupancy &occ, std::vector<VoxBox> &out, BoxOrder order) {
	// Rows are walked as (outer, inner) with the run grown over `inner` first, then `outer`.
	// XZY: outer = y, inner = z. XYZ: outer = z, inner = y.
	const bool xzy = order == BoxOrder::XZY;
	auto idx = [xzy](int outer, int inner) { return xzy ? occ_row(outer, inner) : occ_row(inner, outer); };
	std::unique_ptr<uint64_t[]> vis(new uint64_t[OCC_ROWS]());
	const uint64_t *rows = occ.rows;
	for (int o = 0; o < OCC_N; ++o) {
		for (int i = 0; i < OCC_N; ++i) {
			const int r0 = idx(o, i);
			uint64_t avail = rows[r0] & ~vis[r0];
			while (avail) {
				const int x0 = std::countr_zero(avail);
				const uint64_t shifted = ~(avail >> x0);
				const int len = shifted == 0 ? OCC_N - x0 : std::min(OCC_N - x0, std::countr_zero(shifted));
				const uint64_t mask = (len == 64 ? ~uint64_t(0) : ((uint64_t(1) << len) - 1)) << x0;
				// Grow over inner.
				int i1 = i + 1;
				while (i1 < OCC_N) {
					const int r = idx(o, i1);
					if ((rows[r] & ~vis[r] & mask) != mask) {
						break;
					}
					++i1;
				}
				// Grow over outer, the whole [i, i1) strip at a time.
				int o1 = o + 1;
				while (o1 < OCC_N) {
					bool ok = true;
					for (int ii = i; ii < i1 && ok; ++ii) {
						const int r = idx(o1, ii);
						ok = (rows[r] & ~vis[r] & mask) == mask;
					}
					if (!ok) {
						break;
					}
					++o1;
				}
				for (int oo = o; oo < o1; ++oo) {
					for (int ii = i; ii < i1; ++ii) {
						vis[idx(oo, ii)] |= mask;
					}
				}
				VoxBox b;
				b.lo[0] = uint8_t(x0);
				b.hi[0] = uint8_t(x0 + len);
				if (xzy) {
					b.lo[1] = uint8_t(o), b.hi[1] = uint8_t(o1);
					b.lo[2] = uint8_t(i), b.hi[2] = uint8_t(i1);
				} else {
					b.lo[1] = uint8_t(i), b.hi[1] = uint8_t(i1);
					b.lo[2] = uint8_t(o), b.hi[2] = uint8_t(o1);
				}
				out.push_back(b);
				avail &= ~mask;
			}
		}
	}
}

bool boxes_cover_exactly(const SectorOccupancy &occ, const std::vector<VoxBox> &boxes) {
	std::unique_ptr<uint64_t[]> cover(new uint64_t[OCC_ROWS]());
	for (const VoxBox &b : boxes) {
		if (b.hi[0] <= b.lo[0] || b.hi[1] <= b.lo[1] || b.hi[2] <= b.lo[2] || b.hi[0] > 64 || b.hi[1] > 64 || b.hi[2] > 64) {
			return false;
		}
		const int len = b.hi[0] - b.lo[0];
		const uint64_t mask = (len == 64 ? ~uint64_t(0) : ((uint64_t(1) << len) - 1)) << b.lo[0];
		for (int z = b.lo[2]; z < b.hi[2]; ++z) {
			for (int y = b.lo[1]; y < b.hi[1]; ++y) {
				uint64_t &c = cover[occ_row(y, z)];
				if (c & mask) {
					return false;  // overlap
				}
				c |= mask;
			}
		}
	}
	return std::memcmp(cover.get(), occ.rows, sizeof(occ.rows)) == 0;
}

} // namespace vox
