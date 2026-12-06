// Thin GDExtension class: static entry points the probes and scripts call.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

class VoxCore : public Object {
	GDCLASS(VoxCore, Object)

protected:
	static void _bind_methods();

public:
	// Handoff-Phase0.md 4.2 / jolt_probe: drop a box onto a static box in our own Jolt world.
	static Dictionary jolt_smoke_test(int steps, float drop_height);
	static String version();
};

} // namespace godot
