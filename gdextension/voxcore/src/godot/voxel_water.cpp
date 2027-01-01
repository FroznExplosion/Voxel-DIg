#include "godot/voxel_water.h"

#include "core/terrain_gen.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <thread>
#include <cstring>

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
	ClassDB::bind_method(D_METHOD("attach_rings", "rings"), &VoxelWater::attach_rings);
	ClassDB::bind_method(D_METHOD("pour_box", "lo", "hi"), &VoxelWater::pour_box);
	ClassDB::bind_method(D_METHOD("frame", "camera", "upload_cap"), &VoxelWater::frame);
	ClassDB::bind_method(D_METHOD("set_tick_interval_ms", "ms"), &VoxelWater::set_tick_interval_ms);
	ClassDB::bind_method(D_METHOD("get_tick_interval_ms"), &VoxelWater::get_tick_interval_ms);
	ClassDB::bind_method(D_METHOD("debug_take_uploads"), &VoxelWater::debug_take_uploads);
	ClassDB::bind_method(D_METHOD("raycast", "origin", "dir", "max_dist"), &VoxelWater::raycast);
	ClassDB::bind_method(D_METHOD("scoop", "column", "bottom", "units"), &VoxelWater::scoop);
	ClassDB::bind_method(D_METHOD("pour_units", "at", "units"), &VoxelWater::pour_units);
	ClassDB::bind_method(D_METHOD("pour_ball", "at", "radius"), &VoxelWater::pour_ball);
	ClassDB::bind_method(D_METHOD("get_bucket_units"), &VoxelWater::get_bucket_units);
	ClassDB::bind_method(D_METHOD("surface_at", "feet", "height"), &VoxelWater::surface_at);
	ClassDB::bind_method(D_METHOD("splash", "at", "radius", "speed", "volume"), &VoxelWater::splash);
	ClassDB::bind_method(D_METHOD("set_sea_waves", "metres"), &VoxelWater::set_sea_waves);
	ClassDB::bind_method(D_METHOD("get_sea_waves"), &VoxelWater::get_sea_waves);
	ClassDB::bind_method(D_METHOD("get_sea_surface", "x", "z"), &VoxelWater::get_sea_surface);
	ClassDB::bind_method(D_METHOD("water_over", "feet", "height"), &VoxelWater::water_over);
	ClassDB::bind_method(D_METHOD("current_at", "feet", "height"), &VoxelWater::current_at);
	ClassDB::bind_method(D_METHOD("begin_import", "old"), &VoxelWater::begin_import);
	ClassDB::bind_method(D_METHOD("begin_save"), &VoxelWater::begin_save);
	ClassDB::bind_method(D_METHOD("is_save_ready"), &VoxelWater::is_save_ready);
	ClassDB::bind_method(D_METHOD("finish_save"), &VoxelWater::finish_save);
	ClassDB::bind_method(D_METHOD("set_paused", "on"), &VoxelWater::set_paused);
	ClassDB::bind_method(D_METHOD("get_paused"), &VoxelWater::get_paused);
	ClassDB::bind_method(D_METHOD("is_packed"), &VoxelWater::is_packed);
	ClassDB::bind_method(D_METHOD("camera_in_sea"), &VoxelWater::camera_in_sea);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sea_waves"), "set_sea_waves", "get_sea_waves");
	ClassDB::bind_method(D_METHOD("ground_sea", "level", "bed", "lo", "hi"), &VoxelWater::ground_sea);
	ClassDB::bind_method(D_METHOD("get_sea_level"), &VoxelWater::get_sea_level);
	ClassDB::bind_method(D_METHOD("set_flow_substeps", "n"), &VoxelWater::set_flow_substeps);
	ClassDB::bind_method(D_METHOD("get_flow_substeps"), &VoxelWater::get_flow_substeps);
	ClassDB::bind_method(D_METHOD("set_flow_threads", "n"), &VoxelWater::set_flow_threads);
	ClassDB::bind_method(D_METHOD("get_flow_threads"), &VoxelWater::get_flow_threads);
	ClassDB::bind_method(D_METHOD("set_flow_keep_graph", "on"), &VoxelWater::set_flow_keep_graph);
	ClassDB::bind_method(D_METHOD("get_flow_keep_graph"), &VoxelWater::get_flow_keep_graph);
	ClassDB::bind_method(D_METHOD("set_banks", "on"), &VoxelWater::set_banks);
	ClassDB::bind_method(D_METHOD("get_banks"), &VoxelWater::get_banks);
	ClassDB::bind_method(D_METHOD("debug_flow", "column", "slot"), &VoxelWater::debug_flow);
	ClassDB::bind_method(D_METHOD("debug_motion", "column"), &VoxelWater::debug_motion);
	ClassDB::bind_method(D_METHOD("debug_drawn", "voxel"), &VoxelWater::debug_drawn);
	ClassDB::bind_method(D_METHOD("debug_solid", "voxel"), &VoxelWater::debug_solid);
	ClassDB::bind_method(D_METHOD("debug_drawn_top", "column"), &VoxelWater::debug_drawn_top);
	ClassDB::bind_method(D_METHOD("debug_shown", "x0", "z0", "x1", "z1"), &VoxelWater::debug_shown);
	ClassDB::bind_method(D_METHOD("debug_perched", "min_depth"), &VoxelWater::debug_perched);
	ClassDB::bind_static_method("VoxelWater", D_METHOD("hold_clock", "seconds"), &VoxelWater::hold_clock);
}

VoxelWater::VoxelWater() {
	set_sea_waves(sea_waves_.load());  // the waves' slot of the renderer's list
	ground_ = std::make_shared<vox::WaterBoxGround>();
	pool_ = std::make_unique<vox::JobPool>(1);
	reset(4, 100000);
}

VoxelWater::~VoxelWater() {
	pool_.reset();  // a running tick finishes first (teardown only)
}

void VoxelWater::create(int column_vox, int budget_columns) {
	run([this, column_vox, budget_columns]() { reset(column_vox, budget_columns); });
}

void VoxelWater::reset(int column_vox, int budget_columns) {
	vox::WaterConfig cfg;
	cfg.column_vox = column_vox;
	cfg.budget_columns = budget_columns;
	cfg.flow_substeps = flow_substeps_;
	cfg.flow_threads = flow_threads_;
	cfg.flow_keep_graph = flow_keep_graph_;
	cfg.banks = banks_;
	if (rings_.is_valid()) {
		const vox::SimRegion *reg = rings_->sim_region();
		std::shared_ptr<std::atomic<size_t>> need = ops_needed_;
		sim_ = std::make_unique<vox::WaterSim>(cfg, [reg, need](const vox::IVec3s &s, vox::SectorOccupancy &out) {
			return reg != nullptr && reg->get_current(s, need->load(), out);
		});
		// On the planet: the rings' own generator (their chart).
		const vox::TerrainGen gen = planet_ && rings_->ring_set() ? rings_->ring_set()->generator() : vox::TerrainGen(uint32_t(rings_->get_seed()));
		sim_->set_sea(vox::SEA_LEVEL, [gen](int32_t x, int32_t z) { return gen.height(x, z, 0); });
	} else {
		std::shared_ptr<vox::WaterBoxGround> g = ground_;
		sim_ = std::make_unique<vox::WaterSim>(cfg, [g](const vox::IVec3s &s, vox::SectorOccupancy &out) { return g->sector(s, out); });
		const BoxSea b = box_sea_;
		if (b.hi[0] > b.lo[0] && b.hi[1] > b.lo[1]) {
			sim_->set_sea(b.level, [b](int32_t x, int32_t z) {
				return x >= b.lo[0] && x < b.hi[0] && z >= b.lo[1] && z < b.hi[1] ? b.bed : INT32_MAX;
			});
		}
	}
	sea_vox_.store(sim_->sea_level());
	// Every entry is written again (a new column size, new water).
	for (Entry &e : table_) {
		e = Entry();
	}
	pool_free_.clear();
	for (uint32_t i = vox::water_pool_slots(column_vox); i-- > 0;) {
		pool_free_.push_back(i);
	}
	wet_entries_.clear();
	clear_all_ = true;
	surf_cache_.clear();
	far_reset(far_[0], vox::WATER_FAR_EDGE, vox::WATER_FAR_SLOTS, vox::WATER_FAR_SLOT_UINTS, 0u, vox::WATER_FAR_BOX, vox::WATER_FAR_POOL, int32_t(vox::WATER_TILE_VOX));
	far_reset(far_[1], vox::WATER_DIST_EDGE, vox::WATER_DIST_SLOTS, vox::WATER_DIST_SLOT_UINTS, vox::WATER_DIST_BASE, vox::WATER_DIST_BOX,
			vox::WATER_DIST_POOL, int32_t(vox::WATER_TILE_VOX * vox::WATER_DIST_TILES));
}

