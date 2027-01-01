#include "godot/voxel_physics.h"

#include "core/body_break.h"
#include "core/far_terrain.h"
#include "core/planet_carry.h"
#include "core/world.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <bit>
#include <chrono>

namespace godot {

namespace {
// The region kept collidable around the player's feet: the capsule plus a margin for a frame of
// fast falling or running (metres).
constexpr double FOCUS_SIDE = 1.5, FOCUS_DOWN = 2.0, FOCUS_UP = 3.5;
// The region that must be built before the player may move.
constexpr double READY_SIDE = 0.8, READY_DOWN = 1.0, READY_UP = 2.3;
} // namespace

void VoxelPhysics::_bind_methods() {
	ClassDB::bind_method(D_METHOD("create", "rings"), &VoxelPhysics::create);
	ClassDB::bind_method(D_METHOD("update", "feet", "active", "budget_ms"), &VoxelPhysics::update);
	ClassDB::bind_method(D_METHOD("is_ready_at", "feet"), &VoxelPhysics::is_ready_at);
	ClassDB::bind_method(D_METHOD("player_set_position", "feet"), &VoxelPhysics::player_set_position);
	ClassDB::bind_method(D_METHOD("player_unstick", "max_up"), &VoxelPhysics::player_unstick);
	ClassDB::bind_method(D_METHOD("player_step", "delta", "wish", "jump"), &VoxelPhysics::player_step);
	ClassDB::bind_method(D_METHOD("get_player_position"), &VoxelPhysics::get_player_position);
	ClassDB::bind_method(D_METHOD("get_player_velocity"), &VoxelPhysics::get_player_velocity);
	ClassDB::bind_method(D_METHOD("is_player_on_ground"), &VoxelPhysics::is_player_on_ground);
	ClassDB::bind_method(D_METHOD("set_water", "water"), &VoxelPhysics::set_water);
	ClassDB::bind_method(D_METHOD("get_water"), &VoxelPhysics::get_water);
	ClassDB::bind_method(D_METHOD("get_player_submerged"), &VoxelPhysics::get_player_submerged);
	ClassDB::bind_method(D_METHOD("get_player_eye_height"), &VoxelPhysics::get_player_eye_height);
	ClassDB::bind_method(D_METHOD("get_player_height"), &VoxelPhysics::get_player_height);
	ClassDB::bind_method(D_METHOD("get_player_radius"), &VoxelPhysics::get_player_radius);
	ClassDB::bind_method(D_METHOD("get_frame_stats"), &VoxelPhysics::get_frame_stats);
	ClassDB::bind_method(D_METHOD("set_box_order", "order"), &VoxelPhysics::set_box_order);
	ClassDB::bind_method(D_METHOD("step_bodies", "delta"), &VoxelPhysics::step_bodies);
	ClassDB::bind_method(D_METHOD("set_gravity", "g"), &VoxelPhysics::set_gravity);
	ClassDB::bind_method(D_METHOD("set_max_bodies", "n"), &VoxelPhysics::set_max_bodies);
	ClassDB::bind_method(D_METHOD("set_body_density", "density"), &VoxelPhysics::set_body_density);
	ClassDB::bind_method(D_METHOD("set_breaking", "on"), &VoxelPhysics::set_breaking);
	ClassDB::bind_method(D_METHOD("get_breaking"), &VoxelPhysics::get_breaking);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "breaking"), "set_breaking", "get_breaking");
	ClassDB::bind_method(D_METHOD("take_bodies_from", "old"), &VoxelPhysics::take_bodies_from);
	ClassDB::bind_method(D_METHOD("write_bodies"), &VoxelPhysics::write_bodies);
	ClassDB::bind_method(D_METHOD("debug_show_piece", "lo", "hi", "offset", "axis", "degrees"), &VoxelPhysics::debug_show_piece);
	ClassDB::bind_method(D_METHOD("debug_drop_piece", "lo", "hi", "offset", "axis", "degrees"), &VoxelPhysics::debug_drop_piece);
	ClassDB::bind_method(D_METHOD("debug_contacts"), &VoxelPhysics::debug_contacts);
	ClassDB::bind_method(D_METHOD("debug_record_impacts", "on"), &VoxelPhysics::debug_record_impacts);
	ClassDB::bind_method(D_METHOD("debug_take_impacts"), &VoxelPhysics::debug_take_impacts);
	ClassDB::bind_method(D_METHOD("debug_show_broken", "lo", "hi", "offset", "axis", "degrees", "p", "gap"), &VoxelPhysics::debug_show_broken);
	ClassDB::bind_method(D_METHOD("debug_break_check", "lo", "hi", "p"), &VoxelPhysics::debug_break_check);
	ClassDB::bind_method(D_METHOD("debug_break_body", "id", "p", "vel", "spin"), &VoxelPhysics::debug_break_body);
	ClassDB::bind_method(D_METHOD("debug_show_none"), &VoxelPhysics::debug_show_none);
	ClassDB::bind_method(D_METHOD("debug_fake_gpu", "state"), &VoxelPhysics::debug_fake_gpu);
	ClassDB::bind_method(D_METHOD("get_offered_count"), &VoxelPhysics::get_offered_count);
	ClassDB::bind_method(D_METHOD("debug_piece_cost", "lo", "hi", "axis", "degrees"), &VoxelPhysics::debug_piece_cost);
	ClassDB::bind_method(D_METHOD("is_piece_at", "p"), &VoxelPhysics::is_piece_at);
	ClassDB::bind_method(D_METHOD("walk_box", "pos", "half", "delta", "step", "delta_s"), &VoxelPhysics::walk_box);
	ClassDB::bind_method(D_METHOD("set_write_back", "on"), &VoxelPhysics::set_write_back);
	ClassDB::bind_method(D_METHOD("get_write_back"), &VoxelPhysics::get_write_back);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "write_back"), "set_write_back", "get_write_back");
	ClassDB::bind_method(D_METHOD("get_body_stats"), &VoxelPhysics::get_body_stats);
	ClassDB::bind_method(D_METHOD("get_bodies"), &VoxelPhysics::get_bodies);
}

VoxelPhysics::~VoxelPhysics() {
	// Order: what lives in the Jolt world goes before it.
	bodies_.reset();
	player_.reset();
	terrain_.reset();
	world_.reset();
	far_.reset();
	if (rings_.is_valid() && rings_->ring_set() != nullptr) {
		rings_->ring_set()->set_commit_tracking(false);
	}
}

