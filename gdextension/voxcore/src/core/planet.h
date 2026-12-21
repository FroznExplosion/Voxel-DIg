// Engine-agnostic. NO Godot headers here.
//
// The planet's grid (Docs/PlanetPlan.md section 2): a cubed sphere. Each of the six cube faces is a
// flat voxel grid in its own coordinates (x, y, z) = (a, radial, b): a and b across the face, y away
// from the core. Storage, rings, generation, edits and the march's column skip all work in that grid;
// only the map to the world is curved. Mirrored in shaders/planet.glslinc: change both together.
//
//  - Across a face: x = tan(THETA t) / tan(THETA), t = a / FACE_HALF in [-1, 1] on the face. THETA 0.57
//    keeps cells square to 1.6% over the whole face (gnomonic is 1.414:1 at the edges, equiangular
//    too), with a closed-form inverse (atan). Cells are 0.59..0.89 x the face's mean angle wide: at the
//    sea's radius, 3.6..5.4 cm. A face's grid runs on past its edges (t past 1), still near square
//    (2.7% at t = 1.1): the rings around the camera use the grid of the face under it there.
//  - Up: y in level-0 voxels (5 cm), y = SEA_LEVEL (3600, terrain_gen.h) at PLANET_RADIUS_M.
//  - The planet's centre is the world origin; world positions are metres.
#pragma once

#include <cmath>
#include <cstdint>

namespace vox {

constexpr double PLANET_RADIUS_M = 2000.0;   // the sea's radius
constexpr int32_t PLANET_FACE_HALF = 32768;  // level-0 cells from a face's centre to its edge
constexpr double PLANET_THETA = 0.57;
constexpr double PLANET_VOXEL_M = 0.05;      // radial size of a level-0 cell (VOXEL_SIZE_M)
constexpr int32_t PLANET_SEA_Y = 3600;       // terrain_gen.h SEA_LEVEL
// The radius (metres) at y = 0: the sea's radius less SEA_LEVEL voxels.
constexpr double PLANET_R0_M = PLANET_RADIUS_M - PLANET_SEA_Y * PLANET_VOXEL_M;
// Bedrock: nothing is generated or dug below this y (0.85 of the radius: Docs/PlanetPlan.md 2).
constexpr int32_t PLANET_FLOOR_Y = -2400;
// A face's grid is used up to this far past its edge (|t| <= PLANET_T_MAX): further out it is air.
constexpr double PLANET_T_MAX = 1.3;
// A column past a face grid's reach: no ground at all (far under the bedrock).
constexpr int32_t PLANET_AIR_HEIGHT = -1000000;
// The planet's heights are sampled on the sea's sphere in quarter voxels (160,000 = 2000 m): in whole
// voxels neighbouring columns (4.6 cm apart) rounded to the same point or skipped one, and the heights
// stepped by twice as much (speckles of cliff rock on slopes). The octaves' cells are 4x too.
constexpr int32_t PLANET_NOISE_RADIUS = 160000;
constexpr int PLANET_NOISE_SHIFT = 2;  // octave cell_log2 + this
// No planet ground is higher than this y (base 2900 + octaves 3937 + mountains 6000, with room).
constexpr int32_t PLANET_MAX_Y = 14000;

struct PlanetFace {
	double n[3], u[3], v[3];  // normal, the grid's x and z directions on the face (v = u x n)
};

// Faces 0..5: +X, -X, +Y, -Y, +Z, -Z. u x n = v keeps (u, n, v) right-handed like (x, y, z).
inline const PlanetFace &planet_face(int f) {
	static const PlanetFace F[6] = {
		{ { 1, 0, 0 }, { 0, 0, -1 }, { 0, -1, 0 } },
		{ { -1, 0, 0 }, { 0, 0, 1 }, { 0, -1, 0 } },
		{ { 0, 1, 0 }, { 1, 0, 0 }, { 0, 0, 1 } },
		{ { 0, -1, 0 }, { 1, 0, 0 }, { 0, 0, -1 } },
		{ { 0, 0, 1 }, { 1, 0, 0 }, { 0, -1, 0 } },
		{ { 0, 0, -1 }, { -1, 0, 0 }, { 0, -1, 0 } },
	};
	return F[f];
}

inline double planet_warp(double t) {
	return std::tan(PLANET_THETA * t) / std::tan(PLANET_THETA);
}

inline double planet_unwarp(double x) {
	return std::atan(x * std::tan(PLANET_THETA)) / PLANET_THETA;
}

// The face a direction (or position) belongs to: its largest component.
inline int planet_face_of(const double p[3]) {
	const double ax = std::fabs(p[0]), ay = std::fabs(p[1]), az = std::fabs(p[2]);
	if (ax >= ay && ax >= az) {
		return p[0] >= 0 ? 0 : 1;
	}
	if (ay >= az) {
		return p[1] >= 0 ? 2 : 3;
	}
	return p[2] >= 0 ? 4 : 5;
}

// Unit direction of grid point (a, b) (level-0 cells, continuous) on face f.
inline void planet_dir(int f, double a, double b, double out[3]) {
	const PlanetFace &F = planet_face(f);
	const double x = planet_warp(a / PLANET_FACE_HALF), y = planet_warp(b / PLANET_FACE_HALF);
	double len2 = 0;
	for (int k = 0; k < 3; ++k) {
		out[k] = F.n[k] + x * F.u[k] + y * F.v[k];
		len2 += out[k] * out[k];
	}
	const double inv = 1.0 / std::sqrt(len2);
	for (int k = 0; k < 3; ++k) {
		out[k] *= inv;
	}
}

inline double planet_radius_at(double y) {
	return PLANET_R0_M + y * PLANET_VOXEL_M;
}

// Grid (a, y, b) of face f (level-0 cells, continuous) to world metres.
inline void planet_to_world(int f, const double g[3], double out[3]) {
	double d[3];
	planet_dir(f, g[0], g[2], d);
	const double r = planet_radius_at(g[1]);
	for (int k = 0; k < 3; ++k) {
		out[k] = d[k] * r;
	}
}

// World metres to grid (a, y, b) of face f. False where the face's grid does not reach (behind it).
inline bool planet_to_grid(int f, const double p[3], double out[3]) {
	const PlanetFace &F = planet_face(f);
	const double dn = p[0] * F.n[0] + p[1] * F.n[1] + p[2] * F.n[2];
	const double len = std::sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
	if (dn <= 1e-9 * len) {
		return false;
	}
	const double x = (p[0] * F.u[0] + p[1] * F.u[1] + p[2] * F.u[2]) / dn;
	const double y = (p[0] * F.v[0] + p[1] * F.v[1] + p[2] * F.v[2]) / dn;
	out[0] = planet_unwarp(x) * PLANET_FACE_HALF;
	out[1] = (len - PLANET_R0_M) / PLANET_VOXEL_M;
	out[2] = planet_unwarp(y) * PLANET_FACE_HALF;
	return true;
}

// Where the planet's height noise is sampled for direction d: the point on the sea's sphere, in
// quarter voxels (rounded: the CPU and GPU agree but for points within float error of a half).
inline void planet_noise_point(const double d[3], int32_t out[3]) {
	for (int k = 0; k < 3; ++k) {
		out[k] = int32_t(std::floor(d[k] * PLANET_NOISE_RADIUS + 0.5));
	}
}

} // namespace vox
