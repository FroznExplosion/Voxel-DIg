// Engine-agnostic. NO Godot headers here.
#include "core/bodies.h"

#include <Jolt/Jolt.h>

#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Body/BodyFilter.h>
#include <Jolt/Physics/Collision/CollideShape.h>
#include <Jolt/Physics/Collision/ContactListener.h>
#include <Jolt/Physics/Collision/NarrowPhaseQuery.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/ConvexHullShape.h>
#include <Jolt/Physics/Collision/Shape/RotatedTranslatedShape.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>

#include "core/compound_collide.h"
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
constexpr float HULL_FILL = 0.7f;          // a fragment filling less of its hull (a shell, an arch) keeps its boxes
constexpr int BREAK_BOXES = 4000;           // boxes of fragments that keep them: more, and it breaks into 8 at most
constexpr int SETTLE_FRAMES = 30;          // asleep this long: written back into the world
constexpr int SHOWN_WAIT = 60;             // a written body stays drawn this long at most
constexpr int WRITE_RETRY_FRAMES = 30;     // the world had no room for it: offered again this much later
// Ids are unique over every set: the renderer keeps grids by id, and the planet has a set an area.
std::atomic<uint32_t> g_next_id{ 1 };
using Clock = std::chrono::steady_clock;
} // namespace

struct BodySet::Shape {
	uint32_t id = 0;
	JPH::RefConst<JPH::Shape> shape;
	int boxes = 0;
	float fill = 0.f;
	double ms = 0;
};

