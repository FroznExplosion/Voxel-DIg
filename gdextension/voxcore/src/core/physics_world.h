// Engine-agnostic. NO Godot headers here.
//
// Our own Jolt world (PerfAndVisuals D5) and what lives in it so far:
//
//   PhysicsWorld      the JPH::PhysicsSystem, its layer filters and temp allocator.
//   TerrainCollision  terrain collision as cached static box compounds per sector (SystemDesign.md 10,
//                     PerfAndVisuals D16): only sectors near a focus (the player now; bodies later) get
//                     one. The main thread snapshots a sector's occupancy (32 KB of bits, from the masks,
//                     ~0.05 ms), a worker turns it into boxes and a Jolt shape, the main thread adds the
//                     body. Nothing waits on a worker (D4); snapshots are budgeted in ms (D6). An edit
//                     or a regenerated sector invalidates its entry; the old body stays until the new
//                     one is ready.
//   PlayerCharacter   a Jolt CharacterVirtual (capsule) walking on that collision: slopes up to a max
//                     angle, steps up and down (stair walking), jumps; frozen while the collision
//                     around it is not built yet, so it never falls through unbuilt ground.
//
// Units: metres, Y up. Sector coordinates are absolute level-0 sectors (3.2 m).
#pragma once

#include "core/occupancy.h"
#include "core/rings.h"

#include <cmath>
#include <cstdint>
#include <memory>
#include <unordered_map>
#include <vector>

namespace vox {

// Where collision reads voxels from. Main thread. False when the sector is not available yet.
struct OccupancySource {
	virtual ~OccupancySource() = default;
	virtual bool occupancy(const IVec3s &sector, SectorOccupancy &out) const = 0;
};

class PhysicsWorld {
public:
	PhysicsWorld();
	~PhysicsWorld();
	struct Impl;
	Impl &impl() { return *impl_; }
	// Steps rigid bodies (none move yet: islands and debris come in Phase 3a). Cheap when idle.
	void step(float dt);
	void set_gravity(float g);  // m/s^2, downwards
	int body_count() const;
	// Steps in which Jolt had no room for all contacts and left some out (things may sink into each other).
	uint64_t full_steps() const { return full_steps_; }

private:
	std::unique_ptr<Impl> impl_;
	uint64_t full_steps_ = 0;
};

class TerrainCollision {
public:
	TerrainCollision(PhysicsWorld &world, int threads);
	~TerrainCollision();

	// The regions that need collision this frame ([lo, hi] in metres). Sectors overlapping one get a
	// body; sectors farther than `keep_m` from every region are dropped, DROP_MS a frame (a big piece's hundreds
	// at once were 15 ms, Docs/Handoff-BigPieces.md step 5).
	static constexpr double DROP_MS = 0.5;
	void clear_focus() { focus_.clear(); }
	void add_focus(const double lo[3], const double hi[3]);
	void set_keep_margin(double keep_m) { keep_m_ = keep_m; }
	void set_box_order(BoxOrder o) { order_ = o; }

	// The sector's voxels changed (edit, regeneration): rebuild its body.
	void invalidate(const IVec3s &sector);
	// Main thread, once a frame.
	void update(const OccupancySource &src, double budget_ms);
	// Every sector overlapping [lo, hi] has its collision (a body, or known to be empty).
	bool ready(const double lo[3], const double hi[3]) const;
	// Every sector overlapping [lo, hi] has current collision: built, and not rebuilding after an edit
	// (a detached island waits for this, so it never starts inside the collision it was cut from).
	bool fresh(const double lo[3], const double hi[3]) const;

