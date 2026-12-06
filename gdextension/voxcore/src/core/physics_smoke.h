// Engine-agnostic. NO Godot headers here (CLAUDE.md, "Where code goes").
#pragma once

#include <cstdint>

namespace vox {

// Our own Jolt world, separate from Godot's built-in Jolt. Init and shutdown are reference counted so
// several worlds (or a probe) can share Jolt's global factory and type registry.
void jolt_acquire();
void jolt_release();

struct JoltSmokeResult {
	bool ok = false;            // the box came to rest on the floor
	float rest_y = 0.0f;        // the box centre's height after the steps (expected 0.48..0.5: Jolt's 2 cm penetration slop)
	float speed = 0.0f;         // its linear speed after the steps (expected ~0)
	bool sleeping = false;      // Jolt put it to sleep
	int steps = 0;
	double step_ms_mean = 0.0;  // wall time per PhysicsSystem::Update
};

// Handoff-Phase0.md 4.2: create a JPH::PhysicsSystem, drop a 1 m box onto a static box, step 60 times
// (1/60 s each), check that it rests.
JoltSmokeResult jolt_smoke_test(int steps = 60, float drop_height = 1.0f);

} // namespace vox
