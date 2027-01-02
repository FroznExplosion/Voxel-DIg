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

// (What depends on the planet's size is set by set_planet_body, core/planet_body.h, before anything of the planet is made.)
// Each thread has its own: several planets may live at once (PlanetState, core/planet_body.h).
inline constinit thread_local double PLANET_RADIUS_M = 2000.0;   // the sea's radius
inline constinit thread_local int32_t PLANET_FACE_HALF = 32768;  // level-0 cells from a face's centre to its edge
constexpr double PLANET_THETA = 0.57;
constexpr double PLANET_VOXEL_M = 0.05;      // radial size of a level-0 cell (VOXEL_SIZE_M)
constexpr int32_t PLANET_SEA_Y = 3600;       // terrain_gen.h SEA_LEVEL
// The radius (metres) at y = 0: the sea's radius less SEA_LEVEL voxels.
inline constinit thread_local double PLANET_R0_M = 2000.0 - PLANET_SEA_Y * PLANET_VOXEL_M;
// Bedrock: nothing is dug below this y (0.85 of the radius: Docs/PlanetPlan.md 2; half of a small planet's).
inline constinit thread_local int32_t PLANET_FLOOR_Y = -2400;
// A face's grid is used up to this far past its edge (|t| <= PLANET_T_MAX): further out it is air.
// On a small planet, whose rings reach round it, further (71 degrees from the area's middle): its voxels are then long and thin out
// there, and seen only from afar.
inline constinit thread_local double PLANET_T_MAX = 1.3;
// A column past a face grid's reach: no ground at all (far under the bedrock).
constexpr int32_t PLANET_AIR_HEIGHT = -1000000;
// The planet's heights are sampled on the sea's sphere in quarter voxels (160,000 = 2000 m): in whole
// voxels neighbouring columns (4.6 cm apart) rounded to the same point or skipped one, and the heights
// stepped by twice as much (speckles of cliff rock on slopes). The octaves' cells are 4x too.
inline constinit thread_local int32_t PLANET_NOISE_RADIUS = 160000;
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

// A CHART (Docs/PlanetPlan.md section 12): a face's grid turned to any orientation, so the rings can
// sit on a grid centred under the camera (square cells there) instead of on the nearest cube face
// (cells skewed up to 30 degrees near its corners). The same maths as a face, with its own basis: n
// (the grid's centre direction), u and v (its x and z), u x n = v. Defined by a rotation quaternion
// (x, y, z, w) taking the world's x, y, z axes to u, n x u, n: four float32s, the same on the CPU and
// the GPU (the march and the generation passes get them as push constants), the basis worked out
// from them in double here and in float32 there.
inline PlanetFace planet_chart(const float q[4]) {
	const double x = q[0], y = q[1], z = q[2], w = q[3];
	const double n2 = x * x + y * y + z * z + w * w;
	const double s = n2 > 0.0 ? 2.0 / n2 : 0.0;
	// Columns of the rotation matrix: the images of the x, y and z axes.
	const double cx[3] = { 1 - s * (y * y + z * z), s * (x * y + w * z), s * (x * z - w * y) };
	const double cz[3] = { s * (x * z + w * y), s * (y * z - w * x), 1 - s * (x * x + y * y) };
	PlanetFace c;
	for (int k = 0; k < 3; ++k) {
		c.u[k] = cx[k];
		c.n[k] = cz[k];
	}
	c.v[0] = c.u[1] * c.n[2] - c.u[2] * c.n[1];
	c.v[1] = c.u[2] * c.n[0] - c.u[0] * c.n[2];
	c.v[2] = c.u[0] * c.n[1] - c.u[1] * c.n[0];
	return c;
}

