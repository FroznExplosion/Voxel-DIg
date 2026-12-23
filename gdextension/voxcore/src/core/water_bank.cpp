// Engine-agnostic. NO Godot headers here.
//
// The banks of the drawn water (Docs/WaterPlan.md section 23). A column is C x C voxels and is blocked
// where any of them is solid, so along a bank, and on a ledge a voxel under the surface (water steps
// down only two voxels), open voxels beside the water hold none: gaps up to a column wide. Here those
// voxels are found, for the drawing alone (the simulation, its volume and what is saved know nothing of
// them): at the layer under a neighbour's surface the water runs voxel by voxel from the wet column into
// the open voxels it touches, through at most two columns the simulation takes for walls, and down to the
// ground under them, or to the water a column has lower down. A wall one voxel thick stops it.
//
// And a span rests on the highest voxel of its column's floor: the lower voxels under it are drawn full
// too (`low`), so a film on rough ground does not float at its edge.
//
// Worked out at the end of a tick around the columns that changed (bank_touch), so a calm world does
// nothing here either.
#include "core/water.h"

#include <algorithm>
#include <bit>

namespace vox {

namespace {

constexpr int BDX[4] = { 1, -1, 0, 0 };
constexpr int BDZ[4] = { 0, 0, 1, -1 };
constexpr int REACH = 2;        // columns from the water a bank is filled
constexpr int DROP = 200;       // voxels a bank runs down at most to the ground under it (10 m)
constexpr int FLOOR = 60;       // ... and a wet column's rough floor

inline int32_t fdiv(int32_t a, int32_t b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

// Bits of a C x C layer, voxel (x, z) at z * C + x.
struct Layer {
	int C;
	uint64_t all, x0, x1, z0, z1;  // every voxel, and those along the four sides
	explicit Layer(int c) : C(c) {
		all = c * c >= 64 ? ~0ull : (1ull << (c * c)) - 1;
		z0 = (1ull << c) - 1;
		z1 = z0 << (c * (c - 1));
		x0 = 0;
		for (int z = 0; z < c; ++z) {
			x0 |= 1ull << (z * c);
		}
		x1 = x0 << (c - 1);
	}
	uint64_t flood(uint64_t m, uint64_t open) const {
		m &= open;
		for (;;) {
			const uint64_t g = (m | ((m & ~x1) << 1) | ((m & ~x0) >> 1) | ((m << C) & all) | (m >> C)) & open;
			if (g == m) {
				return m;
			}
			m = g;
		}
	}
	// The voxels of a column touched by those (m) of its neighbour in direction d.
	uint64_t from(uint64_t m, int d) const {
		switch (d) {
			case 0: return (m & x0) << (C - 1);
			case 1: return (m & x1) >> (C - 1);
			case 2: return (m & z0) << (C * (C - 1));
			default: return (m & z1) >> (C * (C - 1));
		}
	}
};

} // namespace

uint64_t WaterSim::solid_bits(const Col &c, int32_t y) {
	const int32_t sy = y >> 6;
	const uint64_t *m = masks(*c.t, sy);
	if (!m) {
		return ~0ull;
	}
	const int ly = y & 63;
	if (!((m[c.i] >> ly) & 1ull)) {
		return 0;
	}
	const uint64_t *f = c.t->fine_last;
	const uint64_t k = f[ly];
	if (k == 1) {
		return C_ * C_ >= 64 ? ~0ull : (1ull << (C_ * C_)) - 1;
	}
	const uint64_t *rows = f + 64 + (k - 2) * 64;
	const int x = (c.i % n_) * C_, z = (c.i / n_) * C_;
	const uint64_t cm = (1ull << C_) - 1;
	uint64_t b = 0;
	for (int j = 0; j < C_; ++j) {
		b |= ((rows[z + j] >> x) & cm) << (j * C_);
	}
	return b;
}

void WaterSim::bank_touch(Tile &t, int x0, int z0, int x1, int z1) {
	if (!t.bank_dirty) {
		t.bank_dirty = true;
		t.bank_tries = 0;
		t.bank_box[0] = t.bank_box[1] = int16_t(n_);
		t.bank_box[2] = t.bank_box[3] = -1;
		bank_dirty_.push_back(&t);
	}
	t.bank_box[0] = std::min(t.bank_box[0], int16_t(x0));
	t.bank_box[1] = std::min(t.bank_box[1], int16_t(z0));
	t.bank_box[2] = std::max(t.bank_box[2], int16_t(x1));
	t.bank_box[3] = std::max(t.bank_box[3], int16_t(z1));
}

void WaterSim::set_banks(bool on) {
	if (on == cfg_.banks) {
		return;
	}
	cfg_.banks = on;
	for (auto &e : tiles_) {
		Tile &t = *e.second;
		t.low.clear();
		if (t.wet > 0 || t.banks > 0) {
			t.version++;
			bank_touch(t, 0, 0, n_ - 1, n_ - 1);
		}
	}
}

void WaterSim::update_banks() {
	bank_tiles_last_ = 0;
	if (bank_dirty_.empty()) {
		return;
	}
	std::vector<Tile *> dirty;
	dirty.swap(bank_dirty_);
	// The tiles whose banks the changes reach, each with the box of columns to look at again.
	bank_work_.clear();
	bank_at_.clear();
	for (Tile *t : dirty) {
		t->bank_dirty = false;
		const int x0 = t->bank_box[0] - REACH, z0 = t->bank_box[1] - REACH;
		const int x1 = t->bank_box[2] + REACH, z1 = t->bank_box[3] + REACH;
		for (int32_t dz = fdiv(z0, n_); dz <= fdiv(z1, n_); ++dz) {
			for (int32_t dx = fdiv(x0, n_); dx <= fdiv(x1, n_); ++dx) {
				BankWork b;
				b.t = dx == 0 && dz == 0 ? t : tile(t->tx + dx, t->tz + dz, true);
				b.x0 = std::max(x0 - dx * n_, 0);
				b.z0 = std::max(z0 - dz * n_, 0);
				b.x1 = std::min(x1 - dx * n_, n_ - 1);
				b.z1 = std::min(z1 - dz * n_, n_ - 1);
				const auto it = bank_at_.emplace(b.t, bank_work_.size());
				if (it.second) {
					bank_work_.push_back(b);
				} else {
					BankWork &a = bank_work_[it.first->second];
					a.x0 = std::min(a.x0, b.x0);
					a.z0 = std::min(a.z0, b.z0);
					a.x1 = std::max(a.x1, b.x1);
					a.z1 = std::max(a.z1, b.z1);
				}
			}
		}
	}
	for (const BankWork &b : bank_work_) {
		const int tries = b.t->bank_tries;
		ground_missing_ = false;
		bank_tile(b);
		if (ground_missing_ && tries < 100) {
			// Its ground is being worked out again: looked at again with the next tick.
			bank_touch(*b.t, b.x0, b.z0, b.x1, b.z1);
			b.t->bank_tries = uint8_t(tries + 1);
		} else {
			b.t->bank_tries = 0;
		}
	}
	bank_tiles_last_ = uint32_t(bank_work_.size());
}

uint64_t WaterSim::bank_fill(const Col &c, int32_t top, int32_t bottom, uint64_t seeds, int32_t &low) {
	const Layer L(C_);
	const int32_t y = top - 1;
	const uint64_t solid = solid_bits(c, y);
	if (solid == ~0ull || solid == L.all) {
		return 0;
	}
	// Its own water: there already, or what the bank comes down to.
	int32_t end = y - DROP;
	const WaterSpan *own = c.spans();
	const bool full = own && own[0].depth > 0 && own[WATER_SPANS - 1].depth > 0;
	if (solid == 0 && !full && (bottom >= y || solid_bits(c, y - 1) == 0)) {
		return 0;  // open ground: the simulation's to fill (a spill's own edge, a drop), where it has a span left
	}
	for (int k = 0; own && k < WATER_SPANS; ++k) {
		if (own[k].depth > 0 && own[k].bottom <= y) {
			if (own[k].top() > y) {
				return 0;
			}
			end = std::max(end, own[k].top());
		}
	}
	const uint64_t m = L.flood(seeds, ~solid & L.all);
	if (m == 0) {
		return 0;
	}
	// Down to the ground under each of its voxels, or to that water.
	uint64_t held = 0;
	low = y;
	for (int32_t yy = y - 1; yy >= end && held != m; --yy) {
		const uint64_t b = solid_bits(c, yy);
		if (b == ~0ull) {
			break;  // not known
		}
		held |= b & m;
		if (held != m) {
			low = yy;
		}
	}
	return m;
}

void WaterSim::bank_tile(const BankWork &b) {
	Tile &t = *b.t;
	const Layer L(C_);
	const Bank none;
	// The columns around: the tile's own and the eight beside it, found when asked for.
	Tile *around[9] = {};
	bool looked[9] = {};
	around[4] = &t;
	looked[4] = true;
	auto at = [&](int lx, int lz, Col &c) {
		const int dx = lx < 0 ? -1 : (lx >= n_ ? 1 : 0), dz = lz < 0 ? -1 : (lz >= n_ ? 1 : 0);
		const int k = (dz + 1) * 3 + dx + 1;
		if (!looked[k]) {
			looked[k] = true;
			around[k] = tile(t.tx + dx, t.tz + dz, false);
		}
		c.t = around[k];
		c.i = (lz - dz * n_) * n_ + (lx - dx * n_);
		c.cx = t.tx * n_ + lx;
		c.cz = t.tz * n_ + lz;
		return c.t != nullptr;
	};
	auto wet = [&](const Col &c) {
		const WaterSpan *s = c.spans();
		return s && (s[0].depth > 0 || s[1].depth > 0);
	};
	// First the columns beside water, one column more each way than asked for.
	const int gx = b.x0 - 1, gz = b.z0 - 1, gw = b.x1 - b.x0 + 3, gh = b.z1 - b.z0 + 3;
	bank_first_.assign(size_t(gw) * size_t(gh), none);
	bool any = false;
	for (int lz = gz; lz < gz + gh; ++lz) {
		for (int lx = gx; lx < gx + gw && cfg_.banks; ++lx) {
			Col c;
			if (!at(lx, lz, c)) {
				continue;
			}
			const WaterSpan *ns[4] = {};
			int32_t limit = INT32_MAX;
			bool beside = false;
			for (int d = 0; d < 4; ++d) {
				Col n;
				if (at(lx + BDX[d], lz + BDZ[d], n) && wet(n)) {
					ns[d] = n.spans();
					beside = true;
				}
			}
			// The highest water beside it that comes in.
			while (beside) {
				const WaterSpan *s = nullptr;
				int from = 0;
				for (int d = 0; d < 4; ++d) {
					for (int k = 0; ns[d] && k < WATER_SPANS; ++k) {
						if (ns[d][k].depth > 0 && ns[d][k].top() < limit && (!s || ns[d][k].top() > s->top())) {
							s = &ns[d][k];
							from = d;
						}
					}
				}
				if (!s) {
					break;
				}
				const int32_t top = limit = s->top();
				uint64_t seeds = 0;
				for (int d = 0; d < 4; ++d) {
					for (int k = 0; ns[d] && k < WATER_SPANS; ++k) {
						if (ns[d][k].depth > 0 && ns[d][k].bottom < top && ns[d][k].top() >= top) {
							seeds |= L.from(L.all, d);
						}
					}
				}
				int32_t low = 0;
				const uint64_t m = bank_fill(c, top, s->bottom, seeds, low);
				if (m) {
					Bank &f = bank_first_[size_t(lz - gz) * size_t(gw) + size_t(lx - gx)];
					f.open = m;
					f.top = top;
					f.bottom = low;
					f.rest = s->bottom;
					f.kind = s->kind;
					f.dx = int8_t(BDX[from]);
					f.dz = int8_t(BDZ[from]);
					any = true;
					break;
				}
			}
		}
	}
	// Then on through them, and what changed.
	bool changed = false;
	for (int lz = b.z0; lz <= b.z1; ++lz) {
		for (int lx = b.x0; lx <= b.x1; ++lx) {
			const int i = lz * n_ + lx;
			Bank v;
			Col c;
			at(lx, lz, c);
			if (any) {
				const size_t g = size_t(lz - gz) * size_t(gw) + size_t(lx - gx);
				v = bank_first_[g];
				const Bank *nb[4] = { &bank_first_[g + 1], &bank_first_[g - 1], &bank_first_[g + size_t(gw)], &bank_first_[g - size_t(gw)] };
				if (!v.open) {
					int from = -1;
					for (int d = 0; d < 4; ++d) {
						if (nb[d]->open && L.from(nb[d]->open, d) && (from < 0 || nb[d]->top > nb[from]->top)) {
							from = d;
						}
					}
					if (from >= 0) {
						v = *nb[from];
						v.open = 0;
						v.dx = int8_t(v.dx + BDX[from]);
						v.dz = int8_t(v.dz + BDZ[from]);
					}
				}
				if (v.top > v.rest) {
					uint64_t seeds = v.open;
					for (int d = 0; d < 4; ++d) {
						if (nb[d]->open && nb[d]->top == v.top) {
							seeds |= L.from(nb[d]->open, d);
						}
					}
					if (seeds != v.open) {
						int32_t low = v.bottom;
						const uint64_t m = bank_fill(c, v.top, v.rest, seeds, low);
						if (m) {
							v.open = m;
							v.bottom = low;
						}
					}
					if (!v.open) {
						v = none;
					}
				}
			}
			if (t.bank.empty()) {
				if (!v.open) {
					continue;
				}
				t.bank.assign(size_t(n_) * size_t(n_), none);
			}
			Bank &o = t.bank[size_t(i)];
			if (!(o == v)) {
				if (!o.open != !v.open) {
					t.banks += v.open ? 1 : -1;
				}
				o = v;
				changed = true;
			}
		}
	}
	// The rough floor under the wet columns' water.
	if (t.wet > 0 && cfg_.banks) {
		for (int lz = b.z0; lz <= b.z1; ++lz) {
			for (int lx = b.x0; lx <= b.x1; ++lx) {
				Col c;
				at(lx, lz, c);
				if (!wet(c)) {
					continue;
				}
				if (t.low.empty()) {
					t.low.assign(size_t(n_) * size_t(n_) * WATER_SPANS, Low());
				}
				for (int k = 0; k < WATER_SPANS; ++k) {
					const WaterSpan &s = c.spans()[k];
					Low &l = t.low[size_t(c.i) * WATER_SPANS + size_t(k)];
					if (s.depth == 0 || (l.bottom == s.bottom && l.epoch == t.ground_epoch)) {
						continue;
					}
					uint64_t held = 0;
					uint8_t drop = 0;
					int32_t end = s.bottom - FLOOR;  // down to the water under it at most
					for (int kk = 0; kk < WATER_SPANS; ++kk) {
						const WaterSpan &u = c.spans()[kk];
						if (u.depth > 0 && u.bottom < s.bottom) {
							end = std::max(end, u.top());
						}
					}
					for (int j = 1; s.bottom - j >= end && held != L.all; ++j) {
						const uint64_t sb = solid_bits(c, s.bottom - j);
						if (sb == ~0ull && C_ < 8) {
							break;  // not known
						}
						if (j == 1 && sb == 0) {
							break;  // falling, not resting
						}
						held |= sb;
						if (held != L.all) {
							drop = uint8_t(j);
						}
					}
					changed = changed || l.drop != drop;
					l.drop = drop;
					l.bottom = s.bottom;
					l.epoch = t.ground_epoch;
				}
			}
		}
	}
	if (changed) {
		t.version++;
		if (t.banks > 0) {
			bank_tiles_.insert(key(t.tx, t.tz));
		} else {
			bank_tiles_.erase(key(t.tx, t.tz));
		}
	}
}

uint32_t WaterSim::bank_cells(uint64_t open) const {
	if (C_ < 8) {
		return uint32_t(open);
	}
	uint32_t m = 0;  // 8 x 8 voxels in 4 x 4 cells of two
	for (int z = 0; z < 8; ++z) {
		for (int x = 0; x < 8; ++x) {
			if ((open >> (z * 8 + x)) & 1ull) {
				m |= 1u << ((z / 2) * 4 + x / 2);
			}
		}
	}
	return m;
}

bool WaterSim::drawn_at(int32_t x, int32_t y, int32_t z) const {
	const int32_t cx = fdiv(x, C_), cz = fdiv(z, C_), tx = fdiv(cx, n_), tz = fdiv(cz, n_);
	const Tile *t = tile_c(tx, tz);
	if (!t) {
		return false;
	}
	const size_t i = size_t((cz - tz * n_) * n_ + (cx - tx * n_));
	for (int k = 0; k < WATER_SPANS && !t->spans.empty(); ++k) {
		const WaterSpan &s = t->spans[i * WATER_SPANS + size_t(k)];
		const int drop = t->low.empty() || t->low[i * WATER_SPANS + size_t(k)].bottom != s.bottom ? 0 : t->low[i * WATER_SPANS + size_t(k)].drop;
		if (s.depth > 0 && y >= s.bottom - drop && y < s.top()) {
			return true;
		}
	}
	if (t->bank.empty()) {
		return false;
	}
	const Bank &b = t->bank[i];
	return b.open && y >= b.bottom && y < b.top && ((b.open >> ((z - cz * C_) * C_ + (x - cx * C_))) & 1ull);
}

} // namespace vox
