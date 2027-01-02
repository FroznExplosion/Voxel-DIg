#include "godot/voxel_rocks.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

using namespace godot;

namespace {
double ms_from(std::chrono::steady_clock::time_point t) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count();
}
// A body's pose: from its own metres to the rocks' frame.
Transform3D of(const vox::BodyPose &p) {
	return Transform3D(Basis(Quaternion(p.rot[0], p.rot[1], p.rot[2], p.rot[3]).normalized()), Vector3(float(p.pos[0]), float(p.pos[1]), float(p.pos[2])));
}
} // namespace

void VoxelRocks::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_rock", "key", "seed", "radius", "at", "velocity", "spin"), &VoxelRocks::add_rock);
	ClassDB::bind_method(D_METHOD("has", "key"), &VoxelRocks::has);
	ClassDB::bind_method(D_METHOD("keep_near", "p", "far"), &VoxelRocks::keep_near);
	ClassDB::bind_method(D_METHOD("update", "delta"), &VoxelRocks::update);
	ClassDB::bind_method(D_METHOD("set_frame", "turn"), &VoxelRocks::set_frame);
	ClassDB::bind_method(D_METHOD("raycast", "from", "dir", "reach"), &VoxelRocks::raycast);
	ClassDB::bind_method(D_METHOD("dig", "centre", "radius"), &VoxelRocks::dig);
	ClassDB::bind_method(D_METHOD("take_dug"), &VoxelRocks::take_dug);
	ClassDB::bind_method(D_METHOD("clear_of", "p"), &VoxelRocks::clear_of);
	ClassDB::bind_method(D_METHOD("get_rocks"), &VoxelRocks::get_rocks);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelRocks::get_stats);
	ClassDB::bind_method(D_METHOD("to_bytes"), &VoxelRocks::to_bytes);
	ClassDB::bind_method(D_METHOD("from_bytes", "bytes"), &VoxelRocks::from_bytes);
}

VoxelRocks::VoxelRocks() {
	world_ = std::make_unique<vox::PhysicsWorld>();
	world_->set_gravity(0.0f);
	ground_ = std::make_unique<vox::TerrainCollision>(*world_, 1);
	bodies_ = std::make_unique<vox::BodySet>(*world_, 2);
	bodies_->set_space(true);
	bodies_->set_breaking(false);
	bodies_->set_max_bodies(56);
	pool_ = std::make_unique<vox::JobPool>(2, true);
}

VoxelRocks::~VoxelRocks() {
	pool_.reset();
	bodies_.reset();
	ground_.reset();
	world_.reset();
}

uint32_t VoxelRocks::place(vox::BodySet::Carried &&c, int64_t key) {
	const uint32_t id = bodies_->add_free(std::move(c));
	key_of_[id] = key;
	return id;
}

bool VoxelRocks::has(int64_t key) const {
	if (making_.count(key)) {
		return true;
	}
	return std::any_of(key_of_.begin(), key_of_.end(), [key](const auto &k) { return k.second == key; });
}

void VoxelRocks::add_rock(int64_t key, int seed, float radius, Vector3 at, Vector3 velocity, Vector3 spin) {
	if (has(key)) {
		return;
	}
	const auto kept = kept_.find(key);
	if (kept != kept_.end()) {
		for (vox::BodySet::Carried &c : kept->second) {
			place(std::move(c), key);
		}
		kept_.erase(kept);
		return;
	}
	if (changed_.count(key)) {
		return;  // dug away, all of it
	}
	making_.insert(key);
	pool_->push(1, [this, key, seed, radius, at, velocity, spin]() {
		const auto t0 = std::chrono::steady_clock::now();
		Made m;
		m.key = key;
		m.rock.grid = vox::make_rock(uint32_t(seed), radius);
		m.rock.density = m.rock.grid->density;
		const double half = m.rock.grid->dims[0] * 0.5 * vox::VOXEL_SIZE_M;
		for (int k = 0; k < 3; ++k) {
			m.rock.pose.pos[k] = double(at[k]) - half;
			m.rock.vel[k] = float(velocity[k]);
			m.rock.spin[k] = float(spin[k]);
		}
		m.ms = ms_from(t0);
		std::lock_guard<std::mutex> lock(made_mutex_);
		made_.push_back(std::move(m));
	});
}

void VoxelRocks::keep_near(Vector3 p, float far) {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	for (const vox::ObjectView &o : views) {
		const Vector3 mid = of(o.pose).xform(Vector3(o.grid->dims[0], o.grid->dims[1], o.grid->dims[2]) * float(0.5 * vox::VOXEL_SIZE_M));
		if (mid.distance_to(p) < far || digging_.count(o.id)) {
			continue;
		}
		const auto k = key_of_.find(o.id);
		vox::BodySet::Carried c;
		if (k == key_of_.end() || !bodies_->take_any(o.id, c)) {
			continue;
		}
		if (changed_.count(k->second)) {
			kept_[k->second].push_back(std::move(c));
		}
		key_of_.erase(k);
	}
	// All of a dug rock's parts go together, or one near would keep the others from coming back.
}

