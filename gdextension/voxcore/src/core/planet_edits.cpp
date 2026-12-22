// Engine-agnostic. NO Godot headers here.
#include "core/planet_edits.h"

#include "core/far_terrain.h"
#include "core/planet_carry.h"

#include <algorithm>
#include <cmath>

namespace vox {

namespace {
// The farthest direction a chart's grid reaches, from its centre: the corner of |t| < PLANET_T_MAX.
double chart_reach_rad() {
	const double w = planet_warp(PLANET_T_MAX);
	return std::atan(std::sqrt(2.0) * w);
}
} // namespace

bool planet_sphere_op(const PlanetFace &chart, const double centre[3], double radius_m, EditMode mode, Value value, EditOp &out) {
	double g[3];
	if (!planet_to_grid(chart, centre, g)) {
		return false;
	}
	const double most = PLANET_T_MAX * PLANET_FACE_HALF;
	if (std::fabs(g[0]) >= most || std::fabs(g[2]) >= most) {
		return false;
	}
	out = EditOp();
	out.shape = EditShape::Sphere;
	out.mode = mode;
	out.value = value;
	for (int k = 0; k < 3; ++k) {
		out.a[k] = int32_t(std::lround(g[k]));
	}
	out.r = std::max(1, int32_t(std::lround(radius_m / PLANET_VOXEL_M)));
	return true;
}

bool planet_edit_op(const PlanetEdit &e, const float to[4], EditOp &out) {
	if (!e.op.is_piece()) {
		return planet_sphere_op(planet_chart(to), e.centre, e.radius_m, e.op.mode, e.op.value, out);
	}
	if (std::equal(e.chart, e.chart + 4, to)) {
		out = e.op;
		return true;
	}
	return planet_remap_piece(e.op, planet_chart(e.chart), planet_chart(to), out);
}

void PlanetEdits::add_area(const double dir[3], const float chart[4]) {
	Area a;
	std::copy(dir, dir + 3, a.dir);
	std::copy(chart, chart + 4, a.chart);
	areas_.push_back(std::move(a));
}

void PlanetEdits::add_sphere(const double centre[3], double radius_m, EditMode mode, Value value) {
	PlanetEdit e;
	std::copy(centre, centre + 3, e.centre);
	e.radius_m = radius_m;
	e.reach_m = radius_m;
	e.op.mode = mode;
	e.op.value = value;
	add(std::move(e));
}

PlanetEdit planet_piece_edit(const EditOp &op, const float chart[4]) {
	PlanetEdit e;
	e.op = op;
	std::copy(chart, chart + 4, e.chart);
	const PlanetFace F = planet_chart(chart);
	const double mid[3] = { 0.5 * (op.a[0] + op.b[0]), 0.5 * (op.a[1] + op.b[1]), 0.5 * (op.a[2] + op.b[2]) };
	planet_to_world(F, mid, e.centre);
	for (int c = 0; c < 8; ++c) {
		const double g[3] = { double(c & 1 ? op.b[0] : op.a[0]), double(c & 2 ? op.b[1] : op.a[1]), double(c & 4 ? op.b[2] : op.a[2]) };
		double w[3];
		planet_to_world(F, g, w);
		e.reach_m = std::max(e.reach_m, std::sqrt((w[0] - e.centre[0]) * (w[0] - e.centre[0]) + (w[1] - e.centre[1]) * (w[1] - e.centre[1]) + (w[2] - e.centre[2]) * (w[2] - e.centre[2])));
	}
	return e;
}

void PlanetEdits::add_mask(const EditOp &op, const float chart[4]) {
	add(planet_piece_edit(op, chart));
}

void PlanetEdits::add_saved(PlanetEdit &&e) {
	if (e.op.is_piece()) {
		add_mask(e.op, e.chart);
		return;
	}
	e.reach_m = e.radius_m;
	add(std::move(e));
}

void PlanetEdits::all(std::vector<const PlanetEdit *> &out) const {
	out.clear();
	out.reserve(edits_.size());
	for (const PlanetEdit &e : edits_) {
		out.push_back(&e);
	}
}

void PlanetEdits::add(PlanetEdit &&e) {
	size_t best = 0;
	double best_dot = -1e300;
	for (size_t k = 0; k < areas_.size(); ++k) {
		const double d = areas_[k].dir[0] * e.centre[0] + areas_[k].dir[1] * e.centre[1] + areas_[k].dir[2] * e.centre[2];
		if (d > best_dot) {
			best_dot = d;
			best = k;
		}
	}
	if (areas_.empty()) {
		return;
	}
	areas_[best].which.push_back(uint32_t(edits_.size()));
	areas_[best].most_m = std::max(areas_[best].most_m, e.reach_m);
	edits_.push_back(std::move(e));
}

void PlanetEdits::within(size_t a, size_t from, std::vector<const PlanetEdit *> &out) const {
	out.clear();
	if (a >= areas_.size()) {
		return;
	}
	// An area's edits lie nearest its centre of all the centres: at most ~0.26 rad from it (a cell's
	// corner, the lattice's spacing being at most ~0.35). 0.3 with room.
	constexpr double CELL_RAD = 0.3;
	const double reach = chart_reach_rad();
	std::vector<uint32_t> which;
	for (const Area &b : areas_) {
		if (b.which.empty() || b.which.back() < from) {
			continue;
		}
		double dot = 0.0;
		for (int k = 0; k < 3; ++k) {
			dot += b.dir[k] * areas_[a].dir[k];
		}
		// (Edits may be deep: their size as an angle at the bedrock.)
		const double room = reach + CELL_RAD + b.most_m / planet_radius_at(PLANET_FLOOR_Y);
		if (std::acos(std::clamp(dot, -1.0, 1.0)) > room) {
			continue;
		}
		which.insert(which.end(), std::lower_bound(b.which.begin(), b.which.end(), uint32_t(from)), b.which.end());
	}
	std::sort(which.begin(), which.end());
	out.reserve(which.size());
	for (uint32_t i : which) {
		out.push_back(&edits_[i]);
	}
}

bool planet_play(const std::vector<const PlanetEdit *> &edits, const TerrainGen &gen, const float chart[4], EditLog &log,
		const std::atomic<bool> *cancel) {
	bool whole = true;
	bool packable = true;
	auto pack = [&]() {
		if (!packable || !log.can_compact()) {
			return;
		}
		DeltaBuild b;
		const size_t n = log.size();
		if (build_delta(gen, *log.snapshot(), n, GEN_DELTA_UINTS, b)) {
			log.compact(n, b.op);
		} else {
			packable = false;  // too large: it goes on as it is while there is room
		}
	};
	for (const PlanetEdit *e : edits) {
		if (cancel && cancel->load()) {
			return false;
		}
		EditOp op;
		if (!planet_edit_op(*e, chart, op)) {
			continue;  // past this grid's reach
		}
		const uint64_t uints = op.piece_uints();
		if (log.size() - log.base() >= PLANET_LOG_OPS || (uints && log.piece_uints() + uints > PLANET_LOG_PIECE_UINTS)) {
			pack();
		}
		if (log.piece_uints() + uints > GEN_PIECE_UINTS) {
			whole = false;
			continue;
		}
		log.append(op);
	}
	return whole;
}

} // namespace vox
