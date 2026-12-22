// Engine-agnostic. NO Godot headers here.
#include "core/bodies.h"

#include <Jolt/Jolt.h>

#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/RotatedTranslatedShape.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>

#include "core/occupancy.h"
#include "core/physics_impl.h"

#include <algorithm>
#include <atomic>
#include <bit>
#include <chrono>
#include <climits>
#include <cmath>
#include <cstring>

namespace vox {

namespace {
constexpr float WATER_DENSITY = 1000.0f;   // kg/m^3
constexpr float WATER_DRAG = 0.5f;         // 1/s: velocity lost in water, at full immersion (slow drift)
constexpr float WATER_CD = 1.0f;           // drag coefficient of a voxel piece (a blunt block)
constexpr float WATER_SPIN_DRAG = 2.0f;    // 1/s: spin lost
constexpr float BODY_CONVEX_RADIUS = 0.01f;
constexpr double FOCUS_MARGIN = 0.5;       // m of terrain collision around a body
constexpr double FOCUS_BELOW = 3.0;        // and this much more below it (it falls into it; far sectors take a few frames)
constexpr double DROP_BELOW = 200.0;       // m under where it was cut: fell out of the world
constexpr int SETTLE_FRAMES = 30;          // asleep this long: written back into the world
constexpr int WRITE_RETRY_FRAMES = 30;     // the world had no room for it: offered again this much later
// Ids are unique over every set: the renderer keeps grids by id, and the planet has a set an area.
std::atomic<uint32_t> g_next_id{ 1 };
constexpr size_t SETTLE_MAX_VALUES = 16;   // Fill ops per body; rarer values take the commonest's
using Clock = std::chrono::steady_clock;
} // namespace

struct BodySet::Shape {
	uint32_t id = 0;
	JPH::RefConst<JPH::Shape> shape;
	int boxes = 0;
	double ms = 0;
};

struct BodySet::Settle {
	uint32_t id = 0;
	BodyPose pose;
	std::vector<EditOp> ops;
	uint32_t voxels = 0;
	double ms = 0;
};

namespace {

// Voxelize a grid at `pose` into Fill Mask ops, one per distinct value (at most SETTLE_MAX_VALUES).
// A level-0 world voxel is set when its centre, taken into the grid's frame, lands in a set voxel.
void voxelize(const BodyGrid &g, const BodyPose &pose, std::vector<EditOp> &ops, uint32_t &count) {
	const double vs = double(VOXEL_SIZE_M);
	const double x = pose.rot[0], y = pose.rot[1], z = pose.rot[2], w = pose.rot[3];
	const double R[3][3] = {
		{ 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w) },
		{ 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w) },
		{ 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y) },
	};
	// World bounds of the grid's box, in level-0 voxels.
	int32_t lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		double mn = 1e300, mx = -1e300;
		for (int c = 0; c < 8; ++c) {
			const double l[3] = { (c & 1) ? g.dims[0] * vs : 0.0, (c & 2) ? g.dims[1] * vs : 0.0, (c & 4) ? g.dims[2] * vs : 0.0 };
			const double v = pose.pos[k] + R[k][0] * l[0] + R[k][1] * l[1] + R[k][2] * l[2];
			mn = std::min(mn, v);
			mx = std::max(mx, v);
		}
		lo[k] = int32_t(std::floor(mn / vs));
		hi[k] = int32_t(std::floor(mx / vs)) + 1;
	}
	// Each world voxel: the grid value it lands in (0: none), then grouped by value.
	const int32_t n[3] = { hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2] };
	const uint32_t wpr = uint32_t((n[0] + 63) / 64);
	struct Group {
		EditMask bits;
		uint32_t count = 0;
		int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	};
	std::unordered_map<Value, Group> groups;
	count = 0;
	for (int32_t wz = 0; wz < n[2]; ++wz) {
		for (int32_t wy = 0; wy < n[1]; ++wy) {
			for (int32_t wx = 0; wx < n[0]; ++wx) {
				// The centre, relative to the grid corner, into the grid frame (R^T), in voxels.
				const double d[3] = { (lo[0] + wx + 0.5) * vs - pose.pos[0], (lo[1] + wy + 0.5) * vs - pose.pos[1], (lo[2] + wz + 0.5) * vs - pose.pos[2] };
				const double l[3] = {
					(R[0][0] * d[0] + R[1][0] * d[1] + R[2][0] * d[2]) / vs,
					(R[0][1] * d[0] + R[1][1] * d[1] + R[2][1] * d[2]) / vs,
					(R[0][2] * d[0] + R[1][2] * d[1] + R[2][2] * d[2]) / vs,
				};
				const int32_t gx = int32_t(std::floor(l[0])), gy = int32_t(std::floor(l[1])), gz = int32_t(std::floor(l[2]));
				if (gx < 0 || gy < 0 || gz < 0 || gx >= g.dims[0] || gy >= g.dims[1] || gz >= g.dims[2]) {
					continue;
				}
				const size_t row = size_t(gz) * size_t(g.dims[1]) + size_t(gy);
				const size_t word = row * g.words_per_row + size_t(gx >> 6);
				const uint64_t bitsw = g.bits[word];
				if (!((bitsw >> (gx & 63)) & 1u)) {
					continue;
				}
				uint32_t idx = g.prefix[row];
				for (size_t k = row * g.words_per_row; k < word; ++k) {
					idx += uint32_t(std::popcount(g.bits[k]));
				}
				idx += uint32_t(std::popcount(bitsw & ((uint64_t(1) << (gx & 63)) - 1)));
				const Value v = g.values[idx];
				Group &gr = groups[v];
				if (gr.bits.empty()) {
					gr.bits.assign(size_t(n[1]) * size_t(n[2]) * wpr, 0);
				}
				gr.bits[(size_t(wz) * size_t(n[1]) + size_t(wy)) * wpr + size_t(wx >> 6)] |= uint64_t(1) << (wx & 63);
				gr.count++;
				const int32_t c[3] = { wx, wy, wz };
				for (int k = 0; k < 3; ++k) {
					gr.lo[k] = std::min(gr.lo[k], c[k]);
					gr.hi[k] = std::max(gr.hi[k], c[k] + 1);
				}
				count++;
			}
		}
	}
	// Too many values: the rarest join the commonest.
	std::vector<std::pair<Value, Group *>> order;
	for (auto &[v, gr] : groups) {
		order.push_back({ v, &gr });
	}
	std::sort(order.begin(), order.end(), [](const auto &a, const auto &b) { return a.second->count > b.second->count; });
	for (size_t i = SETTLE_MAX_VALUES; i < order.size(); ++i) {
		Group &dst = *order[0].second;
		Group &src = *order[i].second;
		for (size_t k = 0; k < dst.bits.size(); ++k) {
			dst.bits[k] |= src.bits[k];
		}
		for (int a = 0; a < 3; ++a) {
			dst.lo[a] = std::min(dst.lo[a], src.lo[a]);
			dst.hi[a] = std::max(dst.hi[a], src.hi[a]);
		}
		dst.count += src.count;
	}
	order.resize(std::min(order.size(), SETTLE_MAX_VALUES));
	// One Fill Mask op per group, its box cut to the group's bounds (rows re-packed from there).
	for (const auto &[v, gp] : order) {
		const Group &gr = *gp;
		EditOp op;
		op.shape = EditShape::Mask;
		op.mode = EditMode::Fill;
		op.value = v;
		for (int k = 0; k < 3; ++k) {
			op.a[k] = lo[k] + gr.lo[k];
			op.b[k] = lo[k] + gr.hi[k];
		}
		const int32_t m[3] = { gr.hi[0] - gr.lo[0], gr.hi[1] - gr.lo[1], gr.hi[2] - gr.lo[2] };
		const uint32_t owpr = uint32_t((m[0] + 63) / 64);
		auto mask = std::make_shared<EditMask>(size_t(m[1]) * size_t(m[2]) * owpr, 0);
		for (int32_t z = 0; z < m[2]; ++z) {
			for (int32_t yy = 0; yy < m[1]; ++yy) {
				const uint64_t *src = &gr.bits[(size_t(z + gr.lo[2]) * size_t(n[1]) + size_t(yy + gr.lo[1])) * wpr];
				uint64_t *dst = &(*mask)[(size_t(z) * size_t(m[1]) + size_t(yy)) * owpr];
				for (int32_t xx = 0; xx < m[0]; ++xx) {
					const int32_t sx = xx + gr.lo[0];
					if ((src[sx >> 6] >> (sx & 63)) & 1u) {
						dst[xx >> 6] |= uint64_t(1) << (xx & 63);
					}
				}
			}
		}
		op.mask = mask;
		ops.push_back(std::move(op));
	}
}

} // namespace