struct BodySet::Broken {
	uint32_t id = 0;
	float speed = 0.f;  // m/s they were made for
	std::vector<Fragment> parts;
	std::vector<std::unique_ptr<Shape>> shapes;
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

// Voxelize a grid at `pose` into one Fill op with all its values (none when no voxel's centre is in it).
// A level-0 world voxel is set when its centre, taken into the grid's frame, lands in a set voxel.
void voxelize(const BodyGrid &g, const BodyPose &pose, std::vector<EditOp> &ops, uint32_t &count) {
	const double vs = double(VOXEL_SIZE_M);
	const double x = pose.rot[0], y = pose.rot[1], z = pose.rot[2], w = pose.rot[3];
	const double R[3][3] = {
		{ 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w) },
		{ 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w) },
		{ 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y) },
	};
	// The world bricks each of its bricks reaches into, in level-0 voxels: a turned brick's upright box.
	const int32_t nb[3] = { g.bricks(0), g.bricks(1), g.bricks(2) };
	double half[3];
	for (int k = 0; k < 3; ++k) {
		half[k] = 0.5 * BRICK_VOX * (std::abs(R[k][0]) + std::abs(R[k][1]) + std::abs(R[k][2]));
	}
	auto reach = [&](int32_t bx, int32_t by, int32_t bz, int32_t lo[3], int32_t hi[3]) {
		const double c[3] = { (bx + 0.5) * BRICK_VOX - g.shift[0], (by + 0.5) * BRICK_VOX - g.shift[1], (bz + 0.5) * BRICK_VOX - g.shift[2] };
		for (int k = 0; k < 3; ++k) {
			const double m = pose.pos[k] / vs + R[k][0] * c[0] + R[k][1] * c[1] + R[k][2] * c[2];
			// The voxels whose centres may be in it.
			lo[k] = int32_t(std::ceil(m - half[k] - 0.5 - 1e-6)) >> 4;
			hi[k] = int32_t(std::floor(m + half[k] - 0.5 + 1e-6)) >> 4;
		}
	};
	int32_t lo[3] = { INT32_MAX, INT32_MAX, INT32_MAX }, hi[3] = { INT32_MIN, INT32_MIN, INT32_MIN };
	for (int c = 0; c < 8; ++c) {
		int32_t a[3], b[3];
		reach((c & 1) ? nb[0] - 1 : 0, (c & 2) ? nb[1] - 1 : 0, (c & 4) ? nb[2] - 1 : 0, a, b);
		for (int k = 0; k < 3; ++k) {
			lo[k] = std::min(lo[k], a[k]);
			hi[k] = std::max(hi[k], b[k]);
		}
	}
	const size_t n[3] = { size_t(hi[0] - lo[0] + 1), size_t(hi[1] - lo[1] + 1), size_t(hi[2] - lo[2] + 1) };
	std::vector<uint8_t> met(n[0] * n[1] * n[2], 0);
	for (int32_t bz = 0; bz < nb[2]; ++bz) {
		for (int32_t by = 0; by < nb[1]; ++by) {
			for (int32_t bx = 0; bx < nb[0]; ++bx) {
				if (!g.brick(bx, by, bz).rec) {
					continue;
				}
				int32_t a[3], b[3];
				reach(bx, by, bz, a, b);
				for (int32_t i = a[0]; i <= b[0]; ++i) {
					for (int32_t j = a[1]; j <= b[1]; ++j) {
						for (int32_t k = a[2]; k <= b[2]; ++k) {
							met[(size_t(i - lo[0]) * n[1] + size_t(j - lo[1])) * n[2] + size_t(k - lo[2])] = 1;
						}
					}
				}
			}
		}
	}
	std::vector<Value> dense(BRICK_VOXELS);
	uint32_t words[BRICK_VOXELS / 32];
	DeltaWriter out;
	int32_t at[3] = { -1, -1, -1 };  // the grid's brick looked in last
	EditDelta::Brick from;
	for (int32_t bx = lo[0]; bx <= hi[0]; ++bx) {
		for (int32_t by = lo[1]; by <= hi[1]; ++by) {
			for (int32_t bz = lo[2]; bz <= hi[2]; ++bz) {
				if (!met[(size_t(bx - lo[0]) * n[1] + size_t(by - lo[1])) * n[2] + size_t(bz - lo[2])]) {
					continue;
				}
				std::fill(words, words + BRICK_VOXELS / 32, 0u);
				uint32_t any = 0;
				for (int row = 0; row < BRICK_VOX * BRICK_VOX; ++row) {
					// The row's first centre relative to the grid corner, into the grid frame (R^T), in voxels of its bricks.
					const double d[3] = { (bx * 16 + 0.5) * vs - pose.pos[0], (by * 16 + (row & 15) + 0.5) * vs - pose.pos[1], (bz * 16 + (row >> 4) + 0.5) * vs - pose.pos[2] };
					double l[3];
					for (int k = 0; k < 3; ++k) {
						l[k] = (R[0][k] * d[0] + R[1][k] * d[1] + R[2][k] * d[2]) / vs;
					}
					uint32_t bits = 0;
					for (int i = 0; i < BRICK_VOX; ++i) {
						const int32_t gx = int32_t(std::floor(l[0] + i * R[0][0])), gy = int32_t(std::floor(l[1] + i * R[0][1])), gz = int32_t(std::floor(l[2] + i * R[0][2]));
						if (gx < 0 || gy < 0 || gz < 0 || gx >= g.dims[0] || gy >= g.dims[1] || gz >= g.dims[2]) {
							continue;
						}
						const int32_t cx = gx + g.shift[0], cy = gy + g.shift[1], cz = gz + g.shift[2];
						if ((cx >> 4) != at[0] || (cy >> 4) != at[1] || (cz >> 4) != at[2]) {
							at[0] = cx >> 4;
							at[1] = cy >> 4;
							at[2] = cz >> 4;
							from = g.brick(at[0], at[1], at[2]);
						}
						if (from.rec && from.get(uint32_t(dense_index(cx & 15, cy & 15, cz & 15)), dense[size_t(row * BRICK_VOX + i)])) {
							bits |= 1u << i;
						}
					}
					words[row >> 1] |= bits << ((row & 1) * 16);
					any |= bits;
				}
				if (any) {
					out.add(bx, by, bz, words, dense.data());
				}
			}
		}
	}
	count = uint32_t(out.voxels());
	if (count > 0) {
		ops.push_back(out.finish(EditMode::Fill));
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
	// At its landing place, not turned: voxelize gives the Fill op.
	BodyPose pose;
	const double vs = double(VOXEL_SIZE_M);
	pose.pos[0] = double(is.lo[0]) * vs;
	pose.pos[1] = double(is.lo[1] - drop) * vs;
	pose.pos[2] = double(is.lo[2]) * vs;
	uint32_t count = 0;
	voxelize(*d.grid, pose, ops, count);
	return true;
}

// Called on Jolt's threads, within the step.
struct BodySet::Listener final : JPH::ContactListener {
	struct Hit {
		uint32_t body;
		JPH::RVec3 at;
		float closing;
	};
	std::mutex mutex;
	std::vector<Hit> hits;
	void OnContactAdded(const JPH::Body &a, const JPH::Body &b, const JPH::ContactManifold &m, JPH::ContactSettings &) override {
		JPH::RVec3 p = JPH::RVec3::sZero();
		const JPH::uint n = m.mRelativeContactPointsOn1.size();
		for (JPH::uint i = 0; i < n; ++i) {
			p += m.GetWorldSpaceContactPointOn1(i) / float(n);
		}
		const float closing = (a.GetPointVelocity(p) - b.GetPointVelocity(p)).Dot(m.mWorldSpaceNormal);
		if (closing < IMPACT_MIN) {
			return;
		}
		std::lock_guard<std::mutex> lock(mutex);
		for (const JPH::Body *o : { &a, &b }) {
			if (o->IsDynamic()) {
				hits.push_back(Hit{ o->GetID().GetIndexAndSequenceNumber(), p, closing });
			}
		}
	}
};

void BodySet::record_impacts(bool on) {
	world_.impl().system.SetContactListener(nullptr);
	listener_.reset();
	if (on) {
		listener_ = std::make_unique<Listener>();
		world_.impl().system.SetContactListener(listener_.get());
	}
}

