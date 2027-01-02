#include "godot/voxel_rings.h"

#include "core/planet_body.h"
#include "core/planet_carry.h"
#include "core/planet_save.h"
#include "core/far_terrain.h"
#include "core/planet.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <bit>
#include <atomic>
#include <chrono>
#include <cstring>
#include <cstdint>
#include <thread>

namespace godot {

namespace {
// Unique over every VoxelRings: a renderer given a new ring set (the CPU / GPU generation setting
// rebuilds it) must see a new generation and reallocate, even when the pool sizes happen to match.
std::atomic<uint64_t> g_generation{ 1 };
} // namespace

void VoxelRings::_bind_methods() {
	ClassDB::bind_method(D_METHOD("move_box", "pos", "half", "delta", "step"), &VoxelRings::move_box);
	ClassDB::bind_method(D_METHOD("set_planet_face", "face"), &VoxelRings::set_planet_face);
	ClassDB::bind_method(D_METHOD("set_planet_chart", "rotation"), &VoxelRings::set_planet_chart);
	ClassDB::bind_method(D_METHOD("get_planet_chart"), &VoxelRings::get_planet_chart);
	ClassDB::bind_method(D_METHOD("is_planet"), &VoxelRings::is_planet);
	ClassDB::bind_method(D_METHOD("world_to_grid", "p"), &VoxelRings::world_to_grid_v);
	ClassDB::bind_method(D_METHOD("grid_to_world", "g"), &VoxelRings::grid_to_world_v);
	ClassDB::bind_method(D_METHOD("create", "rings", "seed", "threads"), &VoxelRings::create);
	ClassDB::bind_method(D_METHOD("get_ring_count"), &VoxelRings::get_ring_count);
	ClassDB::bind_method(D_METHOD("set_background", "on"), &VoxelRings::set_background);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &VoxelRings::get_voxel_size);
	ClassDB::bind_method(D_METHOD("get_seed"), &VoxelRings::get_seed);
	ClassDB::bind_method(D_METHOD("terrain_height", "x", "z"), &VoxelRings::terrain_height);
	ClassDB::bind_method(D_METHOD("update", "camera", "commit_ms", "byte_cap"), &VoxelRings::update);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelRings::get_stats);
	ClassDB::bind_method(D_METHOD("get_frame_stats"), &VoxelRings::get_frame_stats);
	ClassDB::bind_method(D_METHOD("debug_voxel", "ring", "p"), &VoxelRings::debug_voxel);
	ClassDB::bind_method(D_METHOD("debug_window", "ring"), &VoxelRings::debug_window);
	ClassDB::bind_method(D_METHOD("is_settled"), &VoxelRings::is_settled);
	ClassDB::bind_method(D_METHOD("set_gpu_from_ring", "ring"), &VoxelRings::set_gpu_from_ring);
	ClassDB::bind_method(D_METHOD("get_gpu_from_ring"), &VoxelRings::get_gpu_from_ring);
	ClassDB::bind_method(D_METHOD("set_ring1_caves", "on"), &VoxelRings::set_ring1_caves);
	ClassDB::bind_method(D_METHOD("get_ring1_caves"), &VoxelRings::get_ring1_caves);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "ring1_caves"), "set_ring1_caves", "get_ring1_caves");
	ClassDB::bind_method(D_METHOD("set_gpu_sectors_per_frame", "sectors"), &VoxelRings::set_gpu_sectors_per_frame);
	ClassDB::bind_method(D_METHOD("get_gpu_sectors_per_frame"), &VoxelRings::get_gpu_sectors_per_frame);
	ClassDB::bind_method(D_METHOD("set_gpu_gen_ms", "ms"), &VoxelRings::set_gpu_gen_ms);
	ClassDB::bind_method(D_METHOD("get_gpu_gen_ms"), &VoxelRings::get_gpu_gen_ms);
	ClassDB::bind_method(D_METHOD("edit_sphere", "centre", "radius", "mode", "value"), &VoxelRings::edit_sphere);
	ClassDB::bind_method(D_METHOD("edit_box", "lo", "hi", "mode", "value"), &VoxelRings::edit_box);
	ClassDB::bind_method(D_METHOD("get_edit_count"), &VoxelRings::get_edit_count);
	ClassDB::bind_method(D_METHOD("set_islands_enabled", "on"), &VoxelRings::set_islands_enabled);
	ClassDB::bind_method(D_METHOD("get_islands_enabled"), &VoxelRings::get_islands_enabled);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "islands_enabled"), "set_islands_enabled", "get_islands_enabled");
	ClassDB::bind_method(D_METHOD("take_detached"), &VoxelRings::take_detached);
	ClassDB::bind_method(D_METHOD("get_island_stats"), &VoxelRings::get_island_stats);
	ClassDB::bind_method(D_METHOD("set_log_room", "uints"), &VoxelRings::set_log_room);
	ClassDB::bind_method(D_METHOD("set_pool_room", "uints"), &VoxelRings::set_pool_room);
	ClassDB::bind_method(D_METHOD("debug_count_solid", "lo", "hi"), &VoxelRings::debug_count_solid);
	ClassDB::bind_static_method("VoxelRings", D_METHOD("make_value", "color", "material"), &VoxelRings::make_value);
	ClassDB::bind_static_method("VoxelRings", D_METHOD("material_name", "material"), &VoxelRings::material_name);
	ClassDB::bind_method(D_METHOD("set_count_digs", "on"), &VoxelRings::set_count_digs);
	ClassDB::bind_method(D_METHOD("get_count_digs"), &VoxelRings::get_count_digs);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "count_digs"), "set_count_digs", "get_count_digs");
	ClassDB::bind_method(D_METHOD("take_dug"), &VoxelRings::take_dug);
	ClassDB::bind_method(D_METHOD("take_filled"), &VoxelRings::take_filled);
	ClassDB::bind_method(D_METHOD("scan_ore", "at", "radius"), &VoxelRings::scan_ore);
	ClassDB::bind_method(D_METHOD("take_ore"), &VoxelRings::take_ore);
	ClassDB::bind_method(D_METHOD("is_scanning_ore"), &VoxelRings::is_scanning_ore);
	ClassDB::bind_method(D_METHOD("is_counting_digs"), &VoxelRings::is_counting_digs);
	ClassDB::bind_method(D_METHOD("get_dig_count_ms"), &VoxelRings::get_dig_count_ms);
	ClassDB::bind_method(D_METHOD("raycast", "origin", "dir", "max_dist"), &VoxelRings::raycast);
	ClassDB::bind_method(D_METHOD("expected_voxel", "ring", "p"), &VoxelRings::expected_voxel);
	ClassDB::bind_method(D_METHOD("debug_far_mismatch", "sector"), &VoxelRings::debug_far_mismatch);
	ClassDB::bind_method(D_METHOD("save_edits"), &VoxelRings::save_edits);
	ClassDB::bind_method(D_METHOD("load_edits", "data"), &VoxelRings::load_edits);
	ClassDB::bind_method(D_METHOD("has_material", "material"), &VoxelRings::has_material);
	ClassDB::bind_method(D_METHOD("set_sim_sectors", "sectors"), &VoxelRings::set_sim_sectors);
	ClassDB::bind_method(D_METHOD("get_sim_sectors"), &VoxelRings::get_sim_sectors);
	ClassDB::bind_method(D_METHOD("set_mask_journal", "on"), &VoxelRings::set_mask_journal);
	ClassDB::bind_method(D_METHOD("take_mask_edits"), &VoxelRings::take_mask_edits);
	ClassDB::bind_method(D_METHOD("play_mask_edits", "edits"), &VoxelRings::play_mask_edits);
	ClassDB::bind_method(D_METHOD("are_islands_idle"), &VoxelRings::are_islands_idle);
	ClassDB::bind_method(D_METHOD("is_waiting_for_edits"), &VoxelRings::is_waiting_for_edits);
	ClassDB::bind_method(D_METHOD("has_all_edits"), &VoxelRings::has_all_edits);
	ClassDB::bind_method(D_METHOD("is_catching_up"), &VoxelRings::is_catching_up);
	ClassDB::bind_method(D_METHOD("get_start_stats"), &VoxelRings::get_start_stats);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "sim_sectors"), "set_sim_sectors", "get_sim_sectors");
	ClassDB::bind_method(D_METHOD("get_sim_stats"), &VoxelRings::get_sim_stats);
	ClassDB::bind_method(D_METHOD("debug_sim_mismatch", "sector"), &VoxelRings::debug_sim_mismatch);
	ClassDB::bind_method(D_METHOD("compact_now"), &VoxelRings::compact_now);
	ClassDB::bind_method(D_METHOD("get_compaction_stats"), &VoxelRings::get_compaction_stats);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "gpu_from_ring"), "set_gpu_from_ring", "get_gpu_from_ring");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "gpu_sectors_per_frame"), "set_gpu_sectors_per_frame", "get_gpu_sectors_per_frame");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "gpu_gen_ms"), "set_gpu_gen_ms", "get_gpu_gen_ms");
}