bool BodySet::land_speck(const RingSet::Detached &d, const OccupancySource *src, std::vector<EditOp> &ops, int32_t &dropped) {
	const Island &is = d.shape;
	const int32_t ny = is.hi[1] - is.lo[1];
	// The lowest voxel of each column (x, z) of the piece.
	std::unordered_map<uint64_t, int32_t> lowest;
	for (int32_t z = is.lo[2]; z < is.hi[2]; ++z) {
		for (int32_t y = is.lo[1]; y < is.hi[1]; ++y) {
			const size_t row = size_t(z - is.lo[2]) * size_t(ny) + size_t(y - is.lo[1]);
			for (uint32_t k = 0; k < is.words_per_row; ++k) {
				uint64_t m = is.bits[row * is.words_per_row + k];
				while (m) {
					const int b = std::countr_zero(m);
					m &= m - 1;
					const int32_t x = is.lo[0] + int32_t(k * 64) + b;
					const uint64_t key = (uint64_t(uint32_t(x)) << 32) | uint32_t(z);
					auto it = lowest.find(key);
					if (it == lowest.end() || y < it->second) {
						lowest[key] = y;
					}
				}
			}
		}
	}
	// How far each column can fall: the free voxels under its lowest one.
	std::unordered_map<uint64_t, std::unique_ptr<SectorOccupancy>> sectors;
	auto solid = [&](int32_t x, int32_t y, int32_t z, bool &ok) {
		IVec3s s;
		s[0] = x >> 6;
		s[1] = y >> 6;
		s[2] = z >> 6;
		const uint64_t key = (uint64_t(uint32_t(s[0]) & 0x1FFFFFu) << 42) | (uint64_t(uint32_t(s[1]) & 0x1FFFFFu) << 21) | (uint32_t(s[2]) & 0x1FFFFFu);
		auto it = sectors.find(key);
		if (it == sectors.end()) {
			auto o = std::make_unique<SectorOccupancy>();
			if (!src->occupancy(s, *o)) {
				o.reset();
			}
			it = sectors.emplace(key, std::move(o)).first;
		}
		if (!it->second) {
			ok = false;
			return true;
		}
		return ((it->second->rows[occ_row(y & 63, z & 63)] >> (x & 63)) & 1u) != 0;
	};
	int32_t drop = src ? MAX_DROP : 0;
	for (const auto &c : lowest) {
		if (!src) {
			break;
		}
		const int32_t x = int32_t(uint32_t(c.first >> 32)), z = int32_t(uint32_t(c.first));
		int32_t free = 0;
		bool ok = true;
		while (free < drop && !solid(x, c.second - 1 - free, z, ok)) {
			free++;
		}
		if (!ok) {
			return false;
		}
		drop = std::min(drop, free);
	}
	if (drop >= MAX_DROP) {
		drop = 0;  // nothing under it within reach: it stays where it was cut
	}
	dropped = drop;
	// The piece as a grid at its landing place (no rotation): voxelize gives the Fill ops.
	BodyGrid g;
	for (int k = 0; k < 3; ++k) {
		g.dims[k] = is.hi[k] - is.lo[k];
	}
	g.words_per_row = is.words_per_row;
	g.bits = is.bits;
	g.values = d.values;
	g.voxels = is.voxels;
	const size_t rows = size_t(g.dims[1]) * size_t(g.dims[2]);
	g.prefix.resize(rows);
	uint32_t n = 0;
	for (size_t r = 0; r < rows; ++r) {
		g.prefix[r] = n;
		for (uint32_t k = 0; k < g.words_per_row; ++k) {
			n += uint32_t(std::popcount(g.bits[r * g.words_per_row + k]));
		}
	}
	BodyPose pose;
	const double vs = double(VOXEL_SIZE_M);
	pose.pos[0] = double(is.lo[0]) * vs;
	pose.pos[1] = double(is.lo[1] - drop) * vs;
	pose.pos[2] = double(is.lo[2]) * vs;
	uint32_t count = 0;
	voxelize(g, pose, ops, count);
	return true;
}

