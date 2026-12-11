# Handoff: per-brick GPU sector pass + voxel islands (2026-12-10)

**Done 2026-12-11** (see Status.md): islands steps 3-5 finished and probed, the sector pass A/B run
(the old per-sector pass stays the default), ring-1 caves tried and left off. Merged to main.

Read CLAUDE.md first, then Docs/Handoff-Phase2.md (the priorities), then this file.

## Where the work is

- **Branch `p3-islands`** (local only, not pushed, not merged). Worktree:
  `C:\Users\lbaun\Documents\voxel-dig\.claude\worktrees\gpugen`. It stacks on `main` (8bd7c3a,
  caves merged) in this order:
  1. `4055f61` WIP per-brick sector pass (`shaders/gen_bricks.glsl`). Also on branch `p2-bricks`.
  2. `b75e4c9` Islands step 1: detection (`core/islands`), `island_probe` 6/6.
  3. `baef1ca` Islands step 2: Mask edit op on CPU and GPU, `RingSet::detach_islands`. Probes:
     `edit_probe` 13/13, `gpu_ring_probe` 40/40.
  4. `19d348d` WIP islands step 3: `BodySet` (Jolt bodies) and the renderer's `gen_bricks` A/B
     switch. **Only built**; it passes `island_probe` and `player_probe` and is otherwise untested.
- To take over, use your own worktree, per CLAUDE.md. Remove the old one first:
  1. Remove the junction: `cmd /c rmdir <gpugen>\gdextension\voxcore\godot-cpp`.
  2. Check that it is gone.
  3. Run `git worktree remove`.
  4. Create your worktree on branch `p3-islands`, link godot-cpp, build, and run `--import`.
- The main folder has uncommitted `project.godot` and `scripts/player/player_controller.gd`. They
  are the user's. Never commit or stash them.

## 1. Per-brick GPU sector pass (finish and merge first)

`gen_bricks.glsl` replaces the sector pass in `gen_sectors.glsl`, where one workgroup walked a
sector's 64 bricks in turn. It runs three dispatches per chunk:

- **Measure:** one workgroup per brick. It classifies, runs edit ops and encodes, then writes a
  record to `BUF_GEN_RECS`.
- **Alloc:** one workgroup per sector. It takes pages, writes the refs and the sector node.
- **Write:** one workgroup per stored brick. It recomputes the values and writes them.

The renderer property `gen_bricks` picks the pass: true runs gen_bricks (the default), false runs
the old gen_sectors pass. Per-pass timestamps: p2 measure, p6 alloc, p7 write. fly_pass prints
them.

- **Correct:** gpu_ring_probe 40/40 compares the GPU rings with the CPU generator plus every op.
- **Timed:** one uncapped mountains fly, `--no-vsync --mountains`, while the machine was quiet.
  - 9995 frames, p99 9.49 ms, max 16.2 ms, none over 17.5 ms.
  - GPU generation p99 2.46 ms, max 6.18 ms.
  - Per generating frame (about 254 sectors): measure 0.43, alloc 0.14, write 0.43 ms.
  - Heat peaked at 92.1 °C and was not held back.
- **Not done:**
  1. The A/B comparison. Add a fly_pass flag `--gen-sectors` that sets
     `scene.renderer.gen_bricks = false`. Fly both ways, uncapped, back to back, on a quiet and cool
     machine (gate on no Godot running and under 80 °C). Keep whichever is faster. If gen_bricks is
     not faster, the next idea is to stop the write pass recomputing values:
     - stash measured bricks in a scratch buffer; or
     - skip uniform bricks in measure with a compacted list and indirect dispatch.
  2. **Ring-1 caves.** They were blocked on the old pass's latency, which dropped 35 frames
     capped. To try them:
     - set `CAVE_MAX_LEVEL` to 1 in `core/terrain_gen.cpp` and `TG_CAVE_MAX_LEVEL` to 1 in
       `shaders/terrain_gen.glslinc`;
     - in `tools/probes/gpu_gen_probe.gd`, change `for level in 1` to `for level in 2`;
     - run gpu_gen_probe and gpu_ring_probe, then a capped fly (gate: 0 dropped frames).
  3. Status.md entry, GpuGenPlan.md "After step 4" done, CavePlan.md decision 5. Merge.

## 2. Voxel islands (Handoff-Phase2 priority 5; plan in Docs/IslandPlan.md)

