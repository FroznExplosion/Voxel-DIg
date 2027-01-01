// Engine-agnostic. NO Godot headers here. See water.h and Docs/WaterPlan.md.
#include "core/water.h"

#include "core/gpu_layout.h"

#include <algorithm>
#include <bit>
#include <chrono>
#include <climits>
#include <cmath>

namespace vox {

namespace {

using Clock = std::chrono::steady_clock;
inline double ms_since(Clock::time_point t0) {
	return std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
}

inline int32_t floor_div(int32_t a, int32_t b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

// Bits a..b (inclusive) of a 64-bit word, 0 <= a <= b <= 63.
inline uint64_t bit_range(int a, int b) {
	const uint64_t hi = b >= 63 ? ~0ull : ((2ull << b) - 1);
	return hi & (~0ull << a);
}

constexpr int DX[4] = { 1, -1, 0, 0 };
constexpr int DZ[4] = { 0, 0, 1, -1 };

} // namespace

WaterSim::WaterSim(const WaterConfig &cfg, WaterGround ground) :
		cfg_(cfg), ground_(std::move(ground)) {
	C_ = std::clamp(cfg_.column_vox, 1, 64);
	while (WATER_TILE_VOX % C_ != 0) {
		C_--;
	}
	n_ = WATER_TILE_VOX / C_;
	R_ = std::max(1, cfg_.reach_cm / (C_ * 5));
	fall_ = cfg_.fall_vox > 0 ? cfg_.fall_vox : C_;
	scratch_ = std::make_unique<SectorOccupancy>();
}

WaterSim::~WaterSim() = default;

// ---------------------------------------------------------------------------------------------
// Tiles, columns, ground

WaterSim::Tile *WaterSim::tile(int32_t tx, int32_t tz, bool create) {
	auto it = tiles_.find(key(tx, tz));
	if (it != tiles_.end()) {
		return it->second.get();
	}
	if (!create) {
		return nullptr;
	}
	auto t = std::make_unique<Tile>();
	t->tx = tx;
	t->tz = tz;
	const size_t nn = size_t(n_) * size_t(n_);
	t->queued.assign(nn, 0);
	t->changed.assign(nn, 0);
	t->visit.assign(nn, 0);
	t->edist.assign(nn, uint8_t(EDGE_FAR));
	Tile *p = t.get();
	tiles_.emplace(key(tx, tz), std::move(t));
	return p;
}

const WaterSim::Tile *WaterSim::tile_c(int32_t tx, int32_t tz) const {
	auto it = tiles_.find(key(tx, tz));
	return it == tiles_.end() ? nullptr : it->second.get();
}

WaterSim::Col WaterSim::col(int32_t cx, int32_t cz) {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	Col c;
	c.t = tile(tx, tz, true);
	c.i = (cz - tz * n_) * n_ + (cx - tx * n_);
	c.cx = cx;
	c.cz = cz;
	return c;
}

WaterSim::Col WaterSim::nbr(const Col &c, int d) {
	const int lx = c.i % n_ + DX[d], lz = c.i / n_ + DZ[d];
	if (lx >= 0 && lx < n_ && lz >= 0 && lz < n_) {
		Col n;
		n.t = c.t;
		n.i = lz * n_ + lx;
		n.cx = c.cx + DX[d];
		n.cz = c.cz + DZ[d];
		return n;
	}
	// Across the tile's edge: the tile beside it, found once (tiles are never freed).
	if (!c.t->nb[d]) {
		c.t->nb[d] = tile(c.t->tx + DX[d], c.t->tz + DZ[d], true);
	}
	Col n;
	n.t = c.t->nb[d];
	n.i = ((lz % n_ + n_) % n_) * n_ + ((lx % n_ + n_) % n_);
	n.cx = c.cx + DX[d];
	n.cz = c.cz + DZ[d];
	return n;
}

void WaterSim::ensure_spans(Tile &t) {
	if (t.spans.empty()) {
		t.spans.assign(size_t(n_) * size_t(n_) * WATER_SPANS, WaterSpan());
	}
}

const uint64_t *WaterSim::masks(Tile &t, int32_t sy) {
	if (t.mask_sy == sy) {
		return t.mask_last;  // the layer asked last (a column's scans stay in one or two)
	}
	for (const Ground &g : t.ground) {
		if (g.sy == sy) {
			t.mask_sy = sy;
			t.mask_last = g.mask.data();
			t.fine_last = g.fine.data();
			return g.mask.data();
		}
	}
	const auto t0 = Clock::now();
	if (!ground_ || !ground_(IVec3s{ { t.tx, sy, t.tz } }, *scratch_)) {
		ground_missing_ = true;
		return nullptr;  // not available: read as blocked, asked again next tick
	}
	Ground g;
	g.sy = sy;
	g.mask.assign(size_t(n_) * size_t(n_), 0);
	const uint64_t cmask = C_ >= 64 ? ~0ull : ((1ull << C_) - 1);
	const SectorOccupancy &occ = *scratch_;
	for (int zg = 0; zg < n_; ++zg) {
		uint64_t *row = &g.mask[size_t(zg) * n_];
		for (int y = 0; y < OCC_N; ++y) {
			uint64_t w = 0;
			for (int k = 0; k < C_; ++k) {
				w |= occ.rows[occ_row(y, zg * C_ + k)];
			}
			if (w == 0) {
				continue;
			}
			for (int lx = 0; lx < n_; ++lx) {
				if ((w >> (lx * C_)) & cmask) {
					row[lx] |= 1ull << y;
				}
			}
		}
	}
	g.fine.assign(64, 0);
	for (int y = 0; y < OCC_N; ++y) {
		uint64_t any = 0, all = ~0ull;
		for (int z = 0; z < OCC_N; ++z) {
			const uint64_t w = occ.rows[occ_row(y, z)];
			any |= w;
			all &= w;
		}
		if (any == 0) {
			continue;
		}
		if (all == ~0ull) {
			g.fine[size_t(y)] = 1;
			continue;
		}
		g.fine[size_t(y)] = 2 + (g.fine.size() - 64) / 64;
		for (int z = 0; z < OCC_N; ++z) {
			g.fine.push_back(occ.rows[occ_row(y, z)]);
		}
	}
	t.ground.push_back(std::move(g));
	st_.ground_built++;
	st_.ground_ms_total += ms_since(t0);
	t.mask_sy = sy;
	t.mask_last = t.ground.back().mask.data();
	t.fine_last = t.ground.back().fine.data();
	return t.mask_last;
}

bool WaterSim::blocked(const Col &c, int32_t y) {
	const uint64_t *m = masks(*c.t, y >> 6);
	return !m || ((m[c.i] >> (y & 63)) & 1);
}

int32_t WaterSim::run_floor(const Col &c, int32_t y) {
	int32_t sy = y >> 6;
	int ly = y & 63;
	// Open for 10 m and then not known (past the region) or too deep: a fall all the same. What goes down it
	// waits at the lowest place known, and falls on from there. Nearer, unknown ground is a wall until it is known.
	constexpr int32_t DEEP = 192;
	const bool missing_before = ground_missing_;
	for (int k = 0; k < cfg_.floor_scan_sectors; ++k, --sy, ly = 63) {
		const uint64_t *m = masks(*c.t, sy);
		if (!m) {
			const int32_t lowest = (sy + 1) * 64;
			if (y - lowest < DEEP) {
				return INT32_MIN;
			}
			ground_missing_ = missing_before;
			return lowest;
		}
		const uint64_t bits = m[c.i] & bit_range(0, ly);
		if (bits) {
			return sy * 64 + (63 - std::countl_zero(bits)) + 1;
		}
	}
	return y - (sy + 1) * 64 < DEEP ? INT32_MIN : (sy + 1) * 64;
}

int32_t WaterSim::run_ceil(const Col &c, int32_t y, int32_t cap) {
	int32_t yy = y + 1;
	int32_t sy = yy >> 6;
	int ly = yy & 63;
	for (int k = 0; k < cfg_.ground_scan_sectors; ++k, ++sy, ly = 0) {
		if (sy * 64 + ly >= cap) {
			return cap;  // open as high as the caller needs
		}
		const uint64_t *m = masks(*c.t, sy);
		if (!m) {
			return sy * 64 + ly;
		}
		const uint64_t bits = m[c.i] & bit_range(ly, 63);
		if (bits) {
			return sy * 64 + std::countr_zero(bits);
		}
	}
	return sy * 64;
}

bool WaterSim::rest_known(const Col &c, int32_t bottom) const {
	const Tile &t = *c.t;
	if (t.rest_ok.empty()) {
		return false;
	}
	const Tile::RestOk *e = &t.rest_ok[size_t(c.i) * 2];
	return (e[0].bottom == bottom && e[0].epoch == t.ground_epoch) || (e[1].bottom == bottom && e[1].epoch == t.ground_epoch);
}

void WaterSim::rest_note(const Col &c, int32_t bottom) {
	Tile &t = *c.t;
	if (t.rest_ok.empty()) {
		t.rest_ok.assign(size_t(n_) * size_t(n_) * 2, Tile::RestOk{ INT32_MIN, 0 });
	}
	Tile::RestOk *e = &t.rest_ok[size_t(c.i) * 2];
	Tile::RestOk &w = (e[0].bottom == bottom || e[0].epoch != t.ground_epoch) ? e[0] : e[1];
	w = Tile::RestOk{ bottom, t.ground_epoch };
}

int32_t WaterSim::highest_open(const Col &c, int32_t lo, int32_t hi) {
	if (hi <= lo) {
		return INT32_MIN;
	}
	int32_t y = hi - 1;
	while (y >= lo) {
		const int32_t sy = y >> 6;
		const int ly = y & 63;
		const int32_t base = sy * 64;
		const int la = std::max(lo - base, 0);
		const uint64_t *m = masks(*c.t, sy);
		if (m) {
			const uint64_t open = ~m[c.i] & bit_range(la, ly);
			if (open) {
				return base + (63 - std::countl_zero(open));
			}
		}
		y = base - 1;
	}
	return INT32_MIN;
}

int32_t WaterSim::highest_blocked(const Col &c, int32_t lo, int32_t hi) {
	if (hi <= lo) {
		return INT32_MIN;
	}
	int32_t y = hi - 1;
	while (y >= lo) {
		const int32_t sy = y >> 6;
		const int ly = y & 63;
		const int32_t base = sy * 64;
		const int la = std::max(lo - base, 0);
		const uint64_t *m = masks(*c.t, sy);
		if (!m) {
			return INT32_MIN;  // unknown: leave the water as it is
		}
		const uint64_t b = m[c.i] & bit_range(la, ly);
		if (b) {
			return base + (63 - std::countl_zero(b));
		}
		y = base - 1;
	}
	return INT32_MIN;
}

// ---------------------------------------------------------------------------------------------
// Spans and the active list

void WaterSim::wake(const Col &c) {
	if (c.t->queued[c.i] != wake_stamp_) {
		c.t->queued[c.i] = wake_stamp_;
		next_.push_back(c);
	}
}

void WaterSim::wake_around(const Col &c) {
	wake(c);
	for (int d = 0; d < 4; ++d) {
		wake(nbr(c, d));
	}
}

void WaterSim::mark_changed(const Col &c) {
	if (c.t->changed[c.i] != tick_) {
		c.t->changed[c.i] = tick_;
		st_.changed_last++;
	}
	bump(c);
	bank_touch(c);
	shown_touch(c);
	wake_around(c);
	if (!c.t->slot_from.empty()) {  // and those whose way out leads here (find_slot)
		for (uint32_t m = c.t->slot_from[size_t(c.i)]; m; m &= m - 1) {
			const int k = std::countr_zero(m);
			wake(col(c.cx + k % 5 - 2, c.cz + k / 5 - 2));
		}
	}
}

void WaterSim::bump(const Col &c) {
	c.t->version++;
	const int lx = c.i % n_, lz = c.i / n_;
	if (lx > 0 && lx < n_ - 1 && lz > 0 && lz < n_ - 1) {
		return;
	}
	Tile &t = *c.t;
	for (int d = 0; d < 4; ++d) {
		const int nx = lx + DX[d], nz = lz + DZ[d];
		if ((nx >= 0 && nx < n_ && nz >= 0 && nz < n_) || t.nb_bumped[d] == pack_epoch_) {
			continue;
		}
		if (!t.nb[d]) {
			auto it = tiles_.find(key(t.tx + DX[d], t.tz + DZ[d]));
			if (it == tiles_.end()) {
				continue;  // no tile there: nothing drawn to update
			}
			t.nb[d] = it->second.get();
		}
		t.nb[d]->version++;
		t.nb_bumped[d] = pack_epoch_;
	}
}

int WaterSim::span_count(const Col &c) const {
	const WaterSpan *s = c.spans();
	if (!s) {
		return 0;
	}
	int n = 0;
	for (int k = 0; k < WATER_SPANS; ++k) {
		n += s[k].depth > 0 ? 1 : 0;
	}
	return n;
}

WaterSpan *WaterSim::span_at_bottom(const Col &c, int32_t bottom) {
	WaterSpan *s = c.spans();
	if (!s) {
		return nullptr;
	}
	for (int k = 0; k < WATER_SPANS; ++k) {
		if (s[k].depth > 0 && s[k].bottom == bottom) {
			return &s[k];
		}
	}
	return nullptr;
}

// Keep a column's spans packed (used first) and sorted by bottom; the pipes' records move with them.
void WaterSim::normalize(const Col &c) {
	WaterSpan *s = c.spans();
	FlowRec *r = c.t->flow.empty() ? nullptr : &c.t->flow[size_t(c.i) * WATER_SPANS];
	auto swap01 = [&]() {
		std::swap(s[0], s[1]);
		if (r) {
			std::swap(r[0], r[1]);
		}
	};
	if (s[0].depth == 0 && s[1].depth > 0) {
		swap01();
	}
	if (s[0].depth > 0 && s[1].depth > 0 && s[1].bottom < s[0].bottom) {
		swap01();
	}
}

WaterSpan *WaterSim::add_span(const Col &c, const WaterSpan &v) {
	ensure_spans(*c.t);
	WaterSpan *s = c.spans();
	const int before = span_count(c);
	if (before >= WATER_SPANS) {
		return nullptr;
	}
	s[before] = v;
	if (!c.t->flow.empty()) {
		c.t->flow[size_t(c.i) * WATER_SPANS + size_t(before)] = FlowRec();
	}
	normalize(c);
	if (before == 0 && c.t->wet++ == 0) {
		wet_tiles_.insert(key(c.t->tx, c.t->tz));
	}
	return span_at_bottom(c, v.bottom);
}

void WaterSim::remove_span(const Col &c, WaterSpan *x) {
	flow_release(c, x);
	*x = WaterSpan();
	normalize(c);
	if (span_count(c) == 0 && --c.t->wet == 0) {
		wet_tiles_.erase(key(c.t->tx, c.t->tz));
	}
}

uint32_t WaterSim::hash_col(int32_t cx, int32_t cz) const {
	uint32_t h = uint32_t(cx) * 0x9E3779B1u ^ (uint32_t(cz) * 0x85EBCA77u);
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	return h;
}

// ---------------------------------------------------------------------------------------------
// Commands

int64_t WaterSim::add_finite(int32_t x0, int32_t z0, int32_t x1, int32_t z1, int32_t y, int depth) {
	if (depth <= 0 || x1 <= x0 || z1 <= z0) {
		return 0;
	}
	int64_t added = 0;
	const int32_t cx0 = floor_div(x0, C_), cx1 = floor_div(x1 - 1, C_);
	const int32_t cz0 = floor_div(z0, C_), cz1 = floor_div(z1 - 1, C_);
	for (int32_t cz = cz0; cz <= cz1; ++cz) {
		for (int32_t cx = cx0; cx <= cx1; ++cx) {
			Col c = col(cx, cz);
			// Ground not known yet (the region is working out a sector an edit touched): pour anyway; the
			// column waits for its ground, then falls, rests or is displaced (counted) as it must.
			ground_missing_ = false;
			if (blocked(c, y) && !ground_missing_) {
				continue;
			}
			int32_t ceil = run_ceil(c, y);
			if (ground_missing_) {
				ceil = INT32_MAX / 4;
			}
			// On top of a finite span this water reaches or touches; else a new span (it may fall).
			WaterSpan *on = nullptr;
			bool clash = false;
			if (WaterSpan *s = c.spans()) {
				for (int k = 0; k < WATER_SPANS; ++k) {
					if (s[k].depth == 0) {
						continue;
					}
					if (s[k].kind == WATER_FINITE && s[k].bottom <= y && y <= s[k].top()) {
						on = &s[k];
					} else if (s[k].bottom < y + depth && y < s[k].top()) {
						clash = true;
					}
				}
			}
			if (clash) {
				continue;
			}
			if (on) {
				const int d = std::min<int>(depth, std::min<int32_t>(ceil - on->top(), 65535 - on->depth));
				if (d <= 0) {
					continue;
				}
				on->depth = uint16_t(on->depth + d);
				on->aux = 0;
				added += d;
			} else {
				const int d = std::min<int>(depth, std::min<int32_t>(ceil - y, 65535));
				if (d <= 0) {
					continue;
				}
				WaterSpan v;
				v.bottom = y;
				v.depth = uint16_t(d);
				v.kind = WATER_FINITE;
				if (!add_span(c, v)) {
					st_.overflow_refused++;
					continue;
				}
				added += d;
			}
			mark_changed(c);
		}
	}
	st_.units_added += added;
	st_.units_finite += added;
	return added;
}

int64_t WaterSim::add_ball(int32_t x, int32_t y, int32_t z, double r) {
	const int m = int(std::ceil(r / C_)), w = 2 * m + 1;
	const int32_t cx = floor_div(x, C_), cz = floor_div(z, C_);
	auto open = [this](const Col &c, int32_t at) {
		ground_missing_ = false;
		return !blocked(c, at) || ground_missing_;  // not known yet: as add_finite
	};
	struct Run {
		int32_t lo = 0, hi = 0;  // the water's, from the open voxel it was reached at
	};
	std::vector<Run> runs(size_t(w) * size_t(w));
	std::vector<int> todo;
	// The column's part of the ball, from the ground (y or higher) or as high as the ball's underside.
	auto visit = [&](int i, const Run *from) {
		const int dx = i % w - m, dz = i / w - m;
		const double d2 = double(dx * dx + dz * dz) * C_ * C_, h = d2 < r * r ? std::sqrt(r * r - d2) : 0.0;
		const int deep = std::max(int(std::lround(2.0 * h)), from ? 0 : 1);
		if (runs[size_t(i)].hi > runs[size_t(i)].lo || deep <= 0) {
			return;
		}
		const Col c = col(cx + dx, cz + dz);
		const int32_t under = y + int32_t(std::lround(r - h)), top = under + deep;
		int32_t at = y;
		while (at < top && !open(c, at)) {
			++at;
		}
		while (at < under && open(c, at + 1)) {
			++at;
		}
		int32_t end = at;
		while (end < at + deep && end < top && open(c, end)) {
			++end;
		}
		if (end <= at || (from && (at > from->hi || end < y))) {
			return;  // no room, or over a wall higher than the water beside it
		}
		runs[size_t(i)] = { at, end };
		todo.push_back(i);
	};
	visit(m * w + m, nullptr);
	int64_t added = 0;
	for (size_t k = 0; k < todo.size(); ++k) {
		const int i = todo[k], dx = i % w, dz = i / w;
		const Run g = runs[size_t(i)];
		const int32_t vx = (cx + dx - m) * C_, vz = (cz + dz - m) * C_;
		added += add_finite(vx, vz, vx + 1, vz + 1, g.lo, g.hi - g.lo);
		if (dx > 0) { visit(i - 1, &g); }
		if (dx < w - 1) { visit(i + 1, &g); }
		if (dz > 0) { visit(i - w, &g); }
		if (dz < w - 1) { visit(i + w, &g); }
	}
	return added;
}

bool WaterSim::add_source(int32_t x, int32_t z, int32_t top) {
	Col c = col(floor_div(x, C_), floor_div(z, C_));
	const int32_t y = top - 1;
	if (blocked(c, y)) {
		return false;
	}
	const int32_t f = run_floor(c, y);
	if (f == INT32_MIN || top - f <= 0 || top - f > 65535) {
		return false;
	}
	WaterSpan v;
	v.bottom = f;
	v.depth = uint16_t(top - f);
	v.kind = WATER_SOURCE;
	if (WaterSpan *rs = span_at_bottom(c, f)) {
		if (rs->kind == WATER_FINITE) {
			st_.units_absorbed += rs->depth;
			st_.units_finite -= rs->depth;
		}
		flow_release(c, rs);
		*rs = v;
	} else if (!add_span(c, v)) {
		st_.overflow_refused++;
		return false;
	}
	mark_changed(c);
	return true;
}

bool WaterSim::put_span(int32_t cx, int32_t cz, const WaterSpan &v) {
	if (v.depth == 0) {
		return false;
	}
	Col c = col(cx, cz);
	const WaterSpan *s = c.spans();
	for (int k = 0; s && k < WATER_SPANS; ++k) {
		if (s[k].depth > 0 && s[k].bottom < v.top() && v.bottom < s[k].top()) {
			return false;  // water there already
		}
	}
	if (!add_span(c, v)) {
		st_.overflow_refused++;
		return false;
	}
	if (v.kind == WATER_FINITE) {
		st_.units_added += v.depth;
		st_.units_finite += v.depth;
	}
	mark_changed(c);
	return true;
}

int WaterSim::remove_source(int32_t x, int32_t z) {
	Col c = col(floor_div(x, C_), floor_div(z, C_));
	int n = 0;
	for (;;) {
		WaterSpan *s = c.spans();
		WaterSpan *src = nullptr;
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			if (s[k].depth > 0 && s[k].kind == WATER_SOURCE) {
				src = &s[k];
			}
		}
		if (!src) {
			break;
		}
		remove_span(c, src);
		n++;
	}
	if (n > 0) {
		mark_changed(c);
	}
	return n;
}

void WaterSim::ground_changed(const int32_t lo[3], const int32_t hi[3]) {
	if (hi[0] <= lo[0] || hi[1] <= lo[1] || hi[2] <= lo[2]) {
		return;
	}
	ground_version_++;
	const int32_t sy0 = lo[1] >> 6, sy1 = (hi[1] - 1) >> 6;
	const int32_t tx0 = floor_div(lo[0], WATER_TILE_VOX), tx1 = floor_div(hi[0] - 1, WATER_TILE_VOX);
	const int32_t tz0 = floor_div(lo[2], WATER_TILE_VOX), tz1 = floor_div(hi[2] - 1, WATER_TILE_VOX);
	for (int32_t tz = tz0; tz <= tz1; ++tz) {
		for (int32_t tx = tx0; tx <= tx1; ++tx) {
			if (Tile *t = tile(tx, tz, false)) {
				std::erase_if(t->ground, [&](const Ground &g) { return g.sy >= sy0 && g.sy <= sy1; });
				t->mask_sy = INT32_MIN;
				t->drop.clear();
				t->ground_epoch++;  // what was found on its ground is looked for again
			}
		}
	}
	// Wake the columns over the box and one around it (water beside a new hole, above a carve).
	const int32_t cx0 = floor_div(lo[0], C_) - 1, cx1 = floor_div(hi[0] - 1, C_) + 1;
	const int32_t cz0 = floor_div(lo[2], C_) - 1, cz1 = floor_div(hi[2] - 1, C_) + 1;
	for (int32_t cz = cz0; cz <= cz1; ++cz) {
		for (int32_t cx = cx0; cx <= cx1; ++cx) {
			const Col c = col(cx, cz);
			wake(c);
			bank_touch(c);
		}
	}
	// Water within reach looks again: a new hole or wall changes the way down (drop_dirs).
	for (int32_t cz = cz0 - R_; cz <= cz1 + R_; ++cz) {
		for (int32_t cx = cx0 - R_; cx <= cx1 + R_; ++cx) {
			Tile *t = tile(floor_div(cx, n_), floor_div(cz, n_), false);
			if (!t) {
				continue;
			}
			if (!t->drop.empty()) {
				t->drop.clear();
			}
			if (t->wet == 0 || t->spans.empty()) {
				continue;
			}
			const int i = (cz - floor_div(cz, n_) * n_) * n_ + (cx - floor_div(cx, n_) * n_);
			const WaterSpan *s = &t->spans[size_t(i) * WATER_SPANS];
			for (int k = 0; k < WATER_SPANS; ++k) {
				// (Finite water only as far as a slot reaches, find_slot: the rest looks when it moves.)
				if (s[k].depth > 0 && (s[k].kind != WATER_FINITE || (cx >= cx0 - 2 && cx <= cx1 + 2 && cz >= cz0 - 2 && cz <= cz1 + 2))) {
					wake(col(cx, cz));
					break;
				}
			}
		}
	}
}

void WaterSim::set_sea(int32_t level, WaterGenHeight height) {
	sea_level_ = height ? level : INT32_MIN;
	sea_height_ = std::move(height);
	for (auto &kv : tiles_) {
		kv.second->sea.clear();
	}
}

bool WaterSim::sea_column(int32_t cx, int32_t cz, int32_t *surface) const {
	if (sea_level_ == INT32_MIN) {
		return false;
	}
	const int32_t h = sea_height_(cx * C_ + C_ / 2, cz * C_ + C_ / 2);
	if (surface) {
		*surface = h;
	}
	return h < sea_level_;
}

bool WaterSim::gen_sea(const Col &c) {
	if (sea_level_ == INT32_MIN) {
		return false;
	}
	Tile &t = *c.t;
	if (t.sea.empty()) {
		t.sea.resize(size_t(n_) * size_t(n_));
		for (int lz = 0; lz < n_; ++lz) {
			for (int lx = 0; lx < n_; ++lx) {
				t.sea[size_t(lz * n_ + lx)] = sea_column(t.tx * n_ + lx, t.tz * n_ + lz) ? 1 : 0;
			}
		}
	}
	return t.sea[size_t(c.i)] != 0;
}

bool WaterSim::has_sea(const Col &c) const {
	const WaterSpan *s = c.spans();
	for (int k = 0; s && k < WATER_SPANS; ++k) {
		if (s[k].depth > 0 && s[k].kind == WATER_SOURCE && s[k].aux == WATER_AUX_SEA) {
			return true;
		}
	}
	return false;
}

bool WaterSim::sea_fill(const Col &c) {
	const int32_t L = sea_level_;
	if (blocked(c, L - 1)) {
		return false;  // filled in (or its ground not known yet)
	}
	const int32_t f = run_floor(c, L - 1);
	if (f == INT32_MIN || L - f > 65535) {
		return false;  // deeper than the scan: left to the drawing alone
	}
	const int32_t ceil = run_ceil(c, L - 1);
	bool changed = false;
	for (bool again = true; again;) {
		again = false;
		WaterSpan *s = c.spans();
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			WaterSpan &w = s[k];
			if (w.depth == 0 || w.top() <= f || w.bottom >= ceil) {
				continue;  // not in the sea's run
			}
			if (w.kind == WATER_SOURCE && w.aux == WATER_AUX_SEA && w.bottom == f && w.top() == L) {
				continue;
			}
			if (w.kind == WATER_FINITE) {
				st_.units_absorbed += w.depth;
				st_.units_finite -= w.depth;
			}
			remove_span(c, &w);
			changed = again = true;
			break;
		}
	}
	if (!span_at_bottom(c, f)) {
		WaterSpan v;
		v.bottom = f;
		v.depth = uint16_t(L - f);
		v.kind = WATER_SOURCE;
		v.aux = WATER_AUX_SEA;
		if (add_span(c, v)) {
			changed = true;
		} else {
			st_.overflow_refused++;
		}
	}
	if (changed) {
		bump(c);  // the columns beside it in the next tile too: they draw a side where the sea ends (motion)
		bank_touch(c);
		st_.sea_filled_last++;
		st_.sea_filled++;
	}
	return changed;
}