BodySet::BodySet(PhysicsWorld &world, int threads) :
		world_(world) {
	pool_ = std::make_unique<JobPool>(std::max(1, threads));
}

BodySet::~BodySet() {
	pool_.reset();  // workers post into shapes_
	walker_drop();
	for (Entry &e : entries_) {
		remove(e);
	}
}

void BodySet::add(RingSet::Detached &&d) {
	auto g = std::make_shared<BodyGrid>();
	for (int k = 0; k < 3; ++k) {
		g->dims[k] = d.shape.hi[k] - d.shape.lo[k];
	}
	g->words_per_row = d.shape.words_per_row;
	g->bits = std::move(d.shape.bits);
	g->values = std::move(d.values);
	g->voxels = d.shape.voxels;
	const size_t rows = size_t(g->dims[1]) * size_t(g->dims[2]);
	g->prefix.resize(rows);
	uint32_t n = 0;
	for (size_t r = 0; r < rows; ++r) {
		g->prefix[r] = n;
		for (uint32_t k = 0; k < g->words_per_row; ++k) {
			n += uint32_t(std::popcount(g->bits[r * g->words_per_row + k]));
		}
	}
	Entry e;
	if (density_ > 0.f) {
		e.density = density_;
	} else {
		// By material: the mean of its voxels' densities.
		double sum = 0.0;
		for (const Value v : g->values) {
			sum += double(material_density(value_material(v)));
		}
		e.density = g->values.empty() ? 2000.f : float(sum / double(g->values.size()));
	}
	e.grid = g;
	for (int k = 0; k < 3; ++k) {
		e.pose.pos[k] = double(d.shape.lo[k]) * double(VOXEL_SIZE_M);
	}
	add_entry(std::move(e));
}

void BodySet::add(Carried &&c) {
	Entry e;
	e.grid = std::move(c.grid);
	e.pose = c.pose;
	e.density = c.density;
	std::copy(c.vel, c.vel + 3, e.vel);
	std::copy(c.spin, c.spin + 3, e.spin);
	add_entry(std::move(e));
}

void BodySet::take_all(std::vector<Carried> &out) {
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	for (Entry &e : entries_) {
		Carried c;
		c.grid = e.grid;
		c.pose = e.pose;
		c.density = e.density;
		std::copy(e.vel, e.vel + 3, c.vel);
		std::copy(e.spin, e.spin + 3, c.spin);
		if (e.state == Entry::LIVE) {
			const JPH::Vec3 v = bi.GetLinearVelocity(JPH::BodyID(e.body)), w = bi.GetAngularVelocity(JPH::BodyID(e.body));
			for (int k = 0; k < 3; ++k) {
				c.vel[k] = v[k];
				c.spin[k] = w[k];
			}
		}
		remove(e);
		out.push_back(std::move(c));
	}
	entries_.clear();
	waiting_shapes_.clear();
	stats_.bodies = stats_.live = stats_.awake = 0;
	publish();
}

void BodySet::write_all(std::vector<EditOp> &ops) {
	std::vector<Carried> all;
	take_all(all);
	for (const Carried &c : all) {
		write_carried(c, ops);
	}
}

void BodySet::write_carried(const Carried &c, std::vector<EditOp> &ops) {
	uint32_t voxels = 0;
	voxelize(*c.grid, c.pose, ops, voxels);
}