- **Step 1, done:** `core/islands.{h,cpp}`. `find_islands` runs a bounded, bit-parallel flood fill
  over `SectorOccupancy` rows.
  - Runs along x spread with a Kogge-Stone fill; rows hand their bits to y±1 and z±1; x crosses
    sector edges.
  - A component is anchored when it passes 262k voxels, passes 256 voxels of extent, reaches an
    unavailable sector, or touches an earlier finished fill.
  - `VoxCore.island_test` runs synthetic scenes for `island_probe`.
  - Cost: 0.2–1.1 ms of fill.
- **Step 2, done:** `EditShape::Mask`, a box [a,b) plus `EditMask` bits.
  - `contains` tests the level-0 voxel that holds the voxel's centre, so the op works at every ring.
  - Save format v2 (v1 still loads).
  - On the GPU the op stride is unchanged; `BUF_GEN_MASKS` holds per-op heads and then the words
    (`gen_common.glslinc` `eop_contains`).
  - `RingSet::detach_islands(op, out)` runs after carves when `VoxelRings.islands_enabled` is on. It
    reads the piece's values, then adds a Mask carve op. `take_detached()` is for probes.
  - Specks (voxels left touching only at an edge or corner) also detach. They are meant to become
    debris.
  - Tower test: a 99,000-voxel top detaches; the detach costs about 2–5 ms on the main thread,
    which is acceptable for now. A worker could take it later.
- **Step 3, WIP and untested:** `core/bodies.{h,cpp}` `BodySet`.
  - Each detached piece gets a `BodyGrid` (bits, a per-row prefix, values).
  - A worker builds a Jolt shape from the greedy boxes of 64³ tiles: a StaticCompound, or a
    RotatedTranslated shape for a single box. Density 2000.
  - The body is added only when `TerrainCollision::fresh()` reports its terrain rebuilt. Until then
    it would start inside the stale collision it was cut from.
  - The pose is the grid corner's transform. At most 32 bodies; ones that fall 200 m are dropped.
  - `PhysicsWorld::Impl` moved to `core/physics_impl.h`.
  - `VoxelPhysics::update()` takes the detached pieces and adds terrain focus around bodies.
    `step_bodies(delta)` adds and steps them. `get_bodies()` and `get_body_stats()` exist.
  - **Still to do:**
    - a probe: cut a tower; a body appears, falls, comes to rest on the terrain, and keeps its
      voxel count;
    - `ring_scene.gd` must call `physics.step_bodies(delta)` each frame and turn islands on (a
      setting, default on, under the edit tool);
    - the removal of a piece when it is dropped.
- **Step 4, not started:** the objects render pass. Planned design:
  - Add `shaders/voxel_objects.glsl`, a compute pass dispatched right after the ring march in
    `VoxelRenderer::_render_callback`, before the composite.
  - It reads and writes `img_color_`, `img_depth_`, `img_normal_` and `img_velocity_` (declare them
    read-write).
  - Per pixel: loop over the objects; ray-test each box; DDA through the grid in object space.
  - On a hit, compare depth (reverse Z: greater is nearer). Shade as the march does (`value_rgb`,
    `value_material`, sun and ambient, fog), and compute velocity from the previous pose.
  - Buffers: one object array (rotation rows plus the corner relative to the camera, the same for
    the previous frame, dims and words per row, offsets) and one uint data pool (bits as uint
    pairs, the prefix, values) with a range allocator.
  - The renderer gets `set_physics(VoxelPhysics)`, takes `objects_snapshot()` each frame, uploads a
    grid once per body id and frees it when the id is gone. No read-backs.
- **Step 5:** sleeping bodies are written back into the world as a Fill Mask op at their voxelized
  pose.

## Known follow-ups (from earlier work)

- Spread big edit ops over several frames.
- A spatial index for the op log.
- Overhangs.
- The D15 simulation region.
- Sky and polish stay deferred.

## Measuring

- Use the scratchpad helpers' approach: before a windowed timing run, wait until no Godot has run
  for 45 s and the latest heat sample is under 80 °C. Other chats run brickcity probes on this
  machine.
- Correctness probes may run while others are running.
- After each windowed run, report heat with `python tools/heat_sum.py <start> <end>` from
  `C:\Users\lbaun\Documents\brickcity`.