void VoxelRings::create(int rings, int seed, int threads) {
	stop_start();
	incoming_.clear();
	all_edits_ = true;
	ops_at_start_ = 0;
	first_delta_ = false;
	seed_ = seed;
	if (threads <= 0) {
		// Leave room for the main and render threads (and the shared CPU/GPU power budget).
		threads = std::max(1, int(std::thread::hardware_concurrency()) - 4);
	}
	walk_far_.reset();  // made with the generator of these rings
	set_.reset();
	const int gpu_from = gpu_from_ring_ > 0 && gpu_from_ring_ < std::clamp(rings, 1, vox::MAX_RINGS) ? gpu_from_ring_ : vox::MAX_RINGS;
	sim_.reset();
	sim_changed_.clear();
	set_ = std::make_unique<vox::RingSet>(rings, uint32_t(seed), threads, gpu_from);
	// Before the region: it takes a copy of the generator.
	set_->set_cave_max_level(ring1_caves_ ? 5 : 0);
	if (planet_) {
		set_->set_planet_chart(chart_q_);
	}
	if (sim_sectors_ > 0) {
		sim_ = std::make_unique<vox::SimRegion>(set_->generator(), sim_sectors_, 32, std::max(2, threads / 2));
	}
	// Island detection runs on workers (B8) and reads the region where it can. (set_ goes first in
	// create() and the destructor: its workers stop before the region they read.)
	vox::SimRegion *region = sim_.get();
	set_->set_region_fetch([region](const vox::IVec3s &sct, size_t need, vox::SectorOccupancy &o) {
		return region != nullptr && region->get_current(sct, need, o);
	});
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
	const int gpu_rings = gpu_from < n ? n - gpu_from : 0;
	if (gpu_rings > 0) {
		// The CPU part holds the CPU rings (ring_probe: ~9 k bricks, ~380 k leaves, ~2.2 M payload
		// uints each, with headroom for size classes); the GPU part is pages for the rest (sized
		// from gpu_ring_probe, with headroom for rougher terrain) and fixed refs per sector slot.
		const uint32_t cpu_rings = uint32_t(gpu_from);
		vox::GenLayout &g = cap_.gen;
		g.first_ring = uint32_t(gpu_from);
		g.slot_base = slots_per_ring * cpu_rings;
		g.slots = slots_per_ring * uint32_t(gpu_rings);
		// gpu_ring_probe used at most ~460 brick, ~840 leaf, ~1,070 payload pages per ring.
		// The planet's rough ground over its caves takes more (planet_pass.gd _pools), and its near rings the most of it: on a small
		// planet, which has fewer rings, as much as on a big one.
		const bool planet = planet_;
		const uint32_t share = planet ? std::max(5u, uint32_t(gpu_rings)) : uint32_t(gpu_rings);
		g.brick_pages = (planet ? 1000u : 750u) * share;
		g.leaf_pages = (planet ? 1800u : 1400u) * share;
		g.payload_pages = (planet ? 2200u : 1700u) * share;
		// CPU refs: a sector's list is at most 64 (4096 x 64 per ring), doubled for size-class
		// fragmentation.
		g.refs_base = (1u << 19) * cpu_rings;
		g.bricks_base = 40000u * cpu_rings;
		g.leaves_base = (3u << 19) * cpu_rings;
		// Room for the planet's rougher ground and its caves, and for the ground left and the ground come to side
		// by side (planet_pool_probe, --jumps); with the GPU rings' pages the buffer stays under 128 MiB, what
		// every Vulkan device must allow.
		g.payload_base = (35u << 18) * cpu_rings;
		cap_.refs = g.refs_base + g.slots * 64u;
		cap_.bricks = g.bricks_base + g.brick_pages * vox::GEN_BRICK_PAGE;
		cap_.leaves = g.leaves_base + g.leaf_pages * vox::GEN_LEAF_PAGE;
		cap_.payload = g.payload_base + g.payload_pages * vox::GEN_PAYLOAD_PAGE;
	}
	packer_ = std::make_unique<vox::GpuPacker>(cap_);
	for (int r = 0; r < n; ++r) {
		packer_->add_region(vox::RING_SECTORS, vox::RING_SECTORS, vox::RING_SECTORS, slots_per_ring * uint32_t(r), heights_per_ring() * uint32_t(r), INT32_MIN);
	}
	std::lock_guard<std::mutex> lock(mutex_);
	pending_.clear();
	ops_uploaded_ = 0;
	piece_uints_uploaded_ = 0;
	piece_sent_ = 0;
	gpu_base_ = 0;
	delta_half_ = 0;
	delta_sending_.reset();
	delta_on_gpu_.reset();
	delta_sent_ = 0;
	generation_ = ++g_generation;
	gpu_sectors_total_ = 0;
	if (gpu_rings > 0) {
		// First batch: the page stacks full (page i at index i), the GPU rings' height pyramids
		// "empty" (the renderer clears the rest of the generator state to zero).
		const vox::GenLayout &g = cap_.gen;
		vox::UploadBatch init;
		auto put = [&](uint8_t buf, uint32_t elem, const std::vector<uint32_t> &v) {
			vox::UploadRange r;
			r.buffer = buf;
			r.offset = elem * vox::GPU_ELEM_BYTES[buf];
			r.bytes.resize(v.size() * 4);
			std::memcpy(r.bytes.data(), v.data(), r.bytes.size());
			init.total_bytes += r.bytes.size();
			init.ranges.push_back(std::move(r));
		};
		std::vector<uint32_t> header(vox::GEN_HEADER, 0u);
		header[0] = g.brick_pages;
		header[2] = g.leaf_pages;
		header[4] = g.payload_pages;
		put(vox::BUF_GEN_STATE, 0, header);
		for (const auto &[base, count] : { std::pair{ g.brick_stack(), g.brick_pages }, std::pair{ g.leaf_stack(), g.leaf_pages }, std::pair{ g.payload_stack(), g.payload_pages } }) {
			std::vector<uint32_t> stack(count);
			for (uint32_t i = 0; i < count; ++i) {
				stack[i] = i;
			}
			put(vox::BUF_GEN_STATE, base, stack);
		}
		put(vox::BUF_HEIGHTS, heights_per_ring() * g.first_ring, std::vector<uint32_t>(size_t(heights_per_ring()) * uint32_t(gpu_rings), uint32_t(INT32_MIN)));
		pending_.push_back(std::move(init));
	}
}

void VoxelRings::set_planet_chart(const Quaternion &q) {
	planet_ = true;
	chart_q_[0] = float(q.x);
	chart_q_[1] = float(q.y);
	chart_q_[2] = float(q.z);
	chart_q_[3] = float(q.w);
	chart_ = vox::planet_chart(chart_q_);
}

Quaternion VoxelRings::get_planet_chart() const {
	return Quaternion(chart_q_[0], chart_q_[1], chart_q_[2], chart_q_[3]);
}

void VoxelRings::set_planet_face(int f) {
	if (f < 0) {
		planet_ = false;
		return;
	}
	float q[4];
	vox::planet_face_quat(f, q);
	set_planet_chart(Quaternion(q[0], q[1], q[2], q[3]));
}

void VoxelRings::to_grid(const Vector3 &p, double out[3]) const {
	const double w[3] = { double(p.x), double(p.y), double(p.z) };
	if (!planet_) {
		for (int k = 0; k < 3; ++k) {
			out[k] = w[k] / vox::VOXEL_SIZE_M;
		}
		return;
	}
	if (!vox::planet_to_grid(chart_, w, out)) {
		// Behind the face: far outside the rings (nothing there is drawn from them).
		out[0] = out[2] = 4.0 * vox::PLANET_FACE_HALF;
		out[1] = 1.0e6;
	}
}

namespace {
// The world's 5 cm voxels as solid / not, sector by sector (cached for one move_box call): ring 0's, else the
// simulation region's, else worked out from the generator and the log on a worker. The same voxels in all three.
struct OccCache {
	const vox::RingSet *set;
	const vox::SimRegion *region = nullptr;
	vox::FarSectors *far = nullptr;
	bool unknown = false;
	bool outside = false;  // something came from outside ring 0
	const std::vector<vox::BodySet::Near> *bodies = nullptr;  // solid where they are now (none: null)
	struct Entry {
		vox::IVec3s s;
		bool ok;
		std::unique_ptr<vox::SectorOccupancy> occ;
	};
	std::vector<Entry> entries;
	bool solid(int32_t x, int32_t y, int32_t z) {
		vox::IVec3s sc;
		sc[0] = x >> 6;
		sc[1] = y >> 6;
		sc[2] = z >> 6;
		Entry *e = nullptr;
		for (Entry &c : entries) {
			if (c.s == sc) {
				e = &c;
				break;
			}
		}
		if (!e) {
			Entry n;
			n.s = sc;
			n.occ = std::make_unique<vox::SectorOccupancy>();
			n.ok = set->sector_occupancy(0, sc, *n.occ);
			if (!n.ok) {
				outside = true;
				n.ok = (region && region->get(sc, *n.occ)) || (far && far->get(sc, *n.occ));
			}
			entries.push_back(std::move(n));
			e = &entries.back();
		}
		if (!e->ok) {
			unknown = true;
			return true;
		}
		return ((e->occ->rows[vox::occ_row(y & 63, z & 63)] >> (x & 63)) & 1u) || body_at(x, y, z) != nullptr;
	}
	const vox::BodySet::Near *body_at(int32_t x, int32_t y, int32_t z) const {
		if (bodies) {
			const double vs = vox::VOXEL_SIZE_M;
			const double m[3] = { (x + 0.5) * vs, (y + 0.5) * vs, (z + 0.5) * vs };
			for (const vox::BodySet::Near &b : *bodies) {
				if (b.solid(m)) {
					return &b;
				}
			}
		}
		return nullptr;
	}
};

// Is any voxel of [lo, hi) (inclusive cell ranges) solid?
bool any_solid(OccCache &c, const int32_t lo[3], const int32_t hi[3]) {
	for (int32_t z = lo[2]; z <= hi[2]; ++z) {
		for (int32_t y = lo[1]; y <= hi[1]; ++y) {
			for (int32_t x = lo[0]; x <= hi[0]; ++x) {
				if (c.solid(x, y, z)) {
					return true;
				}
			}
		}
	}
	return false;
}

// Move the box (centre p, half h) along `axis` by d; returns how far it went (stopped at a solid voxel).
double sweep(OccCache &c, double p[3], const double h[3], int axis, double d, bool &hit) {
	constexpr double EPS = 1e-4;
	// Overlap is judged on the box shrunk by 3% of a voxel: callers hold positions in float32 world
	// metres (0.1-0.2 mm at the planet's radius, ~0.005 voxel), so a box resting on a voxel's top comes
	// back from the round trip a hair inside it, and would be blocked sideways by the ground it stands on.
	constexpr double SHRINK = 0.03;
	hit = false;
	if (d == 0.0) {
		return 0.0;
	}
	int32_t lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		lo[k] = int32_t(std::floor(p[k] - h[k] + SHRINK));
		hi[k] = int32_t(std::floor(p[k] + h[k] - SHRINK));
	}
	const double lead = d > 0 ? p[axis] + h[axis] : p[axis] - h[axis];
	const double target = lead + d;
	if (d > 0) {
		for (int32_t s = int32_t(std::floor(lead - SHRINK)) + 1; s <= int32_t(std::floor(target)); ++s) {
			int32_t a[3] = { lo[0], lo[1], lo[2] }, b[3] = { hi[0], hi[1], hi[2] };
			a[axis] = b[axis] = s;
			if (any_solid(c, a, b)) {
				const double moved = std::max(0.0, double(s) - EPS - lead);
				p[axis] += moved;
				hit = true;
				return moved;
			}
		}
	} else {
		for (int32_t s = int32_t(std::floor(lead + SHRINK)) - 1; s >= int32_t(std::floor(target)); --s) {
			int32_t a[3] = { lo[0], lo[1], lo[2] }, b[3] = { hi[0], hi[1], hi[2] };
			a[axis] = b[axis] = s;
			if (any_solid(c, a, b)) {
				const double moved = std::min(0.0, double(s + 1) + EPS - lead);
				p[axis] += moved;
				hit = true;
				return moved;
			}
		}
	}
	p[axis] += d;
	return d;
}
} // namespace