void VoxelWater::far_reset(FarLevel &L, uint32_t edge, uint32_t slots, uint32_t slot_uints, uint32_t table, uint32_t box, uint32_t pool, int32_t entry_vox) {
	L.edge = edge;
	L.slots = slots;
	L.slot_uints = slot_uints;
	L.table = table;
	L.box = box;
	L.pool = pool;
	L.entry_vox = entry_vox;
	L.e.assign(size_t(edge) * edge, FarEntry());
	L.stamp.assign(size_t(edge) * edge, 0u);
	L.wtx.assign(size_t(edge) * edge, 0);
	L.wtz.assign(size_t(edge) * edge, 0);
	L.free.clear();
	for (uint32_t i = slots; i-- > 0;) {
		L.free.push_back(i);
	}
	L.used.clear();
	L.want.clear();
	L.clear = true;
	L.drawn = 0;
}

void VoxelWater::attach_rings(const Ref<VoxelRings> &rings) {
	run([this, rings]() {
		rings_ = rings;
		planet_ = rings_.is_valid() && rings_->is_planet();
		if (planet_) {
			std::memcpy(chart_q_, rings_->planet_chart_q(), sizeof(chart_q_));
			chart_ = vox::planet_chart(chart_q_);
		}
		stash_.clear();
		ops_seen_ = 0;
		if (rings_.is_valid() && rings_->ring_set()) {
			// The water starts with the world as it is: ops before now need no wake.
			ops_seen_ = rings_->ring_set()->edits().size();
		}
		ops_needed_->store(ops_seen_);
		reset(sim_->column_vox(), sim_->config().budget_columns);
	});
}

void VoxelWater::set_flow_threads(int n) {
	run([this, n]() {
		flow_threads_ = n;
		sim_->set_flow_threads(n);
	});
}

int VoxelWater::get_flow_threads() const {
	return flow_threads_;
}

void VoxelWater::set_flow_keep_graph(bool on) {
	run([this, on]() {
		flow_keep_graph_ = on;
		sim_->set_flow_keep_graph(on);
	});
}

void VoxelWater::set_banks(bool on) {
	run([this, on]() {
		banks_ = on;
		sim_->set_banks(on);
	});
}

bool VoxelWater::get_banks() const {
	return banks_;
}

bool VoxelWater::get_flow_keep_graph() const {
	return flow_keep_graph_;
}

void VoxelWater::set_flow_substeps(int n) {
	run([this, n]() {
		flow_substeps_ = n;
		sim_->set_flow_substeps(n);
	});
}

PackedFloat32Array VoxelWater::debug_flow(Vector2i column, int slot) const {
	PackedFloat32Array out;
	float q[4];
	uint8_t frac = 0;
	if (!busy_.load() && sim_->flow_state(column.x, column.y, slot, q, frac)) {
		for (int d = 0; d < 4; ++d) {
			out.push_back(q[d]);
		}
		out.push_back(frac);
	}
	return out;
}

int64_t VoxelWater::debug_motion(Vector2i column) const {
	return busy_.load() ? -1 : int64_t(sim_->motion_word(column.x, column.y));
}

bool VoxelWater::debug_drawn(Vector3i voxel) const {
	return !busy_.load() && sim_->drawn_at(voxel.x, voxel.y, voxel.z);
}

Vector3 VoxelWater::debug_drawn_top(Vector2i c) const {
	float v[2] = { 0.f, 0.f };
	const float y = busy_.load() ? -1e6f : sim_->drawn_top(c.x, c.y, v);
	return Vector3(y, v[0], v[1]);
}

PackedFloat32Array VoxelWater::debug_shown(int x0, int z0, int x1, int z1) const {
	PackedFloat32Array out;
	const PackedInt32Array a = spans_in(x0, z0, x1, z1);
	for (int64_t k = 0; k + 5 < a.size(); k += 6) {
		vox::WaterSpan s;
		s.bottom = a[k + 2];
		s.depth = uint16_t(a[k + 3]);
		out.push_back(sim_->shown_top(a[k], a[k + 1], s));
	}
	return out;
}

bool VoxelWater::debug_solid(Vector3i v) {
	return busy_.load() || sim_->solid_at(v.x, v.y, v.z);
}

PackedInt32Array VoxelWater::debug_perched(int min_depth) {
	PackedInt32Array out;
	if (!busy_.load()) {
		for (const vox::WaterSim::Perch &p : sim_->perched(min_depth)) {
			for (const int v : { int(p.cx), int(p.cz), int(p.top), p.depth, p.why, p.calm ? 1 : 0 }) {
				out.push_back(v);
			}
		}
	}
	return out;
}

int VoxelWater::get_flow_substeps() const {
	return flow_substeps_;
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
		reset(sim_->column_vox(), sim_->config().budget_columns);  // every cached mask is stale
	});
}

void VoxelWater::ground_sea(int level, int bed, Vector2i lo, Vector2i hi) {
	run([this, level, bed, lo, hi]() {
		box_sea_.level = level;
		box_sea_.bed = bed;
		box_sea_.lo[0] = lo.x;
		box_sea_.lo[1] = lo.y;
		box_sea_.hi[0] = hi.x;
		box_sea_.hi[1] = hi.y;
		if (!rings_.is_valid()) {
			reset(sim_->column_vox(), sim_->config().budget_columns);
		}
	});
}

float VoxelWater::get_sea_level() const {
	const int32_t l = sim_->sea_level();
	return l == INT32_MIN ? NAN : float(l * vox::VOXEL_SIZE_M);
}

