// Rocks that float in space round a planet (Docs/Space.md), thin over core/rock.h: loose pieces (core/bodies.h) in a Jolt world of
// their own, without weight and without ground. Their places are metres in a frame of their own (the planet's middle, turned
// as the stars are); set_frame says each frame how it lies to the planet's own axes, which the renderer draws in.
#pragma once

#include "core/bodies.h"
#include "core/planet_save.h"
#include "core/rock.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <vector>

namespace godot {

class VoxelRocks : public RefCounted {
	GDCLASS(VoxelRocks, RefCounted)

protected:
	static void _bind_methods();

public:
	VoxelRocks();
	~VoxelRocks();
	// A rock with a number of its own (`key`): as it was made from `seed`, or, if it was dug, as it was left. Made on a worker; it is
	// there some frames later.
	void add_rock(int64_t key, int seed, float radius, Vector3 at, Vector3 velocity, Vector3 spin);
	bool has(int64_t key) const;  // there, or being made
	// Those further than `far` from p go; what is left of the dug ones is kept.
	void keep_near(Vector3 p, float far);
	void update(float delta);
	// `turn`: from the rocks' frame to the planet's axes.
	void set_frame(const Basis &turn);
	// The nearest rock along a ray (the planet's axes): {id, key, position, distance}; {}: none.
	Dictionary raycast(Vector3 from, Vector3 dir, float reach) const;
	// A ball taken out of what it meets (the planet's axes). False: nothing there, or the last one of that rock is still being made.
	bool dig(Vector3 centre, float radius);
	Dictionary take_dug();  // material -> voxels, since the last call
	// Metres from p (the planet's axes) to the nearest rock's ball; INF: none.
	float clear_of(Vector3 p) const;
	Array get_rocks() const;  // {id, key, position, radius, voxels}, for probes and names
	Dictionary get_stats() const;
	// The dug ones, to keep and back.
	PackedByteArray to_bytes() const;
	bool from_bytes(const PackedByteArray &b);

	// C++, the renderer: what there is, and the frames it lies in (now and the last one). Any thread.
	struct Seen {
		std::vector<vox::ObjectView> views;
		std::vector<std::shared_ptr<const vox::BodyGrid>> offered;  // parts that take a rock's place once they are all on the card
		Basis turn, was;
	};
	void seen(Seen &out) const;
	void set_drawn(bool on) { drawn_ = on; }

private:
	struct Dug {  // made on a worker
		uint32_t id = 0;
		std::vector<vox::RockPart> parts;
		std::map<uint32_t, uint32_t> got;
		double ms = 0.0;
	};
	struct Made {
		int64_t key = 0;
		vox::BodySet::Carried rock;
		double ms = 0.0;
	};
	std::unique_ptr<vox::PhysicsWorld> world_;
	std::unique_ptr<vox::TerrainCollision> ground_;  // none: BodySet asks for one
	std::unique_ptr<vox::BodySet> bodies_;
	std::mutex made_mutex_;
	std::vector<Made> made_;
	std::vector<std::unique_ptr<Dug>> dug_;  // finished
	std::vector<std::unique_ptr<Dug>> waiting_;  // for the card
	std::set<int64_t> making_;
	std::set<uint32_t> digging_;
	std::map<uint32_t, int64_t> key_of_;  // body id -> key
	std::set<int64_t> changed_;
	std::map<int64_t, std::vector<vox::BodySet::Carried>> kept_;  // dug ones that are not near
	std::map<uint32_t, int64_t> got_;
	mutable std::mutex seen_mutex_;
	Basis turn_, was_;
	std::vector<std::shared_ptr<const vox::BodyGrid>> offered_;
	std::atomic<bool> drawn_{ false };
	double make_ms_ = 0.0, dig_ms_ = 0.0;
	uint32_t place(vox::BodySet::Carried &&c, int64_t key);
	std::unique_ptr<vox::JobPool> pool_;  // last: its jobs end first
};

} // namespace godot