Dictionary VoxelRings::move_box(Vector3 pos, Vector3 half, Vector3 delta, float step) {
	return walk_box(pos, half, delta, step, Vector3(), nullptr, nullptr);
}

Dictionary VoxelRings::walk_box(Vector3 pos, Vector3 half, Vector3 delta, float step, Vector3 carry,
		const std::vector<vox::BodySet::Near> *bodies, WalkContact *contact) {
	Dictionary out;
	if (!set_) {
		return out;
	}
	if (start_) {
		// Its edits are still being gathered: the ground without them may not be the ground.
		out["unknown"] = true;
		return out;
	}
	OccCache c;
	c.set = set_.get();
	c.region = sim_.get();
	if (!walk_far_) {
		walk_far_ = std::make_unique<vox::FarSectors>(set_->generator(), 2, 64);
	}
	walk_far_changed_.clear();
	walk_far_->update(set_->edits().snapshot(), walk_far_changed_);
	c.far = walk_far_.get();
	double p[3] = { pos.x, pos.y, pos.z };
	const double h[3] = { half.x, half.y, half.z };
	if (bodies && !bodies->empty()) {
		// Along with the body it stands on (only the ground stops that), then out of any that came into it: the
		// shortest way that is free, to the sides or up. None: they do not count this time (it is not trapped).
		bool any = false;
		for (int k = 0; k < 3; ++k) {
			sweep(c, p, h, k, carry[k], any);
		}
		c.bodies = bodies;
		constexpr double SHRINK = 0.03;
		auto range = [&](const double q[3], int32_t lo[3], int32_t hi[3]) {
			for (int k = 0; k < 3; ++k) {
				lo[k] = int32_t(std::floor(q[k] - h[k] + SHRINK));
				hi[k] = int32_t(std::floor(q[k] + h[k] - SHRINK));
			}
		};
		int32_t lo[3], hi[3];
		range(p, lo, hi);
		bool in = false;
		for (int32_t z = lo[2]; z <= hi[2] && !in; ++z) {
			for (int32_t y = lo[1]; y <= hi[1] && !in; ++y) {
				for (int32_t x = lo[0]; x <= hi[0] && !in; ++x) {
					in = c.body_at(x, y, z) != nullptr;
				}
			}
		}
		if (in) {
			static const int DIRS[9][3] = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { 0, 1, 0 }, { 1, 0, 1 }, { 1, 0, -1 }, { -1, 0, 1 }, { -1, 0, -1 } };
			bool out_of_it = false;
			for (int d = 1; d <= 10 && !out_of_it; ++d) {
				for (const auto &dir : DIRS) {
					const double q[3] = { p[0] + dir[0] * d, p[1] + dir[1] * d, p[2] + dir[2] * d };
					range(q, lo, hi);
					if (!any_solid(c, lo, hi)) {
						std::copy(q, q + 3, p);
						out_of_it = true;
						break;
					}
				}
			}
			if (!out_of_it) {
				c.bodies = nullptr;
				out["inside"] = true;
			}
		}
	}
	out["base"] = Vector3(float(p[0]), float(p[1]), float(p[2]));  // where its own move starts
	bool hit_y = false, hit_x = false, hit_z = false;
	sweep(c, p, h, 1, delta.y, hit_y);
	const bool grounded = hit_y && delta.y < 0.0;
	double stepped = 0.0;
	double q[3] = { p[0], p[1], p[2] };
	sweep(c, q, h, 0, delta.x, hit_x);
	sweep(c, q, h, 2, delta.z, hit_z);
	// The body in the cells right beside (or under) the box at `at`, and the middle of where they touch.
	auto find = [&](const double at[3], int axis, int side, uint32_t &id) -> const vox::BodySet::Near * {
		int32_t lo[3], hi[3];
		for (int k = 0; k < 3; ++k) {
			lo[k] = int32_t(std::floor(at[k] - h[k] + 0.03));
			hi[k] = int32_t(std::floor(at[k] + h[k] - 0.03));
		}
		lo[axis] = hi[axis] = side > 0 ? int32_t(std::floor(at[axis] + h[axis] + 0.03)) : int32_t(std::floor(at[axis] - h[axis] - 0.03));
		double sum[3] = { 0, 0, 0 };
		int n = 0;
		const vox::BodySet::Near *found = nullptr;
		for (int32_t z = lo[2]; z <= hi[2]; ++z) {
			for (int32_t y = lo[1]; y <= hi[1]; ++y) {
				for (int32_t x = lo[0]; x <= hi[0]; ++x) {
					const vox::BodySet::Near *b = c.body_at(x, y, z);
					if (b && (!found || b == found)) {
						found = b;
						sum[0] += x + 0.5, sum[1] += y + 0.5, sum[2] += z + 0.5;
						n++;
					}
				}
			}
		}
		for (int k = 0; k < 3 && n > 0; ++k) {
			contact->at[k] = sum[k] / n * double(vox::VOXEL_SIZE_M);
		}
		id = found ? found->id : 0;
		return found;
	};
	bool climb = true;
	if (contact && c.bodies && (hit_x || hit_z)) {
		const vox::BodySet::Near *b = hit_x ? find(q, 0, delta.x > 0 ? 1 : -1, contact->block_id) : nullptr;
		if (!b && hit_z) {
			b = find(q, 2, delta.z > 0 ? 1 : -1, contact->block_id);
		}
		contact->blocked = b != nullptr;
		climb = !b || b->climb;
	}
	if ((hit_x || hit_z) && grounded && climb && step > 0.0f) {
		// A ledge: up by as much as it takes (at most `step`), across, then back down onto it.
		double r[3] = { p[0], p[1], p[2] };
		bool up_hit = false, rx = false, rz = false, down_hit = false;
		const double rose = sweep(c, r, h, 1, double(step), up_hit);
		sweep(c, r, h, 0, delta.x, rx);
		sweep(c, r, h, 2, delta.z, rz);
		sweep(c, r, h, 1, -rose, down_hit);
		const double gained = std::abs(r[0] - p[0]) + std::abs(r[2] - p[2]);
		const double plain = std::abs(q[0] - p[0]) + std::abs(q[2] - p[2]);
		if (gained > plain + 1e-6) {
			stepped = r[1] - p[1];
			q[0] = r[0];
			q[1] = r[1];
			q[2] = r[2];
			hit_x = rx;
			hit_z = rz;
		}
	}
	if (contact && c.bodies) {
		const double at[3] = { contact->at[0], contact->at[1], contact->at[2] };
		contact->standing = grounded && find(q, 1, -1, contact->stand_id) != nullptr;
		std::copy(at, at + 3, contact->at);  // where it is blocked
	}
	out["position"] = Vector3(float(q[0]), float(q[1]), float(q[2]));
	out["hit"] = Vector3i(hit_x ? 1 : 0, hit_y ? 1 : 0, hit_z ? 1 : 0);
	out["grounded"] = grounded;
	out["unknown"] = c.unknown;
	out["far"] = c.outside;
	out["stepped"] = stepped;
	return out;
}

Vector3 VoxelRings::grid_to_world(double x, double y, double z) const {
	if (!planet_) {
		const double vs = vox::VOXEL_SIZE_M;
		return Vector3(float(x * vs), float(y * vs), float(z * vs));
	}
	const double g[3] = { x, y, z };
	double w[3];
	vox::planet_to_world(chart_, g, w);
	return Vector3(float(w[0]), float(w[1]), float(w[2]));
}

Vector3 VoxelRings::world_to_grid_v(Vector3 p) const {
	double g[3];
	to_grid(p, g);
	return Vector3(float(g[0]), float(g[1]), float(g[2]));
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
	if (start_ && !land_start()) {
		return 0;  // its edits are still being gathered: nothing is built without them
	}
	const auto t0 = std::chrono::steady_clock::now();
	double cam_g[3];
	to_grid(camera, cam_g);
	set_->set_camera(cam_g[0], cam_g[1], cam_g[2]);
	// Sector edits left over from big ops (Docs/BackendPlan.md B1), then the islands they cut.
	take_incoming();
	edit_apply_ms_last_ = set_->edits_queued() > 0 ? set_->apply_pending(EDIT_FRAME_MS) : 0.0;
	tell_changes();
	run_detach();
	{
		const auto i0 = std::chrono::steady_clock::now();
		const size_t had = detached_.size();
		set_->take_far_islands(detached_);
		if (detached_.size() > had) {
			island_ms_last_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - i0).count();
		}
	}
	if (sim_) {
		// After this frame's ops (edits, islands), so it never serves a sector an op has touched.
		const double *c = cam_g;
		const auto s0 = std::chrono::steady_clock::now();
		sim_->update(c, set_->edits().snapshot(), SIM_COMMIT_MS, sim_changed_);
		sim_update_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - s0).count();
	}
	last_committed_ = set_->poll(commit_ms);
	const auto t1 = std::chrono::steady_clock::now();

	vox::UploadBatch batch;
	step_compaction(batch);  // B4: may move the base (then every op is sent again, below)
	emit_gpu_ops(batch);  // before any chunk that may list them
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
	emit_gpu_chunks(batch);
	for (int r = set_->gpu_from_ring(); r < set_->ring_count(); ++r) {
		set_->after_pack(r);  // every job of a finished move is in this batch: grow after it
	}
	// A ring whose move just completed may need the next one now (its shrink goes out last, before
	// any data of the slab it makes room for, which is packed next frame at the earliest).
	set_->set_camera(cam_g[0], cam_g[1], cam_g[2]);
	emit_changes();
	last_pack_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count();
	packed_total_ += batch.total_bytes;
	last_commit_ms_ = std::chrono::duration<double, std::milli>(t1 - t0).count();
	last_update_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	if (!batch.ranges.empty() || !batch.gen.empty()) {
		batch.coalesce();
		std::lock_guard<std::mutex> lock(mutex_);
		pending_.push_back(std::move(batch));
	}
	return int(n);
}