bool VoxelWater::sea_at(int32_t x, int32_t z, int32_t &surface) const {
	const int C = sim_->column_vox();
	const int32_t cx = x >= 0 ? x / C : -((-x + C - 1) / C), cz = z >= 0 ? z / C : -((-z + C - 1) / C);
	return sim_->sea_column(cx, cz, &surface);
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

int64_t VoxelWater::pour_box(Vector3 lo, Vector3 hi) {
	const double vs = vox::VOXEL_SIZE_M;
	const Vector3i a(int(std::floor(lo.x / vs)), int(std::floor(lo.y / vs)), int(std::floor(lo.z / vs)));
	const Vector3i b(int(std::floor(hi.x / vs)), int(std::floor(hi.y / vs)), int(std::floor(hi.z / vs)));
	return add_finite(a, b - a);
}

void VoxelWater::to_metres(const Vector3 &p, double out[3]) const {
	const double w[3] = { double(p.x), double(p.y), double(p.z) };
	if (!planet_) {
		std::copy(w, w + 3, out);
		return;
	}
	if (!vox::planet_to_grid(chart_, w, out)) {
		out[0] = out[2] = 4.0 * vox::PLANET_FACE_HALF;  // behind the grid
		out[1] = 1.0e6;
	}
	for (int k = 0; k < 3; ++k) {
		out[k] *= double(vox::VOXEL_SIZE_M);
	}
}

float VoxelWater::wave_at(double x, double z, float *vel) const {
	const float amp = sea_waves_.load();
	if (!planet_) {
		return vox::sea_wave(x, z, pass_time(), amp, vel);
	}
	const double vs = vox::VOXEL_SIZE_M;
	const double g[3] = { x / vs, double(vox::PLANET_SEA_Y), z / vs };
	double p[3];
	vox::planet_to_world(chart_, g, p);
	float v[3];
	const float h = vox::planet_sea_wave(p, pass_time(), amp, vel ? v : nullptr);
	if (vel) {
		const double ga[3] = { g[0] + 1.0, g[1], g[2] }, gb[3] = { g[0], g[1], g[2] + 1.0 };
		double a[3], b[3];
		vox::planet_to_world(chart_, ga, a);
		vox::planet_to_world(chart_, gb, b);
		vel[0] = vel[1] = 0.f;
		for (int k = 0; k < 3; ++k) {
			vel[0] += v[k] * float((a[k] - p[k]) / vs);
			vel[1] += v[k] * float((b[k] - p[k]) / vs);
		}
	}
	return h;
}

float VoxelWater::water_over(Vector3 feet, float height) {
	double p[3];
	to_metres(feet, p);
	return float(double(surface_between(p[0], p[2], p[1] - 0.5 * double(vox::VOXEL_SIZE_M), p[1] + double(height))) - p[1]);
}

Vector3 VoxelWater::current_at(Vector3 feet, float height) {
	double p[3];
	to_metres(feet, p);
	float vel[2] = { 0.f, 0.f };
	if (std::isnan(surface_between(p[0], p[2], p[1] - 0.5 * double(vox::VOXEL_SIZE_M), p[1] + double(height), vel))) {
		return Vector3();
	}
	if (!planet_) {
		return Vector3(vel[0], 0.0f, vel[1]);
	}
	const double vs = vox::VOXEL_SIZE_M;
	const double g[3] = { p[0] / vs, p[1] / vs, p[2] / vs }, ga[3] = { g[0] + 1.0, g[1], g[2] }, gb[3] = { g[0], g[1], g[2] + 1.0 };
	double w[3], a[3], b[3];
	vox::planet_to_world(chart_, g, w);
	vox::planet_to_world(chart_, ga, a);
	vox::planet_to_world(chart_, gb, b);
	const Vector3 ea(real_t(a[0] - w[0]), real_t(a[1] - w[1]), real_t(a[2] - w[2])), eb(real_t(b[0] - w[0]), real_t(b[1] - w[1]), real_t(b[2] - w[2]));
	return ea.normalized() * vel[0] + eb.normalized() * vel[1];
}

bool VoxelWater::begin_import(const Ref<VoxelWater> &old) {
	if (!planet_ || busy_.load() || old.is_null() || old->busy_.load() || !poll() || !old->poll()) {
		return false;
	}
	auto carries = std::make_shared<std::vector<vox::WaterCarry>>(old->stash_);
	carries->push_back(vox::water_lift(*old->sim_, old->chart_q_));
	lay(std::move(carries));
	return true;
}

bool VoxelWater::begin_load(const std::vector<vox::WaterCarry> &saved) {
	if (!planet_ || busy_.load() || !poll()) {
		return false;
	}
	lay(std::make_shared<std::vector<vox::WaterCarry>>(saved));
	return true;
}

void VoxelWater::copy_for_save() {
	saved_ = stash_;
	saved_.push_back(vox::water_lift(*sim_, chart_q_));
}

void VoxelWater::finish_save() {
	while (!poll()) {
		std::this_thread::sleep_for(std::chrono::milliseconds(1));
	}
	if (save_ != SAVE_COPYING) {
		copy_for_save();
		save_ = SAVE_COPYING;
	}
}

bool VoxelWater::take_saved(std::vector<vox::WaterCarry> &out) {
	if (!is_save_ready()) {
		return false;
	}
	out = std::move(saved_);
	saved_.clear();
	save_ = SAVE_NONE;
	return true;
}

void VoxelWater::lay(std::shared_ptr<std::vector<vox::WaterCarry>> carries) {
	busy_.store(true);
	vox::WaterSim *sim = sim_.get();
	pool_->push(0, [this, sim, carries]() {
		constexpr double REACH_VOX = 1000.0 / 0.055;  // cells are ~5.5 cm wide at the sea
		for (vox::WaterCarry &c : *carries) {
			vox::water_lay(c, chart_q_, REACH_VOX, *sim);
		}
		std::erase_if(*carries, [](const vox::WaterCarry &c) { return c.cols.empty(); });
		stash_ = std::move(*carries);
		busy_.store(false);
	});
}

double VoxelWater::frame(Vector3 camera, int upload_cap) {
	const auto t0 = std::chrono::steady_clock::now();
	const double vs = vox::VOXEL_SIZE_M;
	double cam_m[3];
	to_metres(camera, cam_m);
	const int32_t cx = int32_t(std::floor(cam_m[0] / vs)), cz = int32_t(std::floor(cam_m[2] / vs));
	if (planet_) {
		bool is_sea = false;
		const float s = surface_between(cam_m[0], cam_m[2], cam_m[1], cam_m[1] + 0.01, nullptr, &is_sea);
		camera_in_sea_.store(is_sea && double(s) > cam_m[1]);
	}
	// New edit ops wake the water they touch. The region serves a sector again only once it shows them
	// (ops_needed_), so the water reads the new ground or waits for it, never the old one.
	if (rings_.is_valid() && rings_->ring_set() && !rings_->is_waiting_for_edits()) {
		// Edits its rings started with, gathered after the water was attached: no wake either.
		if (ops_seen_ < rings_->ops_at_start()) {
			ops_seen_ = rings_->ops_at_start();
			ops_needed_->store(ops_seen_);
		}
		const vox::EditLog &elog = rings_->ring_set()->edits();
		const size_t n = elog.size();
		if (n > ops_seen_) {
			const std::shared_ptr<const vox::EditList> snap = elog.snapshot();
			const size_t m = snap ? std::min(n, snap->size()) : 0;
			for (size_t i = ops_seen_; i < m; ++i) {
				std::array<int32_t, 6> b;
				(*snap)[i].bounds(b.data(), b.data() + 3);
				run([this, b]() { sim_->ground_changed(b.data(), b.data() + 3); });
			}
			ops_woken_ += m - ops_seen_;
			ops_seen_ = m;
			ops_needed_->store(m);
		}
	}
	run([this, cx, cz]() { sim_->set_focus(cx, cz); });
	surf_frame_++;
	if (poll()) {
		pack(cx >> 6, cz >> 6, upload_cap);
		// The columns surface_between was asked about lately are read again before the next tick, so
		// while it runs they answer with this tick's water (bodies, swimming).
		for (auto it = surf_cache_.begin(); it != surf_cache_.end();) {
			if (surf_frame_ - it->second.used > 120) {
				it = surf_cache_.erase(it);
				continue;
			}
			const int32_t ccx = int32_t(uint32_t(it->first >> 32)), ccz = int32_t(uint32_t(it->first));
			it->second.n = sim_->column_spans_c(ccx, ccz, it->second.sp);
			for (int k = 0; k < it->second.n; ++k) {
				it->second.top[k] = sim_->shown_top(ccx, ccz, it->second.sp[k]);
			}
			it->second.motion = it->second.n > 0 ? sim_->motion_word(ccx, ccz) : 0u;
			++it;
		}
		const uint64_t now = uint64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count());
		if (save_ == SAVE_ASKED) {
			save_ = SAVE_COPYING;
			busy_.store(true);
			pool_->push(0, [this]() {
				copy_for_save();
				busy_.store(false);
			});
		} else if (!paused_ && now - last_tick_usec_ >= uint64_t(tick_interval_ms_ * 1000.0)) {
			last_tick_usec_ = now;
			start_tick();
		}
	}
	frame_ms_last_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return frame_ms_last_;
}