void BodySet::add_entry(Entry &&e) {
	e.id = g_next_id++;
	e.order = next_order_++;
	{
		// The turned box's bounds.
		const JPH::Quat q(e.pose.rot[0], e.pose.rot[1], e.pose.rot[2], e.pose.rot[3]);
		const JPH::Vec3 half = JPH::Vec3(float(e.grid->dims[0]), float(e.grid->dims[1]), float(e.grid->dims[2])) * (0.5f * VOXEL_SIZE_M);
		const JPH::Vec3 mid = q * half;
		const JPH::Vec3 ext = (q * JPH::Vec3(half.GetX(), 0, 0)).Abs() + (q * JPH::Vec3(0, half.GetY(), 0)).Abs() + (q * JPH::Vec3(0, 0, half.GetZ())).Abs();
		for (int k = 0; k < 3; ++k) {
			e.lo[k] = e.pose.pos[k] + double(mid[k] - ext[k]);
			e.hi[k] = e.pose.pos[k] + double(mid[k] + ext[k]);
		}
	}
	e.prev = e.pose;
	e.spawn_y = e.pose.pos[1];
	entries_.push_back(e);
	stats_.added_total++;

	// The collision shape on a worker: greedy boxes per 64^3 tile of the grid.
	const uint32_t id = e.id;
	std::shared_ptr<const BodyGrid> grid = e.grid;
	const float density = e.density;
	pool_->push(0, [this, id, grid, density]() {
		const auto t0 = Clock::now();
		const float vs = VOXEL_SIZE_M;
		std::vector<VoxBox> boxes;
		std::vector<JPH::Vec3> centres, halves;
		auto occ = std::make_unique<SectorOccupancy>();
		const int32_t *dm = grid->dims;
		for (int32_t tz = 0; tz < dm[2]; tz += 64) {
			for (int32_t ty = 0; ty < dm[1]; ty += 64) {
				for (int32_t tx = 0; tx < dm[0]; tx += 64) {
					bool any = false;
					for (int z = 0; z < 64; ++z) {
						for (int y = 0; y < 64; ++y) {
							uint64_t m = 0;
							if (tz + z < dm[2] && ty + y < dm[1]) {
								const size_t row = size_t(tz + z) * size_t(dm[1]) + size_t(ty + y);
								m = grid->bits[row * grid->words_per_row + uint32_t(tx >> 6)];
							}
							occ->rows[occ_row(y, z)] = m;
							any = any || m != 0;
						}
					}
					if (!any) {
						continue;
					}
					boxes.clear();
					decompose_boxes(*occ, boxes);
					for (const VoxBox &b : boxes) {
						halves.push_back(JPH::Vec3(float(b.hi[0] - b.lo[0]), float(b.hi[1] - b.lo[1]), float(b.hi[2] - b.lo[2])) * (0.5f * vs));
						centres.push_back(JPH::Vec3(float(tx * 2 + b.lo[0] + b.hi[0]), float(ty * 2 + b.lo[1] + b.hi[1]), float(tz * 2 + b.lo[2] + b.hi[2])) * (0.5f * vs));
					}
				}
			}
		}
		auto s = std::make_unique<Shape>();
		s->id = id;
		s->boxes = int(halves.size());
		auto box = [&](size_t i) {
			JPH::BoxShape *b = new JPH::BoxShape(halves[i], BODY_CONVEX_RADIUS);
			b->SetDensity(density);
			return b;
		};
		if (halves.size() == 1) {
			JPH::RotatedTranslatedShapeSettings rts(centres[0], JPH::Quat::sIdentity(), box(0));
			JPH::ShapeSettings::ShapeResult res = rts.Create();
			if (res.IsValid()) {
				s->shape = res.Get();
			}
		} else if (halves.size() > 1) {
			JPH::StaticCompoundShapeSettings settings;
			settings.mSubShapes.reserve(halves.size());
			for (size_t i = 0; i < halves.size(); ++i) {
				settings.AddShape(centres[i], JPH::Quat::sIdentity(), box(i));
			}
			JPH::ShapeSettings::ShapeResult res = settings.Create();
			if (res.IsValid()) {
				s->shape = res.Get();
			}
		}
		s->ms = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
		std::lock_guard<std::mutex> lock(shapes_mutex_);
		shapes_.push_back(std::move(s));
	});
}

void BodySet::add_focus(TerrainCollision &tc) const {
	for (const Entry &e : entries_) {
		const double lo[3] = { e.lo[0] - FOCUS_MARGIN, e.lo[1] - FOCUS_MARGIN - FOCUS_BELOW, e.lo[2] - FOCUS_MARGIN };
		const double hi[3] = { e.hi[0] + FOCUS_MARGIN, e.hi[1] + FOCUS_MARGIN, e.hi[2] + FOCUS_MARGIN };
		tc.add_focus(lo, hi);
	}
}

namespace {
BodySet::Near near_of(uint32_t id, const BodyGrid *grid, const BodyPose &p, const double lo[3], const double hi[3]) {
	BodySet::Near n;
	n.id = id;
	n.grid = grid;
	const double x = p.rot[0], y = p.rot[1], z = p.rot[2], w = p.rot[3];
	const double m[9] = { 1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w),
		2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w),
		2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y) };
	std::copy(m, m + 9, n.inv);
	for (int k = 0; k < 3; ++k) {
		n.pos[k] = p.pos[k];
		n.lo[k] = lo[k];
		n.hi[k] = hi[k];
	}
	return n;
}
} // namespace

bool BodySet::Near::solid(const double m[3]) const {
	const double d[3] = { m[0] - pos[0], m[1] - pos[1], m[2] - pos[2] };
	int32_t c[3];
	for (int k = 0; k < 3; ++k) {
		const double g = (inv[k * 3] * d[0] + inv[k * 3 + 1] * d[1] + inv[k * 3 + 2] * d[2]) / double(VOXEL_SIZE_M);
		if (!(g >= 0.0 && g < double(grid->dims[k]))) {
			return false;
		}
		c[k] = int32_t(g);
	}
	const size_t row = size_t(c[2]) * size_t(grid->dims[1]) + size_t(c[1]);
	return (grid->bits[row * grid->words_per_row + uint32_t(c[0] >> 6)] >> (c[0] & 63)) & 1u;
}