void WaterSim::sea_cut_check(const Col &start, uint32_t stamp) {
	const int32_t L = sea_level_;
	auto sea_at_level = [L](const Col &c) {
		const WaterSpan *s = c.spans();
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			if (s[k].depth > 0 && s[k].kind == WATER_SOURCE && s[k].aux == WATER_AUX_SEA && s[k].top() == L) {
				return true;
			}
		}
		return false;
	};
	ground_missing_ = false;
	start.t->visit[start.i] = stamp;
	if (blocked(start, L - 1)) {
		return;  // filled in at the level: its span is displaced when it is decided
	}
	sea_bfs_.clear();
	sea_bfs_.push_back(start);
	bool open = false;  // reaches the generated sea open at the level (or too big to tell)
	for (size_t q = 0; q < sea_bfs_.size() && !open; ++q) {
		const Col c = sea_bfs_[q];
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			if (n.t->visit[n.i] == stamp || blocked(n, L - 1)) {
				continue;  // seen, or a wall at the level (the filled-in mouth)
			}
			if (gen_sea(n)) {
				open = true;
				break;
			}
			if (sea_at_level(n)) {
				n.t->visit[n.i] = stamp;
				sea_bfs_.push_back(n);
			}
		}
		if (sea_bfs_.size() > size_t(cfg_.sea_cut_max_columns)) {
			open = true;
		}
	}
	st_.sea_cut_checks++;
	st_.sea_cut_visited += sea_bfs_.size();
	if (open) {
		return;
	}
	if (ground_missing_) {
		wake(start);  // a wall may only be ground not known yet: look again once it is
		st_.ground_waits_last++;
		return;
	}
	// Cut off: the channel is a pond at the level, finite water from here on (it drains and spills).
	for (const Col &c : sea_bfs_) {
		WaterSpan *s = c.spans();
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			WaterSpan &w = s[k];
			if (w.depth > 0 && w.kind == WATER_SOURCE && w.aux == WATER_AUX_SEA) {
				w.kind = WATER_FINITE;
				w.aux = 0;
				st_.units_finite += w.depth;
				st_.units_cut_off += w.depth;
				if (!c.t->flow.empty()) {
					c.t->flow[size_t(c.i) * WATER_SPANS + size_t(k)] = FlowRec{};
				}
			}
		}
		st_.sea_cut_columns++;
		mark_changed(c);
	}
}

void WaterSim::set_focus(int32_t x, int32_t z) {
	focus_[0] = floor_div(x, C_);
	focus_[1] = floor_div(z, C_);
}

// ---------------------------------------------------------------------------------------------
// The tick

void WaterSim::tick() {
	const auto t0 = Clock::now();
	tick_++;
	visit_stamp_++;
	st_.changed_last = 0;
	st_.ground_waits_last = 0;
	st_.drop_searches_last = 0;
	st_.sea_filled_last = 0;
	st_.films_waiting_last = 0;
	drop_left_ = cfg_.drop_visits;
	st_.moves_last = 0;
	cur_.swap(next_);
	next_.clear();
	wake_stamp_++;
	st_.carried_last = 0;
	const size_t budget = cfg_.budget_columns > 0 ? size_t(cfg_.budget_columns) : SIZE_MAX;
	if (cur_.size() > budget) {
		const int32_t fx = focus_[0], fz = focus_[1];
		auto d2 = [fx, fz](const Col &c) {
			const int64_t dx = c.cx - fx, dz = c.cz - fz;
			return dx * dx + dz * dz;
		};
		std::nth_element(cur_.begin(), cur_.begin() + budget, cur_.end(), [&](const Col &a, const Col &b) { return d2(a) < d2(b); });
		for (size_t k = budget; k < cur_.size(); ++k) {
			wake(cur_[k]);
		}
		st_.carried_last = uint32_t(cur_.size() - budget);
		cur_.resize(budget);
	}
	falls_.clear();
	moves_.clear();
	olds_.clear();
	gives_.clear();
	displaces_.clear();
	seas_.clear();
	seeds_.clear();
	auto t1 = Clock::now();
	// The sea first (before any decision, so every column decides from the same state): a woken sea
	// column (generated, or one that joined it) is a sea source up to the level. Quietly: its
	// neighbours are not woken by it.
	if (sea_level_ != INT32_MIN) {
		for (const Col &c : cur_) {
			if (gen_sea(c) || has_sea(c)) {
				ground_missing_ = false;
				sea_fill(c);
				if (ground_missing_) {
					wake(c);
					st_.ground_waits_last++;
				}
			}
		}
		// A dug channel whose mouth was filled in is cut off from the sea: a pond (section 22). Its woken
		// columns search for the open sea, once a channel a tick.
		const uint32_t stamp = ++visit_stamp_;
		for (const Col &c : cur_) {
			if (c.t->visit[c.i] != stamp && !gen_sea(c) && has_sea(c)) {
				sea_cut_check(c, stamp);
			}
		}
		visit_stamp_++;  // levelling's stamp, not the search's
	}
	for (const Col &c : cur_) {
		ground_missing_ = false;
		sea_near_ = false;
		decide(c);
		if (ground_missing_ && ((c.spans() && span_count(c) > 0) || sea_near_)) {
			// Its ground is being worked out again (an edit): look once it is there. A dry column beside the
			// sea too (a channel being dug: it may join the sea).
			wake(c);
			st_.ground_waits_last++;
		}
	}
	st_.decide_ms_total += ms_since(t1);
	t1 = Clock::now();
	apply();
	st_.apply_ms_total += ms_since(t1);
	t1 = Clock::now();
	flow();
	st_.flow_ms_total += ms_since(t1);
	t1 = Clock::now();
	for (const Col &c : cur_) {
		if (c.t->changed[c.i] != tick_) {
			dry_and_seed(c);
		}
	}
	st_.dry_ms_total += ms_since(t1);
	t1 = Clock::now();
	for (const Col &s : seeds_) {
		if (s.t->visit[s.i] != visit_stamp_) {
			level_body(s);
		}
	}
	st_.level_ms_total += ms_since(t1);
	t1 = Clock::now();
	std::erase_if(falling_, [&](const Col &c) {
		Fell &f = c.t->fell[size_t(c.i)];
		if (f.tick > tick_) {
			return false;
		}
		f = Fell();
		bump(c);  // drawn without it from now on
		shown_touch(c);
		return true;
	});
	update_banks();
	update_shown();
	st_.bank_ms_total += ms_since(t1);
	st_.ticks++;
	st_.processed_last = uint32_t(cur_.size());
	st_.processed_total += cur_.size();
	st_.tick_ms_last = ms_since(t0);
	st_.tick_ms_max = std::max(st_.tick_ms_max, st_.tick_ms_last);
	st_.tick_ms_total += st_.tick_ms_last;
}

void WaterSim::decide(const Col &c) {
	WaterSpan snap[WATER_SPANS];
	int ns = 0;
	if (const WaterSpan *s = c.spans()) {
		for (int k = 0; k < WATER_SPANS; ++k) {
			if (s[k].depth > 0) {
				snap[ns++] = s[k];
			}
		}
	}
	bool resting[WATER_SPANS] = { false, false };
	// Ground filled into water, and water with nothing under it.
	for (int k = 0; k < ns; ++k) {
		const WaterSpan &s = snap[k];
		if (rest_known(c, s.bottom)) {
			// Found resting on the ground with no ground in it, and the ground has not changed since: water
			// only ever moves into open voxels under a ceiling, so it still is (section 12).
			resting[k] = true;
			continue;
		}
		const int32_t hb = highest_blocked(c, s.bottom, s.top());
		if (hb != INT32_MIN) {
			displaces_.push_back({ c, s.bottom, hb + 1 });
			continue;
		}
		const int32_t g = run_floor(c, s.bottom);
		if (g == INT32_MIN) {
			continue;  // ground under it unknown or out of reach: it waits
		}
		int32_t landing = g;
		for (int j = 0; j < ns; ++j) {
			if (j != k && snap[j].top() <= s.bottom && snap[j].bottom >= g) {
				landing = std::max(landing, snap[j].top());
			}
		}
		if (s.bottom > landing) {
			falls_.push_back({ c, s.bottom, std::max(landing, s.bottom - fall_) });
		} else {
			resting[k] = true;
			if (s.bottom == g) {
				rest_note(c, s.bottom);  // on the ground itself (on water it falls if that water goes)
			}
		}
	}

	// Finite water sideways.
	for (int k = 0; k < ns; ++k) {
		const WaterSpan &a = snap[k];
		if (!resting[k] || a.kind != WATER_FINITE) {
			continue;
		}
		if (cfg_.flow_substeps != 0 && (a.depth == 1 || (a.depth <= 3 && !flow_moving(c)))) {
			film_down(c, a);  // (a little deeper too, where the pipes cannot get a whole voxel started)
		}
		struct Cand {
			Col b;
			int32_t level, floor, ceil;
			bool wet, fed;
		};
		Cand cand[4];
		int nc = 0;
		const int32_t L = a.top();
		// The edge distance matters for shallow water only (a spill thinning); deep water stays far.
		// Deep water is stored as far too, so a pond's columns never draw thin moves from neighbours
		// on values left from when they were films.
		int self_dist = EDGE_FAR;
		if (a.depth <= 2) {
			self_dist = relax_edge(c, a);
		} else {
			c.t->edist[c.i] = uint8_t(EDGE_FAR);
		}
		if (cfg_.flow_substeps != 0 && (a.depth < 2 || self_dist == 0 || self_dist >= EDGE_FAR || flow_moving(c))) {
			continue;  // the pipes move it: only a 2-deep column at a still spill's edge thins out here
		}
		const int rot = int((tick_ + hash_col(c.cx, c.cz)) & 3u);
		for (int dd = 0; dd < 4; ++dd) {
			const int d = (dd + rot) & 3;
			Col b = nbr(c, d);
			const int32_t y = highest_open(b, a.bottom, L);
			if (y == INT32_MIN) {
				continue;
			}
			const int32_t fb = run_floor(b, y);
			if (fb == INT32_MIN) {
				continue;
			}
			int32_t level = fb;
			bool wet = false;
			bool into_fed = false;
			if (WaterSpan *rs = span_at_bottom(b, fb)) {
				// Fed water there (a stream): finite water higher than its top runs into it and is absorbed
				// (apply), so a pond beside a lower stream drains into it.
				level = rs->top();
				wet = true;
				into_fed = rs->kind != WATER_FINITE;
			} else if (span_count(b) >= WATER_SPANS) {
				st_.overflow_refused++;
				continue;
			}
			// Two lower, or one lower and wet (the edge rule below decides).
			if (L - level < (wet ? 1 : 2)) {
				continue;
			}
			const int32_t ceil = run_ceil(b, y);
			if (ceil - level <= 0) {
				continue;
			}
			cand[nc++] = { b, level, fb, ceil, wet, into_fed };
		}
		if (nc == 0) {
			continue;
		}
		std::stable_sort(cand, cand + nc, [](const Cand &p, const Cand &q) { return p.level < q.level; });
		// Head-driven flow: with N neighbours two or more lower, each gets diff / (N + 1), so one lower
		// neighbour levels with this column in a tick and several share it without overshooting.
		int lower = 0;
		for (int j = 0; j < nc; ++j) {
			lower += L - cand[j].level >= 2 ? 1 : 0;
		}
		int out = 0;
		for (int j = 0; j < nc; ++j) {
			const int32_t diff = (L - out) - cand[j].level;
			if (diff < 1) {
				continue;
			}
			if (diff == 1) {
				// Spills thin outward only (brickcity 4.2.6): one unit to a wet neighbour one lower that is
				// nearer the spill's dry edge (relax_edge), so a 2-deep column among films walks out to the
				// edge and spills there instead of standing for ever.
				if (cand[j].fed || int(a.depth) - out < 2 || self_dist == 0 || self_dist >= EDGE_FAR || int(cand[j].b.t->edist[cand[j].b.i]) >= self_dist) {
					continue;
				}
				if (cfg_.flow_substeps != 0 && (flow_moving(c) || flow_moving(cand[j].b))) {
					continue;  // water the pipes move: a whole voxel here, every tick, kept a slosh going
				}
			} else if (cfg_.flow_substeps != 0) {
				continue;  // the pipes move it (flow), with its momentum
			}
			int f = std::max(1, int(diff / (lower + 1)));
			f = std::min(f, int(a.depth) - out);
			f = std::min<int>(f, cand[j].ceil - cand[j].level);
			if (f <= 0) {
				continue;
			}
			moves_.push_back({ c, cand[j].b, a.bottom, cand[j].floor, cand[j].ceil, f, diff == 1 });
			out += f;
		}
	}

	for (int k = 0; k < ns; ++k) {
		if (snap[k].kind == WATER_FLOWING) {
			olds_.push_back({ c, snap[k].bottom });
		} else if (snap[k].kind == WATER_SOURCE && resting[k]) {
			source_gives(c, snap[k]);
		}
	}

	// Ground open at the sea level beside the sea (a channel dug from the shore) joins it.
	if (sea_level_ != INT32_MIN && !gen_sea(c) && !has_sea(c)) {
		// Only beside the sea (a cached flag or a span: inland this reads no ground at the level).
		const int32_t L = sea_level_;
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			const WaterSpan *s = n.spans();
			bool sea = false;
			for (int k = 0; s && k < WATER_SPANS; ++k) {
				sea |= s[k].depth > 0 && s[k].kind == WATER_SOURCE && s[k].aux == WATER_AUX_SEA && s[k].top() == L;
			}
			if (sea && blocked(n, L - 1)) {
				sea = false;  // filled in at the level this tick: its span is displaced, it is no way to the sea
			}
			// A generated sea column not woken yet counts as it would be.
			sea_near_ = sea_near_ || sea || gen_sea(n);
			sea = sea || (gen_sea(n) && !blocked(n, L - 1) && run_floor(n, L - 1) != INT32_MIN);
			if (sea) {
				if (!blocked(c, L - 1) && run_floor(c, L - 1) != INT32_MIN) {
					seas_.push_back(c);
				}
				break;
			}
		}
	}
}

