// Thin GDExtension class around core/physics_world.h: our own Jolt world with terrain collision built
// from ring 0's 5 cm voxels around the player, and the player's character.
#pragma once

#include "core/bodies.h"
#include "core/far_terrain.h"
#include "core/physics_world.h"
#include "core/planet_save.h"
#include "godot/voxel_rings.h"
#include "godot/voxel_water.h"

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <atomic>
#include <memory>
#include <mutex>

namespace godot {

class VoxelPhysics : public RefCounted {
	GDCLASS(VoxelPhysics, RefCounted)

protected:
	static void _bind_methods();

public:
	~VoxelPhysics();
	// Collision reads ring 0 of `rings` (5 cm voxels, centred on the camera).
	void create(const Ref<VoxelRings> &rings);
	// Main thread, once a frame, after rings.update(): keep collision around `feet` (metres) when
	// `active` (walking; none is built while flying), rebuild sectors the rings regenerated, add the
	// finished bodies. `budget_ms` bounds the occupancy snapshots.
	void update(Vector3 feet, bool active, float budget_ms);
	// True when the collision around a player standing at `feet` is built.
	bool is_ready_at(Vector3 feet) const;

	// The player (feet position, metres).
	void player_set_position(Vector3 feet);
	// Out of no-clip: move up until the capsule is free (at most `max_up` m). False if none found.
	bool player_unstick(float max_up);
	// One step: `wish` is the horizontal velocity asked for (y ignored). Does nothing (returns false)
	// while the collision around the player is not built: the player waits instead of falling.
	bool player_step(float delta, Vector3 wish, bool jump);
	Vector3 get_player_position() const;
	Vector3 get_player_velocity() const;
	bool is_player_on_ground() const;
	// Swimming (Docs/WaterPlan.md step 3): the water layer the player wades and floats in (null: none).
	// player_step asks it for the surface over the player each step.
	void set_water(const Ref<VoxelWater> &w) { water_ = w; }
	Ref<VoxelWater> get_water() const { return water_; }
	// The share of the player under water at the last step (0 dry, 1 under).
	float get_player_submerged() const { return player_ ? player_->submerged() : 0.0f; }
	float get_player_eye_height() const { return 1.65f; }
	float get_player_height() const { return player_ ? player_->params().height : 1.8f; }
	float get_player_radius() const { return player_ ? player_->params().radius : 0.3f; }

	Dictionary get_frame_stats() const;

	// Voxel bodies (Docs/IslandPlan.md step 3): pieces the rings cut loose (VoxelRings.islands_enabled)
	// become dynamic bodies. update() takes them and keeps terrain collision around them; step_bodies()
	// adds the ready ones, steps the Jolt world and reads the poses. Main thread, once a frame each.
	void step_bodies(float delta);
	// Bodies asleep for a moment are written back into the world as voxels and leave (default on).
	// The most live bodies (B7: past it the most rested are written back). For probes.
	void set_gravity(float g);  // what falls: m/s^2 (9.81 unless set)
	void set_max_bodies(int n);
	// kg/m^3 of bodies made from now on (under 1,000 floats); 0, the default: each by its voxels'
	// materials (core/bodies.h material_density: rock 2,600, snow 450 floats).
	void set_body_density(float d);
	// Big pieces break when they land hard (core/bodies BREAK_AT; Docs/BreakPlan.md). On.
	void set_breaking(bool on);
	bool get_breaking() const { return breaking_; }
	// The planet's area switches (Docs/PlanetPlan.md section 17). The world here is always the rings'
	// grid laid flat (metres, y up): on the planet, down is toward its centre everywhere.
	// take_bodies_from: the other physics' bodies go on falling here, turned to this grid's heading.
	// write_bodies: every body into the voxels where it is (before a jump). Return how many.
	int take_bodies_from(const Ref<VoxelPhysics> &old);
	int write_bodies();
	// C++ (VoxelPlanetSave): the bodies as they are, left falling; specks still waiting for the ground under
	// them as edits, where they were cut. And a save's bodies, falling on here (the
	// scene starts on the grid they were on).
	void copy_bodies(std::vector<vox::SavedBody> &out, std::vector<vox::PlanetEdit> &specks) const;
	int add_saved(const std::vector<vox::SavedBody> &saved);
	// PROBES: the solid voxels of [lo, hi) as a piece, turned by `degrees` about `axis` at its corner: what taking it
	// out of the world and writing it back cost (uints of the log's room, ms here), and how many voxels are written.
	// The world is not changed.
	Dictionary debug_piece_cost(Vector3i lo, Vector3i hi, Vector3 axis, double degrees) const;
	// VoxelRings.move_box (cells of the rings' grid) among the loose bodies, for the planet's walker: they stop
	// it, it stands on them and goes with them, those that come into it push it aside, and it pushes light ones
	// (`delta_s`: the step's seconds). `base` in the result: where its own move started.
	Dictionary walk_box(Vector3 pos, Vector3 half, Vector3 delta, float step, float delta_s);
	bool is_piece_at(Vector3 p) const;  // is a loose piece's voxel at world point p?
	void set_write_back(bool on) { write_back_ = on; }
	bool get_write_back() const { return write_back_; }
	Dictionary get_body_stats() const;
	// Bodies as {id, position (grid corner, m), rotation (Quaternion), size (voxels), voxels}.
	Array get_bodies() const;
	// C++ (the renderer's objects pass): this frame's bodies.
	void objects_snapshot(std::vector<vox::ObjectView> &out) const;
	// For probes: what is solid in the box [lo, hi) (voxels) drawn as a loose piece, moved by `offset` (m) and
	// turned about its middle; no body, and the world keeps it. Returns the uints it takes on the GPU.
	int64_t debug_show_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees);
	// The same, but as a body that falls.
	int64_t debug_drop_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees);
	// The first body against the ground, its contacts found our way and Jolt's: [our ms, Jolt's ms, pairs touching, the same?].
	Array debug_contacts();
	void debug_record_impacts(bool on);  // PROBES (core/bodies.h Impact)
	godot::Array debug_take_impacts();
	void debug_show_none();
	// PROBES (core/body_break): a piece as debug_show_piece, broken, its fragments moved apart by `gap` (of their distance from
	// its middle). `p`: chunks, most, at (voxels from its low corner), salt. [ms, fragments' voxels, ...].
	Array debug_show_broken(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees, Dictionary p, double gap);
	// A live body broken where it is, each fragment with its share of the given velocity and spin (of the middle of mass).
	// What is solid in the box [lo, hi) broken, and every voxel of every fragment looked at.
	Dictionary debug_break_check(Vector3i lo, Vector3i hi, Dictionary p) const;
	Dictionary debug_break_body(int64_t id, Dictionary p, Vector3 vel, Vector3 spin);
	// Pieces found but still in the world until their grids are on the GPU (RingSet::set_drawn). Any thread.
	void offered_snapshot(std::vector<std::shared_ptr<const vox::BodyGrid>> &out) const {
		std::lock_guard<std::mutex> lock(offered_mutex_);
		out = offered_;
	}
	// For probes without a renderer: as if there were one, and all the grids it is offered were in this state
	// (BodyGrid::Gpu: 0 not sent, 1 no room, 2 drawable). -1: no renderer.
	void debug_fake_gpu(int state) { fake_gpu_ = std::min(state, 2); }
	int get_offered_count() const {
		std::lock_guard<std::mutex> lock(offered_mutex_);
		return int(offered_.size());
	}
	// A renderer draws these bodies (VoxelRenderer::set_physics).
	void set_drawn(bool on) { drawn_ = on; }
	// For probes: 0 = XZY (terraces), 1 = XYZ (walls).
	void set_box_order(int order);

