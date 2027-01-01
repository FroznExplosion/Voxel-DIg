// Engine-agnostic. NO Godot headers here.
//
// Water (Docs/WaterPlan.md, step 1): a sparse layer of water COLUMNS over the level-0 terrain, not a
// terrain material. A column is C x C level-0 voxels (C = 2, 4 or 8: 10, 20 or 40 cm; 4 is the plan's
// default); water heights are in level-0 voxels (5 cm), so a water top lines up with the terrain's
// steps. A column holds up to WATER_SPANS spans of water (a pool in a cave under a lake), each a
// bottom, a depth, a kind and a small counter. Volume is counted in units of one column one voxel
// deep (C x C voxels) and is exactly conserved by the finite rules.
//
// The ground is read as level-0 occupancy through a callback (the simulation region in the game, a
// box world in the probes): a column is blocked at height y when any of its C x C voxels is solid
// there (the highest floor under the column; water is drawn in every open voxel below its top).
// Per sector the blocked bits are kept as one 64-bit word per column (bit = voxel y in the sector).
//
// Two kinds of water (brickcity's BrickFluid on columns, WaterPlan 3.3):
//   - FINITE (spills, buckets, ponds, a dammed lake): conserved. Falls first; sideways through
//     virtual pipes with momentum (WaterPlan step 5, section 10): one flux an edge between
//     neighbouring runs, kept from tick to tick, driven by the difference in level over a few substeps
//     a tick, slowed by friction; a wave crosses many columns a tick. Dry ground counts as a voxel deep
//     (water steps onto it only from 2 voxels up: a 5 cm film stops spreading) and a column keeps its
//     last voxel. Depths keep a 1/256 fraction beside the flux, so volume stays exact. Films one voxel
//     deep thin outward toward the dry edge and dry after 15-45 s (hashed per column; a pond's shore
//     film too, once); a calm body whose top is not level is levelled as one body (flood fill, count,
//     refill from the lowest floor). flow_substeps 0 is the old rule without momentum: sideways to a
//     neighbour 2 or more voxels lower, diff / (N + 1) a tick.
//     Water knows the way down (section 24): on the level it looks for the nearest drop within reach
//     (drop_dirs, a search kept for a while). A film with a drop in reach moves there whole, a column a
//     tick, and leaves nothing behind; deeper water does not spread over dry ground away from the drop
//     until it stands some voxels deep.
//   - SOURCE (a spring; the sea): a fixed top that never runs out. It gives finite water to lower
//     neighbours up to its top, so what it runs into fills up. (FLOWING, Minecraft's stream, is only
//     found in old saves: it is taken away when woken, and the source gives finite water instead.)
// Finite water running into fed water is absorbed (WaterPlan step 3).
//
// The generated sea (WaterPlan 3.2, step 4; core/terrain_gen.h SEA_LEVEL): water as a function, stored
// nowhere. A column whose generated surface is under the sea level is sea; where something wakes it
// (an edit, water beside it) it becomes a SEA source (SOURCE, aux 1) from the floor of its open run
// up to the level, quietly (its neighbours are not woken, so the sea is never filled in as a whole).
// Ground open at the level beside the sea (a channel dug from the shore) becomes sea too, a column a
// tick. Finite water in a sea column's run is absorbed.
//
// Only what changed runs: an active list of columns (a change wakes the column and its 4 neighbours),
// at most `budget_columns` a tick, nearest the focus first; the rest waits for the next tick. A tick
// is two phases over the active columns (decide from the state as it was, then apply), so the result
// does not depend on the order columns are visited in.
//
// Threads: WaterSim itself is single-threaded. tick() may run on a worker while nothing else touches
// the sim (the GDExtension wrapper queues commands meanwhile); the ground callback is then called on
// that worker.
#pragma once

#include "core/occupancy.h"
#include "core/rings.h"

#include <cmath>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace vox {

enum WaterKind : uint8_t {
	WATER_NONE = 0,
	WATER_FINITE = 1,
	WATER_SOURCE = 2,
	WATER_FLOWING = 3,
};

constexpr int WATER_SPANS = 2;
constexpr int WATER_TILE_VOX = 64;  // a tile is a sector's footprint (3.2 m), all heights

struct WaterSpan {
	int32_t bottom = 0;   // lowest water voxel (level-0 y)
	uint16_t depth = 0;   // voxels of water; 0 = no span
	uint8_t kind = WATER_NONE;
	uint8_t aux = 0;      // FLOWING: strength. FINITE film: dry timer (in 2-tick steps).
	int32_t top() const { return bottom + int32_t(depth); }
};
static_assert(sizeof(WaterSpan) == 8, "WaterSpan is 8 bytes");

// The sea's waves (Docs/WaterPlan.md section 18; mirrored in shaders/voxel_water.glsl sea_wave): four
// swells from about the same way, 31 to 6.5 m long, their heights shares of `amp` (metres: the highest
// crest over the level). t is the water pass's clock (seconds, wrapping each hour: each swell's
// frequency is a whole number of cycles an hour, so the wrap is seamless). Returns the surface over
// the level (metres) at world (x, z) metres; `vel` (optional) the water's surface velocity there (m/s,
// x and z: the swell's orbit), `grad` (optional) the surface's slope (dh/dx, dh/dz).
struct SeaSwell {
	float length, share, angle, phase;
};
inline constexpr SeaSwell SEA_SWELLS[4] = {
	{ 31.0f, 0.45f, 0.6f, 0.0f },
	{ 19.0f, 0.28f, 1.05f, 1.7f },
	{ 11.0f, 0.17f, -0.1f, 4.1f },
	{ 6.5f, 0.10f, 1.7f, 2.9f },
};
inline float sea_wave(double x, double z, float t, float amp, float *vel = nullptr, float *grad = nullptr) {
	constexpr double TAU = 6.283185307179586;
	float h = 0.f;
	if (vel) {
		vel[0] = vel[1] = 0.f;
	}
	if (grad) {
		grad[0] = grad[1] = 0.f;
	}
	if (!(amp > 0.f)) {
		return 0.f;
	}
	for (const SeaSwell &w : SEA_SWELLS) {
		const double k = TAU / double(w.length);
		const double cycles = std::round(std::sqrt(9.81 * k) * 3600.0 / TAU);  // whole cycles an hour
		const double omega = TAU * cycles / 3600.0;
		const double dx = std::cos(double(w.angle)), dz = std::sin(double(w.angle));
		const double th = std::fmod(k * (dx * x + dz * z) - omega * double(t) + double(w.phase), TAU);
		const float a = amp * w.share;
		const float s = float(std::sin(th)), c = float(std::cos(th));
		h += a * s;
		if (vel) {
			vel[0] += a * float(omega) * s * float(dx);
			vel[1] += a * float(omega) * s * float(dz);
		}
		if (grad) {
			grad[0] += a * float(k) * c * float(dx);
			grad[1] += a * float(k) * c * float(dz);
		}
	}
	return h;
}

