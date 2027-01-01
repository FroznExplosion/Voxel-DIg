// Engine-agnostic. NO Godot headers here.
#include "core/physics_world.h"

#include <Jolt/Jolt.h>

#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Character/CharacterVirtual.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/CapsuleShape.h>
#include <Jolt/Physics/Collision/Shape/RotatedTranslatedShape.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>
#include <Jolt/Physics/PhysicsSystem.h>

#include "core/physics_impl.h"
#include "core/physics_layers.h"
#include "core/physics_smoke.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <thread>

namespace vox {

namespace {
constexpr double SECTOR_M = double(SECTOR_VOX) * double(VOXEL_SIZE_M);  // 3.2 m
// Box corners are rounded by this much (Jolt's convex radius): small, so 5 cm steps keep their shape.
constexpr float BOX_CONVEX_RADIUS = 0.01f;

using Clock = std::chrono::steady_clock;
inline double ms_since(Clock::time_point t0) {
	return std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
}
inline int32_t sector_of(double m) { return int32_t(std::floor(m / SECTOR_M)); }
} // namespace

// ---------------------------------------------------------------------------------------------
// PhysicsWorld

PhysicsWorld::PhysicsWorld() {
	jolt_acquire();
	impl_ = std::make_unique<Impl>();
	impl_->system.Init(65536, 0, 65536, 10240, impl_->bp_layers, impl_->obj_vs_bp, impl_->obj_pairs);
	impl_->system.SetGravity(JPH::Vec3(0.0f, -9.81f, 0.0f));
	impl_->jobs = std::make_unique<JPH::JobSystemThreadPool>(JPH::cMaxPhysicsJobs, JPH::cMaxPhysicsBarriers, 1);
}

PhysicsWorld::~PhysicsWorld() {
	impl_.reset();
	jolt_release();
}

void PhysicsWorld::step(float dt) {
	if (impl_->system.GetNumActiveBodies(JPH::EBodyType::RigidBody) == 0) {
		return;
	}
	const JPH::EPhysicsUpdateError err = impl_->system.Update(dt, 1, &impl_->temp, impl_->jobs.get());
	full_steps_ += err != JPH::EPhysicsUpdateError::None ? 1 : 0;
}

void PhysicsWorld::set_gravity(float g) {
	impl_->system.SetGravity(JPH::Vec3(0.0f, -g, 0.0f));
}

int PhysicsWorld::body_count() const {
	return int(impl_->system.GetNumBodies());
}

// ---------------------------------------------------------------------------------------------
// TerrainCollision

struct TerrainCollision::Result {
	uint64_t key;
	uint32_t gen;
	JPH::RefConst<JPH::Shape> shape;  // null: no solid voxel
	JPH::Vec3 offset = JPH::Vec3::sZero();  // body position from the sector origin
	int boxes = 0;
};

uint64_t TerrainCollision::key(const IVec3s &s) {
	return (uint64_t(uint32_t(s[0]) & 0x1FFFFFu)) | (uint64_t(uint32_t(s[1]) & 0x1FFFFFu) << 21) |
			(uint64_t(uint32_t(s[2]) & 0x1FFFFFu) << 42);
}

TerrainCollision::TerrainCollision(PhysicsWorld &world, int threads) :
		world_(world) {
	pool_ = std::make_unique<JobPool>(std::max(1, threads));
	snap_ = std::make_unique<SectorOccupancy>();
}

TerrainCollision::~TerrainCollision() {
	pool_.reset();  // joins the workers first: they post into results_
	for (auto &[k, e] : entries_) {
		remove_body(e);
	}
}

void TerrainCollision::add_focus(const double lo[3], const double hi[3]) {
	IVec3s a, b;
	for (int i = 0; i < 3; ++i) {
		a[i] = sector_of(lo[i]);
		b[i] = sector_of(hi[i]);
	}
	focus_.push_back({ a, b });
}

void TerrainCollision::invalidate(const IVec3s &sector) {
	auto it = entries_.find(key(sector));
	if (it == entries_.end()) {
		return;
	}
	it->second.gen++;
	it->second.state = Entry::NEED;
}

void TerrainCollision::remove_body(Entry &e) {
	if (!e.has_body) {
		return;
	}
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	const JPH::BodyID id(e.body);
	const JPH::RefConst<JPH::Shape> shape = bi.GetShape(id);
	bi.RemoveBody(id);
	bi.DestroyBody(id);
	if (pool_) {
		pool_->push(JobPool::PRIORITIES - 1, [shape]() {});  // its thousands of boxes are freed there
	}
	e.has_body = false;
	e.body = 0;
	stats_.boxes_live -= e.boxes;
	e.boxes = 0;
}

void TerrainCollision::schedule(Entry &e, std::unique_ptr<SectorOccupancy> occ) {
	const uint64_t k = key(e.s);
	const uint32_t gen = e.gen;
	const BoxOrder order = order_;
	std::shared_ptr<SectorOccupancy> shared(std::move(occ));
	pool_->push(0, [this, k, gen, order, shared]() {
		const auto t0 = Clock::now();
		std::vector<VoxBox> boxes;
		boxes.reserve(1024);
		decompose_boxes(*shared, boxes, order);
		auto r = std::make_unique<Result>();
		r->key = k;
		r->gen = gen;
		r->boxes = int(boxes.size());
		const float vs = VOXEL_SIZE_M;
		auto half_and_centre = [vs](const VoxBox &b, JPH::Vec3 &half, JPH::Vec3 &centre) {
			half = JPH::Vec3(float(b.hi[0] - b.lo[0]), float(b.hi[1] - b.lo[1]), float(b.hi[2] - b.lo[2])) * (0.5f * vs);
			centre = JPH::Vec3(float(b.lo[0] + b.hi[0]), float(b.lo[1] + b.hi[1]), float(b.lo[2] + b.hi[2])) * (0.5f * vs);
		};
		if (boxes.size() == 1) {
			JPH::Vec3 half, centre;
			half_and_centre(boxes[0], half, centre);
			r->shape = new JPH::BoxShape(half, BOX_CONVEX_RADIUS);
			r->offset = centre;
		} else if (boxes.size() > 1) {
			JPH::StaticCompoundShapeSettings settings;
			settings.mSubShapes.reserve(boxes.size());
			for (const VoxBox &b : boxes) {
				JPH::Vec3 half, centre;
				half_and_centre(b, half, centre);
				settings.AddShape(centre, JPH::Quat::sIdentity(), new JPH::BoxShape(half, BOX_CONVEX_RADIUS));
			}
			JPH::ShapeSettings::ShapeResult res = settings.Create();
			if (res.IsValid()) {
				r->shape = res.Get();
			}
		}
		build_ns_ += uint64_t(std::chrono::duration<double, std::nano>(Clock::now() - t0).count());
		std::lock_guard<std::mutex> lock(results_mutex_);
		results_.push_back(std::move(r));
	});
}

void TerrainCollision::update(const OccupancySource &src, double budget_ms) {
	const auto t0 = Clock::now();
	// Wanted sectors.
	for (const auto &[a, b] : focus_) {
		for (int32_t z = a[2]; z <= b[2]; ++z) {
			for (int32_t y = a[1]; y <= b[1]; ++y) {
				for (int32_t x = a[0]; x <= b[0]; ++x) {
					IVec3s s;
					s[0] = x, s[1] = y, s[2] = z;
					auto [it, inserted] = entries_.try_emplace(key(s));
					if (inserted) {
						it->second.s = s;
					}
				}
			}
		}
	}
	// Drop entries far from every focus (in sectors: keep_m rounded up).
	const int32_t keep = int32_t(std::ceil(keep_m_ / SECTOR_M));
	const auto td = Clock::now();
	for (auto it = entries_.begin(); it != entries_.end();) {
		bool near = false;
		for (const auto &[a, b] : focus_) {
			bool in = true;
			for (int i = 0; i < 3 && in; ++i) {
				in = it->second.s[i] >= a[i] - keep && it->second.s[i] <= b[i] + keep;
			}
			if (in) {
				near = true;
				break;
			}
		}
		it->second.far = !near;
		if (!near && ms_since(td) < DROP_MS) {
			remove_body(it->second);
			it = entries_.erase(it);
		} else {
			++it;
		}
	}
	// Finished builds.
	std::vector<std::unique_ptr<Result>> done;
	{
		std::lock_guard<std::mutex> lock(results_mutex_);
		done.swap(results_);
	}
	JPH::BodyInterface &bi = world_.impl().system.GetBodyInterfaceNoLock();
	for (auto &r : done) {
		auto it = entries_.find(r->key);
		if (it == entries_.end() || it->second.gen != r->gen) {
			continue;  // dropped, or invalidated since: a newer build follows
		}
		Entry &e = it->second;
		remove_body(e);
		if (r->shape != nullptr) {
			const JPH::RVec3 origin(JPH::Real(e.s[0] * SECTOR_M), JPH::Real(e.s[1] * SECTOR_M), JPH::Real(e.s[2] * SECTOR_M));
			JPH::BodyCreationSettings bcs(r->shape, origin + JPH::RVec3(r->offset), JPH::Quat::sIdentity(), JPH::EMotionType::Static, Layers::NON_MOVING);
			const JPH::BodyID id = bi.CreateAndAddBody(bcs, JPH::EActivation::DontActivate);
			if (!id.IsInvalid()) {
				e.has_body = true;
				e.body = id.GetIndexAndSequenceNumber();
				e.boxes = r->boxes;
				stats_.boxes_live += r->boxes;
			}
		}
		e.state = Entry::BUILT;
		e.valid = true;
		stats_.built_total++;
		stats_.boxes_total += uint64_t(r->boxes);
	}
	// Snapshots for sectors that need a build, within the budget (always at least one).
	const auto t1 = Clock::now();
	int waiting = 0, snaps = 0;
	for (auto &[k, e] : entries_) {
		if (e.state != Entry::NEED || e.far) {
			continue;
		}
		if (snaps > 0 && ms_since(t1) > budget_ms) {
			waiting++;
			continue;
		}
		if (!src.occupancy(e.s, *snap_)) {
			waiting++;
			continue;
		}
		snaps++;
		if (snap_->all_empty()) {
			remove_body(e);
			e.gen++;  // any build in flight is stale now
			e.state = Entry::BUILT;
			e.valid = true;
			stats_.built_total++;
			continue;
		}
		e.state = Entry::BUILDING;
		schedule(e, std::make_unique<SectorOccupancy>(*snap_));
	}
	stats_.waiting = waiting;
	stats_.snapshot_ms_last = ms_since(t1);
	stats_.update_ms_last = ms_since(t0);
}

bool TerrainCollision::ready(const double lo[3], const double hi[3]) const {
	for (int32_t z = sector_of(lo[2]); z <= sector_of(hi[2]); ++z) {
		for (int32_t y = sector_of(lo[1]); y <= sector_of(hi[1]); ++y) {
			for (int32_t x = sector_of(lo[0]); x <= sector_of(hi[0]); ++x) {
				IVec3s s;
				s[0] = x, s[1] = y, s[2] = z;
				auto it = entries_.find(key(s));
				if (it == entries_.end() || !it->second.valid) {
					return false;
				}
			}
		}
	}
	return true;
}

bool TerrainCollision::fresh(const double lo[3], const double hi[3]) const {
	for (int32_t z = sector_of(lo[2]); z <= sector_of(hi[2]); ++z) {
		for (int32_t y = sector_of(lo[1]); y <= sector_of(hi[1]); ++y) {
			for (int32_t x = sector_of(lo[0]); x <= sector_of(hi[0]); ++x) {
				IVec3s s;
				s[0] = x, s[1] = y, s[2] = z;
				auto it = entries_.find(key(s));
				if (it == entries_.end() || it->second.state != Entry::BUILT) {
					return false;
				}
			}
		}
	}
	return true;
}

TerrainCollision::Stats TerrainCollision::stats() const {
	Stats s = stats_;
	s.sectors = int(entries_.size());
	s.bodies = 0;
	s.building = 0;
	for (const auto &[k, e] : entries_) {
		s.bodies += e.has_body ? 1 : 0;
		s.building += e.state == Entry::BUILDING ? 1 : 0;
	}
	s.build_ms_total = double(build_ns_.load()) / 1e6;
	return s;
}

// ---------------------------------------------------------------------------------------------
// PlayerCharacter

struct PlayerCharacter::Impl {
	JPH::Ref<JPH::CharacterVirtual> ch;
};

PlayerCharacter::PlayerCharacter(PhysicsWorld &world, const PlayerParams &p) :
		impl_(std::make_unique<Impl>()), world_(world), params_(p) {
	const float cyl_half = std::max(0.05f, 0.5f * p.height - p.radius);
	// The capsule's bottom at the character's position (the feet).
	JPH::RefConst<JPH::Shape> capsule = JPH::RotatedTranslatedShapeSettings(
			JPH::Vec3(0.0f, cyl_half + p.radius, 0.0f), JPH::Quat::sIdentity(), new JPH::CapsuleShape(cyl_half, p.radius))
														.Create()
														.Get();
	JPH::Ref<JPH::CharacterVirtualSettings> s = new JPH::CharacterVirtualSettings();
	s->mShape = capsule;
	s->mMaxSlopeAngle = JPH::DegreesToRadians(p.max_slope_deg);
	// Contacts below the bottom sphere's centre support the character.
	s->mSupportingVolume = JPH::Plane(JPH::Vec3::sAxisY(), -p.radius);
	s->mBackFaceMode = JPH::EBackFaceMode::CollideWithBackFaces;
	s->mCharacterPadding = 0.02f;
	s->mPenetrationRecoverySpeed = 1.0f;
	s->mPredictiveContactDistance = 0.1f;
	// Every box edge inside flat ground is an internal edge: without this the capsule catches on them.
	s->mEnhancedInternalEdgeRemoval = true;
	impl_->ch = new JPH::CharacterVirtual(s, JPH::RVec3::sZero(), JPH::Quat::sIdentity(), 0, &world.impl().system);
}

PlayerCharacter::~PlayerCharacter() = default;

void PlayerCharacter::set_position(const double feet[3]) {
	impl_->ch->SetPosition(JPH::RVec3(JPH::Real(feet[0]), JPH::Real(feet[1]), JPH::Real(feet[2])));
	impl_->ch->SetLinearVelocity(JPH::Vec3::sZero());
}

void PlayerCharacter::position(double feet[3]) const {
	const JPH::RVec3 p = impl_->ch->GetPosition();
	feet[0] = double(p.GetX());
	feet[1] = double(p.GetY());
	feet[2] = double(p.GetZ());
}

void PlayerCharacter::velocity(float v[3]) const {
	const JPH::Vec3 l = impl_->ch->GetLinearVelocity();
	v[0] = l.GetX();
	v[1] = l.GetY();
	v[2] = l.GetZ();
}

bool PlayerCharacter::on_ground() const {
	return impl_->ch->GetGroundState() == JPH::CharacterVirtual::EGroundState::OnGround;
}

float PlayerCharacter::penetration() const {
	float d = 0.0f;
	for (const JPH::CharacterContact &c : impl_->ch->GetActiveContacts()) {
		d = std::max(d, -c.mDistance);
	}
	return d;
}

bool PlayerCharacter::unstick(float max_up) {
	PhysicsWorld::Impl &w = world_.impl();
	JPH::CharacterVirtual &ch = *impl_->ch;
	const JPH::RVec3 start = ch.GetPosition();
	for (float up = 0.0f; up <= max_up + 1e-4f; up += 0.1f) {
		ch.SetPosition(start + JPH::RVec3(0.0f, up, 0.0f));
		ch.RefreshContacts(w.system.GetDefaultBroadPhaseLayerFilter(Layers::MOVING), w.system.GetDefaultLayerFilter(Layers::MOVING), {}, {}, w.temp);
		if (penetration() < 0.03f) {
			ch.SetLinearVelocity(JPH::Vec3::sZero());
			return true;
		}
	}
	ch.SetPosition(start);
	return false;
}

void PlayerCharacter::step(float dt, float wish_x, float wish_z, bool jump) {
	const auto t0 = Clock::now();
	PhysicsWorld::Impl &w = world_.impl();
	JPH::CharacterVirtual &ch = *impl_->ch;
	const PlayerParams &p = params_;
	ch.UpdateGroundVelocity();
	const JPH::Vec3 v = ch.GetLinearVelocity();
	const JPH::Vec3 ground_v = ch.GetGroundVelocity();
	const bool moving_towards_ground = (v.GetY() - ground_v.GetY()) < 0.1f;
	float vy;
	if (ch.GetGroundState() == JPH::CharacterVirtual::EGroundState::OnGround && moving_towards_ground) {
		vy = ground_v.GetY();
		if (jump) {
			vy += p.jump_speed;
		}
	} else {
		vy = v.GetY();  // in the air, or sliding down a slope too steep to stand on
	}
	// Swimming: the share of the body under the water's surface.
	float s = 0.0f;
	if (!std::isnan(water_y_)) {
		const float feet = float(ch.GetPosition().GetY());
		s = std::clamp((water_y_ - feet) / p.height, 0.0f, 1.0f);
	}
	submerged_ = s;
	const float g = p.gravity * (1.0f - p.buoyancy * s);  // negative past 1 / buoyancy: it floats up
	vy -= g * dt;
	float accel = ch.IsSupported() ? p.ground_accel : p.air_accel;
	if (s > 0.0f) {
		vy *= std::exp(-p.water_drag * s * dt);
		if (jump && s > p.swim_depth) {
			vy = std::max(vy, p.swim_up_speed);
		}
		wish_x *= 1.0f - p.water_slow * s;
		wish_z *= 1.0f - p.water_slow * s;
		accel = accel + (p.water_accel - accel) * s;  // swimming steers the same on the floor or off it
	}
	const float k = std::min(1.0f, accel * dt);
	const float hx = v.GetX() + (wish_x - v.GetX()) * k;
	const float hz = v.GetZ() + (wish_z - v.GetZ()) * k;
	ch.SetLinearVelocity(JPH::Vec3(hx, vy, hz));

	JPH::CharacterVirtual::ExtendedUpdateSettings ups;
	// Afloat, nothing pulls it back down onto the floor.
	ups.mStickToFloorStepDown = s > p.swim_depth ? JPH::Vec3::sZero() : JPH::Vec3(0.0f, -p.step_down, 0.0f);
	ups.mWalkStairsStepUp = JPH::Vec3(0.0f, p.step_up, 0.0f);
	ch.ExtendedUpdate(dt, JPH::Vec3(0.0f, -std::max(g, 0.0f), 0.0f), ups, w.system.GetDefaultBroadPhaseLayerFilter(Layers::MOVING),
			w.system.GetDefaultLayerFilter(Layers::MOVING), {}, {}, w.temp);
	last_ms_ = ms_since(t0);
}

// ---------------------------------------------------------------------------------------------
// The synthetic course (probes)

namespace {

// Voxel units (5 cm). Floor top at y = 0 everywhere. Three lanes along x, 3.2 m wide in z:
//   A (z 0..3.2 m):   a 30 cm step at x = 2 m, then a 90 cm wall (60 cm above the step) at x = 5 m.
//   B (z 3.2..6.4 m): a 26.6 deg slope (1 voxel up every 2) from x = 2 m, up to 2 m high.
//   C (z 6.4..9.6 m): a 63 deg slope (2 voxels up every 1) from x = 2 m, up to 2 m high.
struct CourseSource final : OccupancySource {
	static int height(int x, int z) {
		const int lane = z < 0 ? -1 : z / 64;
		int h = 0;
		if (lane == 0) {
			h = x >= 100 ? 18 : (x >= 40 ? 6 : 0);
		} else if (lane == 1) {
			h = x >= 40 ? std::min(40, (x - 40) / 2 + 1) : 0;
		} else if (lane == 2) {
			h = x >= 40 ? std::min(40, (x - 40 + 1) * 2) : 0;
		}
		return h;
	}
	bool occupancy(const IVec3s &s, SectorOccupancy &out) const override {
		for (int z = 0; z < 64; ++z) {
			for (int y = 0; y < 64; ++y) {
				uint64_t row = 0;
				const int wy = s[1] * 64 + y, wz = s[2] * 64 + z;
				for (int x = 0; x < 64; ++x) {
					if (wy < height(s[0] * 64 + x, wz)) {
						row |= uint64_t(1) << x;
					}
				}
				out.rows[occ_row(y, z)] = row;
			}
		}
		return true;
	}
};

} // namespace

CourseResult player_course_test() {
	CourseResult r;
	PhysicsWorld world;
	{
		TerrainCollision tc(world, 2);
		PlayerCharacter pc(world);
		CourseSource src;
		const float dt = 1.0f / 60.0f;
		double ms_sum = 0, ms_max = 0;
		int steps = 0;
		auto focus = [&](const double feet[3]) {
			tc.clear_focus();
			const double lo[3] = { feet[0] - 2.0, feet[1] - 2.0, feet[2] - 2.0 };
			const double hi[3] = { feet[0] + 2.0, feet[1] + 3.0, feet[2] + 2.0 };
			tc.add_focus(lo, hi);
		};
		// Builds are on workers: a probe may wait for them (never the game).
		auto settle_collision = [&](const double feet[3]) {
			focus(feet);
			const double lo[3] = { feet[0] - 1.0, feet[1] - 1.0, feet[2] - 1.0 };
			const double hi[3] = { feet[0] + 1.0, feet[1] + 2.5, feet[2] + 1.0 };
			for (int i = 0; i < 2000 && !tc.ready(lo, hi); ++i) {
				tc.update(src, 50.0);
				std::this_thread::sleep_for(std::chrono::milliseconds(1));
			}
			return tc.ready(lo, hi);
		};
		// Walk with a wish velocity for `seconds` (or until x passes stop_x). Collision follows.
		auto walk = [&](double start_x, double start_z, float wish_x, float seconds, double stop_x) {
			double feet[3] = { start_x, 0.5, start_z };
			pc.set_position(feet);
			if (!settle_collision(feet)) {
				return false;
			}
			for (int f = 0; f < int(seconds / dt); ++f) {
				pc.position(feet);
				if (feet[0] > stop_x) {
					break;
				}
				if (!settle_collision(feet)) {
					return false;
				}
				pc.step(dt, wish_x, 0.0f, false);
				ms_sum += pc.last_step_ms();
				ms_max = std::max(ms_max, pc.last_step_ms());
				steps++;
			}
			return true;
		};
		double feet[3];

		// 1. Settle: dropped from 1 m onto the floor, it stands on it (feet within 3 cm of y = 0).
		feet[0] = 1.0, feet[1] = 1.0, feet[2] = 1.6;
		pc.set_position(feet);
		if (!settle_collision(feet)) {
			r.fail = "collision never became ready";
			return r;
		}
		for (int f = 0; f < 90; ++f) {
			pc.step(dt, 0.0f, 0.0f, false);
		}
		pc.position(feet);
		r.settle_y = float(feet[1]);
		if (std::abs(feet[1]) > 0.03 || !pc.on_ground()) {
			r.fail = "did not settle on the floor";
			return r;
		}

		// 2. Lane A: up the 30 cm step, stopped by the 60 cm wall.
		if (!walk(0.5, 1.6, 4.5f, 4.0f, 100.0)) {
			r.fail = "lane A: collision not ready";
			return r;
		}
		pc.position(feet);
		r.after_step_y = float(feet[1]);
		r.wall_x = float(feet[0]);
		if (std::abs(feet[1] - 0.3) > 0.03) {
			r.fail = "lane A: did not climb the 30 cm step (or climbed the wall)";
			return r;
		}
		if (feet[0] < 4.5 || feet[0] > 4.72) {
			r.fail = "lane A: not stopped at the wall";
			return r;
		}

		// 3. Lane B: up the gentle slope to its 2 m top.
		if (!walk(0.5, 4.8, 4.5f, 4.0f, 8.0)) {
			r.fail = "lane B: collision not ready";
			return r;
		}
		pc.position(feet);
		r.slope_gentle_y = float(feet[1]);
		if (std::abs(feet[1] - 2.0) > 0.05) {
			r.fail = "lane B: did not walk up the 27 deg slope";
			return r;
		}

		// 4. Lane C: the 63 deg slope stops the player near its foot.
		if (!walk(0.5, 8.0, 4.5f, 3.0f, 100.0)) {
			r.fail = "lane C: collision not ready";
			return r;
		}
		pc.position(feet);
		r.slope_steep_x = float(feet[0]);
		if (feet[1] > 0.5) {
			r.fail = "lane C: climbed the 63 deg slope";
			return r;
		}

		// 5. Unstick: put 1 m into the floor (as after no-clip), it moves up onto the surface.
		feet[0] = 1.0, feet[1] = -1.0, feet[2] = 1.6;
		pc.set_position(feet);
		settle_collision(feet);
		if (!pc.unstick(5.0f)) {
			r.fail = "unstick found no free spot";
			return r;
		}
		pc.position(feet);
		r.unstick_y = float(feet[1]);
		if (feet[1] < -0.01 || feet[1] > 0.12) {
			r.fail = "unstick did not land on the surface";
			return r;
		}
		r.boxes = tc.stats().boxes_live;
		r.frames = steps;
		r.step_ms_mean = steps ? ms_sum / steps : 0.0;
		r.step_ms_max = ms_max;
		r.ok = true;
	}
	return r;
}

} // namespace vox