namespace {
// Fall and spin, J.
double kinetic(const JPH::Body &b) {
	const JPH::MotionProperties *mp = b.GetMotionProperties();
	const JPH::Vec3 w = (b.GetRotation() * mp->GetInertiaRotation()).Conjugated() * b.GetAngularVelocity(), inv = mp->GetInverseInertiaDiagonal();
	double e = 0.5 * double(b.GetLinearVelocity().LengthSq()) / double(mp->GetInverseMass());
	for (int k = 0; k < 3; ++k) {
		e += inv[k] > 0.f ? 0.5 * double(w[k]) * double(w[k]) / double(inv[k]) : 0.0;
	}
	return e;
}
} // namespace

// Never over the voxels or the breaks that are left to it (Docs/BreakPlan.md).
bool BodySet::may_break(const Entry &e) {
	return e.grid && e.grid->voxels >= BREAK_VOXELS && (e.grid->breaks == 0 || (e.grid->breaks == 1 && e.grid->voxels >= BREAK_AGAIN));
}

void BodySet::prepared_grids(std::vector<std::shared_ptr<const BodyGrid>> &out) const {
	for (const Entry &e : entries_) {
		for (size_t i = 0; e.broken && i < e.broken->parts.size(); ++i) {
			out.push_back(e.broken->parts[i].grid);
		}
	}
}

void BodySet::drop_prepared() {
	for (Entry &e : entries_) {
		e.broken.reset();
	}
}

// Fragments for what falls fast, on a worker: made for a hit half as fast again, and once more when it is faster than that.
void BodySet::prepare_breaks(const std::vector<Before> &before) {
	std::vector<std::shared_ptr<Broken>> done;
	{
		std::lock_guard<std::mutex> lock(shapes_mutex_);
		done.swap(brokens_);
	}
	for (std::shared_ptr<Broken> &b : done) {
		stats_.break_ms_last = b->ms;
		for (Entry &e : entries_) {
			if (e.id == b->id) {
				e.breaking = false;
				if (b->parts.size() > 1) {
					e.broken = std::move(b);  // (the ones before are drawn no more than these yet: they go)
				}
				break;
			}
		}
	}
	int falling = 0;
	for (const Entry &e : entries_) {
		falling += e.breaking || e.broken ? 1 : 0;
	}
	stats_.preparing = falling;
	const JPH::PhysicsSystem &sys = world_.impl().system;
	for (const Before &x : before) {
		const auto it = std::find_if(entries_.begin(), entries_.end(), [&x](const Entry &e) { return e.id == x.id; });
		if (it == entries_.end() || it->state != Entry::LIVE || !may_break(*it)) {
			continue;
		}
		Entry &e = *it;
		const JPH::Body *b = sys.GetBodyLockInterfaceNoLock().TryGetBody(JPH::BodyID(e.body));
		const double mass = 1.0 / double(b->GetMotionProperties()->GetInverseMass());
		const float speed = float(std::sqrt(2.0 * kinetic(*b) / mass));
		if (speed < 0.5f * BREAK_READY && e.hit_age < 0.f && !e.breaking && e.broken_for > 0.f) {
			e.broken.reset();  // it came to rest whole, or nearly: their room is for others
			e.broken_for = 0.f;
			continue;
		}
		// 6 for a hit worth 5 m/s, 16 for 10, 24 from 14 on.
		const auto chunks = [](float v) { return std::clamp(int(std::lround(6.f + 2.f * (v - 5.f))), 6, 24); };
		if (e.breaking || speed < BREAK_READY || speed <= e.broken_for || (e.broken && chunks(e.broken_for) == 24)) {
			continue;
		}
		const int others = std::max(1, falling + (e.broken ? 0 : 1));
		BreakPattern p;
		p.most = room() / others + 1;
		p.chunks = std::min({ chunks(1.5f * speed), p.most, int(e.grid->voxels / 100000u) });
		if (p.chunks < 2) {
			continue;
		}
		p.salt = e.id;
		// Where it will hit: the corner of its box that comes down first, were the ground a metre under the lowest.
		const JPH::RVec3 com = b->GetCenterOfMassPosition();
		const JPH::Quat q = b->GetRotation();
		double soonest = 1e30;
		for (int c = 0; c < 8; ++c) {
			float at[3];
			for (int k = 0; k < 3; ++k) {
				at[k] = ((c >> k) & 1) ? float(e.grid->dims[k]) : 0.f;
			}
			const JPH::RVec3 w = JPH::RVec3(JPH::Real(e.pose.pos[0]), JPH::Real(e.pose.pos[1]), JPH::Real(e.pose.pos[2])) + q * (JPH::Vec3(at[0], at[1], at[2]) * VOXEL_SIZE_M);
			const float down = -(b->GetLinearVelocity() + b->GetAngularVelocity().Cross(JPH::Vec3(w - com))).GetY();
			const double t = (double(w.GetY()) - e.lo[1] + 1.0) / double(std::max(down, 0.1f));
			if (t < soonest) {
				soonest = t;
				for (int k = 0; k < 3; ++k) {
					p.at[k] = 0.1f * float(e.grid->dims[k]) + 0.8f * at[k];
				}
			}
		}
		falling += e.broken ? 0 : 1;
		e.breaking = true;
		e.broken_for = 1.5f * speed;
		const uint32_t id = e.id;
		const float to = e.broken_for;
		const std::shared_ptr<const BodyGrid> grid = e.grid;
		const float scale = e.density / std::max(1.f, grid->density);  // a density set by hand (set_density)
		break_pool_->push(0, [this, id, to, grid, p, scale]() {
			const auto t0 = Clock::now();
			auto b = std::make_shared<Broken>();
			b->id = id;
			b->speed = to;
			auto make = [&](const BreakPattern &with) {
				b->parts.clear();
				b->shapes.clear();
				break_grid(*grid, with, b->parts);
				int boxes = 0;
				for (const Fragment &f : b->parts) {
					b->shapes.push_back(make_shape(0, *f.grid, f.grid->density * scale));
					boxes += b->shapes.back()->fill > 0.f ? 0 : b->shapes.back()->boxes;
				}
				return boxes;
			};
			// Those that are not nearly convex collide by their boxes: many of them lying on one another are slow.
			if (make(p) > BREAK_BOXES && p.chunks > 8) {
				BreakPattern few = p;
				few.chunks = few.most = 8;
				make(few);
			}
			b->ms = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
			std::lock_guard<std::mutex> lock(shapes_mutex_);
			brokens_.push_back(std::move(b));
		});
	}
}

