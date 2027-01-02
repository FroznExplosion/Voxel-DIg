// Engine-agnostic. NO Godot headers here.
//
// Voxel bodies (Docs/IslandPlan.md step 3): islands cut loose from the terrain, as dynamic bodies in
// our own Jolt world with their own voxel grids. Rows in C++ arrays, never Godot nodes.
//
//   - A detached island arrives from RingSet::take_far_islands (main thread). Its collision shape (a
//     compound of the greedy boxes of its voxels, decompose_boxes over 64^3 tiles) is built on a
//     worker. The body is added once the shape is ready AND the terrain collision around it is current
//     (the sectors it was cut from rebuilt without it), so it never starts inside stale collision.
//   - Terrain collision follows every body (add_focus before TerrainCollision::update).
//   - The grid (core/body_grid.h) is shared read-only with the renderer's objects pass, which draws it at the
//     body's pose (shaders/voxel_objects.glsl).
//
//   - A body asleep for SETTLE_FRAMES is written back into the world (IslandPlan step 5): a worker
//     voxelizes it at its pose (every level-0 voxel whose centre falls in one of its voxels, so no
//     holes when rotated) into one Fill op with all its values; the main thread hands it to
//     `write` and removes the body once it is applied. If it woke meanwhile, the result is dropped.
//
//   - A big piece breaks when it lands hard (Docs/BreakPlan.md step 2): one falling fast is split on a worker
//     (core/body_break) and its fragments' grids go to the renderer with their shapes ready; a step that takes BREAK_AT's worth
//     of energy from it puts them in its place in that same frame. With no room for them, or nothing ready, it lands whole.
//
// Units: metres, Y up. A body's pose is the transform of its grid's corner (the island's lo corner,
// voxel (0, 0, 0)), in world space.
#pragma once

#include "core/body_break.h"
#include "core/body_grid.h"
#include "core/physics_world.h"
#include "core/rings.h"

#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace JPH {
class Shape;
}

namespace vox {

// kg/m^3 of a voxel of material m (terrain_gen.h GenMaterial; WaterPlan section 20): rock 2,600,
// sand 1,600, dirt 1,500, grass (turf) 1,300, snow 450 (it floats), coal 1,400, iron ore 4,000, copper ore 3,500, gold ore 6,000 (in
// its rock); others 2,000. Water is 1,000.
inline float material_density(uint32_t m) {
	switch (m) {
		case 1: return 1300.f;  // grass
		case 2: return 1500.f;  // dirt
		case 3: return 2600.f;  // rock
		case 7: return 1600.f;  // sand
		case 8: return 450.f;   // snow
		case 9: return 1400.f;  // coal
		case 10: return 4000.f; // iron ore
		case 11: return 3500.f; // copper ore
		case 12: return 6000.f; // gold ore
		case 13: return 2500.f; // glass
		default: return 2000.f;
	}
}

struct BodyPose {
	double pos[3] = { 0, 0, 0 };          // grid corner, world metres
	float rot[4] = { 0, 0, 0, 1 };        // quaternion x, y, z, w
};

// What the renderer reads each frame: one row per body.
struct ObjectView {
	uint32_t id = 0;                       // stable while the body lives
	std::shared_ptr<const BodyGrid> grid;
	BodyPose pose, prev;                   // this frame's and the last frame's
};

class BodySet {
public:
	explicit BodySet(PhysicsWorld &world, int threads = 1);
	~BodySet();

	// Main thread. The piece stays where it was cut until its body is added (then it falls).
	void add(RingSet::Detached &&d);

	// A body as another set can take it over (the planet's area switches, core/planet_carry).
	struct Carried {
		std::shared_ptr<const BodyGrid> grid;
		BodyPose pose;
		float vel[3] = { 0, 0, 0 }, spin[3] = { 0, 0, 0 };  // m/s, rad/s
		float density = 2000.f;
	};
	// Every body, out of this set (its Jolt bodies removed).
	void take_all(std::vector<Carried> &out);
	void add(Carried &&c);
	// One of them, out of this set; its middle of mass (metres, world). False when it is not live.
	bool take_one(uint32_t id, Carried &out, double com[3]);
	// The same, left as they are (a save).
	void copy_all(std::vector<Carried> &out) const;
	// Every body voxelized where it is now, as Fill ops, and out of this set.
	void write_all(std::vector<EditOp> &ops);
	// One body so, out of any set.
	static void write_carried(const Carried &c, std::vector<EditOp> &ops);

