// Engine-agnostic. NO Godot headers here.
//
// A loose piece broken into fragments (Docs/BreakPlan.md): every voxel goes to the nearest of some seeds, by distances
// that may be longer along one axis (layers), its place shifted by a smooth noise (rough faces). Each voxel is in
// exactly one fragment, with its value.
#pragma once

#include "core/body_grid.h"

#include <cstdint>
#include <memory>
#include <vector>

namespace vox {

struct BreakPattern {
	std::vector<float> seeds;            // x, y, z in the piece's voxels, three a seed
	float scale[3] = { 1.f, 1.f, 1.f };  // of the distances along each axis
	float rough = 0.f;                   // voxels a face strays at most, along each axis
	float grain = 12.f;                  // voxels between the noise's points
	uint32_t noise = 1;
	bool hull = false;
};

struct Fragment {
	std::shared_ptr<const BodyGrid> grid;
	int32_t lo[3] = { 0, 0, 0 };   // its corner in the piece's voxels
	double mid[3] = { 0, 0, 0 };   // the mean of its voxels' centres, in the piece's voxels
};

void break_grid(const BodyGrid &g, const BreakPattern &p, std::vector<Fragment> &out);

} // namespace vox
