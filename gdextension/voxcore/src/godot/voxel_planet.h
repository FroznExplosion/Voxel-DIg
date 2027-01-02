// The planet (Docs/PlanetPlan.md): its grid (core/planet.h) and its terrain seen from afar, a height map
// over the six faces baked once and traced by the renderer's planet pass (shaders/voxel_planet.glsl).
#pragma once

#include "core/edit_ops.h"
#include "core/planet_body.h"
#include "core/terrain_gen.h"
#include "godot/voxel_rings.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <unordered_map>
#include <utility>
#include <vector>

namespace godot {

class VoxelPlanet : public RefCounted {
	GDCLASS(VoxelPlanet, RefCounted)

protected:
	static void _bind_methods();

public:
	// Which planet (core/planet_body.h): before create, and before the rings and renderers of it; for the whole process.
	// get_body: that, and what follows from it.
	static void set_body(int theme, double radius);
	static void set_recipe(const Dictionary &recipe, double radius);  // shape, look, mark, caves, air, sea, ore: PlanetRecipe
	static Dictionary get_body();
	// Bake the height map: `map_size` texels across each face (1024: ~3 m apart at the sea's radius).
	// On all cores; returns the ms it took.
	float create(int seed, int map_size);
	int get_seed() const { return seed_; }
	// Several planets may live at once (core/planet_body.h PlanetState). This thread goes over to this one, as it was when it was
	// created: before anything is done with it, its rings, edits, water or pieces.
	void make_current() const;
	const vox::PlanetState &state() const { return planet_; }  // C++
	// How it looks from far off: two cube maps (edge x edge a face, RGBA8; faces in Vulkan's order), 12 arrays: six of colour, then six
	// of slope (x, y, z) and height (its radius over the sea's, 0.7 to 1.7).
	Array bake_ball(int edge) const;
	float highest() const { return float(planet_.r0_m + max_y_ * 0.05); }  // the radius of its highest ground
	int get_map_size() const { return map_size_; }
	float get_radius() const;          // the sea's radius, metres
	float get_voxel_size() const;
	float get_max_height() const;      // the highest ground in the map, metres over the sea
	float get_bake_ms() const { return float(bake_ms_); }

	// A sphere edit shown in the map (Docs/PlanetPlan.md section 15): centre in world metres, mode as
	// VoxelRings.edit_sphere (0 carve, 1 fill; 2, paint, changes no height). Texels whose centre column
	// crosses the ball take the top of the ground after every edit so far; so do their tiles' maxima.
	// Main thread. Returns how many texels changed. Edits are kept until create().
	int edit_sphere(Vector3 centre, float radius, int mode);
	// Pieces cut loose and pieces set down, the same way: under a texel's middle, the voxels of the piece's
	// own column.
	int edit_pieces(const Ref<VoxelMaskEdits> &e);
	int edit_piece(const vox::EditOp &op, const float chart[4]);  // C++
	int get_edited_texels() const { return int(columns_.size()); }
	// The map's height (level-0 voxels) at the texel under a direction, and as stored: face f's texel
	// (i, j) and tile (ti, tj)'s maximum.
	int map_height(Vector3 dir) const;
	int map_texel(int f, int i, int j) const;
	int map_tile_max(int f, int ti, int tj) const;

	// The ground's radius (metres) under a direction, without edits, from the generator at full detail.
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

	// For the renderer: heights (y, level-0 voxels: 15 bits, signed) and in bit 15 whether the generated
	// ground there is over the sea, edits or not (the sea is only where it is not: section 16), two to a
	// uint: face f, texel (i, j) at
	// f * S * S + j * S + i; then the max of each 16 x 16 tile, (S / 16)^2 a face, same order.
	// `version` is the one the renderer's copy has (0: none); it is brought up to date. `full`: the
	// copy must be made anew from out[0]; else `out` holds the stretches changed since. Render thread.
	struct MapUpload {
		uint32_t offset = 0;  // uints
		std::vector<uint32_t> data;
	};
	void take_map(uint64_t &version, bool &full, std::vector<MapUpload> &out) const;

private:
	int seed_ = 0;
	vox::PlanetState planet_ = vox::planet_state();
	int map_size_ = 0;
	vox::TerrainGen gen_{ 1 };
	std::vector<uint32_t> map_;
	std::atomic<int32_t> max_y_{ 0 };
	double bake_ms_ = 0.0;
	// The map is written by the main thread's edits and read by the render thread.
	mutable std::mutex map_mutex_;
	uint64_t version_ = 0;
	uint64_t full_version_ = 0;  // the bake's: a copy older than it is made anew
	static constexpr uint32_t CHUNK_UINTS = 1024;
	std::vector<uint64_t> chunk_version_;  // per CHUNK_UINTS of map_: the last version that changed it
	// Edited texels' ground: solid runs (bottom, top) in level-0 voxels, ascending.
	std::unordered_map<uint32_t, std::vector<std::pair<float, float>>> columns_;

	struct TileBox {  // tiles of a face with a changed texel
		int lo[2] = { INT32_MAX, INT32_MAX }, hi[2] = { -1, -1 };
	};
	// Cut the stretches (y, voxels) out of a texel's column, or fill them in. Has its height changed?
	bool edit_texel(int f, int i, int j, const double d[3], const std::vector<std::pair<float, float>> &stretches, bool fill, TileBox &tiles);
	void refresh_tiles(int f, const TileBox &tiles);
	static constexpr int32_t H_MAX = 16383;
	static uint16_t encode(int32_t y, bool land) { return uint16_t((uint32_t(y) & 0x7FFFu) | (land ? 0x8000u : 0u)); }
	uint16_t raw16(size_t k) const { return uint16_t(map_[k >> 1] >> (16 * (k & 1))); }
	int16_t get16(size_t k) const { return int16_t(int16_t(raw16(k) << 1) >> 1); }
	void set16(size_t k, int16_t v);  // keeps bit 15
};

} // namespace godot
