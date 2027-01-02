#include <gdextension_interface.h>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "godot/voxcore_api.h"
#include "godot/voxel_physics.h"
#include "godot/voxel_planet.h"
#include "godot/voxel_renderer.h"
#include "godot/voxel_rings.h"
#include "godot/voxel_rocks.h"
#include "godot/voxel_save.h"
#include "godot/voxel_water.h"
#include "godot/voxel_world.h"

using namespace godot;

static void initialize_voxcore(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(VoxCore);
	GDREGISTER_CLASS(VoxelWorld);
	GDREGISTER_CLASS(VoxelMaskEdits);
	GDREGISTER_CLASS(VoxelPlanetEdits);
	GDREGISTER_CLASS(VoxelRings);
	GDREGISTER_CLASS(VoxelRenderer);
	GDREGISTER_CLASS(VoxelPhysics);
	GDREGISTER_CLASS(VoxelWater);
	GDREGISTER_CLASS(VoxelPlanet);
	GDREGISTER_CLASS(VoxelPlanetSave);
	GDREGISTER_CLASS(VoxelRocks);
}

static void uninitialize_voxcore(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {
GDExtensionBool GDE_EXPORT voxcore_library_init(GDExtensionInterfaceGetProcAddress p_get_proc_address, const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_obj(p_get_proc_address, p_library, r_initialization);
	init_obj.register_initializer(initialize_voxcore);
	init_obj.register_terminator(uninitialize_voxcore);
	init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_obj.init();
}
}
