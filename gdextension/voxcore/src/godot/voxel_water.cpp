#include "godot/voxel_water.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>

using namespace godot;

void VoxelWater::_bind_methods() {
	ClassDB::bind_method(D_METHOD("create", "column_vox", "budget_columns"), &VoxelWater::create);
	ClassDB::bind_method(D_METHOD("get_column_voxels"), &VoxelWater::get_column_voxels);
	ClassDB::bind_method(D_METHOD("get_unit_m3"), &VoxelWater::get_unit_m3);
	ClassDB::bind_method(D_METHOD("ground_reset", "floor_y"), &VoxelWater::ground_reset);
	ClassDB::bind_method(D_METHOD("ground_box", "lo", "hi", "solid"), &VoxelWater::ground_box);
	ClassDB::bind_method(D_METHOD("add_finite", "lo", "size"), &VoxelWater::add_finite);
	ClassDB::bind_method(D_METHOD("add_source", "x", "z", "top"), &VoxelWater::add_source);
	ClassDB::bind_method(D_METHOD("remove_source", "x", "z"), &VoxelWater::remove_source);
	ClassDB::bind_method(D_METHOD("set_focus", "x", "z"), &VoxelWater::set_focus);
	ClassDB::bind_method(D_METHOD("tick"), &VoxelWater::tick);
	ClassDB::bind_method(D_METHOD("start_tick"), &VoxelWater::start_tick);
	ClassDB::bind_method(D_METHOD("poll"), &VoxelWater::poll);
	ClassDB::bind_method(D_METHOD("is_busy"), &VoxelWater::is_busy);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelWater::get_stats);
	ClassDB::bind_method(D_METHOD("count_finite"), &VoxelWater::count_finite);
	ClassDB::bind_method(D_METHOD("state_hash"), &VoxelWater::state_hash);
	ClassDB::bind_method(D_METHOD("spans_in", "x0", "z0", "x1", "z1"), &VoxelWater::spans_in);
}

VoxelWater::VoxelWater() {
	ground_ = std::make_shared<vox::WaterBoxGround>();
	pool_ = std::make_unique<vox::JobPool>(1);
	create(4, 20000);
}

VoxelWater::~VoxelWater() {
	pool_.reset();  // a running tick finishes first (teardown only)
}

void VoxelWater::create(int column_vox, int budget_columns) {
	if (busy_.load()) {
		return;
	}
	vox::WaterConfig cfg;
	cfg.column_vox = column_vox;
	cfg.budget_columns = budget_columns;
	std::shared_ptr<vox::WaterBoxGround> g = ground_;
	sim_ = std::make_unique<vox::WaterSim>(cfg, [g](const vox::IVec3s &s, vox::SectorOccupancy &out) { return g->sector(s, out); });
	queued_.clear();
}

int VoxelWater::get_column_voxels() const {
	return sim_->column_vox();
}

double VoxelWater::get_unit_m3() const {
	const double c = sim_->column_vox() * 0.05;
	return c * c * 0.05;
}

void VoxelWater::run(std::function<void()> f) {
	if (busy_.load()) {
		queued_.push_back(std::move(f));
	} else {
		f();
	}
}

void VoxelWater::ground_reset(int floor_y) {
	run([this, floor_y]() {
		ground_->floor_y = floor_y;
		ground_->boxes.clear();
		create(sim_->column_vox(), sim_->config().budget_columns);  // every cached mask is stale
	});
}

void VoxelWater::ground_box(Vector3i lo, Vector3i hi, bool solid) {
	run([this, lo, hi, solid]() {
		vox::WaterBoxGround::Box b;
		b.lo[0] = lo.x;
		b.lo[1] = lo.y;
		b.lo[2] = lo.z;
		b.hi[0] = hi.x;
		b.hi[1] = hi.y;
		b.hi[2] = hi.z;
		b.solid = solid;
		ground_->boxes.push_back(b);
		sim_->ground_changed(b.lo, b.hi);
	});
}

int64_t VoxelWater::add_finite(Vector3i lo, Vector3i size) {
	if (busy_.load()) {
		run([this, lo, size]() { sim_->add_finite(lo.x, lo.z, lo.x + size.x, lo.z + size.z, lo.y, size.y); });
		return -1;
	}
	return sim_->add_finite(lo.x, lo.z, lo.x + size.x, lo.z + size.z, lo.y, size.y);
}

