# Backend plan: what the terrain needs before more features

The terrain basics run: generator (CPU and GPU, bit-exact), 8 LOD rings, editing with save and load,
caves, player collision, falling pieces, editing and landing past ring 0. This plan lists the
back-end work left so later features (water, machines, collapse) do not need retrofits. Agreed with
the user 2026-12-12: fix all of these, most needed first. Visual ideas (a softer look up close,
PerfAndVisuals V21) are deferred, not dropped.

| # | What | Why it matters | State |
|---|---|---|---|
| B1 | **Big edits spread over frames** | A 12 m crater cost ~156 ms in one frame with every ring on the CPU; the edit tool capped radii at 4 m near the player because of it | **Done** 2026-12-12 |
| B2 | **The edit log without copies, with an index** | Every op copied the whole log (O(n) per op); every sector build and GPU sector job tested every op. Both grow with a session | **Done** 2026-12-12 |
| B3 | **Pieces cut loose past ring 0** | Island detection read ring 0 only: digging a far mountain never dropped anything | **Done** 2026-12-12 |
| B4 | **Log compaction** | The GPU holds at most 65,536 ops and 2M mask words; past that far rings miss ops and islands stop. Every op also costs every sector it touches, forever | **Done** 2026-12-12 |
| B5 | **Per-voxel deltas as an op kind** | Settled debris and single-voxel paint were written back as Mask ops (a box of bits per piece) | **Done** 2026-12-22 for pieces: each is one Delta op, cut out or written back (Status.md, big pieces step 2), folded into the log's head at the next compaction |
| B6 | **Simulation region 192 m** (D15) | Ring 0 (51 m) was the only full-detail CPU data; past it everything was generated on demand | **Done** 2026-12-12 (occupancy; values stay generated on demand) |
| B7 | **Debris** (S5; flying particles, S2/V8, later) | Specks (voxels left touching at an edge) became bodies; 32 bodies at most, the oldest dropped with their voxels lost | **Done** 2026-12-13: specks land at once, over the cap bodies are written back |
| B8 | **Island detection off the main thread** | 2-5 ms on the main thread for a tower (far ones already ran on a worker) | **Done** 2026-12-13: 0.06 ms |

## B1: big edits over frames (done)

`RingSet::add_edit` puts the op in the log and queues each stored sector of each CPU ring it
touches (per ring, in log order; GPU rings queue regeneration jobs as before). It applies queued
sectors for up to 2 ms at once; `VoxelRings.update` applies 3 ms a frame after that (ring 0 first).
Island detection for a carve waits until ring 0 has the op. A sector rebuilt from a build while its
older ops are still queued skips them (the build has them). The edit tool allows 16 m near the
player; a held button waits for the queue before its next op.

`edit_probe` 14: a 12 m crater with every ring on the CPU is applied over 56 frames, at most 4.2 ms a
frame; every ring still equals generator + ops, also with a 5 m op made while the rings were moving
back. Windowed `--edit` (one 100k-voxel op a frame, 10 s): 0 dropped frames.

## B2: the log without copies, with an index (done)

`EditList` (a snapshot) shares the log's fixed chunks of 256 ops; a snapshot is a list of chunk
pointers. An op slot is written once, before any snapshot that includes it, so workers read while
the main thread appends. Each block of 16 ops and each chunk keeps the box of its ops' bounds;
`touching()` skips blocks and chunks that cannot touch. `edit_index_probe` 4 (20,000 ops along a
wandering path): exactly the ops testing every op finds, lookup 2.1 us vs 141 us, appending under
0.05 ms at the end.

## B3: pieces cut loose past ring 0 (done)

A carve whose region (plus one sector) is not inside ring 0's window is handed to a worker: it runs
the same flood fill on sectors generated from the generator and the log (`generate_sector_occupancy`,
as far collision does) and reads the pieces' values brick by brick. The main thread takes the result
next frame: each piece leaves the world as a Mask carve op and becomes a body (landing on woken far
sectors). If a later op touched a piece meanwhile, the detection runs again. `far_probe` 10: a tower
cut 600 m away becomes one body of exactly its 99,000 voxels 22 ms later and lands on its stump.

## B4: log compaction (done)

