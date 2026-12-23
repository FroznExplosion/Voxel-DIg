# Handoff: bigger falling pieces (2026-12-22)

**All five steps are done (2026-12-23).** What follows is the plan as it was; what runs is in Status.md.

Read CLAUDE.md first, then this. Background: [IslandPlan.md](IslandPlan.md) (how pieces work today),
[BackendPlan.md](BackendPlan.md) B4 (Delta ops), B7, B8, [PlanetPlan.md](PlanetPlan.md) section 17,
[ShattergridNotes.md](ShattergridNotes.md).

**Goal:** a cut-off piece of up to 16 M voxels and 51 m falls, is drawn, lands and becomes terrain again,
with no voxel lost and no long frame. Today a **solid piece over 3.2 m across** hangs in the air:
`IslandLimits.max_voxels` is 262,144 = 64^3, and it is reached long before the 12.8 m extent.

**Do not just raise the limit.** Past about 4 M voxels (a solid cube of 7-8 m) a piece would fall
invisibly, and one lying at a slant could not be written back. Raise it last (step 5).

## What was measured

A headless harness compiled `core/islands`, `rings`, `far_terrain`, `terrain_gen`, `edit_ops`, `occupancy`
and the text of `voxelize` from main at f8e74ea (g++ 13 -O2, a 4-core cloud Linux machine, seed 1), cut
pieces out of the real generated ground with box carves and ran them through our code. **Counts are
exact. Times are for scale only: measure again here.** No Jolt, GPU or Godot was run.

| Piece | Voxels | Find (fill + fetch) | Carve mask words | Object pool | Collision boxes | Write back at 80 degrees |
|---|---|---|---|---|---|---|
| 3 x 5 x 3 m | 0.34 M | 21 ms | 6,480 | 1.4 MB | 583 | 56 k words, 23 ms |
| 5 m cube | 0.98 M | 26 ms | 23,200 | 4.0 MB | 2,282 | 284 k, 71 ms |
| 8 m cube | 4.23 M | 146 ms | 123,840 | **17.2 MB** | 9,375 | **1.33 M**, 443 ms |
| 10 m cube | 8.39 M | 179 ms | 260,000 | **34.2 MB** | 15,211 | **3.17 M**, 982 ms |
| 6 x 30 x 6 m | 8.66 M | 228 ms | 160,080 | **34.6 MB** | 5,018 | **3.91 M**, 1,254 ms |
| 6 x 45 x 6 m | 13.05 M | 252 ms | 226,800 | **51.9 MB** | 4,270 | **9.65 M**, 2,366 ms |

Sizes are the cut's; the tops follow the slope, so the 10 m cube's box is 10 x 16 x 10 m. Bold is past a
limit: the pool holds 16 MB, the log 1,048,576 mask words (`GEN_MASK_UINTS / 2`). The
10 m cube is already past the second lying flat (1.67 M words). All of these times are worker times.

- **Detection is not the problem.** With the limits at 2^24 voxels and 1,024, a 1 m dig in flat solid
  ground costs 0.24 ms of fill against 0.10: the fill still meets the extent limit fast. An actual 10 m
  piece costs ~40 ms of fill. No new algorithm is needed yet.
- The masks are big because each is a whole box of bits, and a settled piece writes one per value (11
  values in natural ground). In a per-brick form like `EditDelta`'s, the 10 m cube with its values is
  **4.2 MB instead of 34.2**, the 45 m tower 6.2 instead of 51.9.

## Three ways it fails quietly today

1. `run_objects`: a grid over `POOL_UINTS` is skipped (`objects_skipped`): the piece is solid but unseen.
2. `take_far_islands`: with no mask room it `break`s; that piece and the rest of that cut stay in the air,
   and nothing looks again.
3. `BodySet::update`: a body that cannot be written tries again after 300 frames; one evicted over the
   32-body cap is **deleted** ("it is lost").

## Steps (each probed, measured and merged alone)

**1. Say when it fails.** *(Done 2026-12-22, see Status.md. `big_piece_probe` follows `IslandLimits`: a piece within
them must land with every voxel, one past them must be refused and counted, so raising them in step 5 turns the
same table into the gate. The look for pieces over the limits, `RingSet::start_look`, stops by itself once
the limits reach `look_limits()`.)* Counters for pieces refused by size, by mask room, by pool room, and lost;
show them on F1. New `big_piece_probe` (headless, CPU rings) with the pieces above, first with today's
limits so it records the failures. Refusals from (2) are kept and tried again after a compaction; (3)
keeps the body frozen until it is written.