// What this step stopped hard enough breaks.
void BodySet::hits(const std::vector<Before> &before, float dt) {
	for (size_t i = 0; i < entries_.size(); ++i) {
		Entry &e = entries_[i];
		if (e.hit_age < 0.f) {
			continue;
		}
		e.hit_age += dt;
		const uint64_t no_room = stats_.unbroken_room;
		if (e.state == Entry::LIVE && break_entry(i, nullptr)) {
			stats_.broken_late++;
			--i;
		} else if (stats_.unbroken_room > no_room) {
			e.hit_age = -1.f;
		} else if (e.hit_age > BREAK_LATE || (!e.breaking && !e.broken)) {
			stats_.unbroken_unready++;
			stats_.unbroken_pool += e.broken && drawn_ && std::any_of(e.broken->parts.begin(), e.broken->parts.end(), [](const Fragment &f) { return f.grid->gpu.load() == BodyGrid::NO_ROOM; }) ? 1 : 0;
			e.hit_age = -1.f;
		}
	}
	for (const Before &x : before) {
		const auto it = std::find_if(entries_.begin(), entries_.end(), [&x](const Entry &e) { return e.id == x.id; });
		if (it == entries_.end() || it->state != Entry::LIVE || !may_break(*it) || it->hit_age >= 0.f) {
			continue;
		}
		const JPH::Body *b = static_cast<const JPH::Body *>(x.body);
		const double lost = 2.0 * (x.energy - kinetic(*b)) * double(b->GetMotionProperties()->GetInverseMass());
		if (lost < double(BREAK_AT) * double(BREAK_AT)) {
			continue;
		}
		const uint64_t no_room = stats_.unbroken_room;
		if (!break_entry(size_t(it - entries_.begin()), &x) && stats_.unbroken_room == no_room) {
			if (it->breaking || it->broken) {
				it->hit_age = 0.f;  // a few frames more
			} else {
				stats_.unbroken_unready++;
			}
		}
	}
}