bool WaterSim::falling_in(const Col &c, int32_t floor, int32_t ceil) const {
	const WaterSpan *s = c.spans();
	for (int k = 0; s && k < WATER_SPANS; ++k) {
		if (s[k].depth > 0 && s[k].bottom > floor && s[k].bottom < ceil) {
			return true;
		}
	}
	return false;
}

// A film with a drop in reach goes there whole, a column a tick: down over an edge, or onto the next dry
// column on the way. Where it is met by water as high as itself it waits (and looks again soon).
void WaterSim::film_down(const Col &c, const WaterSpan &a) {
	uint8_t dirs = drop_dirs(c, a.bottom);
	if (dirs == 0) {
		if (a.depth < 2) {
			return;
		}
		dirs = 0xF;  // nowhere lower: a sheet the pipes left two deep still thins out over dry ground
	}
	const int rot = int((tick_ + hash_col(c.cx, c.cz)) & 3u);
	for (int dd = 0; dd < 4; ++dd) {
		const int d = (dd + rot) & 3;
		if (!((dirs >> d) & 1u)) {
			continue;
		}
		Col b = nbr(c, d);
		if (blocked(b, a.bottom)) {
			const Slot *v = find_slot(c, d, a.bottom, a.bottom + 1);
			if (!v) {
				continue;
			}
			b = col(c.cx + v->dx, c.cz + v->dz);
		}
		const int32_t fb = run_floor(b, a.bottom);
		if (fb == INT32_MIN || fb > a.bottom) {
			continue;
		}
		const WaterSpan *rs = span_at_bottom(b, fb);
		if (rs ? rs->top() >= a.bottom : span_count(b) >= WATER_SPANS) {
			continue;
		}
		Move m{ c, b, a.bottom, fb, run_ceil(b, a.bottom, a.bottom + 64), 1, true };
		if (falling_in(b, fb, m.b_ceil)) {
			continue;
		}
		m.film = true;
		moves_.push_back(m);
		return;
	}
	Drop &r = c.t->drop[size_t(c.i)];
	if (r.dirs != 0 && r.tick != 0 && tick_ - r.tick > 8) {
		r.tick = 0;  // the way is full: another may be nearer now
	}
}

// A film's step is one tick's: remembered a little, so a stream of them is drawn running, and falling.
void WaterSim::note_came(const Col &from, const Col &to, int32_t top) {
	const WaterSpan *s = to.spans();
	int32_t land = INT32_MIN;
	for (int k = 0; s && k < WATER_SPANS; ++k) {
		if (s[k].depth > 0 && s[k].top() <= top) {
			land = std::max(land, s[k].top());
		}
	}
	if (land == INT32_MIN) {
		return;
	}
	Tile &t = *to.t;
	if (t.fell.empty()) {
		t.fell.assign(size_t(n_) * size_t(n_), Fell());
	}
	Fell &f = t.fell[size_t(to.i)];
	if (f.mask == 0) {
		falling_.push_back(to);
	}
	const int ox = from.cx - to.cx, oz = from.cz - to.cz;  // through a slot: over the side nearest to it
	const int side = std::abs(ox) >= std::abs(oz) ? (ox > 0 ? 0 : 1) : (oz > 0 ? 2 : 3);
	for (int d = 0; d < 4; ++d) {
		if (d == side) {
			f.mask |= uint8_t(1u << d);
			if (top - land >= 2) {
				f.falls |= uint8_t(1u << d);
				f.top = std::max(f.top, top);
			}
		}
	}
	f.tick = tick_ + FELL_TICKS;
}

// A spring gives its share a tick toward the nearest drop, or all round; the sea through every opening under
// its level (what is open at the level joins it instead). Never higher than its own top.
void WaterSim::source_gives(const Col &c, const WaterSpan &a) {
	const bool sea = a.aux == WATER_AUX_SEA;
	const int32_t L = a.top();
	const uint8_t dirs = sea ? 0 : drop_dirs(c, a.bottom);
	Give g[4];
	int n = 0;
	for (int d = 0; d < 4; ++d) {
		if (dirs != 0 && !((dirs >> d) & 1u)) {
			continue;
		}
		Col b = nbr(c, d);
		if (sea && (gen_sea(b) || !blocked(b, L - 1))) {
			continue;
		}
		const int32_t y = highest_open(b, a.bottom, L);
		const int32_t fb = y == INT32_MIN ? INT32_MIN : run_floor(b, y);
		if (fb == INT32_MIN) {
			continue;
		}
		const WaterSpan *rs = span_at_bottom(b, fb);
		if (rs ? (rs->kind == WATER_SOURCE || rs->top() >= L) : span_count(b) >= WATER_SPANS) {
			continue;
		}
		const int32_t ceil = run_ceil(b, y, L);
		if (ceil > (rs ? rs->top() : fb) && !falling_in(b, fb, run_ceil(b, y, L + 64))) {
			g[n++] = { c, b, fb, ceil, L, 0 };
		}
	}
	if (n == 0) {
		return;
	}
	if (st_.units_finite >= cfg_.spring_cap) {
		wake(c);
		return;
	}
	for (int j = 0; j < n; ++j) {
		g[j].units = sea ? cfg_.sea_units : cfg_.spring_units / n + (int((tick_ + uint32_t(j)) % uint32_t(n)) < cfg_.spring_units % n ? 1 : 0);
		gives_.push_back(g[j]);
	}
	wake(c);
}

// A column is blocked where any of its voxels is solid, so along a ragged edge (the lips and teeth a dig leaves,
// one to three voxels wide) the columns stood as a wall and water stayed on the brink. This walks the gaps voxel
// by voxel, a layer at a time from the water's top down, and keeps the lowest layer with a way through.
const WaterSim::Slot *WaterSim::find_slot(const Col &c, int d, int32_t lo, int32_t hi) {
	lo = std::max(lo, hi - 8);
	if (hi <= lo) {
		return nullptr;
	}
	Tile &t = *c.t;
	if (t.slot.empty()) {
		t.slot.assign(size_t(n_) * size_t(n_) * 4, Slot());
	}
	Slot &rec = t.slot[size_t(c.i) * 4 + size_t(d)];
	if (rec.ground == ground_version_ && rec.lo == lo && rec.hi == hi) {
		return rec.dx || rec.dz ? &rec : nullptr;
	}
	constexpr int RC = 2;
	const int W = (2 * RC + 1) * C_;
	const uint64_t all = C_ * C_ >= 64 ? ~0ull : (1ull << (C_ * C_)) - 1;
	const bool missing_before = ground_missing_;
	ground_missing_ = false;
	Slot got;
	got.lo = lo;
	got.hi = hi;
	got.ground = ground_version_;
	Col cols[(2 * RC + 1) * (2 * RC + 1)];
	uint64_t solid[(2 * RC + 1) * (2 * RC + 1)] = {};  // a column's once it is looked at
	for (int32_t y = hi - 1; y >= lo; --y) {
		for (Col &v : cols) {
			v = Col();
		}
		const auto look = [&](int ci) {
			if (!cols[ci].t) {
				cols[ci] = col(c.cx + ci % (2 * RC + 1) - RC, c.cz + ci / (2 * RC + 1) - RC);
				solid[ci] = solid_bits(cols[ci], y);
			}
			return solid[ci];
		};
		slot_seen_.assign(size_t(W) * W, 0);
		slot_q_.clear();
		// In over the side of this column toward d.
		for (int k = 0; k < C_; ++k) {
			const int x = RC * C_ + (d == 0 ? C_ : (d == 1 ? -1 : k)), z = RC * C_ + (d == 2 ? C_ : (d == 3 ? -1 : k));
			slot_q_.push_back(uint16_t(z * W + x));
			slot_seen_[size_t(z * W + x)] = 1;
		}
		bool found = false;
		for (size_t h = 0; h < slot_q_.size() && !found; ++h) {
			const int x = slot_q_[h] % W, z = slot_q_[h] / W;
			const int ccx = x / C_, ccz = z / C_, ci = ccz * (2 * RC + 1) + ccx;
			const int ox = ccx - RC, oz = ccz - RC;
			if (ox == 0 && oz == 0) {
				continue;
			}
			const uint64_t sb = look(ci);
			if (sb == all || ((sb >> ((z % C_) * C_ + x % C_)) & 1ull)) {
				continue;
			}
			if (sb == 0) {
				// Open: past the gaps. (One beside this column is its own neighbour: not a way through them.)
				if (std::abs(ox) + std::abs(oz) > 1) {
					const int32_t fb = run_floor(cols[ci], y);
					if (fb != INT32_MIN) {
						got.dx = int8_t(ox);
						got.dz = int8_t(oz);
						got.sill = y;
						got.floor = fb;
						found = true;
					}
				}
				continue;
			}
			for (int e = 0; e < 4; ++e) {
				const int nx = x + DX[e], nz = z + DZ[e];
				if (nx >= 0 && nz >= 0 && nx < W && nz < W && !slot_seen_[size_t(nz * W + nx)]) {
					slot_seen_[size_t(nz * W + nx)] = 1;
					slot_q_.push_back(uint16_t(nz * W + nx));
				}
			}
		}
		if (!found && (got.dx || got.dz)) {
			break;  // the layer over this one is the lowest
		}
	}
	if (got.dx || got.dz) {
		const Col e = col(c.cx + got.dx, c.cz + got.dz);
		if (e.t->slot_from.empty()) {
			e.t->slot_from.assign(size_t(n_) * size_t(n_), 0);
		}
		e.t->slot_from[size_t(e.i)] |= 1u << ((RC - got.dz) * (2 * RC + 1) + (RC - got.dx));
	}
	if (ground_missing_) {
		got.ground = 0;  // asked again
	}
	ground_missing_ = ground_missing_ || missing_before;
	rec = got;
	return rec.dx || rec.dz ? &rec : nullptr;
}

// "Toward the nearest drop", as Minecraft's: a breadth-first search over the columns open on the same
// floor, out to the reach R_, each column labelled with the first step(s) that reached it at its
// distance. The first ring where some column is a drop (open at f, its floor lower and not full of water)
// gives the directions. Walls (blocked at f, or ground not known) stop the search. The answer is kept a
// while, and a tick's searches look at drop_visits columns at most: past that the old answer serves.
uint8_t WaterSim::drop_dirs(const Col &c, int32_t f) {
	Tile &t = *c.t;
	if (t.drop.empty()) {
		t.drop.assign(size_t(n_) * size_t(n_), Drop());
	}
	Drop &rec = t.drop[size_t(c.i)];
	const bool same = rec.tick != 0 && rec.floor == f;
	if (same && tick_ - rec.tick < uint32_t(cfg_.drop_keep_ticks) + (hash_col(c.cx, c.cz) & 15u)) {
		return rec.dirs;
	}
	if (drop_left_ <= 0) {
		return same ? rec.dirs : 0;
	}
	const bool missing_before = ground_missing_;
	ground_missing_ = false;
	const int K = std::max(1, R_);
	const int W = 2 * K + 1;
	bfs_dist_.assign(size_t(W) * W, 0xFFFF);
	bfs_first_.assign(size_t(W) * W, 0);
	const auto at = [&](const Col &b) { return size_t(b.cz - c.cz + K) * W + size_t(b.cx - c.cx + K); };
	bfs_dist_[at(c)] = 0;
	// 0 wall, 1 flat, 2 drop, 3 a wall from this side, for now: of the column beside `from` toward d, or the one
	// past it through a slot (`b` is then that).
	const auto kind = [&](const Col &from, int d, Col &b) -> int {
		drop_left_--;
		bool slot = false;
		if (blocked(b, f)) {
			const uint64_t sb = solid_bits(b, f);
			if (sb == (C_ * C_ >= 64 ? ~0ull : (1ull << (C_ * C_)) - 1)) {
				return 0;
			}
			drop_left_ -= 2;
			const Slot *v = find_slot(from, d, f, f + 1);
			if (!v) {
				return 3;
			}
			b = col(from.cx + v->dx, from.cz + v->dz);
			slot = true;
		}
		const int32_t fb = run_floor(b, f);
		if (fb == INT32_MIN) {
			return slot ? 3 : 0;
		}
		if (fb >= f) {
			return 1;
		}
		const WaterSpan *s = b.spans();
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			if (s[k].depth > 0 && s[k].bottom <= f && s[k].top() >= f) {
				return 1;  // full
			}
		}
		return 2;
	};
	const auto within = [&](const Col &b) { return std::abs(b.cx - c.cx) <= K && std::abs(b.cz - c.cz) <= K; };
	uint8_t found = 0;
	bfs_a_.clear();
	for (int d = 0; d < 4; ++d) {
		Col b = nbr(c, d);
		const int kb = kind(c, d, b);
		if (kb == 2) {
			found |= uint8_t(1u << d);
		} else if (kb == 1 && within(b)) {
			const size_t i = at(b);
			if (bfs_dist_[i] == 1) {
				bfs_first_[i] |= uint8_t(1u << d);
				continue;
			}
			bfs_dist_[i] = 1;
			bfs_first_[i] = uint8_t(1u << d);
			bfs_a_.push_back({ b, uint8_t(1u << d) });
		}
	}
	for (int dist = 2; dist <= K && !found && !bfs_a_.empty(); ++dist) {
		bfs_b_.clear();
		for (const Probe &p : bfs_a_) {
			const uint8_t first = bfs_first_[at(p.c)];  // all the first steps that reached it
			for (int d = 0; d < 4; ++d) {
				Col b = nbr(p.c, d);
				if (!within(b)) {
					continue;
				}
				size_t i = at(b);
				if (bfs_dist_[i] < dist) {
					continue;  // nearer already (or the start)
				}
				if (bfs_dist_[i] == dist) {
					bfs_first_[i] |= first;
					continue;
				}
				const int kb = kind(p.c, d, b);
				if (kb == 2) {
					found |= first;
				} else if (kb == 1) {
					if (!within(b)) {
						continue;
					}
					i = at(b);  // past a slot: another column
					if (bfs_dist_[i] < dist) {
						continue;
					}
					if (bfs_dist_[i] == dist) {
						bfs_first_[i] |= first;
						continue;
					}
					bfs_dist_[i] = uint16_t(dist);
					bfs_first_[i] = first;
					bfs_b_.push_back({ b, first });
				} else if (kb == 0) {
					bfs_dist_[i] = 0;  // a wall: never looked at again
				}
			}
		}
		bfs_a_.swap(bfs_b_);
	}
	st_.drop_searches_last++;
	if (!ground_missing_) {
		rec = { f, tick_, found };
	}
	ground_missing_ = missing_before;
	return found;
}

bool WaterSim::is_edge(const Col &c, int32_t top) {
	// A neighbour that is dry, open at this column's top water voxel and at least two lower there.
	const int32_t y = top - 1;
	for (int d = 0; d < 4; ++d) {
		Col n = nbr(c, d);
		if (blocked(n, y)) {
			continue;
		}
		const int32_t f = run_floor(n, y);
		if (f == INT32_MIN || f > top - 2) {
			continue;
		}
		if (!span_at_bottom(n, f)) {
			return true;
		}
	}
	return false;
}

int WaterSim::relax_edge(const Col &c, const WaterSpan &a) {
	// Columns to the spill's dry edge through finite water that overlaps in height: 0 where this water,
	// one voxel higher, could spill onto dry ground; else one more than the nearest wet neighbour's
	// (their values as last worked out). One relaxation step each time the column is processed.
	int e = EDGE_FAR;
	if (is_edge(c, a.top() + 1)) {
		e = 0;
	} else {
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			const WaterSpan *ns = n.spans();
			for (int j = 0; ns && j < WATER_SPANS; ++j) {
				const WaterSpan &r = ns[j];
				if (r.depth == 0 || r.kind != WATER_FINITE || r.bottom >= a.top() || a.bottom >= r.top()) {
					continue;
				}
				e = std::min(e, int(n.t->edist[n.i]) + 1);
			}
		}
		e = std::min(e, EDGE_FAR);
	}
	c.t->edist[c.i] = uint8_t(e);
	return e;
}

