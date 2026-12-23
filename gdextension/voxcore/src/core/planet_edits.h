// Engine-agnostic. NO Godot headers here.
//
// The planet's edits, kept per area (Docs/PlanetPlan.md section 19). Every edit is noted once, in the
// order made, under the area it lies in. An area's log (edit_ops.h, in that area's own grid) is made
// from the areas its grid reaches only, or taken from the log it had when it was last left (compacted
// or not) plus what was made within its reach since.
#pragma once

#include "core/edit_ops.h"
#include "core/planet.h"
#include "core/terrain_gen.h"

#include <atomic>
#include <cstdint>
#include <deque>
#include <vector>

namespace vox {

struct PlanetEdit {
	double centre[3] = { 0, 0, 0 };  // world metres (a piece: the middle of its box)
	double reach_m = 0.0;            // no part of it is farther than this from `centre`
	double radius_m = 0.0;           // a sphere's
	EditOp op;                       // mode and value; a piece's op whole, on chart `chart`
	float chart[4] = { 0, 0, 0, 1 };
};

// A sphere given in world metres on a chart's grid. False when its centre is past the grid's reach.
bool planet_sphere_op(const PlanetFace &chart, const double centre[3], double radius_m, EditMode mode, Value value, EditOp &out);
// A piece's edit (EditOp::is_piece) made on chart `chart`.
PlanetEdit planet_piece_edit(const EditOp &op, const float chart[4]);
// `e` on chart `to` (its quaternion). False when nothing of it is within the chart's reach.
bool planet_edit_op(const PlanetEdit &e, const float to[4], EditOp &out);

class PlanetEdits {
public:
	void add_area(const double dir[3], const float chart[4]);
	size_t area_count() const { return areas_.size(); }
	const float *area_chart(size_t a) const { return areas_[a].chart; }

	void add_sphere(const double centre[3], double radius_m, EditMode mode, Value value);
	void add_mask(const EditOp &op, const float chart[4]);
	void add_saved(PlanetEdit &&e);  // read back from a save: what the save does not say is worked out here
	size_t size() const { return edits_.size(); }
	const PlanetEdit &operator[](size_t i) const { return edits_[i]; }

	// The edits from number `from` on that may lie within area `a`'s reach, in the order made. They
	// stay where they are: a worker may read them while more are added.
	void within(size_t a, size_t from, std::vector<const PlanetEdit *> &out) const;
	void all(std::vector<const PlanetEdit *> &out) const;  // every one, in the order made

private:
	struct Area {
		double dir[3];
		float chart[4];
		double most_m = 0.0;          // the largest reach_m of its edits
		std::vector<uint32_t> which;  // numbers of its edits, ascending
	};
	void add(PlanetEdit &&e);
	std::vector<Area> areas_;
	std::deque<PlanetEdit> edits_;
};

// More live ops or uints of pieces than these and a log is compacted before rings use it: the GPU could not
// take them all (gpu_layout.h).
constexpr size_t PLANET_LOG_OPS = GEN_MAX_OPS / 2;
constexpr uint64_t PLANET_LOG_PIECE_UINTS = GEN_PIECE_UINTS / 2;

// Append `edits` to `log` on chart `chart`, compacting whenever it holds too much. `gen` is on that
// chart. Any thread (no other may use `log`). `cancel`: stop early. False when some did not fit
// (a compacted log would be too large); the log then lacks them.
bool planet_play(const std::vector<const PlanetEdit *> &edits, const TerrainGen &gen, const float chart[4], EditLog &log,
		const std::atomic<bool> *cancel);

} // namespace vox