// Its fragments in its place: where they are in it, with BREAK_KEEP of the speed they had in it before the hit (`before`
// null: some frames later, with the speed it has). False: not ready, or no room.
bool BodySet::break_entry(size_t i, const Before *before) {
	const std::shared_ptr<Broken> broken = entries_[i].broken;
	if (!broken) {
		return false;
	}
	for (size_t k = 0; k < broken->parts.size(); ++k) {
		if (!broken->shapes[k]->shape || (drawn_ && broken->parts[k].grid->gpu.load() != BodyGrid::DRAWABLE)) {
			return false;
		}
	}
	if (int(broken->parts.size()) - 1 > max_bodies_ - int(entries_.size())) {
		stats_.unbroken_room++;
		entries_[i].broken.reset();
		return false;
	}
	const auto t0 = Clock::now();
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	Entry old = entries_[i];
	const JPH::BodyID was(old.body);
	const JPH::RVec3 com = bi.GetCenterOfMassPosition(was);
	const JPH::Vec3 v = before ? JPH::Vec3(before->v[0], before->v[1], before->v[2]) * BREAK_KEEP : bi.GetLinearVelocity(was);
	const JPH::Vec3 w = before ? JPH::Vec3(before->w[0], before->w[1], before->w[2]) * BREAK_KEEP : bi.GetAngularVelocity(was);
	const JPH::Vec3 fall = before ? JPH::Vec3(before->v[0], before->v[1], before->v[2]) : JPH::Vec3::sZero();
	const JPH::Vec3 along = fall.NormalizedOr(JPH::Vec3::sZero());
	remove(entries_[i]);
	entries_.erase(entries_.begin() + std::ptrdiff_t(i));
	const auto place = [](const BodyPose &p, const double at[3], double out[3]) {
		const JPH::Vec3 r = JPH::Quat(p.rot[0], p.rot[1], p.rot[2], p.rot[3]) * (JPH::Vec3(float(at[0]), float(at[1]), float(at[2])) * VOXEL_SIZE_M);
		for (int k = 0; k < 3; ++k) {
			out[k] = p.pos[k] + double(r[k]);
		}
	};
	const auto arm_of = [&](const Fragment &f) {
		double mid[3];
		place(old.pose, f.mid, mid);
		return JPH::Vec3(JPH::RVec3(JPH::Real(mid[0]), JPH::Real(mid[1]), JPH::Real(mid[2])) - com);
	};
	float widest = 0.01f;  // m
	for (const Fragment &f : broken->parts) {
		const JPH::Vec3 arm = arm_of(f);
		widest = std::max(widest, (arm - along * arm.Dot(along)).Length());
	}
	for (size_t k = 0; k < broken->parts.size(); ++k) {
		const Fragment &f = broken->parts[k];
		const Shape &s = *broken->shapes[k];
		Entry e;
		e.id = g_next_id++;
		e.order = next_order_++;
		e.grid = f.grid;
		e.density = f.grid->density * old.density / std::max(1.f, old.grid->density);
		e.pose = old.pose;
		e.prev = old.prev;
		const double lo[3] = { double(f.lo[0]), double(f.lo[1]), double(f.lo[2]) };
		place(old.pose, lo, e.pose.pos);
		place(old.prev, lo, e.prev.pos);
		const JPH::Vec3 arm = arm_of(f);
		const JPH::Vec3 fv = v + w.Cross(arm) + (arm - along * arm.Dot(along)) * (std::min(BREAK_OUT * fall.Length(), BREAK_OUT_MOST) / widest);
		for (int a = 0; a < 3; ++a) {
			e.vel[a] = fv[a];
			e.spin[a] = w[a];
		}
		e.spawn_y = old.spawn_y;
		e.came = old.came;
		e.wet = old.wet;
		e.state = Entry::WAITING;
		start_body(e, s.shape.GetPtr());
		stats_.boxes_last = s.boxes;
		stats_.hulls_total += s.fill > 0.f ? 1 : 0;
		stats_.fragments_total++;
		entries_.push_back(std::move(e));
	}
	stats_.broken_total++;
	stats_.swap_ms_last = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
	return true;
}

// Into the Jolt world where it is, with its speed. False when that has no room.
bool BodySet::start_body(Entry &e, const JPH::Shape *shape) {
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	JPH::BodyCreationSettings bcs(shape, JPH::RVec3(JPH::Real(e.pose.pos[0]), JPH::Real(e.pose.pos[1]), JPH::Real(e.pose.pos[2])),
			JPH::Quat(e.pose.rot[0], e.pose.rot[1], e.pose.rot[2], e.pose.rot[3]).Normalized(), JPH::EMotionType::Dynamic, Layers::MOVING);
	bcs.mLinearVelocity = JPH::Vec3(e.vel[0], e.vel[1], e.vel[2]);
	bcs.mAngularVelocity = JPH::Vec3(e.spin[0], e.spin[1], e.spin[2]);
	bcs.mFriction = 0.8f;
	bcs.mRestitution = 0.05f;
	if (space_) {
		bcs.mLinearDamping = bcs.mAngularDamping = 0.f;
		bcs.mAllowSleeping = false;
	}
	const JPH::BodyID id = bi.CreateAndAddBody(bcs, JPH::EActivation::Activate);
	if (id.IsInvalid()) {
		return false;
	}
	e.body = id.GetIndexAndSequenceNumber();
	e.state = Entry::LIVE;
	e.in_jolt = true;
	const JPH::AABox box = bi.GetTransformedShape(id).GetWorldSpaceBounds();
	for (int k = 0; k < 3; ++k) {
		e.lo[k] = double(box.mMin[k]);
		e.hi[k] = double(box.mMax[k]);
	}
	return true;
}

BodySet::BodySet(PhysicsWorld &world, int threads) :
		world_(world) {
	pool_ = std::make_unique<JobPool>(std::max(1, threads));
	settle_pool_ = std::make_unique<JobPool>(1);
	break_pool_ = std::make_unique<JobPool>(1);
}

BodySet::~BodySet() {
	pool_.reset();  // workers post into shapes_ and settles_
	settle_pool_.reset();
	break_pool_.reset();
	record_impacts(false);
	walker_drop();
	for (Entry &e : entries_) {
		remove(e);
	}
}