void VoxelWater::pack(int32_t cam_tx, int32_t cam_tz, int upload_cap) {
	const int n = sim_->columns_per_tile();
	const size_t spans = size_t(n) * size_t(n) * vox::WATER_SPANS;
	const size_t uints = spans + size_t(n) * size_t(n) * 6;  // the spans, the motion, bank, ease and film words
	const uint32_t C = uint32_t(sim_->column_vox());
	const uint32_t stamp = uint32_t(pass_time() * 64.0f) % 3840u;  // gpu_layout.h: a tile's time
	constexpr int32_t E = int32_t(vox::WATER_TABLE_EDGE), HALF = E / 2;
	auto entry = [](int32_t tx, int32_t tz) { return uint32_t(tx & (E - 1)) + uint32_t(E) * uint32_t(tz & (E - 1)); };
	std::vector<vox::WaterUpload> ups;
	uint64_t bytes = 0;
	auto header = [&](uint32_t e, int32_t tx, int32_t tz, uint32_t flags) {
		vox::WaterUpload u;
		u.slot = e;
		u.header[0] = uint32_t(tx);
		u.header[1] = uint32_t(tz);
		u.header[2] = flags;
		u.header[3] = C;
		bytes += 16;
		return u;
	};
	if (clear_all_) {
		clear_all_ = false;
		for (uint32_t e = 0; e < vox::WATER_TABLE; ++e) {
			ups.push_back(header(e, INT32_MAX, INT32_MAX, 0));
		}
		box_[0] = INT32_MIN;  // differs from any box: written below
	}
	// The wet tiles in the 64 x 64 window around the camera, nearest first, as many as the pool holds.
	want_.clear();
	std::vector<Want> &far_want = far_[0].want;
	far_want.clear();
	dist_list_.clear();
	constexpr int32_t FH = int32_t(vox::WATER_FAR_EDGE / 2);
	constexpr int32_t DT = int32_t(vox::WATER_DIST_TILES), DH = int32_t(vox::WATER_DIST_EDGE / 2);
	const int32_t cam_ex = cam_tx >= 0 ? cam_tx / DT : -((-cam_tx + DT - 1) / DT);
	const int32_t cam_ez = cam_tz >= 0 ? cam_tz / DT : -((-cam_tz + DT - 1) / DT);
	auto to_distant = [&](int32_t tx, int32_t tz, uint32_t version, int64_t d2) {
		const int32_t ex = tx >= 0 ? tx / DT : -((-tx + DT - 1) / DT), ez = tz >= 0 ? tz / DT : -((-tz + DT - 1) / DT);
		if (ex - cam_ex >= -DH && ex - cam_ex < DH && ez - cam_ez >= -DH && ez - cam_ez < DH) {
			dist_list_.push_back({ (uint32_t(ex) & 0xFFFFu) | (uint32_t(ez) << 16), tx, tz, version, d2 });
		}
	};
	sim_->for_each_wet_tile([&](int32_t tx, int32_t tz, uint32_t version, bool wet) {
		const int32_t dx = tx - cam_tx, dz = tz - cam_tz;
		const int64_t d2 = int64_t(dx) * dx + int64_t(dz) * dz;
		if (dx >= -HALF && dx < HALF && dz >= -HALF && dz < HALF) {
			want_.push_back({ d2, tx, tz, version, wet });
		} else if (!wet) {
			return;  // bank water alone is drawn near only
		} else if (dx >= -FH && dx < FH && dz >= -FH && dz < FH) {
			far_want.push_back({ d2, tx, tz, version });
		} else {
			to_distant(tx, tz, version, d2);  // past 410 m (section 19)
		}
	});
	std::sort(want_.begin(), want_.end(), [](const Want &a, const Want &b) { return a.d2 < b.d2; });
	const size_t slots = vox::water_pool_slots(sim_->column_vox());
	if (want_.size() > slots) {
		// Past the pool's slots: the rest are drawn far (summaries).
		std::copy_if(want_.begin() + std::ptrdiff_t(slots), want_.end(), std::back_inserter(far_want), [](const Want &a) { return a.wet; });
		want_.resize(slots);
	}
	stamp_++;
	for (const Want &w : want_) {
		const uint32_t e = entry(w.tx, w.tz);
		want_stamp_[e] = stamp_;
		want_tx_[e] = w.tx;
		want_tz_[e] = w.tz;
	}
	// Entries whose tile dried or left the window (or another tile takes the entry): their slot is free.
	size_t keep = 0;
	for (const uint32_t e : wet_entries_) {
		Entry &t = table_[e];
		if (want_stamp_[e] == stamp_ && want_tx_[e] == t.tx && want_tz_[e] == t.tz) {
			wet_entries_[keep++] = e;
			continue;
		}
		pool_free_.push_back(uint32_t(t.pool));
		t.pool = -1;
		if (want_stamp_[e] != stamp_) {
			ups.push_back(header(e, t.tx, t.tz, 0));  // no water there now
		}
		t.version = 0;
	}
	wet_entries_.resize(keep);
	// The wanted tiles that changed (or are new), within the byte cap; the rest next frame.
	for (const Want &w : want_) {
		const uint32_t e = entry(w.tx, w.tz);
		Entry &t = table_[e];
		if (t.pool >= 0 && t.tx == w.tx && t.tz == w.tz && t.version == w.version) {
			continue;
		}
		if (bytes >= uint64_t(std::max(upload_cap, 0)) || (t.pool < 0 && pool_free_.empty())) {
			break;
		}
		if (t.pool < 0) {
			t.pool = int32_t(pool_free_.back());
			pool_free_.pop_back();
			wet_entries_.push_back(e);
		}
		t.tx = w.tx;
		t.tz = w.tz;
		t.version = w.version;
		vox::WaterUpload u = header(e, w.tx, w.tz, 1u | (uint32_t(t.pool) << 8) | (stamp << 20));
		u.cols.resize(uints);
		int32_t bank_base = 0;
		bool bank_sea = false;
		sim_->pack_tile(w.tx, w.tz, u.cols.data(), bank_base, bank_sea);
		u.header[2] |= bank_sea ? 2u : 0u;
		u.header[3] |= uint32_t(bank_base) << 8;
		t.ylo = INT32_MAX;
		t.yhi = INT32_MIN;
		for (size_t k = 0; k < spans; ++k) {
			const uint32_t sp = u.cols[k];
			if (sp != 0) {
				const int32_t b = int32_t(sp << 12) >> 12;  // water_pack_span: bits 0-19 signed
				const int32_t top = b + int32_t((sp >> 20) & 0x3FFu);
				t.ylo = std::min(t.ylo, b - 15);  // (a film's cells lie lower than its span)
				t.yhi = std::max(t.yhi, top);
				const uint32_t m = u.cols[spans + k / vox::WATER_SPANS];  // a sheet falling onto it
				if ((m & 15u) != 0u && ((m >> 14) & 1u) == k % vox::WATER_SPANS) {
					t.yhi = std::max(t.yhi, top + int32_t((m >> 4) & 255u));
				}
			}
		}
		for (size_t k = spans / vox::WATER_SPANS * 3; k < spans / vox::WATER_SPANS * 4; ++k) {
			if (const uint32_t b = u.cols[k]) {
				const int32_t top = bank_base + int32_t((b >> 16) & 1023u);
				const int32_t d = int32_t(b >> 26);
				t.yhi = std::max(t.yhi, top);
				t.ylo = std::min(t.ylo, top - (d <= 32 ? d : 32 + (d - 32) * (d - 32)));
			}
		}
		bytes += uints * 4;
		ups.push_back(std::move(u));
	}
	pack_far(cam_tx, cam_tz, bytes, uint64_t(std::max(upload_cap, 0)));
	packed_ = bytes == 0 && ups.empty();
	// The box of the drawn water (rays that miss it skip the walk).
	int32_t box[6] = { INT32_MAX, INT32_MAX, INT32_MAX, INT32_MIN, INT32_MIN, INT32_MIN };
	for (const uint32_t e : wet_entries_) {
		const Entry &t = table_[e];
		box[0] = std::min(box[0], t.tx * vox::WATER_TILE_VOX);
		box[1] = std::min(box[1], t.ylo);
		box[2] = std::min(box[2], t.tz * vox::WATER_TILE_VOX);
		box[3] = std::max(box[3], (t.tx + 1) * vox::WATER_TILE_VOX);
		box[4] = std::max(box[4], t.yhi);
		box[5] = std::max(box[5], (t.tz + 1) * vox::WATER_TILE_VOX);
	}
	if (wet_entries_.empty()) {
		box[0] = box[1] = box[2] = 1;
		box[3] = box[4] = box[5] = 0;
	}
	if (std::memcmp(box, box_, sizeof(box)) != 0) {
		std::memcpy(box_, box, sizeof(box));
		vox::WaterUpload a = header(vox::WATER_TABLE, box[0], box[1], uint32_t(box[2]));
		vox::WaterUpload b = header(vox::WATER_TABLE + 1, box[3], box[4], uint32_t(box[5]));
		a.header[3] = b.header[3] = 0;
		ups.push_back(std::move(a));
		ups.push_back(std::move(b));
	}
	std::lock_guard<std::mutex> lock(up_mutex_);
	slots_with_water_ = uint32_t(wet_entries_.size());
	upload_bytes_last_ = bytes;
	upload_bytes_total_ += bytes;
	uploads_total_ += ups.size();
	for (auto &u : ups) {
		pending_.push_back(std::move(u));
	}
}

