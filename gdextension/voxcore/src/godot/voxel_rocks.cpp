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
// Is there rock under the foot of what stands at `own` (the grid's metres)?
bool stands(const vox::BodyGrid &g, const Transform3D &own) {
	for (int i = 0; i < 9; ++i) {
		const Vector3 p = own.xform(Vector3((i % 3 - 1) * 0.06f, -0.04f, (i / 3 - 1) * 0.06f)) / float(vox::VOXEL_SIZE_M);
		const int32_t x = int32_t(std::floor(p.x)), y = int32_t(std::floor(p.y)), z = int32_t(std::floor(p.z));
		vox::Value v;
		if (x >= 0 && y >= 0 && z >= 0 && x < g.dims[0] && y < g.dims[1] && z < g.dims[2] && g.get(x, y, z, v)) {
			return true;
		}
	}
	return false;
}

Vector3 middle_of(const vox::ObjectView &v) {  // in the rocks' frame
	double m[3];
	v.grid->middle(m);
	return of(v.pose).xform(Vector3(float(m[0]), float(m[1]), float(m[2])) * float(vox::VOXEL_SIZE_M));
}
} // namespace

void VoxelRocks::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_rock", "key", "seed", "radius", "at", "velocity", "spin", "turned"), &VoxelRocks::add_rock, DEFVAL(Basis()));
	ClassDB::bind_method(D_METHOD("add_ball", "key", "at", "radius", "value", "velocity"), &VoxelRocks::add_ball);
	ClassDB::bind_static_method("VoxelRocks", D_METHOD("far_shape", "seed", "radius", "n"), &VoxelRocks::far_shape);
	ClassDB::bind_method(D_METHOD("has", "key"), &VoxelRocks::has);
	ClassDB::bind_method(D_METHOD("keep_near", "p", "far"), &VoxelRocks::keep_near);
	ClassDB::bind_method(D_METHOD("update", "delta"), &VoxelRocks::update);
	ClassDB::bind_method(D_METHOD("set_frame", "turn"), &VoxelRocks::set_frame);
	ClassDB::bind_method(D_METHOD("raycast", "from", "dir", "reach"), &VoxelRocks::raycast);
	ClassDB::bind_method(D_METHOD("dig", "centre", "radius"), &VoxelRocks::dig);
	ClassDB::bind_method(D_METHOD("solid_at", "p"), &VoxelRocks::solid_at);
	ClassDB::bind_method(D_METHOD("fill", "centre", "radius", "value"), &VoxelRocks::fill);
	ClassDB::bind_method(D_METHOD("take_filled"), &VoxelRocks::take_filled);
	ClassDB::bind_method(D_METHOD("gravity_at", "p"), &VoxelRocks::gravity_at);
	ClassDB::bind_method(D_METHOD("strongest_at", "p"), &VoxelRocks::strongest_at);
	ClassDB::bind_method(D_METHOD("is_gone", "key"), &VoxelRocks::is_gone);
	ClassDB::bind_method(D_METHOD("get_kept"), &VoxelRocks::get_kept);
	ClassDB::bind_method(D_METHOD("collide", "centre", "radius"), &VoxelRocks::collide);
	ClassDB::bind_method(D_METHOD("moved", "id"), &VoxelRocks::moved);
	ClassDB::bind_method(D_METHOD("hold", "handle", "id", "at"), &VoxelRocks::hold);
	ClassDB::bind_method(D_METHOD("held_at", "handle"), &VoxelRocks::held_at);
	ClassDB::bind_method(D_METHOD("is_held", "handle"), &VoxelRocks::is_held);
	ClassDB::bind_method(D_METHOD("let_go", "handle"), &VoxelRocks::let_go);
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