void VoxelPhysics::create(const Ref<VoxelRings> &rings) {
	bodies_.reset();
	player_.reset();
	terrain_.reset();
	world_.reset();
	rings_ = rings;
	source_ = std::make_unique<RingSource>();
	source_->set = rings.is_valid() ? rings->ring_set() : nullptr;
	far_.reset();
	if (source_->set != nullptr) {
		far_ = std::make_unique<vox::FarSectors>(source_->set->generator(), 1);
		source_->far = far_.get();
	}
	if (source_->set != nullptr) {
		source_->set->set_commit_tracking(true);
	}
	world_ = std::make_unique<vox::PhysicsWorld>();
	terrain_ = std::make_unique<vox::TerrainCollision>(*world_, 2);
	player_ = std::make_unique<vox::PlayerCharacter>(*world_);
	bodies_ = std::make_unique<vox::BodySet>(*world_, 1);
	bodies_->set_breaking(breaking_);
}

void VoxelPhysics::update(Vector3 feet, bool active, float budget_ms) {
	if (!terrain_) {
		return;
	}
	const auto t0 = std::chrono::steady_clock::now();
	if (source_->set != nullptr) {
		committed_.clear();
		source_->set->take_committed(committed_);
		for (const vox::IVec3s &s : committed_) {
			terrain_->invalidate(s);
		}
		// Simulation-region sectors rebuilt for new ops: their collision too.
		if (rings_.is_valid()) {
			source_->sim = rings_->sim_region();
			sim_changed_.clear();
			rings_->take_sim_changed(sim_changed_);
			for (const vox::IVec3s &s : sim_changed_) {
				terrain_->invalidate(s);
			}
		}
		// Far sectors new ops touched: worked out again, and their collision rebuilt.
		if (far_) {
			far_changed_.clear();
			far_->update(source_->set->edits().snapshot(), far_changed_);
			for (const vox::IVec3s &s : far_changed_) {
				terrain_->invalidate(s);
			}
		}
	}
	if (rings_.is_valid() && bodies_) {
		rings_->ring_set()->set_drawn(drawn_.load() || fake_gpu_ >= 0);
		std::vector<std::shared_ptr<const vox::BodyGrid>> offered;
		rings_->ring_set()->offered_grids(offered);
		// The fragments of what falls (core/bodies) after them, unless one of those has no room.
		bodies_->set_drawn(drawn_.load() || fake_gpu_ >= 0);
		if (std::any_of(offered.begin(), offered.end(), [](const auto &g) { return g->gpu.load() == vox::BodyGrid::NO_ROOM; })) {
			bodies_->drop_prepared();
		}
		bodies_->prepared_grids(offered);
		for (const auto &g : offered) {
			if (fake_gpu_ >= 0) {
				g->gpu = uint8_t(fake_gpu_);
			}
		}
		{
			std::lock_guard<std::mutex> lock(offered_mutex_);
			offered_.swap(offered);
		}
		std::vector<std::pair<vox::RingSet::Detached, int>> waiting;
		waiting.swap(specks_);
		for (auto &w : waiting) {
			if (!land_or_wait(w.first, w.second + 1)) {
				specks_.push_back({ std::move(w.first), w.second + 1 });
			}
		}
		take_pieces();
	}
	terrain_->clear_focus();
	if (bodies_) {
		bodies_->add_focus(*terrain_);
	}
	if (active) {
		const double lo[3] = { feet.x - FOCUS_SIDE, feet.y - FOCUS_DOWN, feet.z - FOCUS_SIDE };
		const double hi[3] = { feet.x + FOCUS_SIDE, feet.y + FOCUS_UP, feet.z + FOCUS_SIDE };
		terrain_->add_focus(lo, hi);
	}
	terrain_->update(*source_, double(budget_ms));
	last_update_ms_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

// Pieces the rings let go of: specks (B7) drop straight onto what is under them, written at once; the rest are bodies.
void VoxelPhysics::take_pieces() {
	detached_.clear();
	rings_->take_detached_raw(detached_);
	for (auto &d : detached_) {
		if (write_back_ && d.shape.voxels < vox::BodySet::SPECK_VOXELS) {
			if (!land_or_wait(d, 0)) {
				specks_.push_back({ std::move(d), 0 });
			}
			continue;
		}
		bodies_->add(std::move(d));
	}
	rings_->ring_set()->set_body_room(bodies_->room());
}

bool VoxelPhysics::land_or_wait(vox::RingSet::Detached &d, int waited) {
	const auto t0 = std::chrono::steady_clock::now();
	std::vector<vox::EditOp> ops;
	int32_t dropped = 0;
	const bool known = vox::BodySet::land_speck(d, source_.get(), ops, dropped);
	if (!known && waited < 120) {
		return false;  // a sector under it is not there yet (far sectors wake on a worker)
	}
	if (!known) {
		ops.clear();
		// Two seconds and still nothing under it: it stays where it was cut.
		vox::BodySet::land_speck(d, nullptr, ops, dropped);
	}
	if (!ops.empty() && !rings_->add_ops_raw(ops)) {
		bodies_->add(std::move(d));  // no room for another op: a body after all
		return true;
	}
	specks_landed_++;
	specks_voxels_ += d.shape.voxels;
	speck_ms_last_ = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	return true;
}

void VoxelPhysics::set_breaking(bool on) {
	breaking_ = on;
	if (bodies_) {
		bodies_->set_breaking(on);
		if (!on) {
			bodies_->drop_prepared();
		}
	}
}

void VoxelPhysics::set_body_density(float d) {
	if (bodies_) {
		bodies_->set_density(d);
	}
}

void VoxelPhysics::set_gravity(float g) {
	if (world_) {
		world_->set_gravity(g);
	}
}

void VoxelPhysics::set_max_bodies(int n) {
	if (bodies_) {
		bodies_->set_max_bodies(n);
	}
}

bool VoxelPhysics::is_ready_at(Vector3 feet) const {
	if (!terrain_) {
		return false;
	}
	const double lo[3] = { feet.x - READY_SIDE, feet.y - READY_DOWN, feet.z - READY_SIDE };
	const double hi[3] = { feet.x + READY_SIDE, feet.y + READY_UP, feet.z + READY_SIDE };
	return terrain_->ready(lo, hi);
}

void VoxelPhysics::player_set_position(Vector3 feet) {
	if (player_) {
		const double p[3] = { feet.x, feet.y, feet.z };
		player_->set_position(p);
	}
}

bool VoxelPhysics::player_unstick(float max_up) {
	return player_ && player_->unstick(max_up);
}

bool VoxelPhysics::player_step(float delta, Vector3 wish, bool jump) {
	last_step_ran_ = false;
	if (!player_ || !is_ready_at(get_player_position())) {
		return false;
	}
	const float was_under = player_->submerged();
	float vel0[3];
	player_->velocity(vel0);
	if (water_.is_valid()) {
		player_->set_water_surface(water_->surface_at(get_player_position(), player_->params().height));
	} else {
		player_->set_water_surface(NAN);
	}
	player_->step(delta, wish.x, wish.z, jump);
	// Jumping or falling in (WaterPlan section 16): a splash where the player went in.
	if (water_.is_valid() && was_under < 0.02f && player_->submerged() >= 0.02f && vel0[1] < -3.0f) {
		const Vector3 feet = get_player_position();
		const float r = player_->params().radius;
		const float h = player_->params().height;
		water_->splash(Vector3(feet.x, feet.y + player_->submerged() * h, feet.z), r, -vel0[1], 3.14159f * r * r * h);
	}
	last_step_ran_ = true;
	return true;
}

Vector3 VoxelPhysics::get_player_position() const {
	if (!player_) {
		return Vector3();
	}
	double p[3];
	player_->position(p);
	return Vector3(real_t(p[0]), real_t(p[1]), real_t(p[2]));
}

Vector3 VoxelPhysics::get_player_velocity() const {
	if (!player_) {
		return Vector3();
	}
	float v[3];
	player_->velocity(v);
	return Vector3(v[0], v[1], v[2]);
}

bool VoxelPhysics::is_player_on_ground() const {
	return player_ && player_->on_ground();
}

void VoxelPhysics::step_bodies(float delta) {
	if (bodies_ && terrain_) {
		// The ground let go of them in this frame's update: drawn as bodies from this frame on, or they blink.
		if (rings_.is_valid() && rings_->ring_set() && source_) {
			take_pieces();
		}
		// Settled bodies go back into the world (IslandPlan step 5) while the rings take them.
		Ref<VoxelRings> rings = rings_;
		vox::BodySet::WriteBack write;
		if (rings.is_valid() && write_back_) {
			write = [rings](const std::vector<vox::EditOp> &ops) { return rings->add_ops_raw(ops); };
		}
		// Buoyancy (WaterPlan section 14): the water layer's surface, read on this thread.
		VoxelWater *water = water_.is_valid() ? water_.ptr() : nullptr;
		if (water) {
			bodies_->set_water([water](double x, double z, double lo, double hi, float vel[2]) { return water->surface_between(x, z, lo, hi, vel); });
		} else {
			bodies_->set_water(vox::BodySet::WaterSurface());
		}
		vox::BodySet::Shown shown;
		if (write) {
			shown = [rings]() { return rings->edits_shown(); };
		}
		bodies_->update(*terrain_, delta, write, shown);
		// Bodies that hit the water this update splash it (WaterPlan section 16).
		splash_buf_.clear();
		bodies_->take_splashes(splash_buf_);
		if (water) {
			for (const vox::BodySet::Splash &s : splash_buf_) {
				const double at[3] = { s.x, s.y, s.z };
				water->splash_grid(at, s.radius, s.speed, s.volume);
			}
		}
	}
}

// Pieces found that were still to be sent to the renderer: these rings are being left, so they fall now.
void VoxelPhysics::take_offered() {
	rings_->ring_set()->set_drawn(false);
	detached_.clear();
	rings_->ring_set()->take_far_islands(detached_);
	for (auto &d : detached_) {
		if (write_back_ && d.shape.voxels < vox::BodySet::SPECK_VOXELS) {
			specks_.push_back({ std::move(d), 0 });
		} else {
			bodies_->add(std::move(d));
		}
	}
	detached_.clear();
}

int VoxelPhysics::take_bodies_from(const Ref<VoxelPhysics> &old) {
	if (old.is_null() || !old->bodies_ || !bodies_ || rings_.is_null() || old->rings_.is_null()) {
		return 0;
	}
	old->take_offered();
	std::vector<vox::BodySet::Carried> all;
	old->bodies_->take_all(all);
	const vox::PlanetFace from = vox::planet_chart(old->rings_->planet_chart_q()), to = vox::planet_chart(rings_->planet_chart_q());
	int n = 0;
	for (vox::BodySet::Carried &c : all) {
		if (vox::planet_remap_pose(from, to, c.pose, c.vel, c.spin)) {
			bodies_->add(std::move(c));
			n++;
			continue;
		}
		// Past the new grid's reach: it stays where it is.
		std::vector<vox::EditOp> ops;
		vox::BodySet::write_carried(c, ops);
		if (!old->rings_->add_ops_leaving(ops)) {
			left_lost_++;
			left_lost_voxels_ += c.grid->voxels;
		}
	}
	// Specks still waiting for the ground under them stay where they were cut.
	for (auto &s : old->specks_) {
		std::vector<vox::EditOp> ops;
		int32_t dropped = 0;
		vox::BodySet::land_speck(s.first, nullptr, ops, dropped);
		if (!old->rings_->add_ops_leaving(ops)) {
			left_lost_++;
			left_lost_voxels_ += s.first.shape.voxels;
		}
	}
	old->specks_.clear();
	return n;
}

namespace {
// What is solid in the box [a, b), as if cut loose (probes).
vox::Island box_island(const int32_t a[3], const int32_t b[3], const vox::BrickValues &values) {
	vox::Island is;
	for (int k = 0; k < 3; ++k) {
		is.lo[k] = a[k];
		is.hi[k] = b[k];
	}
	is.words_per_row = uint32_t((b[0] - a[0] + 63) / 64);
	is.bits.assign(size_t(b[1] - a[1]) * size_t(b[2] - a[2]) * is.words_per_row, 0);
	std::vector<vox::Value> dense(vox::BRICK_VOXELS);
	for (int32_t bz = a[2] >> 4; bz <= (b[2] - 1) >> 4; ++bz) {
		for (int32_t by = a[1] >> 4; by <= (b[1] - 1) >> 4; ++by) {
			for (int32_t bx = a[0] >> 4; bx <= (b[0] - 1) >> 4; ++bx) {
				values(bx, by, bz, dense.data());
				for (int i = 0; i < vox::BRICK_VOXELS; ++i) {
					const int32_t x = bx * 16 + (i & 15), y = by * 16 + ((i >> 4) & 15), z = bz * 16 + (i >> 8);
					if (dense[i] != 0 && x >= a[0] && y >= a[1] && z >= a[2] && x < b[0] && y < b[1] && z < b[2]) {
						is.set(x, y, z);
					}
				}
			}
		}
	}
	is.voxels = 0;
	for (const uint64_t w : is.bits) {
		is.voxels += uint32_t(std::popcount(w));
	}
	return is;
}
} // namespace

bool VoxelPhysics::debug_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees, vox::ObjectView &o) const {
	if (rings_.is_null()) {
		return false;
	}
	const std::shared_ptr<const vox::EditList> ops = rings_->ring_set()->edits().snapshot();
	const int32_t a[3] = { lo.x, lo.y, lo.z }, b[3] = { hi.x, hi.y, hi.z };
	const vox::BrickValues values = [&](int32_t bx, int32_t by, int32_t bz, vox::Value *dense) {
		vox::generate_brick_values(rings_->ring_set()->generator(), ops.get(), bx, by, bz, dense);
	};
	o.grid = vox::make_body_grid(box_island(a, b, values), values);
	o.id = 0x80000000u + o.grid->id;
	const Quaternion q(axis.normalized(), float(Math::deg_to_rad(degrees)));
	const float rot[4] = { float(q.x), float(q.y), float(q.z), float(q.w) };
	// Turned about its middle.
	const Vector3 half = Vector3(hi - lo) * (0.5f * vox::VOXEL_SIZE_M);
	const Vector3 pos = Vector3(lo) * vox::VOXEL_SIZE_M + offset + half - q.xform(half);
	for (int k = 0; k < 4; ++k) {
		o.pose.rot[k] = rot[k];
	}
	for (int k = 0; k < 3; ++k) {
		o.pose.pos[k] = degrees == 0.0 && offset == Vector3() ? double(a[k]) * double(vox::VOXEL_SIZE_M) : double(pos[k]);
	}
	o.prev = o.pose;
	return true;
}