void VoxelWater::pack_level(FarLevel &L, uint64_t &bytes, uint64_t cap, std::vector<vox::WaterFarUpload> &ups,
		const std::function<bool(int32_t x, int32_t z, uint32_t *cells)> &fill) {
	const uint32_t FE = L.edge;
	auto fentry = [FE](int32_t x, int32_t z) { return uint32_t(x & int32_t(FE - 1)) + FE * uint32_t(z & int32_t(FE - 1)); };
	auto key = [](int32_t x, int32_t z) { return (uint32_t(x) & 0xFFFFu) | (uint32_t(z) << 16); };
	auto entry_write = [&](uint32_t e, uint32_t k, uint32_t slot1) {
		vox::WaterFarUpload u;
		u.offset = L.table + e * 2u;
		u.data = { k, slot1 };
		bytes += 8;
		ups.push_back(std::move(u));
	};
	if (L.clear) {
		L.clear = false;
		vox::WaterFarUpload u;  // the whole table and the box: the GPU may hold another world's water
		u.offset = L.table;
		u.data.assign(size_t(FE) * FE * 2u + 8u, 0u);
		const size_t b = size_t(L.box - L.table);
		u.data[b + 0] = u.data[b + 1] = u.data[b + 2] = 1u;
		ups.push_back(std::move(u));
		L.box_last[0] = INT32_MIN;
	}
	const uint32_t stamp = stamp_;  // pack() bumped it this call
	for (const Want &w : L.want) {
		const uint32_t e = fentry(w.tx, w.tz);  // entries in the window never share one
		L.stamp[e] = stamp;
		L.wtx[e] = w.tx;
		L.wtz[e] = w.tz;
	}
	// Entries that left (dried, drawn nearer now, out of the window, or another takes the entry).
	size_t keep = 0;
	for (const uint32_t e : L.used) {
		FarEntry &f = L.e[e];
		if (L.stamp[e] == stamp && L.wtx[e] == f.tx && L.wtz[e] == f.tz) {
			L.used[keep++] = e;
			continue;
		}
		if (f.slot >= 0) {
			L.free.push_back(uint32_t(f.slot));
		}
		entry_write(e, 0u, 0u);
		f = FarEntry();
	}
	L.used.resize(keep);
	std::vector<uint32_t> cells(L.slot_uints);
	for (const Want &w : L.want) {
		const uint32_t e = fentry(w.tx, w.tz);
		FarEntry &f = L.e[e];
		if (f.tx == w.tx && f.tz == w.tz && f.version == w.version) {
			continue;
		}
		if (bytes >= cap) {
			break;  // the rest next frame
		}
		const bool fresh = f.tx == INT32_MIN;
		const bool any = fill(w.tx, w.tz, cells.data());
		if (any && f.slot < 0) {
			if (L.free.empty()) {
				continue;
			}
			f.slot = int32_t(L.free.back());
			L.free.pop_back();
		} else if (!any && f.slot >= 0) {
			L.free.push_back(uint32_t(f.slot));
			f.slot = -1;
		}
		if (fresh) {
			L.used.push_back(e);
		}
		f.tx = w.tx;
		f.tz = w.tz;
		f.version = w.version;
		f.ylo = INT32_MAX;
		f.yhi = INT32_MIN;
		if (any) {
			for (const uint32_t c : cells) {
				if (c != 0) {
					const int32_t b = int32_t(c << 12) >> 12;
					f.ylo = std::min(f.ylo, b);
					f.yhi = std::max(f.yhi, b + int32_t((c >> 20) & 0x3FFu));
				}
			}
			vox::WaterFarUpload u;
			u.offset = L.pool + uint32_t(f.slot) * L.slot_uints;
			u.data = cells;
			bytes += cells.size() * 4;
			ups.push_back(std::move(u));
		}
		entry_write(e, key(w.tx, w.tz), f.slot >= 0 ? uint32_t(f.slot) + 1u : 0u);
	}
	// The level's box.
	int32_t box[6] = { INT32_MAX, INT32_MAX, INT32_MAX, INT32_MIN, INT32_MIN, INT32_MIN };
	uint32_t drawn = 0;
	for (const uint32_t e : L.used) {
		const FarEntry &f = L.e[e];
		if (f.slot < 0) {
			continue;
		}
		drawn++;
		box[0] = std::min(box[0], f.tx * L.entry_vox);
		box[1] = std::min(box[1], f.ylo);
		box[2] = std::min(box[2], f.tz * L.entry_vox);
		box[3] = std::max(box[3], (f.tx + 1) * L.entry_vox);
		box[4] = std::max(box[4], f.yhi);
		box[5] = std::max(box[5], (f.tz + 1) * L.entry_vox);
	}
	if (drawn == 0) {
		box[0] = box[1] = box[2] = 1;
		box[3] = box[4] = box[5] = 0;
	}
	if (std::memcmp(box, L.box_last, sizeof(box)) != 0) {
		std::memcpy(L.box_last, box, sizeof(box));
		vox::WaterFarUpload u;
		u.offset = L.box;
		u.data = { uint32_t(box[0]), uint32_t(box[1]), uint32_t(box[2]), 0u, uint32_t(box[3]), uint32_t(box[4]), uint32_t(box[5]), 0u };
		bytes += 32;
		ups.push_back(std::move(u));
	}
	L.drawn = drawn;
}

