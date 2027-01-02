#include "godot/voxel_save.h"

#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <chrono>
#include <cstring>

namespace godot {

namespace {

constexpr uint32_t MAGIC = 0x4C505856u;  // "VXPL"
constexpr uint32_t VERSION = 1;
constexpr int64_t HEADER = 32;  // magic, version, raw size, packed size, checksum of the packed bytes

using Clock = std::chrono::steady_clock;
double ms_since(Clock::time_point t) {
	return std::chrono::duration<double, std::milli>(Clock::now() - t).count();
}

uint64_t checksum(const uint8_t *p, size_t n) {  // FNV-1a, 8 bytes at a time
	uint64_t h = 1469598103934665603ull;
	for (; n >= 8; p += 8, n -= 8) {
		uint64_t w;
		std::memcpy(&w, p, 8);
		h = (h ^ w) * 1099511628211ull;
		h ^= h >> 32;
	}
	for (; n > 0; ++p, --n) {
		h = (h ^ *p) * 1099511628211ull;
	}
	return h;
}

} // namespace

void VoxelPlanetSave::_bind_methods() {
	ClassDB::bind_method(D_METHOD("capture", "seed", "edits", "water", "physics", "state"), &VoxelPlanetSave::capture);
	ClassDB::bind_method(D_METHOD("write", "path"), &VoxelPlanetSave::write);
	ClassDB::bind_method(D_METHOD("read", "path", "seed"), &VoxelPlanetSave::read);
	ClassDB::bind_method(D_METHOD("give_edits", "edits", "planet"), &VoxelPlanetSave::give_edits);
	ClassDB::bind_method(D_METHOD("give_water", "water"), &VoxelPlanetSave::give_water);
	ClassDB::bind_method(D_METHOD("give_bodies", "physics"), &VoxelPlanetSave::give_bodies);
	ClassDB::bind_method(D_METHOD("get_state"), &VoxelPlanetSave::get_state);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelPlanetSave::get_stats);
	ClassDB::bind_integer_constant(get_class_static(), "", "LOADED", LOADED);
	ClassDB::bind_integer_constant(get_class_static(), "", "NONE", NONE);
	ClassDB::bind_integer_constant(get_class_static(), "", "BROKEN", BROKEN);
	ClassDB::bind_integer_constant(get_class_static(), "", "NEWER", NEWER);
	ClassDB::bind_integer_constant(get_class_static(), "", "OTHER_PLANET", OTHER_PLANET);
}

bool VoxelPlanetSave::capture(int seed, const Ref<VoxelPlanetEdits> &edits, const Ref<VoxelWater> &water, const Ref<VoxelPhysics> &physics, const PackedByteArray &state) {
	const auto t0 = Clock::now();
	if (edits.is_null()) {
		return false;
	}
	s_ = vox::PlanetSave();
	if (water.is_valid() && !water->take_saved(s_.water)) {
		return false;
	}
	s_.seed = uint32_t(seed);
	store_ = edits;
	edits->edits.all(edits_);
	own_.clear();
	if (physics.is_valid()) {
		physics->copy_bodies(s_.bodies, own_);
	}
	s_.scene.assign(state.ptr(), state.ptr() + state.size());
	capture_ms_ = ms_since(t0);
	return true;
}

bool VoxelPlanetSave::write(const String &path) {
	const vox::PlanetUse use(planet_);
	const auto t0 = Clock::now();
	PackedByteArray raw;
	{
		const std::vector<uint8_t> b = vox::planet_save_bytes(s_, edits_, own_);
		raw.resize(int64_t(b.size()));
		std::memcpy(raw.ptrw(), b.data(), b.size());
	}
	const PackedByteArray packed = raw.compress(FileAccess::COMPRESSION_ZSTD);
	if (packed.is_empty()) {
		return false;
	}
	PackedByteArray head;
	head.resize(HEADER);
	const uint64_t sizes[3] = { uint64_t(raw.size()), uint64_t(packed.size()), checksum(packed.ptr(), size_t(packed.size())) };
	std::memcpy(head.ptrw(), &MAGIC, 4);
	std::memcpy(head.ptrw() + 4, &VERSION, 4);
	std::memcpy(head.ptrw() + 8, sizes, 24);
	const String tmp = path + String(".tmp"), bak = path + String(".bak");
	{
		Ref<FileAccess> f = FileAccess::open(tmp, FileAccess::WRITE);
		if (f.is_null()) {
			return false;
		}
		const bool put = f->store_buffer(head) && f->store_buffer(packed);
		f->flush();
		const bool good = put && f->get_error() == OK && f->get_length() == uint64_t(HEADER + packed.size());
		f->close();
		if (!good) {
			DirAccess::remove_absolute(tmp);  // (a full disk)
			return false;
		}
	}
	// At every step there is a whole save as `path` or as the .bak.
	if (FileAccess::file_exists(path)) {
		if (FileAccess::file_exists(bak)) {
			DirAccess::remove_absolute(bak);
		}
		if (DirAccess::rename_absolute(path, bak) != OK) {
			return false;
		}
	}
	if (DirAccess::rename_absolute(tmp, path) != OK) {
		DirAccess::rename_absolute(bak, path);
		return false;
	}
	raw_bytes_ = size_t(raw.size());
	file_bytes_ = size_t(HEADER + packed.size());
	write_ms_ = ms_since(t0);
	return true;
}