void VoxelRings::emit_gpu_ops(vox::UploadBatch &batch) {
	if (!cap_.gen.first_ring || first_delta_) {
		return;
	}
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	// GPU op g is log op gpu_base_ + g (B4: compaction moves the base).
	size_t n = ops ? std::min(ops->size(), gpu_base_ + size_t(vox::GEN_MAX_OPS)) : 0;
	ops_held_ = false;
	if (ops_uploaded_ >= n) {
		return;
	}
	// Where each op's data is (gpu_layout.h BUF_GEN_DELTAS): the compacted head's in its half (uploaded before the
	// switch), a piece's after the pieces before it. A few MB a frame: the first op whose data is not all there
	// waits, with every op after it and every sector to generate (ops_held_).
	std::vector<uint32_t> heads(n - ops_uploaded_, 0u);
	size_t budget = DELTA_BYTES_PER_FRAME / 4;
	for (size_t i = ops_uploaded_; i < n; ++i) {
		const vox::EditOp &op = (*ops)[i];
		if (op.is_head()) {
			heads[i - ops_uploaded_] = 1u + vox::GEN_PIECE_UINTS + uint32_t(delta_half_) * vox::GEN_DELTA_UINTS;
			continue;
		}
		const size_t uints = size_t(op.piece_uints());
		if (uints == 0 || piece_uints_uploaded_ + uints > vox::GEN_PIECE_UINTS) {
			continue;  // head 0: changes nothing (the CPU stops making pieces before this)
		}
		const size_t now = std::min(uints - piece_sent_, budget);
		if (now > 0) {
			vox::UploadRange r;
			r.buffer = vox::BUF_GEN_DELTAS;
			r.offset = uint32_t((size_t(vox::GEN_MAX_OPS) + piece_uints_uploaded_ + piece_sent_) * 4);
			r.bytes.resize(now * 4);
			std::memcpy(r.bytes.data(), op.delta->gpu.data() + piece_sent_, now * 4);
			batch.total_bytes += r.bytes.size();
			batch.ranges.push_back(std::move(r));
			piece_sent_ += now;
			budget -= now;
		}
		if (piece_sent_ < uints) {
			n = i;
			ops_held_ = true;
			break;
		}
		heads[i - ops_uploaded_] = uint32_t(piece_uints_uploaded_ + 1);
		piece_uints_uploaded_ += uints;
		piece_sent_ = 0;
	}
	if (ops_uploaded_ >= n) {
		return;
	}
	const size_t g0 = ops_uploaded_ - gpu_base_;
	vox::UploadRange r;
	r.buffer = vox::BUF_GEN_OPS;
	r.offset = uint32_t(g0 * 2 * vox::GPU_ELEM_BYTES[vox::BUF_GEN_OPS]);
	r.bytes.resize((n - ops_uploaded_) * 32);
	for (size_t i = ops_uploaded_; i < n; ++i) {
		const vox::EditOp &op = (*ops)[i];
		const bool sphere = op.shape == vox::EditShape::Sphere;
		const int32_t w[8] = { int32_t(uint32_t(op.shape) | (uint32_t(op.mode) << 8)), int32_t(op.value), op.a[0], op.a[1],
			op.a[2], sphere ? op.r : op.b[0], op.b[1], op.b[2] };
		std::memcpy(r.bytes.data() + (i - ops_uploaded_) * 32, w, 32);
	}
	batch.total_bytes += r.bytes.size();
	batch.ranges.push_back(std::move(r));
	vox::UploadRange h;
	h.buffer = vox::BUF_GEN_DELTAS;
	h.offset = uint32_t(g0 * 4);
	h.bytes.resize((n - ops_uploaded_) * 4);
	std::memcpy(h.bytes.data(), heads.data(), h.bytes.size());
	batch.total_bytes += h.bytes.size();
	batch.ranges.push_back(std::move(h));
	ops_uploaded_ = n;
}

void VoxelRings::step_compaction(vox::UploadBatch &batch) {
	const bool gpu = cap_.gen.first_ring != 0;
	if (gpu) {
		// A Delta the GPU does not have (a loaded log starts with one): before any op or sector, a few
		// MB a frame.
		const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
		const size_t b = set_->edits().base();
		if (ops && b < ops->size() && (*ops)[b].is_head() && (*ops)[b].delta != delta_on_gpu_ &&
				b == gpu_base_ && (*ops)[b].delta->gpu.size() <= vox::GEN_DELTA_UINTS) {
			const auto &d = (*ops)[b].delta;
			if (!first_delta_) {
				first_delta_ = true;
				delta_sent_ = 0;
			}
			const size_t now = std::min(d->gpu.size() - delta_sent_, DELTA_BYTES_PER_FRAME / 4);
			vox::UploadRange r;
			r.buffer = vox::BUF_GEN_DELTAS;
			r.offset = uint32_t((size_t(vox::GEN_MAX_OPS) + vox::GEN_PIECE_UINTS + size_t(delta_half_) * vox::GEN_DELTA_UINTS + delta_sent_) * 4);
			r.bytes.resize(now * 4);
			std::memcpy(r.bytes.data(), d->gpu.data() + delta_sent_, r.bytes.size());
			batch.total_bytes += r.bytes.size();
			batch.ranges.push_back(std::move(r));
			delta_sent_ += now;
			if (delta_sent_ < d->gpu.size()) {
				return;
			}
			delta_on_gpu_ = d;
			delta_sent_ = 0;
			first_delta_ = false;
		}
	}
	if (!set_->compacting()) {
		const vox::EditLog &log = set_->edits();
		const bool want = force_compact_ || set_->wants_compaction() || log.size() - log.base() >= COMPACT_OPS || log.piece_uints() > vox::GEN_PIECE_UINTS / 4 ||
				(gpu && log.size() - gpu_base_ > size_t(vox::GEN_MAX_OPS) * 3 / 4);
		if (want) {
			set_->start_compaction(gpu ? vox::GEN_DELTA_UINTS : size_t(1) << 30);
		}
		force_compact_ = false;
		return;
	}
	if (!gpu) {
		set_->land_compaction();
		return;
	}
	const std::shared_ptr<const vox::EditDelta> d = set_->compaction_delta();
	if (d && d != delta_sending_) {
		delta_sending_ = d;
		delta_sent_ = 0;
	}
	if (delta_sending_ && delta_sent_ < delta_sending_->gpu.size()) {
		// Into the half not in use, a few MB a frame.
		const size_t left = delta_sending_->gpu.size() - delta_sent_;
		const size_t now = std::min(left, DELTA_BYTES_PER_FRAME / 4);
		vox::UploadRange r;
		r.buffer = vox::BUF_GEN_DELTAS;
		r.offset = uint32_t((size_t(vox::GEN_MAX_OPS) + vox::GEN_PIECE_UINTS + size_t(1 - delta_half_) * vox::GEN_DELTA_UINTS + delta_sent_) * 4);
		r.bytes.resize(now * 4);
		std::memcpy(r.bytes.data(), delta_sending_->gpu.data() + delta_sent_, now * 4);
		batch.total_bytes += r.bytes.size();
		batch.ranges.push_back(std::move(r));
		delta_sent_ += now;
		return;  // land next frame at the earliest: these bytes go first
	}
	const bool built = d != nullptr;
	if (!set_->land_compaction()) {
		return;
	}
	if (built) {
		delta_on_gpu_ = delta_sending_;
		// The log switched: every GPU op from the new base again (the Delta reads the new half), and
		// the data of the pieces still live.
		delta_half_ = 1 - delta_half_;
		gpu_base_ = set_->edits().base();
		ops_uploaded_ = gpu_base_;
		piece_uints_uploaded_ = 0;
		piece_sent_ = 0;
	}
	delta_sending_.reset();
	delta_sent_ = 0;
}