void VoxelWater::pack_far(int32_t cam_tx, int32_t cam_tz, uint64_t &bytes, uint64_t cap) {
	(void)cam_tx;
	(void)cam_tz;
	std::vector<vox::WaterFarUpload> ups;
	// Far (section 13): the nearest tiles its pool holds; the rest go to the distant level.
	FarLevel &F = far_[0];
	std::sort(F.want.begin(), F.want.end(), [](const Want &a, const Want &b) { return a.d2 < b.d2; });
	if (F.want.size() > F.slots) {
		for (size_t k = F.slots; k < F.want.size(); ++k) {
			const Want &w = F.want[k];
			constexpr int32_t DT = int32_t(vox::WATER_DIST_TILES);
			const int32_t ex = w.tx >= 0 ? w.tx / DT : -((-w.tx + DT - 1) / DT), ez = w.tz >= 0 ? w.tz / DT : -((-w.tz + DT - 1) / DT);
			dist_list_.push_back({ (uint32_t(ex) & 0xFFFFu) | (uint32_t(ez) << 16), w.tx, w.tz, w.version, w.d2 });
		}
		F.want.resize(F.slots);
	}
	pack_level(F, bytes, cap, ups, [this](int32_t tx, int32_t tz, uint32_t *cells) { return sim_->pack_far(tx, tz, cells); });
	// Distant (section 19): its tiles grouped by entry (8 x 8 tiles), an entry's version a hash of its
	// tiles' versions; the nearest entries its pool holds.
	FarLevel &D = far_[1];
	std::sort(dist_list_.begin(), dist_list_.end(), [](const DistTile &a, const DistTile &b) {
		return a.key != b.key ? a.key < b.key : (a.tz != b.tz ? a.tz < b.tz : a.tx < b.tx);
	});
	D.want.clear();
	constexpr int32_t DT = int32_t(vox::WATER_DIST_TILES);
	for (size_t a = 0; a < dist_list_.size();) {
		size_t b = a;
		uint32_t h = 2166136261u;
		int64_t d2 = INT64_MAX;
		while (b < dist_list_.size() && dist_list_[b].key == dist_list_[a].key) {
			const DistTile &t = dist_list_[b];
			for (const uint32_t v : { uint32_t(t.tx), uint32_t(t.tz), t.version }) {
				h = (h ^ v) * 16777619u;
			}
			d2 = std::min(d2, t.d2);
			b++;
		}
		const int32_t tx = dist_list_[a].tx, tz = dist_list_[a].tz;
		const int32_t ex = tx >= 0 ? tx / DT : -((-tx + DT - 1) / DT), ez = tz >= 0 ? tz / DT : -((-tz + DT - 1) / DT);
		D.want.push_back({ d2, ex, ez, h | 1u });  // version 0 means unpacked
		a = b;
	}
	std::sort(D.want.begin(), D.want.end(), [](const Want &a, const Want &b) { return a.d2 < b.d2; });
	if (D.want.size() > D.slots) {
		D.want.resize(D.slots);
	}
	pack_level(D, bytes, cap, ups, [this](int32_t ex, int32_t ez, uint32_t *cells) {
		std::fill(cells, cells + vox::WATER_DIST_SLOT_UINTS, 0u);
		const uint32_t k = (uint32_t(ex) & 0xFFFFu) | (uint32_t(ez) << 16);
		auto it = std::lower_bound(dist_list_.begin(), dist_list_.end(), k, [](const DistTile &t, uint32_t key) { return t.key < key; });
		bool any = false;
		for (; it != dist_list_.end() && it->key == k; ++it) {
			const int32_t lx = it->tx - ex * DT, lz = it->tz - ez * DT;
			const uint32_t c = sim_->pack_distant(it->tx, it->tz);
			cells[size_t(lz) * DT + size_t(lx)] = c;
			any = any || c != 0u;
		}
		return any;
	});
	std::lock_guard<std::mutex> lock(up_mutex_);
	far_tiles_ = F.drawn;
	dist_tiles_ = D.drawn;
	for (auto &u : ups) {
		far_pending_.push_back(std::move(u));
	}
}

void VoxelWater::take_far_uploads(std::vector<vox::WaterFarUpload> &out, uint32_t &far_tiles, uint32_t &dist_entries) {
	std::lock_guard<std::mutex> lock(up_mutex_);
	for (auto &u : far_pending_) {
		out.push_back(std::move(u));
	}
	far_pending_.clear();
	far_tiles = far_tiles_;
	dist_entries = dist_tiles_;
}

void VoxelWater::take_uploads(std::vector<vox::WaterUpload> &out, uint32_t &slots_with_water) {
	std::lock_guard<std::mutex> lock(up_mutex_);
	for (auto &u : pending_) {
		out.push_back(std::move(u));
	}
	pending_.clear();
	slots_with_water = slots_with_water_;
}

Dictionary VoxelWater::debug_take_uploads() {
	std::vector<vox::WaterUpload> ups;
	uint32_t with = 0;
	take_uploads(ups, with);
	int64_t bytes = 0;
	for (const auto &u : ups) {
		bytes += 16 + int64_t(u.cols.size()) * 4;
	}
	std::vector<vox::WaterFarUpload> fups;
	uint32_t far = 0, dist = 0;
	take_far_uploads(fups, far, dist);
	int64_t fbytes = 0;
	for (const auto &u : fups) {
		fbytes += int64_t(u.data.size()) * 4;
	}
	Dictionary d;
	d["uploads"] = int64_t(ups.size());
	d["bytes"] = bytes;
	d["slots_with_water"] = int64_t(with);
	d["far_uploads"] = int64_t(fups.size());
	d["far_bytes"] = fbytes;
	d["far_tiles"] = int64_t(far);
	d["dist_entries"] = int64_t(dist);
	return d;
}

Dictionary VoxelWater::raycast(Vector3 origin, Vector3 dir, float max_dist) const {
	Dictionary d;
	if (busy_.load() || dir.length_squared() < 1e-12f) {
		return d;
	}
	const double vs = vox::VOXEL_SIZE_M;
	const Vector3 n = dir.normalized();
	double t = 0.0;
	if (!planet_) {
		const double o[3] = { origin.x / vs, origin.y / vs, origin.z / vs };
		const double dv[3] = { n.x, n.y, n.z };
		if (ray_segment(o, dv, max_dist / vs, d, t)) {
			d["position"] = origin + n * real_t(t * vs);
			d["distance"] = t * vs;
		}
		return d;
	}
	// The planet: straight in the world, a curve in the grid: 2 m at a time, straight in the grid.
	for (double at = 0.0; at < double(max_dist);) {
		const double to = std::min(at + 2.0, double(max_dist));
		double a[3], b[3], dv[3], len = 0.0;
		to_metres(origin + n * real_t(at), a);
		to_metres(origin + n * real_t(to), b);
		for (int k = 0; k < 3; ++k) {
			a[k] /= vs;
			dv[k] = b[k] / vs - a[k];
			len += dv[k] * dv[k];
		}
		len = std::sqrt(len);
		if (!(len > 0.0) || len > 1.0e5) {
			return d;
		}
		for (double &v : dv) {
			v /= len;
		}
		if (ray_segment(a, dv, len, d, t)) {
			const double along = at + (to - at) * t / len;
			d["position"] = origin + n * real_t(along);
			d["distance"] = along;
			return d;
		}
		at = to;
	}
	return d;
}

