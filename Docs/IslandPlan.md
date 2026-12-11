# Voxel islands with physics: plan

Written 2026-12-10 for Handoff-Phase2.md priority 5 (Phase 3a: SystemDesign 9 step 3 and 10,
PerfAndVisuals S3, D7). The design authority stays SystemDesign.md.

A carve can cut a piece of terrain loose (a pillar undercut, an overhang sliced off). The piece
leaves the world and becomes a rigid body in our Jolt world with its own voxel grid, drawn by an
objects pass. No Godot nodes or meshes per piece: pieces are rows in C++ arrays.

## Steps

**State 2026-12-11:** steps 1-5 built and probed (Status.md). Differences from the plan below: the
body is stepped by `VoxelPhysics.step_bodies` (not `PhysicsWorld::step` itself); the objects pass
walks each body's own bit grid (bits, a prefix per row, values), not a dense palette grid; and over
the cap the oldest live bodies are dropped (sleeping ones are written back after 30 frames anyway).

1. **Detection** (`core/islands`, CPU, a worker job). After a carve or paint-free edit in ring 0,
   seed from the solid voxels just outside the op's bounds and flood fill each seed's component,
   **bounded**: a component that grows past a voxel budget or a box limit (or reaches the edge of
   ring 0, or the bedrock depth) is anchored and the fill stops early. What stays under the bounds is
   an island: its box, an occupancy bit grid and its values. Voxel BFS over a visited bit grid first;
   the bit-parallel leaf fill (D7: 64 voxels per instruction) replaces it once a probe and a timing
   exist. Probe: carved pillars, bridges and undercuts give the islands they should, and none is
   reported for terrain that still touches the ground.
2. **Removal from the world.** A new edit op shape, **Mask**: a box plus a bit grid (one bit per
   level-0 voxel). `contains` tests the bit of the level-0 voxel holding the voxel's centre, so the
   op applies to every ring as the other shapes do and the island vanishes from all of them. The log
   keeps masks in a side table (save format v2); the GPU gets them in a mask buffer that the op points
   into. Probe: `expected_voxel` agrees on every ring, CPU and GPU, after a mask op.
3. **Body.** A Jolt dynamic body per island: a compound of the greedy boxes of its occupancy
   (`decompose_boxes`), mass from voxel count x density, centre of mass from the voxels. Stepped in
   `PhysicsWorld::step`; terrain collision gains a focus around each awake body (TerrainCollision
   already takes several regions). A cap on live bodies; the oldest sleeping ones are merged back.
4. **Objects pass** (SystemDesign 10). Per object: a transform, a box and a dense palette-index grid
   (up to 64^3 at first) in one object buffer. After the terrain march, each pixel tests the object
   boxes (a short list per screen tile later) and marches the grid in object space with a DDA,
   writing colour and depth where it is nearer than the terrain. No read-backs: the CPU owns the
   object rows and uploads transforms each frame.
5. **Settling back.** A body asleep for a while (or over the cap) is written back into the world as a
   Fill mask op at its voxelized pose, so the world stays the generator plus the op log.

## Budgets and gates

- Detection runs on a worker, never waited on; a carve's islands appear a frame or two later.
- Phase 3a gate (SystemDesign 12): the collapse of a 50 m structure holds 60 fps mean, worst frame
  under 33 ms. First gate here: undercutting a 10 m pillar on the Legion Go drops it as one body with
  no frame over 20 ms.
