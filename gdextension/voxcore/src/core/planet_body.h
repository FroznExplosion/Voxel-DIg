// Engine-agnostic. NO Godot headers here.
//
// WHICH PLANET THIS IS (Docs/PlanetBodies.md): how big, and what its ground is like. The numbers that depend on the size are
// thread_local variables in core/planet.h: each thread works on one planet at a time. Set here (set_planet_body) before anything
// of a planet is made, and kept (PlanetState) by whatever goes on working for it: the worker pools and the renderer put it back
// on their own threads, the main thread changes over with PlanetUse or VoxelPlanet::make_current. The shaders get the numbers as
// defines (planet_body_defines), and the ground's colours with them, so only the shape of the ground is written twice:
// planet_body.cpp and shaders/planet_theme.glslinc.
#pragma once

#include <cstdint>
#include <string>

namespace vox {

enum PlanetTheme : int {
	THEME_HOME = 0,    // the 2 km planet of before: terrain_gen.cpp's own, to the bit
	THEME_GREEN = 1,
	THEME_ICE = 2,
	THEME_DESERT = 3,
	THEME_ASH = 4,
	THEME_MOON = 5,
	THEME_ASTEROID = 6,
	THEME_COUNT = 7,
};

// The rows of the ground's colours: the three kinds of country, high ground, flats (or the beach), the landmark, steep rock.
enum ThemeRow { ROW_A, ROW_B, ROW_C, ROW_HIGH, ROW_FLAT, ROW_MARK, ROW_CLIFF, ROW_COUNT };

// A great landmark, one a planet; caves; air (the numbers of the kinds whose air it is: THEME_GREEN to THEME_ASH).
enum PlanetMark : int { MARK_NONE, MARK_MOUNTAIN, MARK_CRATER, MARK_HOLLOW, MARK_COUNT };
enum PlanetCaves : int { CAVES_NONE, CAVES_GALLERIES, CAVES_ALL, CAVES_VAST, CAVES_COUNT };
enum PlanetOre : int { ORE_POOR, ORE_SOME, ORE_RICH, ORE_COUNT };

// What a planet is made of, every part by itself (the generator: PlanetBodies.recipe). `shape`: a PlanetTheme, whose ground;
// `look`: whose colours and materials.
struct PlanetRecipe {
	int shape = THEME_HOME, look = THEME_HOME;
	int mark = MARK_NONE, caves = CAVES_ALL, air = 0, ore = ORE_SOME;  // air 0: none
	bool sea = false;
};
// The recipe each of the kinds is.
PlanetRecipe planet_recipe(int theme);

struct PlanetBody {
	int theme = THEME_HOME;  // the ground's shape
	PlanetRecipe recipe;
	int32_t mark_floor = 0;  // a great crater goes no deeper
	int32_t cavern_from = 45500;  // (terrain_gen.cpp CAVERN_FROM)
	double radius_m = 2000.0;
	int shift = 0;             // hills are 2^shift times smaller, and lower, than the 2 km planet's
	int32_t base = 0;          // the ground's height where every noise is at its middle
	int32_t flat = 0;          // a dry planet's hollows are filled up to here: salt, ice, old lava
	int32_t high = 0;          // from here on ROW_HIGH
	int32_t lump = 0;          // an asteroid's lumps, voxels
	int lump_log2 = 0;
	int32_t mark[3] = { 0, 0, 0 };  // the landmark's middle (noise points) and radius (voxels)
	int32_t mark_r = 0;
	int32_t cave_depth = 1200, cave_fade = 1000, cavern_high = 480;
	uint32_t ore_share = 88;
	bool sea = true, air = true;
	double air_top = 600.0, air_high = 140.0, air_beta[3] = { 1.1e-4, 2.6e-4, 6.2e-4 };  // shaders/atmosphere.glslinc
};

const PlanetBody &planet_body();
// Before any planet, rings or renderer of it is made. theme 0 and 2000 m: the planet of before.
void set_planet_body(int theme, double radius_m);
void set_planet_body(const PlanetRecipe &recipe, double radius_m);

// All of that of this thread's planet.
struct PlanetState {
	PlanetBody body;
	double radius_m = 2000.0, r0_m = 1820.0, t_max = 1.3;
	int32_t face_half = 32768, floor_y = -2400, noise_radius = 160000;
};
PlanetState planet_state();
void set_planet_state(const PlanetState &s);

// This thread works on another planet for a while.
class PlanetUse {
public:
	explicit PlanetUse(const PlanetState &s) :
			before_(planet_state()) { set_planet_state(s); }
	~PlanetUse() { set_planet_state(before_); }
	PlanetUse(const PlanetUse &) = delete;
	PlanetUse &operator=(const PlanetUse &) = delete;

private:
	PlanetState before_;
};

// As text for the shaders ("" for the planet of before).
std::string planet_body_defines();

// The ground of a theme (not THEME_HOME): TerrainGen::planet_height, planet_value_for, the rock's bands.
int32_t theme_height(uint32_t seed, const int32_t p[3], int level);
uint32_t theme_top(uint32_t seed, const int32_t p[3], int32_t h, bool steep);
uint32_t theme_under(uint32_t seed, const int32_t p[3]);
uint32_t theme_band(uint32_t i);

// terrain_gen.cpp's noise and hash.
int32_t body_noise3(uint32_t seed, const int32_t p[3], int cell_log2, uint32_t salt);
uint32_t body_hash5(uint32_t seed, int32_t x, int32_t y, int32_t z, uint32_t salt);

} // namespace vox