void WaterSim::apply() {
	for (const Displace &d : displaces_) {
		WaterSpan *s = span_at_bottom(d.c, d.bottom);
		if (!s) {
			continue;
		}
		const int units = std::min<int32_t>(d.new_bottom - d.bottom, s->depth);
		if (s->kind == WATER_FINITE) {
			st_.units_displaced += units;
			st_.units_finite -= units;
		}
		if (units >= s->depth) {
			remove_span(d.c, s);
		} else {
			s->depth = uint16_t(s->depth - units);
			s->bottom = d.new_bottom;
			normalize(d.c);
		}
		mark_changed(d.c);
	}
	for (const Fall &f : falls_) {
		WaterSpan *s = span_at_bottom(f.c, f.from);
		if (!s) {
			continue;
		}
		const WaterSpan v = *s;
		shown_fell(f.c, f.from, f.to);
		WaterSpan *r = nullptr;
		WaterSpan *all = f.c.spans();
		for (int k = 0; k < WATER_SPANS; ++k) {
			if (&all[k] != s && all[k].depth > 0 && all[k].top() == f.to) {
				r = &all[k];
			}
		}
		if (r) {
			// Lands on the water under it.
			if (r->kind == WATER_FINITE && v.kind == WATER_FINITE) {
				r->depth = uint16_t(std::min(65535, int(r->depth) + int(v.depth)));
				r->aux = 0;
			} else if (v.kind == WATER_FINITE) {
				st_.units_absorbed += v.depth;
				st_.units_finite -= v.depth;
			}
			remove_span(f.c, s);
		} else {
			s->bottom = f.to;
			normalize(f.c);
		}
		mark_changed(f.c);
	}
	for (const Move &m : moves_) {
		if (falling_in(m.b, m.b_floor, m.b_ceil)) {
			continue;  // it fell in this tick
		}
		if (m.film) {
			// The whole film, its fraction with it (most of what a spill has on the ground is in those).
			WaterSpan *g = span_at_bottom(m.a, m.a_bottom);
			WaterSpan *r = span_at_bottom(m.b, m.b_floor);
			if (!g || g->kind != WATER_FINITE || (r ? r->top() >= m.a_bottom : m.b_floor > m.a_bottom) || (r && r->kind != WATER_FINITE && r->kind != WATER_SOURCE)) {
				continue;
			}
			const uint8_t aux = g->aux;
			const bool whole = g->depth == 1;
			int frac = 0;
			if (r && r->kind == WATER_SOURCE) {
				st_.units_absorbed++;
				st_.units_finite--;
			} else {
				if (FlowRec *fr = flow_rec(m.a, g, false); fr && whole) {
					frac = fr->frac;
				}
				if (r) {
					r->depth++;
					r->aux = 0;
				} else {
					WaterSpan v;
					v.bottom = m.b_floor;
					v.depth = 1;
					v.kind = WATER_FINITE;
					v.aux = uint8_t(std::min(255, aux + int(tick_ & 1u)));  // it dries on the way as it does standing
					if (!add_span(m.b, v)) {
						st_.overflow_refused++;
						continue;
					}
					r = span_at_bottom(m.b, m.b_floor);
				}
				if (frac > 0) {
					FlowRec *fr = flow_rec(m.b, r, true);
					const int sum = int(fr->frac) + frac;
					if (sum < 256) {
						fr->frac = uint8_t(sum);
					} else if (r->top() < m.b_ceil) {
						fr->frac = uint8_t(sum - 256);
						r->depth++;
					} else {
						frac = 0;  // no room for it: to the pool with the film's span
					}
				}
			}
			g = span_at_bottom(m.a, m.a_bottom);  // the receiver's tile may be the giver's
			if (frac > 0) {
				flow_rec(m.a, g, true)->frac = 0;
			}
			if (whole) {
				remove_span(m.a, g);
			} else {
				g->depth--;
				g->aux = 0;
			}
			note_came(m.a, m.b, m.a_bottom + 1);
			st_.moves_last++;
			mark_changed(m.a);
			mark_changed(m.b);
			continue;
		}
		WaterSpan *ga = span_at_bottom(m.a, m.a_bottom);
		if (!ga || ga->kind != WATER_FINITE) {
			continue;
		}
		int acc = std::min<int>(m.units, ga->depth);
		WaterSpan *rb = span_at_bottom(m.b, m.b_floor);
		// No overshoot: with the levels as they are now (other givers may have raised the receiver this
		// tick), the receiver rises at most to the giver's new level. A thin-outward unit (one voxel
		// lower, by design) keeps its one unit while the receiver is still lower.
		const int32_t now = ga->top() - (rb ? rb->top() : m.b_floor);
		acc = std::min<int>(acc, m.thin ? (now >= 1 ? 1 : 0) : now / 2);
		if (acc <= 0) {
			continue;
		}
		if (rb) {
			if (rb->kind != WATER_FINITE) {
				// Into a stream (fed water): it joins it and is gone, counted.
				st_.units_absorbed += acc;
				st_.units_finite -= acc;
			} else {
				acc = std::min<int>(acc, std::min<int32_t>(m.b_ceil - rb->top(), 65535 - rb->depth));
				if (acc <= 0) {
					continue;
				}
				rb->depth = uint16_t(rb->depth + acc);
				rb->aux = 0;
			}
		} else {
			acc = std::min<int>(acc, m.b_ceil - m.b_floor);
			if (acc <= 0) {
				continue;
			}
			WaterSpan v;
			v.bottom = m.b_floor;
			v.depth = uint16_t(acc);
			v.kind = WATER_FINITE;
			if (!add_span(m.b, v)) {
				st_.overflow_refused++;
				continue;
			}
		}
		ga = span_at_bottom(m.a, m.a_bottom);  // the receiver's tile may be the giver's
		if (acc >= ga->depth) {
			remove_span(m.a, ga);
		} else {
			ga->depth = uint16_t(ga->depth - acc);
			ga->aux = 0;
		}
		st_.moves_last++;
		mark_changed(m.a);
		mark_changed(m.b);
	}
	for (const Old &o : olds_) {
		if (WaterSpan *s = span_at_bottom(o.c, o.floor); s && s->kind == WATER_FLOWING) {
			remove_span(o.c, s);
			mark_changed(o.c);
		}
	}
	for (const Give &g : gives_) {
		if (falling_in(g.b, g.floor, g.ceil)) {
			continue;
		}
		WaterSpan *r = span_at_bottom(g.b, g.floor);
		if (r && r->kind != WATER_FINITE) {
			continue;
		}
		const int acc = std::min<int32_t>(g.units, std::min(g.ceil, g.top) - (r ? r->top() : g.floor));
		if (acc <= 0) {
			continue;
		}
		if (r) {
			r->depth = uint16_t(r->depth + acc);
			r->aux = 0;
		} else {
			WaterSpan v;
			v.bottom = g.floor;
			v.depth = uint16_t(acc);
			v.kind = WATER_FINITE;
			if (!add_span(g.b, v)) {
				st_.overflow_refused++;
				continue;
			}
		}
		note_came(g.a, g.b, g.top);
		st_.units_sprung += acc;
		st_.units_finite += acc;
		mark_changed(g.b);
	}
	for (const Col &c : seas_) {
		if (sea_fill(c)) {
			mark_changed(c);  // the next column of the channel looks
		}
	}
}

void WaterSim::dry_and_seed(const Col &c) {
	WaterSpan *s = c.spans();
	if (!s) {
		return;
	}
	for (int k = 0; k < WATER_SPANS; ++k) {
		WaterSpan &w = s[k];
		if (w.depth == 0 || w.kind != WATER_FINITE) {
			continue;
		}
		// Neighbours' finite water touching this span with a top that differs: the body is not level,
		// level it. (A film beside deeper water dries too: a pond loses its shore film once, then is
		// calm; keeping it would leave a 2-deep column among films stuck for ever.)
		bool uneven = false;
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			const WaterSpan *ns = n.spans();
			for (int j = 0; ns && j < WATER_SPANS; ++j) {
				const WaterSpan &r = ns[j];
				if (r.depth == 0 || r.kind != WATER_FINITE || r.bottom >= w.top() || w.bottom >= r.top()) {
					continue;
				}
				uneven |= r.top() != w.top();
			}
		}
		if (uneven) {
			seeds_.push_back(c);
		}
		if (w.depth != 1) {
			continue;
		}
		if (tick_ & 1u) {
			w.aux = uint8_t(std::min(255, w.aux + 1));
		}
		const int span = std::max(0, cfg_.dry_ticks_max - cfg_.dry_ticks_min);
		const int limit = (cfg_.dry_ticks_min + int(hash_col(c.cx, c.cz) % uint32_t(span + 1))) / 2;
		if (w.aux >= limit) {
			st_.units_dried += 1;
			st_.units_finite -= 1;
			remove_span(c, &w);
			mark_changed(c);
			return;  // spans moved: the rest is seen next tick
		}
		wake(c);  // the timer runs on
		st_.films_waiting_last++;
	}
}

void WaterSim::level_body(const Col &seed) {
	// The body: finite spans of neighbouring columns that overlap in height, from the seed's.
	fill_.clear();
	std::vector<int32_t> bottoms;
	const WaterSpan *s0 = seed.spans();
	if (!s0) {
		return;
	}
	int k0 = -1;
	for (int k = 0; k < WATER_SPANS; ++k) {
		if (s0[k].depth > 0 && s0[k].kind == WATER_FINITE) {
			k0 = k;
			break;
		}
	}
	if (k0 < 0) {
		return;
	}
	seed.t->visit[seed.i] = visit_stamp_;
	fill_.push_back(seed);
	bottoms.push_back(s0[k0].bottom);
	int32_t tmin = INT32_MAX, tmax = INT32_MIN;
	bool abort = false;
	for (size_t q = 0; q < fill_.size(); ++q) {
		const Col c = fill_[q];
		const WaterSpan *w = span_at_bottom(c, bottoms[q]);
		if (c.t->changed[c.i] == tick_ || flow_moving(c)) {
			abort = true;  // part of the body is still moving: level it once it is calm
		}
		tmin = std::min(tmin, w->top());
		tmax = std::max(tmax, w->top());
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			if (n.t->visit[n.i] == visit_stamp_) {
				continue;
			}
			const WaterSpan *ns = n.spans();
			for (int j = 0; ns && j < WATER_SPANS; ++j) {
				const WaterSpan &r = ns[j];
				if (r.depth == 0 || r.kind != WATER_FINITE || r.bottom >= w->top() || w->bottom >= r.top()) {
					continue;
				}
				n.t->visit[n.i] = visit_stamp_;
				fill_.push_back(n);
				bottoms.push_back(r.bottom);
				break;
			}
		}
		if (fill_.size() > size_t(cfg_.level_max_columns)) {
			abort = true;
		}
		if (abort) {
			return;
		}
	}
	if (tmax - tmin <= 1) {
		return;
	}
	// Refill from the lowest floor: the highest level H the units fill, the rest one each.
	const size_t n = fill_.size();
	std::vector<int32_t> ceil(n);
	int64_t units = 0;
	int32_t lo = INT32_MAX, hi = INT32_MIN;
	for (size_t q = 0; q < n; ++q) {
		const WaterSpan *w = span_at_bottom(fill_[q], bottoms[q]);
		units += w->depth;
		ceil[q] = std::max(run_ceil(fill_[q], w->top() - 1), w->top());
		lo = std::min(lo, bottoms[q]);
		hi = std::max(hi, ceil[q]);
	}
	auto volume = [&](int32_t H) {
		int64_t v = 0;
		for (size_t q = 0; q < n; ++q) {
			v += std::clamp<int64_t>(int64_t(H) - bottoms[q], 0, int64_t(ceil[q]) - bottoms[q]);
		}
		return v;
	};
	while (lo < hi) {  // the largest H with volume(H) <= units
		const int32_t mid = lo + (hi - lo + 1) / 2;
		if (volume(mid) <= units) {
			lo = mid;
		} else {
			hi = mid - 1;
		}
	}
	const int32_t H = lo;
	int64_t rem = units - volume(H);
	for (size_t q = 0; q < n; ++q) {
		const Col &c = fill_[q];
		WaterSpan *w = span_at_bottom(c, bottoms[q]);
		int64_t nd = std::clamp<int64_t>(int64_t(H) - bottoms[q], 0, int64_t(ceil[q]) - bottoms[q]);
		if (rem > 0 && bottoms[q] <= H && H < ceil[q]) {
			nd++;
			rem--;
		}
		if (nd == w->depth) {
			continue;
		}
		if (nd == 0) {
			remove_span(c, w);
		} else {
			w->depth = uint16_t(nd);
			w->aux = 0;
		}
		mark_changed(c);
		st_.levelled_columns++;
	}
	st_.levelled_bodies++;
}

// ---------------------------------------------------------------------------------------------
// The pipes: finite water's momentum (Docs/WaterPlan.md section 10)
//
// Virtual pipes (O'Brien and Hodgins 1995, Mei et al. 2007) between neighbouring columns' runs. Each
// finite span keeps its outflow toward its 4 neighbours (FlowRec.q, a float: rounding it fed the
// pipes energy and a pond never came to rest) from tick to tick: a pipe speeds up
// with the difference of the water tops and slows by friction, so water keeps going (a flood front, a
// wave sloshing back). The pipe's cross-section is the water above its sill, so a wave runs at
// sqrt(g h) as shallow water does; over a drop the depth drives it, not the height of the fall. A
// tick is several substeps (the pipes' stability: a wave crosses under half a column a substep), each
// in gather form (outflows from the state as it was, then applied). Nodes are made as water reaches
// them within the tick, so a front can cross a column a substep, not a column a tick.
//
// Volume moves in 1/256 of a unit and is exact: a span keeps its fraction in its FlowRec, and the
// fraction of a span that goes away (dried, scooped, absorbed) waits in a pool until it makes a unit
// (counted as dried). Columns keep their last voxel (the film: it dries or thins by the rules above);
// a dry column gets water only when a whole voxel comes; fed water (streams, springs, the sea) takes
// finite water in as whole units (absorbed, counted). Movement under half a voxel of head and slower
// than EPS a substep stops, so a body comes to rest (calm, then levelled as one by level_body).

WaterSim::FlowRec *WaterSim::flow_rec(const Col &c, const WaterSpan *s, bool create) {
	Tile &t = *c.t;
	if (t.flow.empty()) {
		if (!create) {
			return nullptr;
		}
		t.flow.assign(size_t(n_) * size_t(n_) * WATER_SPANS, FlowRec());
	}
	return &t.flow[size_t(c.i) * WATER_SPANS + size_t(s - c.spans())];
}

void WaterSim::flow_release(const Col &c, const WaterSpan *s) {
	FlowRec *r = flow_rec(c, s, false);
	if (!r) {
		return;
	}
	if (r->frac != 0) {
		st_.frac_pool += r->frac;
		while (st_.frac_pool >= 256) {
			st_.frac_pool -= 256;
			st_.units_dried++;
			st_.units_finite--;
		}
	}
	*r = FlowRec();
}

bool WaterSim::flow_moving(const Col &c) const {
	if (c.t->flow.empty()) {
		return false;
	}
	const FlowRec *r = &c.t->flow[size_t(c.i) * WATER_SPANS];
	for (int k = 0; k < WATER_SPANS; ++k) {
		if (r[k].q[0] > 0.f || r[k].q[1] > 0.f || r[k].q[2] > 0.f || r[k].q[3] > 0.f) {
			return true;
		}
	}
	return false;
}

int32_t WaterSim::flow_find(const Col &c, int32_t floor) const {
	const Tile &t = *c.t;
	if (t.fn.empty()) {
		return -1;
	}
	for (int s = 0; s < 2; ++s) {
		const size_t k = size_t(c.i) * 2 + size_t(s);
		if (t.fn_tick[k] == tick_ && fnodes_[size_t(t.fn[k])].floor == floor) {
			return t.fn[k];
		}
	}
	return -1;
}

int32_t WaterSim::flow_new(const Col &c, int32_t floor) {
	Tile &t = *c.t;
	if (t.fn.empty()) {
		t.fn_tick.assign(size_t(n_) * size_t(n_) * 2, 0);
		t.fn.assign(size_t(n_) * size_t(n_) * 2, -1);
	}
	int slot = -1, dry_here = 0;
	for (int s = 0; s < 2; ++s) {
		const size_t k = size_t(c.i) * 2 + size_t(s);
		if (t.fn_tick[k] != tick_) {
			slot = slot < 0 ? s : slot;
		} else {
			const FNode &o = fnodes_[size_t(t.fn[k])];
			dry_here += (o.V0 == 0 && !o.sink) ? 1 : 0;
		}
	}
	if (slot < 0) {
		return FN_WALL;
	}
	// The run's water: a span resting on its floor (finite: a node; fed: a sink), falling water in it (a
	// wall this tick: it lands first), or none (dry: is there room for a span?).
	const WaterSpan *own = nullptr;
	// The run's ceiling, looked up only as high as this water can climb in a tick (64 voxels over it: a
	// scan up through open sky for every node was half of a flood's tick). Water that ever got higher
	// is taken back by the write-back's ceiling fix.
	int32_t top = floor;
	if (const WaterSpan *s = c.spans()) {
		for (int k = 0; k < WATER_SPANS; ++k) {
			if (s[k].depth > 0 && s[k].bottom == floor) {
				top = s[k].top();
			}
		}
	}
	const bool missing_before = ground_missing_;
	ground_missing_ = false;
	const int32_t ceil = run_ceil(c, floor, top + 64);
	const bool ceil_unknown = ground_missing_;  // a sector not there yet: this node is not kept
	ground_missing_ = ground_missing_ || missing_before;
	if (const WaterSpan *s = c.spans()) {
		for (int k = 0; k < WATER_SPANS; ++k) {
			if (s[k].depth == 0 || s[k].bottom < floor) {
				continue;
			}
			// Over the ceiling; or falling from higher than it was looked up to, in the same open run.
			if (s[k].bottom >= ceil && (ceil < top + 64 || run_ceil(c, ceil - 1, s[k].bottom + 1) <= s[k].bottom)) {
				continue;
			}
			if (s[k].bottom != floor) {
				return FN_WALL;
			}
			own = &s[k];
		}
	}
	if (!own && span_count(c) + dry_here >= WATER_SPANS) {
		st_.overflow_refused++;
		return FN_WALL;
	}
	if (fnodes_.size() >= size_t(std::max(1, cfg_.flow_max_nodes))) {
		st_.flow_capped_last++;
		return FN_WALL;
	}
	FNode n;
	n.c = c;
	n.floor = floor;
	n.ceil = ceil;
	n.V0 = 0;
	n.sink = 0;
	n.wait = 0;
	n.dry = own ? 0 : 1;
	n.dirs = 0;
	n.slots = 0;
	n.dd = 0.f;
	for (int k = 0; k < 4; ++k) {
		n.out[k] = 0.f;
		n.moved[k] = 0.f;
		n.nb[k] = FN_UNRES;
		n.sill[k] = 0;
		n.T[k] = 0;
		n.lhi[k] = LINK_REDO;
		n.ly[k] = INT32_MIN;
		n.lep[k] = 0;
	}
	n.gep = ceil_unknown ? 0u : t.ground_epoch;  // epochs start at 1
	n.ccap = top + 64;
	n.slot = uint8_t(slot);
	n.keep = 0;
	if (own) {
		n.V0 = int32_t(own->depth) * 256;
		if (own->kind == WATER_FINITE) {
			if (const FlowRec *r = flow_rec(c, own, false)) {
				n.V0 += r->frac;
				for (int k = 0; k < 4; ++k) {
					n.out[k] = r->q[k] / float(fsub_);
				}
			}
		} else {
			n.sink = 1;
		}
	}
	n.V = n.V0;
	n.d = float(n.V0) / 256.f;
	const int32_t idx = int32_t(fnodes_.size());
	t.fn_tick[size_t(c.i) * 2 + size_t(slot)] = tick_;
	t.fn[size_t(c.i) * 2 + size_t(slot)] = idx;
	fnodes_.push_back(n);
	return idx;
}