void VoxelRocks::set_frame(const Basis &turn) {
	std::lock_guard<std::mutex> lock(seen_mutex_);
	was_ = turn_;
	turn_ = turn;
}

void VoxelRocks::update(float delta) {
	std::vector<Made> made;
	std::vector<std::unique_ptr<Dug>> dug;
	{
		std::lock_guard<std::mutex> lock(made_mutex_);
		made.swap(made_);
		dug.swap(dug_);
	}
	for (Made &m : made) {
		making_.erase(m.key);
		make_ms_ = m.ms;
		place(std::move(m.rock), m.key);
	}
	for (auto &d : dug) {
		waiting_.push_back(std::move(d));
	}
	// A dug rock gives way to its parts once the card has them all: never a frame without it.
	std::vector<std::shared_ptr<const vox::BodyGrid>> offered;
	for (size_t i = 0; i < waiting_.size();) {
		Dug &d = *waiting_[i];
		bool ready = true;
		for (const vox::RockPart &p : d.parts) {
			ready = ready && (!drawn_ || p.grid->gpu.load() != vox::BodyGrid::UNSENT);
		}
		vox::BodySet::Carried old;
		if (!ready || !bodies_->take_any(d.id, old)) {
			for (const vox::RockPart &p : d.parts) {
				offered.push_back(p.grid);
			}
			++i;
			continue;
		}
		const int64_t key = key_of_[d.id];
		key_of_.erase(d.id);
		digging_.erase(d.id);
		changed_.insert(key);
		for (const auto &[m, n] : d.got) {
			got_[m] += n;
		}
		dig_ms_ = d.ms;
		// Each part goes on as it went: the speed of where it was on the turning rock, and a little apart.
		const Basis turned = of(old.pose).basis;
		auto middle = [](const vox::BodyGrid &g) { return Vector3(g.dims[0], g.dims[1], g.dims[2]) * float(0.5 * vox::VOXEL_SIZE_M); };
		const Vector3 w(old.spin[0], old.spin[1], old.spin[2]), v(old.vel[0], old.vel[1], old.vel[2]), was = middle(*old.grid);
		size_t biggest = 0;
		for (size_t k = 1; k < d.parts.size(); ++k) {
			biggest = d.parts[k].grid->voxels > d.parts[biggest].grid->voxels ? k : biggest;
		}
		for (size_t k = 0; k < d.parts.size(); ++k) {
			vox::BodySet::Carried c;
			c.grid = d.parts[k].grid;
			c.density = c.grid->density;
			c.pose = old.pose;
			const Vector3 lo = Vector3(d.parts[k].lo[0], d.parts[k].lo[1], d.parts[k].lo[2]) * float(vox::VOXEL_SIZE_M);
			const Vector3 moved = turned.xform(lo), off = turned.xform(lo + middle(*c.grid) - was);
			Vector3 speed = v + w.cross(off);
			if (k != biggest) {
				speed += off.normalized() * 0.25f;
			}
			for (int a = 0; a < 3; ++a) {
				c.pose.pos[a] += double(moved[a]);
				c.vel[a] = float(speed[a]);
				c.spin[a] = old.spin[a];
			}
			place(std::move(c), key);
		}
		waiting_.erase(waiting_.begin() + std::ptrdiff_t(i));
	}
	{
		std::lock_guard<std::mutex> lock(seen_mutex_);
		offered_ = std::move(offered);
	}
	bodies_->update(*ground_, delta);
}

Dictionary VoxelRocks::raycast(Vector3 from, Vector3 dir, float reach) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Basis back = turn_.inverse();
	const Vector3 o = back.xform(from), d = back.xform(dir).normalized();
	Dictionary out;
	double best = reach;
	for (const vox::ObjectView &v : views) {
		const Transform3D own = of(v.pose).affine_inverse();
		const Vector3 a = own.xform(o) / float(vox::VOXEL_SIZE_M), w = own.basis.xform(d);
		const double f[3] = { a.x, a.y, a.z }, way[3] = { w.x, w.y, w.z };
		const double t = vox::grid_ray(*v.grid, f, way, best / vox::VOXEL_SIZE_M);
		if (t >= 0.0 && t * vox::VOXEL_SIZE_M < best) {
			best = t * vox::VOXEL_SIZE_M;
			out["id"] = int64_t(v.id);
			const auto k = key_of_.find(v.id);
			out["key"] = k == key_of_.end() ? int64_t(-1) : k->second;
			out["distance"] = best;
			out["position"] = from + dir.normalized() * float(best);
		}
	}
	return out;
}

bool VoxelRocks::dig(Vector3 centre, float radius) {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 c = turn_.inverse().xform(centre);
	bool any = false;
	for (const vox::ObjectView &v : views) {
		const Vector3 a = of(v.pose).affine_inverse().xform(c) / float(vox::VOXEL_SIZE_M);
		const double r = double(radius) / vox::VOXEL_SIZE_M;
		bool meets = true;
		for (int k = 0; k < 3; ++k) {
			meets = meets && a[k] > -r && a[k] < v.grid->dims[k] + r;
		}
		if (!meets || digging_.count(v.id)) {
			continue;
		}
		any = true;
		digging_.insert(v.id);
		const double at[3] = { a.x, a.y, a.z };
		pool_->push(0, [this, id = v.id, grid = v.grid, x = at[0], y = at[1], z = at[2], r]() {
			const auto t0 = std::chrono::steady_clock::now();
			auto d = std::make_unique<Dug>();
			d->id = id;
			const double m[3] = { x, y, z };
			vox::dig_grid(grid, m, r, d->parts, d->got);
			d->ms = ms_from(t0);
			std::lock_guard<std::mutex> lock(made_mutex_);
			dug_.push_back(std::move(d));
		});
	}
	return any;
}

