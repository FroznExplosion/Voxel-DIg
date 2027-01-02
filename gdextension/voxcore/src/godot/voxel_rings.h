// Thin GDExtension class around the engine-agnostic RingSet (src/core/rings.h): the Phase 1 LOD rings.
#pragma once

#include "core/bodies.h"
#include "core/far_terrain.h"
#include "core/gpu_packer.h"
#include "core/planet_edits.h"
#include "core/rings.h"
#include "core/sim_region.h"

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>

namespace godot {

// The ring world: generation on worker threads, commits and packing on the main thread under a time
// and byte budget (D4, D6), uploads applied by the renderer on its next frame (no read-backs).
// Edits only the simulations made (a Delta op each: pieces cut loose, bodies written back), with the chart
// they were made on, for the next area's rings (VoxelRings.take_mask_edits / play_mask_edits).
class VoxelMaskEdits : public RefCounted {
	GDCLASS(VoxelMaskEdits, RefCounted)

protected:
	static void _bind_methods();

public:
	int get_count() const { return int(ops.size()); }
	static Ref<VoxelMaskEdits> debug_box(const Quaternion &chart, Vector3i lo, Vector3i size, int mode, int value, int values);
	std::vector<vox::EditOp> ops;
	float chart[4] = { 0, 0, 0, 1 };
};

class VoxelRings;

// Every edit made on the planet, kept per area (core/planet_edits.h, Docs/PlanetPlan.md section 19).
// Rings get theirs with start_rings; what is edited after that goes both here and into them.
class VoxelPlanetEdits : public RefCounted {
	GDCLASS(VoxelPlanetEdits, RefCounted)

protected:
	static void _bind_methods();

public:
	int add_area(Vector3 dir, const Quaternion &chart);
	void add_sphere(Vector3 centre, float radius, int mode, int value);
	void add_masks(const Ref<VoxelMaskEdits> &e);
	int get_count() const { return int(edits.size()); }
	int get_mask_count() const { return int(masks_); }
	int get_count_within(int area) const;  // edits its rings are given
	// `rings`, just created on area `area`'s chart, get the edits within its reach. The log is made on
	// a thread; until it is done their update() does nothing (nothing of them is built).
	void start_rings(int area, const Ref<VoxelRings> &rings);
	// Rings on area `area` about to be dropped, which have had every edit so far: their log is kept
	// for its next rings (the KEPT_LOGS areas left last).
	static constexpr size_t KEPT_LOGS = 16;
	void keep(int area, const Ref<VoxelRings> &rings);
	int get_kept_count() const { return int(kept_.size()); }
	// For worlds that are kept alike (Docs/MultiplayerPlan.md). pack: the edits from number `from` on as bytes, about
	// `most_bytes` of them (one at least). unpack: such bytes as a list of what to do: [centre, radius, mode, value] or VoxelMaskEdits, in
	// order; empty when they are damaged. fingerprint: a number for the first `count` edits, the same only where they are the same.
	PackedByteArray pack(int from, int most_bytes) const;
	static Array unpack(const PackedByteArray &bytes);
	int64_t fingerprint(int count);
	bool has_material(int material) const;  // a fill or paint of it, or a piece with it
	void add_saved(vox::PlanetEdit &&e) {  // C++ (VoxelPlanetSave)
		masks_ += e.op.is_piece() ? 1 : 0;
		edits.add_saved(std::move(e));
	}

