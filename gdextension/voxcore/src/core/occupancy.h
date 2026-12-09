// Engine-agnostic. NO Godot headers here.
//
// A sector's occupancy as plain bits, and its greedy decomposition into boxes (the terrain collision
// of SystemDesign.md 10 / PerfAndVisuals D16: Jolt static box compounds per sector).
//
// Layout: 64 x 64 rows of 64 bits, row (y, z) at rows[z * 64 + y], bit x = voxel (x, y, z) solid.
// 32 KB per sector; what collision, islands and flood fills read instead of the encoded tree.
#pragma once

#include <cstdint>
#include <vector>

namespace vox {

constexpr int OCC_N = 64;                  // voxels per sector edge (SECTOR_VOX)
constexpr int OCC_ROWS = OCC_N * OCC_N;    // 4096 rows
inline int occ_row(int y, int z) { return z * OCC_N + y; }

struct SectorOccupancy {
	uint64_t rows[OCC_ROWS];
	bool all_empty() const;
	bool all_solid() const;
	uint64_t count() const;
};

// A box [lo, hi) in voxels inside one sector.
struct VoxBox {
	uint8_t lo[3];
	uint8_t hi[3];
};

// Greedy merge order: the first axis after x along which a run is grown, then the last one.
//   XZY: runs along x, grown over z into a flat rectangle, then up (terraces: good for heightfields).
//   XYZ: runs along x, grown up into a wall, then over z.
enum class BoxOrder : int { XZY = 0, XYZ = 1 };

// Exact cover of the solid voxels by disjoint boxes (greedy: each box as long, then deep, then tall
// as it can grow). Appends to `out`.
void decompose_boxes(const SectorOccupancy &occ, std::vector<VoxBox> &out, BoxOrder order = BoxOrder::XZY);

// For probes: true when the boxes cover exactly the solid voxels, each once.
bool boxes_cover_exactly(const SectorOccupancy &occ, const std::vector<VoxBox> &boxes);

} // namespace vox
