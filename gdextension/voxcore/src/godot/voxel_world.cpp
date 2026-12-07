#include "godot/voxel_world.h"

#include "core/test_world.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <memory>

namespace godot {

namespace {
double ms_since(std::chrono::steady_clock::time_point t0) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}
} // namespace

void VoxelWorld::_bind_methods() {
	ClassDB::bind_method(D_METHOD("create", "sectors"), &VoxelWorld::create);
	ClassDB::bind_method(D_METHOD("get_size_sectors"), &VoxelWorld::get_size_sectors);
	ClassDB::bind_method(D_METHOD("get_size_voxels"), &VoxelWorld::get_size_voxels);
	ClassDB::bind_method(D_METHOD("set_origin", "origin"), &VoxelWorld::set_origin);
	ClassDB::bind_method(D_METHOD("get_origin"), &VoxelWorld::get_origin);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &VoxelWorld::get_voxel_size);
	ClassDB::bind_static_method("VoxelWorld", D_METHOD("make_value", "color", "material"), &VoxelWorld::make_value);
	ClassDB::bind_static_method("VoxelWorld", D_METHOD("value_color", "value"), &VoxelWorld::value_color);
	ClassDB::bind_static_method("VoxelWorld", D_METHOD("value_material", "value"), &VoxelWorld::value_material);
	ClassDB::bind_method(D_METHOD("get_voxel", "p"), &VoxelWorld::get_voxel);
	ClassDB::bind_method(D_METHOD("set_voxel", "p", "value"), &VoxelWorld::set_voxel);
	ClassDB::bind_method(D_METHOD("fill_box", "lo", "hi", "value"), &VoxelWorld::fill_box);
	ClassDB::bind_method(D_METHOD("fill_sphere", "center", "radius", "value"), &VoxelWorld::fill_sphere);
	ClassDB::bind_method(D_METHOD("debug_brick", "brick_coord"), &VoxelWorld::debug_brick);
	ClassDB::bind_method(D_METHOD("generate_test_world", "seed", "threads"), &VoxelWorld::generate_test_world);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelWorld::get_stats);
	ClassDB::bind_method(D_METHOD("get_test_world_info"), &VoxelWorld::get_test_world_info);
	ClassDB::bind_method(D_METHOD("set_gpu_capacity", "capacity"), &VoxelWorld::set_gpu_capacity);
	ClassDB::bind_method(D_METHOD("get_gpu_capacity"), &VoxelWorld::get_gpu_capacity);
	ClassDB::bind_method(D_METHOD("auto_gpu_capacity", "headroom"), &VoxelWorld::auto_gpu_capacity);
	ClassDB::bind_method(D_METHOD("pack_uploads", "byte_cap"), &VoxelWorld::pack_uploads);
	ClassDB::bind_method(D_METHOD("get_dirty_sector_count"), &VoxelWorld::get_dirty_sector_count);
	ClassDB::bind_method(D_METHOD("get_pending_upload_bytes"), &VoxelWorld::get_pending_upload_bytes);
	ClassDB::bind_method(D_METHOD("reupload_all"), &VoxelWorld::reupload_all);
}

VoxelWorld::VoxelWorld() {
	create(Vector3i(1, 1, 1));
}

void VoxelWorld::create(Vector3i s) {
	s = Vector3i(std::max(1, s.x), std::max(1, s.y), std::max(1, s.z));
	world_ = std::make_unique<vox::World>(s.x, s.y, s.z);
	cap_ = vox::GpuCapacity();
	cap_.sector_slots = uint32_t(s.x * s.y * s.z);
	packer_.reset();
	std::lock_guard<std::mutex> lock(mutex_);
	pending_.clear();
	pending_bytes_ = 0;
	generation_++;
}

Vector3i VoxelWorld::get_size_sectors() const {
	return Vector3i(world_->nx(), world_->ny(), world_->nz());
}

Vector3i VoxelWorld::get_size_voxels() const {
	const vox::IVec3 v = world_->size_voxels();
	return Vector3i(v.x, v.y, v.z);
}

