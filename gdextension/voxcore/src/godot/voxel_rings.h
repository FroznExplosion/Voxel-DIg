// Thin GDExtension class around the engine-agnostic RingSet (src/core/rings.h): the Phase 1 LOD rings.
#pragma once

#include "core/gpu_packer.h"
#include "core/rings.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <deque>
#include <memory>
#include <mutex>
#include <vector>

namespace godot {

// The ring world: generation on worker threads, commits and packing on the main thread under a time
// and byte budget (D4, D6), uploads applied by the renderer on its next frame (no read-backs).
class VoxelRings : public RefCounted {
	GDCLASS(VoxelRings, RefCounted)

protected:
	static void _bind_methods();

public:
	// `rings` cubes of 16^3 sectors; ring i has 5 cm x 2^i voxels. `threads` workers.
	void create(int rings, int seed, int threads);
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
	bool is_settled() const;  // no jobs, no waiting builds, nothing dirty, every ring's window full

	// For VoxelPhysics (main thread): the ring set it reads ring 0's voxels from. Null before create().
	vox::RingSet *ring_set() { return set_.get(); }

	// For the renderer (render thread).
	void take_batches(std::vector<vox::UploadBatch> &out, uint64_t &generation, vox::GpuCapacity &cap);
	static uint32_t heights_per_ring() { return vox::heights_layout(vox::RING_SECTORS, vox::RING_SECTORS).total; }

private:
	std::unique_ptr<vox::RingSet> set_;
	std::unique_ptr<vox::GpuPacker> packer_;
	vox::GpuCapacity cap_;
	int seed_ = 0;
	mutable std::mutex mutex_;
	std::deque<vox::UploadBatch> pending_;
	uint64_t generation_ = 1;
	uint64_t packed_total_ = 0;
	double last_update_ms_ = 0.0, last_commit_ms_ = 0.0, last_pack_ms_ = 0.0;
	int last_committed_ = 0;
};

} // namespace godot
