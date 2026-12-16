#include "godot/voxel_water.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>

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
	ClassDB::bind_method(D_METHOD("get_bucket_units"), &VoxelWater::get_bucket_units);
	ClassDB::bind_method(D_METHOD("surface_at", "feet", "height"), &VoxelWater::surface_at);
}

VoxelWater::VoxelWater() {
	ground_ = std::make_shared<vox::WaterBoxGround>();
	pool_ = std::make_unique<vox::JobPool>(1);
	reset(4, 20000);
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
	if (rings_.is_valid()) {
		const vox::SimRegion *reg = rings_->sim_region();
		std::shared_ptr<std::atomic<size_t>> need = ops_needed_;
		sim_ = std::make_unique<vox::WaterSim>(cfg, [reg, need](const vox::IVec3s &s, vox::SectorOccupancy &out) {
			return reg != nullptr && reg->get_current(s, need->load(), out);
		});
	} else {
		std::shared_ptr<vox::WaterBoxGround> g = ground_;
		sim_ = std::make_unique<vox::WaterSim>(cfg, [g](const vox::IVec3s &s, vox::SectorOccupancy &out) { return g->sector(s, out); });
	}
	for (Resident &r : resident_) {
		r.valid = false;  // every slot is uploaded again (a new column size, new water)
	}
}