void VoxelRings::emit_gpu_chunks(vox::UploadBatch &batch) {
	last_gpu_sectors_ = 0;
	if (!cap_.gen.first_ring || first_delta_ || ops_held_ || set_->gpu_jobs_queued() == 0) {
		return;
	}
	size_t budget = size_t(std::max(1, gpu_sectors_per_frame_));
	if (gpu_gen_ms_.load() > 0.0f) {
		double want;
		{
			std::lock_guard<std::mutex> lock(mutex_);
			want = gpu_budget_sectors_;
		}
		budget = std::clamp(size_t(want), std::min<size_t>(GEN_MIN_SECTORS, budget), budget);
	}
	last_gpu_budget_ = int(budget);
	std::vector<vox::GpuSectorJob> jobs;
	set_->take_gpu_jobs(budget, jobs);
	last_gpu_sectors_ = int(jobs.size());
	gpu_sectors_total_ += jobs.size();
	const uint32_t slots_per_ring = vox::RING_SECTORS * vox::RING_SECTORS * vox::RING_SECTORS;
	for (size_t at = 0; at < jobs.size(); at += vox::GEN_MAX_SECTORS) {
		const size_t end = std::min(jobs.size(), at + size_t(vox::GEN_MAX_SECTORS));
		vox::GenChunk c;
		// Column jobs: one per (ring, sx, sz, storage) run; queued sectors of a column are adjacent.
		std::vector<int32_t> cols, secs;
		int32_t last[4] = { 0, 0, -1, 0 };
		for (size_t i = at; i < end; ++i) {
			const vox::GpuSectorJob &j = jobs[i];
			if (c.n_col == 0 || last[0] != j.sx || last[1] != j.sz || last[2] != j.ring || last[3] != j.storage_y_lo) {
				last[0] = j.sx;
				last[1] = j.sz;
				last[2] = j.ring;
				last[3] = j.storage_y_lo;
				cols.insert(cols.end(), last, last + 4);
				c.n_col++;
			}
			const uint32_t slot = slots_per_ring * uint32_t(j.ring) + uint32_t(j.sx & 15) + 16u * (uint32_t(j.sy & 15) + 16u * uint32_t(j.sz & 15));
			const int32_t sj[4] = { int32_t(c.n_col - 1), j.sy, int32_t(slot), 0 };
			secs.insert(secs.end(), sj, sj + 4);
			c.n_sec++;
			c.ring_mask |= 1u << uint32_t(j.ring);
		}
		// Edit ops per sector (EditPlan step 2): every op so far that touches it, in log order; and the
		// chunk's fill ops for the heights pass (a placed sphere may rise above the ground).
		if (ops_uploaded_ > 0) {
			const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
			std::vector<uint32_t> lists, which, fills;
			std::vector<size_t> at_of(c.n_sec, SIZE_MAX);
			for (size_t i = at; i < end; ++i) {
				const vox::GpuSectorJob &j = jobs[i];
				const int32_t lo[3] = { j.sx * vox::SECTOR_VOX, j.sy * vox::SECTOR_VOX, j.sz * vox::SECTOR_VOX };
				const int32_t hi[3] = { lo[0] + vox::SECTOR_VOX, lo[1] + vox::SECTOR_VOX, lo[2] + vox::SECTOR_VOX };
				which.clear();
				vox::ops_touching(*ops, gpu_base_, j.ring, lo, hi, which);
				while (!which.empty() && which.back() >= ops_uploaded_) {
					which.pop_back();  // not on the GPU yet (past GEN_MAX_OPS)
				}
				for (uint32_t &w : which) {
					w -= uint32_t(gpu_base_);  // GPU op indices
				}
				if (which.empty() || lists.size() + 1 + which.size() > vox::GEN_OPLIST_MAX / 2) {
					continue;
				}
				at_of[i - at] = lists.size();
				lists.push_back(uint32_t(which.size()));
				lists.insert(lists.end(), which.begin(), which.end());
			}
			// Fill ops over each column's whole storage height: the heights pass rewrites the column's
			// pyramid cell, which must stay above every placed voxel of the column, not only this
			// chunk's sectors.
			for (size_t k = 0; k + 3 < cols.size(); k += 4) {
				const int32_t lo[3] = { cols[k] * vox::SECTOR_VOX, cols[k + 3] * vox::SECTOR_VOX, cols[k + 1] * vox::SECTOR_VOX };
				const int32_t hi[3] = { lo[0] + vox::SECTOR_VOX, lo[1] + vox::RING_SECTORS * vox::SECTOR_VOX, lo[2] + vox::SECTOR_VOX };
				which.clear();
				vox::ops_touching(*ops, gpu_base_, cols[k + 2], lo, hi, which);
				for (uint32_t i : which) {
					const uint32_t g = i - uint32_t(gpu_base_);
					if (i < ops_uploaded_ && (*ops)[i].mode == vox::EditMode::Fill && std::find(fills.begin(), fills.end(), g) == fills.end()) {
						fills.push_back(g);
					}
				}
			}
			if (!lists.empty() || !fills.empty()) {
				std::sort(fills.begin(), fills.end());
				if (fills.size() > vox::GEN_OPLIST_MAX / 2 - 1) {
					fills.resize(vox::GEN_OPLIST_MAX / 2 - 1);
				}
				c.op_list.push_back(uint32_t(fills.size()));
				c.op_list.insert(c.op_list.end(), fills.begin(), fills.end());
				const size_t base = c.op_list.size();
				c.op_list.insert(c.op_list.end(), lists.begin(), lists.end());
				for (uint32_t k = 0; k < c.n_sec; ++k) {
					if (at_of[k] != SIZE_MAX) {
						secs[size_t(k) * 4 + 3] = int32_t(base + at_of[k] + 1);
					}
				}
			}
		}
		c.jobs = std::move(cols);
		c.jobs.insert(c.jobs.end(), secs.begin(), secs.end());
		batch.gen.push_back(std::move(c));
	}
}

void VoxelRings::report_gen_cost(double ms, uint32_t sectors) {
	const float target = gpu_gen_ms_.load();
	if (sectors == 0 || ms <= 0.0 || target <= 0.0f) {
		return;
	}
	// What that frame's count would have cost at the budget, at most double, half as a step.
	const double want = double(sectors) * std::clamp(double(target) / ms, 0.5, 2.0);
	std::lock_guard<std::mutex> lock(mutex_);
	last_gen_ms_ = ms;
	gpu_budget_sectors_ = std::clamp(0.5 * (gpu_budget_sectors_ + want), double(GEN_MIN_SECTORS), 4096.0);
}

Dictionary VoxelRings::get_frame_stats() const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const vox::RingSet::Stats s = set_->stats();
	d["rings"] = s.rings;
	d["rings_ready"] = s.rings_ready;
	d["rings_near"] = s.rings_near;
	d["near_mask"] = s.near_mask;
	d["rings_built"] = s.rings_built;
	d["jobs_pending"] = s.jobs_pending;
	d["builds_waiting"] = s.builds_waiting;
	d["moves"] = int64_t(s.moves);
	d["restarts"] = int64_t(s.restarts);
	d["last_update_ms"] = last_update_ms_;
	d["last_commit_ms"] = last_commit_ms_;
	d["last_pack_ms"] = last_pack_ms_;
	d["edits_queued"] = int64_t(set_->edits_queued());
	d["sim_update_ms"] = sim_update_ms_;
	d["far_islands_pending"] = set_->far_islands_pending();
	d["edit_apply_ms"] = edit_apply_ms_last_;
	d["last_committed"] = last_committed_;
	d["last_gpu_sectors"] = last_gpu_sectors_;
	d["gpu_sector_budget"] = last_gpu_budget_;
	{
		std::lock_guard<std::mutex> lock(mutex_);
		d["gpu_last_gen_ms"] = last_gen_ms_;
	}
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
	d["rings_near"] = s.rings_near;
	d["rings_built"] = s.rings_built;
	d["jobs_pending"] = s.jobs_pending;
	d["builds_waiting"] = s.builds_waiting;
	d["sectors_committed"] = int64_t(s.sectors_committed);
	d["moves"] = int64_t(s.moves);
	d["restarts"] = int64_t(s.restarts);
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
	double full[4];
	packer_->fullness(full);
	d["gpu_pool_fullness"] = Vector4(float(full[0]), float(full[1]), float(full[2]), float(full[3]));
	d["gpu_pool_bytes"] = int64_t(cap_.total_bytes());
	d["gpu_bricks_live"] = int64_t(p.bricks_live);
	d["gpu_from_ring"] = int64_t(cap_.gen.first_ring);
	d["gpu_sectors_total"] = int64_t(gpu_sectors_total_);
	d["gpu_jobs_queued"] = int64_t(set_->gpu_jobs_queued());
	return d;
}

namespace {
int32_t to_voxel(float metres) {
	return int32_t(std::floor(double(metres) / double(vox::VOXEL_SIZE_M)));
}
} // namespace

float VoxelRings::edit_sphere(Vector3 centre, float radius, int mode, int value) {
	if (!set_ || mode < 0 || mode > 2) {
		return 0.0f;
	}
	vox::EditOp op;
	if (planet_) {
		const double c[3] = { double(centre.x), double(centre.y), double(centre.z) };
		if (start_ || !vox::planet_sphere_op(chart_, c, double(radius), vox::EditMode(mode), vox::Value(value), op)) {
			return 0.0f;  // it comes with the edits it starts with, or is past this grid's reach
		}
	} else {
		op.shape = vox::EditShape::Sphere;
		op.mode = vox::EditMode(mode);
		op.value = vox::Value(value);
		const double vs = vox::VOXEL_SIZE_M;
		double g[3];
		to_grid(centre, g);
		op.a[0] = int32_t(std::lround(g[0]));
		op.a[1] = int32_t(std::lround(g[1]));
		op.a[2] = int32_t(std::lround(g[2]));
		op.r = std::max(1, int32_t(std::lround(double(radius) / vs)));
	}
	return play(op);
}

float VoxelRings::edit_box(Vector3 lo, Vector3 hi, int mode, int value) {
	if (!set_ || mode < 0 || mode > 2) {
		return 0.0f;
	}
	vox::EditOp op;
	op.shape = vox::EditShape::Box;
	op.mode = vox::EditMode(mode);
	op.value = vox::Value(value);
	if (planet_) {
		// The planet: the box between its corners' cells in the grid.
		double gl[3], gh[3];
		to_grid(lo, gl);
		to_grid(hi, gh);
		for (int k = 0; k < 3; ++k) {
			op.a[k] = int32_t(std::floor(std::min(gl[k], gh[k])));
			op.b[k] = int32_t(std::floor(std::max(gl[k], gh[k])));
		}
	} else {
		op.a[0] = to_voxel(lo.x);
		op.a[1] = to_voxel(lo.y);
		op.a[2] = to_voxel(lo.z);
		op.b[0] = to_voxel(hi.x);
		op.b[1] = to_voxel(hi.y);
		op.b[2] = to_voxel(hi.z);
	}
	return play(op);
}

float VoxelRings::play(const vox::EditOp &op) {
	if (!incoming_.empty()) {
		auto in = std::make_shared<Incoming>();
		in->op = op;
		in->cut = true;
		incoming_.push_back(std::move(in));
		return 0.0f;
	}
	count_dig(op);
	const double ms = set_->add_edit(op);
	after_edit(op);
	return float(ms);
}

void VoxelRings::take_incoming() {
	while (!incoming_.empty() && incoming_.front()->done.load(std::memory_order_acquire)) {
		const std::shared_ptr<Incoming> in = std::move(incoming_.front());
		incoming_.pop_front();
		if (!in->reaches) {
			continue;
		}
		if (set_->edits().piece_uints() + in->op.piece_uints() > set_->log_room()) {
			ERR_PRINT_ONCE("VoxelRings: no room for more cut pieces in the edit log; some are not played in");
			all_edits_ = false;
			continue;
		}
		if (in->cut) {
			count_dig(in->op);
		}
		set_->add_edit(in->op, 0.0);
		if (in->cut) {
			after_edit(in->op);
		}
	}
}

