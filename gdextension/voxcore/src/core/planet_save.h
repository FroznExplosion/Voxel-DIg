// Engine-agnostic. NO Godot headers here.
//
// A planet as bytes (Docs/PlanetPlan.md section 20): what was changed on it, its water, the pieces still
// falling, and a blob of the scene's own (where the player is). The generated ground is not in it, only the
// seed it comes from.
#pragma once

#include "core/bodies.h"
#include "core/planet_carry.h"
#include "core/planet_edits.h"

#include <cstdint>
#include <vector>

namespace vox {

struct SavedBody {
	float chart[4] = { 0, 0, 0, 1 };  // the grid its pose and velocities are in
	BodySet::Carried body;
};

struct PlanetSave {
	uint32_t seed = 0;
	std::vector<WaterCarry> water;
	std::vector<SavedBody> bodies;
	std::vector<uint8_t> scene;
};

// `edits`, then `more` (edits not in the store: specks not landed yet), in the order made. Any thread, the
// edits staying where they are (PlanetEdits::within).
std::vector<uint8_t> planet_save_bytes(const PlanetSave &s, const std::vector<const PlanetEdit *> &edits, const std::vector<PlanetEdit> &more);
// False when it is no such save or does not hold together; then `s` and `edits` are to be dropped.
// Parts it does not know are passed over.
bool planet_save_read(const uint8_t *data, size_t size, PlanetSave &s, std::vector<PlanetEdit> &edits);

// One edit as the save has it, appended to `out`; and edits read back from bytes made of such (all of `data`, else false).
// What one world sends another (Docs/MultiplayerPlan.md).
void planet_edit_bytes(const PlanetEdit &e, std::vector<uint8_t> &out);
bool planet_edits_read(const uint8_t *data, size_t size, std::vector<PlanetEdit> &out);

} // namespace vox