int VoxelWorld::make_value(Color c, int material) {
	auto ch = [](float f) { return uint32_t(std::clamp(int(std::lround(f * 255.0f)), 0, 255)); };
	return int(vox::make_value(vox::rgb565(ch(c.r), ch(c.g), ch(c.b)), uint32_t(std::clamp(material, 1, 255))));
}

Color VoxelWorld::value_color(int value) {
	const uint32_t c = vox::value_rgb565(uint32_t(value));
	return Color(((c >> 11) & 31) / 31.0f, ((c >> 5) & 63) / 63.0f, (c & 31) / 31.0f);
}

int VoxelWorld::value_material(int value) {
	return int(vox::value_material(uint32_t(value)));
}

int VoxelWorld::get_voxel(Vector3i p) const {
	return int(world_->get(p.x, p.y, p.z));
}

void VoxelWorld::set_voxel(Vector3i p, int value) {
	world_->set(p.x, p.y, p.z, uint32_t(value) & vox::VALUE_MASK);
}

void VoxelWorld::fill_box(Vector3i lo, Vector3i hi, int value) {
	world_->fill_box({ lo.x, lo.y, lo.z }, { hi.x, hi.y, hi.z }, uint32_t(value) & vox::VALUE_MASK);
}

void VoxelWorld::fill_sphere(Vector3 c, float r, int value) {
	world_->fill_sphere(c.x, c.y, c.z, r, uint32_t(value) & vox::VALUE_MASK);
}

Dictionary VoxelWorld::debug_brick(Vector3i bc) const {
	Dictionary d;
	const int sx = bc.x >> 2, sy = bc.y >> 2, sz = bc.z >> 2;
	if (sx < 0 || sy < 0 || sz < 0 || sx >= world_->nx() || sy >= world_->ny() || sz >= world_->nz()) {
		return d;
	}
	const uint32_t slot = world_->top_slot(sx, sy, sz);
	const int bi = vox::child_index(bc.x & 3, bc.y & 3, bc.z & 3);
	const uint32_t t = world_->top(slot);
	d["sector_state"] = t == 0 ? "empty" : ((t & vox::UNIFORM_FLAG) ? "uniform" : "mixed");
	if (t == 0 || (t & vox::UNIFORM_FLAG)) {
		d["brick_state"] = d["sector_state"];
		return d;
	}
	const vox::Sector &s = world_->sector(t - 1);
	d["sector_bricks"] = std::popcount(s.brick_mask);
	if (!(s.brick_mask & vox::bit64(bi))) {
		d["brick_state"] = "empty";
		return d;
	}
	const uint32_t ref = s.refs[vox::popc_below(s.brick_mask, bi)];
	if (ref & vox::UNIFORM_FLAG) {
		d["brick_state"] = "uniform";
		d["value"] = int(ref & vox::VALUE_MASK);
		return d;
	}
	const vox::Brick &b = world_->brick(ref);
	d["brick_state"] = b.direct ? "direct" : "mixed";
	d["leaves"] = std::popcount(b.leaf_mask);
	d["leaves_fill"] = std::popcount(b.fill_mask);
	int uni = std::popcount(b.fill_mask);
	for (uint32_t ld : b.leaf_data) {
		uni += (ld & vox::UNIFORM_FLAG) ? 1 : 0;
	}
	d["leaves_uniform"] = uni;
	d["palette"] = int(b.palette.size());
	d["voxel_bytes"] = int(b.voxels.size());
	// Popcount packing: the payload holds exactly one entry per solid voxel of non-uniform leaves.
	int solid = 0;
	for (size_t i = 0; i < b.leaf_occ.size(); ++i) {
		if (!(b.leaf_data[i] & vox::UNIFORM_FLAG)) {
			solid += std::popcount(b.leaf_occ[i]);
		}
	}
	d["payload_solid"] = solid;
	// Encode round trip: decode, re-encode, compare.
	std::unique_ptr<vox::Value[]> dense(new vox::Value[vox::BRICK_VOXELS]);
	vox::decode_brick(b, dense.get());
	vox::Brick again;
	vox::Value u = 0;
	const vox::NodeKind k = vox::encode_brick(dense.get(), again, u);
	d["reencode_equal"] = k == vox::NodeKind::Mixed && again.leaf_mask == b.leaf_mask && again.fill_mask == b.fill_mask && again.fill_value == b.fill_value && again.leaf_occ == b.leaf_occ && again.leaf_data == b.leaf_data && again.palette == b.palette && again.voxels == b.voxels && again.direct == b.direct;
	return d;
}