void VoxelRings::count_dig(const vox::EditOp &op) {
	if (count_digs_ && op.mode != vox::EditMode::Paint) {
		set_->count_dig(op);
	}
}

Dictionary VoxelRings::take_dug() {
	Dictionary d;
	std::array<uint64_t, 256> n{};
	if (set_ && set_->take_dug(n)) {
		for (int m = 1; m < 256; ++m) {
			if (n[size_t(m)] > 0) {
				d[m] = int64_t(n[size_t(m)]);
			}
		}
	}
	return d;
}

Dictionary VoxelRings::take_filled() {
	Dictionary d;
	std::array<uint64_t, 256> n[2];
	if (set_ && set_->take_filled(n[0], n[1])) {
		for (int k = 0; k < 2; ++k) {
			Dictionary of;
			for (int m = 1; m < 256; ++m) {
				if (n[k][size_t(m)] > 0) {
					of[m] = int64_t(n[k][size_t(m)]);
				}
			}
			d[k == 0 ? "made" : "took"] = of;
		}
	}
	return d;
}

int VoxelRings::scan_ore(Vector3 at, float radius) {
	if (!set_ || !planet_ || !(radius > 0.0f) || radius > 200.0f) {
		return 0;
	}
	const double p[3] = { double(at.x), double(at.y), double(at.z) };
	return set_->scan_ore(chart_, p, double(radius));
}

Array VoxelRings::take_ore() {
	Array a;
	if (set_) {
		std::vector<vox::RingSet::OreFound> found;
		set_->take_ore(found);
		for (const auto &f : found) {
			Dictionary d;
			d["position"] = Vector3(float(f.at[0]), float(f.at[1]), float(f.at[2]));
			d["radius"] = float(f.radius);
			d["material"] = int(f.material);
			d["voxels"] = int64_t(f.voxels);
			a.push_back(d);
		}
	}
	return a;
}

bool VoxelRings::is_counting_digs() const {
	if (set_ && set_->digs_counting() > 0) {
		return true;
	}
	for (const auto &in : incoming_) {
		if (count_digs_ && in->cut && in->op.mode != vox::EditMode::Paint) {
			return true;  // not in the log yet
		}
	}
	return false;
}

String VoxelRings::material_name(int material) {
	return String(vox::material_name(uint32_t(material)));
}

void VoxelRings::after_edit(const vox::EditOp &op) {
	if (!islands_enabled_ || op.mode != vox::EditMode::Carve) {
		return;
	}
	detach_waiting_.emplace_back(set_->edits().size(), op);
	run_detach();
}

void VoxelRings::run_detach() {
	// In log order, each once ring 0 has its op (and every op before it).
	while (!detach_waiting_.empty() && detach_waiting_.front().first <= set_->ring0_applied()) {
		const vox::EditOp op = detach_waiting_.front().second;
		detach_waiting_.pop_front();
		if (!islands_enabled_) {
			continue;
		}
		// On a worker (B8: the main thread no longer spends 2-5 ms a cut): sectors from the simulation
		// region, else from the generator and the log; taken by take_far_islands a frame or so later.
		set_->detach_islands_far(op);
	}
}

bool VoxelRings::add_ops_raw(const std::vector<vox::EditOp> &ops) {
	if (!set_ || start_ || !incoming_.empty()) {
		return false;
	}
	uint64_t uints = 0;
	for (const vox::EditOp &op : ops) {
		uints += op.piece_uints();
	}
	if (set_->edits().piece_uints() + uints > set_->log_room()) {
		set_->ask_for_room(uints);
		return false;
	}
	for (const vox::EditOp &op : ops) {
		set_->add_edit(op);
	}
	return true;
}

bool VoxelRings::add_ops_leaving(const std::vector<vox::EditOp> &ops) {
	if (ops.empty() || add_ops_raw(ops)) {
		return true;
	}
	bool noted = set_ != nullptr;
	for (const vox::EditOp &op : ops) {
		noted = noted && set_->journal_only(op);
	}
	all_edits_ = false;  // this log is not one to come back to
	return noted;
}

int64_t VoxelRings::debug_count_solid(Vector3i lo, Vector3i hi) const {
	if (!set_) {
		return 0;
	}
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	auto o = std::make_unique<vox::SectorOccupancy>();
	int64_t n = 0;
	for (int32_t sz = lo.z >> 6; sz <= (hi.z - 1) >> 6; ++sz) {
		for (int32_t sy = lo.y >> 6; sy <= (hi.y - 1) >> 6; ++sy) {
			for (int32_t sx = lo.x >> 6; sx <= (hi.x - 1) >> 6; ++sx) {
				const vox::IVec3s s = { sx, sy, sz };
				vox::generate_sector_occupancy(set_->generator(), ops.get(), s, *o);
				const int b0 = std::max(lo.x - sx * 64, 0), b1 = std::min(hi.x - sx * 64, 64);
				const uint64_t range = (b1 >= 64 ? ~uint64_t(0) : ((uint64_t(1) << b1) - 1)) & ~((uint64_t(1) << b0) - 1);
				for (int z = std::max(lo.z - sz * 64, 0); z < std::min(hi.z - sz * 64, 64); ++z) {
					for (int y = std::max(lo.y - sy * 64, 0); y < std::min(hi.y - sy * 64, 64); ++y) {
						n += std::popcount(o->rows[vox::occ_row(y, z)] & range);
					}
				}
			}
		}
	}
	return n;
}

Array VoxelRings::take_detached() {
	Array out;
	for (const vox::RingSet::Detached &d : detached_) {
		Dictionary e;
		e["lo"] = Vector3i(d.shape.lo[0], d.shape.lo[1], d.shape.lo[2]);
		e["hi"] = Vector3i(d.shape.hi[0], d.shape.hi[1], d.shape.hi[2]);
		e["voxels"] = int64_t(d.shape.voxels);
		out.push_back(e);
	}
	detached_.clear();
	return out;
}

void VoxelMaskEdits::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_count"), &VoxelMaskEdits::get_count);
	ClassDB::bind_static_method("VoxelMaskEdits", D_METHOD("debug_box", "chart", "lo", "size", "mode", "value", "values"), &VoxelMaskEdits::debug_box, DEFVAL(1));
}

void VoxelRings::set_mask_journal(bool on) {
	if (set_) {
		set_->set_mask_journal(on);
	}
}

Ref<VoxelMaskEdits> VoxelRings::take_mask_edits() {
	std::vector<vox::EditOp> ops;
	if (set_) {
		set_->take_mask_journal(ops);
	}
	if (ops.empty()) {
		return Ref<VoxelMaskEdits>();
	}
	Ref<VoxelMaskEdits> e;
	e.instantiate();
	e->ops = std::move(ops);
	std::memcpy(e->chart, chart_q_, sizeof(chart_q_));
	return e;
}

int VoxelRings::play_mask_edits(const Ref<VoxelMaskEdits> &e) {
	if (!set_ || start_ || e.is_null()) {
		return 0;
	}
	const bool same = std::memcmp(e->chart, chart_q_, sizeof(chart_q_)) == 0;
	const vox::PlanetFace from = vox::planet_chart(e->chart), to = chart_;
	for (const vox::EditOp &op : e->ops) {
		auto in = std::make_shared<Incoming>();
		if (same) {
			in->op = op;
		} else if (op.delta && op.delta->bricks() <= REMAP_BRICKS_NOW) {
			in->reaches = vox::planet_remap_piece(op, from, to, in->op);
		} else {
			in->done = false;
			set_->run([in, op, from, to]() {
				in->reaches = vox::planet_remap_piece(op, from, to, in->op);
				in->done.store(true, std::memory_order_release);
			});
		}
		incoming_.push_back(std::move(in));
	}
	take_incoming();
	return int(e->ops.size());
}

void VoxelRings::start_log(const Ref<VoxelPlanetEdits> &store, int area, const vox::EditLog &from, size_t seen) {
	if (!set_ || !planet_ || store.is_null()) {
		return;
	}
	stop_start();
	start_ = std::make_unique<LogStart>();
	LogStart *s = start_.get();
	s->store = store;
	s->area = area;
	s->from = from;
	store->edits.within(size_t(area), seen, s->edits);
	s->seen = store->edits.size();
	s->gen = set_->generator();
	std::memcpy(s->chart, chart_q_, sizeof(chart_q_));
	s->thread = std::thread([s, planet = vox::planet_state()]() {
		vox::set_planet_state(planet);
		const auto t0 = std::chrono::steady_clock::now();
		s->log = s->from.fork();
		s->whole = vox::planet_play(s->edits, s->gen, s->chart, s->log, &s->cancel);
		s->ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		s->done.store(true);
	});
}

void VoxelRings::stop_start() {
	if (start_) {
		start_->cancel.store(true);
		start_->thread.join();
		start_.reset();
	}
}

bool VoxelRings::land_start() {
	LogStart *s = start_.get();
	if (!s->done.load()) {
		return false;
	}
	const auto t0 = std::chrono::steady_clock::now();
	if (s->thread.joinable()) {
		s->thread.join();
	}
	// Those made meanwhile: a frame's or a few seconds' worth.
	s->store->edits.within(size_t(s->area), s->seen, s->edits);
	s->whole = vox::planet_play(s->edits, s->gen, s->chart, s->log, nullptr) && s->whole;
	all_edits_ = s->whole;
	if (!all_edits_) {
		WARN_PRINT("VoxelRings: more edits here than a log can hold; some cut pieces are missing");
	}
	set_->set_edits(std::move(s->log));
	ops_at_start_ = set_->edits().size();
	gpu_base_ = set_->edits().base();
	ops_uploaded_ = gpu_base_;
	start_ms_ = s->ms;
	start_.reset();
	start_land_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return true;
}

