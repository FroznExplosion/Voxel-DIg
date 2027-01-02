// Engine-agnostic. NO Godot headers here.
#include "core/planet_body.h"

#include "core/planet.h"
#include "core/terrain_gen.h"

#include <algorithm>
#include <cmath>
#include <cstdio>

namespace vox {

namespace {
thread_local PlanetBody g_body;

constexpr uint32_t c565(uint32_t m, uint32_t r, uint32_t g, uint32_t b) {
	return (((r * 31u + 127u) / 255u) << 11) | (((g * 63u + 127u) / 255u) << 5) | ((b * 31u + 127u) / 255u) | (m << 16);
}

struct Colours {
	uint32_t top[ROW_COUNT][4];
	uint32_t under[2];
	uint32_t bands[6];
};
constexpr uint32_t G = GMAT_GRASS, D = GMAT_DIRT, R = GMAT_ROCK, S = GMAT_SAND, W = GMAT_SNOW, I = GMAT_ICE;

constexpr Colours COLOURS[THEME_COUNT] = {
	{},
	// Green: meadows; red badlands in steps; dark moors. Snow up high, beaches; a mountain with a lake of its own.
	{ {
			{ c565(G, 86, 140, 60), c565(G, 98, 152, 64), c565(G, 76, 128, 54), c565(G, 112, 156, 72) },
			{ c565(S, 196, 112, 66), c565(S, 184, 98, 58), c565(S, 208, 128, 78), c565(S, 190, 106, 60) },
			{ c565(G, 62, 92, 54), c565(G, 78, 84, 62), c565(G, 54, 82, 52), c565(G, 92, 86, 66) },
			{ c565(W, 236, 240, 246), c565(W, 222, 228, 238), c565(W, 240, 243, 248), c565(W, 228, 233, 242) },
			{ c565(S, 204, 186, 140), c565(S, 190, 172, 128), c565(S, 210, 194, 150), c565(S, 196, 178, 134) },
			{ c565(R, 110, 104, 98), c565(R, 96, 92, 88), c565(R, 120, 112, 104), c565(R, 88, 84, 82) },
			{ c565(R, 128, 124, 118), c565(R, 128, 124, 118), c565(R, 140, 132, 122), c565(R, 118, 114, 110) } },
			{ c565(D, 120, 86, 58), c565(D, 110, 78, 52) },
			{ c565(R, 150, 128, 108), c565(R, 178, 150, 112), c565(R, 120, 104, 96), c565(R, 196, 170, 130), c565(R, 134, 112, 90), c565(R, 160, 146, 132) } },
	// Ice: snow fields; glaciers, cracked; crags of dark rock. Frozen lakes; a warm crater, mossy, with open water.
	{ {
			{ c565(W, 232, 238, 246), c565(W, 220, 228, 240), c565(W, 240, 244, 250), c565(W, 226, 233, 243) },
			{ c565(I, 150, 196, 222), c565(I, 132, 184, 216), c565(I, 170, 208, 230), c565(I, 142, 190, 220) },
			{ c565(R, 92, 98, 110), c565(R, 80, 86, 98), c565(W, 214, 222, 234), c565(R, 102, 108, 120) },
			{ c565(W, 244, 247, 252), c565(W, 236, 241, 249), c565(W, 248, 250, 254), c565(W, 240, 244, 250) },
			{ c565(I, 176, 212, 232), c565(I, 168, 206, 228), c565(I, 186, 218, 236), c565(I, 172, 209, 230) },
			{ c565(G, 92, 122, 62), c565(G, 104, 130, 66), c565(D, 84, 72, 60), c565(G, 120, 128, 58) },
			{ c565(I, 128, 172, 204), c565(R, 96, 104, 118), c565(I, 142, 182, 210), c565(R, 88, 96, 110) } },
			{ c565(W, 214, 222, 234), c565(W, 204, 214, 228) },
			{ c565(R, 96, 104, 118), c565(I, 126, 170, 202), c565(R, 84, 92, 106), c565(R, 110, 118, 132), c565(I, 142, 184, 212), c565(R, 90, 96, 108) } },
	// Desert: dunes; table mountains; dark gravel. Salt flats; an oasis.
	{ {
			{ c565(S, 222, 184, 116), c565(S, 214, 174, 106), c565(S, 230, 194, 128), c565(S, 218, 178, 110) },
			{ c565(S, 198, 110, 62), c565(S, 184, 96, 54), c565(S, 210, 126, 74), c565(S, 190, 102, 58) },
			{ c565(D, 122, 96, 76), c565(D, 108, 84, 68), c565(R, 136, 110, 88), c565(D, 114, 90, 72) },
			{ c565(S, 176, 84, 50), c565(S, 164, 76, 46), c565(S, 188, 94, 56), c565(S, 170, 80, 48) },
			{ c565(S, 238, 232, 220), c565(S, 228, 222, 208), c565(S, 244, 240, 230), c565(S, 232, 226, 214) },
			{ c565(G, 82, 142, 58), c565(G, 96, 152, 62), c565(G, 72, 130, 54), c565(S, 210, 178, 118) },
			{ c565(R, 176, 96, 58), c565(R, 162, 86, 52), c565(R, 190, 108, 66), c565(R, 168, 90, 54) } },
			{ c565(S, 204, 160, 98), c565(S, 194, 150, 90) },
			{ c565(R, 190, 112, 70), c565(R, 210, 146, 94), c565(R, 164, 88, 56), c565(R, 222, 170, 116), c565(R, 176, 98, 62), c565(R, 200, 128, 82) } },
	// Ash: black lava; grey ash; yellow sulphur. Glassy flats; the great volcano, red inside.
	{ {
			{ c565(R, 48, 44, 46), c565(R, 40, 37, 40), c565(R, 58, 52, 52), c565(R, 44, 40, 42) },
			{ c565(S, 112, 106, 104), c565(S, 100, 95, 94), c565(S, 124, 118, 114), c565(S, 106, 100, 99) },
			{ c565(S, 196, 176, 72), c565(S, 178, 150, 62), c565(S, 210, 194, 96), c565(D, 150, 104, 58) },
			{ c565(S, 84, 78, 78), c565(S, 74, 69, 70), c565(S, 94, 87, 86), c565(S, 80, 74, 74) },
			{ c565(R, 34, 32, 38), c565(R, 30, 28, 34), c565(R, 40, 37, 44), c565(R, 32, 30, 36) },
			{ c565(R, 122, 44, 30), c565(R, 98, 36, 28), c565(R, 148, 58, 32), c565(R, 70, 36, 32) },
			{ c565(R, 62, 54, 54), c565(R, 52, 46, 47), c565(R, 86, 54, 46), c565(R, 56, 49, 50) } },
			{ c565(S, 88, 82, 82), c565(S, 78, 73, 74) },
			{ c565(R, 58, 52, 54), c565(R, 92, 56, 46), c565(R, 46, 42, 46), c565(R, 104, 92, 84), c565(R, 52, 47, 50), c565(R, 74, 62, 60) } },
	// Moon: pale highlands; dark seas of lava; bright dust. A great crater.
	{ {
			{ c565(S, 156, 154, 150), c565(S, 146, 144, 141), c565(S, 166, 164, 160), c565(S, 150, 148, 145) },
			{ c565(S, 88, 88, 92), c565(S, 80, 80, 84), c565(S, 96, 96, 100), c565(S, 84, 84, 88) },
			{ c565(S, 204, 202, 196), c565(S, 192, 190, 185), c565(S, 212, 210, 205), c565(S, 198, 196, 190) },
			{ c565(S, 182, 180, 175), c565(S, 172, 170, 166), c565(S, 190, 188, 183), c565(S, 176, 174, 170) },
			{ c565(S, 82, 82, 86), c565(S, 76, 76, 80), c565(S, 90, 90, 94), c565(S, 79, 79, 83) },
			{ c565(S, 198, 196, 190), c565(S, 184, 182, 177), c565(S, 168, 166, 162), c565(S, 176, 174, 169) },
			{ c565(R, 128, 126, 124), c565(R, 118, 116, 114), c565(R, 138, 136, 133), c565(R, 122, 120, 118) } },
			{ c565(S, 136, 134, 131), c565(S, 128, 126, 123) },
			{ c565(R, 112, 110, 110), c565(R, 130, 128, 126), c565(R, 98, 97, 98), c565(R, 142, 139, 135), c565(R, 106, 104, 104), c565(R, 122, 119, 117) } },
	// Asteroid: brown stone; dark carbon; rusty metal.
	{ {
			{ c565(R, 124, 108, 94), c565(R, 112, 98, 86), c565(R, 136, 118, 102), c565(R, 118, 102, 90) },
			{ c565(R, 66, 62, 62), c565(R, 58, 55, 56), c565(R, 76, 71, 70), c565(R, 62, 58, 58) },
			{ c565(R, 148, 102, 74), c565(R, 132, 88, 64), c565(R, 164, 118, 88), c565(R, 140, 94, 68) },
			{ c565(R, 150, 134, 118), c565(R, 138, 123, 108), c565(R, 162, 146, 128), c565(R, 144, 128, 113) },
			{ c565(S, 104, 94, 86), c565(S, 96, 87, 80), c565(S, 112, 102, 93), c565(S, 100, 90, 83) },
			{ c565(S, 170, 156, 138), c565(S, 156, 143, 127), c565(S, 142, 130, 116), c565(S, 150, 138, 122) },
			{ c565(R, 100, 88, 78), c565(R, 90, 80, 72), c565(R, 110, 97, 86), c565(R, 95, 84, 75) } },
			{ c565(R, 104, 92, 82), c565(R, 96, 85, 76) },
			{ c565(R, 92, 82, 76), c565(R, 110, 96, 84), c565(R, 78, 72, 70), c565(R, 124, 104, 88), c565(R, 86, 77, 72), c565(R, 102, 88, 78) } },
};

inline int32_t ramp(int32_t v, int32_t from, int sh) {
	return std::clamp((v - from) >> sh, 0, 256);
}

// How much of a place is country B and C (0..256 each, together no more). `border`: for the colours, which mix along a
// border; the ground there goes over smoothly.
void countries(uint32_t seed, const int32_t p[3], bool border, int32_t &b, int32_t &c) {
	const int sh = g_body.shift;
	const int32_t ragged = border ? (body_noise3(seed, p, 7, 1008) - 32768) >> 4 : 0;
	b = ramp(body_noise3(seed, p, 15 - sh, 1006) - 32768 + ragged, 3500, 4);
	c = (ramp(body_noise3(seed, p, 15 - sh, 1007) - 32768 - ragged, 3500, 4) * (256 - b)) >> 8;
}

// 256 times the square of how far p is from the landmark's middle, over its radius.
int32_t mark_at(const int32_t p[3]) {
	int64_t d2 = 0;
	for (int k = 0; k < 3; ++k) {
		const int64_t d = p[k] - g_body.mark[k];
		d2 += d * d;
	}
	const int64_t r = int64_t(g_body.mark_r) * 4;
	return int32_t(std::min<int64_t>(d2 * 256 / (r * r), 100000));
}

// Flat steps with steep sides, 7 m high.
int32_t steps(int32_t h) {
	const int32_t k = h >= 0 ? h / 140 : -((-h + 139) / 140), f = (h - k * 140) * 256 / 140;
	return k * 140 + ((f < 192 ? f / 6 : 32 + (f - 192) * 224 / 64) * 140 >> 8);
}

// A crater in some cells of 2^cl voxels: a bowl and its rim.
int32_t crater(uint32_t seed, const int32_t p[3], int cl, uint32_t salt) {
	const int s = cl + 2;
	const int32_t cell[3] = { p[0] >> s, p[1] >> s, p[2] >> s };
	const uint32_t h = body_hash5(seed, cell[0], cell[1], cell[2], salt);
	if ((h & 255u) >= 170u) {
		return 0;
	}
	const int32_t size = 1 << s, r = size / 128 * (20 + int32_t((h >> 8) & 15u)), room = size - 3 * r;
	const uint32_t q = body_hash5(seed, cell[0], cell[1], cell[2], salt + 1);
	int64_t d2 = 0;
	for (int k = 0; k < 3; ++k) {
		const int64_t d = p[k] - (cell[k] * size + r * 3 / 2 + int32_t(int64_t((q >> (10 * k)) & 1023u) * room / 1024));
		d2 += d * d;
	}
	const int64_t u = d2 * 256 / (int64_t(r) * r);
	const int32_t deep = r / 14, rim = r / 40;  // (r is in quarter voxels)
	if (u < 256) {
		return -int32_t((deep * (256 - u)) >> 8) + int32_t((rim * u) >> 8);
	}
	return u < 576 ? int32_t(rim * (576 - u) / 320) : 0;
}
} // namespace

const PlanetBody &planet_body() {
	return g_body;
}

PlanetState planet_state() {
	PlanetState s;
	s.body = g_body;
	s.radius_m = PLANET_RADIUS_M;
	s.r0_m = PLANET_R0_M;
	s.t_max = PLANET_T_MAX;
	s.face_half = PLANET_FACE_HALF;
	s.floor_y = PLANET_FLOOR_Y;
	s.noise_radius = PLANET_NOISE_RADIUS;
	return s;
}

void set_planet_state(const PlanetState &s) {
	g_body = s.body;
	PLANET_RADIUS_M = s.radius_m;
	PLANET_R0_M = s.r0_m;
	PLANET_T_MAX = s.t_max;
	PLANET_FACE_HALF = s.face_half;
	PLANET_FLOOR_Y = s.floor_y;
	PLANET_NOISE_RADIUS = s.noise_radius;
}

PlanetRecipe planet_recipe(int theme) {
	PlanetRecipe r;
	r.shape = r.look = std::clamp(theme, 0, THEME_COUNT - 1);
	constexpr int MARKS[THEME_COUNT] = { MARK_NONE, MARK_MOUNTAIN, MARK_HOLLOW, MARK_HOLLOW, MARK_MOUNTAIN, MARK_CRATER, MARK_CRATER };
	r.mark = MARKS[r.shape];
	r.air = r.shape <= THEME_ASH ? r.shape : 0;
	r.ore = r.shape == THEME_ASTEROID ? ORE_RICH : ORE_SOME;
	r.sea = r.shape == THEME_GREEN;
	return r;
}

void set_planet_body(int theme, double radius_m) {
	set_planet_body(planet_recipe(theme), radius_m);
}

void set_planet_body(const PlanetRecipe &recipe, double radius_m) {
	PlanetBody b;
	b.recipe = recipe;
	b.theme = std::clamp(recipe.shape, 0, THEME_COUNT - 1);
	if (b.theme != THEME_HOME) {
		b.recipe.look = std::clamp(recipe.look, 1, THEME_COUNT - 1);
		b.recipe.mark = std::clamp(recipe.mark, 0, MARK_COUNT - 1);
		b.recipe.caves = std::clamp(recipe.caves, 0, CAVES_COUNT - 1);
		b.recipe.air = std::clamp(recipe.air, 0, int(THEME_ASH));
		b.recipe.ore = std::clamp(recipe.ore, 0, ORE_COUNT - 1);
	}
	b.radius_m = b.theme == THEME_HOME ? 2000.0 : std::clamp(radius_m, 3.0, 2000.0);
	PLANET_RADIUS_M = b.radius_m;
	PLANET_FACE_HALF = int32_t(std::lround(b.radius_m * 32768.0 / 2000.0));
	PLANET_R0_M = b.radius_m - PLANET_SEA_Y * PLANET_VOXEL_M;
	PLANET_NOISE_RADIUS = int32_t(std::lround(b.radius_m / PLANET_VOXEL_M * (1 << PLANET_NOISE_SHIFT)));
	PLANET_T_MAX = b.theme != THEME_HOME && b.radius_m <= 400.0 ? 1.9 : 1.3;
	PLANET_FLOOR_Y = PLANET_SEA_Y - int32_t(std::min(300.0, 0.5 * b.radius_m) / PLANET_VOXEL_M);
	if (b.theme != THEME_HOME) {
		const double vox = b.radius_m / PLANET_VOXEL_M;
		b.shift = std::clamp(int(std::lround(std::log2(2000.0 / b.radius_m))), 0, b.radius_m < 30.0 ? 9 : 5);
		const int sh = b.shift;
		const bool rock = b.theme == THEME_ASTEROID;
		b.sea = b.recipe.sea;
		b.air = b.recipe.air > 0;
		if (rock) {
			b.lump_log2 = std::min(14, int(std::floor(std::log2(vox))));  // (the GPU's noise holds cells up to 2^16)
			b.lump = int32_t(std::min(vox * 0.30, 1600.0));  // (with all the rest under PLANET_MAX_Y)
		}
		// A dry planet's ground is all over the sea's level, or there would be sea in its hollows.
		b.flat = SEA_LEVEL + (b.radius_m < 30.0 ? std::clamp(int32_t(vox / 5), 24, 100) : 100);
		b.mark_floor = std::min(SEA_LEVEL + SEA_SEAL + 10, b.flat - 10);
		b.base = b.sea ? SEA_LEVEL - (100 >> sh) : b.flat + (1700 >> sh) + b.lump * 7 / 10;
		b.high = b.sea ? SEA_LEVEL + (2300 >> sh) : b.base + (1500 >> sh) + b.lump / 2;
		// The cells are as wide as they are high on its ground, not on the sea's sphere under it.
		PLANET_FACE_HALF = int32_t(std::lround((b.radius_m + std::max(0, b.base - SEA_LEVEL) * PLANET_VOXEL_M) * 32768.0 / 2000.0));
		// The landmark is on the day side.
		const double m[3] = { 0.50, 0.66, 0.56 }, len = std::sqrt(0.50 * 0.50 + 0.66 * 0.66 + 0.56 * 0.56);
		for (int k = 0; k < 3; ++k) {
			b.mark[k] = int32_t(std::lround(m[k] / len * PLANET_NOISE_RADIUS));
		}
		b.mark_r = int32_t(std::min(140.0, b.radius_m * (rock ? 0.3 : 0.16)) / PLANET_VOXEL_M);
		b.cave_depth = int32_t(std::min(1200.0, 0.35 * vox));
		b.cave_fade = b.cave_depth - std::min(200, b.cave_depth / 4);
		b.cavern_high = int32_t(std::min(480.0, b.radius_m * 2.2));
		constexpr uint32_t SHARE[ORE_COUNT] = { 30, 88, 170 };
		b.ore_share = SHARE[b.recipe.ore];
		if (b.recipe.caves == CAVES_NONE) {
			b.cave_depth = 0;
			b.cave_fade = -10000;
		} else if (b.recipe.caves == CAVES_GALLERIES) {
			b.cavern_high = 0;
		} else if (b.recipe.caves == CAVES_VAST) {
			b.cavern_from = 39000;
		}
	}
	if (b.theme != THEME_HOME) {
		// The air: thinner over a small planet, and as much denser, so that the sky has its colour.
		constexpr double BETA[5][3] = { {}, { 1.1, 2.6, 6.2 }, { 1.3, 2.9, 6.0 }, { 4.2, 3.2, 2.2 }, { 3.6, 2.5, 1.9 } };
		const double a = std::pow(b.radius_m / 2000.0, 0.6);
		b.air_top = b.air ? 600.0 * a : 1.0;
		b.air_high = b.air ? 140.0 * a : 1.0;
		for (int k = 0; k < 3; ++k) {
			b.air_beta[k] = BETA[b.recipe.air][k] * 1e-4 / a;
		}
	}
	g_body = b;
}

int32_t theme_height(uint32_t seed, const int32_t p[3], int level) {
	const PlanetBody &b = g_body;
	const int sh = b.shift;
	auto n = [&](int cl, uint32_t k, int32_t amp) { return cl >= level + 1 ? ((body_noise3(seed, p, cl + 2, 1000u + k) - 32768) * amp) >> 15 : 0; };
	auto away = [&](int cl, uint32_t k) { return std::abs(body_noise3(seed, p, cl + 2, 1000u + k) - 32768); };
	int32_t h = b.base + n(14 - sh, 0, 2400 >> sh) + n(12 - sh, 1, 1100 >> sh) + n(10 - sh, 2, 320 >> sh);
	if (10 - sh > 8) {
		h += n(8, 3, 90);
	}
	if (10 - sh > 6) {
		h += n(6, 4, 14);
	}
	h += n(4, 5, 2);
	int32_t wb, wc;
	countries(seed, p, false, wb, wc);
	const int32_t wa = 256 - wb - wc;
	switch (b.theme) {
		case THEME_GREEN:
			h += ((300 >> sh) * wb) >> 8;
			h += ((steps(h) - h) * wb) >> 8;
			h += (n(7, 9, 50) * wc) >> 8;
			break;
		case THEME_ICE: {
			h += ((500 >> sh) * wb) >> 8;
			const int32_t crack = away(8, 9);
			if (crack < 1800) {
				h -= (((1800 - crack) * 80 / 1800) * wb) >> 8;
			}
			const int32_t crag = (32768 - away(8, 10)) >> 7;
			h += ((((crag * crag) >> 8) * (600 >> sh) >> 8) * wc) >> 8;
			break;
		}
		case THEME_DESERT: {
			const int32_t dune = (32768 - away(8, 9)) >> 7;
			h += (((dune * dune * 100) >> 16) * wa) >> 8;
			h += ((700 >> sh) * wb) >> 8;
			h += ((steps(h) - h) * wb) >> 8;
			h += (n(6, 10, 24) * wc) >> 8;
			break;
		}
		case THEME_ASH:
			h += (n(5, 9, 14) * wa) >> 8;
			h += ((steps(h) - h) * wc) >> 8;
			break;
		case THEME_MOON:
			h -= ((500 >> sh) * wb) >> 8;
			break;
		default:
			h += n(b.lump_log2, 11, b.lump);
			break;
	}
	if (b.theme >= THEME_MOON) {
		for (int k = 0; k < 3; ++k) {
			const int cl = 13 - sh - 2 * k;
			if (cl >= 5) {
				h += crater(seed, p, cl, 1100u + uint32_t(k) * 2u);
			}
		}
	}
	if (!b.sea && h < b.flat) {
		h = b.flat - std::min(20, (b.flat - h) >> 5);
	}
	const int32_t u = b.recipe.mark == MARK_NONE ? 576 : mark_at(p);
	if (u < 576) {
		const int32_t r = b.mark_r;
		if (b.recipe.mark == MARK_MOUNTAIN) {  // a mountain with a crater in its top
			h += int32_t(int64_t(r * 3 / 5) * (576 - u) * (576 - u) / (576 * 576));
			if (u < 24) {
				h -= (r / 3) * (24 - u) / 24;
			}
		} else if (b.recipe.mark == MARK_CRATER) {  // a great crater, a peak in its middle
			if (u < 256) {
				h += -((r / 5) * (256 - u) >> 8) + ((r / 14) * u >> 8);
				if (u < 16) {
					h += (r / 8) * (16 - u) / 16;
				}
				h = std::max(h, b.mark_floor);
			} else {
				h += (r / 14) * (576 - u) / 320;
			}
		} else if (u < 256) {  // a hollow down to the water
			const int32_t floor = SEA_LEVEL - 120, v = (u * u) >> 8;
			h = floor + int32_t((int64_t(h - floor) * v) >> 8);
		}
	}
	return h;
}

uint32_t theme_top(uint32_t seed, const int32_t p[3], int32_t h, bool steep) {
	const PlanetBody &b = g_body;
	int row = ROW_A;
	const uint32_t shade = (body_noise3(seed, p, 5, 110) > 32768 ? 1u : 0u) | (body_noise3(seed, p, 5, 111) > 32768 ? 2u : 0u);
	if (steep) {
		row = ROW_CLIFF;
		if (b.recipe.look == THEME_GREEN) {  // the badlands are red all the way down
			int32_t wb, wc;
			countries(seed, p, true, wb, wc);
			row = wb > 128 ? ROW_B : ROW_CLIFF;
		}
	} else if (b.sea && h < SEA_LEVEL + SEA_BEACH) {
		row = ROW_FLAT;
	} else if (b.recipe.mark != MARK_NONE && mark_at(p) < (b.recipe.look == THEME_GREEN && b.recipe.mark == MARK_MOUNTAIN ? 60 : 256)) {
		row = ROW_MARK;
	} else if (!b.sea && h <= b.flat) {
		row = ROW_FLAT;
	} else if (h > b.high + ((body_noise3(seed, p, 8, 7) >> 8) * 4 >> b.shift)) {
		row = ROW_HIGH;
	} else {
		int32_t wb, wc;
		countries(seed, p, true, wb, wc);
		row = wb > 128 ? ROW_B : (wc > 128 ? ROW_C : ROW_A);
	}
	return COLOURS[b.recipe.look].top[row][shade];
}

uint32_t theme_under(uint32_t seed, const int32_t p[3]) {
	return COLOURS[g_body.recipe.look].under[body_noise3(seed, p, 4, 114) > 32768 ? 1 : 0];
}

uint32_t theme_band(uint32_t i) {
	return COLOURS[g_body.recipe.look].bands[i];
}

std::string planet_body_defines() {
	const PlanetBody &b = g_body;
	if (b.theme == THEME_HOME) {
		return std::string();
	}
	std::string out;
	char line[256];
	auto num = [&](const char *name, int64_t v) {
		std::snprintf(line, sizeof(line), "#define %s (%lld)\n", name, static_cast<long long>(v));
		out += line;
	};
	auto real = [&](const char *name, double v) {
		std::snprintf(line, sizeof(line), "#define %s (%.6f)\n", name, v);
		out += line;
	};
	real("PL_RADIUS_M", PLANET_RADIUS_M);
	real("PL_FACE_HALF", PLANET_FACE_HALF);
	real("PL_R0_M", PLANET_R0_M);
	real("PL_NOISE_R", PLANET_NOISE_RADIUS);
	real("PL_R0_VOX", PLANET_R0_M / PLANET_VOXEL_M);
	num("TG_ORE_GOLD_R", (int64_t(std::floor(PLANET_R0_M / PLANET_VOXEL_M + 0.5)) + 4400) * 4);
	out += "#define TG_ORE_SHARE " + std::to_string(b.ore_share) + "u\n";
	num("TG_CAVE_DEEP", b.cave_depth);
	num("TG_CAVE_FADE", b.cave_fade);
	num("TG_CAVERN_HIGH", b.cavern_high);
	num("TG_CAVERN_FROM", b.cavern_from);
	num("PL_REACH", int64_t(PLANET_T_MAX * PLANET_FACE_HALF) / 32 * 32);  // (whole cells of every ring)
	real("PL_T_MAX", PLANET_T_MAX);
	num("TH_LOOK", b.recipe.look);
	num("TH_MARK_KIND", b.recipe.mark);
	num("TH_MARK_FLOOR", b.mark_floor);
	num("TG_THEME", b.theme);
	num("TH_SHIFT", b.shift);
	num("TH_BASE", b.base);
	num("TH_FLAT", b.flat);
	num("TH_HIGH", b.high);
	num("TH_LUMP", b.lump);
	num("TH_LUMP_LOG2", b.lump_log2);
	num("TH_SEA", b.sea ? 1 : 0);
	num("TH_MARK_R", b.mark_r);
	std::snprintf(line, sizeof(line), "#define TH_MARK ivec3(%d, %d, %d)\n", b.mark[0], b.mark[1], b.mark[2]);
	out += line;
	auto list = [&](const char *name, const uint32_t *v, int n) {
		out += std::string("#define ") + name + " uint[" + std::to_string(n) + "](";
		for (int k = 0; k < n; ++k) {
			out += (k ? ", " : "") + std::to_string(v[k]) + "u";
		}
		out += ")\n";
	};
	const Colours &c = COLOURS[b.recipe.look];
	list("TH_TOP", &c.top[0][0], ROW_COUNT * 4);
	list("TH_UNDER", c.under, 2);
	list("TH_BANDS", c.bands, 6);
	real("ATM_TOP", b.air_top);
	real("ATM_H", b.air_high);
	std::snprintf(line, sizeof(line), "#define ATM_BETA_V vec3(%.8f, %.8f, %.8f)\n", b.air_beta[0], b.air_beta[1], b.air_beta[2]);
	out += line;
	const double a = std::pow(b.radius_m / 2000.0, 0.6);
	const int32_t cone = b.recipe.mark == MARK_MOUNTAIN ? b.mark_r * 3 / 5 : 0;
	const double hills = (b.base - SEA_LEVEL + (2600 >> b.shift) + b.lump + cone) * PLANET_VOXEL_M + 15.0;
	const double low = std::max(290.0 * a, hills);
	real("CLOUD_LOW", low);
	real("CLOUD_HIGH", low + 140.0 * a);
	real("CLOUD_WIDE", 640.0 * a);
	real("CLOUD_THICK", 0.055 / a);
	return out;
}

} // namespace vox
