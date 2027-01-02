// Engine-agnostic. NO Godot headers here.
#include "core/rock.h"

#include "core/bodies.h"
#include "core/body_break.h"
#include "core/planet_body.h"
#include "core/terrain_gen.h"

#include <algorithm>
#include <bit>
#include <cmath>

namespace vox {

namespace {
constexpr int EDGE = 192;  // of a face of the map of its surface

struct Surface {
	std::vector<float> r;       // voxels from its middle, per direction
	std::vector<Value> colour;
};

int face_at(const double d[3], double &u, double &v) {
	const double a[3] = { std::fabs(d[0]), std::fabs(d[1]), std::fabs(d[2]) };
	const int k = a[0] >= a[1] && a[0] >= a[2] ? 0 : (a[1] >= a[2] ? 1 : 2);
	u = d[(k + 1) % 3] / a[k];
	v = d[(k + 2) % 3] / a[k];
	return k * 2 + (d[k] < 0 ? 1 : 0);
}

// A rock's surface by direction, from its number. Within a PlanetUse with the asteroid's numbers.
struct RockShape {
	uint32_t seed;
	double R;  // voxels
	double long_way[3];
	RockShape(uint32_t s, double radius_m) :
			seed(s), R(std::clamp(radius_m, 0.5, 8.0) / VOXEL_SIZE_M),
			long_way{ 1.0 + 0.35 * (body_hash5(s, 1, 0, 0, 7) & 255u) / 255.0, 1.0, 0.72 + 0.28 * (body_hash5(s, 2, 0, 0, 7) & 255u) / 255.0 } {}
	// `d`: a unit vector. Voxels from its middle.
	double at(const double d[3], Value &colour) const {
		double squash = 0.0;
		for (int a = 0; a < 3; ++a) {
			squash += d[a] * d[a] / (long_way[a] * long_way[a]);
		}
		auto noise = [&](double cells, uint32_t salt) {  // -1 to 1, `cells` over the radius
			const int32_t p[3] = { int32_t(d[0] * cells * 256.0 + 40000.0), int32_t(d[1] * cells * 256.0 + 40000.0), int32_t(d[2] * cells * 256.0 + 40000.0) };
			return (body_noise3(seed, p, 8, salt) - 32768) / 32768.0;
		};
		double r = R * 0.8 / std::sqrt(squash) * (1.0 + 0.26 * noise(1.3, 21) + 0.13 * noise(3.1, 22) + 0.05 * noise(7.0, 23));
		r += std::min(1.6, R * 0.02) * noise(R / 9.0, 24);
		r = std::clamp(r, 3.0, 163.0);
		const int32_t p[3] = { int32_t(d[0] * R * 4.0), int32_t(d[1] * R * 4.0), int32_t(d[2] * R * 4.0) };
		const double kind = noise(1.1, 31), tint = noise(R / 6.0, 32);
		colour = theme_band(kind > 0.22 ? 2u : kind < -0.28 ? 1u : 0u);
		if (tint > 0.1) {
			colour = theme_under(seed, p);
		}
		if (kind > 0.22 && tint <= 0.1) {
			colour = theme_band(4u);
		}
		return r;
	}
};

void as_asteroid() {
	PlanetRecipe like = planet_recipe(THEME_ASTEROID);
	like.mark = MARK_NONE;
	set_planet_body(like, 40.0);
}

void cube_way(int f, double u, double v, double d[3]) {  // u, v: -1 to 1
	const int k = f / 2;
	d[k] = f & 1 ? -1.0 : 1.0;
	d[(k + 1) % 3] = u;
	d[(k + 2) % 3] = v;
	const double len = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
	for (int a = 0; a < 3; ++a) {
		d[a] /= len;
	}
}
} // namespace

void rock_points(uint32_t seed, double radius_m, int n, std::vector<float> &at, std::vector<Value> &colour) {
	const PlanetUse use(planet_state());
	as_asteroid();
	const RockShape shape(seed, radius_m);
	for (int f = 0; f < 6; ++f) {
		for (int j = 0; j <= n; ++j) {
			for (int i = 0; i <= n; ++i) {
				double d[3];
				cube_way(f, std::tan((2.0 * i / n - 1.0) * 0.785398163), std::tan((2.0 * j / n - 1.0) * 0.785398163), d);
				Value v;
				const double r = shape.at(d, v) * VOXEL_SIZE_M;
				for (double a : d) {
					at.push_back(float(a * r));
				}
				colour.push_back(v);
			}
		}
	}
}

std::shared_ptr<const BodyGrid> make_rock(uint32_t seed, double radius_m) {
	const PlanetUse use(planet_state());
	as_asteroid();
	const RockShape shape(seed, radius_m);
	const double R = shape.R;
	// Its surface by direction.
	Surface s;
	s.r.resize(size_t(6) * EDGE * EDGE);
	s.colour.resize(s.r.size());
	double most = 0.0;
	for (int f = 0; f < 6; ++f) {
		for (int j = 0; j < EDGE; ++j) {
			for (int i = 0; i < EDGE; ++i) {
				double d[3];
				cube_way(f, (i + 0.5) / EDGE * 2.0 - 1.0, (j + 0.5) / EDGE * 2.0 - 1.0, d);
				const size_t at = (size_t(f) * EDGE + size_t(j)) * EDGE + size_t(i);
				const double r = shape.at(d, s.colour[at]);
				s.r[at] = float(r);
				most = std::max(most, r);
			}
		}
	}
	// Ore: one to three lumps inside, each of one kind.
	struct Lump {
		double c[3], r;
		Value v;
	} lumps[3];
	static const uint32_t ORE[4][3] = { { 44, 42, 46 }, { 168, 84, 52 }, { 64, 156, 126 }, { 236, 188, 52 } };
	const int n_lumps = R < 30.0 ? 1 : 1 + int(body_hash5(seed, 3, 0, 0, 7) % 3u);
	for (int k = 0; k < n_lumps; ++k) {
		const uint32_t h = body_hash5(seed, k, 4, 0, 7), q = body_hash5(seed, k, 5, 0, 7);
		for (int a = 0; a < 3; ++a) {
			lumps[k].c[a] = (((h >> (10 * a)) & 1023u) / 511.5 - 1.0) * R * 0.42;
		}
		lumps[k].r = R * (0.16 + 0.14 * ((q >> 8) & 255u) / 255.0);
		const uint32_t ore = (q & 255u) < 96u ? 0u : ((q & 255u) < 170u ? 1u : ((q & 255u) < 220u ? 2u : 3u));
		lumps[k].v = (((ORE[ore][0] * 31u + 127u) / 255u) << 11) | (((ORE[ore][1] * 63u + 127u) / 255u) << 5) | ((ORE[ore][2] * 31u + 127u) / 255u) | ((GMAT_COAL + ore) << 16);
	}
	const int32_t half = int32_t(std::ceil(most)) + 1;
	const int32_t dims[3] = { 2 * half, 2 * half, 2 * half }, shift[3] = { 0, 0, 0 };
	const float least = *std::min_element(s.r.begin(), s.r.end());
	const Value inner = theme_band(3u);
	DeltaWriter w;
	double mass = 0.0;
	std::vector<Value> dense(BRICK_VOXELS);
	uint32_t words[BRICK_VOXELS / 32];
	for (int32_t bz = 0; bz * 16 < dims[2]; ++bz) {
		for (int32_t by = 0; by * 16 < dims[1]; ++by) {
			for (int32_t bx = 0; bx * 16 < dims[0]; ++bx) {
				const double m[3] = { bx * 16 + 8.0 - half, by * 16 + 8.0 - half, bz * 16 + 8.0 - half };
				const double far = std::sqrt(m[0] * m[0] + m[1] * m[1] + m[2] * m[2]);
				if (far > most + 14.0) {
					continue;
				}
				bool ore = false;
				for (int k = 0; k < n_lumps; ++k) {
					const double e[3] = { m[0] - lumps[k].c[0], m[1] - lumps[k].c[1], m[2] - lumps[k].c[2] };
					ore = ore || std::sqrt(e[0] * e[0] + e[1] * e[1] + e[2] * e[2]) < lumps[k].r + 14.0;
				}
				const bool whole = far + 14.0 < double(least) - 10.0;
				std::fill(words, words + BRICK_VOXELS / 32, whole ? 0xFFFFFFFFu : 0u);
				std::fill(dense.begin(), dense.end(), inner);
				uint32_t any = whole ? 1u : 0u;
				if (!whole || ore) {
					for (int z = 0; z < 16; ++z) {
						for (int y = 0; y < 16; ++y) {
							for (int x = 0; x < 16; ++x) {
								const int at = x | (y << 4) | (z << 8);
								const double p[3] = { bx * 16 + x + 0.5 - half, by * 16 + y + 0.5 - half, bz * 16 + z + 0.5 - half };
								Value v = inner;
								if (!whole) {
									const double l = std::sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
									double u, t;
									const int f = face_at(p, u, t);
									const int i = std::clamp(int((u * 0.5 + 0.5) * EDGE), 0, EDGE - 1), j = std::clamp(int((t * 0.5 + 0.5) * EDGE), 0, EDGE - 1);
									const size_t c = (size_t(f) * EDGE + size_t(j)) * EDGE + size_t(i);
									if (l > double(s.r[c])) {
										continue;
									}
									words[at >> 5] |= 1u << (at & 31);
									any = 1u;
									v = l > double(s.r[c]) - 7.0 ? s.colour[c] : inner;
								}
								for (int k = 0; k < n_lumps && v == inner; ++k) {
									const double e[3] = { p[0] - lumps[k].c[0], p[1] - lumps[k].c[1], p[2] - lumps[k].c[2] };
									const int32_t q[3] = { int32_t(p[0] * 4.0) + 9000, int32_t(p[1] * 4.0) + 9000, int32_t(p[2] * 4.0) + 9000 };
									const double rough = 0.72 + 0.5 * body_noise3(seed, q, 5, 41u + uint32_t(k)) / 65536.0;
									if (e[0] * e[0] + e[1] * e[1] + e[2] * e[2] < lumps[k].r * lumps[k].r * rough * rough) {
										v = lumps[k].v;
									}
								}
								dense[size_t(at)] = v;
							}
						}
					}
				}
				if (!any) {
					continue;
				}
				for (int k = 0; k < BRICK_VOXELS; ++k) {
					mass += words[k >> 5] >> (k & 31) & 1u ? double(material_density(value_material(dense[size_t(k)]))) : 0.0;
				}
				w.add(bx, by, bz, words, dense.data());
			}
		}
	}
	return body_grid_of(dims, shift, w, mass);
}

void dig_grid(const std::shared_ptr<const BodyGrid> &g, const double c[3], double r, std::vector<RockPart> &out, std::map<uint32_t, uint32_t> &dug) {
	DeltaWriter w;
	const uint32_t n = g->delta->bricks();
	uint32_t words[BRICK_VOXELS / 32];
	std::vector<Value> dense(BRICK_VOXELS);
	uint32_t taken = 0, left = 0;
	for (uint32_t i = 0; i < n; ++i) {
		int32_t b[3];
		g->delta->brick_at(i, b);
		g->delta->brick_bits(i, words);
		const EditDelta::Brick from = g->brick(b[0], b[1], b[2]);
		double d2 = 0.0;
		for (int k = 0; k < 3; ++k) {
			const double lo = b[k] * 16 - g->shift[k], e = std::max({ lo - c[k], c[k] - (lo + 16.0), 0.0 });
			d2 += e * e;
		}
		uint32_t count = 0;
		if (d2 >= r * r) {
			for (uint32_t word : words) {
				count += uint32_t(std::popcount(word));
			}
			w.copy(b[0], b[1], b[2], from, words, count);
			left += count;
			continue;
		}
		std::fill(dense.begin(), dense.end(), Value(0));
		for (int k = 0; k < BRICK_VOXELS; ++k) {
			if (!(words[k >> 5] >> (k & 31) & 1u)) {
				continue;
			}
			Value v = 0;
			from.get(uint32_t(k), v);
			const double e[3] = { b[0] * 16 - g->shift[0] + (k & 15) + 0.5 - c[0], b[1] * 16 - g->shift[1] + ((k >> 4) & 15) + 0.5 - c[1], b[2] * 16 - g->shift[2] + (k >> 8) + 0.5 - c[2] };
			if (e[0] * e[0] + e[1] * e[1] + e[2] * e[2] < r * r) {
				words[k >> 5] &= ~(1u << (k & 31));
				dug[value_material(v)]++;
				taken++;
			} else {
				dense[size_t(k)] = v;
				count++;
			}
		}
		if (count > 0) {
			w.add(b[0], b[1], b[2], words, dense.data());
			left += count;
		}
	}
	if (taken == 0) {
		out.push_back({ g, { 0, 0, 0 } });
		return;
	}
	if (left == 0) {
		return;
	}
	const std::shared_ptr<const BodyGrid> rest = body_grid_of(g->dims, g->shift, w, double(g->density) * left);
	BreakPattern whole;  // one chunk: what hangs together is a part
	whole.chunks = 1;
	whole.most = 12;
	whole.least = 1;
	std::vector<Fragment> parts;
	break_grid(*rest, whole, parts);
	if (parts.size() <= 1) {
		out.push_back({ rest, { 0, 0, 0 } });
		return;
	}
	for (Fragment &f : parts) {
		if (f.grid && f.grid->voxels >= 200) {  // (crumbs are dust)
			// (Its own shape, not its hull: that of the rest of a rock with a hollow would hold what lies in the hollow.)
			std::const_pointer_cast<BodyGrid>(f.grid)->breaks = 0;
			out.push_back({ f.grid, { f.lo[0], f.lo[1], f.lo[2] } });
		}
	}
}

RockPart fill_grid(const std::shared_ptr<const BodyGrid> &g, const double c[3], double r, Value value, uint32_t &made) {
	made = 0;
	int32_t dims[3], low[3];  // bricks put on at the low end
	for (int k = 0; k < 3; ++k) {
		const int32_t lo = int32_t(std::floor(c[k] - r)), hi = int32_t(std::ceil(c[k] + r));
		const int32_t most_low = std::max(0, (ROCK_MOST - g->dims[k]) / 16);
		low[k] = lo < 0 ? std::min((-lo + 15) / 16, most_low) : 0;
		dims[k] = std::min(std::max(g->dims[k], hi) + low[k] * 16, std::max(ROCK_MOST, g->dims[k]));
	}
	DeltaWriter w;
	uint32_t words[BRICK_VOXELS / 32];
	std::vector<Value> dense(BRICK_VOXELS);
	double mass = double(g->density) * g->voxels;
	int32_t n[3];
	for (int k = 0; k < 3; ++k) {
		n[k] = (g->shift[k] + dims[k] + 15) >> 4;
	}
	for (int32_t bz = 0; bz < n[2]; ++bz) {
		for (int32_t by = 0; by < n[1]; ++by) {
			for (int32_t bx = 0; bx < n[0]; ++bx) {
				const int32_t b[3] = { bx, by, bz }, o[3] = { bx - low[0], by - low[1], bz - low[2] };
				EditDelta::Brick from;
				if (o[0] >= 0 && o[1] >= 0 && o[2] >= 0 && o[0] < g->bricks(0) && o[1] < g->bricks(1) && o[2] < g->bricks(2)) {
					from = g->brick(o[0], o[1], o[2]);
				}
				double d2 = 0.0;
				for (int k = 0; k < 3; ++k) {
					const double lo = o[k] * 16 - g->shift[k], e = std::max({ lo - c[k], c[k] - (lo + 16.0), 0.0 });
					d2 += e * e;
				}
				if (d2 >= r * r && !from.rec) {
					continue;
				}
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				uint32_t count = 0;
				for (int k = 0; k < BRICK_VOXELS; ++k) {
					Value v = 0;
					if (from.rec && from.get(uint32_t(k), v)) {
						dense[size_t(k)] = v;
						words[k >> 5] |= 1u << (k & 31);
						count++;
						continue;
					}
					dense[size_t(k)] = 0;
					const int32_t at[3] = { b[0] * 16 - g->shift[0] + (k & 15), b[1] * 16 - g->shift[1] + ((k >> 4) & 15), b[2] * 16 - g->shift[2] + (k >> 8) };
					if (d2 >= r * r || at[0] < 0 || at[1] < 0 || at[2] < 0 || at[0] >= dims[0] || at[1] >= dims[1] || at[2] >= dims[2]) {
						continue;
					}
					const double e[3] = { at[0] - low[0] * 16 + 0.5 - c[0], at[1] - low[1] * 16 + 0.5 - c[1], at[2] - low[2] * 16 + 0.5 - c[2] };
					if (e[0] * e[0] + e[1] * e[1] + e[2] * e[2] < r * r) {
						dense[size_t(k)] = value;
						words[k >> 5] |= 1u << (k & 31);
						count++;
						made++;
						mass += double(material_density(value_material(value)));
					}
				}
				if (count > 0) {
					w.add(bx, by, bz, words, dense.data());
				}
			}
		}
	}
	RockPart out;
	if (made == 0) {
		out.grid = g;
		return out;
	}
	auto grid = body_grid_of(dims, g->shift, w, mass);
	out.grid = grid;
	for (int k = 0; k < 3; ++k) {
		out.lo[k] = -low[k] * 16;
	}
	return out;
}

std::shared_ptr<const BodyGrid> make_ball(double radius_m, Value value) {
	const double r = std::max(radius_m / VOXEL_SIZE_M, 1.5);
	const int32_t edge = int32_t(std::ceil(2.0 * r)), dims[3] = { edge, edge, edge }, shift[3] = { 0, 0, 0 };
	DeltaWriter w;
	uint32_t words[BRICK_VOXELS / 32];
	std::vector<Value> dense(BRICK_VOXELS, value);
	double mass = 0.0;
	for (int32_t bz = 0; bz * 16 < edge; ++bz) {
		for (int32_t by = 0; by * 16 < edge; ++by) {
			for (int32_t bx = 0; bx * 16 < edge; ++bx) {
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				uint32_t count = 0;
				for (int k = 0; k < BRICK_VOXELS; ++k) {
					const int32_t at[3] = { bx * 16 + (k & 15), by * 16 + ((k >> 4) & 15), bz * 16 + (k >> 8) };
					const double e[3] = { at[0] + 0.5 - edge * 0.5, at[1] + 0.5 - edge * 0.5, at[2] + 0.5 - edge * 0.5 };
					if (at[0] < edge && at[1] < edge && at[2] < edge && e[0] * e[0] + e[1] * e[1] + e[2] * e[2] < r * r) {
						words[k >> 5] |= 1u << (k & 31);
						count++;
					}
				}
				if (count > 0) {
					w.add(bx, by, bz, words, dense.data());
					mass += double(material_density(value_material(value))) * count;
				}
			}
		}
	}
	return body_grid_of(dims, shift, w, mass);
}

bool push_ball(const BodyGrid &g, const double c[3], double r, double out[3]) {
	double at[3] = { c[0], c[1], c[2] };
	double mid[3];
	g.middle(mid);
	bool met = false;
	for (int pass = 0; pass < 8; ++pass) {
		int32_t lo[3], hi[3];
		for (int k = 0; k < 3; ++k) {
			lo[k] = std::max(0, int32_t(std::floor(at[k] - r)));
			hi[k] = std::min(g.dims[k] - 1, int32_t(std::floor(at[k] + r)));
		}
		double deep = 1e-3, way[3] = { 0, 0, 0 };
		for (int32_t z = lo[2]; z <= hi[2]; ++z) {
			for (int32_t y = lo[1]; y <= hi[1]; ++y) {
				for (int32_t x = lo[0]; x <= hi[0]; ++x) {
					const double p[3] = { std::clamp(at[0], double(x), x + 1.0), std::clamp(at[1], double(y), y + 1.0), std::clamp(at[2], double(z), z + 1.0) };
					const double e[3] = { at[0] - p[0], at[1] - p[1], at[2] - p[2] };
					const double d = std::sqrt(e[0] * e[0] + e[1] * e[1] + e[2] * e[2]);
					Value v;
					if (d >= r - deep || !g.get(x, y, z, v)) {
						continue;
					}
					deep = r - d;
					if (d > 1e-6) {
						for (int k = 0; k < 3; ++k) {
							way[k] = e[k] / d;
						}
					} else {  // its middle is in the rock: out, away from the rock's own
						const double a[3] = { at[0] - mid[0], at[1] - mid[1], at[2] - mid[2] };
						const double l = std::max(1e-6, std::sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]));
						for (int k = 0; k < 3; ++k) {
							way[k] = a[k] / l;
						}
					}
				}
			}
		}
		if (deep <= 1e-3) {
			break;
		}
		met = true;
		for (int k = 0; k < 3; ++k) {
			at[k] += way[k] * deep;
		}
	}
	for (int k = 0; k < 3; ++k) {
		out[k] = at[k] - c[k];
	}
	return met;
}

double grid_ray(const BodyGrid &g, const double from[3], const double way[3], double most) {
	double t0 = 0.0, t1 = most;
	for (int k = 0; k < 3; ++k) {
		if (std::fabs(way[k]) < 1e-12) {
			if (from[k] < 0.0 || from[k] >= g.dims[k]) {
				return -1.0;
			}
			continue;
		}
		const double a = -from[k] / way[k], b = (g.dims[k] - from[k]) / way[k];
		t0 = std::max(t0, std::min(a, b));
		t1 = std::min(t1, std::max(a, b));
	}
	for (double t = t0; t < t1; t += 0.4) {
		const int32_t x = int32_t(std::floor(from[0] + way[0] * t)), y = int32_t(std::floor(from[1] + way[1] * t)), z = int32_t(std::floor(from[2] + way[2] * t));
		Value v;
		if (x >= 0 && y >= 0 && z >= 0 && x < g.dims[0] && y < g.dims[1] && z < g.dims[2] && g.get(x, y, z, v)) {
			return t;
		}
	}
	return -1.0;
}

} // namespace vox