Dictionary VoxelRings::get_start_stats() const {
	Dictionary d;
	d["waiting"] = start_ != nullptr;
	d["all"] = has_all_edits();
	d["ops"] = int64_t(ops_at_start_);
	d["thread_ms"] = start_ms_;
	d["land_ms"] = start_land_ms_;
	return d;
}

void VoxelPlanetEdits::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_area", "dir", "chart"), &VoxelPlanetEdits::add_area);
	ClassDB::bind_method(D_METHOD("add_sphere", "centre", "radius", "mode", "value"), &VoxelPlanetEdits::add_sphere);
	ClassDB::bind_method(D_METHOD("add_masks", "edits"), &VoxelPlanetEdits::add_masks);
	ClassDB::bind_method(D_METHOD("get_count"), &VoxelPlanetEdits::get_count);
	ClassDB::bind_method(D_METHOD("get_mask_count"), &VoxelPlanetEdits::get_mask_count);
	ClassDB::bind_method(D_METHOD("get_count_within", "area"), &VoxelPlanetEdits::get_count_within);
	ClassDB::bind_method(D_METHOD("get_kept_count"), &VoxelPlanetEdits::get_kept_count);
	ClassDB::bind_method(D_METHOD("pack", "from", "most_bytes"), &VoxelPlanetEdits::pack);
	ClassDB::bind_static_method("VoxelPlanetEdits", D_METHOD("unpack", "bytes"), &VoxelPlanetEdits::unpack);
	ClassDB::bind_method(D_METHOD("fingerprint", "count"), &VoxelPlanetEdits::fingerprint);
	ClassDB::bind_method(D_METHOD("has_material", "material"), &VoxelPlanetEdits::has_material);
	ClassDB::bind_method(D_METHOD("start_rings", "area", "rings"), &VoxelPlanetEdits::start_rings);
	ClassDB::bind_method(D_METHOD("keep", "area", "rings"), &VoxelPlanetEdits::keep);
}

PackedByteArray VoxelPlanetEdits::pack(int from, int most_bytes) const {
	std::vector<uint8_t> b;
	for (size_t i = size_t(std::max(0, from)); i < edits.size() && (b.empty() || int64_t(b.size()) < int64_t(most_bytes)); ++i) {
		vox::planet_edit_bytes(edits[i], b);
	}
	PackedByteArray out;
	out.resize(int64_t(b.size()));
	if (!b.empty()) {
		std::memcpy(out.ptrw(), b.data(), b.size());
	}
	return out;
}

Array VoxelPlanetEdits::unpack(const PackedByteArray &bytes) {
	Array out;
	std::vector<vox::PlanetEdit> list;
	if (!vox::planet_edits_read(bytes.ptr(), size_t(bytes.size()), list)) {
		return out;
	}
	for (const vox::PlanetEdit &e : list) {
		if (e.op.is_piece()) {
			Ref<VoxelMaskEdits> m;
			m.instantiate();
			std::copy(e.chart, e.chart + 4, m->chart);
			m->ops.push_back(e.op);
			out.push_back(m);
		} else {
			Array a;
			a.push_back(Vector3(real_t(e.centre[0]), real_t(e.centre[1]), real_t(e.centre[2])));
			a.push_back(float(e.radius_m));
			a.push_back(int(e.op.mode));
			a.push_back(int64_t(e.op.value));
			out.push_back(a);
		}
	}
	return out;
}

int64_t VoxelPlanetEdits::fingerprint(int count) {
	const size_t n = std::min(size_t(std::max(0, count)), edits.size());
	std::vector<uint8_t> b;
	while (prints_.size() < n) {
		b.clear();
		vox::planet_edit_bytes(edits[prints_.size()], b);
		uint64_t h = prints_.empty() ? 1469598103934665603ull : prints_.back();
		for (uint8_t c : b) {
			h = (h ^ c) * 1099511628211ull;
		}
		prints_.push_back(h ^ (h >> 29));
	}
	return n == 0 ? 0 : int64_t(prints_[n - 1]);
}

// Does the op put voxels of `material` into the world?
static bool op_has_material(const vox::EditOp &op, int material) {
	if (op.mode == vox::EditMode::Carve) {
		return false;
	}
	if (!op.is_piece()) {
		return int(vox::value_material(op.value)) == material;
	}
	{
		for (uint32_t k = 0; op.delta && k < op.delta->bricks(); ++k) {
			int32_t at[3];
			op.delta->brick_at(k, at);
			const vox::EditDelta::Brick b = op.delta->brick(at[0], at[1], at[2]);
			for (uint32_t v = 0; v < vox::BRICK_VOXELS; ++v) {
				vox::Value value;
				if (b.get(v, value) && int(vox::value_material(value)) == material) {
					return true;
				}
			}
		}
	}
	return false;
}

bool VoxelPlanetEdits::has_material(int material) const {
	for (size_t i = 0; i < edits.size(); ++i) {
		if (op_has_material(edits[i].op, material)) {
			return true;
		}
	}
	return false;
}

bool VoxelRings::has_material(int material) const {
	const std::shared_ptr<const vox::EditList> ops = set_ ? set_->edits().snapshot() : nullptr;
	for (size_t i = 0; ops && i < ops->size(); ++i) {
		if (op_has_material((*ops)[i], material)) {
			return true;
		}
	}
	return false;
}

int VoxelPlanetEdits::add_area(Vector3 dir, const Quaternion &chart) {
	const Vector3 n = dir.normalized();
	const double d[3] = { double(n.x), double(n.y), double(n.z) };
	const float q[4] = { float(chart.x), float(chart.y), float(chart.z), float(chart.w) };
	edits.add_area(d, q);
	return int(edits.area_count()) - 1;
}

void VoxelPlanetEdits::add_sphere(Vector3 centre, float radius, int mode, int value) {
	if (mode < 0 || mode > 2) {
		return;
	}
	const double c[3] = { double(centre.x), double(centre.y), double(centre.z) };
	edits.add_sphere(c, double(radius), vox::EditMode(mode), vox::Value(value));
}

void VoxelPlanetEdits::add_masks(const Ref<VoxelMaskEdits> &e) {
	if (e.is_null()) {
		return;
	}
	for (const vox::EditOp &op : e->ops) {
		edits.add_mask(op, e->chart);
		masks_++;
	}
}

int VoxelPlanetEdits::get_count_within(int area) const {
	std::vector<const vox::PlanetEdit *> list;
	edits.within(size_t(std::max(0, area)), 0, list);
	return int(list.size());
}

void VoxelPlanetEdits::start_rings(int area, const Ref<VoxelRings> &rings) {
	if (rings.is_null() || area < 0 || size_t(area) >= edits.area_count()) {
		ERR_PRINT("VoxelPlanetEdits: no such area");
		return;
	}
	const auto it = kept_.find(area);
	if (it != kept_.end()) {
		it->second.used = ++clock_;
		rings->start_log(this, area, it->second.log, it->second.seen);
	} else {
		rings->start_log(this, area, vox::EditLog(), 0);
	}
}

void VoxelPlanetEdits::keep(int area, const Ref<VoxelRings> &rings) {
	if (rings.is_null() || rings->ring_set() == nullptr || !rings->has_all_edits() || area < 0 || size_t(area) >= edits.area_count() ||
			std::memcmp(rings->planet_chart_q(), edits.area_chart(size_t(area)), 4 * sizeof(float)) != 0) {
		return;
	}
	Kept &k = kept_[area];
	k.log = rings->ring_set()->edits();
	k.seen = edits.size();
	k.used = ++clock_;
	if (kept_.size() > KEPT_LOGS) {
		auto old = kept_.begin();
		for (auto it = kept_.begin(); it != kept_.end(); ++it) {
			if (it->second.used < old->second.used) {
				old = it;
			}
		}
		kept_.erase(old);
	}
}

// PROBES: a box given as cells of `chart`'s grid, as a cut or settled piece's op. `values` from `value` on, mixed:
// a whole brick of it takes 6 uints with one, 791 with up to 16, 4,358 with more.
Ref<VoxelMaskEdits> VoxelMaskEdits::debug_box(const Quaternion &q, Vector3i lo, Vector3i size, int mode, int value, int values) {
	Ref<VoxelMaskEdits> e;
	e.instantiate();
	e->chart[0] = float(q.x);
	e->chart[1] = float(q.y);
	e->chart[2] = float(q.z);
	e->chart[3] = float(q.w);
	int32_t a[3], b[3];
	for (int k = 0; k < 3; ++k) {
		a[k] = lo[k];
		b[k] = lo[k] + std::max(1, int(size[k]));
	}
	if (values <= 1) {
		const std::vector<uint64_t> all(size_t((b[0] - a[0] + 63) / 64) * size_t(b[1] - a[1]) * size_t(b[2] - a[2]), ~uint64_t(0));
		e->ops.push_back(vox::bits_op(a, b, all.data(), vox::EditMode(mode), vox::Value(value)));
		return e;
	}
	vox::DeltaWriter w;
	std::vector<vox::Value> dense(vox::BRICK_VOXELS);
	uint32_t words[vox::BRICK_VOXELS / 32];
	for (int32_t bx = a[0] >> 4; bx <= (b[0] - 1) >> 4; ++bx) {
		for (int32_t by = a[1] >> 4; by <= (b[1] - 1) >> 4; ++by) {
			for (int32_t bz = a[2] >> 4; bz <= (b[2] - 1) >> 4; ++bz) {
				std::fill(words, words + vox::BRICK_VOXELS / 32, 0u);
				for (int i = 0; i < vox::BRICK_VOXELS; ++i) {
					const int32_t p[3] = { bx * 16 + (i & 15), by * 16 + ((i >> 4) & 15), bz * 16 + (i >> 8) };
					if (p[0] >= a[0] && p[1] >= a[1] && p[2] >= a[2] && p[0] < b[0] && p[1] < b[1] && p[2] < b[2]) {
						words[i >> 5] |= 1u << (i & 31);
						dense[i] = vox::Value(value + ((p[0] + 3 * p[1] + 5 * p[2]) & 0x7FFFFFFF) % values);
					}
				}
				w.add(bx, by, bz, words, dense.data());
			}
		}
	}
	e->ops.push_back(w.finish(vox::EditMode(mode)));
	return e;
}