Dictionary VoxelRocks::take_dug() {
	Dictionary d;
	for (const auto &[m, n] : got_) {
		d[m] = n;
	}
	got_.clear();
	return d;
}

float VoxelRocks::clear_of(Vector3 p) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 q = turn_.inverse().xform(p);
	float least = INFINITY;
	for (const vox::ObjectView &v : views) {
		const Vector3 half = Vector3(v.grid->dims[0], v.grid->dims[1], v.grid->dims[2]) * float(0.5 * vox::VOXEL_SIZE_M);
		least = std::min(least, float(of(v.pose).xform(half).distance_to(q)) - std::max({ half.x, half.y, half.z }));
	}
	return least;
}

Array VoxelRocks::get_rocks() const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	Array out;
	for (const vox::ObjectView &v : views) {
		const Vector3 half = Vector3(v.grid->dims[0], v.grid->dims[1], v.grid->dims[2]) * float(0.5 * vox::VOXEL_SIZE_M);
		Dictionary d;
		d["id"] = int64_t(v.id);
		const auto k = key_of_.find(v.id);
		d["key"] = k == key_of_.end() ? int64_t(-1) : k->second;
		d["position"] = turn_.xform(of(v.pose).xform(half));
		d["radius"] = std::max({ half.x, half.y, half.z });
		d["voxels"] = int64_t(v.grid->voxels);
		out.push_back(d);
	}
	return out;
}

Dictionary VoxelRocks::get_stats() const {
	const vox::BodySet::Stats s = bodies_->stats();
	Dictionary d;
	d["rocks"] = s.bodies;
	d["live"] = s.live;
	d["making"] = int64_t(making_.size());
	d["digging"] = int64_t(digging_.size());
	d["changed"] = int64_t(changed_.size());
	d["step_ms"] = s.step_ms_last;
	d["make_ms"] = make_ms_;
	d["dig_ms"] = dig_ms_;
	d["shape_ms"] = s.shape_ms_last;
	return d;
}

// As a planet's save (core/planet_save.h) with nothing but pieces in it; the rocks' keys are the scene's part.
PackedByteArray VoxelRocks::to_bytes() const {
	vox::PlanetSave s;
	std::vector<int64_t> keys;
	auto put = [&](const vox::BodySet::Carried &c, int64_t key) {
		vox::SavedBody b;
		b.body = c;
		s.bodies.push_back(std::move(b));
		keys.push_back(key);
	};
	for (const auto &[key, parts] : kept_) {
		for (const vox::BodySet::Carried &c : parts) {
			put(c, key);
		}
	}
	std::vector<std::pair<uint32_t, vox::BodySet::Carried>> here;
	bodies_->copy_named(here);
	for (const auto &[id, c] : here) {
		const auto k = key_of_.find(id);
		if (k != key_of_.end() && changed_.count(k->second)) {
			put(c, k->second);
		}
	}
	keys.push_back(int64_t(s.bodies.size()));  // after the pieces': how many, then every rock changed, those with nothing left too
	keys.insert(keys.end(), changed_.begin(), changed_.end());
	s.scene.resize(keys.size() * 8);
	std::memcpy(s.scene.data(), keys.data(), s.scene.size());
	const std::vector<uint8_t> raw = vox::planet_save_bytes(s, {}, {});
	PackedByteArray out;
	out.resize(int64_t(raw.size()));
	std::memcpy(out.ptrw(), raw.data(), raw.size());
	return out;
}

bool VoxelRocks::from_bytes(const PackedByteArray &b) {
	vox::PlanetSave s;
	std::vector<vox::PlanetEdit> none;
	if (!vox::planet_save_read(b.ptr(), size_t(b.size()), s, none) || s.scene.size() % 8 != 0) {
		return false;
	}
	std::vector<int64_t> keys(s.scene.size() / 8);
	std::memcpy(keys.data(), s.scene.data(), s.scene.size());
	const size_t n = s.bodies.size();
	if (keys.size() < n + 1 || keys[n] != int64_t(n)) {
		return false;
	}
	for (size_t i = 0; i < n; ++i) {
		kept_[keys[i]].push_back(std::move(s.bodies[i].body));
	}
	changed_.insert(keys.begin() + std::ptrdiff_t(n) + 1, keys.end());
	return true;
}

void VoxelRocks::seen(Seen &out) const {
	bodies_->snapshot(out.views);
	std::lock_guard<std::mutex> lock(seen_mutex_);
	out.offered = offered_;
	out.turn = turn_;
	out.was = was_;
}