int64_t VoxelPhysics::debug_show_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees) {
	vox::ObjectView o;
	if (!debug_piece(lo, hi, offset, axis, degrees, o)) {
		return 0;
	}
	const int64_t uints = int64_t(o.grid->gpu_uints());
	std::lock_guard<std::mutex> lock(offered_mutex_);
	shown_.push_back(std::move(o));
	return uints;
}

int64_t VoxelPhysics::debug_drop_piece(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees) {
	vox::ObjectView o;
	if (!bodies_ || !debug_piece(lo, hi, offset, axis, degrees, o)) {
		return 0;
	}
	vox::BodySet::Carried c;
	c.grid = o.grid;
	c.pose = o.pose;
	c.density = o.grid->density;
	bodies_->add(std::move(c));
	return int64_t(o.grid->voxels);
}

Array VoxelPhysics::debug_contacts() {
	if (!bodies_) {
		return Array();
	}
	const vox::BodySet::Contacts a = bodies_->debug_contacts(false), b = bodies_->debug_contacts(true);
	return Array::make(a.ms, b.ms, a.hits, a.hits == b.hits && a.deepest == b.deepest && a.which == b.which);
}

void VoxelPhysics::debug_record_impacts(bool on) {
	if (bodies_) {
		bodies_->record_impacts(on);
	}
}

