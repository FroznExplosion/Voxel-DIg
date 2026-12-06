#include "godot/voxcore_api.h"

#include "core/physics_smoke.h"

#include <godot_cpp/core/class_db.hpp>

namespace godot {

void VoxCore::_bind_methods() {
	ClassDB::bind_static_method("VoxCore", D_METHOD("jolt_smoke_test", "steps", "drop_height"), &VoxCore::jolt_smoke_test, DEFVAL(60), DEFVAL(1.0f));
	ClassDB::bind_static_method("VoxCore", D_METHOD("version"), &VoxCore::version);
}

Dictionary VoxCore::jolt_smoke_test(int steps, float drop_height) {
	const vox::JoltSmokeResult r = vox::jolt_smoke_test(steps, drop_height);
	Dictionary d;
	d["ok"] = r.ok;
	d["rest_y"] = r.rest_y;
	d["speed"] = r.speed;
	d["sleeping"] = r.sleeping;
	d["steps"] = r.steps;
	d["step_ms_mean"] = r.step_ms_mean;
	return d;
}

String VoxCore::version() {
	return "voxcore 0.1 (Phase 0)";
}

} // namespace godot
