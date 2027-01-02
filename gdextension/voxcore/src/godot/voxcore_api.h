// Thin GDExtension class: static entry points the probes and scripts call.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>

namespace godot {

class VoxCore : public Object {
	GDCLASS(VoxCore, Object)

protected:
	static void _bind_methods();

public:
	// Handoff-Phase0.md 4.2 / jolt_probe: drop a box onto a static box in our own Jolt world.
	static Dictionary jolt_smoke_test(int steps, float drop_height);
	static String version();
	// Bytes: this program's memory, the computer's (used, all), the graphics card's for it and all there is for it to take;
	// the share of the processor it took since the last call. For the readout (StatsCorner); under 0.1 ms.
	static Dictionary memory(const String &adapter);
	// Phase 1 terrain generator (core/terrain_gen.h), for gen_probe.
	static int gen_height(int seed, int x, int z, int level, const Quaternion &planet_chart = Quaternion(0, 0, 0, 0));
	static Quaternion planet_face_chart(int face);
	static int gen_voxel(int seed, int level, int x, int y, int z);
	// Classify vs fill agreement over `count` bricks around the origin at `level`.
	static Dictionary gen_check_bricks(int seed, int level, int count);
	static Dictionary gen_bench(int seed);
	// The CPU generator's dense brick (16^3 values, x + 16 * (y + 16 * z)), for gpu_gen_probe.
	static PackedInt32Array gen_brick_dense(int seed, int level, int bx, int by, int bz, const Quaternion &planet_chart = Quaternion(0, 0, 0, 0));
	// Terrain collision and the player (core/physics_world.h), for player_probe.
	static Dictionary player_course_test();
	// Box decomposition of ring-0-like generated sectors: exact cover and box counts per order.
	static Dictionary collision_box_test(int seed, int count);
	static Dictionary island_test(int scene, Vector3i lo, Vector3i hi);
	static Dictionary edit_index_test(int seed, int ops, int queries);
};

} // namespace godot