int VoxelPlanetSave::read_one(const String &path, int seed) {
	s_ = vox::PlanetSave();
	own_.clear();
	if (!FileAccess::file_exists(path)) {
		return NONE;
	}
	const PackedByteArray all = FileAccess::get_file_as_bytes(path);
	if (all.size() < HEADER) {
		return BROKEN;
	}
	uint32_t magic, version;
	uint64_t sizes[3];
	std::memcpy(&magic, all.ptr(), 4);
	std::memcpy(&version, all.ptr() + 4, 4);
	std::memcpy(sizes, all.ptr() + 8, 24);
	if (magic != MAGIC) {
		return BROKEN;
	}
	if (version > VERSION) {
		return NEWER;
	}
	if (sizes[1] != uint64_t(all.size() - HEADER) || sizes[0] > (uint64_t(1) << 40) || checksum(all.ptr() + HEADER, size_t(sizes[1])) != sizes[2]) {
		return BROKEN;
	}
	const PackedByteArray raw = all.slice(HEADER).decompress(int64_t(sizes[0]), FileAccess::COMPRESSION_ZSTD);
	if (uint64_t(raw.size()) != sizes[0] || !vox::planet_save_read(raw.ptr(), size_t(raw.size()), s_, own_)) {
		return BROKEN;
	}
	raw_bytes_ = size_t(raw.size());
	file_bytes_ = size_t(all.size());
	return s_.seed == uint32_t(seed) ? LOADED : OTHER_PLANET;
}

int VoxelPlanetSave::read(const String &path, int seed) {
	const auto t0 = Clock::now();
	previous_ = false;
	auto aside = [](const String &p) {
		const String bad = p + String(".bad");
		if (FileAccess::file_exists(bad)) {
			DirAccess::remove_absolute(bad);
		}
		DirAccess::rename_absolute(p, bad);
	};
	int found = read_one(path, seed);
	if (found == BROKEN || found == NONE) {
		if (found == BROKEN) {
			aside(path);
		}
		const String bak = path + String(".bak");
		const int before = read_one(bak, seed);
		if (before == BROKEN) {
			aside(bak);
		}
		if (before != NONE) {
			found = before;
			previous_ = before == LOADED;
		}
	}
	if (found != LOADED) {
		s_ = vox::PlanetSave();
		own_.clear();
	}
	read_ms_ = ms_since(t0);
	return found;
}

void VoxelPlanetSave::give_edits(const Ref<VoxelPlanetEdits> &edits, const Ref<VoxelPlanet> &planet) {
	if (edits.is_null() || edits->edits.area_count() == 0) {
		ERR_PRINT("VoxelPlanetSave: the edits need their areas first");
		return;
	}
	for (vox::PlanetEdit &e : own_) {
		if (planet.is_valid() && e.op.is_piece()) {
			planet->edit_piece(e.op, e.chart);
		} else if (planet.is_valid()) {
			planet->edit_sphere(Vector3(real_t(e.centre[0]), real_t(e.centre[1]), real_t(e.centre[2])), float(e.radius_m), int(e.op.mode));
		}
		edits->add_saved(std::move(e));
	}
	own_.clear();
}

bool VoxelPlanetSave::give_water(const Ref<VoxelWater> &water) {
	return water.is_valid() && water->begin_load(s_.water);
}

int VoxelPlanetSave::give_bodies(const Ref<VoxelPhysics> &physics) {
	return physics.is_valid() ? physics->add_saved(s_.bodies) : 0;
}

PackedByteArray VoxelPlanetSave::get_state() const {
	PackedByteArray b;
	b.resize(int64_t(s_.scene.size()));
	if (!s_.scene.empty()) {
		std::memcpy(b.ptrw(), s_.scene.data(), s_.scene.size());
	}
	return b;
}

Dictionary VoxelPlanetSave::get_stats() const {
	Dictionary d;
	int64_t cols = 0;
	for (const vox::WaterCarry &w : s_.water) {
		cols += int64_t(w.cols.size());
	}
	d["edits"] = int64_t(edits_.size() + own_.size());
	d["bodies"] = int64_t(s_.bodies.size());
	d["water_columns"] = cols;
	d["raw_bytes"] = int64_t(raw_bytes_);
	d["file_bytes"] = int64_t(file_bytes_);
	d["capture_ms"] = capture_ms_;
	d["write_ms"] = write_ms_;
	d["read_ms"] = read_ms_;
	d["previous"] = previous_;
	return d;
}

} // namespace godot