Array VoxelPhysics::debug_take_impacts() {
	Array out;
	std::vector<vox::BodySet::Impact> all;
	if (bodies_) {
		bodies_->take_impacts(all);
	}
	for (const vox::BodySet::Impact &m : all) {
		Dictionary d;
		d["id"] = int64_t(m.id);
		d["step"] = int64_t(m.step);
		d["mass"] = m.mass;
		d["had"] = m.had;
		d["lost"] = m.lost;
		d["dv"] = m.dv;
		d["dspin"] = m.dspin;
		d["closing"] = m.closing;
		d["contacts"] = m.contacts;
		d["vel"] = Vector3(m.vel[0], m.vel[1], m.vel[2]);
		d["spin"] = Vector3(m.spin[0], m.spin[1], m.spin[2]);
		d["at"] = Vector3(m.at[0], m.at[1], m.at[2]);
		d["lo"] = Vector3(m.lo[0], m.lo[1], m.lo[2]);
		d["hi"] = Vector3(m.hi[0], m.hi[1], m.hi[2]);
		out.push_back(d);
	}
	return out;
}

namespace {
vox::BreakPattern pattern_of(const Dictionary &p) {
	vox::BreakPattern b;
	b.chunks = int(p.get("chunks", b.chunks));
	b.most = int(p.get("most", b.most));
	b.salt = uint32_t(int64_t(p.get("salt", 1)));
	const Vector3 at = p.get("at", Vector3());
	for (int k = 0; k < 3; ++k) {
		b.at[k] = float(at[k]);
	}
	return b;
}
Vector3 at_pose(const vox::BodyPose &o, const double v[3]) {
	return Vector3(o.pos[0], o.pos[1], o.pos[2]) + Quaternion(o.rot[0], o.rot[1], o.rot[2], o.rot[3]).xform(Vector3(v[0], v[1], v[2]) * vox::VOXEL_SIZE_M);
}
} // namespace

Array VoxelPhysics::debug_show_broken(Vector3i lo, Vector3i hi, Vector3 offset, Vector3 axis, double degrees, Dictionary p, double gap) {
	Array out;
	vox::ObjectView o;
	if (!debug_piece(lo, hi, offset, axis, degrees, o)) {
		return out;
	}
	std::vector<vox::Fragment> parts;
	double ms = 1e9;
	for (int i = 0; i < 3; ++i) {
		parts.clear();
		const auto t0 = std::chrono::steady_clock::now();
		vox::break_grid(*o.grid, pattern_of(p), parts);
		ms = std::min(ms, std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count());
	}
	out.push_back(ms);
	const double half[3] = { o.grid->dims[0] * 0.5, o.grid->dims[1] * 0.5, o.grid->dims[2] * 0.5 };
	std::lock_guard<std::mutex> lock(offered_mutex_);
	for (const vox::Fragment &f : parts) {
		vox::ObjectView v;
		v.grid = f.grid;
		v.id = 0x80000000u + f.grid->id;
		v.pose = o.pose;
		const double at[3] = { double(f.lo[0]), double(f.lo[1]), double(f.lo[2]) };
		const Vector3 c = at_pose(o.pose, at) + (at_pose(o.pose, f.mid) - at_pose(o.pose, half)) * gap;
		for (int k = 0; k < 3; ++k) {
			v.pose.pos[k] = c[k];
		}
		v.prev = v.pose;
		shown_.push_back(v);
		out.push_back(int64_t(f.grid->voxels));
	}
	return out;
}