// The planet's waves (Docs/PlanetPlan.md section 17; mirrored in shaders/planet_water.glslinc): five
// swells as plane waves through space, so they run on over every area's grid. `p` metres from the
// planet's centre. A swell fades where it would come straight up through the surface. Returns the
// surface over the level (metres); `vel` (optional) the water's velocity there (m/s, world axes).
struct PlanetSwell {
	float length, share, phase;
	float dir[3];
};
inline constexpr PlanetSwell PLANET_SWELLS[5] = {
	{ 31.0f, 0.34f, 0.0f, { 0.8f, 0.36f, 0.48f } },
	{ 23.0f, 0.26f, 1.7f, { -0.48f, 0.8f, 0.36f } },
	{ 15.0f, 0.18f, 4.1f, { 0.36f, -0.48f, 0.8f } },
	{ 9.0f, 0.13f, 2.9f, { 0.6f, 0.64f, -0.48f } },
	{ 6.0f, 0.09f, 5.3f, { -0.6f, 0.0f, 0.8f } },
};
inline float planet_sea_wave(const double p[3], float t, float amp, float *vel = nullptr) {
	constexpr double TAU = 6.283185307179586;
	const double r = std::sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
	double h = 0.0;
	if (vel) {
		vel[0] = vel[1] = vel[2] = 0.f;
	}
	if (!(amp > 0.f) || r <= 0.0) {
		return 0.f;
	}
	for (const PlanetSwell &w : PLANET_SWELLS) {
		const double k = TAU / double(w.length);
		const double omega = TAU * std::round(std::sqrt(9.81 * k) * 3600.0 / TAU) / 3600.0;
		const double dp = double(w.dir[0]) * p[0] + double(w.dir[1]) * p[1] + double(w.dir[2]) * p[2];
		const double up = dp / r;
		const double a = double(amp) * double(w.share) * (1.0 - up * up);
		const double s = std::sin(std::fmod(k * dp, TAU) - std::fmod(omega * double(t), TAU) + double(w.phase));
		h += a * s;
		if (vel) {
			for (int i = 0; i < 3; ++i) {
				vel[i] += float(a * omega * s * (double(w.dir[i]) - up * p[i] / r));
			}
		}
	}
	return float(h);
}

// A span as the GPU reads it (gpu_layout.h, water buffers): bits 0-19 bottom (signed, level-0 voxels:
// +-26 km), 20-29 depth (voxels; deeper water is drawn 1023 deep, 51 m), 30-31 kind; 0 = no span.
inline uint32_t water_pack_span(const WaterSpan &s) {
	if (s.depth == 0) {
		return 0u;
	}
	const uint32_t d = s.depth > 1023 ? 1023u : s.depth;
	return (uint32_t(s.bottom) & 0xFFFFFu) | (d << 20) | (uint32_t(s.kind & 3u) << 30);
}

// A column's bank (core/water_bank.cpp) as the GPU reads it: bits 0-15 its cells with water, 16-25 its top
// over the tile's bank base (voxels), 26-31 its depth: 1-32 as it is, 32 + k past that 32 + k * k, rounded
// up (into the ground). 0 = none; also where the top is more than 51 m over the base.
inline uint32_t water_pack_bank(uint32_t cells, int32_t top, int32_t depth) {
	if (cells == 0 || top < 0 || top > 1023 || depth <= 0) {
		return 0u;
	}
	uint32_t d = uint32_t(depth);
	if (d > 32) {
		uint32_t k = 1;
		while (k < 31 && 32 + k * k < d) {
			++k;
		}
		d = 32 + k;
	}
	return (cells & 0xFFFFu) | (uint32_t(top) << 16) | (d << 26);
}

// One water tile slot's upload (gpu_layout.h, water buffers): the slot's header and, when it has
// water, its packed columns (empty: only the header is written).
struct WaterUpload {
	uint32_t slot = 0;  // the table entry (gpu_layout.h); its columns go to pool slot header[2] >> 8
	uint32_t header[4] = { 0, 0, 0, 0 };
	std::vector<uint32_t> cols;
};

// A write into the far water buffer (gpu_layout.h, far water): `data` at uint offset `offset`.
struct WaterFarUpload {
	uint32_t offset = 0;
	std::vector<uint32_t> data;
};

// The level-0 occupancy of a sector; false when it is not available (water next to it waits).
using WaterGround = std::function<bool(const IVec3s &sector, SectorOccupancy &out)>;
// The generated surface height of level-0 column (x, z) (level-0 voxels; TerrainGen::height).
using WaterGenHeight = std::function<int32_t(int32_t x, int32_t z)>;
constexpr uint8_t WATER_AUX_SEA = 1;  // a SOURCE span's aux: the sea