Array VoxelRocks::far_shape(int seed, float radius, int n) {
	std::vector<float> at;
	std::vector<vox::Value> colour;
	vox::rock_points(uint32_t(seed), radius, n, at, colour);
	const int count = int(colour.size()), side = n + 1;
	PackedVector3Array places, normals;
	PackedColorArray colours;
	PackedInt32Array faces;
	places.resize(count);
	normals.resize(count);
	colours.resize(count);
	for (int i = 0; i < count; ++i) {
		places.set(i, Vector3(at[size_t(i) * 3], at[size_t(i) * 3 + 1], at[size_t(i) * 3 + 2]));
		const uint32_t v = colour[size_t(i)];
		colours.set(i, Color(float((v >> 11) & 31u) / 31.0f, float((v >> 5) & 63u) / 63.0f, float(v & 31u) / 31.0f));
	}
	for (int f = 0; f < 6; ++f) {
		for (int j = 0; j < n; ++j) {
			for (int i = 0; i < n; ++i) {
				const int a = f * side * side + j * side + i, b = a + 1, c = a + side, d = c + 1;
				const bool other = f & 1;
				for (const int k : { a, other ? b : c, other ? c : b, b, other ? d : c, other ? c : d }) {
					faces.push_back(k);
				}
			}
		}
		for (int j = 0; j <= n; ++j) {
			for (int i = 0; i <= n; ++i) {
				const int o = f * side * side;
				const Vector3 x = places[o + j * side + std::min(i + 1, n)] - places[o + j * side + std::max(i - 1, 0)];
				const Vector3 y = places[o + std::min(j + 1, n) * side + i] - places[o + std::max(j - 1, 0) * side + i];
				const Vector3 m = (f & 1 ? y.cross(x) : x.cross(y)).normalized();
				normals.set(o + j * side + i, m.dot(places[o + j * side + i]) < 0.0f ? -m : m);
			}
		}
	}
	Array out;
	out.push_back(places);
	out.push_back(normals);
	out.push_back(colours);
	out.push_back(faces);
	return out;
}

void VoxelRocks::add_rock(int64_t key, int seed, float radius, Vector3 at, Vector3 velocity, Vector3 spin, const Basis &turned) {
	if (has(key)) {
		return;
	}
	const auto kept = kept_.find(key);
	if (kept != kept_.end()) {
		for (Kept &k : kept->second) {
			const uint32_t id = place(std::move(k.body), key);
			for (const auto &[handle, own] : k.held) {
				held_[handle] = { id, own };
			}
		}
		kept_.erase(kept);
		return;
	}
	if (changed_.count(key)) {
		return;  // dug away, all of it
	}
	making_.insert(key);
	pool_->push(1, [this, key, seed, radius, at, velocity, spin, turned]() {
		const auto t0 = std::chrono::steady_clock::now();
		Made m;
		m.key = key;
		m.rock.grid = vox::make_rock(uint32_t(seed), radius);
		m.rock.density = m.rock.grid->density;
		const Quaternion q = turned.get_rotation_quaternion();
		const Vector3 corner = at - turned.xform(Vector3(1, 1, 1) * float(m.rock.grid->dims[0] * 0.5 * vox::VOXEL_SIZE_M));
		m.rock.pose.rot[0] = float(q.x);
		m.rock.pose.rot[1] = float(q.y);
		m.rock.pose.rot[2] = float(q.z);
		m.rock.pose.rot[3] = float(q.w);
		for (int k = 0; k < 3; ++k) {
			m.rock.pose.pos[k] = double(corner[k]);
			m.rock.vel[k] = float(velocity[k]);
			m.rock.spin[k] = float(spin[k]);
		}
		m.ms = ms_from(t0);
		std::lock_guard<std::mutex> lock(made_mutex_);
		made_.push_back(std::move(m));
	});
}

