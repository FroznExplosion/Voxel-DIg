# Terrain editing: plan

Written 2026-12-09 for Handoff-Phase2.md priority 3 (SystemDesign.md 12, P2; PerfAndVisuals D9,
D10, D15, D16). The design authority stays SystemDesign.md; this file records the decisions where it
leaves room.

Gate (SystemDesign 12): **100k voxels edited in one frame with no frame over 20 ms; edits visible at
every ring.**

## Decisions

1. **The edit store is an ordered log of operations, not voxel deltas.** An op is a shape (sphere,
   box), a mode (carve: set air; fill: set a value; paint: recolour solid voxels) and a value, in
   integer level-0 voxel coordinates. The world is the generator plus the ops applied in order.
   This is D9's "edits re-applied at any LOD" taken literally: an op is evaluated at a coarse
   voxel's centre, the same way the generator is (analytic per coarse voxel, SystemDesign 4.3), so
   every ring shows the edit without downsampling anyone's data. Small ops vanish in far rings, as
   thin things do. Saves are the op log (tiny). Voxel-exact deltas (the user's own per-voxel
   painting, debris settling) can be added later as another op kind that carries a brick of values.
2. **Integer maths, identical on CPU and GPU.** Sphere: centre and radius in level-0 voxels; a
   voxel (x, y, z) of level L, size s = 2^L, is inside when the squared distance from its centre
   (2x + 1) s / 2 to the op's centre is at most r^2 (in doubled units, int64). Box: the voxel's
   centre inside [lo, hi). GLSL uses int64 as the generator does; a probe compares.
3. **Where ops apply.**
   - A sector generated after the op (CPU worker or GPU pass) applies the ops overlapping it while
     it is generated: the worker gets a snapshot of the log when its job is scheduled, the GPU an
     op buffer plus per-sector op lists.
   - Sectors already in a ring when the op is made: CPU rings (ring 0 always; all rings with the CPU
     setting) apply it in place on the main thread (read brick, apply, write brick: dirty bricks go
     out through the packer as today). GPU rings regenerate the touched sectors (free + generate in
     the frame, before the march: never a half-edited frame).
   - A CPU build that was in flight when the op was made gets the ops it missed at commit.
4. **Collision.** Ring 0 sectors changed by an op are reported like regenerated ones
   (`RingSet::take_committed`): the terrain collision rebuilds them on its workers.
5. **Tools and targeting.** The camera ray is marched through ring 0 on the CPU (the occupancy
   masks: no read-back). Dig / place / paint at the hit, radius on the wheel. Edits farther than
   ring 0 (51 m) are not offered.
6. **Budget.** An op is applied in the frame it is made (the gate: 100k voxels in one frame). If a
   huge op would exceed the frame budget, ring 0 is done first and coarser rings follow.

## Steps

| # | Step | Measured by |
|---|---|---|
| 1 | Op log, CPU application (ring 0 and CPU rings, build-time and in place), collision, ray targeting, dig/place/paint tools | `edit_probe`: rings after an op equal the generator + ops evaluated directly; 100k-voxel op timing |
| 2 | GPU rings apply ops (generation + regeneration of touched sectors) | `gpu_ring_probe`: GPU rings after ops equal the CPU reference |
| 3 | Save / load of the op log | probe: load reproduces the rings |
| 4 | Gate pass: edit while walking/flying, frame times | edit pass: no frame over 20 ms |