struct WaterConfig {
	int column_vox = 4;            // 2, 4, 8 or 16 voxels (10, 20, 40, 80 cm)
	int budget_columns = 100000;   // columns processed a tick at most (0: no limit): a valley flood at 20 cm
	int fall_vox = 10;             // voxels a falling span drops a tick (5 m/s: nothing runs in under it meanwhile; 0: one column width)
	int reach_cm = 320;            // how far water on the level feels a drop (drop_dirs)
	// Section 24: the way down.
	int drop_visits = 20000;       // columns the searches for drops look at in a tick, at most
	int drop_keep_ticks = 60;      // a search's answer is used this long
	int drop_pull = 3;             // voxels deeper water must be to spread over dry ground away from the drop
	int spring_units = 6;          // units a spring gives a tick (12 litres at 20 cm: 7 m^3 a minute)
	int sea_units = 8;             // ... the sea, over each open side of a column under its level
	int64_t spring_cap = 500000;   // no more is given while this much finite water is held (1000 m^3 at 20 cm)
	int dry_ticks_min = 150;       // a film dries after 15-45 s at 10 Hz
	int dry_ticks_max = 450;
	int level_max_columns = 200000;  // a body bigger than this is not levelled as one
	int ground_scan_sectors = 16;  // how far up a ceiling is looked for (51 m: past it the region may end)
	int floor_scan_sectors = 32;   // how far down a floor is (102 m; deeper: run_floor)
	// Finite water's momentum (virtual pipes, Docs/WaterPlan.md section 10). 0: off (step 1's head rule,
	// a column a tick at most); -1: substeps a tick from the deepest water woken (2..16, the pipes'
	// stability); n > 0: n substeps.
	int flow_substeps = -1;
	float flow_tick_s = 0.1f;            // seconds a tick stands for
	float flow_friction = 0.3f;          // 1/s ...
	float flow_friction_shallow = 0.03f; // ... plus this (m/s) over the depth (m): shallow water drags
	float flow_friction_back = 6.f;      // 1/s more for deep water running on slowly against the head: a slosh dies, a flood does not feel it
	float flow_damping = 0.045f;         // what stands against a surface rising faster than the one beside it: short waves
	                                     // die in a few ticks, long ones in seconds (section 25; over 0.05 is not stable)
	float flow_depth_cap_m = 3.f;        // substeps are picked for water up to this deep; deeper water
	                                     // drives its pipes as if ~4 m deep (its waves no faster)
	int flow_max_nodes = 400000;         // pipe nodes a tick at most (further water waits a tick)
	int flow_threads = 4;                // the substeps' threads (the tick's own included; 1: on the tick's thread)
	int flow_parallel_nodes = 16384;     // ... used from this many nodes (fewer are not worth waking them)
	bool banks = true;                   // draw the banks' open voxels wet (core/water_bank.cpp; section 23)
	bool flow_keep_graph = true;         // keep the pipes' nodes and links from tick to tick (section 15; false: made anew each tick)
	int sea_cut_max_columns = 16384;     // a dug sea channel this big is taken to reach the sea (section 22)
};

struct WaterStats {
	int64_t units_added = 0;       // finite units put in
	int64_t units_finite = 0;      // finite units held now (kept as they change)
	int64_t units_sprung = 0;      // finite units springs and the sea gave
	int64_t units_dried = 0;       // films that dried
	int64_t units_displaced = 0;   // finite water ground was filled into
	int64_t units_absorbed = 0;    // finite water fed water took over (a source placed on it, a spill into a stream)
	int64_t units_scooped = 0;     // finite units taken out (buckets: take_finite)
	int64_t overflow_refused = 0;  // a third span was needed in a column: not moved
	uint64_t ticks = 0;
	uint32_t active = 0;           // columns waiting for the next tick
	uint32_t processed_last = 0;   // columns processed by the last tick
	uint32_t carried_last = 0;     // columns over the budget, carried to the next tick
	uint32_t changed_last = 0;     // columns whose water changed in the last tick
	uint32_t ground_waits_last = 0;  // wet columns whose ground was not available (kept active)
	uint32_t drop_searches_last = 0;  // drop_dirs searches run in the last tick
	uint32_t sea_filled_last = 0;  // columns made (or made again) sea in the last tick
	int64_t sea_filled = 0;        // ... in all
	uint64_t sea_cut_checks = 0;   // dug sea columns' searches for the open sea (section 22)
	uint64_t sea_cut_visited = 0;  // ... columns they visited
	uint64_t sea_cut_columns = 0;  // dug sea columns cut off from the sea, made finite water
	int64_t units_cut_off = 0;     // ... the finite units that made
	uint64_t moves_last = 0;       // finite transfers in the last tick
	uint64_t processed_total = 0;
	double tick_ms_last = 0.0;
	double tick_ms_max = 0.0;  // the busiest tick since create
	double tick_ms_total = 0.0;
	double decide_ms_total = 0.0;   // the tick's phases, summed
	double apply_ms_total = 0.0;
	double dry_ms_total = 0.0;
	double level_ms_total = 0.0;
	double bank_ms_total = 0.0;  // the drawn banks (core/water_bank.cpp)
	uint64_t levelled_bodies = 0;
	uint64_t levelled_columns = 0;
	uint32_t tiles = 0;
	uint64_t ground_sectors = 0;   // sectors' column masks held
	uint64_t ground_built = 0;     // ... built so far (from the callback)
	double ground_ms_total = 0.0;
	// The pipes (flow): nodes, substeps and moving nodes of the last tick, nodes refused at the cap,
	// transfers undone so no column ends below one voxel or over its ceiling, the time.
	uint32_t flow_nodes_last = 0;
	uint32_t flow_substeps_last = 0;
	uint32_t flow_moving_last = 0;
	uint32_t flow_capped_last = 0;
	uint32_t flow_fixes_last = 0;
	double flow_ms_total = 0.0;
	double flow_build_ms_total = 0.0;  // ... of it: making the nodes (seeds, the rings a wave reaches, those the substeps add)
	double flow_sub_ms_total = 0.0;    // ... the substeps' arithmetic
	double flow_fix_ms_total = 0.0;    // ... whole-unit transfers and their fixes
	double flow_write_ms_total = 0.0;  // ... the write-back
	uint32_t flow_threads_last = 0;    // threads the last tick's substeps ran on
	uint32_t flow_kept_last = 0;       // nodes kept from the tick before (flow_keep_graph)
	uint32_t flow_links_kept_last = 0; // ... and their links kept
	uint32_t films_waiting_last = 0;   // calm films kept active only for their dry timer (last tick)
	uint64_t splashes = 0;         // splash() calls that moved water
	uint64_t units_splashed = 0;   // ... units they moved
	int64_t frac_pool = 0;         // fractions (1/256 unit) of spans that went away, until they make a unit (counted dried)
};