Dictionary VoxelPhysics::debug_break_check(Vector3i lo, Vector3i hi, Dictionary p) const {
	Dictionary d;
	vox::ObjectView o;
	if (!debug_piece(lo, hi, Vector3(), Vector3(0, 1, 0), 0.0, o)) {
		return d;
	}
	const vox::BodyGrid &g = *o.grid;
	const vox::BreakPattern pattern = pattern_of(p);
	std::vector<vox::Fragment> parts, again;
	double ms = 1e9;
	for (int i = 0; i < 3; ++i) {
		again.swap(parts);
		parts.clear();
		const auto t0 = std::chrono::steady_clock::now();
		vox::break_grid(g, pattern, parts);
		ms = std::min(ms, std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count());
	}
	bool same = again.size() == parts.size();
	const size_t nx = size_t(g.dims[0]), ny = size_t(g.dims[1]), nz = size_t(g.dims[2]);
	std::vector<uint8_t> seen(nx * ny * nz, 0);
	int64_t wrong = 0, twice = 0, all = 0, pieces = 0, least = INT64_MAX, most = 0, uints = 0;
	double mass_off = 0.0, mid_off = 0.0;
	for (size_t i = 0; i < parts.size(); ++i) {
		const vox::Fragment &f = parts[i];
		const int32_t *dm = f.grid->dims;
		same = same && again[i].grid->delta->gpu == f.grid->delta->gpu;
		std::vector<uint8_t> in(size_t(dm[0]) * size_t(dm[1]) * size_t(dm[2]), 0);
		int64_t n = 0;
		double mass = 0.0, mid[3] = {};
		bool tight[6] = {};
		for (int32_t z = 0; z < dm[2]; ++z) {
			for (int32_t y = 0; y < dm[1]; ++y) {
				for (int32_t x = 0; x < dm[0]; ++x) {
					vox::Value v = 0, w = 0;
					if (!f.grid->get(x, y, z, v)) {
						continue;
					}
					const int32_t q[3] = { x + f.lo[0], y + f.lo[1], z + f.lo[2] };
					if (q[0] < 0 || q[1] < 0 || q[2] < 0 || q[0] >= g.dims[0] || q[1] >= g.dims[1] || q[2] >= g.dims[2]) {
						wrong++;
						continue;
					}
					wrong += !g.get(q[0], q[1], q[2], w) || v != w ? 1 : 0;
					uint8_t &s = seen[(size_t(q[2]) * ny + size_t(q[1])) * nx + size_t(q[0])];
					twice += s;
					s = 1;
					n++;
					in[(size_t(z) * size_t(dm[1]) + size_t(y)) * size_t(dm[0]) + size_t(x)] = 1;
					const double m = double(vox::material_density(vox::value_material(v)));
					mass += m;
					const int32_t at[3] = { x, y, z };
					for (int k = 0; k < 3; ++k) {
						mid[k] += m * (q[k] + 0.5);
						tight[k * 2] = tight[k * 2] || at[k] == 0;
						tight[k * 2 + 1] = tight[k * 2 + 1] || at[k] == dm[k] - 1;
					}
				}
			}
		}
		wrong += n != int64_t(f.grid->voxels) || std::find(tight, tight + 6, false) != tight + 6 ? 1 : 0;
		mass_off = std::max(mass_off, std::abs(mass / double(n) - double(f.grid->density)) / double(f.grid->density));
		for (int k = 0; k < 3; ++k) {
			mid_off = std::max(mid_off, std::abs(mid[k] / mass - f.mid[k]));
		}
		// How many pieces it is in.
		std::vector<size_t> stack;
		const size_t step[3] = { 1, size_t(dm[0]), size_t(dm[0]) * size_t(dm[1]) };
		for (size_t c = 0; c < in.size(); ++c) {
			if (!in[c]) {
				continue;
			}
			pieces++;
			in[c] = 0;
			stack.push_back(c);
			while (!stack.empty()) {
				const size_t a = stack.back();
				stack.pop_back();
				const int32_t at[3] = { int32_t(a % step[1]), int32_t(a / step[1] % size_t(dm[1])), int32_t(a / step[2]) };
				for (int k = 0; k < 3; ++k) {
					if (at[k] > 0 && in[a - step[k]]) {
						in[a - step[k]] = 0;
						stack.push_back(a - step[k]);
					}
					if (at[k] < dm[k] - 1 && in[a + step[k]]) {
						in[a + step[k]] = 0;
						stack.push_back(a + step[k]);
					}
				}
			}
		}
		const auto read = vox::body_grid_from_bricks(f.grid->dims, f.grid->shift, std::vector<uint32_t>(f.grid->delta->gpu));
		same = same && read && read->voxels == f.grid->voxels && std::abs(read->density - f.grid->density) < 0.01f;
		vox::PlanetSave save, back;
		std::vector<vox::PlanetEdit> none;
		save.bodies.emplace_back();
		save.bodies[0].body.grid = f.grid;
		const std::vector<uint8_t> bytes = vox::planet_save_bytes(save, {}, {});
		same = same && f.grid->breaks == 1 && vox::planet_save_read(bytes.data(), bytes.size(), back, none) && back.bodies.size() == 1 && back.bodies[0].body.grid->breaks == 1;
		all += n;
		least = std::min(least, n);
		most = std::max(most, n);
		uints += int64_t(f.grid->gpu_uints());
	}
	d["ms"] = ms;
	d["voxels"] = int64_t(g.voxels);
	d["parts"] = int64_t(parts.size());
	d["pieces"] = pieces;  // the fragments, if each hangs together
	d["wrong"] = wrong + twice + std::abs(all - int64_t(g.voxels));
	d["least"] = least;
	d["most"] = most;
	d["mass_off"] = mass_off;
	d["mid_off"] = mid_off;
	d["same"] = same;  // broken again the same way, and each read back as a save holds it
	d["uints"] = uints;
	d["was_uints"] = int64_t(g.gpu_uints());
	return d;
}

Dictionary VoxelPhysics::debug_break_body(int64_t id, Dictionary p, Vector3 vel, Vector3 spin) {
	Dictionary d;
	vox::BodySet::Carried c;
	double com[3];
	if (!bodies_ || !bodies_->take_one(uint32_t(id), c, com)) {
		return d;
	}
	std::vector<vox::Fragment> parts;
	const auto t0 = std::chrono::steady_clock::now();
	vox::break_grid(*c.grid, pattern_of(p), parts);
	d["ms"] = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	d["parts"] = int64_t(parts.size());
	d["had"] = int64_t(c.grid->voxels);
	int64_t n = 0;
	for (const vox::Fragment &f : parts) {
		n += f.grid->voxels;
		vox::BodySet::Carried e;
		e.grid = f.grid;
		e.density = f.grid->density;
		e.pose = c.pose;
		const double at[3] = { double(f.lo[0]), double(f.lo[1]), double(f.lo[2]) };
		const Vector3 pos = at_pose(c.pose, at), v = vel + spin.cross(at_pose(c.pose, f.mid) - Vector3(com[0], com[1], com[2]));
		for (int k = 0; k < 3; ++k) {
			e.pose.pos[k] = pos[k];
			e.vel[k] = v[k];
			e.spin[k] = spin[k];
		}
		bodies_->add(std::move(e));
	}
	d["voxels"] = n;
	return d;
}

