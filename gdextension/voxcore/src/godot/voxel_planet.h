// The planet (Docs/PlanetPlan.md): its grid (core/planet.h) and its terrain seen from afar, a height map
// over the six faces baked once and traced by the renderer's planet pass (shaders/voxel_planet.glsl).
#pragma once

#include "core/terrain_gen.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class VoxelPlanet : public RefCounted {
	GDCLASS(VoxelPlanet, RefCounted)

protected:
	static void _bind_methods();

public:
	// Bake the height map: `map_size` texels across each face (1024: ~3 m apart at the sea's radius).
	// On all cores; returns the ms it took.
	float create(int seed, int map_size);
	int get_seed() const { return seed_; }
	int get_map_size() const { return map_size_; }
	float get_radius() const;          // the sea's radius, metres
	float get_voxel_size() const;
	float get_max_height() const;      // the highest ground in the map, metres over the sea
	float get_bake_ms() const { return float(bake_ms_); }

	// The ground's radius (metres) under a direction, from the generator at full detail.
	float surface_radius(Vector3 dir) const;
	// The face a position or direction belongs to (0..5: +X, -X, +Y, -Y, +Z, -Z).
	int face_of(Vector3 p) const;
	// World metres <-> grid (a, y, b) of a face (level-0 cells). to_grid: Vector3(NAN) behind the face.
	Vector3 to_grid(int face, Vector3 p) const;
	Vector3 to_world(int face, Vector3 g) const;
	// Charts (Docs/PlanetPlan.md section 12: a grid centred anywhere, core/planet.h). chart_centred: the
	// chart centred on direction `centre`, its x axis `u_hint` made tangent there (an old chart's x
	// axis keeps the grid's heading from one chart to the next). chart_axes: [n, u, v].
	Quaternion chart_centred(Vector3 centre, Vector3 u_hint) const;
	Array chart_axes(Quaternion q) const;
	Vector3 chart_to_grid(Quaternion q, Vector3 p) const;
	Vector3 chart_to_world(Quaternion q, Vector3 g) const;

	// For the renderer: heights (int16 y, level-0 voxels) packed two to a uint: face f, texel (i, j) at
	// f * S * S + j * S + i; then the max of each 16 x 16 tile, (S / 16)^2 a face, same order.
	const std::vector<uint32_t> &map_data() const { return map_; }
	uint64_t map_version() const { return version_; }

private:
	int seed_ = 0;
	int map_size_ = 0;
	vox::TerrainGen gen_{ 1 };
	std::vector<uint32_t> map_;
	int32_t max_y_ = 0;
	double bake_ms_ = 0.0;
	uint64_t version_ = 0;
};

} // namespace godot