class WaterSim {
public:
	WaterSim(const WaterConfig &cfg, WaterGround ground);
	~WaterSim();

	const WaterConfig &config() const { return cfg_; }
	// The pipes' substeps (WaterConfig::flow_substeps; 0: off). Between ticks.
	void set_flow_substeps(int n) { cfg_.flow_substeps = n; }
	// The substeps' threads (WaterConfig::flow_threads; 1: none but the tick's). Between ticks.
	void set_flow_threads(int n) { cfg_.flow_threads = n; }
	// Draw the banks (WaterConfig::banks), from the next tick. Between ticks.
	void set_banks(bool on);
	// Keep the pipes' node graph between ticks (WaterConfig::flow_keep_graph). Between ticks.
	void set_flow_keep_graph(bool on) { cfg_.flow_keep_graph = on; fgraph_tick_ = 0; }
	int column_vox() const { return C_; }

	// --- Commands (between ticks). Coordinates in level-0 voxels.
	// Finite water over every column the footprint [x0, x1) x [z0, z1) touches: `depth` voxels deep with
	// its bottom at y (in the air it falls). Returns the units added (columns with room only).
	int64_t add_finite(int32_t x0, int32_t z0, int32_t x1, int32_t z1, int32_t y, int depth);
	// A ball of finite water, `r` voxels its radius, standing on the open voxel (x, y, z): only where it is
	// joined to that voxel through open columns (not through a wall or a roof). Returns the units added.
	int64_t add_ball(int32_t x, int32_t y, int32_t z, double r);
	// A source in the column holding voxel (x, z): its top at `top`, its bottom the floor under it.
	bool add_source(int32_t x, int32_t z, int32_t top);
	// Remove the sources of that column. Returns how many.
	int remove_source(int32_t x, int32_t z);
	// A span as it is (water carried over from another grid, core/planet_carry), woken: the next ticks
	// fit it to the ground. False when the column has no room for it.
	bool put_span(int32_t cx, int32_t cz, const WaterSpan &s);
	// A bucket: take up to `units` finite units from the body of water holding the span at `bottom` in
	// column (cx, cz), from the top down over the whole connected body (its level drops evenly). Fed
	// water (a spring, a stream) is never used up: `units` is returned and nothing changes. Returns the
	// units taken (0: no water there).
	int64_t take_finite(int32_t cx, int32_t cz, int32_t bottom, int64_t units);
	// A splash (WaterPlan section 16): a body landing in water at voxel (x, y, z), `r` voxels across its
	// half: up to `units` finite units under it are pushed out to a ring around it (each column keeps
	// its voxel), moving outward at `speed` m/s, and the pipes carry the wave on. Only the water whose
	// top is within 8 voxels of y; fed water (the sea, a stream) is left as it is. Returns the units moved.
	int64_t splash(int32_t x, int32_t z, int32_t y, int32_t r, int64_t units, float speed);
	// The first water box along a ray (level-0 voxels, from o along d, at most max_t voxels): true and
	// its column, span bottom and kind, and the distance t.
	bool raycast(const double o[3], const double d[3], double max_t, int32_t &cx, int32_t &cz, int32_t &bottom, int &kind, double &t) const;
	// The ground changed inside the voxel box [lo, hi): drop its cached masks, wake the columns there.
	void ground_changed(const int32_t lo[3], const int32_t hi[3]);
	// Where the player is (voxels): over budget, the nearest columns go first.
	void set_focus(int32_t x, int32_t z);
	// The generated sea: columns whose generated surface (`height` at the column's middle voxel) is
	// under `level` are sea where woken. `level` INT32_MIN: no sea (the default).
	void set_sea(int32_t level, WaterGenHeight height);
	int32_t sea_level() const { return sea_level_; }
	// Is column (cx, cz) generated sea, and its generated surface? (Any thread that owns the sim.)
	bool sea_column(int32_t cx, int32_t cz, int32_t *surface = nullptr) const;

	void tick();