void VoxelPhysics::debug_show_none() {
	std::lock_guard<std::mutex> lock(offered_mutex_);
	shown_.clear();
}

void VoxelPhysics::objects_snapshot(std::vector<vox::ObjectView> &out) const {
	if (bodies_) {
		bodies_->snapshot(out);
	}
	std::lock_guard<std::mutex> lock(offered_mutex_);
	out.insert(out.end(), shown_.begin(), shown_.end());
}

Dictionary VoxelPhysics::debug_piece_cost(Vector3i lo, Vector3i hi, Vector3 axis, double degrees) const {
	Dictionary d;
	if (rings_.is_null()) {
		return d;
	}
	using Clock = std::chrono::steady_clock;
	auto ms_since = [](Clock::time_point t) { return std::chrono::duration<double, std::milli>(Clock::now() - t).count(); };
	const std::shared_ptr<const vox::EditList> ops = rings_->ring_set()->edits().snapshot();
	const int32_t a[3] = { lo.x, lo.y, lo.z }, b[3] = { hi.x, hi.y, hi.z };
	const vox::BrickValues values = [&](int32_t bx, int32_t by, int32_t bz, vox::Value *dense) {
		vox::generate_brick_values(rings_->ring_set()->generator(), ops.get(), bx, by, bz, dense);
	};
	const vox::Island is = box_island(a, b, values);
	std::vector<vox::Value> dense(vox::BRICK_VOXELS);
	auto t = Clock::now();
	vox::EditOp carve;
	const std::shared_ptr<const vox::BodyGrid> g = vox::make_body_grid(is, values, &carve);
	d["carve_ms"] = ms_since(t);  // with the grid, its values generated
	d["carve_uints"] = int64_t(carve.piece_uints());
	// The grid holds what the world does.
	int64_t wrong = 0;
	for (int32_t bz = a[2] >> 4; bz <= (b[2] - 1) >> 4; ++bz) {
		for (int32_t by = a[1] >> 4; by <= (b[1] - 1) >> 4; ++by) {
			for (int32_t bx = a[0] >> 4; bx <= (b[0] - 1) >> 4; ++bx) {
				values(bx, by, bz, dense.data());
				for (int i = 0; i < vox::BRICK_VOXELS; ++i) {
					const int32_t x = bx * 16 + (i & 15) - a[0], y = by * 16 + ((i >> 4) & 15) - a[1], z = bz * 16 + (i >> 8) - a[2];
					if (x >= 0 && y >= 0 && z >= 0 && x < g->dims[0] && y < g->dims[1] && z < g->dims[2]) {
						vox::Value v = 0;
						wrong += (g->get(x, y, z, v) ? v : 0) != dense[i] ? 1 : 0;
					}
				}
			}
		}
	}
	d["grid_wrong"] = wrong;
	// As a save holds it, and as older saves do: read back, the same piece both ways. A cut or altered file: refused, not read past its end.
	auto alike = [&g](const std::shared_ptr<const vox::BodyGrid> &h) {
		bool same = h && h->voxels == g->voxels && std::abs(h->density - g->density) < 0.01f && std::equal(h->dims, h->dims + 3, g->dims);
		for (int32_t z = 0; same && z < g->dims[2]; ++z) {
			for (int32_t y = 0; y < g->dims[1]; ++y) {
				for (int32_t x = 0; x < g->dims[0]; ++x) {
					vox::Value v = 0, w = 0;
					const bool in = g->get(x, y, z, v);
					same = same && in == h->get(x, y, z, w) && (!in || v == w);
				}
			}
		}
		return same;
	};
	t = Clock::now();
	const auto bricks = vox::body_grid_from_bricks(g->dims, g->shift, std::vector<uint32_t>(g->delta->gpu));
	d["save_read_ms"] = ms_since(t);
	std::vector<uint64_t> bits;
	std::vector<vox::Value> flat;
	vox::body_grid_flat(*g, bits, flat);
	bool same = alike(bricks) && bits == is.bits && alike(vox::body_grid_from_flat(g->dims, std::move(bits), flat));
	std::vector<uint32_t> bad(g->delta->gpu.begin(), g->delta->gpu.end() - 1);
	same = same && (g->delta->gpu.size() == 8 + 6 * size_t(g->delta->bricks()) || !vox::body_grid_from_bricks(g->dims, g->shift, std::move(bad)));
	// A voxel outside the box it says: refused too (this box is the cut's, its last layers may be empty).
	int32_t small[3] = { g->dims[0], g->dims[1], g->dims[2] };
	bool in_last = false;
	while (!in_last && --small[0] > 0) {
		for (int32_t z = 0; z < g->dims[2] && !in_last; ++z) {
			for (int32_t y = 0; y < g->dims[1] && !in_last; ++y) {
				vox::Value v = 0;
				in_last = g->get(small[0], y, z, v);
			}
		}
	}
	same = same && (small[0] < 1 || !vox::body_grid_from_bricks(small, g->shift, std::vector<uint32_t>(g->delta->gpu)));
	d["save_same"] = same;
	vox::BodySet::Carried c;
	c.grid = g;
	const Quaternion q(axis.normalized(), float(Math::deg_to_rad(degrees)));
	const float rot[4] = { float(q.x), float(q.y), float(q.z), float(q.w) };
	for (int k = 0; k < 4; ++k) {
		c.pose.rot[k] = rot[k];
	}
	for (int k = 0; k < 3; ++k) {
		c.pose.pos[k] = double(a[k]) * double(vox::VOXEL_SIZE_M);
	}
	std::vector<vox::EditOp> fill;
	t = Clock::now();
	vox::BodySet::write_carried(c, fill);
	d["settle_ms"] = ms_since(t);
	d["settle_uints"] = fill.empty() ? int64_t(0) : int64_t(fill[0].piece_uints());
	int64_t n = 0;
	uint32_t words[vox::BRICK_VOXELS / 32];
	for (uint32_t i = 0; !fill.empty() && i < fill[0].delta->bricks(); ++i) {
		fill[0].delta->brick_bits(i, words);
		for (const uint32_t w : words) {
			n += std::popcount(w);
		}
	}
	d["ops"] = int64_t(fill.size());
	d["voxels"] = int64_t(g->voxels);
	d["settle_voxels"] = n;
	d["pool_uints"] = int64_t(g->gpu_uints());
	return d;
}