int32_t WaterSim::flow_resolve(int32_t i, int k) {
	const Col c = fnodes_[size_t(i)].c;
	const int32_t f = fnodes_[size_t(i)].floor;
	// The neighbour's run open beside this water (as high as it may rise this tick).
	const int32_t hi = std::min(fnodes_[size_t(i)].ceil, f + int32_t(fnodes_[size_t(i)].d) + 2);
	const Col b = nbr(c, k);
	ground_missing_ = false;
	const uint32_t capped = st_.flow_capped_last;
	int32_t j = FN_WALL;
	bool redo = false;  // a wall for this tick only (no slot, no room, the cap): not kept
	const int32_t y = highest_open(b, f, hi);
	// Kept while a look-up top would find the same: under it nothing open (none found), the same voxel,
	// or (a run found) any top whose voxel below is in that run, from its floor (or this floor) to its
	// ceiling (looked up to 64 over this top).
	int32_t lo_ok = y, hi_ok = hi;
	if (y != INT32_MIN) {
		const int32_t fb = run_floor(b, y);
		if (fb != INT32_MIN) {
			j = flow_find(b, fb);
			if (j < 0) {
				j = flow_new(b, fb);
				redo = j < 0;
			}
			lo_ok = std::max(f, fb);
			hi_ok = std::max(hi, run_ceil(b, y, hi + 64));
		}
	}
	if (y == INT32_MIN && !ground_missing_) {
		// Nothing open beside it: through the gaps of a partly solid column, one way, while this side is higher.
		const int32_t top = f + int32_t(fnodes_[size_t(i)].d);
		if (const Slot *v = top > f + 1 ? find_slot(c, k, f, top) : nullptr) {
			const int32_t sill = v->sill, fe = v->floor;
			const Col e = col(c.cx + v->dx, c.cz + v->dz);
			j = flow_find(e, fe);
			if (j < 0) {
				j = flow_new(e, fe);
			}
			FNode &a = fnodes_[size_t(i)];
			a.nb[k] = j;
			a.sill[k] = sill;
			a.slots |= uint8_t(1u << k);
			a.lhi[k] = LINK_REDO;  // looked up each tick (the slot itself is kept)
			a.wait |= j < 0 ? 1 : 0;
			if (j >= 0) {
				fone_.push_back(uint32_t(i) * 4u + uint32_t(k));
			}
			return j;
		}
	}
	FNode &a = fnodes_[size_t(i)];
	a.slots &= uint8_t(~(1u << k));
	if (j < 0 && (ground_missing_ || st_.flow_capped_last != capped)) {
		a.wait = 1;  // its ground is being worked out, or the cap: this water looks again next tick
	}
	a.nb[k] = j;
	a.lhi[k] = (redo || ground_missing_) ? LINK_REDO : hi_ok;
	a.ly[k] = lo_ok;
	a.lep[k] = b.t->ground_epoch;
	if (j >= 0 && fnodes_[size_t(j)].nb[k ^ 1] == FN_UNRES) {
		fnodes_[size_t(j)].nb[k ^ 1] = i;
		fnodes_[size_t(j)].lhi[k ^ 1] = LINK_REDO;  // set from this side: made again from it next tick
	}
	if (j >= 0 && fnodes_[size_t(j)].nb[k ^ 1] != i) {
		fone_.push_back(uint32_t(i) * 4u + uint32_t(k));  // one-way: its receiver does not gather it
	}
	return j;
}

// Section 15: the node graph kept from tick to tick. A node stays while what it was made from holds: its
// tile's ground (epoch), its run's water (one span resting on its floor, or none and room for one) and
// its ceiling; it is refreshed from its span (volume, outflows) as flow_new would make it. A link stays
// while the neighbour tile's ground is unchanged and the look-up would find the same voxel (its top
// still between the voxel found and the top it was looked up to), and its node was kept. Kept: the
// nodes of the columns this tick looks at, and the nodes those with water to give link to (the ring a
// wave reaches first). Links made from the other side (pairs set by a neighbour) are set again from it.
void WaterSim::flow_keep() {
	const size_t N = fnodes_.size();
	const uint32_t old = fgraph_tick_;
	const size_t nn = size_t(n_) * size_t(n_);
	for (const Col &c : cur_) {
		Tile &t = *c.t;
		if (t.fcur.empty()) {
			t.fcur.assign(nn, 0);
		}
		t.fcur[c.i] = tick_;
	}
	const int threads = std::clamp(cfg_.flow_threads, 1, 16);
	const bool use_team = threads > 1 && N >= size_t(std::max(1, cfg_.flow_parallel_nodes));
	if (use_team && (!team_ || team_->size() != threads)) {
		team_ = std::make_unique<WorkerTeam>(threads);
	}
	auto par = [&](size_t n, const std::function<void(size_t, size_t)> &fn) {
		if (use_team) {
			team_->run(n, 2048, fn);
		} else {
			fn(0, n);
		}
	};
	// Each node against its own column (on the team: nothing but the node is written).
	par(N, [&](size_t i0, size_t i1) {
		for (size_t i = i0; i < i1; ++i) {
			FNode &a = fnodes_[i];
			a.keep = 0;
			const Tile &t = *a.c.t;
			if (t.ground_epoch != a.gep) {
				continue;
			}
			const WaterSpan *own = nullptr;
			bool falling = false;
			int count = 0;
			if (const WaterSpan *s = a.c.spans()) {
				for (int k = 0; k < WATER_SPANS; ++k) {
					if (s[k].depth == 0) {
						continue;
					}
					count++;
					if (s[k].bottom < a.floor || (s[k].bottom >= a.ceil && a.ceil < a.ccap)) {
						continue;  // (past a ceiling only looked up so far: flow_new tells)
					}
					if (s[k].bottom != a.floor) {
						falling = true;  // water falling in the run: a wall until it lands
					} else {
						own = &s[k];
					}
				}
			}
			if (falling) {
				continue;
			}
			if (!own) {
				const size_t o = size_t(a.c.i) * 2 + size_t(a.slot ^ 1);
				const int other = (!t.fn.empty() && t.fn_tick[o] == old) ? 1 : 0;
				if (count + other >= WATER_SPANS) {
					continue;  // no room for a span (flow_new's rule)
				}
			}
			a.V0 = 0;
			a.sink = 0;
			a.wait = 0;
			for (int k = 0; k < 4; ++k) {
				a.out[k] = 0.f;
				a.moved[k] = 0.f;
				a.T[k] = 0;
			}
			if (own) {
				a.V0 = int32_t(own->depth) * 256;
				if (own->kind == WATER_FINITE) {
					if (!t.flow.empty()) {
						const FlowRec &r = t.flow[size_t(a.c.i) * WATER_SPANS + size_t(own - a.c.spans())];
						a.V0 += r.frac;
						for (int k = 0; k < 4; ++k) {
							a.out[k] = r.q[k] / float(fsub_);
						}
					}
				} else {
					a.sink = 1;
				}
			}
			a.V = a.V0;
			a.d = float(a.V0) / 256.f;
			const int32_t top = a.floor + (a.V0 >> 8);
			a.keep = (a.ceil < a.ccap || top + 64 <= a.ccap) ? 1 : 2;  // 2: its ceiling looked up higher
		}
	});
	// Ceilings looked up higher (ground reads: on this thread); which nodes stay.
	for (size_t i = 0; i < N; ++i) {
		FNode &a = fnodes_[i];
		if (a.keep == 2) {
			a.ccap = a.floor + (a.V0 >> 8) + 64;
			ground_missing_ = false;
			a.ceil = run_ceil(a.c, a.floor, a.ccap);
			a.keep = ground_missing_ ? 0 : 1;
		}
		if (a.keep == 1 && !a.sink && a.V0 > 0 && !a.c.t->fcur.empty() && a.c.t->fcur[a.c.i] == tick_) {
			a.keep = 3;  // finite water of a column this tick looks at (a seed)
		}
	}
	for (size_t i = 0; i < N; ++i) {
		const FNode &a = fnodes_[i];
		if (a.keep != 3 || a.sink || a.V0 <= 256) {
			continue;
		}
		for (int k = 0; k < 4; ++k) {
			const int32_t j = a.nb[k];
			if (j >= 0 && fnodes_[size_t(j)].keep == 1) {
				fnodes_[size_t(j)].keep = 4;  // beside water that can give
			}
		}
	}
	fmap_.assign(N, -1);
	size_t M = 0;
	for (size_t i = 0; i < N; ++i) {
		if (fnodes_[i].keep >= 3) {
			fmap_[i] = int32_t(M);
			if (M != i) {
				fnodes_[M] = fnodes_[i];
			}
			FNode &a = fnodes_[M];
			Tile &t = *a.c.t;
			const size_t s = size_t(a.c.i) * 2 + size_t(a.slot);
			t.fn[s] = int32_t(M);
			t.fn_tick[s] = tick_;
			M++;
		}
	}
	fnodes_.resize(M);
	// Links (on the team: each node writes only its own).
	par(M, [&](size_t i0, size_t i1) {
		for (size_t i = i0; i < i1; ++i) {
			FNode &a = fnodes_[i];
			const int32_t hi = std::min(a.ceil, a.floor + (a.V0 >> 8) + 2);
			const int lx = a.c.i % n_, lz = a.c.i / n_;
			for (int k = 0; k < 4; ++k) {
				const int32_t j = a.nb[k];
				if (j == FN_UNRES || a.lhi[k] == LINK_REDO) {
					a.nb[k] = FN_UNRES;
					continue;
				}
				const int nx = lx + DX[k], nz = lz + DZ[k];
				const Tile *bt = (nx >= 0 && nx < n_ && nz >= 0 && nz < n_) ? a.c.t : a.c.t->nb[k];
				const bool same = bt && bt->ground_epoch == a.lep[k] &&
						(a.ly[k] == INT32_MIN ? hi <= a.lhi[k] : (hi > a.ly[k] && hi <= a.lhi[k]));
				if (!same) {
					a.nb[k] = FN_UNRES;
				} else if (j >= 0) {
					a.nb[k] = fmap_[size_t(j)] >= 0 ? fmap_[size_t(j)] : FN_UNRES;
				}
			}
		}
	});
	// Pairs set from the giving side, the one-way links in node order (as flow_resolve makes them).
	uint32_t links = 0;
	for (size_t i = 0; i < M; ++i) {
		for (int k = 0; k < 4; ++k) {
			const int32_t j = fnodes_[i].nb[k];
			if (j == FN_UNRES) {
				continue;
			}
			links++;
			if (j < 0) {
				continue;
			}
			FNode &b = fnodes_[size_t(j)];
			if (b.nb[k ^ 1] == FN_UNRES) {
				b.nb[k ^ 1] = int32_t(i);
				b.lhi[k ^ 1] = LINK_REDO;
			}
			if (b.nb[k ^ 1] != int32_t(i)) {
				fone_.push_back(uint32_t(i) * 4u + uint32_t(k));
			}
		}
	}
	st_.flow_kept_last = uint32_t(M);
	st_.flow_links_kept_last = links;
}

