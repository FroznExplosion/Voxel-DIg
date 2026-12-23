// Engine-agnostic. NO Godot headers here.
#include "core/planet_carry.h"

#include "core/world.h"

#include <algorithm>
#include <bit>
#include <cmath>

namespace vox {

bool planet_regrid(const PlanetFace &from, const PlanetFace &to, double a, double b, double &a2, double &b2) {
	double d[3], g[3];
	planet_dir(from, a, b, d);
	if (!planet_to_grid(to, d, g)) {
		return false;
	}
	a2 = g[0];
	b2 = g[2];
	return std::fabs(a2) < PLANET_T_MAX * PLANET_FACE_HALF && std::fabs(b2) < PLANET_T_MAX * PLANET_FACE_HALF;
}

bool planet_remap_piece(const EditOp &op, const PlanetFace &from, const PlanetFace &to, EditOp &out) {
	if (!op.is_piece() || !op.delta) {
		return false;
	}
	const int32_t nx = op.b[0] - op.a[0], ny = op.b[1] - op.a[1], nz = op.b[2] - op.a[2];
	if (nx <= 0 || ny <= 0 || nz <= 0) {
		return false;
	}
	const bool carve = op.mode == EditMode::Carve;
	const int grow = carve ? 1 : 0;
	// Its voxels by column: bits along y (a voxel of room each end for the growth).
	const int32_t my = ny + 2 * grow;
	const size_t yw = size_t((my + 63) / 64);
	std::vector<uint64_t> cols(size_t(nx) * size_t(nz) * yw, 0);
	const EditDelta &src = *op.delta;
	uint32_t words[BRICK_VOXELS / 32];
	for (uint32_t i = 0; i < src.bricks(); ++i) {
		int32_t b[3];
		src.brick_at(i, b);
		src.brick_bits(i, words);
		for (int32_t w = 0; w < BRICK_VOXELS / 32; ++w) {
			uint32_t m = words[w];
			while (m) {
				const int32_t v = w * 32 + std::countr_zero(m);
				m &= m - 1;
				const int32_t x = b[0] * 16 + (v & 15) - op.a[0], y = b[1] * 16 + ((v >> 4) & 15) - op.a[1], z = b[2] * 16 + (v >> 8) - op.a[2];
				if (x < 0 || y < 0 || z < 0 || x >= nx || y >= ny || z >= nz) {
					continue;  // (its box holds them all)
				}
				uint64_t *c = &cols[(size_t(z) * size_t(nx) + size_t(x)) * yw];
				for (int32_t yy = y; yy <= y + 2 * grow; ++yy) {
					c[yy >> 6] |= uint64_t(1) << (yy & 63);
				}
			}
		}
	}
	// Its footprint on the new grid.
	double lo[2] = { 1e300, 1e300 }, hi[2] = { -1e300, -1e300 };
	for (int i = 0; i <= 4; ++i) {
		for (int j = 0; j <= 4; ++j) {
			double a, b;
			if (!planet_regrid(from, to, op.a[0] - grow + (nx + 2.0 * grow) * i / 4.0, op.a[2] - grow + (nz + 2.0 * grow) * j / 4.0, a, b)) {
				return false;
			}
			lo[0] = std::min(lo[0], a);
			hi[0] = std::max(hi[0], a);
			lo[1] = std::min(lo[1], b);
			hi[1] = std::max(hi[1], b);
		}
	}
	const int32_t to_lo[3] = { int32_t(std::floor(lo[0])) - 1, op.a[1] - grow, int32_t(std::floor(lo[1])) - 1 };
	const int32_t to_hi[3] = { int32_t(std::ceil(hi[0])) + 1, op.b[1] + grow, int32_t(std::ceil(hi[1])) + 1 };
	const int32_t mx = to_hi[0] - to_lo[0], mz = to_hi[2] - to_lo[2];
	// The same on the new one, and which column of the old grid each comes from.
	struct From {
		int32_t x, z;
	};
	std::vector<uint64_t> to_cols(size_t(mx) * size_t(mz) * yw, 0);
	std::vector<From> from_col(size_t(mx) * size_t(mz), From{ 0, 0 });
	for (int32_t z = 0; z < mz; ++z) {
		for (int32_t x = 0; x < mx; ++x) {
			double a, b;
			if (!planet_regrid(to, from, to_lo[0] + x + 0.5, to_lo[2] + z + 0.5, a, b)) {
				continue;
			}
			const size_t at = size_t(z) * size_t(mx) + size_t(x);
			from_col[at] = { int32_t(std::floor(a)), int32_t(std::floor(b)) };
			const int32_t ox = from_col[at].x - op.a[0], oz = from_col[at].z - op.a[2];
			uint64_t *col = &to_cols[at * yw];
			for (int32_t j = std::max(oz - grow, 0); j <= std::min(oz + grow, nz - 1); ++j) {
				for (int32_t i = std::max(ox - grow, 0); i <= std::min(ox + grow, nx - 1); ++i) {
					const uint64_t *c = &cols[(size_t(j) * size_t(nx) + size_t(i)) * yw];
					for (size_t k = 0; k < yw; ++k) {
						col[k] |= c[k];
					}
				}
			}
		}
	}
	DeltaWriter w;
	std::vector<Value> dense(BRICK_VOXELS, 0);
	for (int32_t bx = to_lo[0] >> 4; bx <= (to_hi[0] - 1) >> 4; ++bx) {
		for (int32_t by = to_lo[1] >> 4; by <= (to_hi[1] - 1) >> 4; ++by) {
			for (int32_t bz = to_lo[2] >> 4; bz <= (to_hi[2] - 1) >> 4; ++bz) {
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				for (int32_t z = std::max(to_lo[2], bz * 16); z < std::min(to_hi[2], bz * 16 + 16); ++z) {
					int32_t at_x = INT32_MIN, at_z = INT32_MIN;  // the old brick `old` is (y is the same in both grids)
					EditDelta::Brick old;
					for (int32_t x = std::max(to_lo[0], bx * 16); x < std::min(to_hi[0], bx * 16 + 16); ++x) {
						const size_t at = size_t(z - to_lo[2]) * size_t(mx) + size_t(x - to_lo[0]);
						uint32_t m = row_bits16(&to_cols[at * yw], my, by * 16 - to_lo[1]);
						if (m == 0) {
							continue;
						}
						const From f = from_col[at];
						if (!carve && ((f.x >> 4) != at_x || (f.z >> 4) != at_z)) {
							at_x = f.x >> 4;
							at_z = f.z >> 4;
							old = src.brick(at_x, by, at_z);
						}
						while (m) {
							const int y = std::countr_zero(m);
							m &= m - 1;
							const int v = dense_index(x & 15, y, z & 15);
							if (carve || old.get(uint32_t(dense_index(f.x & 15, y, f.z & 15)), dense[v])) {
								words[v >> 5] |= 1u << (v & 31);
							}
						}
					}
				}
				w.add(bx, by, bz, words, dense.data());
			}
		}
	}
	out = w.finish(op.mode);
	return w.bricks() > 0;
}

namespace {

// The grid's level axes at (a, b) in the world: unit, square to the radius and to each other.
void level_frame(const PlanetFace &F, double a, double b, double ea[3], double up[3], double eb[3]) {
	double p[3], q[3];
	planet_dir(F, a, b, up);
	planet_dir(F, a + 1.0, b, p);
	planet_dir(F, a - 1.0, b, q);
	double dot = 0.0;
	for (int k = 0; k < 3; ++k) {
		ea[k] = p[k] - q[k];
		dot += ea[k] * up[k];
	}
	double len = 0.0;
	for (int k = 0; k < 3; ++k) {
		ea[k] -= dot * up[k];
		len += ea[k] * ea[k];
	}
	len = std::sqrt(len);
	for (int k = 0; k < 3; ++k) {
		ea[k] /= len;
	}
	// x (a) cross y (up) = z (b), as (u, n, v) in core/planet.h.
	eb[0] = ea[1] * up[2] - ea[2] * up[1];
	eb[1] = ea[2] * up[0] - ea[0] * up[2];
	eb[2] = ea[0] * up[1] - ea[1] * up[0];
}

} // namespace

bool planet_remap_pose(const PlanetFace &from, const PlanetFace &to, BodyPose &pose, float vel[3], float spin[3]) {
	const double vs = double(VOXEL_SIZE_M);
	const double a = pose.pos[0] / vs, b = pose.pos[2] / vs;
	double a2, b2;
	if (!planet_regrid(from, to, a, b, a2, b2)) {
		return false;
	}
	double ea[3], up[3], eb[3], fa[3], up2[3], fb[3];
	level_frame(from, a, b, ea, up, eb);
	level_frame(to, a2, b2, fa, up2, fb);
	// A turn about y: old x is (c, 0, s) in the new axes.
	double c = 0.0, s = 0.0;
	for (int k = 0; k < 3; ++k) {
		c += ea[k] * fa[k];
		s += ea[k] * fb[k];
	}
	const double n = std::sqrt(c * c + s * s);
	c /= n;
	s /= n;
	auto turn = [c, s](float v[3]) {
		const double x = v[0], z = v[2];
		v[0] = float(c * x - s * z);
		v[2] = float(s * x + c * z);
	};
	turn(vel);
	turn(spin);
	// The quaternion of that turn (x axis to (c, 0, s): by -atan2(s, c) about +y), then the pose's.
	const double h = -0.5 * std::atan2(s, c);
	const double qy = std::sin(h), qw = std::cos(h);
	const double x = pose.rot[0], y = pose.rot[1], z = pose.rot[2], w = pose.rot[3];
	pose.rot[0] = float(qw * x + qy * z);
	pose.rot[1] = float(qw * y + qy * w);
	pose.rot[2] = float(qw * z - qy * x);
	pose.rot[3] = float(qw * w - qy * y);
	pose.pos[0] = a2 * vs;
	pose.pos[2] = b2 * vs;
	return true;
}

double planet_column_area(const PlanetFace &F, double a, double b, int C) {
	double d[3], p[3], q[3];
	planet_dir(F, a, b, d);
	planet_dir(F, a + C, b, p);
	planet_dir(F, a, b + C, q);
	double u[3], v[3];
	for (int k = 0; k < 3; ++k) {
		u[k] = (p[k] - d[k]) * PLANET_RADIUS_M;
		v[k] = (q[k] - d[k]) * PLANET_RADIUS_M;
	}
	const double x = u[1] * v[2] - u[2] * v[1], y = u[2] * v[0] - u[0] * v[2], z = u[0] * v[1] - u[1] * v[0];
	return std::sqrt(x * x + y * y + z * z);
}

WaterCarry water_lift(const WaterSim &sim, const float chart[4]) {
	WaterCarry w;
	for (int k = 0; k < 4; ++k) {
		w.chart[k] = chart[k];
	}
	w.column_vox = sim.column_vox();
	sim.for_each_column_frac([&](int32_t cx, int32_t cz, const WaterSpan *s, const uint8_t *frac, int n) {
		WaterCarry::Column c{};
		c.cx = cx;
		c.cz = cz;
		c.n = n;
		for (int k = 0; k < n; ++k) {
			c.s[k] = s[k];
			c.frac[k] = frac[k];
		}
		w.cols.push_back(c);
	});
	return w;
}

int64_t water_lay(WaterCarry &carry, const float to_q[4], double reach_vox, WaterSim &sim) {
	const PlanetFace from = planet_chart(carry.chart), to = planet_chart(to_q);
	const bool same = std::equal(carry.chart, carry.chart + 4, to_q);
	const int C = carry.column_vox;
	struct Laid {
		int32_t cx, cz;
		WaterSpan s;
	};
	std::vector<Laid> laid;
	std::vector<WaterCarry::Column> stay;
	double want = 0.0;  // finite units on the new grid, by volume
	int64_t got = 0;
	auto column_of = [C](double v) { return int32_t(std::floor(v / C)); };
	for (const WaterCarry::Column &c : carry.cols) {
		const double a = (c.cx + 0.5) * C, b = (c.cz + 0.5) * C;
		double a2 = a, b2 = b;
		if ((!same && !planet_regrid(from, to, a, b, a2, b2)) || std::fabs(a2) > reach_vox || std::fabs(b2) > reach_vox) {
			stay.push_back(c);
			continue;
		}
		const int32_t nx = column_of(a2), nz = column_of(b2);
		const double ratio = same ? 1.0 : planet_column_area(from, a, b, C) / planet_column_area(to, a2, b2, C);
		for (int k = 0; k < c.n; ++k) {
			if (c.s[k].kind == WATER_FINITE) {
				want += (double(c.s[k].depth) + double(c.frac[k]) / 256.0) * ratio;
			} else if (c.s[k].kind == WATER_SOURCE && c.s[k].aux != WATER_AUX_SEA) {
				laid.push_back({ nx, nz, c.s[k] });  // a spring: one column, whatever the grids
			}
		}
		for (int j = same ? 0 : -1; j <= (same ? 0 : 1); ++j) {
			for (int i = same ? 0 : -1; i <= (same ? 0 : 1); ++i) {
				if (!same) {
					// Each new column belongs to the one old column its centre lies in.
					double oa, ob;
					if (!planet_regrid(to, from, (nx + i + 0.5) * C, (nz + j + 0.5) * C, oa, ob) || column_of(oa) != c.cx || column_of(ob) != c.cz) {
						continue;
					}
				}
				for (int k = 0; k < c.n; ++k) {
					if (c.s[k].kind == WATER_SOURCE && c.s[k].aux != WATER_AUX_SEA) {
						continue;
					}
					laid.push_back({ nx + i, nz + j, c.s[k] });
					got += c.s[k].kind == WATER_FINITE ? c.s[k].depth : 0;
				}
			}
		}
	}
	// The grids' columns differ in number and size: the difference in volume, a voxel a column, the
	// deepest first (the pipes level it).
	int64_t diff = std::llround(want) - got;
	std::vector<uint32_t> order;
	for (uint32_t i = 0; i < laid.size(); ++i) {
		if (laid[i].s.kind == WATER_FINITE) {
			order.push_back(i);
		}
	}
	std::stable_sort(order.begin(), order.end(), [&](uint32_t p, uint32_t q) { return laid[p].s.depth > laid[q].s.depth; });
	while (diff != 0 && !order.empty()) {
		const int64_t before = diff;
		for (const uint32_t i : order) {
			WaterSpan &s = laid[i].s;
			if (diff > 0 && s.depth < 65535) {
				s.depth++;
				diff--;
			} else if (diff < 0 && s.depth > 0) {
				s.depth--;
				diff++;
			}
			if (diff == 0) {
				break;
			}
		}
		if (diff == before) {
			break;
		}
	}
	int64_t units = 0;
	for (const Laid &l : laid) {
		if (l.s.depth > 0 && sim.put_span(l.cx, l.cz, l.s) && l.s.kind == WATER_FINITE) {
			units += l.s.depth;
		}
	}
	carry.cols.swap(stay);
	return units;
}

} // namespace vox