	// --- Queries (between ticks).
	// The spans of the column holding voxel (x, z), lowest first. Returns how many (0..WATER_SPANS).
	int column_spans(int32_t x, int32_t z, WaterSpan out[WATER_SPANS]) const;
	// Spans by column coordinates (cx = floor(x / C)).
	int column_spans_c(int32_t cx, int32_t cz, WaterSpan out[WATER_SPANS]) const;
	WaterStats stats() const;
	// Finite units counted over every tile (the probe's check of units_finite).
	int64_t count_finite() const;
	// Columns holding water (any kind / fed only).
	void count_columns(uint64_t &wet, uint64_t &fed) const;
	// A hash of every span (for "a calm world does nothing").
	uint64_t state_hash() const;
	// Every wet column: cx, cz, and its spans.
	void for_each_column(const std::function<void(int32_t cx, int32_t cz, const WaterSpan *spans, int n)> &fn) const;
	// The same with what each span holds past its whole voxels, in 1/256 (the pipes'): units_finite has it in.
	void for_each_column_frac(const std::function<void(int32_t cx, int32_t cz, const WaterSpan *spans, const uint8_t *frac, int n)> &fn) const;
	// A tile (sector footprint tx, tz): its version (bumped whenever its water changes; 0 when the tile
	// does not exist) and how many columns hold water.
	void tile_info(int32_t tx, int32_t tz, uint32_t &version, uint32_t &wet) const;
	// Every tile with water to draw (any order): its coordinates and version. wet false: only bank water
	// (voxels beside a neighbour tile's water; core/water_bank.cpp).
	void for_each_wet_tile(const std::function<void(int32_t tx, int32_t tz, uint32_t version, bool wet)> &fn) const;
	// Is voxel (x, y, z) drawn full of water (a span, the rough floor under it, or a bank)?
	bool drawn_at(int32_t x, int32_t y, int32_t z) const;
	// The tile packed for the GPU (gpu_layout.h, water cols): its spans (water_pack_span), n*n*WATER_SPANS
	// uints, column (lx, lz) at (lz * n + lx) * WATER_SPANS, then n*n motion words (motion_word) at
	// n*n*WATER_SPANS + lz * n + lx. A dry column with bank water: its span, then its voxels' mask
	// (gpu_layout.h). False when the tile has nothing to draw.
	// ... then n*n bank words (water_pack_bank), their tops over `bank_base`; `bank_sea`: those at the
	// sea's level are the sea's.
	// ... then 2 x n*n ease words (gpu_layout.h): the drawn surface under the packed tops, a tick ago and now.
	bool pack_tile(int32_t tx, int32_t tz, uint32_t *out, int32_t &bank_base, bool &bank_sea) const;
	// The tile's far summary (gpu_layout.h, far pool): WATER_FAR_SLOT_UINTS cells. False when no cell
	// holds water (a dry tile, or only the sea).
	bool pack_far(int32_t tx, int32_t tz, uint32_t *out) const;
	// The tile's distant summary (gpu_layout.h, distant water; WaterPlan section 19): one span packed
	// (water_pack_span) from its water's lowest bottom to its highest top (the sea left out); 0: none.
	uint32_t pack_distant(int32_t tx, int32_t tz) const;
	// The motion word of column (cx, cz) as the GPU reads it (gpu_layout.h; WaterPlan section 11): water
	// falling into it over its edges (the pipes' outflow, or fed water, from a neighbour whose water
	// rests over a drop above this column's), the fall's height and the sheet's thickness, foam, and its
	// top span's surface velocity. 0: still, nothing falling.
	uint32_t motion_word(int32_t cx, int32_t cz) const;
	int columns_per_tile() const { return n_; }
	// The drawn surface (section 25) of the span at `bottom` in column (cx, cz): voxels; its top when it is not kept.
	float shown_top(int32_t cx, int32_t cz, const WaterSpan &s) const;
	// Probes: the highest surface drawn in the column, what sinks away too (voxels; -1e6: none), and its velocity as drawn.
	float drawn_top(int32_t cx, int32_t cz, float vel[2]) const;
	// Probes: finite water `min_depth` voxels deep or more that stands at the brink of a fall it does not run
	// down: {cx, cz, top, depth, why, calm} each. why: 1 a column beside it is open and that much lower; 2 the
	// ground under that column is not known; 3 a way out between the voxels of partly solid columns, at most
	// two columns on, over a fall of 8 voxels or more.
	struct Perch { int32_t cx, cz, top; int depth, why; bool calm; };
	std::vector<Perch> perched(int min_depth);
	// Probes: is voxel (x, y, z) solid, as the water sees the ground (not known: solid)?
	bool solid_at(int32_t x, int32_t y, int32_t z);
	// The pipes' state of span slot k of column (cx, cz): outflows (voxels a tick) and fraction.
	bool flow_state(int32_t cx, int32_t cz, int k, float q[4], uint8_t &frac) const;

private:
	struct Ground {
		int32_t sy;
		std::vector<uint64_t> mask;  // per column: bit y = blocked at sector voxel y
		// The voxels themselves (the banks, solid_bits): 64 words, layer y's place (0 empty, 1 full, else
		// 2 + k), then the layers neither empty nor full, 64 rows of 64 bits each.
		std::vector<uint64_t> fine;
	};
	// A column's drawn bank water, over any of its own (core/water_bank.cpp; Docs/WaterPlan.md section 23).
	struct Bank {
		uint64_t open = 0;               // its voxels with water, (x, z) at z * C + x; 0: none
		int32_t bottom = 0, top = 0;
		int32_t rest = 0;                // the bottom of the water it comes from
		uint8_t kind = 0;
		int8_t dx = 0, dz = 0;           // the column it comes from
		bool operator==(const Bank &) const = default;
	};
	struct Low {
		int32_t bottom = INT32_MIN;
		uint32_t epoch = 0;
		uint8_t drop = 0;
		// 20 cm columns: where a film lies on the floor's 16 voxels (z * 4 + x, 4 bits each): how far under `bottom`
		// each is (0-14); 15: none there, a stone standing out of it, or a hole deeper than that.
		uint64_t cells = ~0ull;
	};
	// A finite span's momentum and fraction (the pipes), kept beside its span slot.
	struct FlowRec {
		float q[4] = { 0.f, 0.f, 0.f, 0.f };  // outflow toward +x, -x, +z, -z: voxels a tick
		uint8_t frac = 0;                     // the span's volume past its depth, in 1/256 of a unit
		uint8_t pad[3] = { 0, 0, 0 };
	};
	// A way out between the voxels of partly solid columns (find_slot): the column past them, its floor, and the
	// lowest voxel layer of this column's water it is open at. dx = dz = 0: none.
	struct Slot {
		int32_t lo = 0, hi = 0;   // the layers looked at
		int32_t sill = 0, floor = 0;
		uint32_t ground = 0;      // ground_version_ then (0: never)
		int8_t dx = 0, dz = 0;
	};
	// A span as it is drawn (section 25): its surface follows the water's, the parts of a voxel and the columns
	// beside it counted, half the way a tick; a span that went away sinks to its floor before it is gone.
	struct Shown {
		int32_t bottom = 0;
		float prev = 0.f, now = 0.f;  // its top a tick ago and now (voxels)
		uint8_t kind = 0;             // 0: none
		uint8_t gone = 0;             // ticks since it went away (1 on)
		bool skin = false;            // drawn as a film lying on each voxel of the floor (Low::cells), not as one flat body
	};
	// A column's motion word as it is drawn: its velocity and foam follow the water's slowly and in steps (the look moves
	// with it: a new velocity is another look), a fall stays a few ticks.
	struct Drift {
		float vx = 0.f, vz = 0.f, foam = 0.f;
		uint32_t word = 0;
		int32_t land = 0;             // the bottom of the span its fall lands on
		uint8_t hold = 0;
	};
	static constexpr int SHOWN = 3;  // kept a column: its spans and one on its way out
	struct Drop { int32_t floor = 0; uint32_t tick = 0; uint8_t dirs = 0; };  // drop_dirs' last answer (tick 0: none)
	// Water the pipes did not bring that came into a column lately (films, a source's): over which edges, which
	// of them down a fall and from how high, and until when it is drawn moving.
	struct Fell { uint32_t tick = 0; int32_t top = INT32_MIN; uint8_t mask = 0, falls = 0; };
	struct Tile {
		int32_t tx, tz;
		std::vector<WaterSpan> spans;   // n*n*WATER_SPANS, empty until water comes
		std::vector<uint32_t> queued;   // per column: the wake stamp it was queued with
		std::vector<uint32_t> changed;  // per column: the tick it last changed
		std::vector<uint32_t> visit;    // per column: levelling fill stamp
		std::vector<uint8_t> edist;     // per column: columns to the spill's dry edge (relax_edge)
		std::vector<Fell> fell;         // per column (empty until a film came down)
		std::vector<Drop> drop;         // per column (empty until asked)
		std::vector<Shown> shown;       // per column x SHOWN (empty until its water moves)
		std::vector<Drift> drift;       // per column, beside `shown`
		std::vector<uint8_t> shown_waits;  // per column: is it on shown_next_?
		int32_t ghosts = 0;             // columns drawn with water that went away
		std::vector<Slot> slot;         // per column x 4 (empty until one beside a partly solid column asked)
		std::vector<uint32_t> slot_from;  // per column: whose slots lead here, a bit each (5 x 5 round it)
		std::vector<uint8_t> sea;       // per column: generated sea (empty until first asked)
		std::vector<Ground> ground;     // a few sector layers
		int32_t mask_sy = INT32_MIN;    // the layer masks() found last (its buffer survives the vector growing)
		const uint64_t *mask_last = nullptr;
		const uint64_t *fine_last = nullptr;
		std::vector<Bank> bank;         // n*n, empty until it has a bank
		std::vector<Low> low;           // n*n*WATER_SPANS: how far under a span's bottom its floor goes down
		std::vector<uint64_t> reach;    // n*n: a column's voxels the sea's waves come to (sea_reach; empty: none)
		uint64_t reach_key = 0;
		int32_t banks = 0;              // columns with bank water
		int16_t bank_box[4] = { 0, 0, 0, 0 };  // the columns changed since the banks were last worked out
		bool bank_dirty = false;
		uint8_t bank_tries = 0;
		std::vector<FlowRec> flow;      // n*n*WATER_SPANS beside spans, empty until water moves by the pipes
		std::vector<uint32_t> fn_tick;  // n*n*2: this tick's pipe nodes of a column (stamp, index)
		std::vector<int32_t> fn;
		std::vector<uint32_t> fcur;     // n*n: the tick a column was last in the active list when the pipes ran
		// A span found resting on the ground with no ground in it (decide), per column x 2, kept while the
		// tile's ground is unchanged (ground_epoch, bumped by ground_changed). Section 12.
		uint32_t ground_epoch = 1;
		struct RestOk { int32_t bottom; uint32_t epoch; };
		std::vector<RestOk> rest_ok;
		Tile *nb[4] = { nullptr, nullptr, nullptr, nullptr };  // the tiles beside it, once found (tiles are never freed)
		uint32_t nb_bumped[4] = { 0, 0, 0, 0 };  // pack_epoch_ when bump() last bumped that neighbour
		uint32_t wet = 0;               // columns holding a span
		uint32_t version = 1;           // bumped on every change (uploads compare it)
	};
	struct Col {
		Tile *t = nullptr;
		int i = 0;          // local column index
		int32_t cx = 0, cz = 0;
		WaterSpan *spans() const { return t->spans.empty() ? nullptr : &t->spans[size_t(i) * WATER_SPANS]; }
	};
	// Phase 1 decisions.
	struct Fall { Col c; int32_t from, to; };
	struct Move { Col a, b; int32_t a_bottom, b_floor, b_ceil; int units; bool thin; bool film = false; };
	struct Old { Col c; int32_t floor; };  // a stream from an old save, to take away
	struct Give { Col a, b; int32_t floor, ceil, top; int units; };  // a source's water into b, up to `top`
	struct Displace { Col c; int32_t bottom, new_bottom; };