private:
	std::vector<vox::BodySet::Splash> splash_buf_;  // step_bodies: the bodies' splashes this update
	// Ring 0 (5 cm voxels) as the collision's voxel source; past ring 0, sectors worked out again from
	// the generator and the edit log on a worker (FarSectors: "waking" them), so bodies that fall out
	// there land.
	struct RingSource final : vox::OccupancySource {
		vox::RingSet *set = nullptr;
		vox::FarSectors *far = nullptr;
		const vox::SimRegion *sim = nullptr;
		bool occupancy(const vox::IVec3s &sector, vox::SectorOccupancy &out) const override {
			if (set == nullptr) {
				return false;
			}
			// Ring 0, the simulation region (B6), then far sectors woken on a worker.
			return set->sector_occupancy(0, sector, out) || (sim != nullptr && sim->get(sector, out)) || (far != nullptr && far->get(sector, out));
		}
	};
	std::unique_ptr<vox::FarSectors> far_;
	std::vector<vox::IVec3s> far_changed_;
	std::vector<vox::IVec3s> sim_changed_;
	Ref<VoxelRings> rings_;
	Ref<VoxelWater> water_;
	std::unique_ptr<vox::PhysicsWorld> world_;
	std::unique_ptr<vox::TerrainCollision> terrain_;
	std::unique_ptr<vox::PlayerCharacter> player_;
	std::unique_ptr<vox::BodySet> bodies_;
	std::vector<vox::RingSet::Detached> detached_;
	mutable std::mutex offered_mutex_;
	std::vector<std::shared_ptr<const vox::BodyGrid>> offered_;
	bool debug_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees, vox::ObjectView &o) const;
	std::vector<vox::ObjectView> shown_;  // debug_show_piece (under offered_mutex_)
	std::atomic<bool> drawn_{ false };
	int fake_gpu_ = -1;
	bool breaking_ = true;
	void take_offered();
	// Specks waiting for the sectors under them (B7), with frames waited.
	std::vector<std::pair<vox::RingSet::Detached, int>> specks_;
	uint64_t specks_landed_ = 0, specks_voxels_ = 0;
	uint64_t left_lost_ = 0, left_lost_voxels_ = 0;  // pieces of rings being left that nothing could take
	double speck_ms_last_ = 0.0;
	void take_pieces();
	bool land_or_wait(vox::RingSet::Detached &d, int waited);
	std::unique_ptr<RingSource> source_;
	std::vector<vox::IVec3s> committed_;
	// The body the walker stands on, and where on it (its grid's metres).
	bool stand_ = false;
	uint32_t stand_id_ = 0;
	vox::BodyPose stand_pose_;
	std::vector<vox::BodySet::Near> near_;
	// The light piece it shoves, for how long without moving it (then it climbs it).
	uint32_t shove_id_ = 0;
	float shove_s_ = 0.0f;
	double last_update_ms_ = 0.0;
	bool last_step_ran_ = false;
	bool write_back_ = true;
};

} // namespace godot