// The quaternion (x, y, z, w) of the rotation with columns u, n x u, n (planet_chart's inverse).
inline void planet_chart_quat(const double u[3], const double n[3], float out[4]) {
	const double m1[3] = { n[1] * u[2] - n[2] * u[1], n[2] * u[0] - n[0] * u[2], n[0] * u[1] - n[1] * u[0] };
	// Rotation matrix R (rows r, columns c): R[r][0] = u[r], R[r][1] = m1[r], R[r][2] = n[r].
	const double m00 = u[0], m11 = m1[1], m22 = n[2];
	double x, y, z, w;
	const double tr = m00 + m11 + m22;
	if (tr > 0.0) {
		const double s = std::sqrt(tr + 1.0) * 2.0;
		w = 0.25 * s;
		x = (m1[2] - n[1]) / s;
		y = (n[0] - u[2]) / s;
		z = (u[1] - m1[0]) / s;
	} else if (m00 > m11 && m00 > m22) {
		const double s = std::sqrt(1.0 + m00 - m11 - m22) * 2.0;
		w = (m1[2] - n[1]) / s;
		x = 0.25 * s;
		y = (m1[0] + u[1]) / s;
		z = (n[0] + u[2]) / s;
	} else if (m11 > m22) {
		const double s = std::sqrt(1.0 + m11 - m00 - m22) * 2.0;
		w = (n[0] - u[2]) / s;
		x = (m1[0] + u[1]) / s;
		y = 0.25 * s;
		z = (n[1] + m1[2]) / s;
	} else {
		const double s = std::sqrt(1.0 + m22 - m00 - m11) * 2.0;
		w = (u[1] - m1[0]) / s;
		x = (n[0] + u[2]) / s;
		y = (n[1] + m1[2]) / s;
		z = 0.25 * s;
	}
	out[0] = float(x);
	out[1] = float(y);
	out[2] = float(z);
	out[3] = float(w);
}

// Face f as a chart's quaternion.
inline void planet_face_quat(int f, float out[4]) {
	const PlanetFace &F = planet_face(f);
	planet_chart_quat(F.u, F.n, out);
}

// Unit direction of grid point (a, b) (level-0 cells, continuous) on chart (or face) F.
inline void planet_dir(const PlanetFace &F, double a, double b, double out[3]) {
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

inline void planet_dir(int f, double a, double b, double out[3]) {
	planet_dir(planet_face(f), a, b, out);
}

inline double planet_radius_at(double y) {
	return PLANET_R0_M + y * PLANET_VOXEL_M;
}

// Grid (a, y, b) of chart (or face) F (level-0 cells, continuous) to world metres.
inline void planet_to_world(const PlanetFace &F, const double g[3], double out[3]) {
	double d[3];
	planet_dir(F, g[0], g[2], d);
	const double r = planet_radius_at(g[1]);
	for (int k = 0; k < 3; ++k) {
		out[k] = d[k] * r;
	}
}

// World metres to grid (a, y, b) of chart (or face) F. False where its grid does not reach (behind it).
inline bool planet_to_grid(const PlanetFace &F, const double p[3], double out[3]) {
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

inline void planet_to_world(int f, const double g[3], double out[3]) {
	planet_to_world(planet_face(f), g, out);
}

inline bool planet_to_grid(int f, const double p[3], double out[3]) {
	return planet_to_grid(planet_face(f), p, out);
}

// Where the planet's height noise is sampled for direction d: the point on the sea's sphere, in
// quarter voxels (rounded: the CPU and GPU agree but for points within float error of a half).
inline void planet_noise_point(const double d[3], int32_t out[3]) {
	for (int k = 0; k < 3; ++k) {
		out[k] = int32_t(std::floor(d[k] * PLANET_NOISE_RADIUS + 0.5));
	}
}

// Where the cave noises are sampled for grid point (a, y, b) of chart F (level-0 cells, continuous), in
// quarter voxels of the world: its direction times its radius, so a cave has one shape whichever area's
// grid it is seen in. `d` is planet_dir(F, a, b).
inline void planet_cave_point(const double d[3], double y, int32_t out[3]) {
	const double r = (PLANET_R0_M / PLANET_VOXEL_M + y) * (1 << PLANET_NOISE_SHIFT);
	for (int k = 0; k < 3; ++k) {
		out[k] = int32_t(std::floor(d[k] * r + 0.5));
	}
}

} // namespace vox