	WaterConfig cfg_;
	WaterGround ground_;
	int C_, n_, R_, fall_;
	std::unordered_map<uint64_t, std::unique_ptr<Tile>> tiles_;
	std::unordered_set<uint64_t> wet_tiles_;  // tiles with wet > 0
	std::unordered_set<uint64_t> bank_tiles_; // tiles with banks > 0
	struct BankWork { Tile *t; int x0, z0, x1, z1; };
	std::vector<Tile *> bank_dirty_;
	std::vector<BankWork> bank_work_;
	std::unordered_map<Tile *, size_t> bank_at_;
	std::vector<Bank> bank_first_;
	std::unordered_set<uint64_t> bank_seen_;
	std::unordered_set<uint64_t> bank_wait_;  // tiles whose ground was not known: asked for again later
	uint32_t bank_tiles_last_ = 0;
	std::vector<Col> next_, cur_;
	uint32_t wake_stamp_ = 1;
	mutable uint32_t pack_epoch_ = 1;  // bumped by every pack_tile: a neighbour is bumped once between packs
	uint32_t tick_ = 1;
	uint32_t visit_stamp_ = 1;
	int32_t focus_[2] = { 0, 0 };
	WaterStats st_;
	std::unique_ptr<SectorOccupancy> scratch_;
	bool ground_missing_ = false;  // set by masks() when the ground callback had no sector
	bool sea_near_ = false;        // set by decide() when a neighbour is the sea (a dry column waits for its ground)
	std::vector<Fall> falls_;
	std::vector<Move> moves_;
	std::vector<Old> olds_;
	std::vector<Give> gives_;
	std::vector<Displace> displaces_;
	std::vector<Col> seas_;  // columns joining the sea (ground open at the level beside it)
	std::vector<Col> sea_bfs_;  // sea_cut_check's search
	int32_t sea_level_ = INT32_MIN;
	WaterGenHeight sea_height_;
	std::vector<Col> seeds_;
	std::vector<Col> fill_;
	// The pipes (flow): this tick's nodes, a node per (column, run) taking part.
	static constexpr int32_t FN_UNRES = -2, FN_WALL = -1;
	// The first 64 bytes hold all a substep reads of a node and its neighbours (the edge loop reads a
	// neighbour at random: the substeps were most of a flood's tick).
	struct FNode {
		float d;              // depth during the substeps (voxels)
		float lev, surf;      // this substep's level its neighbours see, and its water's surface
		float room;           // voxels under its ceiling above the water (fed: no limit)
		int32_t floor;        // the run (water from floor up, under ceil)
		uint8_t sink;         // fed water (a stream, a spring, the sea): a fixed top that takes water in
		uint8_t wait;         // a neighbour was not known (ground) or over the cap: look again next tick
		uint8_t dry;          // no water when the tick began
		uint8_t dirs;         // the ways to its nearest drop (drop_dirs), where it has dry ground beside it
		uint8_t slots;        // bit k: link k runs through a slot (find_slot), one way
		float dd;             // how much d changed in the last substep
		int32_t nb[4];        // the neighbour's node, FN_WALL or FN_UNRES
		float out[4];         // outflow a substep toward each neighbour
		// Cold: the tick's set-up and write-back.
		Col c;
		int32_t sill[4];      // a slot's lowest open layer
		int32_t ceil;
		int32_t V0, V;        // volume in 1/256 units, at the start and as written back
		float moved[4];       // ... summed over the tick
		int32_t T[4];         // the tick's transfers (1/256 units)
		// Kept from tick to tick (section 15): what the node and its links were worked out from.
		uint32_t gep;         // its tile's ground epoch
		int32_t ccap;         // the height its ceiling was looked up to (ceil == ccap: open that high)
		uint8_t slot;         // its slot in the tile's fn
		uint8_t keep;         // the keep pass's verdict
		int32_t lhi[4];       // a link holds while the look-up top is in (ly, lhi] (LINK_REDO: look again next tick)
		int32_t ly[4];        // ... (INT32_MIN: none open under lhi)
		uint32_t lep[4];      // ... the neighbour tile's ground epoch then
	};
	static constexpr int32_t LINK_REDO = INT32_MIN;
	static_assert(offsetof(FNode, c) <= 64, "a node's substep fields fit one cache line");
	std::vector<FNode> fnodes_;
	std::vector<uint32_t> fone_;  // one-way links (node * 4 + direction): their receiver does not gather them
	std::unique_ptr<WorkerTeam> team_;  // the substeps' threads (cfg_.flow_threads), made when first needed
	std::vector<uint32_t> fin_start_;  // incoming transfers per node (CSR) for the write-back fixes
	std::vector<uint32_t> fin_;
	std::vector<int32_t> fwork_;
	std::vector<uint32_t> fwork_cursor_;
	std::vector<uint8_t> fqueued_;
	std::vector<int32_t> fmap_;     // the keep pass: old node index to new (-1: dropped)
	uint32_t fgraph_tick_ = 0;      // the tick fnodes_ was made in (0: none to keep)
	void flow_keep();               // section 15: the last tick's nodes still true, and their links
	int fsub_ = 1;
	float fG_ = 0.f, fdt_ = 0.f, fhu_ = 0.f;  // fhu_: the most water over a sill a pipe is driven by (stability)
	int32_t flow_find(const Col &c, int32_t floor) const;
	int32_t flow_new(const Col &c, int32_t floor);
	int32_t flow_resolve(int32_t i, int k);
	void flow();
	FlowRec *flow_rec(const Col &c, const WaterSpan *s, bool create);
	void flow_release(const Col &c, const WaterSpan *s);  // a span goes: its fraction to the pool
	bool flow_moving(const Col &c) const;
	void normalize(const Col &c);
	// The drawn surface.
	std::vector<Col> shown_next_, shown_cur_;  // columns whose drawn water may move
	std::unordered_set<uint64_t> ghost_tiles_; // tiles with ghosts > 0
	void shown_touch(const Col &c);
	void shown_fell(const Col &c, int32_t from, int32_t to);  // a falling span: what is drawn falls with it
	float shown_target(const Col &c, int k, int &around) const;  // around: the depth of the water round it, at most
	bool update_drift(const Col &c);  // is it still on its way?
	uint32_t shown_motion(int32_t cx, int32_t cz) const;
	void update_shown();
	const Shown *shown_of(const Tile &t, int i, int32_t bottom) const;
	// drop_dirs' search.
	int drop_left_ = 0;  // columns the searches may still look at this tick
	struct Probe { Col c; uint8_t first; };
	std::vector<Probe> bfs_a_, bfs_b_;
	std::vector<uint16_t> bfs_dist_;
	std::vector<uint8_t> bfs_first_;

