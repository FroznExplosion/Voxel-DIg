// Engine-agnostic. NO Godot headers here.
//
// Rocks that float in space (Docs/Space.md): loose pieces of 5 cm voxels (core/body_grid.h) made from a number, and dug.
#pragma once

#include "core/body_grid.h"

#include <cstdint>
#include <map>
#include <memory>
#include <vector>

namespace vox {

// A lumpy stone of about `radius_m` (to 8 m: 16 m across is the most one piece holds), ore inside. On a worker.
std::shared_ptr<const BodyGrid> make_rock(uint32_t seed, double radius_m);

// What is left of a piece with a ball (its middle and radius in the piece's voxels) taken out: every part that hangs together by itself,
// with its corner in the piece's voxels. `dug`: voxels taken, by material. Empty when nothing is left; the piece itself, when
// nothing was taken. On a worker.
struct RockPart {
	std::shared_ptr<const BodyGrid> grid;
	int32_t lo[3] = { 0, 0, 0 };
};
void dig_grid(const std::shared_ptr<const BodyGrid> &g, const double c[3], double r, std::vector<RockPart> &out, std::map<uint32_t, uint32_t> &dug);

// The first voxel a ray meets (from and way in the piece's voxels, way a unit vector), no further than `most`; under 0: none.
double grid_ray(const BodyGrid &g, const double from[3], const double way[3], double most);

} // namespace vox