bool VoxelWater::ray_segment(const double o[3], const double dv[3], double max_t, Dictionary &d, double &t) const {
	int32_t cx = 0, cz = 0, bottom = 0;
	int kind = 0;
	bool hit = sim_->raycast(o, dv, max_t, cx, cz, bottom, kind, t);
	// The generated sea: its surface plane where the column under it is sea (the caller stops the ray
	// at the ground, so a filled-in sea is not hit), or the ray starting in it.
	const int32_t L = sim_->sea_level();
	if (L != INT32_MIN) {
		double ts = -1.0;
		int32_t surf = 0;
		if (o[1] < L && sea_at(int32_t(std::floor(o[0])), int32_t(std::floor(o[2])), surf) && o[1] >= surf - 1) {
			ts = 0.0;
		} else if (o[1] >= L && dv[1] < -1e-9) {
			ts = (L - o[1]) / dv[1];
		}
		if (ts >= 0.0 && ts <= max_t && (!hit || ts < t)) {
			const int32_t x = int32_t(std::floor(o[0] + dv[0] * ts)), z = int32_t(std::floor(o[2] + dv[2] * ts));
			if (ts == 0.0 || sea_at(x, z, surf)) {
				const int C = sim_->column_vox();
				hit = true;
				t = ts;
				cx = x >= 0 ? x / C : -((-x + C - 1) / C);
				cz = z >= 0 ? z / C : -((-z + C - 1) / C);
				bottom = surf;
				kind = vox::WATER_SOURCE;
				d["sea"] = true;
			}
		}
	}
	if (!hit) {
		return false;
	}
	d["column"] = Vector2i(cx, cz);
	d["bottom"] = bottom;
	d["kind"] = kind;
	return true;
}

int64_t VoxelWater::scoop(Vector2i column, int bottom, int64_t units) {
	if (busy_.load()) {
		return -1;
	}
	const int64_t got = sim_->take_finite(column.x, column.y, bottom, units);
	// The generated sea where it is not simulated: never used up.
	return got == 0 && sim_->sea_column(column.x, column.y) ? units : got;
}

int64_t VoxelWater::pour_units(Vector3 at, int64_t units) {
	if (busy_.load()) {
		return -1;
	}
	// A square of columns about a metre across, as deep as it takes, the remainder one unit each.
	const int C = sim_->column_vox();
	const int side = std::max(1, 20 / C);
	const int64_t cols = int64_t(side) * side;
	const double vs = vox::VOXEL_SIZE_M;
	double p[3];
	to_metres(at, p);
	const int32_t x0 = int32_t(std::floor(p[0] / vs)) - side * C / 2, z0 = int32_t(std::floor(p[2] / vs)) - side * C / 2;
	const int32_t y = int32_t(std::floor(p[1] / vs));
	int64_t poured = 0;
	for (int64_t k = 0; k < cols && poured < units; ++k) {
		const int64_t left = units - poured, slots = cols - k;
		const int depth = int(std::min<int64_t>(65535, (left + slots - 1) / slots));
		const int32_t x = x0 + int32_t(k % side) * C, z = z0 + int32_t(k / side) * C;
		poured += sim_->add_finite(x, z, x + 1, z + 1, y, depth);
	}
	return poured;
}

int64_t VoxelWater::pour_ball(Vector3i at, double radius) {
	if (busy_.load()) {
		return -1;
	}
	return sim_->add_ball(at.x, at.y, at.z, std::clamp(radius, 0.0, 8.0) / vox::VOXEL_SIZE_M);
}

int64_t VoxelWater::get_bucket_units() const {
	const double u = get_unit_m3();
	return int64_t(std::llround(1.0 / u));
}

float VoxelWater::surface_at(Vector3 feet, float height) {
	const double vs = vox::VOXEL_SIZE_M;
	// Water from below the feet (half a voxel: standing on its floor) up past them, under the head.
	return surface_between(feet.x, feet.z, feet.y - 0.5 * vs, feet.y + height);
}

float VoxelWater::surface_between(double x_m, double z_m, double lo_m, double hi_m, float *velocity, bool *is_sea) {
	if (velocity) {
		velocity[0] = 0.f;
		velocity[1] = 0.f;
	}
	const double vs = vox::VOXEL_SIZE_M;
	const int32_t x = int32_t(std::floor(x_m / vs)), z = int32_t(std::floor(z_m / vs));
	const int C = sim_->column_vox();
	const int32_t cx = x >= 0 ? x / C : -((-x + C - 1) / C), cz = z >= 0 ? z / C : -((-z + C - 1) / C);
	const double f = lo_m / vs, h = hi_m / vs;
	// The generated sea (simulated or not): from its bed up to the level. The sea is a function, so
	// this needs no tick to be finished.
	// Its surface is the level and the waves (section 18), as are sea columns the water simulates.
	float sea = NAN;
	int32_t surf = 0;
	const int32_t L = sim_->sea_level();
	float wave_vel[2] = { 0.f, 0.f };
	const float wave = L != INT32_MIN ? wave_at(x_m, z_m, wave_vel) : 0.f;
	const double sea_top = L != INT32_MIN ? double(L) * vs + double(wave) : 0.0;
	if (L != INT32_MIN && lo_m < sea_top && sim_->sea_column(cx, cz, &surf) && f >= surf - 2.5) {
		sea = float(sea_top);
	}
	// The column's spans: read between ticks, kept per column for while a tick runs (bodies and the
	// player ask every frame; a flood's tick runs a third of the time).
	const uint64_t key = (uint64_t(uint32_t(cx)) << 32) | uint32_t(cz);
	SurfCol &col = surf_cache_[key];  // asked while a tick runs: read at the next gap (frame)
	col.used = surf_frame_;
	if (!busy_.load()) {
		col.n = sim_->column_spans_c(cx, cz, col.sp);
		for (int k = 0; k < col.n; ++k) {
			col.top[k] = sim_->shown_top(cx, cz, col.sp[k]);
		}
		col.motion = col.n > 0 ? sim_->motion_word(cx, cz) : 0u;
	}
	float best = sea;
	bool from_span = false;
	bool from_sea = !std::isnan(sea);
	for (int k = 0; k < col.n; ++k) {
		if (col.sp[k].bottom <= h && col.sp[k].top() >= f) {
			const bool sea_span = col.sp[k].kind == vox::WATER_SOURCE && col.sp[k].top() == L;
			const float top = sea_span ? float(sea_top) : float(double(col.top[k]) * vs);
			if (std::isnan(best) || top >= best) {
				from_span = k == col.n - 1;  // the motion word's velocity is the top span's
				from_sea = sea_span;
			}
			best = std::isnan(best) ? top : std::max(best, top);
		}
	}
	if (is_sea) {
		*is_sea = from_sea;
	}
	if (velocity && from_sea) {
		velocity[0] = wave_vel[0];
		velocity[1] = wave_vel[1];
	} else if (velocity && from_span) {
		// gpu_layout.h, the motion word: bits 20-25 / 26-31 surface velocity x / z (signed, 0.25 m/s).
		velocity[0] = float(int32_t(col.motion << 6) >> 26) * 0.25f;
		velocity[1] = float(int32_t(col.motion) >> 26) * 0.25f;
	}
	return best;
}