	// Specks (B7): pieces under SPECK_VOXELS (voxels left touching only at an edge or a corner, crumbs)
	// are not bodies. They drop straight down until a voxel would meet the ground and are written there
	// at once (one Fill op). `known` false: a sector below is not available yet
	// (try again next frame). At most MAX_DROP voxels down; past that they stay where they were cut.
	// `src` null: written where it was cut (no drop).
	static constexpr uint32_t SPECK_VOXELS = 64;
	static constexpr int32_t MAX_DROP = 800;  // 40 m
	static bool land_speck(const RingSet::Detached &d, const OccupancySource *src, std::vector<EditOp> &ops, int32_t &dropped);
	// Terrain collision around every body: call before TerrainCollision::update.
	void add_focus(TerrainCollision &tc) const;
	// Main thread, once a frame after TerrainCollision::update: add bodies that are ready, step the
	// world by `dt`, read the poses, drop bodies that fell out of the world or are over the cap.
	// `write` (may be empty: no write-back) applies a settled body's Fill op to the world and
	// returns false when it cannot (the body then stays).
	// `shown`: every edit so far is in the picture. A written body stays drawn and solid until then and until the
	// ground's collision has it (SHOWN_WAIT frames at most), so a big one does not blink out nor drop what lies on it.
	// Nor does a new one start before then: a big cut is made over several frames, and it would lie in what is left.
	using WriteBack = std::function<bool(const std::vector<EditOp> &ops)>;
	using Shown = std::function<bool()>;
	void update(const TerrainCollision &tc, float dt, const WriteBack &write = WriteBack(), const Shown &shown = Shown());

	// The renderer's copy (thread-safe).
	void snapshot(std::vector<ObjectView> &out) const;

	// Water (Docs/WaterPlan.md section 14): the highest water top (metres) in the column over (x, z)
	// reaching into [lo, hi] metres, NAN for none (main thread). Empty: no water. Each update samples
	// every live body's bounds on a 3 x 3 grid and pushes it up by the water it displaces (at those
	// points, so it rights itself or tips), slows it in the water, and wakes one the water reaches.
	// `vel` (m/s, x and z) is the water's surface velocity there: the drag pulls a body toward it, so a
	// current carries what floats or drifts in it (section 16).
	using WaterSurface = std::function<float(double x, double z, double lo, double hi, float vel[2])>;
	void set_water(WaterSurface w) { water_ = std::move(w); }
	// A body that hit the water this update (section 16): where (metres, on the surface), its half
	// size (metres), how fast it fell in (m/s) and its volume (m^3).
	struct Splash {
		double x, y, z;
		float radius, speed, volume;
	};
	// The splashes since the last call (main thread).
	void take_splashes(std::vector<Splash> &out) { out.swap(splashes_); splashes_.clear(); }
	// kg/m^3 of new bodies (under 1,000 floats; water is 1,000). 0 (the default): by material (WaterPlan section 20): each new body is the mean of its voxels'
	// materials' densities (material_density).
	void set_density(float d) { density_ = d; }
	float density() const { return density_; }

	// The planet's walker among the bodies (Docs/PlanetPlan.md section 18). To it a body is solid voxels where
	// it is now, by the rule that writes it into the world, so nothing changes under it when one settles.
	struct Near {
		uint32_t id;
		const BodyGrid *grid;
		double pos[3];
		double inv[9];  // rows: world -> grid axes
		double lo[3], hi[3];
		double mass = 0.0, speed = 0.0;  // kg, m/s
		bool climb = true;  // the walker may step up onto it (VoxelPhysics::walk_box)
		bool solid(const double m[3]) const;  // at a point (metres)?
	};
	// Those whose bounds reach into [lo, hi] (metres). Valid until the next add, update or take. Main thread.
	void near(const double lo[3], const double hi[3], std::vector<Near> &out) const;
	bool pose_of(uint32_t id, BodyPose &out) const;
	// A push (N s, x and z, and a third of it up: over the ground's steps) at a point, at most what brings the body to `speed` m/s that way.
	void push(uint32_t id, const double at[3], const double impulse[2], double speed);
	// The walker's box (centre, half sizes, metres), once a step of it: bodies meet it and do not come to
	// rest for good on it. Gone when not told for a quarter of a second.
	void set_walker(const double centre[3], const double half[3]);

