// Thin GDExtension class around the engine-agnostic WaterSim (src/core/water.h, Docs/WaterPlan.md).
#pragma once

#include "core/gpu_layout.h"
#include "core/planet_carry.h"
#include "core/water.h"
#include "godot/voxel_rings.h"

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <mutex>
#include <functional>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace godot {

// Water columns over a ground: a box ground (probes and benches, `ground_*`) or the rings' simulation
// region (`attach_rings`, the game: WaterPlan step 2). Ticks run either here (`tick`, probes and
// benches) or on the water's own worker: `frame` once a frame on the main thread starts one every
// `tick_interval_ms` and polls it (never a wait); commands given while a worker tick runs are queued
// and applied when it is seen finished. `frame` also wakes the water an edit op touches and packs the
// tiles that changed near the camera for the renderer (`take_uploads`, render thread).
class VoxelWater : public RefCounted {
	GDCLASS(VoxelWater, RefCounted)

protected:
	static void _bind_methods();

public:
	VoxelWater();
	~VoxelWater();

	// A new, empty water layer of columns `column_vox` level-0 voxels wide (2, 4, 8), processing at
	// most `budget_columns` a tick (0: all). The ground is kept. Done after a running tick.
	void create(int column_vox, int budget_columns);
	int get_column_voxels() const;
	// Finite water's momentum (the pipes, WaterPlan section 10): substeps a tick, -1 from the depth
	// (the default), 0 off (step 1's head rule).
	void set_flow_substeps(int n);
	int get_flow_substeps() const;
	// The pipes' substeps run on this many threads in a big flood (1: the water's worker only; default 4).
	void set_flow_threads(int n);
	int get_flow_threads() const;
	// Keep the pipes' node graph from tick to tick (WaterPlan section 15; default on).
	void set_flow_keep_graph(bool on);
	bool get_flow_keep_graph() const;
	// The banks' open voxels drawn wet (WaterPlan section 23; on by default; off for comparison).
	void set_banks(bool on);
	bool get_banks() const;
	// Debug: the pipes' outflows (+x, -x, +z, -z: voxels a tick) and fraction of a span slot.
	PackedFloat32Array debug_flow(Vector2i column, int slot) const;
	// Debug: column's motion word as the GPU reads it (gpu_layout.h, water cols): falls in, their
	// height, foam, surface velocity. -1 while a tick runs.
	int64_t debug_motion(Vector2i column) const;
	// Is this voxel drawn full of water (its column's, or a bank's)? False while a tick runs.
	bool debug_drawn(Vector3i voxel) const;
	// Probes: the surfaces as drawn (core/water.cpp section 25) of spans_in's spans, in its order (voxels).
	PackedFloat32Array debug_shown(int x0, int z0, int x1, int z1) const;
	// Probes: a column's highest surface as drawn (voxels; -1e6: nothing drawn) and its velocity as drawn (m/s).
	Vector3 debug_drawn_top(Vector2i column) const;
	// Probes: water standing at the brink of a fall (core/water.h perched), 6 ints each. Empty while a tick runs.
	PackedInt32Array debug_perched(int min_depth);
	// Probes: is this voxel solid, as the water sees the ground? True while a tick runs.
	bool debug_solid(Vector3i voxel);
	// One volume unit (a column one voxel deep) in cubic metres.
	double get_unit_m3() const;

	// The box ground: solid below floor_y, then boxes in order (voxels, [lo, hi)).
	void ground_reset(int floor_y);
	void ground_box(Vector3i lo, Vector3i hi, bool solid);
	// A generated sea on the box ground (probes): columns whose middle voxel is in the rect [lo, hi)
	// (x, z voxels) have their generated surface at `bed`, under the sea `level`; the rest is land.
	// hi <= lo: no sea. (With the rings the sea is the generator's: terrain_gen.h SEA_LEVEL.)
	void ground_sea(int level, int bed, Vector2i lo, Vector2i hi);
	// The sea level in metres (NAN: no sea).
	float get_sea_level() const;
	// The same in level-0 voxels for the render thread (INT32_MIN: no sea).
	int32_t sea_level_voxels() const { return sea_vox_.load(); }
	// The ground is the rings' simulation region (a sector it does not hold reads as a wall: the water
	// next to it waits). The water starts empty. Edit ops of the rings wake the water they touch
	// (through `frame`). Null: back to the box ground.
	void attach_rings(const Ref<VoxelRings> &rings);

	// Finite water over the footprint [lo.x, lo.x + size.x) x [lo.z, lo.z + size.z), bottom lo.y,
	// size.y voxels deep. Returns the units added (-1: queued behind a running tick).
	int64_t add_finite(Vector3i lo, Vector3i size);
	// The same in metres: a box of water [lo, hi) (columns it touches, its bottom at lo.y).
	int64_t pour_box(Vector3 lo, Vector3 hi);
	bool add_source(int x, int z, int top);
	int remove_source(int x, int z);
	void set_focus(int x, int z);