	struct Stats {
		int sectors = 0;          // entries kept
		int bodies = 0;           // with a body (non-empty)
		int building = 0;         // on a worker
		int waiting = 0;          // wanted, not yet snapshotted (source not ready or out of budget)
		uint64_t built_total = 0;
		uint64_t boxes_total = 0; // boxes over every build (for boxes per build)
		double build_ms_total = 0; // worker time: decomposition + Jolt shape
		double snapshot_ms_last = 0, update_ms_last = 0;
		int boxes_live = 0;
	};
	Stats stats() const;

private:
	struct Entry {
		IVec3s s;
		uint32_t gen = 0;        // bumped on invalidate; a build result of an older gen is dropped
		enum State : uint8_t { NEED, BUILDING, BUILT } state = NEED;
		bool valid = false;      // has collision (body or known empty), maybe stale
		bool has_body = false;
		uint32_t body = 0;       // JPH::BodyID index+sequence
		int boxes = 0;
		bool far = false;        // out of every focus, to be dropped when there is time: not built any more
	};
	struct Result;
	static uint64_t key(const IVec3s &s);
	PhysicsWorld &world_;
	std::unique_ptr<JobPool> pool_;
	std::unordered_map<uint64_t, Entry> entries_;
	std::vector<std::pair<IVec3s, IVec3s>> focus_;  // sector ranges [lo, hi] inclusive
	double keep_m_ = 6.4;
	BoxOrder order_ = BoxOrder::XZY;
	std::mutex results_mutex_;
	std::vector<std::unique_ptr<Result>> results_;
	std::unique_ptr<SectorOccupancy> snap_;
	Stats stats_;
	std::atomic<uint64_t> build_ns_{ 0 };

	void remove_body(Entry &e);
	void schedule(Entry &e, std::unique_ptr<SectorOccupancy> occ);
};

struct PlayerParams {
	float radius = 0.3f;
	float height = 1.8f;           // capsule, feet to top
	float gravity = 15.0f;         // m/s^2, a little above 9.81 for a less floaty jump
	float jump_speed = 6.0f;       // ~1.2 m jump with that gravity
	float step_up = 0.35f;         // stairs: 7 voxels
	float step_down = 0.35f;       // stays on the ground walking down 5 cm steps
	float max_slope_deg = 50.0f;
	float ground_accel = 12.0f;    // 1/s: how fast velocity reaches the wish on the ground
	float air_accel = 2.0f;
	// Swimming (Docs/WaterPlan.md step 3), by the share of the body under water s (0..1): gravity
	// times (1 - buoyancy * s), so the body floats at s = 1 / buoyancy (chest deep); vertical drag;
	// horizontal speed times (1 - water_slow * s); jump held deeper than swim_depth swims up.
	float buoyancy = 1.6f;
	float water_drag = 3.0f;       // 1/s at s = 1
	float water_slow = 0.5f;
	float water_accel = 4.0f;      // 1/s, horizontal, at s = 1
	float swim_depth = 0.3f;
	float swim_up_speed = 2.5f;    // m/s
};

class PlayerCharacter {
public:
	PlayerCharacter(PhysicsWorld &world, const PlayerParams &p = PlayerParams());
	~PlayerCharacter();
	const PlayerParams &params() const { return params_; }

	// Feet position. Resets velocity.
	void set_position(const double feet[3]);
	void position(double feet[3]) const;
	void velocity(float v[3]) const;
	bool on_ground() const;
	// After a teleport (out of no-clip): move up in 10 cm steps (at most `max_up` m) until the capsule
	// no longer penetrates the terrain. Needs the collision around it built. False if no free spot.
	bool unstick(float max_up);
	// One update: `wish` is the horizontal velocity the player asks for (m/s).
	// The water surface over the player (metres; NAN: no water), from the water layer each frame.
	void set_water_surface(float y) { water_y_ = y; }
	// The share of the body under water at the last step (0: dry).
	float submerged() const { return submerged_; }
	void step(float dt, float wish_x, float wish_z, bool jump);
	double last_step_ms() const { return last_ms_; }
	// The deepest penetration among current contacts (m, >= 0).
	float penetration() const;

private:
	struct Impl;
	std::unique_ptr<Impl> impl_;
	PhysicsWorld &world_;
	PlayerParams params_;
	float water_y_ = NAN;
	float submerged_ = 0.0f;
	double last_ms_ = 0.0;
};

// For probes: a synthetic course (flat floor, a 30 cm step, a 60 cm wall, slopes) walked by the
// player with terrain collision built from it. Returns false and a reason if a check fails.
struct CourseResult {
	bool ok = false;
	const char *fail = "";
	float floor_y = 0, after_step_y = 0, wall_x = 0, slope_gentle_y = 0, slope_steep_x = 0;
	float settle_y = 0, unstick_y = 0;
	int boxes = 0, frames = 0;
	double step_ms_mean = 0, step_ms_max = 0;
};
CourseResult player_course_test();

} // namespace vox
