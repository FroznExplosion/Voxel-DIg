// Engine-agnostic. NO Godot headers here.
#pragma once

namespace vox {

// How Jolt finds the contacts of a loose piece (many boxes) with a sector of ground (many boxes). Jolt's own way
// takes every ground box inside the piece's upright bounds: for a tower lying or falling at a slant that is the
// hillside around it, 16 ms a step for one of 45 m, however few boxes it has itself. Ours takes those that meet its turned
// box. The rest cannot touch it: the contacts are the same (Docs/Handoff-BigPieces.md step 4).
// A fragment's hull (core/body_break) likewise, less the boxes wholly outside one of its faces.
// After JPH::RegisterTypes.
void register_compound_collision();
// PROBES: false: Jolt's way, to compare.
void set_compound_turned(bool on);

} // namespace vox
