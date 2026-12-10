// Engine-agnostic. NO Godot headers here.
//
// Voxel bodies (Docs/IslandPlan.md step 3): islands cut loose from the terrain, as dynamic bodies in
// our own Jolt world with their own voxel grids. Rows in C++ arrays, never Godot nodes.
//
//   - A detached island arrives from RingSet::detach_islands (main thread). Its collision shape (a
//     compound of the greedy boxes of its voxels, decompose_boxes over 64^3 tiles) is built on a
//     worker. The body is added once the shape is ready AND the terrain collision around it is current
//     (the sectors it was cut from rebuilt without it), so it never starts inside stale collision.
//   - Terrain collision follows every body (add_focus before TerrainCollision::update).
//   - The grid (bits, a prefix count per row, values in bit order) is shared read-only with the
//     renderer's objects pass, which draws it at the body's pose (shaders/voxel_objects.glsl).
//
// Units: metres, Y up. A body's pose is the transform of its grid's corner (the island's lo corner,
// voxel (0, 0, 0)), in world space.
#pragma once

#include "core/physics_world.h"
#include "core/rings.h"

#include <cstdint>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace vox {

struct BodyGrid {
	int32_t dims[3] = { 0, 0, 0 };
	uint32_t words_per_row = 0;
	std::vector<uint64_t> bits;     // row (y, z) at (z * dims.y + y) * words_per_row, bit x
	std::vector<uint32_t> prefix;   // per row: set bits in all rows before it
	std::vector<Value> values;      // in bit order (z, then y, then x)
	uint32_t voxels = 0;
	// uints the objects pass needs: bits (2 per word), prefix, values.
	uint64_t gpu_uints() const { return uint64_t(bits.size()) * 2 + prefix.size() + values.size(); }
};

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
	// Terrain collision around every body: call before TerrainCollision::update.
	void add_focus(TerrainCollision &tc) const;
	// Main thread, once a frame after TerrainCollision::update: add bodies that are ready, step the
	// world by `dt`, read the poses, drop bodies that fell out of the world or are over the cap.
	void update(const TerrainCollision &tc, float dt);

	// The renderer's copy (thread-safe).
	void snapshot(std::vector<ObjectView> &out) const;

	struct Stats {
		int bodies = 0;          // every piece (building, waiting, live)
		int live = 0;            // in the Jolt world
		int awake = 0;
		uint64_t added_total = 0;
		uint64_t dropped_total = 0;
		int boxes_last = 0;      // boxes of the last shape built
		double shape_ms_last = 0; // worker ms of the last shape
		double step_ms_last = 0;
	};
	Stats stats() const;
	void set_max_bodies(int n) { max_bodies_ = n; }

private:
	struct Shape;
	struct Entry {
		uint32_t id = 0;
		std::shared_ptr<const BodyGrid> grid;
		enum State : uint8_t { BUILDING, WAITING, LIVE } state = BUILDING;
		uint32_t body = 0;        // JPH::BodyID index+sequence (LIVE)
		BodyPose pose, prev;
		double lo[3] = {}, hi[3] = {};  // world bounds (metres) for the collision focus
		double spawn_y = 0;
		uint64_t order = 0;       // arrival order (the oldest go first over the cap)
	};
	PhysicsWorld &world_;
	std::unique_ptr<JobPool> pool_;
	std::vector<Entry> entries_;
	std::mutex shapes_mutex_;
	std::vector<std::unique_ptr<Shape>> shapes_;  // finished on workers
	std::unordered_map<uint32_t, std::shared_ptr<Shape>> waiting_shapes_;  // by body id, until added
	mutable std::mutex snap_mutex_;
	std::vector<ObjectView> snap_;
	uint32_t next_id_ = 1;
	uint64_t next_order_ = 0;
	int max_bodies_ = 32;
	Stats stats_;

	void remove(Entry &e);
	void publish();
};

} // namespace vox
