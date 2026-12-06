// Engine-agnostic. NO Godot headers here.
#include "core/physics_smoke.h"

#include <Jolt/Jolt.h>

#include <Jolt/Core/Factory.h>
#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/PhysicsSettings.h>
#include <Jolt/Physics/PhysicsSystem.h>
#include <Jolt/RegisterTypes.h>

#include <chrono>
#include <cmath>
#include <mutex>

namespace vox {

namespace {

std::mutex g_jolt_mutex;
int g_jolt_refs = 0;

namespace Layers {
constexpr JPH::ObjectLayer NON_MOVING = 0;
constexpr JPH::ObjectLayer MOVING = 1;
constexpr JPH::ObjectLayer NUM_LAYERS = 2;
} // namespace Layers

namespace BroadPhaseLayers {
constexpr JPH::BroadPhaseLayer NON_MOVING(0);
constexpr JPH::BroadPhaseLayer MOVING(1);
constexpr JPH::uint NUM_LAYERS = 2;
} // namespace BroadPhaseLayers

class ObjectLayerPairFilterImpl final : public JPH::ObjectLayerPairFilter {
public:
	bool ShouldCollide(JPH::ObjectLayer a, JPH::ObjectLayer b) const override {
		if (a == Layers::NON_MOVING) {
			return b == Layers::MOVING;
		}
		return true;
	}
};

class BPLayerInterfaceImpl final : public JPH::BroadPhaseLayerInterface {
public:
	JPH::uint GetNumBroadPhaseLayers() const override { return BroadPhaseLayers::NUM_LAYERS; }
	JPH::BroadPhaseLayer GetBroadPhaseLayer(JPH::ObjectLayer layer) const override {
		return layer == Layers::NON_MOVING ? BroadPhaseLayers::NON_MOVING : BroadPhaseLayers::MOVING;
	}
#if defined(JPH_EXTERNAL_PROFILE) || defined(JPH_PROFILE_ENABLED)
	const char *GetBroadPhaseLayerName(JPH::BroadPhaseLayer layer) const override {
		return layer == BroadPhaseLayers::NON_MOVING ? "NON_MOVING" : "MOVING";
	}
#endif
};

class ObjectVsBroadPhaseLayerFilterImpl final : public JPH::ObjectVsBroadPhaseLayerFilter {
public:
	bool ShouldCollide(JPH::ObjectLayer layer, JPH::BroadPhaseLayer bp) const override {
		if (layer == Layers::NON_MOVING) {
			return bp == BroadPhaseLayers::MOVING;
		}
		return true;
	}
};

} // namespace

void jolt_acquire() {
	std::lock_guard<std::mutex> lock(g_jolt_mutex);
	if (g_jolt_refs++ == 0) {
		JPH::RegisterDefaultAllocator();
		JPH::Factory::sInstance = new JPH::Factory();
		JPH::RegisterTypes();
	}
}

void jolt_release() {
	std::lock_guard<std::mutex> lock(g_jolt_mutex);
	if (g_jolt_refs > 0 && --g_jolt_refs == 0) {
		JPH::UnregisterTypes();
		delete JPH::Factory::sInstance;
		JPH::Factory::sInstance = nullptr;
	}
}

JoltSmokeResult jolt_smoke_test(int steps, float drop_height) {
	JoltSmokeResult r;
	jolt_acquire();
	{
		JPH::TempAllocatorImpl temp_allocator(4 * 1024 * 1024);
		JPH::JobSystemThreadPool job_system(JPH::cMaxPhysicsJobs, JPH::cMaxPhysicsBarriers, 1);

		BPLayerInterfaceImpl bp_layers;
		ObjectVsBroadPhaseLayerFilterImpl obj_vs_bp;
		ObjectLayerPairFilterImpl obj_pairs;

		JPH::PhysicsSystem system;
		system.Init(1024, 0, 1024, 1024, bp_layers, obj_vs_bp, obj_pairs);
		JPH::BodyInterface &bodies = system.GetBodyInterface();

		// Static floor: top face at y = 0.
		JPH::BodyCreationSettings floor_settings(new JPH::BoxShape(JPH::Vec3(10.0f, 0.5f, 10.0f)),
				JPH::RVec3(0.0f, -0.5f, 0.0f), JPH::Quat::sIdentity(), JPH::EMotionType::Static, Layers::NON_MOVING);
		bodies.CreateAndAddBody(floor_settings, JPH::EActivation::DontActivate);

		// A 1 m box whose bottom starts `drop_height` above the floor.
		JPH::BodyCreationSettings box_settings(new JPH::BoxShape(JPH::Vec3(0.5f, 0.5f, 0.5f)),
				JPH::RVec3(0.0f, 0.5f + drop_height, 0.0f), JPH::Quat::sIdentity(), JPH::EMotionType::Dynamic, Layers::MOVING);
		const JPH::BodyID box = bodies.CreateAndAddBody(box_settings, JPH::EActivation::Activate);

		system.OptimizeBroadPhase();

		double total_ms = 0.0;
		for (int i = 0; i < steps; ++i) {
			const auto t0 = std::chrono::steady_clock::now();
			system.Update(1.0f / 60.0f, 1, &temp_allocator, &job_system);
			total_ms += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		}

		const JPH::RVec3 p = bodies.GetCenterOfMassPosition(box);
		const JPH::Vec3 v = bodies.GetLinearVelocity(box);
		r.rest_y = float(p.GetY());
		r.speed = v.Length();
		r.sleeping = !bodies.IsActive(box);
		r.steps = steps;
		r.step_ms_mean = steps > 0 ? total_ms / steps : 0.0;
		// Jolt lets resting contacts sink by up to PhysicsSettings::mPenetrationSlop (2 cm), so a box at
		// rest sits between 0.48 and 0.5. Fallen through or floating would be far outside.
		r.ok = r.rest_y > 0.5f - 0.03f && r.rest_y < 0.5f + 0.01f && r.speed < 0.05f;
	}
	jolt_release();
	return r;
}

} // namespace vox