void VoxelWater::set_sea_waves(float metres) {
	const float a = std::clamp(metres, 0.f, 3.f);
	sea_waves_.store(a);
	std::lock_guard<std::mutex> lock(splash_mutex_);
	std::memcpy(&splash_gpu_[vox::WATER_SPLASHES * 8], &a, 4);
	splash_dirty_ = true;
}

float VoxelWater::get_sea_surface(double x, double z) const {
	const int32_t L = sea_vox_.load();
	if (L == INT32_MIN) {
		return NAN;
	}
	return float(double(L) * vox::VOXEL_SIZE_M + double(wave_at(x, z, nullptr)));
}

static std::atomic<float> held_clock{ -1.0f };

void VoxelWater::hold_clock(float seconds) {
	held_clock = seconds;
}

float VoxelWater::pass_time() {
	const float held = held_clock;
	if (held >= 0.0f) {
		return held;
	}
	return float(std::fmod(std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(), 3600.0));
}

void VoxelWater::splash(Vector3 at, float radius, float speed, float volume) {
	double p[3];
	to_metres(at, p);
	splash_grid(p, radius, speed, volume);
}

void VoxelWater::splash_grid(const double at[3], float radius, float speed, float volume) {
	if (!(speed > 0.f) || !(radius > 0.f)) {
		return;
	}
	const double vs = vox::VOXEL_SIZE_M;
	const int32_t x = int32_t(std::floor(at[0] / vs)), y = int32_t(std::lround(at[1] / vs)), z = int32_t(std::floor(at[2] / vs));
	const float r_vox = float(radius / vs);
	// Drawn: spray and a ring, stronger the faster and bigger (WaterPlan section 16).
	const float strength = std::clamp(speed / 6.f, 0.15f, 1.5f) * std::clamp(radius / 0.4f, 0.5f, 1.5f);
	{
		std::lock_guard<std::mutex> lock(splash_mutex_);
		const float now = pass_time();
		uint32_t *e = &splash_gpu_[(splash_next_ % vox::WATER_SPLASHES) * 8u];
		splash_next_++;
		const float st[2] = { strength, now };
		e[0] = uint32_t(x);
		e[1] = uint32_t(y);
		e[2] = uint32_t(z);
		std::memcpy(&e[3], &st[0], 4);
		std::memcpy(&e[4], &st[1], 4);
		std::memcpy(&e[5], &r_vox, 4);
		e[6] = 0;
		e[7] = 0;
		splash_dirty_ = true;
		splash_last_ = now;
		splashes_++;
	}
	// Simulated: water under it pushed out to a ring: a quarter of its volume at most, less the slower
	// it fell (the water it displaces is not taken: the water knows nothing of bodies, and taking it
	// lowered the surface the body floats by; WaterPlan section 16).
	const double unit = get_unit_m3();
	const int64_t units = int64_t(0.25 * double(volume) * std::clamp(double(speed) / 4.0, 0.1, 1.0) / unit);
	const int32_t r = std::max(1, int32_t(std::lround(r_vox)));
	run([this, x, y, z, r, units, speed]() { sim_->splash(x, z, y, r, units, std::min(speed, 6.f)); });
}

bool VoxelWater::take_splashes(uint32_t out[vox::WATER_EXTRA_UINTS], bool &active) {
	std::lock_guard<std::mutex> lock(splash_mutex_);
	float age = pass_time() - splash_last_;
	if (age < 0.f) {
		age += 3600.f;
	}
	active = splash_next_ > 0 && age < 4.f;
	if (!splash_dirty_) {
		return false;
	}
	std::memcpy(out, splash_gpu_, sizeof(splash_gpu_));
	splash_dirty_ = false;
	return true;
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
	d["ground_waits_last"] = int64_t(s.ground_waits_last);
	d["units_sprung"] = int64_t(s.units_sprung);
	d["drop_searches_last"] = int64_t(s.drop_searches_last);
	d["units_scooped"] = s.units_scooped;
	d["splashes_sim"] = int64_t(s.splashes);
	d["units_splashed"] = int64_t(s.units_splashed);
	{
		std::lock_guard<std::mutex> lock(splash_mutex_);
		d["splashes"] = int64_t(splashes_);
	}
	d["sea_filled"] = s.sea_filled;
	d["sea_filled_last"] = int64_t(s.sea_filled_last);
	d["sea_cut_checks"] = int64_t(s.sea_cut_checks);
	d["sea_cut_visited"] = int64_t(s.sea_cut_visited);
	d["sea_cut_columns"] = int64_t(s.sea_cut_columns);
	d["units_cut_off"] = s.units_cut_off;
	d["moves_last"] = int64_t(s.moves_last);
	d["processed_total"] = int64_t(s.processed_total);
	d["tick_ms_last"] = s.tick_ms_last;
	d["tick_ms_total"] = s.tick_ms_total;
	d["tick_ms_max"] = s.tick_ms_max;
	d["decide_ms_total"] = s.decide_ms_total;
	d["apply_ms_total"] = s.apply_ms_total;
	d["dry_ms_total"] = s.dry_ms_total;
	d["level_ms_total"] = s.level_ms_total;
	d["bank_ms_total"] = s.bank_ms_total;
	d["levelled_bodies"] = int64_t(s.levelled_bodies);
	d["levelled_columns"] = int64_t(s.levelled_columns);
	d["tiles"] = int64_t(s.tiles);
	d["ground_sectors"] = int64_t(s.ground_sectors);
	d["ground_built"] = int64_t(s.ground_built);
	d["ground_ms_total"] = s.ground_ms_total;
	d["flow_nodes_last"] = int64_t(s.flow_nodes_last);
	d["flow_substeps_last"] = int64_t(s.flow_substeps_last);
	d["flow_moving_last"] = int64_t(s.flow_moving_last);
	d["flow_capped_last"] = int64_t(s.flow_capped_last);
	d["flow_fixes_last"] = int64_t(s.flow_fixes_last);
	d["flow_ms_total"] = s.flow_ms_total;
	d["flow_threads_last"] = int64_t(s.flow_threads_last);
	d["flow_kept_last"] = int64_t(s.flow_kept_last);
	d["flow_links_kept_last"] = int64_t(s.flow_links_kept_last);
	d["flow_build_ms_total"] = s.flow_build_ms_total;
	d["flow_sub_ms_total"] = s.flow_sub_ms_total;
	d["flow_fix_ms_total"] = s.flow_fix_ms_total;
	d["flow_write_ms_total"] = s.flow_write_ms_total;
	d["films_waiting_last"] = int64_t(s.films_waiting_last);
	d["frac_pool"] = s.frac_pool;
	d["wet_columns"] = int64_t(wet);
	d["fed_columns"] = int64_t(fed);
	d["ground"] = rings_.is_valid() ? "rings" : "boxes";
	d["ops_woken"] = int64_t(ops_woken_);
	d["frame_ms_last"] = frame_ms_last_;
	d["upload_bytes_last"] = int64_t(upload_bytes_last_);
	d["upload_bytes_total"] = int64_t(upload_bytes_total_);
	d["uploads_total"] = int64_t(uploads_total_);
	d["slots_with_water"] = int64_t(slots_with_water_);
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
