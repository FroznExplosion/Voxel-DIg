// Engine-agnostic. NO Godot headers here.
//
// Carrying what the simulations made from one area's grid to another's (Docs/PlanetPlan.md section 17).
// Two charts (core/planet.h) share their radial axis: a column of one lies along columns of the other
// and y is the same in both. So a remap is a 2D matter: which column of the old grid holds the centre
// of a new one.
#pragma once

#include "core/bodies.h"
#include "core/edit_ops.h"
#include "core/planet.h"
#include "core/water.h"

#include <vector>

namespace vox {

// Old grid (a, b) -> new grid, continuous level-0 cells. False past the new chart's reach.
bool planet_regrid(const PlanetFace &from, const PlanetFace &to, double a, double b, double &a2, double &b2);

// A piece's op (EditOp::is_piece) made on chart `from`, on chart `to`: each new voxel whose centre lies in
// one of its voxels, with that one's value. A carve (a piece cut loose) also takes the voxels beside those: the generated ground differs
// by up to a voxel between grids, and what its voxels alone would miss stays as crumbs in the air.
// False when nothing of it is within the new chart's reach.
bool planet_remap_piece(const EditOp &op, const PlanetFace &from, const PlanetFace &to, EditOp &out);

// A body's pose and velocities (m, m/s, rad/s in the grid's metres) taken to the other grid: the same
// place, turned by the grids' headings there. False past its reach.
bool planet_remap_pose(const PlanetFace &from, const PlanetFace &to, BodyPose &pose, float vel[3], float spin[3]);

// Water columns lifted out of a sim, with the chart they lie on.
struct WaterCarry {
	struct Column {
		int32_t cx, cz;
		int32_t n;
		WaterSpan s[WATER_SPANS];
		uint8_t frac[WATER_SPANS];  // 1/256 of a unit each holds over its depth
	};
	float chart[4] = { 0, 0, 0, 1 };
	int column_vox = 4;
	std::vector<Column> cols;
};
WaterCarry water_lift(const WaterSim &sim, const float chart[4]);

// Lay the columns of `carry` within `reach_vox` of chart `to`'s centre into `sim` (empty there, same
// column width); those farther stay in `carry`. Finite water keeps its volume in cubic metres (to a unit).
// Springs stay one column each. Returns the finite units laid.
int64_t water_lay(WaterCarry &carry, const float to[4], double reach_vox, WaterSim &sim);

// Square metres of a column of `C` cells at grid (a, b), at the sea's radius.
double planet_column_area(const PlanetFace &F, double a, double b, int C);

} // namespace vox
