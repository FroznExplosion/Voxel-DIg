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
| B4 | **Log compaction ("baking")** | The GPU holds at most 65,536 ops and 2M mask words; past that far rings miss ops and islands stop. A sector job's op list is capped too (GEN_OPLIST_MAX). Plan: per-sector voxel deltas replace old ops in regions the log covers densely (CPU: sector delta store; GPU: a delta pool the generator overlays), and the ops they replace leave the GPU list | Next |
| B5 | **Per-voxel deltas as an op kind** | Settled debris and single-voxel paint are written back as Mask ops today (a box of bits per piece); B4's delta store makes them cheap | With B4 |
| B6 | **Simulation region 192 m** (D15) | Ring 0 (51 m) is the only full-detail CPU data; physics, islands and editing use far sectors past it, generated on demand. A larger CPU region (or a bigger far-sector cache) for water and machines | After B4 |
| B7 | **Debris as particles** (S2, S5) | Specks (voxels left touching at an edge) become bodies; 32 bodies at most, the oldest dropped with their voxels lost | Before P3b |
| B8 | **Island detection and detach off the main thread near the player** | 2-5 ms on the main thread for a tower (far ones already run on a worker) | With B7 |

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