void BodySet::near(const double lo[3], const double hi[3], std::vector<Near> &out) const {
	for (const Entry &e : entries_) {
		bool in = e.grid != nullptr;
		for (int k = 0; k < 3 && in; ++k) {
			in = e.lo[k] <= hi[k] && e.hi[k] >= lo[k];
		}
		if (in) {
			Near n = near_of(e.id, e.grid.get(), e.pose, e.lo, e.hi);
			n.mass = double(e.density) * double(e.grid->voxels) * std::pow(double(VOXEL_SIZE_M), 3.0);
			if (e.state == Entry::LIVE) {
				n.speed = double(world_.impl().system.GetBodyInterfaceNoLock().GetLinearVelocity(JPH::BodyID(e.body)).Length());
			}
			out.push_back(n);
		}
	}
}

bool BodySet::pose_of(uint32_t id, BodyPose &out) const {
	for (const Entry &e : entries_) {
		if (e.id == id) {
			out = e.pose;
			return true;
		}
	}
	return false;
}

void BodySet::push(uint32_t id, const double at[3], const double impulse[2], double speed) {
	for (const Entry &e : entries_) {
		const double size = std::hypot(impulse[0], impulse[1]);
		if (e.id != id || e.state != Entry::LIVE || size <= 0.0) {
			continue;
		}
		JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
		const JPH::BodyID body(e.body);
		const JPH::Vec3 dir(float(impulse[0] / size), 0.f, float(impulse[1] / size));
		const double mass = double(e.density) * double(e.grid->voxels) * std::pow(double(VOXEL_SIZE_M), 3.0);
		const double room = (speed - double(bi.GetLinearVelocity(body).Dot(dir))) * mass;
		if (room > 0.0) {
			bi.AddImpulse(body, (dir + JPH::Vec3(0.f, 0.33f, 0.f)) * float(std::min(size, room)), JPH::RVec3(JPH::Real(at[0]), JPH::Real(at[1]), JPH::Real(at[2])));
		}
		return;
	}
}

void BodySet::set_walker(const double centre[3], const double half[3]) {
	for (int k = 0; k < 3; ++k) {
		if (walker_.has_body && std::abs(walker_.half[k] - half[k]) > 0.005) {
			walker_drop();  // the cells' size changed underfoot: a new box
		}
	}
	for (int k = 0; k < 3; ++k) {
		walker_.centre[k] = centre[k];
		if (!walker_.has_body) {
			walker_.half[k] = half[k];
		}
	}
	walker_.on = true;
	walker_.age = 0.f;
}

void BodySet::walker_drop() {
	if (walker_.has_body) {
		JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
		const JPH::BodyID id(walker_.body);
		bi.RemoveBody(id);
		bi.DestroyBody(id);
		walker_.has_body = false;
	}
}

// The walker in the Jolt world: a kinematic box, inside its own at the sides and the feet and over it at the
// top. Its walk is stopped by voxels whose centres are in a piece, and a turned piece's corners stand out up
// to 4.3 cm past those: closer to its sides, the box would push at them with a kinematic body's endless force.
void BodySet::walker_step(float dt) {
	walker_.age += dt;
	if (walker_.age > 0.25f) {
		walker_.on = false;
	}
	if (!walker_.on || entries_.empty()) {
		walker_drop();
		return;
	}
	constexpr double SIDE = 0.06, FEET = 0.08, HEAD = 0.045;
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	const JPH::RVec3 want(JPH::Real(walker_.centre[0]), JPH::Real(walker_.centre[1] + 0.5 * (FEET + HEAD)), JPH::Real(walker_.centre[2]));
	if (!walker_.has_body) {
		const JPH::Vec3 half(float(walker_.half[0] - SIDE), float(walker_.half[1] - 0.5 * (FEET - HEAD)), float(walker_.half[2] - SIDE));
		JPH::BodyCreationSettings bcs(new JPH::BoxShape(half, BODY_CONVEX_RADIUS), want, JPH::Quat::sIdentity(), JPH::EMotionType::Kinematic, Layers::MOVING);
		bcs.mFriction = 0.1f;  // what lands on its head slides off
		const JPH::BodyID id = bi.CreateAndAddBody(bcs, JPH::EActivation::Activate);
		if (!id.IsInvalid()) {
			walker_.body = id.GetIndexAndSequenceNumber();
			walker_.has_body = true;
		}
		return;
	}
	// Moved, never given a speed: at a walk it would strike a piece of any weight up to that speed.
	bi.SetPositionAndRotationWhenChanged(JPH::BodyID(walker_.body), want, JPH::Quat::sIdentity(), JPH::EActivation::DontActivate);
}

// Any of its voxels against the walker's head or sides (a shell 4 cm out, points 5 cm apart)?
bool BodySet::touches_walker(const Entry &e) const {
	if (!walker_.on || !e.grid) {
		return false;
	}
	constexpr double OUT = 0.04, STEP = 0.05;
	double lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		lo[k] = walker_.centre[k] - walker_.half[k] - (k == 1 ? -STEP : OUT);
		hi[k] = walker_.centre[k] + walker_.half[k] + OUT;
		if (e.lo[k] > hi[k] || e.hi[k] < lo[k]) {
			return false;
		}
	}
	const Near n = near_of(e.id, e.grid.get(), e.pose, e.lo, e.hi);
	int steps[3];
	for (int k = 0; k < 3; ++k) {
		steps[k] = std::max(1, int(std::ceil((hi[k] - lo[k]) / STEP)));
	}
	for (int z = 0; z <= steps[2]; ++z) {
		for (int y = 0; y <= steps[1]; ++y) {
			for (int x = 0; x <= steps[0]; ++x) {
				if (y < steps[1] && x > 0 && x < steps[0] && z > 0 && z < steps[2]) {
					continue;  // inside, and the feet
				}
				const double p[3] = { lo[0] + (hi[0] - lo[0]) * x / steps[0], lo[1] + (hi[1] - lo[1]) * y / steps[1], lo[2] + (hi[2] - lo[2]) * z / steps[2] };
				if (n.solid(p)) {
					return true;
				}
			}
		}
	}
	return false;
}