void VoxelRocks::add_ball(int64_t key, Vector3 at, float radius, int value, Vector3 velocity) {
	if (has(key)) {
		return;
	}
	vox::BodySet::Carried c;
	c.grid = vox::make_ball(std::min(radius, 4.0f), vox::Value(value));
	c.density = c.grid->density;
	const Vector3 corner = at - Vector3(1, 1, 1) * float(c.grid->dims[0] * 0.5 * vox::VOXEL_SIZE_M);
	for (int k = 0; k < 3; ++k) {
		c.pose.pos[k] = double(corner[k]);
		c.vel[k] = float(velocity[k]);
		c.spin[k] = 0.0f;
	}
	c.pose.rot[0] = c.pose.rot[1] = c.pose.rot[2] = 0.0f;
	c.pose.rot[3] = 1.0f;
	made_got_[vox::value_material(vox::Value(value))] += c.grid->voxels;
	place(std::move(c), key);
	changed_.insert(key);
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
		Kept kept{ std::move(c), {} };
		for (auto h = held_.begin(); h != held_.end();) {
			if (h->second.id == o.id) {
				kept.held.emplace_back(h->first, h->second.own);
				h = held_.erase(h);
			} else {
				++h;
			}
		}
		if (changed_.count(k->second)) {
			kept_[k->second].push_back(std::move(kept));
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
		for (const auto &[m, n] : d.filled) {
			made_got_[m] += n;
		}
		dig_ms_ = d.ms;
		// Each part goes on as it went: the speed of where it was on the turning rock, and a little apart.
		const Basis turned = of(old.pose).basis;
		auto middle = [](const vox::BodyGrid &g) {
			double m[3];
			g.middle(m);
			return Vector3(float(m[0]), float(m[1]), float(m[2])) * float(vox::VOXEL_SIZE_M);
		};
		std::vector<int64_t> on_it;
		for (const auto &[handle, h] : held_) {
			if (h.id == d.id) {
				on_it.push_back(handle);
			}
		}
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
			const vox::BodyGrid &g = *d.parts[k].grid;
			const uint32_t id = place(std::move(c), key);
			// What stood on it stands on the part that has the voxels under its foot.
			for (const int64_t handle : on_it) {
				Held &h = held_[handle];
				const Transform3D own(h.own.basis, h.own.origin - lo);
				if (h.id == d.id && stands(g, own)) {
					h = { id, own };
				}
			}
		}
		for (const int64_t handle : on_it) {
			if (held_[handle].id == d.id) {
				held_.erase(handle);
			}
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
			// Which way is out there: from where rock is to where there is none, within four voxels.
			const Vector3 hit = a + w * float(t + 0.5);
			Vector3 open;
			for (int z = -4; z <= 4; ++z) {
				for (int y = -4; y <= 4; ++y) {
					for (int x = -4; x <= 4; ++x) {
						const int32_t c[3] = { int32_t(std::floor(hit.x)) + x, int32_t(std::floor(hit.y)) + y, int32_t(std::floor(hit.z)) + z };
						vox::Value val;
						if (x * x + y * y + z * z <= 20 && !(c[0] >= 0 && c[1] >= 0 && c[2] >= 0 && c[0] < v.grid->dims[0] && c[1] < v.grid->dims[1] && c[2] < v.grid->dims[2] && v.grid->get(c[0], c[1], c[2], val))) {
							open += Vector3(float(x), float(y), float(z));
						}
					}
				}
			}
			out["normal"] = open.length() > 0.5f ? turn_.xform(of(v.pose).basis.xform(open.normalized())) : -dir.normalized();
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
		const double at[3] = { a.x, a.y, a.z };
		change(v.id, v.grid, at, r, -1);
	}
	return any;
}

// On a worker: a ball taken out (`value` under 0) or put to it.
void VoxelRocks::change(uint32_t id, const std::shared_ptr<const vox::BodyGrid> &g, const double at[3], double r, int value) {
	digging_.insert(id);
	pool_->push(0, [this, id, grid = g, x = at[0], y = at[1], z = at[2], r, value]() {
		const auto t0 = std::chrono::steady_clock::now();
		auto d = std::make_unique<Dug>();
		d->id = id;
		const double m[3] = { x, y, z };
		if (value < 0) {
			vox::dig_grid(grid, m, r, d->parts, d->got);
		} else {
			uint32_t made = 0;
			d->parts.push_back(vox::fill_grid(grid, m, r, vox::Value(value), made));
			d->filled[vox::value_material(vox::Value(value))] = made;
		}
		d->ms = ms_from(t0);
		std::lock_guard<std::mutex> lock(made_mutex_);
		dug_.push_back(std::move(d));
	});
}

bool VoxelRocks::fill(Vector3 centre, float radius, int value) {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 c = turn_.inverse().xform(centre);
	const vox::ObjectView *best = nullptr;
	double at[3] = {}, least = 1e30;
	for (const vox::ObjectView &v : views) {
		const Vector3 a = of(v.pose).affine_inverse().xform(c) / float(vox::VOXEL_SIZE_M);
		// The one with rock nearest to the ball's middle.
		const double from[3] = { a.x, a.y, a.z };
		double out[3];
		const double r = double(radius) / vox::VOXEL_SIZE_M + 2.0;
		if (!vox::push_ball(*v.grid, from, r, out)) {
			continue;
		}
		const double l = -(out[0] * out[0] + out[1] * out[1] + out[2] * out[2]);
		if (l < least) {
			least = l;
			best = &v;
			std::copy(from, from + 3, at);
		}
	}
	if (!best || digging_.count(best->id)) {
		return false;
	}
	change(best->id, best->grid, at, double(radius) / vox::VOXEL_SIZE_M, value);
	return true;
}

Dictionary VoxelRocks::take_filled() {
	Dictionary d, made;
	if (made_got_.empty()) {
		return d;
	}
	for (const auto &[m, n] : made_got_) {
		made[m] = n;
	}
	made_got_.clear();
	d["made"] = made;
	d["took"] = Dictionary();
	return d;
}

