// Thin GDExtension class around the engine-agnostic WaterSim (src/core/water.h, Docs/WaterPlan.md).
#pragma once

#include "core/gpu_layout.h"
#include "core/water.h"
#include "godot/voxel_rings.h"

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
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
	// One volume unit (a column one voxel deep) in cubic metres.
	double get_unit_m3() const;

	// The box ground: solid below floor_y, then boxes in order (voxels, [lo, hi)).
	void ground_reset(int floor_y);
	void ground_box(Vector3i lo, Vector3i hi, bool solid);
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
	// The units in one bucket (1 m^3).
	int64_t get_bucket_units() const;
	// Swimming: the water surface (metres) over a body standing at `feet` (metres) `height` tall: the
	// top of the highest span in its column that reaches the body; NAN when none. While a worker tick
	// runs, the last answer for the same column.
	float surface_at(Vector3 feet, float height);
	// PROBES: take the queued uploads as the renderer would: {uploads, bytes, slots_with_water}.
	Dictionary debug_take_uploads();

	// Render thread: the slot uploads packed since the last call, in order, and how many slots hold
	// water now (0: the water pass can be skipped).
	void take_uploads(std::vector<vox::WaterUpload> &out, uint32_t &slots_with_water);

private:
	std::shared_ptr<vox::WaterBoxGround> ground_;
	std::unique_ptr<vox::WaterSim> sim_;
	std::unique_ptr<vox::JobPool> pool_;
	std::atomic<bool> busy_{ false };
	std::vector<std::function<void()>> queued_;
	void run(std::function<void()> f);  // now, or after the running tick
	void reset(int column_vox, int budget_columns);

	// The rings ground.
	Ref<VoxelRings> rings_;
	std::shared_ptr<std::atomic<size_t>> ops_needed_ = std::make_shared<std::atomic<size_t>>(0);
	size_t ops_seen_ = 0;
	double tick_interval_ms_ = 100.0;
	uint64_t last_tick_usec_ = 0;

	// What each GPU slot holds (main thread), and the packed uploads waiting for the renderer.
	struct Resident {
		bool valid = false;  // false: unknown, upload the slot
		int32_t tx = 0, tz = 0;
		uint32_t version = 0;
		bool has = false;
	};
	Resident resident_[vox::WATER_TILE_SLOTS];
	uint32_t slots_with_water_ = 0;
	void pack(int32_t cam_tx, int32_t cam_tz, int upload_cap);
	mutable std::mutex up_mutex_;
	std::vector<vox::WaterUpload> pending_;
	uint64_t upload_bytes_last_ = 0, upload_bytes_total_ = 0, uploads_total_ = 0;
	double frame_ms_last_ = 0.0;
	uint64_t ops_woken_ = 0;
	int32_t surf_cx_ = INT32_MIN, surf_cz_ = INT32_MIN;
	float surf_last_ = 0.0f;
};

} // namespace godot
