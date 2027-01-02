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

// Points on that stone's surface, for a picture of it from afar: (n + 1)^2 a cube face, x, y, z in metres from its middle, and their colours.
void rock_points(uint32_t seed, double radius_m, int n, std::vector<float> &at, std::vector<Value> &colour);

// What is left of a piece with a ball (its middle and radius in the piece's voxels) taken out: every part that hangs together by itself,
// with its corner in the piece's voxels. `dug`: voxels taken, by material. Empty when nothing is left; the piece itself, when
// nothing was taken. On a worker.
struct RockPart {
	std::shared_ptr<const BodyGrid> grid;
	int32_t lo[3] = { 0, 0, 0 };
};
void dig_grid(const std::shared_ptr<const BodyGrid> &g, const double c[3], double r, std::vector<RockPart> &out, std::map<uint32_t, uint32_t> &dug);

// The same with a ball of `value` put to it: what is open in the ball is filled. The piece grows by whole bricks where the ball goes over its box, to
// ROCK_MOST voxels across at the most (what would lie over that is not built). `made`: voxels made.
constexpr int32_t ROCK_MOST = 448;  // 22 m
RockPart fill_grid(const std::shared_ptr<const BodyGrid> &g, const double c[3], double r, Value value, uint32_t &made);

// A ball of `value` by itself.
std::shared_ptr<const BodyGrid> make_ball(double radius_m, Value value);

// The least way out of the piece's voxels for a ball (middle and radius in voxels): out[] is added to its middle. False: it touches none.
bool push_ball(const BodyGrid &g, const double c[3], double r, double out[3]);

// The first voxel a ray meets (from and way in the piece's voxels, way a unit vector), no further than `most`; under 0: none.
double grid_ray(const BodyGrid &g, const double from[3], const double way[3], double most);

} // namespace vox