// What a rock pulls with at q (the rocks' frame): by the radius of a ball of as many voxels, so what is dug off it weighs no more.
Vector3 VoxelRocks::pull_of(const vox::ObjectView &v, const Vector3 &q) {
	const float R = std::cbrt(float(v.grid->voxels) * vox::VOXEL_SIZE_M * vox::VOXEL_SIZE_M * vox::VOXEL_SIZE_M * 0.2387324f);
	if (R < GRAVITY_FROM) {
		return Vector3();
	}
	const Vector3 to = middle_of(v) - q;
	const float d = float(to.length()), reach = 3.0f * R + 4.0f;
	if (d > reach || d < 1e-3f) {
		return Vector3();
	}
	const float edge = std::clamp((reach - d) / (0.4f * reach), 0.0f, 1.0f), near = R / std::max(d, R);
	return to / d * (0.25f * R * near * near * edge * std::min(d / (0.5f * R), 1.0f));
}

Vector3 VoxelRocks::gravity_at(Vector3 p) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 q = turn_.inverse().xform(p);
	Vector3 sum;
	for (const vox::ObjectView &v : views) {
		sum += pull_of(v, q);
	}
	return turn_.xform(sum);
}

int64_t VoxelRocks::strongest_at(Vector3 p) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 q = turn_.inverse().xform(p);
	int64_t best = -1;
	float most = 0.02f;
	for (const vox::ObjectView &v : views) {
		const float g = float(pull_of(v, q).length());
		if (g > most) {
			most = g;
			best = int64_t(v.id);
		}
	}
	return best;
}

bool VoxelRocks::is_gone(int64_t key) const {
	return changed_.count(key) && !kept_.count(key) && !has(key);
}

Array VoxelRocks::get_kept() const {
	Array out;
	for (const auto &[key, parts] : kept_) {
		for (const Kept &k : parts) {
			const Transform3D t = of(k.body.pose);
			double m[3];
			k.body.grid->middle(m);
			Dictionary d;
			d["key"] = key;
			d["voxels"] = int64_t(k.body.grid->voxels);
			d["at"] = t.xform(Vector3(float(m[0]), float(m[1]), float(m[2])) * float(vox::VOXEL_SIZE_M));
			d["turned"] = t.basis;
			out.push_back(d);
		}
	}
	return out;
}

Dictionary VoxelRocks::collide(Vector3 centre, float radius) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 q = turn_.inverse().xform(centre);
	Dictionary out;
	Vector3 all;
	for (const vox::ObjectView &v : views) {
		const Transform3D own = of(v.pose);
		const Vector3 a = own.affine_inverse().xform(q + all) / float(vox::VOXEL_SIZE_M);
		const double r = double(radius) / vox::VOXEL_SIZE_M;
		bool meets = true;
		for (int k = 0; k < 3; ++k) {
			meets = meets && a[k] > -r && a[k] < v.grid->dims[k] + r;
		}
		const double c[3] = { a.x, a.y, a.z };
		double push[3];
		if (!meets || !vox::push_ball(*v.grid, c, r, push)) {
			continue;
		}
		all += own.basis.xform(Vector3(float(push[0]), float(push[1]), float(push[2])) * float(vox::VOXEL_SIZE_M));
		out["id"] = int64_t(v.id);
	}
	if (!out.is_empty()) {
		out["push"] = turn_.xform(all);
	}
	return out;
}

Transform3D VoxelRocks::moved(int64_t id) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	for (const vox::ObjectView &v : views) {
		if (int64_t(v.id) == id) {
			return (Transform3D(turn_, Vector3()) * of(v.pose)) * (Transform3D(was_, Vector3()) * of(v.prev)).affine_inverse();
		}
	}
	return Transform3D(turn_ * was_.inverse(), Vector3());
}

bool VoxelRocks::hold(int64_t handle, int64_t id, const Transform3D &at) {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	for (const vox::ObjectView &v : views) {
		const auto k = key_of_.find(v.id);
		if (int64_t(v.id) == id && k != key_of_.end()) {
			held_[handle] = { v.id, (Transform3D(turn_, Vector3()) * of(v.pose)).affine_inverse() * at };
			changed_.insert(k->second);  // (kept from here on)
			return true;
		}
	}
	return false;
}

Variant VoxelRocks::held_at(int64_t handle) const {
	const auto h = held_.find(handle);
	if (h == held_.end()) {
		return Variant();
	}
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	for (const vox::ObjectView &v : views) {
		if (v.id == h->second.id) {
			return Transform3D(turn_, Vector3()) * of(v.pose) * h->second.own;
		}
	}
	return Variant();
}

bool VoxelRocks::is_held(int64_t handle) const {
	if (held_.count(handle)) {
		return true;
	}
	for (const auto &[key, parts] : kept_) {
		for (const Kept &k : parts) {
			for (const auto &h : k.held) {
				if (h.first == handle) {
					return true;
				}
			}
		}
	}
	return false;
}