	vox::PlanetEdits edits;  // main thread adds; workers read those there are (they do not move)

private:
	struct Kept {
		vox::EditLog log;
		size_t seen = 0;  // the edits it has had
		uint64_t used = 0;
	};
	std::unordered_map<int, Kept> kept_;
	uint64_t clock_ = 0;
	size_t masks_ = 0;
	std::vector<uint64_t> prints_;  // fingerprint(n + 1)
};

class VoxelRings : public RefCounted {
	GDCLASS(VoxelRings, RefCounted)

protected:
	static void _bind_methods();

public:
	// `rings` cubes of 16^3 sectors; ring i has 5 cm x 2^i voxels. `threads` workers.
	void create(int rings, int seed, int threads);
	// Before create(): rings >= this are generated on the GPU (Docs/GpuGenPlan.md step 3); 0 = all
	// on the CPU. Ring 0 always stays on the CPU (physics and edits read it).
	void set_gpu_from_ring(int r) { gpu_from_ring_ = r; }
	// Ring 1 caves (tunnels in the top 5 m): true by default. Before create(); the renderer compiles
	// its generation passes to match.
	// The simulation region's width in sectors (B6; 0: none; 60 = 192 m). Before create().
	void set_sim_sectors(int n) { sim_sectors_ = n; }
	int get_sim_sectors() const { return sim_sectors_; }
	Dictionary get_sim_stats() const;
	int debug_sim_mismatch(Vector3i sector) const;
	~VoxelRings();
	const vox::SimRegion *sim_region() const { return sim_.get(); }
	void take_sim_changed(std::vector<vox::IVec3s> &out) {
		out.insert(out.end(), sim_changed_.begin(), sim_changed_.end());
		sim_changed_.clear();
	}
	// The planet (Docs/PlanetPlan.md sections 5, 12): before create(), the chart whose grid the rings
	// are (a rotation: core/planet.h), or face f's (0..5; -1 the flat world, the default). Positions given
	// in metres (the camera, edits, rays) are mapped through that grid; positions returned too.
	void set_planet_chart(const Quaternion &q);
	Quaternion get_planet_chart() const;
	void set_planet_face(int f);
	bool is_planet() const { return planet_; }
	const float *planet_chart_q() const { return chart_q_; }
	// Metres to level-0 grid units and back (the flat world: divided by the voxel size).
	void to_grid(const Vector3 &p, double out[3]) const;
	Vector3 grid_to_world(double x, double y, double z) const;
	Vector3 world_to_grid_v(Vector3 p) const;
	Vector3 grid_to_world_v(Vector3 g) const { return grid_to_world(g.x, g.y, g.z); }
	void set_ring1_caves(bool on) { ring1_caves_ = on; }
	bool get_ring1_caves() const { return ring1_caves_; }
	int get_cave_max_level() const { return set_ ? set_->cave_max_level() : (ring1_caves_ ? 5 : 0); }
	int get_gpu_from_ring() const { return gpu_from_ring_; }
	// GPU generation budget in ms of GPU time a frame (0: none, send gpu_sectors_per_frame). The
	// sectors sent follow the measured frames (the renderer's timestamps, report_gen_cost): scaled by
	// budget / measured ms, at least GEN_MIN_SECTORS and at most gpu_sectors_per_frame. Not a cost per
	// sector: one workgroup walks a sector's 64 bricks, so a frame costs about its slowest sector
	// until the GPU is full, and fewer sectors barely save time.
	static constexpr int GEN_MIN_SECTORS = 64;
	static constexpr double EDIT_FRAME_MS = 3.0;  // queued sector edits applied per frame (BackendPlan B1)
	void set_gpu_gen_ms(float ms) { gpu_gen_ms_.store(ms); }
	float get_gpu_gen_ms() const { return gpu_gen_ms_.load(); }
	// Render thread: a frame's generation took `ms` of GPU for `sectors` sectors.
	void report_gen_cost(double ms, uint32_t sectors);
	// Most GPU sectors sent per frame (each chunk at most vox::GEN_MAX_SECTORS). Larger while loading.
	void set_gpu_sectors_per_frame(int n) { gpu_sectors_per_frame_ = n; }
	int get_gpu_sectors_per_frame() const { return gpu_sectors_per_frame_; }
	void set_background(bool on) {
		if (set_) {
			set_->set_background(on);
		}
	}
	int get_ring_count() const { return set_? set_->ring_count() : 0; }
	float get_voxel_size() const { return vox::VOXEL_SIZE_M; }
	int get_seed() const { return seed_; }
	// Terrain height (metres) at a world position, from the generator (for spawning the camera).
	float terrain_height(float x, float z) const;

	// Main thread, once a frame: move rings for the camera (metres), commit finished sectors for up to
	// `commit_ms`, pack uploads up to `byte_cap`. Returns the bytes packed.
	int update(Vector3 camera, float commit_ms, int byte_cap);
	Dictionary get_stats() const;
	// Counters only, no scan of the ring worlds: cheap enough for every frame.
	Dictionary get_frame_stats() const;
	// Probe helpers: the voxel stored in ring `ring` at absolute ring-level voxel coords (0 outside
	// the ring's render window), and that window ([lo, hi) in absolute sector coords).
	int debug_voxel(int ring, Vector3i p) const;
	Dictionary debug_window(int ring) const;
	bool is_settled() const;
	// Compact the edit log now (B4; normally when COMPACT_OPS live ops pile up). For probes.
	void compact_now() { force_compact_ = true; }
	Dictionary get_compaction_stats() const;  // no jobs, no waiting builds, nothing dirty, every ring's window full