	struct Stats {
		int bodies = 0;          // every piece (building, waiting, live)
		int live = 0;            // in the Jolt world
		int awake = 0;
		uint64_t added_total = 0;
		uint64_t dropped_total = 0;   // gone and not written: fell out of the world, or over the cap with no write-back
		uint64_t dropped_voxels = 0;  // ... their voxels: lost
		uint64_t refused_total = 0;   // the world had no room for them when they were to be written
		int refused_waiting = 0;      // ... still waiting for it (they stay where they are)
		int boxes_last = 0;      // boxes of the last shape built
		uint64_t hulls_total = 0; // shapes that are convex hulls (fragments)
		double shape_ms_last = 0; // worker ms of the last shape
		double start_ms_last = 0; // from out of the world to falling: its shape, then the ground's collision without it
		double step_ms_last = 0;
		uint64_t settled_total = 0;   // written back into the world
		uint64_t evicted_total = 0;   // over the cap: written back where they were (not lost)
		uint32_t settled_voxels_last = 0;
		double settle_ms_last = 0;    // worker ms of the last voxelization
		int in_water = 0;             // live bodies partly under water (last update)
		uint64_t splashes_total = 0;  // bodies that hit the water falling
		double water_ms_last = 0;     // buoyancy's main-thread ms
		uint64_t broken_total = 0;    // pieces that broke
		uint64_t fragments_total = 0; // ... into so many
		uint64_t broken_late = 0;     // ... some frames after the hit
		uint64_t unbroken_unready = 0; // hit hard enough, but their fragments were not ready in time
		uint64_t unbroken_pool = 0;   // ... those of them for which the renderer had no room
		uint64_t unbroken_room = 0;   // ... no room for them under the cap
		int preparing = 0;            // pieces falling with fragments made or being made
		double break_ms_last = 0;     // worker ms of making the last ones, shapes and all
		double swap_ms_last = 0;      // main-thread ms of the last break
	};
	Stats stats() const;
	// PROBES: every live body where it is now, its boxes (or hull) against the ground's: the ms of finding what touches (the best of
	// three), how many pairs, how deep (m), and a sum over which. `jolt`: found Jolt's own way (compound_collide.h).
	struct Contacts {
		double ms = 0;
		int hits = 0;
		float deepest = 0.f;
		uint64_t which = 0;
	};
	Contacts debug_contacts(bool jolt);
	// What a live body struck in one step: the energy the step took from it (J, its fall and spin before against after),
	// the change of its speed (m/s) and spin (rad/s), and where: the contacts new in the step that closed at IMPACT_MIN or more.
	struct Impact {
		uint32_t id = 0;
		uint64_t step = 0;
		double mass = 0, lost = 0, had = 0;  // kg, J, J
		float dv = 0, dspin = 0, closing = 0;  // closing: m/s at the hardest contact
		double at[3] = { 0, 0, 0 };  // world metres, the mean of the contacts weighed by closing speed
		double lo[3] = { 0, 0, 0 }, hi[3] = { 0, 0, 0 };  // the box of them
		int contacts = 0;
		float vel[3] = { 0, 0, 0 }, spin[3] = { 0, 0, 0 };  // before the step
	};
	static constexpr float IMPACT_MIN = 0.5f;  // m/s

