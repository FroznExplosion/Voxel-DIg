// Thin GDExtension class around core/planet_save.h: a planet's save file (Docs/PlanetPlan.md section 20).
#pragma once

#include "core/planet_body.h"
#include "core/planet_save.h"
#include "godot/voxel_physics.h"
#include "godot/voxel_planet.h"
#include "godot/voxel_rings.h"
#include "godot/voxel_water.h"

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <vector>

namespace godot {

// To save: capture() on the main thread (it copies little: the edits stay where they are), then write()
// on any thread. To load: read(), then give_*() to a new scene's edits, water and physics.
class VoxelPlanetSave : public RefCounted {
	GDCLASS(VoxelPlanetSave, RefCounted)

protected:
	static void _bind_methods();

public:
	// The world now. `water` must have a copy ready (VoxelWater.begin_save, is_save_ready), which is taken.
	// `state`: the scene's own. False when there is no such copy.
	bool capture(int seed, const Ref<VoxelPlanetEdits> &edits, const Ref<VoxelWater> &water, const Ref<VoxelPhysics> &physics, const PackedByteArray &state);
	// The file is written beside `path` and then takes its place; the one it replaces stays as `path`.bak.
	// False (and `path` as it was) when it could not be written.
	bool write(const String &path);

	enum Found { LOADED = 0, NONE = 1, BROKEN = 2, NEWER = 3, OTHER_PLANET = 4 };
	// The save at `path`, or the one before it when that is gone or broken (get_stats `previous`). Files
	// found broken are renamed to .bad, so that no later save replaces them. NEWER, OTHER_PLANET: left alone.
	int read(const String &path, int seed);
	// Every edit into `edits` (new, its areas added), and onto `planet`'s map.
	void give_edits(const Ref<VoxelPlanetEdits> &edits, const Ref<VoxelPlanet> &planet);
	// Laid on its grid by its worker. False: it is ticking.
	bool give_water(const Ref<VoxelWater> &water);
	// The pieces that were falling go on. Returns how many.
	int give_bodies(const Ref<VoxelPhysics> &physics);
	PackedByteArray get_state() const;
	Dictionary get_stats() const;  // edits, bodies, water_columns, raw_bytes, file_bytes, capture_ms, write_ms, read_ms, previous

private:
	vox::PlanetState planet_ = vox::planet_state();  // (written on another thread)
	vox::PlanetSave s_;
	// Saving: the store is held, its edits stay where they are.
	Ref<VoxelPlanetEdits> store_;
	std::vector<const vox::PlanetEdit *> edits_;
	std::vector<vox::PlanetEdit> own_;  // edits not in the store; loading: all of them
	int read_one(const String &path, int seed);
	size_t raw_bytes_ = 0, file_bytes_ = 0;
	double capture_ms_ = 0.0, write_ms_ = 0.0, read_ms_ = 0.0;
	bool previous_ = false;
};

} // namespace godot