void VoxelWater::attach_rings(const Ref<VoxelRings> &rings) {
	run([this, rings]() {
		rings_ = rings;
		ops_seen_ = 0;
		if (rings_.is_valid() && rings_->ring_set()) {
			// The water starts with the world as it is: ops before now need no wake.
			ops_seen_ = rings_->ring_set()->edits().size();
		}
		ops_needed_->store(ops_seen_);
		reset(sim_->column_vox(), sim_->config().budget_columns);
	});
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

double VoxelWater::frame(Vector3 camera, int upload_cap) {
	const auto t0 = std::chrono::steady_clock::now();
	const double vs = vox::VOXEL_SIZE_M;
	const int32_t cx = int32_t(std::floor(camera.x / vs)), cz = int32_t(std::floor(camera.z / vs));
	// New edit ops wake the water they touch. The region serves a sector again only once it shows them
	// (ops_needed_), so the water reads the new ground or waits for it, never the old one.
	if (rings_.is_valid() && rings_->ring_set()) {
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
	if (poll()) {
		pack(cx >> 6, cz >> 6, upload_cap);
		const uint64_t now = uint64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count());
		if (now - last_tick_usec_ >= uint64_t(tick_interval_ms_ * 1000.0)) {
			last_tick_usec_ = now;
			start_tick();
		}
	}
	frame_ms_last_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return frame_ms_last_;
}

void VoxelWater::pack(int32_t cam_tx, int32_t cam_tz, int upload_cap) {
	// The 16 x 16 tiles around the camera (one per slot), nearest first.
	static std::vector<std::pair<int, int>> order;
	if (order.empty()) {
		for (int dz = -8; dz < 8; ++dz) {
			for (int dx = -8; dx < 8; ++dx) {
				order.emplace_back(dx, dz);
			}
		}
		std::stable_sort(order.begin(), order.end(), [](const auto &a, const auto &b) {
			return a.first * a.first + a.second * a.second < b.first * b.first + b.second * b.second;
		});
	}
	const int n = sim_->columns_per_tile();
	const size_t uints = size_t(n) * size_t(n) * vox::WATER_SPANS;
	const uint32_t C = uint32_t(sim_->column_vox());
	std::vector<vox::WaterUpload> ups;
	uint64_t bytes = 0;
	for (const auto &o : order) {
		const int32_t tx = cam_tx + o.first, tz = cam_tz + o.second;
		const uint32_t slot = uint32_t(tx & 15) + 16u * uint32_t(tz & 15);
		uint32_t ver = 0, wet = 0;
		sim_->tile_info(tx, tz, ver, wet);
		const bool has = wet > 0;
		Resident &r = resident_[slot];
		const bool same = r.valid && r.tx == tx && r.tz == tz;
		if (same && (r.version == ver || (!has && !r.has))) {
			continue;
		}
		if (!has && r.valid && !r.has) {
			r.tx = tx;  // a dry tile in place of a dry one: the GPU already reads no water there
			r.tz = tz;
			r.version = ver;
			continue;
		}
		if (bytes >= uint64_t(std::max(upload_cap, 0))) {
			break;  // the rest next frame
		}
		vox::WaterUpload u;
		u.slot = slot;
		u.header[0] = uint32_t(tx);
		u.header[1] = uint32_t(tz);
		u.header[2] = has ? 1u : 0u;
		u.header[3] = C;
		if (has) {
			u.cols.resize(uints);
			sim_->pack_tile(tx, tz, u.cols.data());
			bytes += uints * 4;
		}
		bytes += 16;
		ups.push_back(std::move(u));
		r.valid = true;
		r.tx = tx;
		r.tz = tz;
		r.version = ver;
		r.has = has;
	}
	uint32_t with = 0;
	for (const Resident &r : resident_) {
		with += (r.valid && r.has) ? 1u : 0u;
	}
	std::lock_guard<std::mutex> lock(up_mutex_);
	slots_with_water_ = with;
	upload_bytes_last_ = bytes;
	upload_bytes_total_ += bytes;
	uploads_total_ += ups.size();
	for (auto &u : ups) {
		pending_.push_back(std::move(u));
	}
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
	Dictionary d;
	d["uploads"] = int64_t(ups.size());
	d["bytes"] = bytes;
	d["slots_with_water"] = int64_t(with);
	return d;
}

Dictionary VoxelWater::raycast(Vector3 origin, Vector3 dir, float max_dist) const {
	Dictionary d;
	if (busy_.load() || dir.length_squared() < 1e-12f) {
		return d;
	}
	const double vs = vox::VOXEL_SIZE_M;
	const Vector3 n = dir.normalized();
	const double o[3] = { origin.x / vs, origin.y / vs, origin.z / vs };
	const double dv[3] = { n.x, n.y, n.z };
	int32_t cx = 0, cz = 0, bottom = 0;
	int kind = 0;
	double t = 0.0;
	if (!sim_->raycast(o, dv, max_dist / vs, cx, cz, bottom, kind, t)) {
		return d;
	}
	d["position"] = origin + n * real_t(t * vs);
	d["column"] = Vector2i(cx, cz);
	d["bottom"] = bottom;
	d["kind"] = kind;
	d["distance"] = t * vs;
	return d;
}

int64_t VoxelWater::scoop(Vector2i column, int bottom, int64_t units) {
	if (busy_.load()) {
		return -1;
	}
	return sim_->take_finite(column.x, column.y, bottom, units);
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
	const int32_t x0 = int32_t(std::floor(at.x / vs)) - side * C / 2, z0 = int32_t(std::floor(at.z / vs)) - side * C / 2;
	const int32_t y = int32_t(std::floor(at.y / vs));
	int64_t poured = 0;
	for (int64_t k = 0; k < cols && poured < units; ++k) {
		const int64_t left = units - poured, slots = cols - k;
		const int depth = int(std::min<int64_t>(65535, (left + slots - 1) / slots));
		const int32_t x = x0 + int32_t(k % side) * C, z = z0 + int32_t(k / side) * C;
		poured += sim_->add_finite(x, z, x + 1, z + 1, y, depth);
	}
	return poured;
}

int64_t VoxelWater::get_bucket_units() const {
	const double u = get_unit_m3();
	return int64_t(std::llround(1.0 / u));
}

float VoxelWater::surface_at(Vector3 feet, float height) {
	const double vs = vox::VOXEL_SIZE_M;
	const int32_t x = int32_t(std::floor(feet.x / vs)), z = int32_t(std::floor(feet.z / vs));
	const int C = sim_->column_vox();
	const int32_t cx = x >= 0 ? x / C : -((-x + C - 1) / C), cz = z >= 0 ? z / C : -((-z + C - 1) / C);
	if (busy_.load()) {
		return (cx == surf_cx_ && cz == surf_cz_) ? surf_last_ : NAN;
	}
	vox::WaterSpan sp[vox::WATER_SPANS];
	const int n = sim_->column_spans_c(cx, cz, sp);
	const double f = feet.y / vs, h = (feet.y + height) / vs;
	float best = NAN;
	for (int k = 0; k < n; ++k) {
		// Water from below the feet (a little: standing on its floor) up past them, under the head.
		if (sp[k].bottom <= h && sp[k].top() >= f - 0.5) {
			const float top = float(sp[k].top() * vs);
			best = std::isnan(best) ? top : std::max(best, top);
		}
	}
	surf_cx_ = cx;
	surf_cz_ = cz;
	surf_last_ = best;
	return best;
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
	d["drop_searches_last"] = int64_t(s.drop_searches_last);
	d["units_scooped"] = s.units_scooped;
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