	// A tick here; returns its ms (-1 while a worker tick runs).
	double tick();
	// A tick on the worker; false when one is already running.
	bool start_tick();
	// True when no worker tick is running (queued commands then applied).
	bool poll();
	bool is_busy() const { return busy_.load(); }

	// Main thread, once a frame (camera in metres): new edit ops wake the water they touch; a worker
	// tick starts every tick_interval_ms; changed tiles near the camera are packed for the renderer, at
	// most `upload_cap` bytes. Returns the main thread's ms.
	double frame(Vector3 camera, int upload_cap);
	void set_tick_interval_ms(double ms) { tick_interval_ms_ = ms; }
	double get_tick_interval_ms() const { return tick_interval_ms_; }

	Dictionary get_stats() const;
	int64_t count_finite() const;
	int64_t state_hash() const;
	// Every span in the voxel footprint [x0, x1) x [z0, z1), six ints each: cx, cz, bottom, depth, kind,
	// aux (kind: 1 finite, 2 source, 3 flowing).
	PackedInt32Array spans_in(int x0, int z0, int x1, int z1) const;
	// Buckets (between ticks only: -1 / empty while a worker tick runs; try again next frame).
	// The first water along a ray (metres): {position, column: Vector2i, bottom, kind, distance}, or {}.
	Dictionary raycast(Vector3 origin, Vector3 dir, float max_dist) const;
	// Take up to `units` finite units from the body of water holding that span (fed water: all of them,
	// it is never used up). Returns the units taken.
	int64_t scoop(Vector2i column, int bottom, int64_t units);
	// Pour `units` finite units centred on `at` (metres), over a square of columns about a metre
	// across, landing where they can. Returns the units poured (the rest found no room).
	int64_t pour_units(Vector3 at, int64_t units);
	// A ball of water `radius` metres (at most 8) standing on open voxel `at`, clipped by the ground around.
	// Returns the units poured (-1 while a tick runs).
	int64_t pour_ball(Vector3i at, double radius);
	// The units in one bucket (1 m^3).
	int64_t get_bucket_units() const;
	// Swimming: the water surface (metres) over a body standing at `feet` (metres) `height` tall: the
	// top of the highest span in its column that reaches the body; NAN when none. While a worker tick
	// runs, the last answer for the same column.
	float surface_at(Vector3 feet, float height);
	// C++ (bodies): the highest water top (metres) of a span in the column over (x, z) that reaches into
	// [lo, hi] metres; NAN when none. Main thread; while a tick runs, the column's last reading.
	float surface_between(double x, double z, double lo, double hi, float *velocity = nullptr, bool *is_sea = nullptr);
	// A splash (WaterPlan section 16) where something lands in water at `at` (metres, on the surface),
	// `radius` metres across its half, falling at `speed` m/s, `volume` m^3 of it: drawn (spray and a
	// ring), and the water under it pushed out to a ring (simulated finite water: a wave the pipes carry).
	void splash(Vector3 at, float radius, float speed, float volume);
	void splash_grid(const double at[3], float radius, float speed, float volume);  // at: the rings' grid, in metres
	// Metres of water over a point (feet) in the water, or, up to `height`, the surface over it: how far
	// the surface is above `feet` (NAN: none reaches [feet, feet + height]). World positions, planet too.
	float water_over(Vector3 feet, float height);
	// The current there (m/s, world axes; zero without water).
	Vector3 current_at(Vector3 feet, float height);
	// The planet's area switches (Docs/PlanetPlan.md section 17): all of `old`'s water taken over onto
	// this one's grid, on this one's worker (is_busy until it is done). Water over a kilometre from the
	// grid's centre is kept as it was, for when its area comes back. False: one of them is ticking.
	bool begin_import(const Ref<VoxelWater> &old);
	// A save (VoxelPlanetSave): begin_save asks for a copy of all the water, made on the worker between two
	// ticks from the next frame() on; is_save_ready says when. finish_save waits for it (the program ends).
	void begin_save() { save_ = SAVE_ASKED; }
	bool is_save_ready() const { return save_ == SAVE_COPYING && !busy_.load(); }
	void finish_save();
	// C++: the copy, once. False when none is ready.
	bool take_saved(std::vector<vox::WaterCarry> &out);
	// C++: the water of a save laid on this one's grid, as begin_import.
	bool begin_load(const std::vector<vox::WaterCarry> &saved);
	// Paused: no ticks start (a switch is under way); changed tiles still go to the renderer.
	void set_paused(bool on) { paused_ = on; }
	bool get_paused() const { return paused_; }
	// The last frame had nothing left to send to the renderer.
	bool is_packed() const { return packed_; }
	// The camera of the last frame is under the sea's surface (the planet pass).
	bool camera_in_sea() const { return camera_in_sea_.load(); }
	// The water pass's clock (seconds, wraps each hour): splashes are stamped with it.
	static float pass_time();
	// TESTS ONLY: holds that clock at `seconds` (the sea stands still), so two pictures can be compared to
	// the byte. Negative: it runs.
	static void hold_clock(float seconds);
	// Render thread: the splash list (gpu_layout.h, WATER_SPLASHES x 8 uints) when it changed since the
	// last call; `active`: one is young enough to draw.
	bool take_splashes(uint32_t out[vox::WATER_EXTRA_UINTS], bool &active);
	// The sea's waves (WaterPlan section 18): the highest crest over the level, metres (default 0.4;
	// 0: a flat sea). Drawn, and the surface swimming and bodies float by (core/water.h sea_wave).
	void set_sea_waves(float metres);
	float get_sea_waves() const { return sea_waves_.load(); }
	// The sea's surface now at world (x, z) metres: the level and the waves (NAN: no sea).
	float get_sea_surface(double x, double z) const;
	// PROBES: take the queued uploads as the renderer would: {uploads, bytes, slots_with_water,
	// far_uploads, far_bytes, far_tiles, dist_entries}.
	Dictionary debug_take_uploads();