	// Breaking on impact. Speeds are energies per kg as the speed they are worth, sqrt(2 E / m) (Docs/BreakPlan.md has what falls
	// were measured at): settling and rolling stay under 3 m/s.
	static constexpr float BREAK_AT = 5.f;        // m/s: what a step must take
	static constexpr float BREAK_READY = 4.f;     // m/s: its fragments are made from here on
	static constexpr uint32_t BREAK_VOXELS = 200000;    // a 3 m cube; smaller ones land whole
	static constexpr uint32_t BREAK_AGAIN = 1000000;    // a fragment this big (a 5 m cube) breaks once more
	static constexpr float BREAK_KEEP = 0.5f;     // of the speed before the hit, in each fragment
	// ... and this much of it outwards, square to the fall, for the outermost (less further in): on a level floor a block would
	// only crack, and stand there.
	static constexpr float BREAK_OUT = 0.5f;
	static constexpr float BREAK_OUT_MOST = 6.f;  // m/s
	static constexpr float BREAK_LATE = 0.25f;    // s after the hit in which it still breaks, if they were not ready
	void set_breaking(bool on) { breaking_ = on; }
	bool breaking() const { return breaking_; }
	// A renderer draws the bodies: a piece breaks only once it has the fragments' grids (prepared_grids).
	void set_drawn(bool on) { drawn_ = on; }
	// The grids of fragments waiting for their piece to land.
	void prepared_grids(std::vector<std::shared_ptr<const BodyGrid>> &out) const;
	// None is kept (pieces still in the world need the renderer's room).
	void drop_prepared();
	void record_impacts(bool on);
	void take_impacts(std::vector<Impact> &out) { out.swap(impacts_); impacts_.clear(); }
	void set_max_bodies(int n) { max_bodies_ = n; }
	// No ground and no weight (VoxelRocks): a body starts as soon as its shape is there, goes on turning for ever, and may be anywhere.
	void set_space(bool on) { space_ = on; }
	uint32_t add_free(Carried &&c) {  // its id
		add(std::move(c));
		publish();
		return entries_.back().id;
	}
	bool take_any(uint32_t id, Carried &out);  // one of them out of this set, started or not
	void copy_named(std::vector<std::pair<uint32_t, Carried>> &out) const;
	int room() const { return entries_.empty() ? INT32_MAX : max_bodies_ - int(entries_.size()); }  // more under the cap

private:
	struct Shape;
	struct Settle;
	struct Broken;
	struct Entry {
		uint32_t id = 0;
		std::shared_ptr<const BodyGrid> grid;
		// FROZEN: over the cap, static in the Jolt world until it is written back where it stopped.
		// WRITTEN: in the world's log, still solid and drawn until the world shows it and is solid there.
		enum State : uint8_t { BUILDING, WAITING, LIVE, FROZEN, WRITTEN } state = BUILDING;
		uint32_t body = 0;        // JPH::BodyID index+sequence (in_jolt)
		bool in_jolt = false;     // LIVE or FROZEN
		BodyPose pose, prev;
		double lo[3] = {}, hi[3] = {};  // world bounds (metres) for the collision focus
		double spawn_y = 0;
		float vel[3] = {}, spin[3] = {};  // when added
		std::chrono::steady_clock::time_point came;  // out of the world
		uint64_t order = 0;       // arrival order (the oldest go first over the cap)
		bool on_walker = false;   // touching the walker's box at the last update
		int asleep = 0;           // frames asleep in a row
		bool settling = false;    // a voxelization is on a worker, or done and held
		std::shared_ptr<Settle> held;  // voxelized, not written yet
		int retry = 0;            // frames until it is offered again
		int written = 0;          // frames since it was written
		int ready = 0;            // frames its shape has waited to start
		bool refused = false;     // counted in refused_total
		float density = 2000.f;   // kg/m^3 it was made with
		float wet = 0.f;          // the share of it under water at the last update
		float wet_slept = 0.f;    // ... when it was last seen asleep (the water moving wakes it)
		float flow_slept[2] = { 0.f, 0.f };  // ... and the current then
		std::shared_ptr<Broken> broken;      // its fragments, ready
		bool breaking = false;               // some are being made
		float broken_for = 0.f;              // m/s they are (being) made for
		float hit_age = -1.f;                // s since it was hit hard enough with none ready (under 0: it was not)
	};
	PhysicsWorld &world_;
	std::unique_ptr<JobPool> pool_;         // shapes
	std::unique_ptr<JobPool> settle_pool_;  // write-backs: a big one holds up no new piece's shape
	std::unique_ptr<JobPool> break_pool_;   // fragments
	std::vector<Entry> entries_;
	std::mutex shapes_mutex_;
	std::vector<std::unique_ptr<Shape>> shapes_;  // finished on workers
	std::unordered_map<uint32_t, std::shared_ptr<Shape>> waiting_shapes_;  // by body id, until added
	std::vector<std::unique_ptr<Settle>> settles_;  // finished on workers (under shapes_mutex_)
	std::vector<std::shared_ptr<Broken>> brokens_;  // the same
	mutable std::mutex snap_mutex_;
	std::vector<ObjectView> snap_;
	uint64_t next_order_ = 0;
	int max_bodies_ = 32;
	WaterSurface water_;
	std::vector<Splash> splashes_;
	float density_ = 0.0f;
	void buoyancy(float dt);
	Stats stats_;
	struct Listener;
	std::unique_ptr<Listener> listener_;
	std::vector<Impact> impacts_;
	uint64_t steps_ = 0;
	bool breaking_ = true;
	bool drawn_ = false;
	bool space_ = false;
	struct Before {  // a body before the step
		const void *body;  // JPH::Body
		uint32_t id;
		double energy;     // J
		float v[3], w[3];  // m/s, rad/s
	};
	static std::unique_ptr<Shape> make_shape(uint32_t id, const BodyGrid &grid, float density);
	static bool may_break(const Entry &e);
	void prepare_breaks(const std::vector<Before> &before);
	void hits(const std::vector<Before> &before, float dt);
	bool break_entry(size_t i, const Before *before);
	bool start_body(Entry &e, const JPH::Shape *shape);

	struct Walker {
		bool on = false;
		uint32_t body = 0;  // JPH::BodyID, kinematic (0: none)
		bool has_body = false;
		double centre[3] = {}, half[3] = {};
		float age = 0.f;    // seconds since set_walker
	} walker_;
	void walker_step(float dt);
	void walker_drop();
	bool touches_walker(const Entry &e) const;

	Carried carried(const Entry &e) const;
	static void drift(Entry &e, float dt);
	void add_entry(Entry &&e);  // its id, bounds and shape (on a worker)
	void remove(Entry &e);
	void publish();
};

} // namespace vox
