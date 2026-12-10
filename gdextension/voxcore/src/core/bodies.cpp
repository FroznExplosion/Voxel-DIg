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
#include <bit>
#include <chrono>

namespace vox {

namespace {
constexpr float BODY_DENSITY = 2000.0f;    // kg/m^3: rock and earth
constexpr float BODY_CONVEX_RADIUS = 0.01f;
constexpr double FOCUS_MARGIN = 0.5;       // m of terrain collision around a body
constexpr double DROP_BELOW = 200.0;       // m under where it was cut: fell out of the world
using Clock = std::chrono::steady_clock;
} // namespace

struct BodySet::Shape {
	uint32_t id = 0;
	JPH::RefConst<JPH::Shape> shape;
	int boxes = 0;
	double ms = 0;
};

BodySet::BodySet(PhysicsWorld &world, int threads) :
		world_(world) {
	pool_ = std::make_unique<JobPool>(std::max(1, threads));
}

BodySet::~BodySet() {
	pool_.reset();  // workers post into shapes_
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
	e.id = next_id_++;
	e.order = next_order_++;
	e.grid = g;
	const double vs = double(VOXEL_SIZE_M);
	for (int k = 0; k < 3; ++k) {
		e.pose.pos[k] = double(d.shape.lo[k]) * vs;
		e.lo[k] = e.pose.pos[k];
		e.hi[k] = double(d.shape.hi[k]) * vs;
	}
	e.prev = e.pose;
	e.spawn_y = e.pose.pos[1];
	entries_.push_back(e);
	stats_.added_total++;

	// The collision shape on a worker: greedy boxes per 64^3 tile of the grid.
	const uint32_t id = e.id;
	std::shared_ptr<const BodyGrid> grid = g;
	pool_->push(0, [this, id, grid]() {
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
			b->SetDensity(BODY_DENSITY);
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
		const double lo[3] = { e.lo[0] - FOCUS_MARGIN, e.lo[1] - FOCUS_MARGIN, e.lo[2] - FOCUS_MARGIN };
		const double hi[3] = { e.hi[0] + FOCUS_MARGIN, e.hi[1] + FOCUS_MARGIN, e.hi[2] + FOCUS_MARGIN };
		tc.add_focus(lo, hi);
	}
}

void BodySet::remove(Entry &e) {
	if (e.state == Entry::LIVE) {
		JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
		const JPH::BodyID id(e.body);
		bi.RemoveBody(id);
		bi.DestroyBody(id);
		e.state = Entry::WAITING;
	}
}

void BodySet::update(const TerrainCollision &tc, float dt) {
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
				JPH::Quat::sIdentity(), JPH::EMotionType::Dynamic, Layers::MOVING);
		bcs.mFriction = 0.8f;
		bcs.mRestitution = 0.05f;
		const JPH::BodyID id = bi.CreateAndAddBody(bcs, JPH::EActivation::Activate);
		if (!id.IsInvalid()) {
			e.body = id.GetIndexAndSequenceNumber();
			e.state = Entry::LIVE;
			waiting_shapes_.erase(it);
		}
	}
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
	// Over the cap: the oldest go (later: written back into the world, IslandPlan step 5).
	std::vector<size_t> drop;
	for (size_t i = 0; i < entries_.size(); ++i) {
		if (entries_[i].state == Entry::LIVE && entries_[i].pose.pos[1] < entries_[i].spawn_y - DROP_BELOW) {
			drop.push_back(i);
		}
	}
	if (int(entries_.size()) - int(drop.size()) > max_bodies_) {
		std::vector<size_t> order(entries_.size());
		for (size_t i = 0; i < order.size(); ++i) {
			order[i] = i;
		}
		std::sort(order.begin(), order.end(), [&](size_t a, size_t b) { return entries_[a].order < entries_[b].order; });
		int over = int(entries_.size()) - int(drop.size()) - max_bodies_;
		for (size_t i : order) {
			if (over <= 0) {
				break;
			}
			if (std::find(drop.begin(), drop.end(), i) == drop.end() && entries_[i].state == Entry::LIVE) {
				drop.push_back(i);
				over--;
			}
		}
	}
	std::sort(drop.begin(), drop.end());
	for (auto it = drop.rbegin(); it != drop.rend(); ++it) {
		remove(entries_[*it]);
		entries_.erase(entries_.begin() + std::ptrdiff_t(*it));
		stats_.dropped_total++;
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