	// Render thread: the slot uploads packed since the last call, in order, and how many slots hold
	// water now (0: the water pass can be skipped).
	void take_uploads(std::vector<vox::WaterUpload> &out, uint32_t &slots_with_water);
	// Render thread: the far water writes (gpu_layout.h, far water) since the last call, and how many
	// far tiles are drawn now (0: no far walk).
	void take_far_uploads(std::vector<vox::WaterFarUpload> &out, uint32_t &far_tiles, uint32_t &dist_entries);

private:
	std::shared_ptr<vox::WaterBoxGround> ground_;
	struct BoxSea {
		int32_t level = 0, bed = 0, lo[2] = { 0, 0 }, hi[2] = { 0, 0 };
	};
	BoxSea box_sea_;
	std::atomic<int32_t> sea_vox_{ INT32_MIN };
	// The sea at the column holding level-0 voxel (x, z): its generated surface, or false.
	bool sea_at(int32_t x, int32_t z, int32_t &surface) const;
	std::unique_ptr<vox::WaterSim> sim_;
	std::unique_ptr<vox::JobPool> pool_;
	std::atomic<bool> busy_{ false };
	std::vector<std::function<void()>> queued_;
	void run(std::function<void()> f);  // now, or after the running tick
	void reset(int column_vox, int budget_columns);

	// The rings ground.
	Ref<VoxelRings> rings_;
	bool planet_ = false;
	float chart_q_[4] = { 0, 0, 0, 1 };
	vox::PlanetFace chart_ = {};
	bool paused_ = false, packed_ = false;
	std::atomic<bool> camera_in_sea_{ false };
	enum Save : uint8_t { SAVE_NONE, SAVE_ASKED, SAVE_COPYING } save_ = SAVE_NONE;  // main thread
	std::vector<vox::WaterCarry> saved_;  // the worker's while busy_
	void copy_for_save();
	void lay(std::shared_ptr<std::vector<vox::WaterCarry>> carries);
	std::vector<vox::WaterCarry> stash_;  // water too far from this grid's centre to lie on it
	// A world position in the grid's metres (the flat world: as it is).
	void to_metres(const Vector3 &p, double out[3]) const;
	// The waves over the level at grid metres (x, z): the planet's run through space (core/water.h).
	float wave_at(double x, double z, float *vel) const;
	bool ray_segment(const double o[3], const double d[3], double max_t, Dictionary &out, double &t) const;
	std::shared_ptr<std::atomic<size_t>> ops_needed_ = std::make_shared<std::atomic<size_t>>(0);
	size_t ops_seen_ = 0;
	double tick_interval_ms_ = 100.0;
	int flow_substeps_ = -1;
	int flow_threads_ = 4;
	bool flow_keep_graph_ = true;
	bool banks_ = true;
	uint64_t last_tick_usec_ = 0;