bool VoxelWater::add_source(int x, int z, int top) {
	if (busy_.load()) {
		run([this, x, z, top]() { sim_->add_source(x, z, top); });
		return true;
	}
	return sim_->add_source(x, z, top);
}

int VoxelWater::remove_source(int x, int z) {
	if (busy_.load()) {
		run([this, x, z]() { sim_->remove_source(x, z); });
		return -1;
	}
	return sim_->remove_source(x, z);
}

void VoxelWater::set_focus(int x, int z) {
	run([this, x, z]() { sim_->set_focus(x, z); });
}

double VoxelWater::tick() {
	if (busy_.load()) {
		return -1.0;
	}
	sim_->tick();
	return sim_->stats().tick_ms_last;
}

bool VoxelWater::start_tick() {
	if (busy_.load()) {
		return false;
	}
	busy_.store(true);
	vox::WaterSim *sim = sim_.get();
	pool_->push(0, [this, sim]() {
		sim->tick();
		busy_.store(false);
	});
	return true;
}

bool VoxelWater::poll() {
	if (busy_.load()) {
		return false;
	}
	std::vector<std::function<void()>> q;
	q.swap(queued_);
	for (auto &f : q) {
		f();
	}
	return true;
}

Dictionary VoxelWater::get_stats() const {
	Dictionary d;
	if (busy_.load()) {
		d["busy"] = true;
		return d;
	}
	const vox::WaterStats s = sim_->stats();
	uint64_t wet = 0, fed = 0;
	sim_->count_columns(wet, fed);
	d["busy"] = false;
	d["column_vox"] = sim_->column_vox();
	d["units_added"] = s.units_added;
	d["units_finite"] = s.units_finite;
	d["units_dried"] = s.units_dried;
	d["units_displaced"] = s.units_displaced;
	d["units_absorbed"] = s.units_absorbed;
	d["overflow_refused"] = s.overflow_refused;
	d["ticks"] = int64_t(s.ticks);
	d["active"] = int64_t(s.active);
	d["processed_last"] = int64_t(s.processed_last);
	d["carried_last"] = int64_t(s.carried_last);
	d["changed_last"] = int64_t(s.changed_last);
	d["moves_last"] = int64_t(s.moves_last);
	d["processed_total"] = int64_t(s.processed_total);
	d["tick_ms_last"] = s.tick_ms_last;
	d["tick_ms_total"] = s.tick_ms_total;
	d["decide_ms_total"] = s.decide_ms_total;
	d["apply_ms_total"] = s.apply_ms_total;
	d["dry_ms_total"] = s.dry_ms_total;
	d["level_ms_total"] = s.level_ms_total;
	d["levelled_bodies"] = int64_t(s.levelled_bodies);
	d["levelled_columns"] = int64_t(s.levelled_columns);
	d["tiles"] = int64_t(s.tiles);
	d["ground_sectors"] = int64_t(s.ground_sectors);
	d["ground_built"] = int64_t(s.ground_built);
	d["ground_ms_total"] = s.ground_ms_total;
	d["wet_columns"] = int64_t(wet);
	d["fed_columns"] = int64_t(fed);
	return d;
}

int64_t VoxelWater::count_finite() const {
	return busy_.load() ? -1 : sim_->count_finite();
}

int64_t VoxelWater::state_hash() const {
	return busy_.load() ? 0 : int64_t(sim_->state_hash());
}

PackedInt32Array VoxelWater::spans_in(int x0, int z0, int x1, int z1) const {
	PackedInt32Array out;
	if (busy_.load() || x1 <= x0 || z1 <= z0) {
		return out;
	}
	const int C = sim_->column_vox();
	auto fdiv = [](int a, int b) { return a >= 0 ? a / b : -((-a + b - 1) / b); };
	const int cx0 = fdiv(x0, C), cx1 = fdiv(x1 - 1, C), cz0 = fdiv(z0, C), cz1 = fdiv(z1 - 1, C);
	vox::WaterSpan s[vox::WATER_SPANS];
	for (int cz = cz0; cz <= cz1; ++cz) {
		for (int cx = cx0; cx <= cx1; ++cx) {
			const int n = sim_->column_spans_c(cx, cz, s);
			for (int k = 0; k < n; ++k) {
				out.push_back(cx);
				out.push_back(cz);
				out.push_back(s[k].bottom);
				out.push_back(s[k].depth);
				out.push_back(s[k].kind);
				out.push_back(s[k].aux);
			}
		}
	}
	return out;
}