void VoxelPhysics::copy_bodies(std::vector<vox::SavedBody> &out, std::vector<vox::PlanetEdit> &specks) const {
	if (!bodies_ || rings_.is_null()) {
		return;
	}
	const float *q = rings_->planet_chart_q();
	std::vector<vox::BodySet::Carried> all;
	bodies_->copy_all(all);
	for (vox::BodySet::Carried &c : all) {
		vox::SavedBody b;
		std::copy(q, q + 4, b.chart);
		b.body = std::move(c);
		out.push_back(std::move(b));
	}
	// Those cut loose but still in the world (waiting for the renderer or for room): saved as out of it and falling, or
	// they would hang after loading.
	std::vector<std::pair<const vox::RingSet::Detached *, const vox::EditOp *>> still;
	rings_->ring_set()->waiting_pieces(still);
	for (const auto &[piece, carve] : still) {
		vox::SavedBody b;
		std::copy(q, q + 4, b.chart);
		b.body.grid = piece->grid;
		b.body.density = piece->grid->density;
		for (int k = 0; k < 3; ++k) {
			b.body.pose.pos[k] = double(piece->shape.lo[k]) * double(vox::VOXEL_SIZE_M);
		}
		out.push_back(std::move(b));
		specks.push_back(vox::planet_piece_edit(*carve, q));
	}
	for (const auto &s : specks_) {
		std::vector<vox::EditOp> ops;
		int32_t dropped = 0;
		vox::BodySet::land_speck(s.first, nullptr, ops, dropped);
		for (const vox::EditOp &op : ops) {
			specks.push_back(vox::planet_piece_edit(op, q));
		}
	}
}

int VoxelPhysics::add_saved(const std::vector<vox::SavedBody> &saved) {
	if (!bodies_ || rings_.is_null()) {
		return 0;
	}
	const vox::PlanetFace to = vox::planet_chart(rings_->planet_chart_q());
	int n = 0;
	for (const vox::SavedBody &b : saved) {
		vox::BodySet::Carried c = b.body;
		if (std::equal(b.chart, b.chart + 4, rings_->planet_chart_q()) || vox::planet_remap_pose(vox::planet_chart(b.chart), to, c.pose, c.vel, c.spin)) {
			bodies_->add(std::move(c));
			n++;
		} else {
			left_lost_++;
			left_lost_voxels_ += b.body.grid->voxels;
		}
	}
	return n;
}

int VoxelPhysics::write_bodies() {
	if (!bodies_ || rings_.is_null()) {
		return 0;
	}
	take_offered();
	const int n = bodies_->stats().bodies;
	// One by one: a big one the log has no room for does not take the others with it.
	std::vector<vox::BodySet::Carried> all;
	bodies_->take_all(all);
	auto put = [this](const std::vector<vox::EditOp> &ops, uint32_t voxels) {
		if (!rings_->add_ops_leaving(ops)) {
			left_lost_++;
			left_lost_voxels_ += voxels;
		}
	};
	for (const vox::BodySet::Carried &c : all) {
		std::vector<vox::EditOp> ops;
		vox::BodySet::write_carried(c, ops);
		put(ops, c.grid->voxels);
	}
	for (auto &s : specks_) {
		std::vector<vox::EditOp> ops;
		int32_t dropped = 0;
		vox::BodySet::land_speck(s.first, nullptr, ops, dropped);
		put(ops, s.first.shape.voxels);
	}
	specks_.clear();
	return n;
}

Dictionary VoxelPhysics::walk_box(Vector3 pos, Vector3 half, Vector3 delta, float step, float delta_s) {
	if (rings_.is_null()) {
		return Dictionary();
	}
	if (!bodies_) {
		return rings_->move_box(pos, half, delta, step);
	}
	const double vs = vox::VOXEL_SIZE_M;
	constexpr double REACH_M = 1.0;
	Vector3 carry;
	vox::BodyPose now;
	if (stand_ && bodies_->pose_of(stand_id_, now)) {
		// Where the point of the body under its feet has gone since.
		const Vector3 feet(pos.x * vs, (pos.y - half.y) * vs, pos.z * vs);
		const auto quat = [](const vox::BodyPose &p) { return Quaternion(p.rot[0], p.rot[1], p.rot[2], p.rot[3]); };
		const Vector3 from(stand_pose_.pos[0], stand_pose_.pos[1], stand_pose_.pos[2]), to(now.pos[0], now.pos[1], now.pos[2]);
		carry = (to - from) + quat(now).xform(quat(stand_pose_).xform_inv(feet - from)) - (feet - from);
		carry = carry.length() < REACH_M ? carry / vs : Vector3();
	}
	double lo[3], hi[3];
	for (int k = 0; k < 3; ++k) {
		const double r = (half[k] + std::abs(delta[k]) + std::abs(carry[k]) + step) * vs + 0.6;
		lo[k] = pos[k] * vs - r;
		hi[k] = pos[k] * vs + r;
	}
	near_.clear();
	bodies_->near(lo, hi, near_);
	constexpr double FORCE_N = 600.0;  // a hard shove
	constexpr double LIGHT_KG = 75.0;  // what that slides along the ground (friction 0.8)
	constexpr float SHOVE_S = 0.4f;
	for (vox::BodySet::Near &n : near_) {
		// A light one is shoved along, not climbed, unless it does not budge.
		n.climb = n.mass > LIGHT_KG || (n.id == shove_id_ && shove_s_ > SHOVE_S);
		if (n.id == shove_id_ && n.speed > 0.2) {
			shove_s_ = 0.0f;
		}
	}
	VoxelRings::WalkContact c;
	const Dictionary out = rings_->walk_box(pos, half, delta, step, carry, &near_, &c);
	stand_ = false;
	if (out.is_empty() || bool(out["unknown"])) {
		return out;
	}
	stand_ = c.standing && bodies_->pose_of(c.stand_id, stand_pose_);
	stand_id_ = c.stand_id;
	if (c.blocked && delta_s > 0.0f) {
		const double len = std::hypot(double(delta.x), double(delta.z));
		if (len > 1e-6) {
			const double impulse[2] = { delta.x / len * FORCE_N * delta_s, delta.z / len * FORCE_N * delta_s };
			bodies_->push(c.block_id, c.at, impulse, 1.5);
			shove_s_ = c.block_id == shove_id_ ? shove_s_ + delta_s : 0.0f;
			shove_id_ = c.block_id;
		}
	}
	const Vector3 p = out["position"];
	const double centre[3] = { p.x * vs, p.y * vs, p.z * vs }, h[3] = { half.x * vs, half.y * vs, half.z * vs };
	bodies_->set_walker(centre, h);
	return out;
}