void BodySet::remove(Entry &e) {
	if (e.in_jolt) {
		JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
		const JPH::BodyID id(e.body);
		bi.RemoveBody(id);
		bi.DestroyBody(id);
		e.in_jolt = false;
		e.state = Entry::WAITING;
	}
}

void BodySet::buoyancy(float dt) {
	stats_.in_water = 0;
	if (!water_) {
		return;
	}
	const auto t0 = Clock::now();
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	const float g = -world_.impl().system.GetGravity().GetY();
	const float vs = VOXEL_SIZE_M;
	dt = std::clamp(dt, 0.0f, 1.0f / 30.0f);
	for (Entry &e : entries_) {
		if (e.state != Entry::LIVE) {
			continue;
		}
		const JPH::BodyID id(e.body);
		// The water over a 3 x 3 grid of its bounds: the share of each ninth under the surface. The
		// body's volume is spread over its bounds as if even (a slab tips, a block rights itself).
		const double h = std::max(e.hi[1] - e.lo[1], 1e-3);
		float frac[9];
		float surf[9];
		float wet = 0.f;
		float flow[2] = { 0.f, 0.f };  // the current, by how much of each ninth is under
		double surf_sum = 0.0;
		for (int j = 0; j < 9; ++j) {
			const double x = e.lo[0] + (e.hi[0] - e.lo[0]) * (0.5 + double(j % 3)) / 3.0;
			const double z = e.lo[2] + (e.hi[2] - e.lo[2]) * (0.5 + double(j / 3)) / 3.0;
			float vel[2] = { 0.f, 0.f };
			const float y = water_(x, z, e.lo[1], e.hi[1], vel);
			surf[j] = y;
			frac[j] = std::isnan(y) ? 0.f : float(std::clamp((double(y) - e.lo[1]) / h, 0.0, 1.0));
			wet += frac[j] / 9.f;
			flow[0] += vel[0] * frac[j];
			flow[1] += vel[1] * frac[j];
			surf_sum += std::isnan(y) ? 0.0 : double(y) * frac[j];
		}
		const float was_wet = e.wet;
		e.wet = wet;
		if (wet <= 0.f) {
			continue;
		}
		flow[0] /= wet * 9.f;
		flow[1] /= wet * 9.f;
		stats_.in_water++;
		const float volume = float(e.grid ? e.grid->voxels : 0) * vs * vs * vs;
		const bool active = bi.IsActive(id);
		if (!active) {
			// Asleep: wake it only when the water around it changed (rising or falling, or its current by
			// half a metre a second), so a piece resting on a lake's floor can still sleep and be written back.
			const float dfx = flow[0] - e.flow_slept[0], dfz = flow[1] - e.flow_slept[1];
			if (std::fabs(wet - e.wet_slept) < 0.1f && dfx * dfx + dfz * dfz < 0.25f) {
				continue;
			}
			bi.ActivateBody(id);
		} else if (was_wet < 0.02f && wet >= 0.02f) {
			// It hit the water (section 16): a splash where it went in, if it fell fast enough.
			const JPH::Vec3 v0 = bi.GetLinearVelocity(id);
			if (v0.GetY() < -1.5f) {
				const double sy = surf_sum / std::max(1e-6, double(wet) * 9.0);
				const float rad = 0.5f * float(std::max(e.hi[0] - e.lo[0], e.hi[2] - e.lo[2]));
				splashes_.push_back(Splash{ 0.5 * (e.lo[0] + e.hi[0]), sy, 0.5 * (e.lo[2] + e.hi[2]), rad, -v0.GetY(), volume });
				stats_.splashes_total++;
			}
		}
		e.wet_slept = wet;
		e.flow_slept[0] = flow[0];
		e.flow_slept[1] = flow[1];
		for (int j = 0; j < 9; ++j) {
			if (frac[j] <= 0.f) {
				continue;
			}
			// Archimedes: the weight of the water this ninth displaces, at the middle of its wet part.
			const float up = WATER_DENSITY * g * volume * frac[j] / 9.f;
			const double x = e.lo[0] + (e.hi[0] - e.lo[0]) * (0.5 + double(j % 3)) / 3.0;
			const double z = e.lo[2] + (e.hi[2] - e.lo[2]) * (0.5 + double(j / 3)) / 3.0;
			const double y = e.lo[1] + 0.5 * (std::min(double(surf[j]), e.hi[1]) - e.lo[1]);
			bi.AddForce(id, JPH::Vec3(0.f, up, 0.f), JPH::RVec3(JPH::Real(x), JPH::Real(y), JPH::Real(z)));
		}
		// Drag, by how much of it is under: 1/2 rho Cd A v^2 over its mass, solved implicitly so a fast entry never overshoots; a little linear drag for slow
		// drift; and its spin.
		// Drag works on the body's motion through the water: a current (the surface's velocity, level)
		// carries it along.
		const JPH::Vec3 w(flow[0], 0.f, flow[1]);
		const JPH::Vec3 v = bi.GetLinearVelocity(id) - w;
		const float mass = std::max(e.density * volume, 1e-3f);
		// The face it moves into: its bounds projected along the velocity (a slab falling flat drags most).
		const float ex = float(e.hi[0] - e.lo[0]), ey = float(e.hi[1] - e.lo[1]), ez = float(e.hi[2] - e.lo[2]);
		const float vl = std::max(v.Length(), 1e-6f);
		const float area = (std::fabs(v.GetX()) * ey * ez + std::fabs(v.GetY()) * ex * ez + std::fabs(v.GetZ()) * ex * ey) / vl;
		const float kq = 0.5f * WATER_DENSITY * WATER_CD * area / mass * wet;
		const float keep = std::max(0.f, 1.f - dt * WATER_DRAG * wet) / (1.f + kq * v.Length() * dt);
		const float keep_spin = std::max(0.f, 1.f - dt * WATER_SPIN_DRAG * wet);
		bi.SetLinearVelocity(id, w + v * keep);
		bi.SetAngularVelocity(id, bi.GetAngularVelocity(id) * keep_spin);
	}
	stats_.water_ms_last = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
}