	// Terrain edits (Docs/EditPlan.md). Positions in metres; `mode` 0 carve, 1 fill, 2 paint; `value`
	// a voxel value (make_value). Applied to the CPU rings now, to later generation always. Returns
	// the main-thread ms it took.
	float edit_sphere(Vector3 centre, float radius, int mode, int value);
	float edit_box(Vector3 lo, Vector3 hi, int mode, int value);
	int get_edit_count() const;
	// Islands (Docs/IslandPlan.md): when on, every carve looks for pieces it cut loose and removes them
	// from the world; take_detached() hands them over ({lo, hi, voxels} each, level-0 voxels).
	void set_islands_enabled(bool on) { islands_enabled_ = on; }
	bool get_islands_enabled() const { return islands_enabled_; }
	Array take_detached();
	// C++ (VoxelPhysics): the pieces themselves, to become bodies.
	void take_detached_raw(std::vector<vox::RingSet::Detached> &out) {
		for (auto &d : detached_) {
			out.push_back(std::move(d));
		}
		detached_.clear();
	}
	// C++ (VoxelPhysics): settled bodies written back, a Fill op each (IslandPlan step 5). All or
	// none: false when the GPU's room for pieces cannot take them.
	bool edits_shown() const { return !set_ || (!ops_held_ && set_->edits_sent()); }  // sent to the renderer
	bool add_ops_raw(const std::vector<vox::EditOp> &ops);
	// The same for rings about to be left (the planet): what the log has no room for is only noted for the
	// next rings (the mask journal). False when it is not on: those voxels are lost.
	bool add_ops_leaving(const std::vector<vox::EditOp> &ops);
	// PROBES: the uints of pieces the log may hold (at most, and by default, the GPU's room).
	void set_pool_room(int64_t uints) {
		if (set_) {
			set_->set_pool_room(uint64_t(std::max<int64_t>(0, uints)));
		}
	}
	void set_log_room(int64_t uints) {
		if (set_) {
			set_->set_log_room(uint64_t(std::max<int64_t>(0, uints)));
		}
	}
	// PROBES: solid level-0 voxels in [lo, hi), from the generator and the log (any place, any size).
	int64_t debug_count_solid(Vector3i lo, Vector3i hi) const;
	// The planet's area switches (Docs/PlanetPlan.md section 17). While `on`, pieces' ops are noted;
	// take_mask_edits: those since the last call (null: none). play_mask_edits: into these rings, the
	// very voxels on the chart they were made on, remapped on another. Returns the ops played.
	void set_mask_journal(bool on);
	Ref<VoxelMaskEdits> take_mask_edits();
	int play_mask_edits(const Ref<VoxelMaskEdits> &e);
	// C++ (VoxelPlanetEdits::start_rings): start with the log `from` and the store's edits from
	// number `seen` on, made on a thread. While it is being made is_waiting_for_edits().
	void start_log(const Ref<VoxelPlanetEdits> &store, int area, const vox::EditLog &from, size_t seen);
	bool is_waiting_for_edits() const { return start_ != nullptr; }
	bool has_all_edits() const { return !start_ && all_edits_ && incoming_.empty(); }  // false: some did not fit
	// Pieces of another grid played in are still being worked out for this one (they and every edit after them wait).
	bool is_catching_up() const { return !incoming_.empty(); }
	size_t ops_at_start() const { return ops_at_start_; }  // of the log, those it started with
	Dictionary get_start_stats() const;
	// No cut waits to be looked at for loose pieces, and none found waits to be taken.
	bool are_islands_idle() const;
	Dictionary get_island_stats() const;
	// A voxel value: colour (RGB565) and material id.
	static int make_value(Color color, int material);
	static String material_name(int material);  // "" for one the generator does not make
	// What digs take (Docs/PlanetPlan.md section 24): with count_digs on, every carve played in (edit_sphere, edit_box) has
	// its voxels counted on a worker. take_dug: {material: voxels} counted since the last call, empty when none is done.
	void set_count_digs(bool on) { count_digs_ = on; }
	bool get_count_digs() const { return count_digs_; }
	Dictionary take_dug();
	// Fills counted the same way: {made: {material: voxels}, took: {material: voxels of ground there before, its own now}},
	// empty when none is done. is_counting_digs is true for them too.
	Dictionary take_filled();
	// The ore scanner (Docs/PlanetPlan.md section 27): the deposits within `radius` metres of `at`, each counted on a worker
	// with every edit so far. Returns how many are looked at; take_ore: those done since the last call,
	// [{position, radius, material, voxels}], without the ones dug out or never in rock.
	int scan_ore(Vector3 at, float radius);
	Array take_ore();
	bool is_scanning_ore() const { return set_ && set_->ore_scanning() > 0; }
	bool is_counting_digs() const;
	double get_dig_count_ms() const { return set_ ? set_->dig_count_ms() : 0.0; }
	// The first solid voxel of ring 0 along a ray (metres), at most `max_dist` m: {hit: Vector3i,
	// before: Vector3i (level-0 voxels), position: Vector3 (the hit voxel's centre, metres)}, or empty.
	Dictionary raycast(Vector3 origin, Vector3 dir, float max_dist) const;
	// PROBES: level-0 voxels of `sector` that differ between ring 0 and the sector worked out from the
	// generator and the log (core/far_terrain); -1 when ring 0 does not hold it.
	int debug_far_mismatch(Vector3i sector) const;
	// A box moving through ring 0 (Docs/PlanetPlan.md step 4: the planet's walker; any world): `pos`
	// its centre and `half` its half sizes in level-0 grid units, moved by `delta` (grid units) one axis
	// at a time (y, then x, then z), stopping at solid voxels. Blocked sideways while on the ground, it
	// tries again up to `step` units higher (climbing a ledge). Where ring 0 is not
	// there (yet), the same voxels come from the simulation region or are worked out on a worker (walk_far_).
	// Those of a sector not known at all count as solid. Returns {position, hit: Vector3i (1 where an axis was
	// stopped), grounded, unknown (such a sector was met: ask again next frame), far (some came from outside
	// ring 0), stepped (units climbed)}.
	Dictionary move_box(Vector3 pos, Vector3 half, Vector3 delta, float step);
	// C++ (VoxelPhysics::walk_box): the same among loose bodies: first `carry` cells with the one it stands on.
	struct WalkContact {
		bool standing = false, blocked = false;
		uint32_t stand_id = 0, block_id = 0;
		double at[3] = {};  // where it is blocked (metres)
	};
	Dictionary walk_box(Vector3 pos, Vector3 half, Vector3 delta, float step, Vector3 carry, const std::vector<vox::BodySet::Near> *bodies, WalkContact *contact);
	// Probe helper: what ring `ring` should hold at absolute ring-level voxel p: the generator and
	// every edit op in order, evaluated directly.
	int expected_voxel(int ring, Vector3i p) const;
	// The edit log as bytes, and back (load replaces the log: call after create() and before the first
	// update(), or the sectors already built keep what they had).
	PackedByteArray save_edits() const;
	bool load_edits(const PackedByteArray &data);
	bool has_material(int material) const;  // among the edits

