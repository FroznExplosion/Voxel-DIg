// Engine-agnostic. NO Godot headers here.
//
// A loose piece broken into rough chunks (Docs/BreakPlan.md). Every voxel goes to the nearest of some seeds, its place
// shifted by a smooth noise so the faces are rough; then what of a chunk hangs together is a fragment, and a bit too small
// to be one goes with the neighbour it touches most. Each voxel is in exactly one fragment, with its value.
// On a worker: a 10 m cube takes tens of ms.
#pragma once

#include "core/body_grid.h"

#include <cstdint>
#include <memory>
#include <vector>

namespace vox {

struct BreakPattern {
	int chunks = 8;                   // seeds
	int most = 32;                    // fragments at most (a hollow piece's chunk may be in several)
	uint32_t least = 8000;            // voxels of a fragment at least (a 1 m cube)
	float at[3] = { 0.f, 0.f, 0.f };  // where it is hit, in the piece's voxels: smaller chunks near it
	float rough = 3.f;                // voxels a face strays at most, along each axis
	float grain = 10.f;               // voxels between the noise's points
	uint32_t salt = 1;                // another break of the same piece
};

struct Fragment {
	std::shared_ptr<const BodyGrid> grid;
	int32_t lo[3] = { 0, 0, 0 };  // its corner in the piece's voxels
	double mid[3] = { 0, 0, 0 };  // its middle of mass, in the piece's voxels (the materials' weights counted)
};

// One fragment (the piece itself) when it cannot be broken so.
void break_grid(const BodyGrid &g, const BreakPattern &p, std::vector<Fragment> &out);

} // namespace vox
