#include "godot/voxel_rings.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <chrono>
#include <thread>

namespace godot {

void VoxelRings::_bind_methods() {
	ClassDB::bind_method(D_METHOD("create", "rings", "seed", "threads"), &VoxelRings::create);
	ClassDB::bind_method(D_METHOD("get_ring_count"), &VoxelRings::get_ring_count);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &VoxelRings::get_voxel_size);
	ClassDB::bind_method(D_METHOD("get_seed"), &VoxelRings::get_seed);
	ClassDB::bind_method(D_METHOD("terrain_height", "x", "z"), &VoxelRings::terrain_height);
	ClassDB::bind_method(D_METHOD("update", "camera", "commit_ms", "byte_cap"), &VoxelRings::update);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelRings::get_stats);
	ClassDB::bind_method(D_METHOD("get_frame_stats"), &VoxelRings::get_frame_stats);
	ClassDB::bind_method(D_METHOD("debug_voxel", "ring", "p"), &VoxelRings::debug_voxel);
	ClassDB::bind_method(D_METHOD("debug_window", "ring"), &VoxelRings::debug_window);
	ClassDB::bind_method(D_METHOD("is_settled"), &VoxelRings::is_settled);
}

void VoxelRings::create(int rings, int seed, int threads) {
	seed_ = seed;
	if (threads <= 0) {
		// Leave room for the main and render threads (and the shared CPU/GPU power budget).
		threads = std::max(1, int(std::thread::hardware_concurrency()) - 4);
	}
	set_.reset();
	set_ = std::make_unique<vox::RingSet>(rings, uint32_t(seed), threads);
	const int n = set_->ring_count();
	const uint32_t slots_per_ring = vox::RING_SECTORS * vox::RING_SECTORS * vox::RING_SECTORS;
	cap_ = vox::GpuCapacity();
	cap_.sector_slots = slots_per_ring * uint32_t(n);
	// Pools for every ring at once (measured per ring in ring_probe; resized from those numbers).
	cap_.refs = 1u << 20;
	cap_.bricks = 220000;
	cap_.leaves = 7u << 20;
	cap_.payload = 26u << 20;
	cap_.heights = heights_per_ring() * uint32_t(n);
	cap_.rings = uint32_t(n);
	packer_ = std::make_unique<vox::GpuPacker>(cap_);
	for (int r = 0; r < n; ++r) {
		packer_->add_region(vox::RING_SECTORS, vox::RING_SECTORS, vox::RING_SECTORS, slots_per_ring * uint32_t(r), heights_per_ring() * uint32_t(r), INT32_MIN);
	}
	std::lock_guard<std::mutex> lock(mutex_);
	pending_.clear();
	generation_++;
}

float VoxelRings::terrain_height(float x, float z) const {
	if (!set_) {
		return 0.0f;
	}
	const float vs = vox::VOXEL_SIZE_M;
	return float(set_->generator().height(int32_t(std::floor(x / vs)), int32_t(std::floor(z / vs)), 0)) * vs;
}

int VoxelRings::update(Vector3 camera, float commit_ms, int byte_cap) {
	if (!set_) {
		return 0;
	}
	const auto t0 = std::chrono::steady_clock::now();
	const double vs = vox::VOXEL_SIZE_M;
	set_->set_camera(double(camera.x) / vs, double(camera.y) / vs, double(camera.z) / vs);
	last_committed_ = set_->poll(commit_ms);
	const auto t1 = std::chrono::steady_clock::now();

	vox::UploadBatch batch;
	std::vector<vox::RingSet::WindowChange> changes;
	auto emit_changes = [&]() {
		changes.clear();
		set_->take_window_changes(changes);
		for (const auto &c : changes) {
			vox::GpuPacker::emit_ring_window(c.ring, c.lo.v, c.hi.v, c.ring, batch);
		}
	};
	// Shrinks first (before any data of the slab they make room for), grows last.
	emit_changes();
	packer_->begin_frame();
	size_t n = 0;
	for (int r = 0; r < set_->ring_count(); ++r) {
		packer_->set_region_y_lo(r, set_->storage_y_lo(r));
		const size_t left = size_t(std::max(1, byte_cap)) > n ? size_t(std::max(1, byte_cap)) - n : 1;
		if (n < size_t(std::max(1, byte_cap))) {
			// Time-boxed too (D6): a heavy sector column must not stall the frame; the rest goes next frame.
			n += packer_->pack(set_->world(r), left, batch, r, double(commit_ms));
		}
		set_->after_pack(r);
	}
	// A ring whose move just completed may need the next one now (its shrink goes out last, before
	// any data of the slab it makes room for, which is packed next frame at the earliest).
	set_->set_camera(double(camera.x) / vs, double(camera.y) / vs, double(camera.z) / vs);
	emit_changes();
	last_pack_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count();
	packed_total_ += batch.total_bytes;
	last_commit_ms_ = std::chrono::duration<double, std::milli>(t1 - t0).count();
	last_update_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	if (!batch.ranges.empty()) {
		batch.coalesce();
		std::lock_guard<std::mutex> lock(mutex_);
		pending_.push_back(std::move(batch));
	}
	return int(n);
}