When 2,048 live ops pile up (or Mask words or the GPU's op room run low), a worker turns the whole
log so far into one **Delta** op (`EditShape::Delta`, `core/edit_ops.h` EditDelta): every level-0
voxel the ops left different from the generator, per 16^3 brick: one value for the whole brick,
carved bits (512 B), or bits plus a 16-value palette and 4-bit indices, or bits plus values. Its
data is one array of uints the GPU reads as is (`gen_common.glslinc` eop_delta_lookup: a binary
search over sorted brick keys). Landing (main thread, once no queued sector edit needs the old ops):
the Delta takes the last replaced op's index, the others become empty ops; indices never move, so
queues, builds and snapshots in flight stay valid. The GPU sees ops from the Delta on (a moving
base); a new Delta is uploaded into the spare half of the delta area (2 x 32 MB in BUF_GEN_MASKS)
a few MB a frame before the switch. Level 0 is exact; a coarser voxel follows the Delta through the
level-0 voxel holding its centre (as Mask ops), so the coarse rings regenerate what the replaced ops
reached (CPU rings in place within the edit budget, GPU rings as edit jobs). Saves are format 3 and
F8 writes them zstd-compressed.

`compaction_probe` 12: 813 ops (400 craters, fills and paints, 411 islands) into 5,070 bricks in
352 ms on a worker; level 0 identical on 80,400 sampled voxels; every ring equal to generator + ops;
a Delta over a Delta; save and load (5.8 MB uncompressed). `gpu_ring_probe` 49: the GPU rings equal
generator + ops after a compaction and after new ops on top.

## B6: the simulation region (done)

`core/sim_region` keeps level-0 **occupancy** (solid or not) of 60 x 32 x 60 sectors (192 x 102 x
192 m) around the camera: per brick empty, full or 512 bytes of bits, 108 MB. Its own workers (half
the ring pool's count, lowest priority) work sectors out from the generator and the log, nearest
columns first; a sector an op touches is worked out again from the new log and not served until
then. Collision reads ring 0, then the region, then far sectors; the edit ray walks the region before
the far walk (70 m: 0.02 ms). Values (colours) are not kept: island pieces past ring 0 read them from
the generator and the log on a worker (B3). Setting `sim_region`: off, 128, 192 (default), 256 m.

A first version made the region a second level-0 ring in RingSet's own format: exact, but 364 MB
(a byte per solid voxel). The design's 90 MB (SystemDesign 2.2) needs bits only.

`sim_probe` 8: built in 4.4 s at the start (headless, no other load); exact against generator + ops
on 331 sampled sectors (293 outside ring 0) and after a 100 m move (7.0 s to catch up all of it);
an edit 60 m away is in it 36 ms later.

## B8: island detection off the main thread (done)

Every carve's islands are found on a worker (the B3 path for all of them): sectors from the
simulation region where it has seen the log (its sector bits are shared and never changed once made,
so a worker reads them under a short lock), the rest generated from the generator and the log;
values brick by brick from the same. The pieces' Mask carve ops go into the per-frame edit budget.
Main thread per cut: ~3 ms -> 0.06 ms (edit_probe's tower; the fill takes 9-16 ms on the worker).
A piece appears a frame or two after the cut instead of in the same frame. `sim_probe` 11 checks
that detection reads the region.

## B7: debris (done)

- **Specks** (pieces under 64 voxels: voxels left touching only at an edge or corner, crumbs) are
  not bodies. `BodySet::land_speck` drops one straight down as it is until a voxel would meet the
  ground (level-0 occupancy: ring 0, the region, far sectors; it waits up to 2 s for a far sector,
  then stays where it was cut) and writes it there at once as Fill Mask ops. No flight is drawn
  yet: crumbs vanish and appear on the ground (dust and flying crumbs are S2/V8, P3a).
- **Over the body cap** (32) the body most at rest, then the oldest, leaves the Jolt world, is drawn
  where it stopped, and is written back there (voxelized on a worker) instead of being deleted.
  Only a body that falls out of the world (200 m below its cut) is lost.

`debris_probe` 4: a 45-voxel speck drops 5 voxels onto the ground below it with its shape and every
voxel (0.3 ms main thread); with the cap at 1, two cut towers keep all 2 x 37,600 voxels, one of
them written back early, none dropped.