	static uint64_t key(int32_t a, int32_t b) { return (uint64_t(uint32_t(a)) << 32) | uint32_t(b); }
	Tile *tile(int32_t tx, int32_t tz, bool create);
	const Tile *tile_c(int32_t tx, int32_t tz) const;
	Col col(int32_t cx, int32_t cz);
	// The neighbour in direction d (+x, -x, +z, -z): same tile without a lookup.
	Col nbr(const Col &c, int d);
	void ensure_spans(Tile &t);
	const uint64_t *masks(Tile &t, int32_t sy);
	// The banks (core/water_bank.cpp). A column's solid voxels at height y (all ones: not known).
	uint64_t solid_bits(const Col &c, int32_t y);
	void bank_touch(Tile &t, int x0, int z0, int x1, int z1);
	void bank_touch(const Col &c) { bank_touch(*c.t, c.i % n_, c.i / n_, c.i % n_, c.i / n_); }
	void update_banks();
	void bank_tile(const BankWork &b);
	uint64_t sea_key(const Tile &t) const;  // 0: no simulated sea in the tile or beside it; else what its reach depends on
	bool sea_reach(Tile &t);                // did it change?
	uint64_t bank_fill(const Col &c, int32_t top, int32_t bottom, uint64_t seeds, int32_t &low);
	uint32_t bank_cells(uint64_t open) const;
	// Ground queries for a column. A missing sector reads as blocked (water waits for it).
	bool blocked(const Col &c, int32_t y);
	// The floor of the open run containing open voxel y: one above the highest blocked voxel below y.
	// INT32_MIN when none within the scan (treated as a wall).
	int32_t run_floor(const Col &c, int32_t y);
	// The lowest blocked voxel above y (INT32_MAX when none within the scan).
	int32_t run_ceil(const Col &c, int32_t y, int32_t cap = INT32_MAX);
	bool rest_known(const Col &c, int32_t bottom) const;
	void rest_note(const Col &c, int32_t bottom);
	// The highest open voxel in [lo, hi); INT32_MIN when none.
	int32_t highest_open(const Col &c, int32_t lo, int32_t hi);
	// The highest blocked voxel in [lo, hi); INT32_MIN when none.
	int32_t highest_blocked(const Col &c, int32_t lo, int32_t hi);