bool VoxelPhysics::is_piece_at(Vector3 p) const {
	if (!bodies_ || rings_.is_null()) {
		return false;
	}
	const Vector3 g = rings_->world_to_grid_v(p);
	const double m[3] = { g.x * double(vox::VOXEL_SIZE_M), g.y * double(vox::VOXEL_SIZE_M), g.z * double(vox::VOXEL_SIZE_M) };
	std::vector<vox::BodySet::Near> near;
	bodies_->near(m, m, near);
	for (const vox::BodySet::Near &n : near) {
		if (n.solid(m)) {
			return true;
		}
	}
	return false;
}

Dictionary VoxelPhysics::get_body_stats() const {
	Dictionary d;
	if (!bodies_) {
		return d;
	}
	const vox::BodySet::Stats s = bodies_->stats();
	d["bodies"] = s.bodies;
	d["live"] = s.live;
	d["awake"] = s.awake;
	d["added_total"] = int64_t(s.added_total);
	d["dropped_total"] = int64_t(s.dropped_total);
	// Voxels gone for good, and pieces waiting for room in the edit log (Docs/Handoff-BigPieces.md step 1).
	d["lost_total"] = int64_t(s.dropped_total + left_lost_);
	d["lost_voxels"] = int64_t(s.dropped_voxels + left_lost_voxels_);
	d["refused_write"] = int64_t(s.refused_total);
	d["refused_write_waiting"] = s.refused_waiting;
	d["pool_uints"] = int64_t(vox::OBJECT_POOL_UINTS);
	d["evicted_total"] = int64_t(s.evicted_total);
	d["specks_landed"] = int64_t(specks_landed_);
	d["specks_voxels"] = int64_t(specks_voxels_);
	d["speck_ms_last"] = speck_ms_last_;
	d["boxes_last"] = s.boxes_last;
	d["shape_ms_last"] = s.shape_ms_last;
	d["hulls_total"] = int64_t(s.hulls_total);
	d["broken_total"] = int64_t(s.broken_total);
	d["fragments_total"] = int64_t(s.fragments_total);
	d["broken_late"] = int64_t(s.broken_late);
	d["unbroken_unready"] = int64_t(s.unbroken_unready);
	d["unbroken_room"] = int64_t(s.unbroken_room);
	d["unbroken_pool"] = int64_t(s.unbroken_pool);
	d["preparing"] = s.preparing;
	d["break_ms_last"] = s.break_ms_last;
	d["swap_ms_last"] = s.swap_ms_last;
	d["start_ms_last"] = s.start_ms_last;
	d["step_ms_last"] = s.step_ms_last;
	d["full_steps"] = int64_t(world_ ? world_->full_steps() : 0);
	d["settled_total"] = int64_t(s.settled_total);
	d["settled_voxels_last"] = int64_t(s.settled_voxels_last);
	d["settle_ms_last"] = s.settle_ms_last;
	d["in_water"] = s.in_water;
	d["splashes_total"] = int64_t(s.splashes_total);
	d["water_ms_last"] = s.water_ms_last;
	return d;
}

Array VoxelPhysics::get_bodies() const {
	Array out;
	if (!bodies_) {
		return out;
	}
	std::vector<vox::ObjectView> v;
	bodies_->snapshot(v);
	for (const vox::ObjectView &o : v) {
		Dictionary e;
		e["id"] = int64_t(o.id);
		e["position"] = Vector3(real_t(o.pose.pos[0]), real_t(o.pose.pos[1]), real_t(o.pose.pos[2]));
		if (rings_.is_valid()) {
			// The middle of its grid in the world (on the planet its position is in the rings' grid).
			const Quaternion q(o.pose.rot[0], o.pose.rot[1], o.pose.rot[2], o.pose.rot[3]);
			const Vector3 mid = Vector3(e["position"]) + q.xform(Vector3(o.grid->dims[0], o.grid->dims[1], o.grid->dims[2]) * (0.5f * vox::VOXEL_SIZE_M));
			e["centre"] = rings_->grid_to_world(mid.x / vox::VOXEL_SIZE_M, mid.y / vox::VOXEL_SIZE_M, mid.z / vox::VOXEL_SIZE_M);
		}
		e["rotation"] = Quaternion(o.pose.rot[0], o.pose.rot[1], o.pose.rot[2], o.pose.rot[3]);
		e["size"] = Vector3i(o.grid->dims[0], o.grid->dims[1], o.grid->dims[2]);
		e["voxels"] = int64_t(o.grid->voxels);
		if (o.grid->mid[0] > 0.f) {
			const double mid[3] = { o.grid->mid[0], o.grid->mid[1], o.grid->mid[2] };
			e["mass_middle"] = at_pose(o.pose, mid);  // a fragment's: a wedge is not at the middle of its box
		}
		e["breaks"] = int(o.grid->breaks);  // times it was broken off a bigger piece
		e["gpu_uints"] = int64_t(o.grid->gpu_uints());  // what the objects pass's pool must hold of it
		out.push_back(e);
	}
	return out;
}

void VoxelPhysics::set_box_order(int order) {
	if (terrain_) {
		terrain_->set_box_order(order == 1 ? vox::BoxOrder::XYZ : vox::BoxOrder::XZY);
	}
}

Dictionary VoxelPhysics::get_frame_stats() const {
	Dictionary d;
	if (!terrain_) {
		return d;
	}
	const vox::TerrainCollision::Stats s = terrain_->stats();
	d["sectors"] = s.sectors;
	d["bodies"] = s.bodies;
	d["building"] = s.building;
	d["waiting"] = s.waiting;
	d["built_total"] = int64_t(s.built_total);
	d["boxes_total"] = int64_t(s.boxes_total);
	d["boxes_live"] = s.boxes_live;
	d["build_ms_total"] = s.build_ms_total;
	d["snapshot_ms_last"] = s.snapshot_ms_last;
	d["update_ms_last"] = last_update_ms_;
	d["player_step_ms"] = player_ ? player_->last_step_ms() : 0.0;
	d["player_step_ran"] = last_step_ran_;
	d["penetration"] = player_ ? player_->penetration() : 0.0f;
	if (far_) {
		const vox::FarSectors::Stats f = far_->stats();
		d["far_cached"] = int64_t(f.cached);
		d["far_queued"] = int64_t(f.queued);
		d["far_generated_total"] = int64_t(f.generated_total);
		d["far_gen_ms_last"] = f.gen_ms_last;
	}
	return d;
}

} // namespace godot