bool VoxelRings::are_islands_idle() const {
	return !set_ || (detach_waiting_.empty() && set_->far_islands_pending() == 0 && detached_.empty());
}

Dictionary VoxelRings::get_island_stats() const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const vox::IslandResult r = set_->last_island_result();
	d["components"] = int64_t(r.components);
	d["anchored"] = int64_t(r.anchored);
	d["visited"] = int64_t(r.voxels_visited);
	d["sectors_read"] = int64_t(r.sectors_read);
	d["fill_ms"] = r.ms;
	d["fetch_ms"] = r.fetch_ms;
	d["ms"] = island_ms_last_;  // main thread: taking the worker's pieces (their ops)
	d["sectors_from_region"] = int64_t(set_->detect_sectors_from_region());
	d["sectors_generated"] = int64_t(set_->detect_sectors_generated());
	d["piece_uints"] = int64_t(set_->edits().piece_uints());
	d["log_room"] = int64_t(set_->log_room());
	const vox::IslandLimits lim;
	d["max_voxels"] = int64_t(lim.max_voxels);
	d["max_extent"] = int64_t(lim.max_extent);
	d["max_islands"] = int64_t(lim.max_islands);
	// Pieces that could not leave the world (Docs/Handoff-BigPieces.md step 1), each counted once.
	const vox::RingSet::Refused f = set_->refused();
	d["refused_size"] = int64_t(f.size_total);
	d["refused_size_voxels_max"] = int64_t(f.size_voxels_max);
	d["refused_count"] = int64_t(f.count_total);
	d["refused_room"] = int64_t(f.room_total);
	d["refused_room_never"] = int64_t(f.room_never_total);
	d["refused_room_waiting"] = f.room_waiting;
	d["refused_pool"] = int64_t(f.pool_total);
	d["refused_pool_never"] = int64_t(f.pool_never_total);
	d["refused_pool_waiting"] = f.pool_waiting;
	d["looks"] = int64_t(f.looks);
	d["looks_pending"] = set_->looks_pending();
	d["look_ms_last"] = f.look_ms_last;
	d["look_fetch_ms_last"] = f.look_fetch_ms_last;
	d["look_sectors_last"] = int64_t(f.look_sectors_last);
	return d;
}

int VoxelRings::get_edit_count() const {
	return set_ ? int(set_->edits().size()) : 0;
}

int VoxelRings::make_value(Color color, int material) {
	return int(vox::make_value(vox::rgb565(uint32_t(color.get_r8()), uint32_t(color.get_g8()), uint32_t(color.get_b8())), uint32_t(material)));
}

Dictionary VoxelRings::raycast(Vector3 origin, Vector3 dir, float max_dist) const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const double vs = vox::VOXEL_SIZE_M;
	double o[3];
	double v[3] = { double(dir.x), double(dir.y), double(dir.z) };
	to_grid(origin, o);
	int32_t hit[3], before[3];
	bool far = false;
	const auto t0 = std::chrono::steady_clock::now();
	bool in_sim = false;
	double sim_left = 0.0;
	if (planet_) {
		// The planet: straight in the world, a curve in the grid (Docs/PlanetPlan.md section 14).
		const double len = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
		if (len <= 0.0) {
			return d;
		}
		const double w[3] = { double(origin.x), double(origin.y), double(origin.z) };
		const double u[3] = { v[0] / len, v[1] / len, v[2] / len };
		const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
		if (!vox::planet_raycast(*set_, ops.get(), chart_, w, u, double(max_dist), hit, before, far)) {
			return d;
		}
	} else if (!set_->raycast(o, v, double(max_dist) / vs, hit, before) &&
			!(sim_ && (in_sim = sim_->raycast(o, v, double(max_dist) / vs, hit, before, sim_left)))) {
		// Past ring 0 and the simulation region: the generator and the edit log (core/far_terrain).
		const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
		if (!vox::far_raycast(set_->generator(), ops.get(), o, v, double(max_dist) / vs, hit, before)) {
			return d;
		}
		far = true;
	}
	d["far"] = far;
	d["sim"] = in_sim;
	d["ms"] = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	d["hit"] = Vector3i(hit[0], hit[1], hit[2]);
	d["before"] = Vector3i(before[0], before[1], before[2]);
	d["position"] = grid_to_world(hit[0] + 0.5, hit[1] + 0.5, hit[2] + 0.5);
	return d;
}

int VoxelRings::debug_far_mismatch(Vector3i sector) const {
	if (!set_) {
		return -1;
	}
	const vox::IVec3s s = { sector.x, sector.y, sector.z };
	auto a = std::make_unique<vox::SectorOccupancy>();
	auto b = std::make_unique<vox::SectorOccupancy>();
	if (!set_->sector_occupancy(0, s, *a)) {
		return -1;
	}
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	vox::generate_sector_occupancy(set_->generator(), ops.get(), s, *b);
	int n = 0;
	for (int i = 0; i < vox::OCC_ROWS; ++i) {
		n += std::popcount(a->rows[i] ^ b->rows[i]);
	}
	return n;
}

int VoxelRings::expected_voxel(int ring, Vector3i p) const {
	if (!set_) {
		return 0;
	}
	vox::Value v = set_->generator().voxel(ring, p.x, p.y, p.z);
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	if (ops) {
		// Every op, no index: the probes' reference.
		for (size_t i = 0; i < ops->size(); ++i) {
			if ((*ops)[i].contains(ring, p.x, p.y, p.z)) {
				v = (*ops)[i].apply_at(ring, p.x, p.y, p.z, v);
			}
		}
	}
	return int(v);
}

PackedByteArray VoxelRings::save_edits() const {
	PackedByteArray out;
	if (!set_) {
		return out;
	}
	const std::vector<uint8_t> bytes = set_->edits().save();
	out.resize(int64_t(bytes.size()));
	std::memcpy(out.ptrw(), bytes.data(), bytes.size());
	return out;
}

bool VoxelRings::load_edits(const PackedByteArray &data) {
	return set_ && set_->load_edits(data.ptr(), size_t(data.size()));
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
	if (start_ || first_delta_ || ops_held_ || !incoming_.empty()) {
		return false;
	}
	const vox::RingSet::Stats s = set_->stats();
	uint64_t dirty = 0;
	for (int r = 0; r < s.rings; ++r) {
		dirty += set_->world(r).dirty_slot_count();
	}
	return s.jobs_pending == 0 && s.builds_waiting == 0 && dirty == 0 && s.rings_ready == s.rings && s.rings_centred == s.rings && set_->edits_queued() == 0 &&
			detach_waiting_.empty() && set_->far_islands_pending() == 0;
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

void VoxelRings::tell_changes() {
	const size_t n = set_->edits().size();
	const size_t from = edits_told_;
	edits_told_ = n;
	if (from >= n) {
		return;  // nothing new (or the log they started with)
	}
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	std::lock_guard<std::mutex> lock(mutex_);
	for (size_t i = from; ops && i < n; ++i) {
		const vox::EditOp &op = (*ops)[i];
		if (op.is_head()) {
			continue;
		}
		int32_t lo[3], hi[3];
		op.bounds(lo, hi);
		for (int a = 0; a < 3; ++a) {
			changed_lo_[a] = changed_ ? std::min(changed_lo_[a], lo[a]) : lo[a];
			changed_hi_[a] = changed_ ? std::max(changed_hi_[a], hi[a]) : hi[a];
		}
		changed_ = true;
	}
}

bool VoxelRings::take_changed(int32_t lo[3], int32_t hi[3]) {
	std::lock_guard<std::mutex> lock(mutex_);
	const bool any = changed_;
	changed_ = false;
	std::copy(changed_lo_, changed_lo_ + 3, lo);
	std::copy(changed_hi_, changed_hi_ + 3, hi);
	return any;
}

Dictionary VoxelRings::get_compaction_stats() const {
	Dictionary d;
	if (!set_) {
		return d;
	}
	const vox::RingSet::CompactionStats st = set_->compaction_stats();
	d["done"] = int64_t(st.done);
	d["failed"] = int64_t(st.failed);
	d["ms_last"] = st.ms_last;
	d["bricks_last"] = int64_t(st.bricks_last);
	d["base"] = int64_t(st.base);
	d["running"] = set_->compacting();
	d["ops"] = int64_t(set_->edits().size());
	d["live_ops"] = int64_t(set_->edits().size() - st.base);
	d["gpu_base"] = int64_t(gpu_base_);
	d["delta_uints"] = int64_t(delta_on_gpu_ ? delta_on_gpu_->gpu.size() : 0);
	d["piece_uints"] = int64_t(set_->edits().piece_uints());
	return d;
}

Dictionary VoxelRings::get_sim_stats() const {
	Dictionary d;
	if (!sim_) {
		return d;
	}
	const vox::SimRegion::Stats st = sim_->stats();
	d["sectors"] = Vector3i(st.sectors[0], st.sectors[1], st.sectors[2]);
	d["metres"] = double(st.sectors[0]) * vox::SECTOR_VOX * vox::VOXEL_SIZE_M;
	d["held"] = int64_t(st.held);
	d["building"] = int64_t(st.building);
	d["ready"] = st.ready;
	d["heap_bytes"] = int64_t(st.heap_bytes);
	d["built_total"] = int64_t(st.built_total);
	d["build_ms_last"] = st.build_ms_last;
	return d;
}

int VoxelRings::debug_sim_mismatch(Vector3i sector) const {
	if (!sim_ || !set_) {
		return -1;
	}
	const vox::IVec3s s = { sector.x, sector.y, sector.z };
	auto a = std::make_unique<vox::SectorOccupancy>();
	auto b = std::make_unique<vox::SectorOccupancy>();
	if (!sim_->get(s, *a)) {
		return -1;
	}
	const std::shared_ptr<const vox::EditList> ops = set_->edits().snapshot();
	vox::generate_sector_occupancy(set_->generator(), ops.get(), s, *b);
	int n = 0;
	for (int i = 0; i < vox::OCC_ROWS; ++i) {
		n += std::popcount(a->rows[i] ^ b->rows[i]);
	}
	return n;
}

VoxelRings::~VoxelRings() {
	stop_start();
	set_.reset();  // its workers may read the region
	sim_.reset();
}

} // namespace godot
