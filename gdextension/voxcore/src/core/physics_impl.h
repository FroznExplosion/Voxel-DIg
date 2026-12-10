// Engine-agnostic. NO Godot headers here.
//
// PhysicsWorld's Jolt objects, for the core files that add bodies to it (physics_world.cpp,
// bodies.cpp). Include after <Jolt/Jolt.h>.
#pragma once

#include "core/physics_layers.h"
#include "core/physics_world.h"

#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/PhysicsSystem.h>

#include <memory>

namespace vox {

struct PhysicsWorld::Impl {
	BPLayerInterfaceImpl bp_layers;
	ObjectVsBroadPhaseLayerFilterImpl obj_vs_bp;
	ObjectLayerPairFilterImpl obj_pairs;
	JPH::PhysicsSystem system;
	JPH::TempAllocatorImpl temp{ 8 * 1024 * 1024 };
	std::unique_ptr<JPH::JobSystemThreadPool> jobs;
};

} // namespace vox