double VoxelWorld::generate_test_world(int seed, int threads) {
	create(Vector3i(vox::TEST_WORLD_NX, vox::TEST_WORLD_NY, vox::TEST_WORLD_NZ));
	const auto t0 = std::chrono::steady_clock::now();
	const vox::TestWorldInfo info = vox::generate_test_world(*world_, uint32_t(seed), std::max(1, threads));
	auto v = [](vox::IVec3 p) { return Vector3i(p.x, p.y, p.z); };
	test_info_ = Dictionary();
	test_info_["building_lo"] = v(info.building_lo);
	test_info_["building_hi"] = v(info.building_hi);
	test_info_["quarry_lo"] = v(info.quarry_lo);
	test_info_["quarry_hi"] = v(info.quarry_hi);
	test_info_["spawn"] = v(info.spawn);
	test_info_["ground_at_spawn"] = info.ground_at_spawn;
	return ms_since(t0);
}

Dictionary VoxelWorld::get_stats() const {
	const vox::WorldStats s = world_->stats();
	Dictionary d;
	d["top_slots"] = int64_t(s.top_slots);
	d["sectors_mixed"] = int64_t(s.sectors_mixed);
	d["sectors_uniform"] = int64_t(s.sectors_uniform);
	d["bricks_mixed"] = int64_t(s.bricks_mixed);
	d["bricks_uniform"] = int64_t(s.bricks_uniform);
	d["bricks_direct"] = int64_t(s.bricks_direct);
	d["leaves"] = int64_t(s.leaves);
	d["leaves_uniform"] = int64_t(s.leaves_uniform);
	d["leaves_fill"] = int64_t(s.leaves_fill);
	d["leaves_surface"] = int64_t(s.leaves_surface);
	d["solid_voxels_payload"] = int64_t(s.solid_voxels_payload);
	d["palette_entries"] = int64_t(s.palette_entries);
	d["packed_bytes"] = int64_t(s.packed_bytes);
	d["heap_bytes"] = int64_t(s.heap_bytes);
	d["bytes_per_surface_leaf"] = s.leaves_surface ? double(s.packed_bytes) / double(s.leaves_surface) : 0.0;
	if (packer_) {
		const vox::GpuPacker::Stats p = packer_->stats();
		d["gpu_bricks_live"] = int64_t(p.bricks_live);
		d["gpu_bytes_reserved"] = int64_t(p.gpu_bytes_reserved);
		d["gpu_overflows"] = int64_t(p.overflows);
		d["gpu_pool_bytes"] = int64_t(cap_.total_bytes());
	}
	d["dirty_sectors"] = int64_t(world_->dirty_slot_count());
	d["packed_total_bytes"] = int64_t(packed_total_);
	d["last_pack_ms"] = last_pack_ms_;
	return d;
}