void WaterSim::flow() {
	st_.flow_nodes_last = 0;
	st_.flow_substeps_last = 0;
	st_.flow_moving_last = 0;
	st_.flow_capped_last = 0;
	st_.flow_fixes_last = 0;
	st_.flow_kept_last = 0;
	st_.flow_links_kept_last = 0;
	if (cfg_.flow_substeps == 0) {
		fgraph_tick_ = 0;
		return;
	}
	fone_.clear();
	int32_t hmax = 0;
	for (const Col &c : cur_) {
		if (const WaterSpan *s = c.spans()) {
			for (int k = 0; k < WATER_SPANS; ++k) {
				if (s[k].depth > 0 && s[k].kind == WATER_FINITE) {
					hmax = std::max<int32_t>(hmax, s[k].depth);
				}
			}
		}
	}
	if (hmax <= 1) {
		fnodes_.clear();
		fgraph_tick_ = 0;
		return;  // films only: the thin and dry rules
	}
	// Substeps: a wave runs at sqrt(g h). The pipes are stable while it crosses under 1/sqrt(2) of a
	// column a substep (8 G h < 4); 0.625 keeps a margin.
	const float vm = float(VOXEL_SIZE_M), dx = float(C_) * vm;
	if (cfg_.flow_substeps > 0) {
		fsub_ = cfg_.flow_substeps;
	} else {
		// Deep water (a lake, a flooded shaft) would want many: it is driven as if no deeper than the cap
		// allows (fhu_), so one deep column does not set the cost of a whole flood.
		const float wave = std::sqrt(9.81f * std::min(float(hmax) * vm, cfg_.flow_depth_cap_m));
		fsub_ = std::clamp(int(std::ceil(1.6f * wave * cfg_.flow_tick_s / dx)), 2, 16);
	}
	fdt_ = cfg_.flow_tick_s / float(fsub_);
	fG_ = fdt_ * fdt_ * 9.81f * vm / (dx * dx);
	fhu_ = 0.39f / fG_;  // G h under (1 / 1.6)^2: the Courant number the substeps were picked for
	auto tp = Clock::now();
	// The last tick's nodes and links still true (section 15), or none.
	if (cfg_.flow_keep_graph && fgraph_tick_ != 0 && !fnodes_.empty()) {
		flow_keep();
	} else {
		fnodes_.clear();
	}
	fgraph_tick_ = tick_;
	// The resting finite water of the columns this tick looks at.
	for (const Col &c : cur_) {
		const WaterSpan *s = c.spans();
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			if (s[k].depth == 0 || s[k].kind != WATER_FINITE) {
				continue;
			}
			const int32_t b = s[k].bottom;
			if (flow_find(c, b) >= 0 || (!rest_known(c, b) && run_floor(c, b) != b)) {
				continue;  // a node already, falling, or its ground not known
			}
			flow_new(c, b);
		}
	}
	// The water a wave can reach this tick (a ring a substep) takes part from the first substep: a column
	// brought in later answers a substep late, and that lag fed ripples that never died down. Dry
	// columns and films give nothing yet: their neighbours are looked up when they do.
	for (size_t lo = 0, r = 0; r < size_t(fsub_) && lo < fnodes_.size(); ++r) {
		const size_t hi = fnodes_.size();
		for (size_t i = lo; i < hi; ++i) {
			if (fnodes_[i].sink || fnodes_[i].V0 <= 256) {
				continue;
			}
			for (int k = 0; k < 4; ++k) {
				if (fnodes_[i].nb[k] == FN_UNRES) {
					flow_resolve(int32_t(i), k);
				}
			}
		}
		lo = hi;
	}
	// The way down, for water with dry ground beside it (it spreads there first, section 24).
	const float pull = float(std::max(0, cfg_.drop_pull));
	for (FNode &a : fnodes_) {
		a.dd = 0.f;
		a.dry = a.V0 == 0 && !a.sink ? 1 : 0;
		a.dirs = 0;
	}
	for (FNode &a : fnodes_) {
		if (a.sink || a.V0 < 512 || a.V0 > 256 * 16) {
			continue;
		}
		for (int k = 0; k < 4; ++k) {
			if (a.nb[k] >= 0 && fnodes_[size_t(a.nb[k])].dry) {
				a.dirs = drop_dirs(a.c, a.floor);
				// Held back from ground it would spread over: it looks again, for the drop may be gone by then.
				a.wait |= a.dirs != 0 ? 1 : 0;
				break;
			}
		}
	}
	st_.flow_build_ms_total += ms_since(tp);
	tp = Clock::now();
	constexpr float DEEP = 4.f;   // voxels: shallower water runs on over small heads
	constexpr float SLOW = 0.2f;  // of a wave's speed
	const float damp = cfg_.flow_damping, back = cfg_.flow_friction_back;
	const float k0 = cfg_.flow_friction, k1 = cfg_.flow_friction_shallow / vm;
	constexpr float THETA = 0.5f;  // voxels of head that start a still pipe
	constexpr float EPS = 0.01f;   // voxels a substep under which a pipe with less head stops
	// The level a node's neighbours see: dry ground counts as a voxel deep, so water steps onto it only
	// from two voxels up, as the finite rule's "two lower" (a film stops spreading). Fed water is its top.
	auto level = [](const FNode &n) {
		return float(n.floor) + (n.sink ? float(n.V0) / 256.f : std::max(n.d, 1.f));
	};
	auto surface = [](const FNode &n) {
		return float(n.floor) + (n.sink ? float(n.V0) / 256.f : n.d);
	};
	// The substeps' loops: over the team's threads when there are enough nodes to be worth waking it.
	const int threads = std::clamp(cfg_.flow_threads, 1, 16);
	if (threads > 1 && (!team_ || team_->size() != threads)) {
		team_ = std::make_unique<WorkerTeam>(threads);
	}
	const bool use_team = threads > 1 && fnodes_.size() >= size_t(std::max(1, cfg_.flow_parallel_nodes));
	auto par = [&](size_t n, const std::function<void(size_t, size_t)> &fn) {
		if (use_team) {
			team_->run(n, 2048, fn);
		} else {
			fn(0, n);
		}
	};
	st_.flow_threads_last = uint32_t(use_team ? threads : 1);
	double resolve_ms = 0.0;  // node making inside the substeps: counted with the build
	for (int sub = 0; sub < fsub_; ++sub) {
		// Water that can give looks up its neighbours (a ring a substep; the nodes it adds join next one).
		const auto tr = Clock::now();
		const size_t N0 = fnodes_.size();
		for (size_t i = 0; i < N0; ++i) {
			if (fnodes_[i].sink || fnodes_[i].d <= 1.f) {
				continue;
			}
			for (int k = 0; k < 4; ++k) {
				if (fnodes_[i].nb[k] == FN_UNRES) {
					flow_resolve(int32_t(i), k);  // may add nodes: no reference is held across it
				}
			}
		}
		resolve_ms += ms_since(tr);
		// One signed flux an edge, driven by the upstream side's water above the sill. Two one-way pipes
		// on an edge, each driven by its own side, pumped a counterflow (their sum grows by G (da - db)^2
		// a substep) that friction held at 10 cm columns only as a slosh that never died down.
		// Each phase works node by node from what the phase before it left (section 12), so the team's
		// threads may split the nodes any way: the result is the same.
		const size_t N = fnodes_.size();
		par(N, [&](size_t i0, size_t i1) {
			for (size_t i = i0; i < i1; ++i) {
				FNode &n = fnodes_[i];
				n.lev = level(n);
				n.surf = surface(n);
				n.room = n.sink ? 1e9f : std::max(0.f, float(n.ceil - n.floor) - n.d);
			}
		});
		// An edge is worked out by the lower node of a pair (both outflows), or by its giver when one-way.
		par(N, [&](size_t i0, size_t i1) {
			for (size_t i = i0; i < i1; ++i) {
				for (int k = 0; k < 4; ++k) {
					const int32_t j = fnodes_[i].nb[k];
					FNode &a = fnodes_[i];
					if (j < 0) {
						a.out[k] = 0.f;
						continue;
					}
					FNode &b = fnodes_[size_t(j)];
					if ((a.slots >> k) & 1u) {
						// Through a slot: one way, from this side while it stands a voxel over the sill's film
						// and the water there (the other side has a link of its own).
						const float sill = float(a.sill[k]);
						const float hu = a.surf - sill;
						const float h = a.surf - std::max(b.surf, sill) - 1.f;
						float q = 0.f;
						if (h > 0.f && hu > 0.f) {
							q = a.out[k] * std::max(0.f, 1.f - fdt_ * (k0 + k1 / std::max(hu, 1.f)));
							q = std::min(q + fG_ * std::min(hu, fhu_) * std::min(h, hu), std::min(h, b.room));
						}
						a.out[k] = q;
						continue;
					}
					const bool pair = b.nb[k ^ 1] == int32_t(i) && !((b.slots >> (k ^ 1)) & 1u);
					if (pair && size_t(j) < i) {
						continue;  // done from b
					}
					const float sill = float(std::max(a.floor, b.floor));
					const float hda = a.surf - sill, hdb = b.surf - sill;
					float h = a.lev - b.lev;
					if (h > 0.f && b.dry && a.dirs && !((a.dirs >> k) & 1u)) {
						h = std::max(0.f, h - pull);
					} else if (h < 0.f && a.dry && b.dirs && !((b.dirs >> (k ^ 1)) & 1u)) {
						h = std::min(0.f, h + pull);
					}
					float q = a.out[k] - (pair ? b.out[k ^ 1] : 0.f);
					const float hq = q > 0.f ? hda : (q < 0.f ? hdb : (h >= 0.f ? hda : hdb));
					float drag = k0 + k1 / std::max(hq, 1.f);
					if (q * h < 0.f && std::min(hda, hdb) >= DEEP) {
						// Running on against the head, slowly for its depth (q over hq sqrt(G hq) is its speed over a
						// wave's): a slosh, and it dies. A flood runs near a wave's own speed: left alone.
						const float fr = std::fabs(q) / (hq * std::sqrt(fG_ * hq));
						drag += back * std::max(0.f, 1.f - fr / SLOW);
					}
					q *= std::max(0.f, 1.f - fdt_ * drag);
					const float hu = h >= 0.f ? hda : hdb;  // the head is capped by the depth over a drop
					if (hu > 0.f) {
						q += fG_ * std::min(hu, fhu_) * std::clamp(h, -hu, hu);
					}
					if (std::min(hda, hdb) >= DEEP) {
						// Against the turn of short waves (columns trading voxels every tick, section 25).
						q += damp * (a.dd - b.dd);
					}
					q = std::clamp(q, -std::max(hdb, 0.f), std::max(hda, 0.f));
					if (a.sink) {
						q = std::min(q, 0.f);  // fed water gives nothing
					}
					if (b.sink || !pair) {
						q = std::max(q, 0.f);
					}
					// No more than the room under the receiver's ceiling (a flooded cave passage): the
					// write-back took the rest back every tick, in chains.
					q = std::clamp(q, -a.room, b.room);
					// A small pipe between deep water under a tiny head (either way: section 25) is the turn of a slosh
					// the rounding to 1/256 keeps alive: it stops there. (At 20 cm two columns 11 deep traded
					// 11/256 of a voxel every two ticks for ever, never calm; section 22.) Thin water is left
					// its momentum: a spreading sheet runs on it against small heads.
					const bool slosh = std::fabs(q) < 4.f * EPS && std::fabs(h) < 0.125f && std::min(hda, hdb) >= 4.f;
					if ((std::fabs(q) < EPS && std::fabs(h) < THETA) || slosh) {
						q = 0.f;
					}
					a.out[k] = std::max(q, 0.f);
					if (pair) {
						b.out[k ^ 1] = std::max(-q, 0.f);
					}
				}
			}
		});
		par(N, [&](size_t i0, size_t i1) {
			for (size_t i = i0; i < i1; ++i) {
				FNode &a = fnodes_[i];
				const float avail = a.sink ? 0.f : a.d - 1.f;  // the last voxel stays (a film: it thins and dries by the rules)
				const float total = a.out[0] + a.out[1] + a.out[2] + a.out[3];
				if (total > avail) {
					const float sc = avail > 0.f ? avail / total : 0.f;
					for (int k = 0; k < 4; ++k) {
						a.out[k] *= sc;
					}
				}
			}
		});
		// Gathered: each node takes off its outflows and adds what its pair neighbours send it; the few
		// one-way pipes (fone_) are added after, in the order they were made.
		par(N, [&](size_t i0, size_t i1) {
			for (size_t i = i0; i < i1; ++i) {
				FNode &a = fnodes_[i];
				if (a.sink) {
					continue;
				}
				float d = a.d;
				for (int k = 0; k < 4; ++k) {
					if (a.out[k] > 0.f) {
						d -= a.out[k];
						a.moved[k] += a.out[k];
					}
				}
				for (int k = 0; k < 4; ++k) {
					const int32_t j = a.nb[k];
					if (j >= 0) {
						const FNode &b = fnodes_[size_t(j)];
						if (b.nb[k ^ 1] == int32_t(i) && !((b.slots >> (k ^ 1)) & 1u) && !b.sink && b.out[k ^ 1] > 0.f) {
							d += b.out[k ^ 1];
						}
					}
				}
				a.dd = d - a.d;
				a.d = d;
			}
		});
		for (const uint32_t e : fone_) {
			const FNode &a = fnodes_[e / 4];
			const float o = a.out[e % 4];
			if (!a.sink && o > 0.f) {
				FNode &b = fnodes_[size_t(a.nb[e % 4])];
				b.d += o;
				b.dd += o;
			}
		}
	}

	st_.flow_sub_ms_total += ms_since(tp) - resolve_ms;
	st_.flow_build_ms_total += resolve_ms;
	tp = Clock::now();
	// The tick's transfers in 1/256 units (whole units into fed water), applied to whole volumes.
	const size_t N = fnodes_.size();
	for (size_t i = 0; i < N; ++i) {
		fnodes_[i].V = fnodes_[i].V0;
	}
	fin_start_.assign(N + 1, 0);
	for (size_t i = 0; i < N; ++i) {
		FNode &a = fnodes_[i];
		if (a.sink) {
			continue;
		}
		for (int k = 0; k < 4; ++k) {
			int32_t T = 0;
			if (a.nb[k] >= 0 && a.moved[k] > 0.f) {
				T = int32_t(a.moved[k] * 256.f);
				if (fnodes_[size_t(a.nb[k])].sink) {
					T &= ~255;
				}
			}
			a.T[k] = T;
			if (T > 0) {
				a.V -= T;
				fnodes_[size_t(a.nb[k])].V += T;
				fin_start_[size_t(a.nb[k]) + 1]++;
			}
		}
	}
	for (size_t i = 0; i < N; ++i) {
		fin_start_[i + 1] += fin_start_[i];
	}
	fin_.resize(fin_start_[N]);
	{
		std::vector<uint32_t> &cur = fwork_cursor_;
		cur.assign(fin_start_.begin(), fin_start_.end() - 1);
		for (size_t i = 0; i < N; ++i) {
			for (int k = 0; k < 4; ++k) {
				if (fnodes_[i].T[k] > 0) {
					fin_[cur[size_t(fnodes_[i].nb[k])]++] = uint32_t(i * 4 + size_t(k));
				}
			}
		}
	}
	// Fixes (rounding, and the float substeps against whole voxels): a wet column keeps its voxel, a
	// dry one takes water only as a whole voxel, none rises over its ceiling. Transfers are only ever
	// taken back, so this ends.
	auto cap = [&](const FNode &a) { return std::max<int64_t>(int64_t(a.ceil - a.floor) * 256, a.V0); };
	auto bad = [&](const FNode &a) {
		if (a.sink) {
			return false;
		}
		return (a.V0 > 0 ? a.V < 256 : (a.V > 0 && a.V < 256)) || int64_t(a.V) > cap(a);
	};
	fqueued_.assign(N, 0);
	fwork_.clear();
	for (size_t i = 0; i < N; ++i) {
		if (bad(fnodes_[i])) {
			fqueued_[i] = 1;
			fwork_.push_back(int32_t(i));
		}
	}
	auto push = [&](int32_t j) {
		if (!fqueued_[size_t(j)] && bad(fnodes_[size_t(j)])) {
			fqueued_[size_t(j)] = 1;
			fwork_.push_back(j);
		}
	};
	// Take back up to `amount` of transfer (i, k); returns what was taken. `stop`: the pipe loses its
	// momentum too (water that did not get onto dry ground).
	auto take_back = [&](int32_t i, int k, int32_t amount, bool stop = false) {
		FNode &a = fnodes_[size_t(i)];
		if (a.T[k] <= 0) {
			return 0;
		}
		const int32_t j = a.nb[k];
		int32_t t = std::min(amount, a.T[k]);
		if (fnodes_[size_t(j)].sink) {
			t = std::min(a.T[k], (t + 255) & ~255);
		}
		if (t <= 0) {
			return 0;
		}
		a.T[k] -= t;
		a.V += t;
		fnodes_[size_t(j)].V -= t;
		if (stop) {
			a.out[k] = 0.f;
		}
		push(i);
		push(j);
		return t;
	};
	auto stop_dry = [&](int32_t i) {
		for (int k = 0; k < 4; ++k) {
			take_back(i, k, INT32_MAX, true);
		}
		for (uint32_t q = fin_start_[size_t(i)]; q < fin_start_[size_t(i) + 1]; ++q) {
			take_back(int32_t(fin_[q] / 4), int(fin_[q] % 4), INT32_MAX, true);
		}
	};
	// Dry columns that got part of a voxel: the most first, made a whole voxel where their givers can
	// spare it (keeping their own voxel), so a 2-deep column spreads to a neighbour as the finite rule
	// does; under a quarter voxel, or nothing to spare: none of it (and its pipes stop).
	{
		std::vector<uint32_t> &part = fwork_cursor_;  // reused: the cursor's job is done
		part.clear();
		for (size_t i = 0; i < N; ++i) {
			const FNode &a = fnodes_[i];
			if (!a.sink && a.V0 == 0 && a.V > 0 && a.V < 256) {
				part.push_back(uint32_t(i));
			}
		}
		std::sort(part.begin(), part.end(), [&](uint32_t x, uint32_t y) {
			return fnodes_[x].V != fnodes_[y].V ? fnodes_[x].V > fnodes_[y].V : x < y;
		});
		for (const uint32_t i : part) {
			FNode &a = fnodes_[i];
			if (!(a.V > 0 && a.V < 256)) {
				continue;
			}
			int32_t short_by = 256 - a.V;
			int64_t spare = 0;
			for (uint32_t q = fin_start_[i]; q < fin_start_[i + 1]; ++q) {
				const FNode &g = fnodes_[fin_[q] / 4];
				spare += std::max(0, g.V - 256);
			}
			if (a.V < 64 || spare < short_by) {
				stop_dry(int32_t(i));
				continue;
			}
			for (uint32_t q = fin_start_[i]; q < fin_start_[i + 1] && short_by > 0; ++q) {
				FNode &g = fnodes_[fin_[q] / 4];
				const int32_t t = std::min(short_by, std::max(0, g.V - 256));
				g.T[fin_[q] % 4] += t;
				g.V -= t;
				a.V += t;
				short_by -= t;
			}
		}
	}
	size_t guard = 0;
	while (!fwork_.empty() && guard++ < N * 64 + 1024) {
		const int32_t i = fwork_.back();
		fwork_.pop_back();
		fqueued_[size_t(i)] = 0;
		const FNode &a = fnodes_[size_t(i)];
		if (!bad(a)) {
			continue;
		}
		st_.flow_fixes_last++;
		if (a.V0 == 0 && a.V > 0 && a.V < 256) {
			stop_dry(i);  // under a voxel on dry ground: none of it this tick
		} else if (a.V < 256) {
			int32_t need = 256 - a.V;
			for (int k = 0; k < 4 && need > 0; ++k) {
				need -= take_back(i, k, need);
			}
		} else {
			int64_t excess = int64_t(a.V) - cap(a);
			for (uint32_t q = fin_start_[size_t(i)]; q < fin_start_[size_t(i) + 1] && excess > 0; ++q) {
				excess -= take_back(int32_t(fin_[q] / 4), int(fin_[q] % 4), int32_t(std::min<int64_t>(excess, INT32_MAX)));
			}
		}
	}

	st_.flow_fix_ms_total += ms_since(tp);
	tp = Clock::now();
	// Write back: depths and fractions, the pipes' outflows (still moving: stays active).
	int64_t absorbed = 0;
	for (size_t i = 0; i < N; ++i) {
		FNode &a = fnodes_[i];
		if (a.sink) {
			absorbed += (int64_t(a.V) - a.V0) / 256;
			continue;
		}
		bool moving = false;
		for (int k = 0; k < 4; ++k) {
			moving |= a.out[k] > 0.f;
		}
		if (a.V <= 0 && a.V0 == 0) {
			continue;  // a dry neighbour looked at
		}
		const int32_t depth = std::min<int32_t>(a.V >> 8, 65535);
		const uint8_t frac = uint8_t(a.V & 255);
		WaterSpan *s = span_at_bottom(a.c, a.floor);
		bool changed = false;
		if (!s) {
			WaterSpan v;
			v.bottom = a.floor;
			v.depth = uint16_t(depth);
			v.kind = WATER_FINITE;
			s = add_span(a.c, v);  // room was checked when the node was made
			if (!s) {
				st_.overflow_refused++;
				continue;
			}
			changed = true;
		} else if (s->depth != depth) {
			s->depth = uint16_t(depth);
			s->aux = 0;
			changed = true;
		}
		if (FlowRec *r = flow_rec(a.c, s, moving || frac != 0)) {
			r->frac = frac;
			bool seen = false;  // the motion words see the outflow in steps of 1/8 voxel a tick
			for (int k = 0; k < 4; ++k) {
				const float q = moving ? a.out[k] * float(fsub_) : 0.f;
				seen |= int(r->q[k] * 8.f) != int(q * 8.f) || ((r->q[k] > 0.f) != (q > 0.f));
				r->q[k] = q;
			}
			if (seen && !changed) {
				bump(a.c);
			}
			if (!changed && (seen || a.V != a.V0)) {  // (its flow stopping too: drawn running on else)
				shown_touch(a.c);
				for (int k = 0; seen && k < 4; ++k) {  // what runs out of it runs into them: their look too
					if (const Col b = nbr(a.c, k); b.t->wet > 0) {
						shown_touch(b);
					}
				}
			}
		}
		st_.flow_moving_last += moving ? 1 : 0;
		if (changed) {
			mark_changed(a.c);
		} else if (moving || a.wait) {
			wake(a.c);
			a.c.t->changed[a.c.i] = tick_;  // not dried or levelled while it moves
		}
	}
	// What went through a slot is drawn falling in where it comes out.
	for (const uint32_t e : fone_) {
		const FNode &a = fnodes_[e / 4];
		if (((a.slots >> (e % 4)) & 1u) && a.T[e % 4] > 0) {
			note_came(a.c, fnodes_[size_t(a.nb[e % 4])].c, a.sill[e % 4] + 1);
		}
	}
	st_.units_absorbed += absorbed;
	st_.units_finite -= absorbed;
	st_.flow_nodes_last = uint32_t(N);
	st_.flow_substeps_last = uint32_t(fsub_);
	st_.flow_write_ms_total += ms_since(tp);
}

bool WaterSim::flow_state(int32_t cx, int32_t cz, int k, float q[4], uint8_t &frac) const {
	const Tile *t = tile_c(floor_div(cx, n_), floor_div(cz, n_));
	if (!t || t->flow.empty() || k < 0 || k >= WATER_SPANS) {
		return false;
	}
	const int i = (cz - floor_div(cz, n_) * n_) * n_ + (cx - floor_div(cx, n_) * n_);
	const FlowRec &r = t->flow[size_t(i) * WATER_SPANS + size_t(k)];
	for (int d = 0; d < 4; ++d) {
		q[d] = r.q[d];
	}
	frac = r.frac;
	return true;
}

int64_t WaterSim::take_finite(int32_t cx, int32_t cz, int32_t bottom, int64_t units) {
	if (units <= 0) {
		return 0;
	}
	const Col seed = col(cx, cz);
	const WaterSpan *s0 = span_at_bottom(seed, bottom);
	if (!s0) {
		return 0;
	}
	if (s0->kind != WATER_FINITE) {
		return units;  // a spring or a stream: never used up
	}
	// The connected body, as level_body finds it (at most level_max_columns).
	visit_stamp_++;
	fill_.clear();
	std::vector<int32_t> bottoms;
	seed.t->visit[seed.i] = visit_stamp_;
	fill_.push_back(seed);
	bottoms.push_back(bottom);
	for (size_t q = 0; q < fill_.size() && fill_.size() < size_t(cfg_.level_max_columns); ++q) {
		const Col c = fill_[q];
		const WaterSpan *w = span_at_bottom(c, bottoms[q]);
		for (int d = 0; d < 4; ++d) {
			Col n = nbr(c, d);
			if (n.t->visit[n.i] == visit_stamp_) {
				continue;
			}
			const WaterSpan *ns = n.spans();
			for (int j = 0; ns && j < WATER_SPANS; ++j) {
				const WaterSpan &r = ns[j];
				if (r.depth == 0 || r.kind != WATER_FINITE || r.bottom >= w->top() || w->bottom >= r.top()) {
					continue;
				}
				n.t->visit[n.i] = visit_stamp_;
				fill_.push_back(n);
				bottoms.push_back(r.bottom);
				break;
			}
		}
	}
	// From the top down: the cut level H where removing everything above H + 1 is not yet enough and
	// above H is; then one more unit from columns standing at H + 1 until the count is exact.
	const size_t n = fill_.size();
	std::vector<int32_t> tops(n);
	int64_t total = 0;
	int32_t lo = INT32_MAX, hi = INT32_MIN;
	for (size_t q = 0; q < n; ++q) {
		tops[q] = span_at_bottom(fill_[q], bottoms[q])->top();
		total += tops[q] - bottoms[q];
		lo = std::min(lo, bottoms[q]);
		hi = std::max(hi, tops[q]);
	}
	const int64_t need = std::min(units, total);
	auto removed = [&](int32_t H) {
		int64_t v = 0;
		for (size_t q = 0; q < n; ++q) {
			v += std::max<int64_t>(0, int64_t(tops[q]) - std::max(H, bottoms[q]));
		}
		return v;
	};
	// The largest H in [lo, hi] with removed(H) >= need (removed(lo) = total >= need).
	while (lo < hi) {
		const int32_t mid = lo + (hi - lo + 1) / 2;
		if (removed(mid) >= need) {
			lo = mid;
		} else {
			hi = mid - 1;
		}
	}
	const int32_t H = lo;
	int64_t extra = need - removed(H + 1);
	for (size_t q = 0; q < n; ++q) {
		const Col &c = fill_[q];
		WaterSpan *w = span_at_bottom(c, bottoms[q]);
		int32_t nt = std::min(tops[q], std::max(H + 1, bottoms[q]));
		if (extra > 0 && nt == H + 1 && nt > bottoms[q]) {
			nt--;
			extra--;
		}
		if (nt == tops[q]) {
			continue;
		}
		if (nt <= bottoms[q]) {
			remove_span(c, w);
		} else {
			w->depth = uint16_t(nt - bottoms[q]);
			w->aux = 0;
		}
		mark_changed(c);
	}
	st_.units_scooped += need;
	st_.units_finite -= need;
	return need;
}

int64_t WaterSim::splash(int32_t x, int32_t z, int32_t y, int32_t r, int64_t units, float speed) {
	if (units <= 0) {
		return 0;
	}
	const int32_t cx0 = floor_div(x, C_), cz0 = floor_div(z, C_);
	const int ri = std::max(1, (r + C_ - 1) / C_);  // under the body (columns)
	const int ro = 2 * ri + 1;                      // the ring the water goes to
	struct Pick {
		Col c;
		int k;  // span slot
		int dx, dz;
	};
	std::vector<Pick> in, ring;
	for (int dz = -ro; dz <= ro; ++dz) {
		for (int dx = -ro; dx <= ro; ++dx) {
			const int d2 = dx * dx + dz * dz;
			if (d2 > ro * ro) {
				continue;
			}
			const int32_t cx = cx0 + dx, cz = cz0 + dz;
			if (!tile(floor_div(cx, n_), floor_div(cz, n_), false)) {
				continue;  // no water there
			}
			const Col c = col(cx, cz);
			WaterSpan *s = c.spans();
			for (int k = 0; s && k < WATER_SPANS; ++k) {
				if (s[k].depth == 0 || s[k].kind != WATER_FINITE || std::abs(s[k].top() - y) > 8) {
					continue;
				}
				if (d2 <= ri * ri) {
					in.push_back(Pick{ c, k, dx, dz });
				} else if (run_ceil(c, s[k].top(), s[k].top() + 16) >= s[k].top() + 16) {
					ring.push_back(Pick{ c, k, dx, dz });  // open over it: it can rise
				}
				break;
			}
		}
	}
	if (in.empty() || ring.empty()) {
		return 0;
	}
	// Taken evenly from under the body, each column keeping its voxel; given evenly to the ring.
	const int64_t share = std::max<int64_t>(1, units / int64_t(in.size()));
	int64_t taken = 0;
	for (const Pick &p : in) {
		WaterSpan &s = p.c.spans()[p.k];
		const int64_t t = std::min<int64_t>(share, int64_t(s.depth) - 1);
		if (t > 0) {
			s.depth = uint16_t(s.depth - t);
			s.aux = 0;
			taken += t;
		}
	}
	if (taken == 0) {
		return 0;
	}
	const int64_t each = taken / int64_t(ring.size()), extra = taken % int64_t(ring.size());
	const float k = cfg_.flow_tick_s / (float(C_) * float(VOXEL_SIZE_M));  // m/s to voxels of flux a tick, per voxel of depth
	auto push_out = [&](const Pick &p, float v) {
		WaterSpan &s = p.c.spans()[p.k];
		const float len = std::sqrt(float(p.dx * p.dx + p.dz * p.dz));
		if (len < 0.5f) {
			return;
		}
		if (FlowRec *f = flow_rec(p.c, &s, true)) {
			// The top layer moves (20 cm): driven by the whole depth, a deep pool's column emptied under the body.
			const float q = v * std::clamp(float(s.depth), 3.f, 4.f) * k / len;
			f->q[p.dx > 0 ? 0 : 1] += q * float(std::abs(p.dx));
			f->q[p.dz > 0 ? 2 : 3] += q * float(std::abs(p.dz));
		}
	};
	for (size_t i = 0; i < ring.size(); ++i) {
		WaterSpan &s = ring[i].c.spans()[ring[i].k];
		s.depth = uint16_t(std::min<int64_t>(65535, int64_t(s.depth) + each + (int64_t(i) < extra ? 1 : 0)));
		s.aux = 0;
		push_out(ring[i], speed * 0.5f);
		mark_changed(ring[i].c);
	}
	for (const Pick &p : in) {
		push_out(p, speed * 0.25f);
		mark_changed(p.c);
	}
	st_.splashes++;
	st_.units_splashed += uint64_t(taken);
	return taken;
}

