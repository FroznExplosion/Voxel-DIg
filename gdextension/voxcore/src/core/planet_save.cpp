// Engine-agnostic. NO Godot headers here.
#include "core/planet_save.h"

#include <bit>
#include <cmath>
#include <cstring>
#include <type_traits>

namespace vox {

namespace {

// The parts: a tag, a length in bytes, the bytes. Little-endian.
constexpr uint32_t tag(const char (&t)[5]) {
	return uint32_t(uint8_t(t[0])) | (uint32_t(uint8_t(t[1])) << 8) | (uint32_t(uint8_t(t[2])) << 16) | (uint32_t(uint8_t(t[3])) << 24);
}
constexpr uint32_t WORLD = tag("WRLD"), EDITS = tag("EDIT"), WATER = tag("WATR"), SCENE = tag("SCNE"),
		BODIES = tag("BODY"),  // before 2026-12-23: a bit per voxel of a piece's box, 4 bytes per solid one
		PIECES = tag("PIEC"),  // its bricks, as they are in memory
		BREAKS = tag("BRKS");  // since 2026-12-23, after them: how often each was broken off a bigger one

struct Out {
	std::vector<uint8_t> b;
	void raw(const void *p, size_t n) {
		const uint8_t *c = static_cast<const uint8_t *>(p);
		b.insert(b.end(), c, c + n);
	}
	template <class T> void put(const T &v) {
		static_assert(std::is_arithmetic_v<T>);
		raw(&v, sizeof(T));
	}
	template <class T, size_t N> void put(const T (&v)[N]) { raw(v, sizeof(v)); }
	template <class T> void list(const std::vector<T> &v) {
		put(uint64_t(v.size()));
		raw(v.data(), v.size() * sizeof(T));
	}
	size_t begin(uint32_t t) {
		put(t);
		put(uint64_t(0));
		return b.size();
	}
	void end(size_t at) {
		const uint64_t n = b.size() - at;
		std::memcpy(b.data() + at - 8, &n, 8);
	}
};

struct In {
	const uint8_t *p, *e;
	bool ok = true;
	size_t left() const { return size_t(e - p); }
	bool raw(void *to, size_t n) {
		if (!ok || left() < n) {
			return ok = false;
		}
		if (n) {
			std::memcpy(to, p, n);
		}
		p += n;
		return true;
	}
	template <class T> T get() {
		T v{};
		raw(&v, sizeof(T));
		return v;
	}
	template <class T, size_t N> void get(T (&v)[N]) { raw(v, sizeof(v)); }
	template <class T> bool list(std::vector<T> &v) {
		const uint64_t n = get<uint64_t>();
		if (!ok || n > left() / sizeof(T)) {
			return ok = false;
		}
		v.resize(size_t(n));
		return raw(v.data(), size_t(n) * sizeof(T));
	}
};

bool finite(const double *v, int n) {
	for (int k = 0; k < n; ++k) {
		if (!std::isfinite(v[k])) {
			return false;
		}
	}
	return true;
}

void put_edit(Out &o, const PlanetEdit &e) {
	const bool piece = e.op.is_piece();
	o.put(uint8_t(piece ? 1 : 0));
	o.put(uint8_t(e.op.mode));
	o.put(uint32_t(e.op.value));
	if (!piece) {
		o.put(e.centre);
		o.put(e.radius_m);
		return;
	}
	o.put(e.chart);
	o.put(e.op.a);
	o.put(e.op.b);
	static const std::vector<uint32_t> none;
	o.list(e.op.delta ? e.op.delta->gpu : none);
}

bool get_edit(In &in, PlanetEdit &e) {
	const uint8_t kind = in.get<uint8_t>(), mode = in.get<uint8_t>();
	e.op.value = Value(in.get<uint32_t>());
	if (!in.ok || kind > 1 || mode > 2) {
		return false;
	}
	e.op.mode = EditMode(mode);
	if (kind == 0) {
		in.get(e.centre);
		e.radius_m = in.get<double>();
		return in.ok && finite(e.centre, 3) && std::isfinite(e.radius_m);
	}
	e.op.shape = EditShape::Delta;
	in.get(e.chart);
	in.get(e.op.a);
	in.get(e.op.b);
	auto d = std::make_shared<EditDelta>();
	if (!in.list(d->gpu) || d->gpu.size() < 8 || 8 + 6 * uint64_t(d->gpu[0]) > d->gpu.size()) {
		return false;
	}
	d->build_sectors();
	e.op.delta = std::move(d);
	return true;
}

} // namespace

void planet_edit_bytes(const PlanetEdit &e, std::vector<uint8_t> &out) {
	Out o;
	o.b.swap(out);
	put_edit(o, e);
	o.b.swap(out);
}

bool planet_edits_read(const uint8_t *data, size_t size, std::vector<PlanetEdit> &out) {
	In in{ data, data + size };
	while (in.left() > 0) {
		PlanetEdit e;
		if (!get_edit(in, e) || !in.ok) {
			return false;
		}
		out.push_back(std::move(e));
	}
	return true;
}

std::vector<uint8_t> planet_save_bytes(const PlanetSave &s, const std::vector<const PlanetEdit *> &edits, const std::vector<PlanetEdit> &more) {
	Out o;
	size_t at = o.begin(WORLD);
	o.put(s.seed);
	o.put(PLANET_RADIUS_M);
	o.put(PLANET_VOXEL_M);
	o.end(at);

	at = o.begin(EDITS);
	o.put(uint64_t(edits.size() + more.size()));
	for (const PlanetEdit *e : edits) {
		put_edit(o, *e);
	}
	for (const PlanetEdit &e : more) {
		put_edit(o, e);
	}
	o.end(at);

	at = o.begin(WATER);
	o.put(uint32_t(s.water.size()));
	for (const WaterCarry &w : s.water) {
		o.put(w.chart);
		o.put(int32_t(w.column_vox));
		o.put(uint64_t(w.cols.size()));
		for (const WaterCarry::Column &c : w.cols) {
			o.put(c.cx);
			o.put(c.cz);
			o.put(uint8_t(c.n));
			o.raw(c.s, size_t(c.n) * sizeof(WaterSpan));
			o.raw(c.frac, size_t(c.n));
		}
	}
	o.end(at);

	at = o.begin(PIECES);
	o.put(uint32_t(s.bodies.size()));
	for (const SavedBody &b : s.bodies) {
		o.put(b.chart);
		o.put(b.body.pose.pos);
		o.put(b.body.pose.rot);
		o.put(b.body.vel);
		o.put(b.body.spin);
		o.put(b.body.density);
		o.put(b.body.grid->dims);
		o.put(b.body.grid->shift);
		o.list(b.body.grid->delta->gpu);
	}
	o.end(at);

	at = o.begin(BREAKS);
	o.put(uint32_t(s.bodies.size()));
	for (const SavedBody &b : s.bodies) {
		o.put(b.body.grid->breaks);
	}
	o.end(at);

	at = o.begin(SCENE);
	o.raw(s.scene.data(), s.scene.size());
	o.end(at);
	return std::move(o.b);
}

bool planet_save_read(const uint8_t *data, size_t size, PlanetSave &s, std::vector<PlanetEdit> &edits) {
	In all{ data, data + size };
	bool world = false;
	while (all.ok && all.left() > 0) {
		const uint32_t t = all.get<uint32_t>();
		const uint64_t n = all.get<uint64_t>();
		if (!all.ok || n > all.left()) {
			return false;
		}
		In in{ all.p, all.p + n };
		all.p += n;
		if (t == WORLD) {
			s.seed = in.get<uint32_t>();
			const double r = in.get<double>(), v = in.get<double>();
			world = in.ok && r == PLANET_RADIUS_M && v == PLANET_VOXEL_M;
			if (!world) {
				return false;  // another planet's: nothing would be where it was
			}
		} else if (t == EDITS) {
			const uint64_t count = in.get<uint64_t>();
			for (uint64_t i = 0; i < count; ++i) {
				PlanetEdit e;
				if (!get_edit(in, e)) {
					return false;
				}
				edits.push_back(std::move(e));
			}
		} else if (t == WATER) {
			const uint32_t count = in.get<uint32_t>();
			for (uint32_t i = 0; i < count && in.ok; ++i) {
				WaterCarry w;
				in.get(w.chart);
				w.column_vox = in.get<int32_t>();
				const uint64_t cols = in.get<uint64_t>();
				if (!in.ok || w.column_vox < 1 || w.column_vox > 64 || cols > in.left() / 9) {
					return false;
				}
				w.cols.resize(size_t(cols));
				for (WaterCarry::Column &c : w.cols) {
					c = WaterCarry::Column{};
					c.cx = in.get<int32_t>();
					c.cz = in.get<int32_t>();
					c.n = in.get<uint8_t>();
					if (!in.ok || c.n > WATER_SPANS || !in.raw(c.s, size_t(c.n) * sizeof(WaterSpan)) || !in.raw(c.frac, size_t(c.n))) {
						return false;
					}
				}
				s.water.push_back(std::move(w));
			}
		} else if (t == BODIES || t == PIECES) {
			const uint32_t count = in.get<uint32_t>();
			for (uint32_t i = 0; i < count && in.ok; ++i) {
				SavedBody b;
				in.get(b.chart);
				in.get(b.body.pose.pos);
				in.get(b.body.pose.rot);
				in.get(b.body.vel);
				in.get(b.body.spin);
				b.body.density = in.get<float>();
				int32_t dims[3], shift[3] = { 0, 0, 0 };
				in.get(dims);
				if (!in.ok || !finite(b.body.pose.pos, 3)) {
					return false;
				}
				if (t == PIECES) {
					std::vector<uint32_t> gpu;
					in.get(shift);
					if (!in.list(gpu)) {
						return false;
					}
					b.body.grid = body_grid_from_bricks(dims, shift, std::move(gpu));
				} else {
					std::vector<uint64_t> bits;
					std::vector<Value> values;
					if (!in.list(bits) || !in.list(values)) {
						return false;
					}
					for (int k = 0; k < 3; ++k) {
						if (dims[k] < 1 || dims[k] > 4096) {
							return false;
						}
					}
					b.body.grid = body_grid_from_flat(dims, std::move(bits), values);
				}
				if (!b.body.grid) {
					return false;
				}
				s.bodies.push_back(std::move(b));
			}
		} else if (t == BREAKS) {
			if (in.get<uint32_t>() != s.bodies.size()) {
				return false;
			}
			for (SavedBody &b : s.bodies) {
				std::const_pointer_cast<BodyGrid>(b.body.grid)->breaks = in.get<uint8_t>();
			}
		} else if (t == SCENE) {
			s.scene.assign(in.p, in.e);
		}
		if (!in.ok) {
			return false;
		}
	}
	return all.ok && world;
}

} // namespace vox