**2. One Delta op per piece.** *(Done 2026-12-22, see Status.md for what each piece takes. `GEN_PIECE_UINTS` is 2^22:
the 45 m tower needs 2.3 M of its 4.2 M uints, and a piece without room waits for a compaction. Still open for step 5:
the compacted head holds 8.4 M uints (`GEN_DELTA_UINTS`), about four such towers lying at a slant; past that
compaction fails and pieces stay refused.)* Cutting loose and settling both become one `EditShape::Delta`: carve is
kind 2 (or kind 0 with value 0 for a whole brick), settling kinds 0, 1 and 3. That ends the one-op-per-value
masks and the 16-value limit. The lookup is already general (`eop_delta_lookup(base, ...)`,
`EditDelta::lookup`), but these assume one Delta at the log's base, or Mask ops only:
   - `emit_gpu_ops` (a Delta's head always points at the compaction area) and the GPU buffer: put small
     Deltas' uints where mask words go now;
   - `step_compaction` and `EditLog::compact`; `mask_words()` accounting; the save format (keep loading
     old saves);
   - `add_edit`'s journal (`shape == Mask`), `add_ops_raw`, `play_mask_edits`, `planet_remap_mask`.
   - Then size `GEN_MASK_UINTS`: a 10 m piece is about 1 M uints lying square, more at a slant. 2^22 or 2^23 (16 or 32 MB)
     are the candidates. Report the GPU memory.

**3. The same brick form for `BodyGrid` and the pool.** *(Done 2026-12-22, see Status.md. The form is `core/body_grid.h`,
the ray through it `shaders/object_grid.glslinc`, the wait for the GPU `RingSet::take_offered`. Still open for step 5: a
planet save holds a falling piece in the old form (a bit per voxel of its box and 4 bytes per solid voxel, so about 60 MB
for 13 M voxels): give it the bricks as a part of its own and keep reading the old one. A piece that still waits for room in
the pool when the planet is saved is saved as ground: loaded, it hangs until it is dug at.)* Uniform bricks are one record, others bits plus
4-bit palette indices. The objects pass steps over empty 16^3 bricks whole; today it walks voxel by voxel
through the box. Split uploads over frames (one 34 MB `buffer_update` is a long frame), and **carve the
piece out of the world only once its grid is on the GPU**, so it is never missing from the picture.

**4. Collision boxes.** *(Done 2026-12-22, see Status.md: **no coarser cells**. The boxes a piece has make no difference:
174 (20 cm cells) or 30,139, the 45 m tower's contacts took the same 16 ms to find. Jolt looked at every ground box
inside the piece's upright bounds; `core/compound_collide` looks only at those that meet its turned box, for the same
contacts. Pieces keep their exact 5 cm boxes, so nothing sinks in or floats, and mass is exact. `piece_boxes_probe` measures it.
What follows is the plan as it was.)* Measure first: step time for bodies of 583, 2,282 and 15,211 boxes resting on
natural ground and toppling. If it hurts, use coarser cells for big pieces. Boxes for cells at least
half full:

| Cell | 3 m cube | 5 m cube | 10 m cube | 6 x 30 x 6 m |
|---|---|---|---|---|
| 5 cm | 582 | 2,282 | 15,211 | 5,018 |
| 10 cm | 120 | 420 | 3,283 | 1,049 |
| 20 cm | 25 | 90 | 752 | 252 |
| 40 cm | 10 | 29 | 192 | 68 |

   Shattergrid settled on 64 boxes a body on its own test map; do not copy the number, find ours. Shrink
   each box to the voxels in it, or invisible ledges hold pieces up. The cost to watch: a coarse piece
   comes to rest up to about a cell into or off the ground, and is then written there. Mass should stay
   exact: give Jolt the mass and inertia from the voxels, not from the boxes.

**5. Raise the limits in stages:** *(Done 2026-12-23, see Status.md. The gate below is met: `big_piece_probe`, `--fall --big`,
`--planet-shots --part=big`. The wait for `fresh` collision is 0.4 s for the 45 m tower. The compacted head's 8.4 M uints were left
as they are.)* 1 M, 8 M, then 16 M voxels with `max_extent` 1,024, running the
probes at each. On the way:
   - `voxelize` walks the whole turned box and looks up every world voxel; walk the piece's bricks
     instead. `BodySet` has one worker by default, so a 2 s write-back holds up every new piece's shape.
   - A body waits until all collision around it is `fresh`; time that wait for the 45 m tower.
   - `max_islands` 16: a big cut can leave more pieces than that. What is left over must not hang.
   - `island_probe` scene 3 (a slab past the budget) expects "anchored". Resize the scene to pass the
     new limit; do not drop the check.

## Gate

- `big_piece_probe`: every piece in the table becomes one body, lands, and is written back; voxels in the
  world before = after when it settles unturned, within 2% when turned; nothing refused or lost. The same
  after a save and load, and across a compaction while it falls.
- `--fall` with a 10 m cube and the 30 m tower toppled: windowed, uncapped, quiet machine: **no frame over
  20 ms** from the cut to the write-back, and the picture has the piece in every frame. The 45 m tower:
  mean 60 fps, worst under 33 ms (SystemDesign 12, P3a).
- Small pieces no slower: `body_probe`, `debris_probe`, `island_probe`, `edit_probe`, `far_probe`,
  `compaction_probe`, `gpu_ring_probe`; `--planet-shots` parts `fall` and `bodies`, and a 10 m piece
  carried through an area switch.
- Status.md entry, PerfAndVisuals S3, S4 and S5 updated.

## Not in this handoff

- **Breaking on impact.** *(Done since: [BreakPlan.md](BreakPlan.md).)* A 10 m cube will land whole and look odd. It is the natural next step: it needs
  bodies that can be cut while they move, and step 3's bricks make that cheap.
- **Stress (P3b).** A tower on a one-voxel neck still stands.
- Tile lists or a tree for the objects pass, unless step 3's timing asks for one.

## Decide with the user

*(Not needed: step 4 kept the 5 cm boxes.)*

Step 4, if coarse collision is needed: how far a big piece may visibly sink into or float over the
ground (10 cm and 20 cm cells are the likely choices). Show pictures of both.