void BodySet::add(RingSet::Detached &&d) {
	Entry e;
	e.grid = std::move(d.grid);
	e.density = density_ > 0.f ? density_ : e.grid->density;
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

BodySet::Carried BodySet::carried(const Entry &e) const {
	Carried c;
	c.grid = e.grid;
	c.pose = e.pose;
	c.density = e.density;
	std::copy(e.vel, e.vel + 3, c.vel);
	std::copy(e.spin, e.spin + 3, c.spin);
	if (e.state == Entry::LIVE) {
		const JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
		const JPH::Vec3 v = bi.GetLinearVelocity(JPH::BodyID(e.body)), w = bi.GetAngularVelocity(JPH::BodyID(e.body));
		for (int k = 0; k < 3; ++k) {
			c.vel[k] = v[k];
			c.spin[k] = w[k];
		}
	}
	return c;
}

void BodySet::copy_all(std::vector<Carried> &out) const {
	for (const Entry &e : entries_) {
		if (e.state != Entry::WRITTEN) {
			out.push_back(carried(e));
		}
	}
}

void BodySet::take_all(std::vector<Carried> &out) {
	for (Entry &e : entries_) {
		if (e.state != Entry::WRITTEN) {
			out.push_back(carried(e));
		}
		remove(e);
	}
	entries_.clear();
	waiting_shapes_.clear();
	stats_.bodies = stats_.live = stats_.awake = 0;
	publish();
}

bool BodySet::take_any(uint32_t id, Carried &out) {
	for (size_t i = 0; i < entries_.size(); ++i) {
		if (entries_[i].id == id) {
			out = carried(entries_[i]);
			remove(entries_[i]);
			waiting_shapes_.erase(id);
			entries_.erase(entries_.begin() + std::ptrdiff_t(i));
			publish();
			return true;
		}
	}
	return false;
}

void BodySet::copy_named(std::vector<std::pair<uint32_t, Carried>> &out) const {
	for (const Entry &e : entries_) {
		out.emplace_back(e.id, carried(e));
	}
}

bool BodySet::take_one(uint32_t id, Carried &out, double com[3]) {
	for (size_t i = 0; i < entries_.size(); ++i) {
		Entry &e = entries_[i];
		if (e.id != id || e.state != Entry::LIVE) {
			continue;
		}
		out = carried(e);
		const JPH::RVec3 c = world_.impl().system.GetBodyInterfaceNoLock().GetCenterOfMassPosition(JPH::BodyID(e.body));
		for (int k = 0; k < 3; ++k) {
			com[k] = double(c[k]);
		}
		remove(e);
		entries_.erase(entries_.begin() + std::ptrdiff_t(i));
		return true;
	}
	return false;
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

// The collision shape, on a worker: greedy boxes per 64^3 tile of the grid, or a fragment's hull.
std::unique_ptr<BodySet::Shape> BodySet::make_shape(uint32_t id, const BodyGrid &grid, float density) {
	const auto t0 = Clock::now();
	const float vs = VOXEL_SIZE_M;
	std::vector<VoxBox> boxes;
	std::vector<JPH::Vec3> centres, halves;
	auto occ = std::make_unique<SectorOccupancy>();
	const int32_t *dm = grid.dims;
	for (int32_t tz = 0; tz < dm[2]; tz += 64) {
		for (int32_t ty = 0; ty < dm[1]; ty += 64) {
			for (int32_t tx = 0; tx < dm[0]; tx += 64) {
				if (!grid.tile(tx, ty, tz, *occ)) {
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
	if (grid.breaks > 0 && halves.size() > 1) {
		// Its hull (boxes on a slanted break are stairs of thousands: two such faces took 50 to 1,000 ms a step, hulls
		// 6 to 20, Docs/BreakPlan.md), from its farthest corners along 160 directions spread over the sphere.
		JPH::Array<JPH::Vec3> pts;
		for (int i = 0; i < 160; ++i) {
			const float y = 1.f - 2.f * (float(i) + 0.5f) / 160.f, r = std::sqrt(1.f - y * y), a = 2.39996323f * float(i);
			const JPH::Vec3 d(r * std::cos(a), y, r * std::sin(a)), ad = d.Abs();
			float most = -1e30f;
			size_t at = 0;
			for (size_t k = 0; k < halves.size(); ++k) {
				const float v = centres[k].Dot(d) + halves[k].Dot(ad);
				if (v > most) {
					most = v;
					at = k;
				}
			}
			pts.push_back(centres[at] + halves[at] * d.GetSign());
		}
		JPH::ConvexHullShapeSettings hs(pts, BODY_CONVEX_RADIUS);
		JPH::ShapeSettings::ShapeResult res = hs.Create();
		const float volume = float(grid.voxels) * vs * vs * vs;
		if (res.IsValid() && volume >= HULL_FILL * res.Get()->GetVolume()) {
			s->fill = volume / res.Get()->GetVolume();
			static_cast<JPH::ConvexShape *>(res.Get().GetPtr())->SetDensity(density * s->fill);
			s->shape = res.Get();
		}
	}
	if (s->shape) {
		// (the hull)
	} else if (halves.size() == 1) {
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
	return s;
}

// In space a body whose shape is still being made goes on as it went, about its middle. (Held still, a rock dug into all the time, new after each dig,
// lost a third of its turning, and went on with a jerk when the digging ended.)
void BodySet::drift(Entry &e, float dt) {
	const JPH::Quat q(e.pose.rot[0], e.pose.rot[1], e.pose.rot[2], e.pose.rot[3]);
	double m[3];
	e.grid->middle(m);
	const JPH::Vec3 mid = JPH::Vec3(float(m[0]), float(m[1]), float(m[2])) * VOXEL_SIZE_M, w(e.spin[0], e.spin[1], e.spin[2]);
	const float a = w.Length() * dt;
	const JPH::Quat to = a > 1e-9f ? (JPH::Quat::sRotation(w.Normalized(), a) * q).Normalized() : q;
	const JPH::Vec3 was = q * mid, now = to * mid;
	for (int k = 0; k < 3; ++k) {
		e.pose.pos[k] += double(was[k]) - double(now[k]) + double(e.vel[k]) * double(dt);
		e.pose.rot[k] = to.GetXYZW()[k];
	}
	e.pose.rot[3] = to.GetW();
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
	e.came = Clock::now();
	entries_.push_back(e);
	stats_.added_total++;

	const uint32_t id = e.id;
	std::shared_ptr<const BodyGrid> grid = e.grid;
	const float density = e.density;
	pool_->push(0, [this, id, grid, density]() {
		std::unique_ptr<Shape> s = make_shape(id, *grid, density);
		std::lock_guard<std::mutex> lock(shapes_mutex_);
		shapes_.push_back(std::move(s));
	});
}

namespace {
// What a shape meets, in no order.
struct SumHits final : JPH::CollideShapeCollector {
	BodySet::Contacts c;
	void AddHit(const JPH::CollideShapeResult &r) override {
		c.hits++;
		c.deepest = std::max(c.deepest, r.mPenetrationDepth);
		c.which += (uint64_t(r.mSubShapeID1.GetValue()) * 0x9E3779B97F4A7C15ull) ^ (uint64_t(r.mSubShapeID2.GetValue()) * 0xC2B2AE3D27D4EB4Full) ^ r.mBodyID2.GetIndexAndSequenceNumber();
	}
};
} // namespace

BodySet::Contacts BodySet::debug_contacts(bool jolt) {
	Contacts all;
	JPH::PhysicsSystem &sys = world_.impl().system;
	JPH::CollideShapeSettings cs;
	cs.mMaxSeparationDistance = sys.GetPhysicsSettings().mSpeculativeContactDistance;
	set_compound_turned(!jolt);
	for (const Entry &e : entries_) {
		if (e.state != Entry::LIVE) {
			continue;
		}
		const JPH::BodyID self(e.body);
		const JPH::TransformedShape ts = sys.GetBodyInterfaceNoLock().GetTransformedShape(self);
		double ms = 1e9;
		SumHits hits;
		for (int k = 0; k < 3; ++k) {
			hits = SumHits();
			const auto t0 = Clock::now();
			sys.GetNarrowPhaseQueryNoLock().CollideShape(ts.mShape, ts.GetShapeScale(), ts.GetCenterOfMassTransform(), cs, JPH::RVec3::sZero(), hits, {}, {}, JPH::IgnoreSingleBodyFilter(self));
			ms = std::min(ms, std::chrono::duration<double, std::milli>(Clock::now() - t0).count());
		}
		all.ms += ms;
		all.hits += hits.c.hits;
		all.deepest = std::max(all.deepest, hits.c.deepest);
		all.which += hits.c.which;
	}
	set_compound_turned(true);
	return all;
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
	Value v;
	return grid->get(c[0], c[1], c[2], v);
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
		const JPH::RefConst<JPH::Shape> shape = bi.GetShape(id);
		bi.RemoveBody(id);
		bi.DestroyBody(id);
		if (pool_) {
			pool_->push(JobPool::PRIORITIES - 1, [shape]() {});  // its thousands of boxes are freed there
		}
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

void BodySet::update(const TerrainCollision &tc, float dt, const WriteBack &write, const Shown &shown) {
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	const bool all_shown = !shown || shown();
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
		stats_.hulls_total += s->fill > 0.f ? 1 : 0;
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
		if ((!all_shown && e.ready++ < SHOWN_WAIT) || (!space_ && !tc.fresh(lo, hi))) {
			continue;
		}
		if (start_body(e, it->second->shape.GetPtr())) {
			stats_.start_ms_last = std::chrono::duration<double, std::milli>(Clock::now() - e.came).count();
			waiting_shapes_.erase(it);
		}
	}
	buoyancy(dt);
	walker_step(std::clamp(dt, 0.0f, 1.0f / 30.0f));
	// Step.
	std::vector<Before> before;
	steps_++;
	if (listener_ || breaking_) {
		for (const Entry &e : entries_) {
			if (e.state != Entry::LIVE || !(listener_ || may_break(e))) {
				continue;
			}
			const JPH::Body *b = world_.impl().system.GetBodyLockInterfaceNoLock().TryGetBody(JPH::BodyID(e.body));
			if (b && b->IsActive()) {
				Before x{ b, e.id, kinetic(*b), {}, {} };
				for (int k = 0; k < 3; ++k) {
					x.v[k] = b->GetLinearVelocity()[k];
					x.w[k] = b->GetAngularVelocity()[k];
				}
				before.push_back(x);
			}
		}
	}
	const auto t0 = Clock::now();
	world_.step(std::clamp(dt, 0.0f, 1.0f / 30.0f));
	stats_.step_ms_last = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
	for (const Before &x : before) {
		if (!listener_) {
			break;
		}
		const JPH::Body &body = *static_cast<const JPH::Body *>(x.body);
		Impact m;
		m.id = x.id;
		m.step = steps_;
		m.mass = 1.0 / double(body.GetMotionProperties()->GetInverseMass());
		m.had = x.energy;
		m.lost = x.energy - kinetic(body);
		m.dv = (body.GetLinearVelocity() - JPH::Vec3(x.v[0], x.v[1], x.v[2])).Length();
		m.dspin = (body.GetAngularVelocity() - JPH::Vec3(x.w[0], x.w[1], x.w[2])).Length();
		std::copy(x.v, x.v + 3, m.vel);
		std::copy(x.w, x.w + 3, m.spin);
		double sum = 0.0;
		for (const Listener::Hit &h : listener_->hits) {
			if (h.body != body.GetID().GetIndexAndSequenceNumber()) {
				continue;
			}
			for (int k = 0; k < 3; ++k) {
				const double p = double(h.at[k]);
				m.at[k] += p * h.closing;
				m.lo[k] = m.contacts ? std::min(m.lo[k], p) : p;
				m.hi[k] = m.contacts ? std::max(m.hi[k], p) : p;
			}
			sum += h.closing;
			m.closing = std::max(m.closing, h.closing);
			m.contacts++;
		}
		if (m.contacts) {
			for (double &p : m.at) {
				p /= sum;
			}
			impacts_.push_back(m);
		}
	}
	if (listener_) {
		listener_->hits.clear();
	}
	// Poses and bounds; drop what fell out of the world.
	int live = 0, awake = 0;
	for (Entry &e : entries_) {
		e.prev = e.pose;
		if (e.state != Entry::LIVE) {
			if (space_ && (e.state == Entry::BUILDING || e.state == Entry::WAITING)) {
				drift(e, std::clamp(dt, 0.0f, 1.0f / 30.0f));
			}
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
	if (breaking_) {
		hits(before, std::clamp(dt, 0.0f, 1.0f / 30.0f));
		prepare_breaks(before);
	}
	// Write-back (IslandPlan step 5): bodies asleep for SETTLE_FRAMES are voxelized on a worker; a
	// finished one still asleep at the same pose becomes a Fill op and leaves.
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
	// Written ones go once the world has them, in the picture and solid.
	for (size_t i = 0; i < entries_.size(); ++i) {
		Entry &e = entries_[i];
		if (e.state == Entry::WRITTEN && ++e.written > 1 && ((all_shown && tc.fresh(e.lo, e.hi)) || e.written > SHOWN_WAIT)) {
			drop.push_back(i);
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
			e.held.reset();
			if (!shown) {
				drop.push_back(i);
				continue;
			}
			if (!frozen) {
				bi.SetMotionType(JPH::BodyID(e.body), JPH::EMotionType::Static, JPH::EActivation::DontActivate);
			}
			e.state = Entry::WRITTEN;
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
		settle_pool_->push(0, [this, id, pose, grid]() {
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
		if (!space_ && entries_[i].state == Entry::LIVE && entries_[i].pose.pos[1] < entries_[i].spawn_y - DROP_BELOW) {
			if (std::find(drop.begin(), drop.end(), i) == drop.end()) {
				drop.push_back(i);
			}
		}
	}
	// Over the cap: the bodies most at rest (asleep longest), then the oldest, leave the Jolt world and
	// are written back where they are (B7: no voxels are lost). Without write-back they are dropped.
	int counted = 0;
	for (size_t i = 0; i < entries_.size(); ++i) {
		counted += entries_[i].state != Entry::FROZEN && entries_[i].state != Entry::WRITTEN && std::find(drop.begin(), drop.end(), i) == drop.end() ? 1 : 0;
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