void VoxelRocks::let_go(int64_t handle) {
	held_.erase(handle);
}

bool VoxelRocks::solid_at(Vector3 p) const {
	std::vector<vox::ObjectView> views;
	bodies_->snapshot(views);
	const Vector3 q = turn_.inverse().xform(p);
	for (const vox::ObjectView &v : views) {
		const Vector3 a = (of(v.pose).affine_inverse().xform(q) / float(vox::VOXEL_SIZE_M)).floor();
		vox::Value val;
		if (a.x >= 0 && a.y >= 0 && a.z >= 0 && a.x < v.grid->dims[0] && a.y < v.grid->dims[1] && a.z < v.grid->dims[2] && v.grid->get(int32_t(a.x), int32_t(a.y), int32_t(a.z), val)) {
			return true;
		}
	}
	return false;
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
		d["turn"] = turn_ * of(v.pose).basis;  // from its own axes to the planet's
		d["corner"] = turn_.xform(of(v.pose).origin);
		d["own"] = of(v.pose);  // in the rocks' frame: its corner and turn
		d["drawn"] = v.grid->gpu.load() == vox::BodyGrid::DRAWABLE;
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
	std::vector<int64_t> held;  // after them all: a handle, which piece it is on, its place (12 floats, two to a number)
	auto hold_on = [&](int64_t handle, size_t piece, const Transform3D &t) {
		float f[12];
		for (int k = 0; k < 3; ++k) {
			f[k] = float(t.origin[k]);
			for (int a = 0; a < 3; ++a) {
				f[3 + k * 3 + a] = float(t.basis.get_column(k)[a]);
			}
		}
		held.push_back(handle);
		held.push_back(int64_t(piece));
		int64_t two[6];
		std::memcpy(two, f, sizeof(two));
		held.insert(held.end(), two, two + 6);
	};
	auto put = [&](const vox::BodySet::Carried &c, int64_t key) {
		vox::SavedBody b;
		b.body = c;
		s.bodies.push_back(std::move(b));
		keys.push_back(key);
	};
	for (const auto &[key, parts] : kept_) {
		for (const Kept &k : parts) {
			for (const auto &[handle, own] : k.held) {
				hold_on(handle, s.bodies.size(), own);
			}
			put(k.body, key);
		}
	}
	std::vector<std::pair<uint32_t, vox::BodySet::Carried>> here;
	bodies_->copy_named(here);
	for (const auto &[id, c] : here) {
		const auto k = key_of_.find(id);
		if (k != key_of_.end() && changed_.count(k->second)) {
			for (const auto &[handle, h] : held_) {
				if (h.id == id) {
					hold_on(handle, s.bodies.size(), h.own);
				}
			}
			put(c, k->second);
		}
	}
	keys.push_back(int64_t(s.bodies.size()));  // after the pieces': how many, then every rock changed, those with nothing left too
	keys.insert(keys.end(), changed_.begin(), changed_.end());
	if (!held.empty()) {
		keys.push_back(INT64_MIN);
		keys.insert(keys.end(), held.begin(), held.end());
	}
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
	const auto held = std::find(keys.begin() + std::ptrdiff_t(n) + 1, keys.end(), INT64_MIN);
	std::vector<std::vector<std::pair<int64_t, Transform3D>>> on(n);
	for (auto h = held; h != keys.end() && keys.end() - h >= 9; h += 8) {
		const int64_t handle = h[1], piece = h[2];
		float f[12];
		std::memcpy(f, &h[3], sizeof(f));
		Transform3D t;
		t.origin = Vector3(f[0], f[1], f[2]);
		for (int k = 0; k < 3; ++k) {
			t.basis.set_column(k, Vector3(f[3 + k * 3], f[4 + k * 3], f[5 + k * 3]));
		}
		if (piece >= 0 && piece < int64_t(n) && t.is_finite()) {
			on[size_t(piece)].emplace_back(handle, t);
		}
	}
	for (size_t i = 0; i < n; ++i) {
		kept_[keys[i]].push_back({ std::move(s.bodies[i].body), std::move(on[i]) });
	}
	changed_.insert(keys.begin() + std::ptrdiff_t(n) + 1, held);
	return true;
}

void VoxelRocks::seen(Seen &out) const {
	bodies_->snapshot(out.views);
	std::lock_guard<std::mutex> lock(seen_mutex_);
	out.offered = offered_;
	out.turn = turn_;
	out.was = was_;
}