void VoxelWorld::set_gpu_capacity(Dictionary c) {
	cap_.sector_slots = uint32_t(world_->nx() * world_->ny() * world_->nz());
	cap_.world_nx = world_->nx();
	cap_.world_nz = world_->nz();
	cap_.heights = vox::heights_layout(world_->nx(), world_->nz()).total;
	cap_.rings = 1;  // unused by the single-world march, but every pool needs a non-empty buffer
	cap_.refs = uint32_t(int64_t(c.get("refs", 0)));
	cap_.bricks = uint32_t(int64_t(c.get("bricks", 0)));
	cap_.leaves = uint32_t(int64_t(c.get("leaves", 0)));
	cap_.payload = uint32_t(int64_t(c.get("payload", 0)));
	// Spike 4 (Docs/Status.md): one buffer may not pass 2 GiB on the Z1 Extreme's driver.
	constexpr uint64_t MAX_BUFFER = 0x7FFFFFF0ull;
	for (int b = 0; b < vox::BUF_COUNT; ++b) {
		if (cap_.bytes(vox::GpuBuffer(b)) > MAX_BUFFER) {
			UtilityFunctions::push_error("VoxelWorld: GPU buffer ", b, " would pass 2 GiB; clamped");
		}
	}
	cap_.refs = uint32_t(std::min<uint64_t>(cap_.refs, MAX_BUFFER / 4));
	cap_.bricks = uint32_t(std::min<uint64_t>(cap_.bricks, MAX_BUFFER / 16));
	cap_.leaves = uint32_t(std::min<uint64_t>(cap_.leaves, MAX_BUFFER / 8));
	cap_.payload = uint32_t(std::min<uint64_t>(cap_.payload, MAX_BUFFER / 4));
	packer_ = std::make_unique<vox::GpuPacker>(cap_);
	world_->mark_all_dirty();
	std::lock_guard<std::mutex> lock(mutex_);
	pending_.clear();
	pending_bytes_ = 0;
	generation_++;
}

Dictionary VoxelWorld::get_gpu_capacity() const {
	Dictionary d;
	d["sector_slots"] = int64_t(cap_.sector_slots);
	d["refs"] = int64_t(cap_.refs);
	d["bricks"] = int64_t(cap_.bricks);
	d["leaves"] = int64_t(cap_.leaves);
	d["payload"] = int64_t(cap_.payload);
	d["total_bytes"] = int64_t(cap_.total_bytes());
	return d;
}

void VoxelWorld::auto_gpu_capacity(float headroom) {
	const vox::WorldStats s = world_->stats();
	headroom = std::max(1.0f, headroom);
	// Size classes round each range up by up to 25%; allow for it on top of the headroom.
	const double k = headroom * 1.25;
	uint64_t payload_uints = 0;
	// Payload: blocks of 1 + palette + voxel bytes/4 per brick. Estimate from totals.
	payload_uints = s.bricks_mixed + s.palette_entries + (s.solid_voxels_payload + 3) / 4 + s.bricks_mixed;
	Dictionary c;
	c["refs"] = int64_t(std::max<double>(4096, (s.bricks_mixed + s.bricks_uniform) * k));
	c["bricks"] = int64_t(std::max<double>(1024, s.bricks_mixed * headroom));
	c["leaves"] = int64_t(std::max<double>(65536, (s.leaves - s.leaves_fill) * k));
	c["payload"] = int64_t(std::max<double>(65536, payload_uints * k));
	set_gpu_capacity(c);
}

int VoxelWorld::pack_uploads(int byte_cap) {
	if (!packer_) {
		auto_gpu_capacity(1.5f);
	}
	if (world_->dirty_slot_count() == 0) {
		return 0;
	}
	const auto t0 = std::chrono::steady_clock::now();
	vox::UploadBatch batch;
	packer_->begin_frame();
	const size_t n = packer_->pack(*world_, size_t(std::max(1, byte_cap)), batch);
	batch.coalesce();
	last_pack_ms_ = ms_since(t0);
	packed_total_ += n;
	std::lock_guard<std::mutex> lock(mutex_);
	pending_bytes_ += batch.total_bytes;
	pending_.push_back(std::move(batch));
	return int(n);
}

int VoxelWorld::get_dirty_sector_count() const {
	return int(world_->dirty_slot_count());
}

int VoxelWorld::get_pending_upload_bytes() const {
	std::lock_guard<std::mutex> lock(mutex_);
	return int(pending_bytes_);
}

void VoxelWorld::reupload_all() {
	if (packer_) {
		set_gpu_capacity(get_gpu_capacity());
	}
}

void VoxelWorld::take_batches(std::vector<vox::UploadBatch> &out, uint64_t &generation, vox::GpuCapacity &cap) {
	std::lock_guard<std::mutex> lock(mutex_);
	generation = generation_;
	cap = cap_;
	while (!pending_.empty()) {
		out.push_back(std::move(pending_.front()));
		pending_.pop_front();
	}
	pending_bytes_ = 0;
}

} // namespace godot
