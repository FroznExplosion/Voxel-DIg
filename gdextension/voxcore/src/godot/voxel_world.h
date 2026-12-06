// Thin GDExtension class around the engine-agnostic World and GpuPacker (src/core).
#pragma once

#include "core/gpu_packer.h"
#include "core/world.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <atomic>
#include <deque>
#include <memory>
#include <mutex>
#include <vector>

namespace godot {

// The CPU-authoritative voxel world (D3). Edits run on the main thread; `pack_uploads` turns dirty
// bricks into a byte-capped upload batch (D2) that the renderer applies on the render thread at its
// next frame. The renderer never reads the world itself, and nothing here waits on the renderer.
class VoxelWorld : public RefCounted {
	GDCLASS(VoxelWorld, RefCounted)

protected:
	static void _bind_methods();

public:
	VoxelWorld();

	// Size in sectors (64^3 voxels, 3.2 m). Replaces any world held before.
	void create(Vector3i sectors);
	Vector3i get_size_sectors() const;
	Vector3i get_size_voxels() const;
	// World position (metres) of the corner of voxel (0, 0, 0).
	void set_origin(Vector3 origin) { origin_ = origin; }
	Vector3 get_origin() const { return origin_; }
	float get_voxel_size() const { return vox::VOXEL_SIZE_M; }

	static int make_value(Color color, int material);
	static Color value_color(int value);
	static int value_material(int value);

	int get_voxel(Vector3i p) const;
	void set_voxel(Vector3i p, int value);
	void fill_box(Vector3i lo, Vector3i hi, int value);
	void fill_sphere(Vector3 center, float radius, int value);  // voxel units
	// Probe helpers: the brick-level encode round trip and raw node access.
	Dictionary debug_brick(Vector3i brick_coord) const;

	// The Phase 0 test world (core/test_world.cpp). Returns milliseconds taken.
	double generate_test_world(int seed, int threads);
	// Landmarks of the test world (voxels): building, quarry, spawn.
	Dictionary get_test_world_info() const { return test_info_; }

	Dictionary get_stats() const;

	// GPU pools, in elements (gpu_layout.h). Fixed once set: a new size means new GPU buffers and a
	// full re-upload. `auto_gpu_capacity` sizes them from the world as it is, times `headroom`.
	void set_gpu_capacity(Dictionary cap);
	Dictionary get_gpu_capacity() const;
	void auto_gpu_capacity(float headroom);

	// Main thread, once a frame: pack dirty sectors up to `byte_cap` bytes for the renderer.
	// Returns the bytes packed this call.
	int pack_uploads(int byte_cap);
	int get_dirty_sector_count() const;
	int get_pending_upload_bytes() const;
	// Mark everything dirty, so the whole world uploads again (a renderer that lost its buffers).
	void reupload_all();

	// --- For the renderer (render thread).
	vox::World *core() { return world_.get(); }
	// Takes queued batches. `generation` changes when the world or its GPU capacity was replaced:
	// the renderer then rebuilds its buffers before applying.
	void take_batches(std::vector<vox::UploadBatch> &out, uint64_t &generation, vox::GpuCapacity &cap);

private:
	std::unique_ptr<vox::World> world_;
	std::unique_ptr<vox::GpuPacker> packer_;
	vox::GpuCapacity cap_;
	Vector3 origin_;
	mutable std::mutex mutex_;
	std::deque<vox::UploadBatch> pending_;
	size_t pending_bytes_ = 0;
	uint64_t generation_ = 1;
	uint64_t packed_total_ = 0;
	double last_pack_ms_ = 0.0;
	Dictionary test_info_;
};

} // namespace godot