	// What each GPU table entry and pool slot holds (main thread, gpu_layout.h "Water"), and the packed
	// uploads waiting for the renderer.
	struct Entry {
		int32_t tx = INT32_MIN, tz = INT32_MIN;
		uint32_t version = 0;
		int32_t pool = -1;  // its pool slot while it has water
		int32_t ylo = 0, yhi = 0;  // its spans' lowest bottom and highest top
	};
	struct Want {
		int64_t d2;
		int32_t tx, tz;
		uint32_t version;
		bool wet = true;  // false: only bank water
	};
	Entry table_[vox::WATER_TABLE];
	uint32_t want_stamp_[vox::WATER_TABLE] = {};
	int32_t want_tx_[vox::WATER_TABLE] = {}, want_tz_[vox::WATER_TABLE] = {};
	uint32_t stamp_ = 0;
	std::vector<uint32_t> pool_free_;
	std::vector<uint32_t> wet_entries_;  // entries holding a pool slot
	std::vector<Want> want_;
	int32_t box_[6] = { 1, 1, 1, 0, 0, 0 };  // the box last uploaded (gpu_layout.h)
	bool clear_all_ = true;  // after a reset: every entry is written once (the GPU may hold old water)
	uint32_t slots_with_water_ = 0;
	// Far water (WaterPlan sections 13 and 19): wet tiles the near table does not draw, as summaries in
	// two levels (gpu_layout.h): far (tiles in a 256 x 256 tile window, 8 x 8 cells of 40 cm) and
	// distant (entries of 8 x 8 tiles in a 256 x 256 entry window, a cell a tile).
	struct FarEntry {
		int32_t tx = INT32_MIN, tz = INT32_MIN;  // the entry's coordinates (tiles, or groups of 8 x 8); INT32_MIN: unused
		uint32_t version = 0;
		int32_t slot = -1;  // its pool slot; -1: no cell holds water (only the sea)
		int32_t ylo = 0, yhi = 0;
	};
	struct FarLevel {
		uint32_t edge = 0, slots = 0, slot_uints = 0;  // table edge, pool slots, uints a slot
		uint32_t table = 0, box = 0, pool = 0;         // offsets in the far buffer (uints)
		int32_t entry_vox = 0;                         // level-0 voxels along an entry's edge
		std::vector<FarEntry> e;                       // edge * edge
		std::vector<uint32_t> stamp;                   // the pack that wanted the entry last, and which one
		std::vector<int32_t> wtx, wtz;
		std::vector<uint32_t> free, used;              // free pool slots; entries in use
		std::vector<Want> want;
		int32_t box_last[6] = { 1, 1, 1, 0, 0, 0 };
		bool clear = true;
		uint32_t drawn = 0;                            // entries holding water
	};
	FarLevel far_[2];
	uint32_t far_tiles_ = 0, dist_tiles_ = 0;
	std::vector<vox::WaterFarUpload> far_pending_;
	// Wet tiles for the distant level (past the far window, or past its slots), grouped by entry.
	struct DistTile {
		uint32_t key;  // the entry's key (gpu_layout.h)
		int32_t tx, tz;
		uint32_t version;
		int64_t d2;
	};
	std::vector<DistTile> dist_list_;
	void far_reset(FarLevel &L, uint32_t edge, uint32_t slots, uint32_t slot_uints, uint32_t table, uint32_t box, uint32_t pool, int32_t entry_vox);
	void pack(int32_t cam_tx, int32_t cam_tz, int upload_cap);
	// A far level's writes within what is left of the cap; `fill` packs an entry's cells (false: no
	// cell holds water).
	void pack_level(FarLevel &L, uint64_t &bytes, uint64_t cap, std::vector<vox::WaterFarUpload> &ups,
			const std::function<bool(int32_t x, int32_t z, uint32_t *cells)> &fill);
	// The far tiles' writes, after the near ones, within what is left of the cap.
	void pack_far(int32_t cam_tx, int32_t cam_tz, uint64_t &bytes, uint64_t cap);
	mutable std::mutex up_mutex_;
	std::vector<vox::WaterUpload> pending_;
	uint64_t upload_bytes_last_ = 0, upload_bytes_total_ = 0, uploads_total_ = 0;
	double frame_ms_last_ = 0.0;
	uint64_t ops_woken_ = 0;
	struct SurfCol {
		vox::WaterSpan sp[vox::WATER_SPANS];
		float top[vox::WATER_SPANS] = { 0.f, 0.f };  // as drawn (voxels)
		uint32_t motion = 0;  // the column's motion word (its surface velocity)
		int n = 0;
		uint32_t used = 0;  // surf_frame_ when last asked about (dropped 120 frames later)
	};
	std::unordered_map<uint64_t, SurfCol> surf_cache_;  // surface_between's columns, read between ticks
	uint32_t surf_frame_ = 0;
	// Splashes for the renderer (gpu_layout.h): a ring of WATER_SPLASHES, the newest replacing the oldest.
	mutable std::mutex splash_mutex_;
	uint32_t splash_gpu_[vox::WATER_EXTRA_UINTS] = {};  // the splashes, then the waves (gpu_layout.h)
	std::atomic<float> sea_waves_{ 0.4f };
	uint32_t splash_next_ = 0;
	bool splash_dirty_ = false;
	float splash_last_ = -1e9f;  // pass_time of the newest
	uint64_t splashes_ = 0;
};

} // namespace godot