	// The way from c toward d through the gaps of partly solid columns, for its water in layers [lo, hi), to the
	// first column past them that is open there: two columns on at most. nullptr: none.
	const Slot *find_slot(const Col &c, int d, int32_t lo, int32_t hi);
	uint32_t ground_version_ = 1;  // bumped by every ground_changed
	std::vector<uint8_t> slot_seen_;
	std::vector<uint16_t> slot_q_;
	// Bit d set: from floor f in c the nearest drop within reach is that way. 0: none, or not known yet.
	uint8_t drop_dirs(const Col &c, int32_t f);
	void note_came(const Col &from, const Col &to, int32_t top);
	std::vector<Col> falling_;  // columns whose Fell is still drawn
	static constexpr uint32_t FELL_TICKS = 5;
	// Is water still falling in the run over `floor`, under `ceil`? Nothing is put under it (the pipes take such a run for a wall).
	bool falling_in(const Col &c, int32_t floor, int32_t ceil) const;
	void film_down(const Col &c, const WaterSpan &a);
	void source_gives(const Col &c, const WaterSpan &a);
	// The sea (set_sea): is this column generated sea (cached per tile)? Make its run at the level a sea
	// source (true when it changed; never wakes anything). Does it hold a sea span?
	bool gen_sea(const Col &c);
	bool sea_fill(const Col &c);
	bool has_sea(const Col &c) const;
	// A dug sea column (joined, not generated): does its channel still reach the open sea at the level?
	// If not, the channel's sea spans become finite water (a pond at the level). Columns visited are
	// stamped `stamp` (one search a channel a tick). Section 22.
	void sea_cut_check(const Col &start, uint32_t stamp);
	void wake(const Col &c);
	void wake_around(const Col &c);
	// Its tile must be packed again, and the tile beside it when it is on the edge (a neighbour's motion
	// word reads it).
	void bump(const Col &c);
	// The motion word of local column i of tile t (motion_word).
	uint32_t motion(const Tile &t, int i) const;
	void mark_changed(const Col &c);
	int span_count(const Col &c) const;
	WaterSpan *span_at_bottom(const Col &c, int32_t bottom);
	// The resting span of the run whose floor is `floor`.
	WaterSpan *resting(const Col &c, int32_t floor) { return span_at_bottom(c, floor); }
	WaterSpan *add_span(const Col &c, const WaterSpan &s);  // nullptr when the column is full
	void remove_span(const Col &c, WaterSpan *s);
	uint32_t hash_col(int32_t cx, int32_t cz) const;

	// Does the column's water at `top` border dry ground it could spill onto?
	bool is_edge(const Col &c, int32_t top);
	// Columns from this finite span to the spill's dry edge (EDGE_FAR: unknown or farther), one
	// relaxation step from the neighbours' last values; stored in the tile.
	static constexpr int EDGE_FAR = 63;
	int relax_edge(const Col &c, const WaterSpan &a);
	void decide(const Col &c);
	void apply();
	void dry_and_seed(const Col &c);
	void level_body(const Col &seed);
};

// A ground made of boxes over a flat floor, for probes and benches: voxels below `floor_y` are solid,
// then each box in order makes its voxels solid or open. Change it only while no tick runs, then call
// WaterSim::ground_changed.
struct WaterBoxGround {
	struct Box {
		int32_t lo[3], hi[3];
		bool solid;
	};
	int32_t floor_y = 0;
	std::vector<Box> boxes;
	bool sector(const IVec3s &s, SectorOccupancy &out) const;
};

} // namespace vox