void BodySet::update(const TerrainCollision &tc, float dt, const WriteBack &write) {
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	// Shapes built since the last frame.
	std::vector<std::unique_ptr<Shape>> done;
	{
		std::lock_guard<std::mutex> lock(shapes_mutex_);
		done.swap(shapes_);
	}
	// A shape waits in `waiting_shapes_` (by id) until its terrain collision is current.
	for (auto &s : done) {
		stats_.boxes_last = s->boxes;
		stats_.shape_ms_last = s->ms;
		const uint32_t id = s->id;
		waiting_shapes_[id] = std::shared_ptr<Shape>(std::move(s));
	}
	for (Entry &e : entries_) {
		if (e.state == Entry::BUILDING && waiting_shapes_.count(e.id)) {
			e.state = Entry::WAITING;
		}
		if (e.state != Entry::WAITING) {
			continue;
		}
		auto it = waiting_shapes_.find(e.id);
		if (it == waiting_shapes_.end() || it->second->shape == nullptr) {
			continue;
		}
		const double lo[3] = { e.lo[0] - FOCUS_MARGIN, e.lo[1] - FOCUS_MARGIN, e.lo[2] - FOCUS_MARGIN };
		const double hi[3] = { e.hi[0] + FOCUS_MARGIN, e.hi[1] + FOCUS_MARGIN, e.hi[2] + FOCUS_MARGIN };
		if (!tc.fresh(lo, hi)) {
			continue;
		}
		JPH::BodyCreationSettings bcs(it->second->shape, JPH::RVec3(JPH::Real(e.pose.pos[0]), JPH::Real(e.pose.pos[1]), JPH::Real(e.pose.pos[2])),
				JPH::Quat(e.pose.rot[0], e.pose.rot[1], e.pose.rot[2], e.pose.rot[3]).Normalized(), JPH::EMotionType::Dynamic, Layers::MOVING);
		bcs.mLinearVelocity = JPH::Vec3(e.vel[0], e.vel[1], e.vel[2]);
		bcs.mAngularVelocity = JPH::Vec3(e.spin[0], e.spin[1], e.spin[2]);
		bcs.mFriction = 0.8f;
		bcs.mRestitution = 0.05f;
		const JPH::BodyID id = bi.CreateAndAddBody(bcs, JPH::EActivation::Activate);
		if (!id.IsInvalid()) {
			e.body = id.GetIndexAndSequenceNumber();
			e.state = Entry::LIVE;
			e.in_jolt = true;
			waiting_shapes_.erase(it);
		}
	}
	buoyancy(dt);
	walker_step(std::clamp(dt, 0.0f, 1.0f / 30.0f));
	// Step.
	const auto t0 = Clock::now();
	world_.step(std::clamp(dt, 0.0f, 1.0f / 30.0f));
	stats_.step_ms_last = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
	// Poses and bounds; drop what fell out of the world.
	int live = 0, awake = 0;
	for (Entry &e : entries_) {
		e.prev = e.pose;
		if (e.state != Entry::LIVE) {
			continue;
		}
		const JPH::BodyID id(e.body);
		JPH::RVec3 p;
		JPH::Quat q;
		bi.GetPositionAndRotation(id, p, q);
		e.pose.pos[0] = double(p.GetX());
		e.pose.pos[1] = double(p.GetY());
		e.pose.pos[2] = double(p.GetZ());
		e.pose.rot[0] = q.GetX();
		e.pose.rot[1] = q.GetY();
		e.pose.rot[2] = q.GetZ();
		e.pose.rot[3] = q.GetW();
		const JPH::AABox box = bi.GetTransformedShape(id).GetWorldSpaceBounds();
		for (int k = 0; k < 3; ++k) {
			e.lo[k] = double(box.mMin[k]);
			e.hi[k] = double(box.mMax[k]);
		}
		live++;
		awake += bi.IsActive(id) ? 1 : 0;
	}
	// Write-back (IslandPlan step 5): bodies asleep for SETTLE_FRAMES are voxelized on a worker; a
	// finished one still asleep at the same pose becomes Fill ops and leaves.
	std::vector<std::unique_ptr<Settle>> settled;
	{
		std::lock_guard<std::mutex> lock(shapes_mutex_);
		settled.swap(settles_);
	}
	std::vector<size_t> drop;
	for (auto &st : settled) {
		for (Entry &e : entries_) {
			if (e.id == st->id) {
				e.held = std::shared_ptr<Settle>(std::move(st));
				e.retry = 0;
				break;
			}
		}
	}
	int waiting_for_room = 0;
	for (size_t i = 0; i < entries_.size(); ++i) {
		Entry &e = entries_[i];
		if (!e.held) {
			continue;
		}
		const bool frozen = e.state == Entry::FROZEN;
		if (!(std::memcmp(&e.pose, &e.held->pose, sizeof(BodyPose)) == 0 && (frozen || (e.state == Entry::LIVE && e.asleep > 0)))) {
			e.held.reset();  // it woke meanwhile (a frozen one: it moved before it was frozen, below)
			e.settling = false;
			continue;
		}
		if (e.retry > 0) {
			e.retry--;
		} else if (write && write(e.held->ops)) {
			stats_.settled_total += frozen ? 0 : 1;
			stats_.evicted_total += frozen ? 1 : 0;
			stats_.settled_voxels_last = e.held->voxels;
			stats_.settle_ms_last = e.held->ms;
			drop.push_back(i);
			continue;
		} else {
			// No room in the edit log: it stays where it is, solid and drawn, until there is.
			e.retry = WRITE_RETRY_FRAMES;
			stats_.refused_total += write && !e.refused ? 1 : 0;
			e.refused = e.refused || write;
		}
		waiting_for_room += e.refused ? 1 : 0;
	}
	stats_.refused_waiting = waiting_for_room;
	// Voxelize a body where it is now, on a worker.
	auto settle = [this](Entry &e) {
		e.settling = true;
		const uint32_t id = e.id;
		const BodyPose pose = e.pose;
		std::shared_ptr<const BodyGrid> grid = e.grid;
		pool_->push(0, [this, id, pose, grid]() {
			const auto t0 = Clock::now();
			auto s = std::make_unique<Settle>();
			s->id = id;
			s->pose = pose;
			voxelize(*grid, pose, s->ops, s->voxels);
			s->ms = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
			std::lock_guard<std::mutex> lock(shapes_mutex_);
			settles_.push_back(std::move(s));
		});
	};
	for (Entry &e : entries_) {
		if (write && e.state == Entry::FROZEN && !e.settling) {
			settle(e);
		}
	}
	for (Entry &e : entries_) {
		if (!write || e.state != Entry::LIVE) {
			continue;
		}
		e.asleep = bi.IsActive(JPH::BodyID(e.body)) ? std::min(e.asleep, 0) : e.asleep + 1;
		// Not on the walker or leaning on it: it would hang in the air once the walker went on.
		const bool on_walker = touches_walker(e);
		if (on_walker) {
			e.asleep = std::min(e.asleep, 0);
		} else if (e.on_walker) {
			bi.ActivateBody(JPH::BodyID(e.body));
		}
		e.on_walker = on_walker;
		if (e.asleep >= SETTLE_FRAMES && !e.settling) {
			settle(e);
		}
	}
	const size_t settled_drops = drop.size();
	// Over the cap: the oldest go.
	for (size_t i = 0; i < entries_.size(); ++i) {
		if (entries_[i].state == Entry::LIVE && entries_[i].pose.pos[1] < entries_[i].spawn_y - DROP_BELOW) {
			if (std::find(drop.begin(), drop.end(), i) == drop.end()) {
				drop.push_back(i);
			}
		}
	}
	// Over the cap: the bodies most at rest (asleep longest), then the oldest, leave the Jolt world and
	// are written back where they are (B7: no voxels are lost). Without write-back they are dropped.
	int counted = 0;
	for (size_t i = 0; i < entries_.size(); ++i) {
		counted += entries_[i].state != Entry::FROZEN && std::find(drop.begin(), drop.end(), i) == drop.end() ? 1 : 0;
	}
	if (counted > max_bodies_) {
		std::vector<size_t> order;
		for (size_t i = 0; i < entries_.size(); ++i) {
			if (entries_[i].state == Entry::LIVE && std::find(drop.begin(), drop.end(), i) == drop.end()) {
				order.push_back(i);
			}
		}
		std::sort(order.begin(), order.end(), [&](size_t a, size_t b) {
			if (entries_[a].asleep != entries_[b].asleep) {
				return entries_[a].asleep > entries_[b].asleep;
			}
			return entries_[a].order < entries_[b].order;
		});
		int over = counted - max_bodies_;
		for (size_t i : order) {
			if (over <= 0) {
				break;
			}
			Entry &e = entries_[i];
			over--;
			if (!write) {
				drop.push_back(i);
				continue;
			}
			// Stopped where it is, still solid (what rests on it stays up) and drawn until it is written,
			// which may be a while when the log has no room. One being voxelized since before it moved is
			// voxelized again when that is done.
			bi.SetMotionType(JPH::BodyID(e.body), JPH::EMotionType::Static, JPH::EActivation::DontActivate);
			e.state = Entry::FROZEN;
			if (!e.settling) {
				settle(e);
			}
		}
	}
	stats_.dropped_total += drop.size() - settled_drops;
	for (size_t k = settled_drops; k < drop.size(); ++k) {
		stats_.dropped_voxels += entries_[drop[k]].grid->voxels;
	}
	std::sort(drop.begin(), drop.end());
	for (auto it = drop.rbegin(); it != drop.rend(); ++it) {
		remove(entries_[*it]);
		waiting_shapes_.erase(entries_[*it].id);
		entries_.erase(entries_.begin() + std::ptrdiff_t(*it));
	}
	stats_.bodies = int(entries_.size());
	stats_.live = live;
	stats_.awake = awake;
	publish();
}

void BodySet::publish() {
	std::vector<ObjectView> v;
	v.reserve(entries_.size());
	for (const Entry &e : entries_) {
		ObjectView o;
		o.id = e.id;
		o.grid = e.grid;
		o.pose = e.pose;
		o.prev = e.prev;
		v.push_back(std::move(o));
	}
	std::lock_guard<std::mutex> lock(snap_mutex_);
	snap_.swap(v);
}

void BodySet::snapshot(std::vector<ObjectView> &out) const {
	std::lock_guard<std::mutex> lock(snap_mutex_);
	out = snap_;
}

BodySet::Stats BodySet::stats() const {
	return stats_;
}

} // namespace vox