Dictionary VoxelRings::get_frame_stats() const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const vox::RingSet::Stats s = set_->stats();
	d["rings"] = s.rings;
	d["rings_ready"] = s.rings_ready;
	d["jobs_pending"] = s.jobs_pending;
	d["builds_waiting"] = s.builds_waiting;
	d["moves"] = int64_t(s.moves);
	d["last_update_ms"] = last_update_ms_;
	d["last_commit_ms"] = last_commit_ms_;
	d["last_pack_ms"] = last_pack_ms_;
	d["last_committed"] = last_committed_;
	return d;
}

Dictionary VoxelRings::get_stats() const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const vox::RingSet::Stats s = set_->stats();
	d["rings"] = s.rings;
	d["rings_ready"] = s.rings_ready;
	d["jobs_pending"] = s.jobs_pending;
	d["builds_waiting"] = s.builds_waiting;
	d["sectors_committed"] = int64_t(s.sectors_committed);
	d["moves"] = int64_t(s.moves);
	d["gen_ms_total"] = s.gen_ms_total;
	d["last_update_ms"] = last_update_ms_;
	d["last_commit_ms"] = last_commit_ms_;
	d["last_committed"] = last_committed_;
	d["packed_total_bytes"] = int64_t(packed_total_);
	uint64_t packed = 0, heap = 0, surface = 0, dirty = 0;
	Array per_ring;
	for (int r = 0; r < s.rings; ++r) {
		const vox::WorldStats ws = set_->world(r).stats();
		packed += ws.packed_bytes;
		heap += ws.heap_bytes;
		surface += ws.leaves_surface;
		dirty += set_->world(r).dirty_slot_count();
		Dictionary rd;
		rd["packed_bytes"] = int64_t(ws.packed_bytes);
		rd["bricks"] = int64_t(ws.bricks_mixed);
		rd["leaves"] = int64_t(ws.leaves);
		const vox::IVec3s lo = set_->render_lo(r), hi = set_->render_hi(r);
		rd["window"] = Vector3i(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]);
		per_ring.push_back(rd);
	}
	d["per_ring"] = per_ring;
	d["packed_bytes"] = int64_t(packed);
	d["heap_bytes"] = int64_t(heap);
	d["leaves_surface"] = int64_t(surface);
	d["dirty_sectors"] = int64_t(dirty);
	const vox::GpuPacker::Stats p = packer_->stats();
	d["gpu_bytes_reserved"] = int64_t(p.gpu_bytes_reserved);
	d["gpu_overflows"] = int64_t(p.overflows);
	d["gpu_pool_bytes"] = int64_t(cap_.total_bytes());
	d["gpu_bricks_live"] = int64_t(p.bricks_live);
	return d;
}

int VoxelRings::debug_voxel(int ring, Vector3i p) const {
	if (!set_ || ring < 0 || ring >= set_->ring_count()) {
		return 0;
	}
	const vox::IVec3s lo = set_->render_lo(ring), hi = set_->render_hi(ring);
	const int32_t c[3] = { p.x, p.y, p.z };
	int32_t local[3];
	for (int a = 0; a < 3; ++a) {
		const int32_t sector = c[a] >> 6;
		if (sector < lo[a] || sector >= hi[a]) {
			return 0;
		}
		local[a] = ((sector & 15) << 6) | (c[a] & 63);
	}
	return int(set_->world(ring).get(local[0], local[1], local[2]));
}

Dictionary VoxelRings::debug_window(int ring) const {
	Dictionary d;
	if (!set_ || ring < 0 || ring >= set_->ring_count()) {
		return d;
	}
	const vox::IVec3s lo = set_->render_lo(ring), hi = set_->render_hi(ring);
	d["lo"] = Vector3i(lo[0], lo[1], lo[2]);
	d["hi"] = Vector3i(hi[0], hi[1], hi[2]);
	return d;
}

bool VoxelRings::is_settled() const {
	if (!set_) {
		return false;
	}
	const vox::RingSet::Stats s = set_->stats();
	uint64_t dirty = 0;
	for (int r = 0; r < s.rings; ++r) {
		dirty += set_->world(r).dirty_slot_count();
	}
	return s.jobs_pending == 0 && s.builds_waiting == 0 && dirty == 0 && s.rings_ready == s.rings;
}

void VoxelRings::take_batches(std::vector<vox::UploadBatch> &out, uint64_t &generation, vox::GpuCapacity &cap) {
	std::lock_guard<std::mutex> lock(mutex_);
	generation = generation_;
	cap = cap_;
	while (!pending_.empty()) {
		out.push_back(std::move(pending_.front()));
		pending_.pop_front();
	}
}

} // namespace godot