bool WaterSim::raycast(const double o[3], const double d[3], double max_t, int32_t &cx, int32_t &cz, int32_t &bottom, int &kind, double &t) const {
	// A 2D walk over columns (as shaders/voxel_water.glsl), testing each column's spans as boxes.
	const double C = C_;
	int32_t x = int32_t(std::floor(o[0] / C)), z = int32_t(std::floor(o[2] / C));
	const int sx = d[0] >= 0 ? 1 : -1, sz = d[2] >= 0 ? 1 : -1;
	const double inv_x = std::abs(d[0]) > 1e-12 ? 1.0 / d[0] : 1e30, inv_z = std::abs(d[2]) > 1e-12 ? 1.0 / d[2] : 1e30;
	double tx = std::abs(d[0]) > 1e-12 ? ((x + (sx > 0 ? 1 : 0)) * C - o[0]) * inv_x : 1e30;
	double tz = std::abs(d[2]) > 1e-12 ? ((z + (sz > 0 ? 1 : 0)) * C - o[2]) * inv_z : 1e30;
	const double dx = std::abs(C * inv_x), dz = std::abs(C * inv_z);
	double t0 = 0.0;
	for (int i = 0; i < 100000 && t0 <= max_t; ++i) {
		WaterSpan sp[WATER_SPANS];
		const int ns = column_spans_c(x, z, sp);
		double best = 1e30;
		for (int k = 0; k < ns; ++k) {
			// The ray inside this column for t in [t0, t1]: where is it within the span's height?
			const double t1 = std::min(tx, tz);
			const double y0 = o[1] + d[1] * t0, y1 = o[1] + d[1] * t1;
			const double lo = sp[k].bottom, hi = sp[k].top();
			if (std::max(y0, y1) < lo || std::min(y0, y1) > hi) {
				continue;
			}
			double te = t0;  // the entry: t0 if it starts inside, else where it crosses the top or bottom
			if (y0 > hi) {
				te = t0 + (hi - y0) / d[1];
			} else if (y0 < lo) {
				te = t0 + (lo - y0) / d[1];
			}
			if (te < best) {
				best = te;
				bottom = sp[k].bottom;
				kind = sp[k].kind;
			}
		}
		if (best < 1e29 && best <= max_t) {
			cx = x;
			cz = z;
			t = best;
			return true;
		}
		if (tx < tz) {
			t0 = tx;
			tx += dx;
			x += sx;
		} else {
			t0 = tz;
			tz += dz;
			z += sz;
		}
	}
	return false;
}

// ---------------------------------------------------------------------------------------------
// Queries

int WaterSim::column_spans_c(int32_t cx, int32_t cz, WaterSpan out[WATER_SPANS]) const {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	const Tile *t = tile_c(tx, tz);
	if (!t || t->spans.empty()) {
		return 0;
	}
	const WaterSpan *s = &t->spans[size_t((cz - tz * n_) * n_ + (cx - tx * n_)) * WATER_SPANS];
	int n = 0;
	for (int k = 0; k < WATER_SPANS; ++k) {
		if (s[k].depth > 0) {
			out[n++] = s[k];
		}
	}
	return n;
}

int WaterSim::column_spans(int32_t x, int32_t z, WaterSpan out[WATER_SPANS]) const {
	return column_spans_c(floor_div(x, C_), floor_div(z, C_), out);
}

WaterStats WaterSim::stats() const {
	WaterStats s = st_;
	s.active = uint32_t(next_.size());
	s.tiles = uint32_t(tiles_.size());
	s.ground_sectors = 0;
	for (const auto &kv : tiles_) {
		s.ground_sectors += kv.second->ground.size();
	}
	return s;
}

void WaterSim::for_each_column(const std::function<void(int32_t, int32_t, const WaterSpan *, int)> &fn) const {
	for_each_column_frac([&fn](int32_t cx, int32_t cz, const WaterSpan *s, const uint8_t *, int n) { fn(cx, cz, s, n); });
}

void WaterSim::for_each_column_frac(const std::function<void(int32_t, int32_t, const WaterSpan *, const uint8_t *, int)> &fn) const {
	for (const auto &kv : tiles_) {
		const Tile &t = *kv.second;
		if (t.spans.empty() || t.wet == 0) {
			continue;
		}
		for (int i = 0; i < n_ * n_; ++i) {
			const WaterSpan *s = &t.spans[size_t(i) * WATER_SPANS];
			int n = 0;
			for (int k = 0; k < WATER_SPANS; ++k) {
				n += s[k].depth > 0 ? 1 : 0;
			}
			if (n > 0) {
				uint8_t frac[WATER_SPANS] = {};
				for (int k = 0; k < n && !t.flow.empty(); ++k) {
					frac[k] = s[k].kind == WATER_FINITE ? t.flow[size_t(i) * WATER_SPANS + size_t(k)].frac : uint8_t(0);
				}
				fn(t.tx * n_ + i % n_, t.tz * n_ + i / n_, s, frac, n);
			}
		}
	}
}

int64_t WaterSim::count_finite() const {
	// Whole units, plus the pipes' fractions (1/256 unit a span) and the pool of fractions of spans
	// that went away: together always whole units.
	int64_t u = 0, frac = st_.frac_pool;
	for (const auto &kv : tiles_) {
		const Tile &t = *kv.second;
		if (t.spans.empty() || t.wet == 0) {
			continue;
		}
		for (size_t k = 0; k < t.spans.size(); ++k) {
			if (t.spans[k].depth > 0 && t.spans[k].kind == WATER_FINITE) {
				u += t.spans[k].depth;
				frac += t.flow.empty() ? 0 : t.flow[k].frac;
			}
		}
	}
	return u + frac / 256;
}

void WaterSim::count_columns(uint64_t &wet, uint64_t &fed) const {
	wet = fed = 0;
	for_each_column([&](int32_t, int32_t, const WaterSpan *s, int n) {
		wet++;
		for (int k = 0; k < n; ++k) {
			if (s[k].kind == WATER_SOURCE || s[k].kind == WATER_FLOWING) {
				fed++;
				break;
			}
		}
	});
}

uint64_t WaterSim::state_hash() const {
	std::vector<uint64_t> keys;
	keys.reserve(tiles_.size());
	for (const auto &kv : tiles_) {
		keys.push_back(kv.first);
	}
	std::sort(keys.begin(), keys.end());
	uint64_t h = 1469598103934665603ull;
	auto mix = [&h](uint64_t v) {
		h ^= v;
		h *= 1099511628211ull;
	};
	for (uint64_t k : keys) {
		const Tile &t = *tiles_.at(k);
		if (t.wet == 0) {
			continue;
		}
		mix(k);
		for (size_t i = 0; i < t.spans.size(); ++i) {
			const WaterSpan &s = t.spans[i];
			if (s.depth > 0) {
				mix(i);
				mix(uint64_t(uint32_t(s.bottom)) | (uint64_t(s.depth) << 32) | (uint64_t(s.kind) << 48) | (uint64_t(s.aux) << 56));
			}
		}
	}
	return h;
}

void WaterSim::for_each_wet_tile(const std::function<void(int32_t tx, int32_t tz, uint32_t version, bool wet)> &fn) const {
	for (const uint64_t k : wet_tiles_) {
		if (const Tile *t = tile_c(int32_t(uint32_t(k >> 32)), int32_t(uint32_t(k)))) {
			fn(t->tx, t->tz, t->version, true);
		}
	}
	for (const uint64_t k : bank_tiles_) {
		const Tile *t = tile_c(int32_t(uint32_t(k >> 32)), int32_t(uint32_t(k)));
		if (t && t->wet == 0) {
			fn(t->tx, t->tz, t->version, false);
		}
	}
	for (const uint64_t k : ghost_tiles_) {
		const Tile *t = tile_c(int32_t(uint32_t(k >> 32)), int32_t(uint32_t(k)));
		if (t && t->wet == 0 && t->banks == 0) {
			fn(t->tx, t->tz, t->version, false);
		}
	}
}

void WaterSim::tile_info(int32_t tx, int32_t tz, uint32_t &version, uint32_t &wet) const {
	const Tile *t = tile_c(tx, tz);
	version = t ? t->version : 0u;
	wet = t ? t->wet : 0u;
}

bool WaterSim::pack_tile(int32_t tx, int32_t tz, uint32_t *out, int32_t &bank_base, bool &bank_sea) const {
	const Tile *t = tile_c(tx, tz);
	bank_base = 0;
	bank_sea = false;
	if (!t || ((t->wet == 0 || t->spans.empty()) && t->banks == 0 && t->ghosts == 0)) {
		return false;
	}
	pack_epoch_++;
	const size_t cols = size_t(n_) * size_t(n_);
	const size_t n = cols * WATER_SPANS;
	std::fill(out, out + n + cols * 6, 0u);
	// The voxel top over a drawn surface, and the surface under it as the ease words hold it.
	const auto over = [](const Shown &w) { return int32_t(std::ceil(std::max(w.prev, w.now) - 1e-3f)); };
	const auto ease = [](const Shown &w, int32_t top) {
		const auto q = [top](float y) { return uint32_t(std::clamp(int(std::lround((float(top) - y) * 16.f)), 0, 255)); };
		return q(w.prev) | (q(w.now) << 8);
	};
	struct Top { int32_t top = 0; uint32_t ease = 0; bool none = false; };
	std::vector<Top> bank_top;
	const bool banks = t->banks > 0 && !t->bank.empty();
	if (banks) {
		bank_base = INT32_MAX;
		bank_top.resize(cols);
		for (size_t i = 0; i < cols; ++i) {
			const Bank &b = t->bank[i];
			if (!b.open) {
				continue;
			}
			bank_top[i].top = b.top;
			if (b.kind == WATER_SOURCE && b.top == sea_level_) {
				bank_sea = true;
			} else {
				// As high as the water it comes from is drawn.
				const int32_t cx = tx * n_ + int32_t(i) % n_ + b.dx, cz = tz * n_ + int32_t(i) / n_ + b.dz;
				const int32_t ox = floor_div(cx, n_), oz = floor_div(cz, n_);
				const Tile *o = ox == tx && oz == tz ? t : tile_c(ox, oz);
				const size_t oi = size_t((cz - oz * n_) * n_ + (cx - ox * n_));
				for (int k = 0; o && !o->shown.empty() && k < SHOWN; ++k) {
					const Shown &w = o->shown[oi * SHOWN + size_t(k)];
					if (w.kind && !w.gone && w.bottom == b.rest && over(w) > b.bottom && over(w) - b.top < 16) {
						bank_top[i] = { over(w), ease(w, over(w)), w.skin };  // beside a film: nothing
					}
				}
			}
			if (!bank_top[i].none) {
				bank_base = std::min(bank_base, bank_top[i].top);
			}
		}
	}
	if (bank_base == INT32_MAX) {
		bank_base = 0;
	}
	for (size_t i = 0; i < cols; ++i) {
		const WaterSpan *s = t->spans.empty() ? nullptr : &t->spans[i * WATER_SPANS];
		const bool own = s && (s[0].depth > 0 || s[1].depth > 0);
		uint32_t eased = 0, skins = 0;
		// A film on the floor's voxels one by one; false: as a flat body, then.
		const auto film = [&](const Shown &w, size_t k) {
			if (!w.skin || skins || t->low.empty()) {
				return false;
			}
			for (size_t j = 0; j < WATER_SPANS; ++j) {
				const Low &l = t->low[i * WATER_SPANS + j];
				if (l.bottom == w.bottom && l.cells != ~0ull) {
					skins = 1u << (16 + k);
					out[n + cols * 4 + i] = uint32_t(l.cells);
					out[n + cols * 5 + i] = uint32_t(l.cells >> 32);
					return true;
				}
			}
			return false;
		};
		for (size_t k = 0; own && k < WATER_SPANS; ++k) {
			WaterSpan v = s[k];
			if (v.depth == 0) {
				continue;
			}
			if (const Shown *w = v.aux == WATER_AUX_SEA && v.kind == WATER_SOURCE ? nullptr : shown_of(*t, int(i), v.bottom)) {
				const int32_t top = std::max(over(*w), v.bottom + 1);
				v.depth = uint16_t(std::min(top - v.bottom, 65535));
				eased |= ease(*w, top) << (16 * k);
				if (film(*w, k)) {
					out[i * WATER_SPANS + k] = water_pack_span(v);
					continue;
				}
			}
			if (!t->low.empty()) {
				const Low &l = t->low[i * WATER_SPANS + k];
				if (l.bottom == v.bottom && v.depth + l.drop <= 1023) {  // down to its rough floor
					v.bottom -= l.drop;
					v.depth = uint16_t(v.depth + l.drop);
				}
			}
			out[i * WATER_SPANS + k] = water_pack_span(v);
		}
		// Water on its way out, where a span's place is free.
		for (size_t k = 0; t->ghosts > 0 && !t->shown.empty() && k < SHOWN; ++k) {
			const Shown &w = t->shown[i * SHOWN + k];
			if (!w.kind || !w.gone) {
				continue;
			}
			for (size_t j = 0; j < WATER_SPANS; ++j) {
				if (out[i * WATER_SPANS + j] == 0) {
					WaterSpan v;
					const int32_t top = std::max(over(w), w.bottom + 1);
					v.bottom = w.bottom;
					v.depth = uint16_t(std::min(top - w.bottom, 65535));
					v.kind = w.kind;
					if (!film(w, j) && !t->low.empty() && t->low[i * WATER_SPANS + j].bottom == v.bottom && v.depth < 900) {
						v.bottom -= t->low[i * WATER_SPANS + j].drop;
						v.depth = uint16_t(v.depth + t->low[i * WATER_SPANS + j].drop);
					}
					out[i * WATER_SPANS + j] = water_pack_span(v);
					eased |= ease(w, top) << (16 * j);
					break;
				}
			}
		}
		out[n + cols * 2 + i] = eased;
		out[n + cols * 3 + i] = skins;
		if (own || skins) {
			out[n + i] = t->drift.empty() ? motion(*t, int(i)) : t->drift[i].word;
		}
		if (banks && t->bank[i].open && !bank_top[i].none) {
			const Bank &b = t->bank[i];
			const Top &bt = bank_top[i];
			out[n + cols + i] = water_pack_bank(bank_cells(b.open), bt.top - bank_base, bt.top - b.bottom);
			out[n + cols * 3 + i] |= bt.ease;
			if (!own) {  // it foams and drifts as the water it comes from; nothing falls into it
				out[n + i] = shown_motion(tx * n_ + int(i) % n_ + b.dx, tz * n_ + int(i) / n_ + b.dz) & 0xFFFF0000u;
			}
		}
	}
	return true;
}

// ---------------------------------------------------------------------------------------------
// The drawn surface (Docs/WaterPlan.md section 25)
//
// The simulation moves whole voxels ten times a second, and drawn as it is every tick was a jump: a pond
// filling twitched up and down a voxel a column at a time, and a film on its way blinked from column to
// column. What is drawn follows it instead, as brickcity's water does: the surface's real height (the
// parts of a voxel too), evened with the columns beside it, half the way there each tick, and the shader moves it
// between the two ticks. New water is there at once at its height; water that went away sinks.

const WaterSim::Shown *WaterSim::shown_of(const Tile &t, int i, int32_t bottom) const {
	for (int k = 0; !t.shown.empty() && k < SHOWN; ++k) {
		const Shown &w = t.shown[size_t(i) * SHOWN + size_t(k)];
		if (w.kind && !w.gone && w.bottom == bottom) {
			return &w;
		}
	}
	return nullptr;
}

float WaterSim::shown_top(int32_t cx, int32_t cz, const WaterSpan &s) const {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	const Tile *t = tile_c(tx, tz);
	const Shown *w = t ? shown_of(*t, int((cz - tz * n_) * n_ + (cx - tx * n_)), s.bottom) : nullptr;
	return w ? w->now : float(s.top());
}

float WaterSim::drawn_top(int32_t cx, int32_t cz, float vel[2]) const {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	const Tile *t = tile_c(tx, tz);
	float y = -1e6f;
	for (int k = 0; t && !t->shown.empty() && k < SHOWN; ++k) {
		const Shown &w = t->shown[size_t((cz - tz * n_) * n_ + (cx - tx * n_)) * SHOWN + size_t(k)];
		y = w.kind ? std::max(y, w.now) : y;
	}
	const uint32_t m = shown_motion(cx, cz);
	vel[0] = float(int32_t(m << 6) >> 26) * 0.25f;
	vel[1] = float(int32_t(m) >> 26) * 0.25f;
	return y;
}

uint32_t WaterSim::shown_motion(int32_t cx, int32_t cz) const {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	const Tile *t = tile_c(tx, tz);
	return t && !t->drift.empty() ? t->drift[size_t((cz - tz * n_) * n_ + (cx - tx * n_))].word : motion_word(cx, cz);
}

bool WaterSim::update_drift(const Col &c) {
	Drift &d = c.t->drift[size_t(c.i)];
	const WaterSpan *s = c.spans();
	if (s && s[0].depth > 0 && s[0].kind == WATER_SOURCE && s[0].aux == WATER_AUX_SEA) {
		d.word = motion(*c.t, c.i);  // the sea's edges
		return false;
	}
	const bool wet = s && (s[0].depth > 0 || s[1].depth > 0);
	const uint32_t raw = wet ? motion(*c.t, c.i) : (d.word & 0xFFF00000u);
	const float vx = float(int32_t(raw << 6) >> 26) * 0.25f, vz = float(int32_t(raw) >> 26) * 0.25f, foam = float((raw >> 16) & 15u);
	constexpr float K = 0.15f;
	d.vx += K * (vx - d.vx);
	d.vz += K * (vz - d.vz);
	d.foam += 0.3f * (foam - d.foam);
	float hx = float(int32_t(d.word << 6) >> 26) * 0.25f, hz = float(int32_t(d.word) >> 26) * 0.25f;
	const float off = std::hypot(d.vx - hx, d.vz - hz), speed = std::hypot(d.vx, d.vz);
	if (off > 0.25f + 0.35f * std::hypot(hx, hz) || (speed < 0.2f && off > 0.f)) {
		hx = speed < 0.2f ? 0.f : d.vx;
		hz = speed < 0.2f ? 0.f : d.vz;
	}
	const auto q6 = [](float m) { return uint32_t(std::clamp(int(std::lround(m * 4.f)), -32, 31)) & 63u; };
	// A step down of a few voxels is no fall: water goes over it lying on it.
	uint32_t fall = ((raw >> 4) & 255u) < 8u ? 0u : raw & 0xFFFFu;
	if (fall & 15u) {
		d.hold = 4;
		d.land = s[(raw >> 14) & 1u].bottom;
	} else if (d.hold > 0) {
		// Only onto the water it fell on: on other water of the column (the pond over a shaft's mouth) it stood in the sky.
		const WaterSpan *l = wet ? &s[(d.word >> 14) & 1u] : nullptr;
		const bool same = l && l->depth > 0 && l->bottom == d.land;
		d.hold = same ? uint8_t(d.hold - 1) : uint8_t(0);
		fall = same ? d.word & 0xFFFFu : 0u;
	}
	d.word = fall | (uint32_t(std::clamp(int(d.foam + 0.5f), 0, 15)) << 16) | (q6(hx) << 20) | (q6(hz) << 26);
	return d.hold > 0 || std::fabs(vx - d.vx) > 0.05f || std::fabs(vz - d.vz) > 0.05f || std::fabs(foam - d.foam) > 0.4f;
}

