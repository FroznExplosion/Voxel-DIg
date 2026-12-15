// Thin GDExtension class around the engine-agnostic WaterSim (src/core/water.h, Docs/WaterPlan.md).
#pragma once

#include "core/water.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <functional>
#include <memory>
#include <vector>

namespace godot {

// Water columns over a ground (WaterPlan step 1: a box ground for probes and benches; the simulation
// region comes with step 2). Ticks run either here (`tick`, probes and benches) or on the water's own
// worker (`start_tick`, then `poll` once a frame: never a wait). Commands given while a worker tick
// runs are queued and applied when `poll` sees it finished.
class VoxelWater : public RefCounted {
	GDCLASS(VoxelWater, RefCounted)

protected:
	static void _bind_methods();

public:
	VoxelWater();
	~VoxelWater();

	// A new, empty water layer of columns `column_vox` level-0 voxels wide (2, 4, 8), processing at
	// most `budget_columns` a tick (0: all). The ground is kept.
	void create(int column_vox, int budget_columns);
	int get_column_voxels() const;
	// One volume unit (a column one voxel deep) in cubic metres.
	double get_unit_m3() const;

	// The box ground: solid below floor_y, then boxes in order (voxels, [lo, hi)).
	void ground_reset(int floor_y);
	void ground_box(Vector3i lo, Vector3i hi, bool solid);

	// Finite water over the footprint [lo.x, lo.x + size.x) x [lo.z, lo.z + size.z), bottom lo.y,
	// size.y voxels deep. Returns the units added (-1: queued behind a running tick).
	int64_t add_finite(Vector3i lo, Vector3i size);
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

	Dictionary get_stats() const;
	int64_t count_finite() const;
	int64_t state_hash() const;
	// Every span in the voxel footprint [x0, x1) x [z0, z1), six ints each: cx, cz, bottom, depth, kind,
	// aux (kind: 1 finite, 2 source, 3 flowing).
	PackedInt32Array spans_in(int x0, int z0, int x1, int z1) const;

private:
	std::shared_ptr<vox::WaterBoxGround> ground_;
	std::unique_ptr<vox::WaterSim> sim_;
	std::unique_ptr<vox::JobPool> pool_;
	std::atomic<bool> busy_{ false };
	std::vector<std::function<void()>> queued_;
	void run(std::function<void()> f);  // now, or after the running tick
};

} // namespace godot