	// For VoxelPhysics (main thread): the ring set it reads ring 0's voxels from. Null before create().
	vox::RingSet *ring_set() { return set_.get(); }

	// For the renderer (render thread).
	void take_batches(std::vector<vox::UploadBatch> &out, uint64_t &generation, vox::GpuCapacity &cap);
	// Render thread: the box [lo, hi) (level-0 voxels) around what was dug or built since the last call. False: nothing.
	bool take_changed(int32_t lo[3], int32_t hi[3]);
	static uint32_t heights_per_ring() { return vox::heights_layout(vox::RING_SECTORS, vox::RING_SECTORS).total; }

private:
	struct LogStart {
		Ref<VoxelPlanetEdits> store;  // holds the edits the thread reads
		int area = -1;
		size_t seen = 0;
		std::vector<const vox::PlanetEdit *> edits;
		vox::TerrainGen gen;
		float chart[4];
		vox::EditLog from, log;
		bool whole = true;
		double ms = 0.0;
		std::atomic<bool> cancel{ false }, done{ false };
		std::thread thread;
	};
	std::unique_ptr<LogStart> start_;
	bool all_edits_ = true;
	// Edits that wait their turn: a big piece's 7 M voxels take 100 ms to work out for another grid, on a worker.
	struct Incoming {
		vox::EditOp op;
		std::atomic<bool> done{ true };
		bool reaches = true;  // something of it is within this grid
		bool cut = false;     // made here (after_edit)
	};
	std::deque<std::shared_ptr<Incoming>> incoming_;
	static constexpr uint32_t REMAP_BRICKS_NOW = 64;  // pieces up to this many bricks: at once
	void take_incoming();
	float play(const vox::EditOp &op);
	size_t ops_at_start_ = 0;
	double start_ms_ = 0.0, start_land_ms_ = 0.0;
	void stop_start();
	bool land_start();  // false: still being made
	std::unique_ptr<vox::RingSet> set_;
	std::unique_ptr<vox::GpuPacker> packer_;
	vox::GpuCapacity cap_;
	int seed_ = 0;
	bool planet_ = false;
	float chart_q_[4] = { 0, 0, 0, 1 };
	vox::PlanetFace chart_ = {};
	int gpu_from_ring_ = 0;
	bool ring1_caves_ = true;
	int sim_sectors_ = 0;
	std::unique_ptr<vox::SimRegion> sim_;
	std::vector<vox::IVec3s> sim_changed_;
	std::unique_ptr<vox::FarSectors> walk_far_;  // the walker's ground where neither ring 0 nor the region is ready
	std::vector<vox::IVec3s> walk_far_changed_;
	double sim_update_ms_ = 0.0;
	static constexpr double SIM_COMMIT_MS = 1.0;
	int gpu_sectors_per_frame_ = 256;
	std::atomic<float> gpu_gen_ms_{ 0.0f };
	double gpu_budget_sectors_ = 128.0;  // under mutex_
	double last_gen_ms_ = 0.0;            // under mutex_: the last measured frame, for the overlay
	int last_gpu_budget_ = 0;
	int last_gpu_sectors_ = 0;
	uint64_t gpu_sectors_total_ = 0;
	void emit_gpu_chunks(vox::UploadBatch &batch);
	void emit_gpu_ops(vox::UploadBatch &batch);
	bool islands_enabled_ = false;
	std::vector<vox::RingSet::Detached> detached_;
	double island_ms_last_ = 0.0;
	void after_edit(const vox::EditOp &op);
	void count_dig(const vox::EditOp &op);  // before it is in the log
	bool count_digs_ = false;
	// Carves waiting for ring 0 to have them applied (big ops are spread over frames) before their
	// islands are looked for: (log size just after the op, the op).
	std::deque<std::pair<size_t, vox::EditOp>> detach_waiting_;
	void run_detach();
	double edit_apply_ms_last_ = 0.0;
	size_t ops_uploaded_ = 0;  // edit ops already sent to BUF_GEN_OPS
	size_t piece_uints_uploaded_ = 0;  // the pieces' data in BUF_GEN_DELTAS
	size_t piece_sent_ = 0;            // ... of the next one, part of it so far
	bool ops_held_ = false;            // the next op's data is still on its way: nothing is generated without it
	// Log compaction on the GPU (B4): op i of the log is GPU op i - gpu_base_; the Delta at gpu_base_
	// reads half delta_half_ of the delta area. A new Delta is uploaded into the other half
	// (delta_sent_ uints so far) before the log switches to it.
	size_t gpu_base_ = 0;
	int delta_half_ = 0;
	std::shared_ptr<const vox::EditDelta> delta_sending_;
	size_t delta_sent_ = 0;
	bool first_delta_ = false;  // the log started with a Delta still being sent: no op before it is there
	std::shared_ptr<const vox::EditDelta> delta_on_gpu_;  // the Delta whose data is in half delta_half_
	bool force_compact_ = false;
	void step_compaction(vox::UploadBatch &batch);
	static constexpr size_t COMPACT_OPS = 2048;          // live ops past the base that start a compaction
	static constexpr size_t DELTA_BYTES_PER_FRAME = 4u << 20;
	size_t edits_told_ = SIZE_MAX;  // ops of the log already in changed_ (SIZE_MAX: none looked at yet)
	void tell_changes();
	mutable std::mutex mutex_;
	bool changed_ = false;  // under mutex_, with the box: take_changed
	int32_t changed_lo_[3] = {}, changed_hi_[3] = {};
	std::deque<vox::UploadBatch> pending_;
	uint64_t generation_ = 1;
	uint64_t packed_total_ = 0;
	double last_update_ms_ = 0.0, last_commit_ms_ = 0.0, last_pack_ms_ = 0.0;
	int last_committed_ = 0;
};

} // namespace godot