void WaterSim::shown_touch(const Col &c) {
	Tile &t = *c.t;
	if (t.shown.empty()) {
		t.shown.assign(size_t(n_) * size_t(n_) * SHOWN, Shown());
		t.drift.assign(size_t(n_) * size_t(n_), Drift());
		for (int i = 0; i < n_ * n_; ++i) {  // as it was drawn until now
			Drift &d = t.drift[size_t(i)];
			d.word = t.spans.empty() ? 0u : motion(t, i);
		}
		t.shown_waits.assign(size_t(n_) * size_t(n_), 0);
	}
	if (!t.shown_waits[size_t(c.i)]) {
		t.shown_waits[size_t(c.i)] = 1;
		shown_next_.push_back(c);
	}
}

void WaterSim::shown_fell(const Col &c, int32_t from, int32_t to) {
	for (int k = 0; !c.t->shown.empty() && k < SHOWN; ++k) {
		Shown &w = c.t->shown[size_t(c.i) * SHOWN + size_t(k)];
		if (w.kind && !w.gone && w.bottom == from) {
			w.bottom = to;
			w.now += float(to - from);
		}
	}
}

// Where the surface of span k of a column wants to be drawn.
float WaterSim::shown_target(const Col &c, int k, int &around) const {
	const Tile &t = *c.t;
	const WaterSpan &s = t.spans[size_t(c.i) * WATER_SPANS + size_t(k)];
	const auto height = [](const Tile &o, size_t at) {
		const WaterSpan &v = o.spans[at];
		return float(v.top()) + (v.kind == WATER_FINITE && !o.flow.empty() ? float(o.flow[at].frac) / 256.f : 0.f);
	};
	const float h = height(t, size_t(c.i) * WATER_SPANS + size_t(k));
	around = s.depth;
	if (s.kind != WATER_FINITE) {
		around = 1000;
		return h;
	}
	float sum = 2.f * h, n = 2.f, beside = -1e9f;
	int wet = 0;
	const int lx = c.i % n_, lz = c.i / n_;
	for (int d = 0; d < 4; ++d) {
		int nx = lx + DX[d], nz = lz + DZ[d];
		const Tile *o = &t;
		if (nx < 0 || nx >= n_ || nz < 0 || nz >= n_) {
			o = t.nb[d] ? t.nb[d] : tile_c(t.tx + DX[d], t.tz + DZ[d]);
			nx -= DX[d] * n_;
			nz -= DZ[d] * n_;
		}
		if (!o || o->spans.empty()) {
			continue;
		}
		for (int j = 0; j < WATER_SPANS; ++j) {
			const size_t at = size_t(nz * n_ + nx) * WATER_SPANS + size_t(j);
			if (o->spans[at].depth == 0) {
				continue;
			}
			const WaterSpan &v = o->spans[at];
			if (v.top() > s.bottom && v.bottom < s.top()) {
				around = std::max(around, v.kind == WATER_FINITE ? int(v.depth) : 1000);
			}
			const float g = height(*o, at);
			if (v.bottom < s.top()) {
				beside = std::max(beside, g);
				wet++;
			}
			if (std::fabs(g - h) <= 2.f) {  // the same surface, near enough
				sum += g;
				n += 1.f;
			}
		}
	}
	// Running water piles up in one column for a tick, out of the sheet around it: not drawn standing there.
	const float flat = wet >= 2 ? std::min(sum / n, beside + 0.5f) : sum / n;
	return std::max(flat, float(s.bottom) + 1.f);
}

void WaterSim::update_shown() {
	// The columns beside one that moved are evened with it: they look again too.
	const size_t moved = shown_next_.size();
	for (size_t q = 0; q < moved; ++q) {
		const Col c = shown_next_[q];
		if (c.t->changed[size_t(c.i)] != tick_) {
			continue;
		}
		for (int d = 0; d < 4; ++d) {
			const Col b = nbr(c, d);
			if (b.t->wet > 0) {
				shown_touch(b);
			}
		}
	}
	shown_cur_.swap(shown_next_);
	shown_next_.clear();
	for (const Col &c : shown_cur_) {
		c.t->shown_waits[size_t(c.i)] = 0;
	}
	for (const Col &c : shown_cur_) {
		Tile &t = *c.t;
		Shown *w = &t.shown[size_t(c.i) * SHOWN];
		const WaterSpan *s = c.spans();
		int had = 0, has = 0;
		bool used[SHOWN] = {};
		bool live = false;
		for (int k = 0; k < SHOWN; ++k) {
			had += w[k].kind && w[k].gone;
		}
		for (int k = 0; s && k < WATER_SPANS; ++k) {
			if (s[k].depth == 0) {
				continue;
			}
			// What it was drawn as: on the same floor, or where it stands now (its floor filled in or dug).
			int at = -1;
			for (int j = 0; j < SHOWN && at < 0; ++j) {
				at = !used[j] && w[j].kind && w[j].bottom == s[k].bottom ? j : -1;
			}
			for (int j = 0; j < SHOWN && at < 0; ++j) {
				at = !used[j] && w[j].kind && w[j].bottom < s[k].top() && float(s[k].bottom) < w[j].now ? j : -1;
			}
			int around = 0;
			float goal = shown_target(c, k, around);
			const bool made = at < 0;
			for (int j = 0; j < SHOWN && at < 0; ++j) {
				at = !used[j] && !w[j].kind ? j : -1;
			}
			for (int j = 0; j < SHOWN && at < 0; ++j) {
				at = !used[j] ? j : -1;
			}
			used[at] = true;
			Shown &v = w[at];
			v.bottom = s[k].bottom;
			v.kind = s[k].kind;
			v.gone = 0;
			// Thin water with nothing deeper by it lies on the ground like a cloth; three deep it is a body with a level.
			v.skin = C_ == 4 && around <= (v.skin ? 3 : 2);
			if (!v.skin && C_ == 4 && around < 1000 && goal <= float(s[k].bottom) + 2.f) {
				v.skin = true;  // a pile for a tick, its surroundings thin
			}
			if (v.skin) {  // a voxel thick, a little more where there is more of it
				goal = float(s[k].bottom) + 1.f + 0.35f * std::clamp(float(s[k].depth) - 1.f, 0.f, 2.f);
			}
			const float from = made ? goal : v.now;
			const float gap = goal - from;
			// Slower to turn round than to go on: what swings is drawn standing.
			const float way = made ? 0.f : v.now - v.prev;
			v.now = std::fabs(gap) < 1.f / 32.f ? goal : from + (gap * way < 0.f ? 0.15f : 0.45f) * gap;
			v.prev = from;
			live |= v.prev != v.now;
		}
		for (int k = 0; k < SHOWN; ++k) {
			if (used[k] || !w[k].kind) {
				continue;
			}
			const float left = w[k].now - float(w[k].bottom);
			if (left <= 0.1f || left > 12.f) {
				w[k] = Shown();
				live = true;  // sent without it
				continue;
			}
			w[k].gone = uint8_t(std::min(255, w[k].gone + 1));
			w[k].prev = w[k].now;
			if (left < 3.f && w[k].gone <= 10) {  // films go by a column a tick: the next one is here before this is gone
				has++;
				live = true;
				continue;
			}
			w[k].now = float(w[k].bottom) + std::max(0.05f, std::min(left * 0.6f, left - 0.2f));
			has++;
			live = true;
		}
		if ((had > 0) != (has > 0)) {
			t.ghosts += has > 0 ? 1 : -1;
			if (t.ghosts > 0) {
				ghost_tiles_.insert(key(t.tx, t.tz));
			} else {
				ghost_tiles_.erase(key(t.tx, t.tz));
			}
		}
		live |= update_drift(c);
		bump(c);
		if (live) {
			shown_touch(c);  // until it stands: sent once more with both heights the same
		}
	}
}

bool WaterSim::pack_far(int32_t tx, int32_t tz, uint32_t *out) const {
	const Tile *t = tile_c(tx, tz);
	constexpr int CELLS = int(WATER_FAR_CELLS), CV = int(WATER_FAR_CELL_VOX);
	std::fill(out, out + WATER_FAR_SLOT_UINTS, 0u);
	if (!t || t->wet == 0 || t->spans.empty()) {
		return false;
	}
	bool any = false;
	for (int cz = 0; cz < CELLS; ++cz) {
		for (int cx = 0; cx < CELLS; ++cx) {
			// The columns over the cell (a column may be wider than a cell: then the one holding it).
			const int x0 = (cx * CV) / C_, x1 = std::max(x0 + 1, ((cx + 1) * CV) / C_);
			const int z0 = (cz * CV) / C_, z1 = std::max(z0 + 1, ((cz + 1) * CV) / C_);
			int32_t lo = INT32_MAX, hi = INT32_MIN;
			uint8_t kind = WATER_NONE;
			for (int lz = z0; lz < z1; ++lz) {
				for (int lx = x0; lx < x1; ++lx) {
					const WaterSpan *s = &t->spans[size_t(lz * n_ + lx) * WATER_SPANS];
					const WaterSpan *top = nullptr;
					for (int k = 0; k < WATER_SPANS; ++k) {
						if (s[k].depth > 0 && (!top || s[k].top() > top->top())) {
							top = &s[k];
						}
					}
					if (!top || (top->kind == WATER_SOURCE && top->aux == WATER_AUX_SEA)) {
						continue;  // dry, or the sea (its plane draws it)
					}
					lo = std::min(lo, top->bottom);
					if (top->top() > hi) {
						hi = top->top();
						kind = top->kind;
					}
				}
			}
			if (hi > lo) {
				WaterSpan c;
				c.bottom = lo;
				c.depth = uint16_t(std::min(hi - lo, 65535));
				c.kind = kind;
				out[cz * CELLS + cx] = water_pack_span(c);
				any = true;
			}
		}
	}
	return any;
}

uint32_t WaterSim::pack_distant(int32_t tx, int32_t tz) const {
	const Tile *t = tile_c(tx, tz);
	if (!t || t->wet == 0 || t->spans.empty()) {
		return 0u;
	}
	int32_t lo = INT32_MAX, hi = INT32_MIN;
	uint8_t kind = WATER_NONE;
	const size_t nn = size_t(n_) * size_t(n_);
	for (size_t i = 0; i < nn; ++i) {
		const WaterSpan *s = &t->spans[i * WATER_SPANS];
		const WaterSpan *top = nullptr;
		for (int k = 0; k < WATER_SPANS; ++k) {
			if (s[k].depth > 0 && (!top || s[k].top() > top->top())) {
				top = &s[k];
			}
		}
		if (!top || (top->kind == WATER_SOURCE && top->aux == WATER_AUX_SEA)) {
			continue;  // dry, or the sea (its plane draws it)
		}
		lo = std::min(lo, top->bottom);
		if (top->top() > hi) {
			hi = top->top();
			kind = top->kind;
		}
	}
	if (hi <= lo) {
		return 0u;
	}
	WaterSpan c;
	c.bottom = lo;
	c.depth = uint16_t(std::min(hi - lo, 65535));
	c.kind = kind;
	return water_pack_span(c);
}

uint32_t WaterSim::motion_word(int32_t cx, int32_t cz) const {
	const int32_t tx = floor_div(cx, n_), tz = floor_div(cz, n_);
	const Tile *t = tile_c(tx, tz);
	if (!t || t->spans.empty()) {
		return 0u;
	}
	return motion(*t, int((cz - tz * n_) * n_ + (cx - tx * n_)));
}

uint32_t WaterSim::motion(const Tile &t, int i) const {
	const WaterSpan *rs = &t.spans[size_t(i) * WATER_SPANS];
	const FlowRec *rf = t.flow.empty() ? nullptr : &t.flow[size_t(i) * WATER_SPANS];
	int top = -1;
	for (int k = 0; k < WATER_SPANS; ++k) {
		if (rs[k].depth > 0 && (top < 0 || rs[k].bottom > rs[top].bottom)) {
			top = k;
		}
	}
	if (top < 0) {
		return 0u;
	}
	const WaterSpan &ts = rs[top];
	const int lx = i % n_, lz = i / n_;
	if (ts.kind == WATER_SOURCE && ts.aux == WATER_AUX_SEA) {
		// The sea's own surface is drawn by the pass of the sea, from above. Where it ends (a trench it is
		// still coming into) it has a side: bits 0-3, the edges with no sea past them.
		uint32_t open = 0;
		for (int e = 0; e < 4; ++e) {
			int nx = lx + DX[e], nz = lz + DZ[e];
			const Tile *nt = &t;
			if (nx < 0 || nx >= n_ || nz < 0 || nz >= n_) {
				nt = tile_c(t.tx + DX[e], t.tz + DZ[e]);
				nx -= DX[e] * n_;
				nz -= DZ[e] * n_;
			}
			const size_t ni = size_t(nz * n_ + nx);
			bool sea = false;
			for (int k = 0; nt && !nt->spans.empty() && k < WATER_SPANS; ++k) {
				const WaterSpan &g = nt->spans[ni * WATER_SPANS + size_t(k)];
				sea |= g.depth > 0 && g.kind == WATER_SOURCE && g.aux == WATER_AUX_SEA;
			}
			if (!sea) {
				sea = nt && !nt->sea.empty() ? nt->sea[ni] != 0 : sea_column(t.tx * n_ + lx + DX[e], t.tz * n_ + lz + DZ[e]);
			}
			open |= sea ? 0u : 1u << e;
		}
		return open;
	}
	uint32_t mask = 0;
	int H = 0, land = 0, quarters = 0;
	float in[4] = { 0.f, 0.f, 0.f, 0.f };  // inflow over each edge to the top span (voxels a tick)
	for (int e = 0; e < 4; ++e) {
		int nx = lx + DX[e], nz = lz + DZ[e];
		const Tile *nt = &t;
		if (nx < 0 || nx >= n_ || nz < 0 || nz >= n_) {
			nt = tile_c(t.tx + DX[e], t.tz + DZ[e]);
			nx -= DX[e] * n_;
			nz -= DZ[e] * n_;
		}
		if (!nt || nt->spans.empty()) {
			continue;
		}
		const size_t ni = size_t(nz * n_ + nx);
		const WaterSpan *ns = &nt->spans[ni * WATER_SPANS];
		const FlowRec *nf = nt->flow.empty() ? nullptr : &nt->flow[ni * WATER_SPANS];
		for (int j = 0; j < WATER_SPANS; ++j) {
			const WaterSpan &g = ns[j];
			if (g.depth == 0) {
				continue;
			}
			const float pour = (g.kind == WATER_FINITE && nf) ? nf[j].q[e ^ 1] : 0.f;
			if (g.top() > ts.bottom) {
				in[e] += pour;
			}
			// Falling in: water resting above this column's over a step, pouring this way.
			int k = -1;
			for (int kk = 0; kk < WATER_SPANS; ++kk) {
				if (rs[kk].depth > 0 && rs[kk].top() < g.bottom && (k < 0 || rs[kk].top() > rs[k].top())) {
					k = kk;
				}
			}
			if (k < 0) {
				continue;
			}
			if (g.kind != WATER_FINITE || pour < 0.02f) {
				continue;
			}
			const int qt = pour < 0.25f ? 1 : (pour < 1.f ? 2 : (pour < 4.f ? 3 : 4));
			mask |= 1u << e;
			const int h = g.top() - rs[k].top();
			if (h > H) {
				H = h;
				land = k;
			}
			quarters = std::max(quarters, qt);
		}
	}
	if (!t.fell.empty() && t.fell[size_t(i)].falls != 0) {
		const Fell &f = t.fell[size_t(i)];
		int k = -1;
		for (int kk = 0; kk < WATER_SPANS; ++kk) {
			if (rs[kk].depth > 0 && rs[kk].top() < f.top && (k < 0 || rs[kk].top() > rs[k].top())) {
				k = kk;
			}
		}
		if (k >= 0) {
			mask |= f.falls;
			quarters = std::max(quarters, 1);
			if (f.top - rs[k].top() > H) {
				H = f.top - rs[k].top();
				land = k;
			}
		}
	}
	// The top span's surface velocity (m/s).
	float v[2] = { 0.f, 0.f };
	if (ts.kind == WATER_FINITE) {
		const FlowRec *r = rf ? &rf[top] : nullptr;
		const float o[4] = { r ? r->q[0] : 0.f, r ? r->q[1] : 0.f, r ? r->q[2] : 0.f, r ? r->q[3] : 0.f };
		// Flux across the column's two x edges toward +x, averaged; then z. Voxels of depth a tick.
		const float fx = 0.5f * ((o[0] - in[0]) + (in[1] - o[1]));
		const float fz = 0.5f * ((o[2] - in[2]) + (in[3] - o[3]));
		// Over at least 3 voxels of depth: a film's flux over a drop would read as tens of m/s.
		const float k = float(C_) / std::max(3.f, float(ts.depth)) * float(VOXEL_SIZE_M) / std::max(cfg_.flow_tick_s, 1e-3f);
		v[0] = fx * k;
		v[1] = fz * k;
		// A film the pipes do not move runs a column a tick; drawn a little slower, it is thin.
		if (!t.fell.empty() && t.fell[size_t(i)].mask != 0 && v[0] * v[0] + v[1] * v[1] < 1.f) {
			const uint8_t m = t.fell[size_t(i)].mask;
			const float x = float((m >> 1) & 1) - float(m & 1), z = float((m >> 3) & 1) - float((m >> 2) & 1);
			const float len = std::sqrt(x * x + z * z);
			if (len > 0.f) {
				v[0] = 1.25f * x / len;
				v[1] = 1.25f * z / len;
			}
		}
	}
	const float speed = std::sqrt(v[0] * v[0] + v[1] * v[1]);
	const float foam = float(H) * float(VOXEL_SIZE_M) * 6.f + std::max(0.f, speed - 1.5f) * 3.f;
	const uint32_t f = uint32_t(std::clamp(int(foam + 0.5f), 0, 15));
	auto q6 = [](float m) { return uint32_t(std::clamp(int(std::lround(m * 4.f)), -32, 31)) & 63u; };
	uint32_t w = mask | (uint32_t(std::min(H, 255)) << 4) | (f << 16) | (q6(v[0]) << 20) | (q6(v[1]) << 26);
	if (mask) {
		w |= (uint32_t(std::max(quarters, 1) - 1) << 12) | (uint32_t(land) << 14);
	}
	return w;
}

// ---------------------------------------------------------------------------------------------
// WaterBoxGround

bool WaterBoxGround::sector(const IVec3s &s, SectorOccupancy &out) const {
	const int32_t x0 = s[0] * OCC_N, y0 = s[1] * OCC_N, z0 = s[2] * OCC_N;
	for (int z = 0; z < OCC_N; ++z) {
		for (int y = 0; y < OCC_N; ++y) {
			const int32_t wy = y0 + y, wz = z0 + z;
			uint64_t row = wy < floor_y ? ~0ull : 0ull;
			for (const Box &b : boxes) {
				if (wy < b.lo[1] || wy >= b.hi[1] || wz < b.lo[2] || wz >= b.hi[2]) {
					continue;
				}
				const int a = std::max(b.lo[0] - x0, 0), e = std::min(b.hi[0] - x0, OCC_N) - 1;
				if (a > e) {
					continue;
				}
				const uint64_t m = bit_range(a, e);
				row = b.solid ? (row | m) : (row & ~m);
			}
			out.rows[occ_row(y, z)] = row;
		}
	}
	return true;
}

} // namespace vox
