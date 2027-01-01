# Water plan (Phase 5, Handoff-Phase2 priority 6)

Written 2026-12-11. Asked: water that works like brickcity's mine world
(`scenes/terrain_test.tscn` → `mine_world.gd`, `BrickFluid`; brickcity Docs/MineWater.md,
MineWaterNext.md), and whether that is feasible at Voxel-DIg's 5 cm scale. SystemDesign.md row 34
(fluid is a sparse layer, not a terrain material), 12 (P5 gate: "a dam breach floods a valley at
60 fps"), PerfAndVisuals D8, S8, V15.

## 1. How brickcity's water works (what to mimic)

- **A layer on the terrain grid, not a material.** Its own sparse grid; terrain sees water as air,
  water sees terrain as solid or open. Re-meshing ground at 10 Hz was impossible; the same holds
  here for the edit log (an op per water move would flood it).
- **Cell = 1 stud x 1 brick (0.35 x 0.42 x 0.35 m)**, a level 1..6 half-tiles inside it, 16 bits.
- **Two kinds of water:**
  - *Infinite / fed* (sources, flowing, falling): Minecraft's rules. Down first; sideways to a
    neighbour whose floor is below this water's top; level by distance from the source (reach 5
    studs); toward the nearest drop within 8 studs; cut off, it dries back. Seas, lakes and rivers
    are flat source cells from the generator (a function: nothing stored until disturbed); waves are
    drawing only.
  - *Finite / still* (spills, ponds, buckets, rain): whole units, conserved exactly. Down as far as
    there is room; sideways one unit only to a neighbour **two or more units lower** (so a 1-unit
    film stops spreading); thin films dry after 15-45 s; a calm body is levelled as one body (flood
    fill, count units, refill from the lowest floor).
- **Only what changed runs:** an active set (a changed cell wakes its 6 neighbours), 10 Hz on a
  worker, gather form (each cell computes its own next state, order-free), 64k cells a tick budget
  nearest first; past the sim ring (~90 m) sections freeze with their pending wakes. A calm world
  costs 0.03 ms a tick.
- **Measured** (brickcity, 2026-11-24): rules 186 ns a cell (still) to 776 ns (flowing); a 10k-brick
  spill's busy tick 28 ms mean, 89 ms worst, **two thirds of it meshing**. Sections 48 KB where water
  was changed; far water a frozen flat mesh, then the generated sea sheet.

## 2. Feasibility at 5 cm

Cells per cubic metre: brickcity **19**; Voxel-DIg at 5 cm **8,000 (412x)**; at 20 cm 125 (6.4x); at
40 cm 16 (0.8x).

| The same water | brickcity cells | 5 cm voxels | 20 cm cells | 20 cm columns (2.5D) |
|---|---|---|---|---|
| a bucket (~0.15 m^3) | 3 | 1,200 | 19 | ~4 |
| a pond 10 x 10 x 1 m | 1,900 | 800,000 | 12,500 | 2,500 |
| the P5 gate: a valley 100 x 30 x 5 m | 290,000 | 120 M | 1.9 M | 75,000 |

- **A per-voxel copy of BrickFluid at 5 cm is not feasible.** At brickcity's 186-776 ns a cell, a
  pond spreading is 0.15-0.6 s of rules a tick, a valley minutes. Bit-parallel rows (64 voxels an
  instruction, D7) win ~30-60x, still too slow for the gate and the "2 units lower" rule needs column
  heights, which bit rows do not have.
- **A 3D cell grid at 20 cm** fits spills, cave pools and buckets (thousands of cells) but not the
  gate (1.9 M cells).
- **Water is almost always a sheet on a floor:** its state is a top height over a floor, per
  column. Simulating **columns** makes the cost follow the area, not the volume: the valley is
  75,000 columns at 20 cm, ~15 ms of rules a tick at 200 ns a column, about a quarter of
  brickcity's spill. **Feasible**, with the same active set and budget.
- **What costs brickcity two thirds of a tick (meshing) does not exist here:** the march draws
  water from the layer on the GPU (rule: voxels are never meshes). The cost moves to uploads (a
  few bytes a column) and to the march.

So: **same rules and same two kinds as brickcity, applied to 20 cm columns with 5 cm levels**, plus
3D only where columns cannot describe it.

## 3. The design

### 3.1 Units and storage

- **Column = 4 x 4 level-0 voxels (20 cm, a leaf's footprint)**; heights in level-0 voxels (5 cm),
  so a water top lines up with the terrain's 5 cm steps. A 3.2 m sector holds 16 x 16 columns.
- A column holds up to **2 water spans** (floor, top, kind, distance/timer: 8 bytes each), for a
  pool in a cave under a lake. Over 2 spans the rest is not simulated (rare; noted).
- **Floor** of a span: from ring 0's occupancy rows (`SectorOccupancy`, already snapshotted for
  collision): the highest solid voxel under the span across the column's 16 voxel columns. Water is
  drawn in every open voxel of the column below its top, so a bumpy 5 cm floor under 20 cm water
  shows no gaps; volume is counted in column units (16 voxels a unit), exactly conserved.
- **Water sectors** are made only where water changed (8 x 256 x 2 = 4 KB each), on the sim region
  (D15, 192 m on Low). Saved as differences from the generated water, as brickcity does.

### 3.2 Generated water (free)

- A **sea level** in the generator (new: today's terrain has none) and later lakes in basins. A
  voxel is generated water when it is open, under the level and its column's surface is under the
  level. CPU `terrain_gen` and GLSL `terrain_gen.glslinc` both, bit-exact like the terrain, so far
  rings draw the sea with no storage and no simulation.
- Caves sealed against the sea (brickcity 9): no cave air within a few voxels of a sea column under
  the sea level.

### 3.3 The rules (brickcity 4.1 and 4.2 on columns, 10 Hz, a worker, gather form)

- **Fed water** (sources, flowing, falling): Minecraft's rules, reach and level-by-distance in
  columns (reach ~2 m, levels in 5 cm). Falling water is a span whose floor is open: it drops a
  column's height (20 cm) a tick, 2 m/s (Minecraft is ~4 m/s; two steps a tick if it looks slow).
  Cut off, it dries back (R6). Bodies of sources are flat and never move (R1).
- **Finite water:** down first (into the span below through an open floor); sideways one unit to
  a neighbour whose top (or floor if dry) is **2 or more voxels lower** (a 5 cm film stops, R5);
  films one voxel deep dry after 15-45 s, hashed per column; edge distance so spills thin outward
  only (brickcity 4.2.6); calm bodies levelled as one body (MineWaterNext 4).
- **Floods** are the same rules on more columns. A breached lake is a body of sources (infinite)
  or a finite body; the valley below fills column by column at the budget's pace: far water slower,
  never a slow frame.
- **When the ground changes:** an edit op wakes the columns it touches (`touches` already exists)
  and rereads their floors from ring 0; a carve under water lets it fall; a fill into water deletes
  finite water there (brickcity 4.3). Islands: a body falling into water wakes it (no buoyancy yet).
- **Active set and budget:** 20k columns a tick at first, nearest the player first; sectors past the
  sim region freeze with their wakes. Main thread: commands in, finished state out, never a wait
  (`is_task_completed`).

### 3.4 Drawing (V15)

- The CPU uploads changed water sectors' columns (top, floor, kind: 4 bytes a column) into a sparse
  GPU water buffer indexed like the ring-0 slots; generated water needs nothing.
- **The ring march** treats water as a second surface: in a sector with water, before stepping a
  node it tests the ray against the water tops of the columns it crosses (a 2D DDA over 20 cm
  columns, heights in 5 cm). At the first water hit it shades the surface (fresnel tint, animated
  top normals, sun glint), then marches on through the water to the terrain and tints by the depth
  travelled (absorption) - one more march segment for water pixels only.
- Far rings: generated water from the function; changed water past ring 0 as a per-sector top
  summary (frozen, like brickcity's far mesh), drawn as flat 20 cm-to-coarse quads in the march.
- Velocity for TAA from the water's animated normals is zero (the surface does not move); flowing
  water scrolls its normal map.

### 3.5 What it does not do (at first)

Pressure (U-bends), waves on finite water, buoyancy of bodies, mixing fluids (lava later uses the
same rules and a table, as brickcity), water in more than 2 spans a column.

## 4. Build order (each with its probe and timing)

1. **Water sectors and the column rules on the CPU** (**built** 2026-12-15, section 6), headless: `water_probe` (a bucket spill
   thins to 5 cm and dries; a pit fills level; volume conserved to the unit; a cut-off stream dries
   back; nothing moves in a calm world); `water_bench_probe` (rules ns a column, busy-tick ms for a
   pond spill and a valley breach, a calm tick).
2. **Drawing ring-0 water in the march** (**built** 2026-12-15 as a pass after the march, section 7)
   (surface, see-through, depth tint) and an upload budget;
   windowed shot pass; GPU ms uncapped.
3. **Sources and flowing water** (**built** 2026-12-15, section 8), springs, buckets (place, scoop), the player swimming (Jolt
   character in water: slower, floating).
4. **Generated sea level** (**built** 2026-12-16, section 9) (CPU + GLSL bit-exact, `gpu_gen_probe` covers it), far drawing.
5. **The P5 gate:** a dam breach floods a valley with no frame over 20 ms (**built** 2026-12-17,
   section 10: finite water with momentum, the `--flood` pass).

**A/B before committing to 20 cm** (memory: build cheap options behind flags, keep the best):
columns of 10 cm vs 20 cm vs 40 cm in `water_bench_probe` and by eye in the shot pass, and a
bit-row 3D variant for cave pools if spans prove too limited.

## 5. Risks

- **Spans:** caves under lakes and water on overhangs need more than one span; 2 per column is a
  guess. The probe counts how often a column overflows.
- **The march:** water adds a test per sector and a second segment per water pixel; budget it in
  the uncapped fly (target under 0.5 ms with a lake in view).
- **Floor sampling cost:** reading ring 0 occupancy for every new column (brickcity's column reads
  were the flood front's cost: 10-13 us each). Ours are bit rows already in memory: estimate <1 us.
- **20 cm columns on 5 cm terrain:** a stream down a slope steps every 20 cm horizontally. Judge by
  eye in step 2; 10 cm columns cost 4x.

## 6. Step 1 as built (2026-12-15)

`core/water` (WaterSim), `godot/voxel_water` (VoxelWater), `water_probe` 33 checks (11 at each of
10 / 20 / 40 cm), `water_bench_probe` 9.

**Where it differs from section 3:**
- **Tiles, not 3D sectors:** water is kept per sector *footprint* (3.2 m x 3.2 m, all heights): a
  column's spans can be at any height, and a stream down a cliff needs no sector-to-sector handoff.
  Ground is read per 3D sector through a callback (the box ground in the probes; the simulation
  region next) and kept as one 64-bit blocked mask per column per sector (2 KB a sector at 20 cm).
- **Head-driven flow:** finite water moves `diff / (N + 1)` to each of its N neighbours two or more
  lower, capped when applied so a receiver never rises above its giver (several givers into one
  low column overshot and sloshed for ever with a plain `diff / 2`). One unit a tick (brickcity's
  rule) left a breached lake draining for hours.
- **Thin outward by an edge distance:** a column two deep among 5 cm films had nowhere to go (every
  neighbour one lower) and stood until the films dried. Each shallow span keeps a distance to the
  spill's dry edge (one relaxation step per tick, stored per column); a unit may move one voxel down
  only to a neighbour nearer the edge. Deep water is "far" and never does this.
- **Every 5 cm film dries**, a pond's shore film too (once). Keeping shore films wet left a 2-deep
  column among films stuck for ever.
- **Fed water:** a drop at least as high as flowing water is deep (20 cm) restores full strength
  (Minecraft's falling water); a smaller drop keeps it; the level costs one. Fed and finite water do
  not mix yet: each stops at the other (step 3).
- **Lateral water lands at once:** water spilling over an edge is put on the floor of the column
  below it, not dropped a column a tick (only water left in the air by a carve, or a bucket, falls).
  A waterfall to draw is step 3's.

**A/B (water_bench_probe, one thread, 20,000 columns a tick).** Clean run 2026-12-15 21:05 (no other
Godot running). The first table was taken with the editor open, and before step 1's last rule change
(deep water never thins outward), so its fronts were slower; it is replaced.

| | 10 cm | **20 cm** | 40 cm |
|---|---|---|---|
| rules, ns a column (spill / breach) | 344 / 308 | 341 / 305 | 350 / 330 |
| pond spill (10 x 10 x 1 m), tick mean / worst | 5.7 / 7.8 ms | 3.3 / 5.1 ms | 1.9 / 3.1 ms |
| valley breach, tick mean / p95 / worst | 5.4 / 6.9 / 19.3 ms | 3.4 / 4.8 / 7.5 ms | 1.8 / 2.8 / 4.7 ms |
| breach: columns over the budget (carried) | 6,111 | 0 | 0 |
| breach: flood front at 20 s / 40 s | 4.4 / 5.3 m | 12.0 / 20.4 m | 24.0 / 29.6 m |
| bucket: lands / all 5 cm / dry | 1.0 / 4.4 / 50 s | 0.5 / 1.8 / 46 s | 0.3 / 0.7 / 36 s |
| a calm tick (settled pond, full lake) | 0.0002 ms | 0.0002 ms | 0.0002 ms |
| water pass GPU, pond in view (step 2) | - | 0.30 / 0.39 ms | 0.18 / 0.27 ms |

- The cost a column is the same at every size, so a tick costs what the area costs: 10 cm is ~1.7x
  20 cm a tick (4x the columns, but the budget caps it, which slows its fronts: 5.3 m in 40 s), 40 cm
  is ~half. All fit a 10 Hz worker by a wide margin; a calm world costs nothing at every size.
- **20 cm stays the default.** 10 cm saturates the budget in a breach and moves floods at a crawl;
  40 cm is cheaper and faster, but by eye (step 2's shot pass, shots/water_above_40cm.png) a stream
  breaks into coarse blocks, edge columns straddling a pit's wall leave water on its rim, and a
  pond's one-voxel level steps show as stair-shaped highlights. The column size stays a setting of
  `VoxelWater.create`.
- **Finite floods are slow at every size** (20 m in 40 s at 20 cm): without momentum, water spreads
  like heat. The P5 gate's breach should be a body of sources (section 3.3, fed water moves a column
  a tick: 2 m/s at 20 cm), or finite water needs flow that remembers its speed (virtual pipes:
  2 bytes an edge) - to decide at step 5.
- No column needed a third span in any scenario (`overflow_refused` 0).

## 7. Step 2 as built (2026-12-15)

`godot/voxel_water` (`attach_rings`, `frame`, uploads), `shaders/voxel_water.glsl`, the renderer's
water pass, `water_ring_probe` 7, the `--water` shot pass 4 (`tools/shots/water_pass.gd`), keys B and
N (pour 1 m^3, put or take away a spring).

- **The ground is the simulation region** (`SimRegion::get_current` with the log's size): a sector an
  edit touched is not served until the region has worked it out again, so water never reads the old
  ground. A wet column whose ground (or a neighbour's) is not served stays active and looks again next
  tick; water poured where the ground is not known yet is placed and settles once it is (falls,
  rests, or is displaced and counted). Without a region (setting `sim_region` off) water waits
  everywhere: it needs the region.
- **Edits wake water:** `frame` reads the ops appended since the last frame and calls
  `ground_changed` with each op's box (queued behind a running tick).
- **The worker:** `frame` starts a tick every 100 ms and polls it; commands given meanwhile queue.
  Main thread: 0.004 ms a frame (`water_ring_probe`).
- **Uploads:** a 16 x 16 window of water tiles around the camera, one GPU slot each
  (`gpu_layout.h`, "Water"): a tile whose version changed is packed (2 KB at 20 cm) nearest first,
  256 KB a frame at most; a calm world uploads nothing.
- **Drawing is a pass of its own, not in the march** (3.4 put it in the march): after the march and
  the objects pass, before the composite, it reads their depth, walks the ray over water columns in
  2D (a dry tile in one step) and shades the first water box nearer than that depth: the terrain
  behind tinted by the depth travelled, fresnel sky, animated top normals (flowing water scrolls),
  a sun glint, the march's fog. It writes the water's depth, normal and velocity. The march is
  unchanged, and a frame with no water near the camera skips the pass.
- **Span packing:** bottom 20 bits (signed: the terrain near the spawn is ~645 m high, voxel 12,900,
  past 16 bits' 1,638 m), depth 10 bits (deeper water drawn 51 m deep), kind 2 bits.
- **Cost** (RTX 3070 Ti, test window 1280 x 800, internal 857 x 536, uncapped): the water pass 0.30 ms
  with a pond below the camera, 0.39 ms grazing, 0.09 ms with no water in view (target 0.5 ms).
- Not yet: far water (past the uploaded 16 x 16 tiles: ~25 m), foam at edges, waterfalls drawn
  falling, underwater fog and light (inside water the view is only tinted), reflections of terrain.

## 8. Step 3 as built (2026-12-15)

`core/water` (flow_dirs, take_finite, raycast, finite water into fed), `core/physics_world`
(swimming), VoxelWater (`raycast`, `scoop`, `pour_units`, `surface_at`), VoxelPhysics
(`set_water`, `get_player_submerged`), the bucket on **B** and springs on **N** (EditTool).
`water_probe` 57 (step 3 adds 8 a size), `water_ring_probe` 10 (swimming 3).

- **Toward the nearest drop** (Minecraft; brickcity's 8 studs): fed water on the level (or a step
  up) pours into a neighbour only if that neighbour is on a shortest way to the nearest drop within
  reach (R_ columns, 2 m), found by a breadth-first search over the columns open on the same floor,
  each labelled with the first step(s) that reached it; no drop within reach: all round. A drop is a
  neighbour open at the water's floor whose own floor is lower (any step down). Worked out once per
  (column, floor) a tick, only for fed water that pours (a calm stream asks nothing). An edit wakes
  fed water up to R_ columns around it, since a new hole or wall changes the way.
  - Consequence: a spring on a ledge runs off the nearest edge, not the one the player meant; the
    step-1 staircase in `water_probe` needed walls for its stream to go down the steps.
- **Finite into fed:** finite water higher than a neighbour's fed water runs into it (the usual
  head-driven share, no thin moves) and is gone, counted in `units_absorbed`: a pond beside a lower
  stream drains into it; a bucket poured into a stream is lost in it. **Fed into finite is not
  built:** a stream stops at a pond's edge, and a spring does not fill a pit (it spreads 20 cm deep
  over the pit's floor, as Minecraft's). Topping a pond up to the stream's level was considered and
  left out: where the pond overflows, it would make finite water without end, a world that never
  goes calm and uploads every tick.
- **Buckets:** one bucket is 1 m^3 (500 units at 20 cm). `take_finite` takes exactly what it asks
  from the whole connected body, from the top down (the cut level by binary search, then one unit a
  column until exact), so the level drops evenly; counted in `units_scooped`. Fed water fills the
  bucket and is never used up. Pouring puts the units over a square about 1 m across, 1 m above the
  aimed point (it falls). The CPU water raycast walks columns in 2D as the water pass does.
- **Swimming** (in `PlayerCharacter::step`, so no script changes): s = the share of the 1.8 m body
  under the surface over the player's column (`surface_at`, read between ticks, else the last answer
  for that column). Gravity times (1 - 1.6 s): the body floats at s = 0.625 (chest deep, eyes 0.5 m
  out); vertical drag 3 s per second; walking speed times (1 - 0.5 s), steering at 4/s; Space held
  past s = 0.3 swims up at 2.5 m/s; afloat, nothing sticks it to the floor. Measured in a 2 m pool:
  floats 63% under, 2.3 m/s for 4.5 asked, rises 0.85 m in half a second with Space.
- Not yet: waterfalls drawn falling (lateral water still lands at once), fed water filling ponds,
  bodies floating, underwater fog and light (inside water the view is only tinted), the bucket drawn.

## 9. Step 4 as built (2026-12-16)

`core/terrain_gen` (+ `shaders/terrain_gen.glslinc`, `gen_bricks.glsl`, `gen_sectors.glsl`): the sea
level, sand, caves sealed; `core/water` (the sea in the sim, the wet-tile set); VoxelWater (the sea in
`raycast`, `scoop`, `surface_at`; the tile table and pool); `shaders/voxel_water.glsl` (the sea
plane, the table, the water's box). Probes: `gen_probe` 18 (2 new), `gpu_gen_probe` 8 (sea bricks
added to its comparison), `water_probe` 75 (6 new a size), `--water` pass 11 (7 new).

- **Sea level 180 m** (`SEA_LEVEL` 3600 voxels). The spawn is on a 650 m mountain; within 2 km 13% of
  the land is under the level, within 10 km 57%: sea with islands below the mountains. A voxel is
  sea when it is open, under the level and at or above its column's generated surface, and that
  surface is under the level (3.2): basins under the level inland are sea too, at the same level.
- **Generator** (bit-exact on both sides, `gpu_gen_probe`): the top voxel is sand (two shades) where
  the surface is under the level + 1.5 m (beaches and the sea bed; steep ground stays cliff rock);
  no cave voxel is open under the level in a column whose surface is under the level + 3 m, so the
  sea never meets a cave (3.2's seal, without neighbour reads: slopes are gentle enough that a
  column 3 m up is several columns from the water).
- **In the simulation the sea is still a function** until something wakes a column: then
  `sea_fill` makes the column's open run at the level a SEA source (SOURCE, aux 1) from its floor up
  to the level, absorbing finite water in that run (counted), **quietly** (its neighbours are not
  woken, so the sea is never filled in as a whole: a dug channel makes 4 sea columns beside it).
  Ground open at the level beside the sea, a generated sea column or a sea span (a channel dug from
  the shore below the level), **joins the sea** a column a tick (20 cm per 100 ms), all the way along:
  the sea fills a dug channel to its own level rather than 20 cm of flowing water (Minecraft's way
  would leave a step at the shore). Bounded: only dug ground is open at the level beside the sea.
  A dry column beside the sea whose ground is being rebuilt after an edit stays active until its
  ground is there (the `--water` pass's trench found that it was dropped).
  - Consequences: sea columns are sources, so the sea cannot be drained or pumped out. A dug channel
    cut off from the sea becomes a pond (section 22); a walled-off part of the generated sea stays sea.
    Sea deeper than the ground scan (51 m) is never simulated, only drawn.
- **Buckets and swimming** read the sea as the function where it was never simulated: the water
  raycast hits the plane where the column under it is sea (`"sea": true`), a bucket fills from it and
  it never runs dry, `surface_at` gives the level over the sea bed (from 10 cm under it), so
  swimming works in the whole sea.
- **Drawn as a plane** in the water pass, out to the last ring: where the ray meets the level before
  what the march drew and the generated column there is under the level at the level of the ring
  drawing that place (the ring from the distance, the column's top as that ring's voxels make it), so
  the coast follows the coarse terrain far away. Ripples fade with distance (they shimmer at 1 km).
  The camera in the sea (a CPU test of the generated bed) tints the view up to the surface or the
  ground. Simulated sea columns coincide with the plane.
- **Far drawing of simulated water:** the 16 x 16 slots (25 m) became a 64 x 64 tile table (205 m,
  the simulation region) whose wet tiles point into a pool of 256 column slots (2 MB as before, plus
  the 64 KB table): the nearest wet tiles get slots. Ponds and streams are drawn up to 100 m away.
  Past the table (frozen water beyond the region) nothing is drawn yet: the per-tile top summary
  of 3.4 is not built.
- **The water's box:** the CPU uploads the box of every drawn span with the table; rays that miss it
  skip the column walk, the rest walk only through it. This made the pass far cheaper than step 2's:
  see Status.md 2026-12-16 for the numbers.
- Not yet: the per-tile summary for water past 100 m; foam, terrain reflections; underwater fog and
  light; waves on the sea; a sea under a cave roof (caves are sealed, so only dug ones).


## 10. Step 5 as built (2026-12-17): the pipes, and the flood

`core/water` (the pipes: `flow`, `flow_new`, `flow_resolve`, per-span `FlowRec`), VoxelWater
(`set_flow_substeps`, `debug_flow`, the pipes' stats), the column pool sized by the column size
(`gpu_layout.h` `water_slot_uints` / `water_pool_slots`), `water_bench_probe` (the breach with and
without the pipes), the `--flood` pass (`tools/shots/flood_pass.gd`, the gate).

**The decision (section 6's open question): the breach is a finite reservoir, and finite water has
momentum.**
- Not a body of sources: a source never drains (the lake would stand full behind a cut dam for ever,
  as the sea does), fills everything open below its level (the sea's join rule) and still moves a
  column a tick (2 m/s at 20 cm), with flowing water's 20 cm steps down a valley.
- Finite water without momentum spreads like heat: 20 m in 40 s (section 6), and a column can never
  pass more than its share of the head difference a tick.
- **Virtual pipes** (O'Brien and Hodgins 1995; Mei, Decaudin and Hu 2007 for terrain): one flux per
  edge between neighbouring runs, kept from tick to tick, accelerated by the difference in level and
  slowed by friction. A wave runs at sqrt(g h), so a front crosses many columns a tick, a lake
  drains through a breach at the speed the head gives it, and water sloshes and settles.

**The rules** (finite water only; fed water is a fixed level that takes water in, in whole units):
- **Nodes:** each resting finite span of an active column, and lazily each neighbouring run it can
  reach (its open run beside the water, its floor found as for the old rule), dry ground included.
  A node's ceiling is looked up only 64 voxels over its own water (more than a tick can add).
  Links are symmetric; a falling span, a run with no room for a span, or ground not known yet is a
  wall this tick (`wait`: the node looks again next tick). At most `flow_max_nodes` (400,000).
- **Substeps:** S = ceil(1.6 sqrt(g h) tick / dx), 2..16, h the deepest finite span this tick but at
  most `flow_depth_cap_m` (3 m): a wave crosses 0.625 of a column a substep (stable under 1/sqrt(2)
  in 2D). Deeper water drives its pipes as if no deeper than that allows (G h_up at most 0.39, about
  4 m at 20 cm): its waves run no faster. Without the cap one flooded shaft (35 m of water in a cave)
  made the whole flood take 15 substeps. 20 cm: 5 for a lake, 3 for a 1 m spill.
- **The flux on an edge** (one signed value, stored as the outflow of the giving side):
  q = q * (1 - dt (k0 + k1 / h_up)) + G h_up clamp(level_a - level_b, -h_up, h_up), with
  G = dt^2 g v / dx^2, h_up the upstream side's water above the sill (the higher of the two floors),
  k0 = 0.3/s, k1 = 0.03 m/s (shallow water slows more), clamped to the water above the sill on either
  side, and to the room under the receiver's ceiling (a flooded cave passage). The head is capped
  by the depth over a drop (water pours over an edge at the speed its depth
  gives, not the height of the drop). A pipe with under 0.01 voxel a substep and under half a voxel of
  head stops (a still pond is still).
- **Dry ground counts as a voxel deep** for the level its neighbours see: water steps onto dry ground
  only from two voxels up (the old rule's "two lower"), so a 5 cm film stops spreading and the films'
  thin and dry rules (section 6) finish it. **A column keeps its last voxel** (a pipe moves at most
  depth - 1); water landing on a dry column is funded to a whole voxel from its givers' spare, or the
  transfer is taken back and that pipe stops.
- **Exact conservation:** depths are whole voxels with a fraction (1/256) per span kept beside the
  flux (`FlowRec`, 20 bytes a span, only where water flows or a fraction is left); transfers are
  whole 1/256 units; fractions of spans that go are pooled and turned into dried units by the
  256. `count_finite` includes them: the probes' "volume conserved to the unit" holds.
- **With the old rule:** in pipe mode `decide` moves no finite water sideways except the thin rule
  (a 2-deep column at a still spill's edge), and not where the pipes are moving (a whole voxel moved
  there every tick kept a slosh going). Moving water is not dried or levelled (`level_body` waits
  until it is calm). `set_flow_substeps(0)` turns the pipes off (the old rule); -1 (the default)
  picks S as above.

**What it took (each found by `water_probe`'s pit at one column size):**
- Films pushing fractions into dry ground that were undone every tick (a pit never calm): dry ground
  a voxel deep, whole-voxel funding, cancelled pipes stop.
- Flux stored as 16-bit fixed point: its rounding fed energy in; floats.
- Nodes created mid-tick answered a substep late, which pumped ripples: the S rings a wave can reach
  this tick are looked up before the first substep.
- **Two one-way pipes per edge**, each driven by its own side's depth, pumped a counterflow (their
  sum grows by G (d_a - d_b)^2 a substep) that friction held only at 20 and 40 cm: at 10 cm a pit
  sloshed for ever with 0.3 voxel a substep each way on every edge. One signed flux an edge, driven by
  the upstream side.
- Cost: `decide` still scanned the neighbours of every column the pipes move (10 ms of a flood's
  tick; now 3); a ceiling search up through open sky for every node, up to the lake's level 30 m over
  the slope (half of a flood's tick: now 64 voxels over the node's own water; `masks()` keeps the
  layer it found last per tile).
- Found by the `--flood` pass: a flood that reached a cave under the mountain pushed water into its
  full passages every substep, and the write-back took it back in chains (a million fixes a tick);
  the room under a ceiling now limits a pipe (2,000 fixes a tick).

**The budget:** 100,000 columns a tick (was 20,000): the 20,000 nearest the focus are a 16 m circle at
20 cm, and the bench's front stopped at its edge (19 m at 10 s, 20 m at 40 s). 100,000 holds the
bench's lake and valley (83,000 columns). 10 cm needs 4x the columns and 2x the substeps for the same
flood: at 100,000 its busiest tick was 141 ms (the bench runs it at 40,000).

**The bench** (`water_bench_probe`, one thread, quiet machine 2026-12-17 01:33; a lake 30 x 30 m,
9 m deep, 4 m over a valley 30 m wide and 100 m long, its dam removed):

| breach, 40 s | 10 cm (40,000 a tick) | **20 cm** | 40 cm |
|---|---|---|---|
| pipes: front at 10 / 20 / 40 s | 12.1 / 12.1 / 12.1 m | 33.0 / 53.2 / 77.4 m | 35.2 / 58.0 / 79.6 m |
| pipes: lake left at 40 s | 92% | 72% | 71% |
| pipes: tick mean / p95 / worst | 27.8 / 31.2 / 34.0 ms | 16.3 / 23.1 / 24.5 ms | 3.5 / 4.5 / 6.1 ms |
| pipes: nodes, substeps | 52,000, 9 | 82,000, 5 | 21,000, 3 |
| old rule: front at 10 / 20 / 40 s | 1.7 / 5.0 / 11.3 m | 5.4 / 12.0 / 19.6 m | 12.8 / 24.0 / 29.6 m |
| old rule: tick mean / worst | 8.5 / 25.4 ms | 3.7 / 8.2 ms | 1.9 / 4.8 ms |

At 10 cm the budget holds the front (40,000 columns are an 11 m circle). The lake can lose 44% at
most (the water over the valley floor): at 20 cm 28% has gone in 40 s. A pond spill at 20 cm costs
8.3 ms a tick (was 3.3 with the old rule; 300 ticks, worst 12.6). A calm tick is still 0.0002 ms.

**The `--flood` pass** (`tools/shots/flood_pass.gd`, the gate): the flattest 24 x 24 m within 64 m of
the spawn with ground 3 m lower beside it (on the mountain, 650 m up), a rock platform with walls
5 m high, 22 x 22 x 4 m of water (1,918 m^3); calm, then 10 m of the downhill wall cut away; 40 s
with the water on its worker as in play, the camera beside the dam. Quiet machine, RTX 3070 Ti,
uncapped, 2026-12-17 01:31: **0 of 25,619 frames over 20 ms** (mean 1.54 ms, p99 1.91, max 5.33; the
39 frames after a picture or a read-back of the water's spans or stats, a shot pass's own, counted
apart); march 0.52 ms mean; water pass 0.32 ms mean, 0.98 max (440-456 tiles drawn); water uploads
205 MB in 40 s, up to the 256 KB cap a frame; water ticks 35.1 ms mean, busiest 57.8 ms (80,000
active columns, 93,000 pipe nodes, 5 substeps at the end); the front 7 m past the dam at 2 s, 40 m
at 10 s, 63 m at 20 s, 80 m at 40 s, down the slope and into a cave; volume exact (959,200 units).
Pictures: shots/flood_full.png, flood_2s.png, flood_10s.png, flood_20s.png, flood_40s.png.

**The column pool** is sized by bytes, not tiles: 2 MB of slots of n x n x 2 spans, 256 tiles at 10 cm,
1024 at 20 (was 256 at every size: a flood down a valley is ~400 tiles), 4096 at 40.

**Consequences:** water poured on flat ground spreads wider before it stops (the pit probe at 20 cm:
787 wet columns at the widest against 706), so more of it is left as films that dry: 56% of a 1.6 x 1.6 x 1 m
pour beside a pit against 35%. A flood leaves a 5 cm film on every column it crossed, and 80,000
columns stay active while those films run and dry (a flood costs the worker ~35 ms a tick for its
first minute). A body of water in a passage under a ceiling has no pressure: it fills what the
level reaches and no higher.
- Not yet: the 10 cm budget is the bench's own (the game is 20 cm); waterfalls drawn falling (done:
  section 11); a flood
  past the 100,000 nearest columns waits (its far front stops until nearer water calms).


## 11. Waterfalls and foam (2026-12-18)

`core/water` (`motion_word`, the third uint a column in `pack_tile`, `bump`), `core/gpu_layout.h` (the
pool's slots are n x n x 3 uints: 3 MB), VoxelWater (`debug_motion`; the water's box covers the sheets),
`shaders/voxel_water.glsl` (sheets, foam, ripples that drift). Probes: `water_probe` 87 (4 new a
column size), `--flood` 8 (1 new, and two close-ups after the timed part).

**What was wrong:** water poured over a drop had no water in between. The pipes move finite water
from a run straight into the neighbour's run at its floor (section 10), and fed water appears at the
foot of a drop the same way, so a breach over a 3 m edge was drawn as a pool up top and a pool below
with dry rock between. Flowing water scrolled its ripples one fixed way, and finite water never
scrolled.

**The motion word** (a uint a column, packed with the tile on the main thread between ticks, from
the spans and the pipes' outflows of the column and its four neighbours):
- **Falling in:** a neighbour's water rests above this column's water with a step under it (its
  bottom over the top of the column's highest span below it) and pours this way: finite water with
  an outflow toward this column of at least 0.02 voxel a tick, or fed water (a stream, a spring, not
  the sea) onto flowing water here. Bits 0-3 mark the edges, 4-11 the height from the landing span's
  top to the top of the water pouring in (the highest of them, up to 255 voxels), 12-13 the sheet's
  thickness (a quarter of a column for a trickle, a whole column for 4 voxels a tick or more; fed
  water by its depth), 14 which span it lands on.
- **Surface velocity** of the top span (bits 20-31, 0.25 m/s steps, up to 8 m/s): for finite water
  the net flux across the column's x and z edges (its own outflows and the neighbours' toward it),
  over the depth but at least 3 voxels (a film's flux over a drop would read as tens of m/s); fed
  flowing water 1 m/s toward weaker neighbours and drops; still water 0. A 1 m pond pouring off a
  2 m ledge runs at 2-6 m/s below it (a dam break's 2 sqrt(g h) is about 6).
- **Foam** (bits 16-19): 6 a metre of fall plus 3 per m/s over 1.5 m/s, up to 15.
- Calm water's word is 0. A tile is packed again when its motion words change: `mark_changed`
  bumps the tiles beside an edge column too (a neighbour's word reads it, at most once between packs
  through cached neighbour pointers), and the pipes' write-back bumps a tile whose outflows changed
  by 1/8 voxel a tick with no depth change.

**Drawing:**
- **Sheets:** in a column with water falling in, the walk tests a thin box against each marked edge,
  from the landing span's top up the fall's height. Its face is streaked (value noise stretched down
  the fall, drifting down at 3.5 m/s), clear water with white streaks of air, whiter the further it
  fell. Seen through, it is tinted by its own thickness only.
- **Foam and ripples drift with the water:** the four nearest motion words are blended at the hit (a
  bilinear weight over column centres; dry columns left out). The ripples and the foam pattern are
  sampled twice, half a period (1.2 s) apart, each moved by the velocity over its own phase and
  restarting while the other carries the look (a flow map), so they never stretch. Fast water
  ripples harder. Foam is a clumped noise thresholded by the foam amount, lit as a rough white
  surface by the sun and the sky.
- The sheets and the top foam live only in simulated water (the sea plane has none).

**Cost** (quiet machine, RTX 3070 Ti, uncapped): the `--flood` pass 0 of 23,459 frames over 20 ms
(mean 1.68 ms, p99 2.02, max 5.38; step 5: 1.54 / 1.91 / 5.33); the water pass 0.46 ms mean, 2.2 max
(0.32 / 0.98), with sheets at up to 1,437 columns at the dam's foot; uploads 335 MB in 40 s (205: a
slot is 3 KB at 20 cm, not 2, and outflow-only changes repack). `--water`: the pond 0.076 ms from
above, 0.105 grazing, 0.019 away (0.063 / 0.091 / 0.017). `--fly` frame mean 1.42 ms (baseline 1.44).
Packing a tile costs the main thread a neighbour read per column (inside `frame`'s 0.004 ms when calm).
The worker: `water_bench_probe` at 20 cm, a breach 18.3 ms a tick mean (worst 29.8), a pond spill 8.6;
the same build with the new tile bumps switched off read 19.2 ms, so the difference from step 5's
16.3 ms is the machine from run to run, not the bumps. Fronts and volumes are unchanged to the metre.

**Not yet:** a sheet hugs the edge (no arc out from the lip); spray, mist and splash particles;
foam that lingers and drifts after the water calms (it is the current state only); foam at shores
and on the sea; sheets for water falling in the air (a bucket poured from height is still a block
dropping 20 cm a tick).


## 12. Cheaper pipes (2026-12-18)

`core/rings` (`WorkerTeam`), `core/water` (the substeps on the team, `rest_known`, neighbour tiles kept,
the pipes' time split), VoxelWater (`set_flow_threads`). `water_bench_probe` 10 (new: the same water on
4 threads as on 1), the `--flood` pass prints the tick's split.

**What the flood's tick was spent on** (the `--flood` pass, 43.9 ms a tick at 35-40 s): substeps 18.6
ms, decide 10.2, making the nodes 8.8, write-back 3.6, fixes 1.7. Of ~80,000 active columns, ~65,000
are pipe nodes still moving (thin water running down the mountain) and only ~15,000 are films waiting
to dry. Letting films sleep (the handoff's guess) would have saved little. The game runs the same work
about 3x slower than the bench (a below-normal thread sharing the CPU with the uncapped frame loop
and the region's workers).

**The substeps on threads:** each phase of a substep works node by node from what the phase before it
left: levels and room; each edge's flux, by the lower node of a pair (both outflows) or the giver of a
one-way link; the outflows scaled to what the node can give; then **gathered**: each node takes off its
outflows and adds what its pair neighbours send it, and the few one-way links (`fone_`, made when a
neighbour's link already points elsewhere) are added after in the order they were made. So threads may
split the nodes any way and the result is the same: the bench's breach ends as the same water to the
hash on 4 threads as on 1. `WorkerTeam` (`core/rings`): a fork-join team (the tick's thread and 3
helpers below normal priority, asleep between runs) used from 16,384 nodes (`flow_parallel_nodes`);
`flow_threads` 4 (1: the tick's thread only). The gathered sum adds in a fixed order that differs from
step 5's scatter, so a flood's water differs in the last float bits from step 5's (fronts within 0.2 m).

**Tweaks on the tick's thread:**
- **Neighbour tiles kept:** `nbr()` across a tile's edge looked the tile up in the hash map every time
  (a quarter of all neighbour reads at 20 cm); each tile now keeps the four beside it (tiles are never
  freed). The largest single saving: decide 45% less, write-back 30%, a breach tick 20%.
- **Resting spans remembered:** a span found resting on the ground with no ground in it is kept per
  column with the tile's ground epoch (bumped by `ground_changed`); while the ground is unchanged decide
  and the pipes' seeds skip its ground checks (water only moves into open voxels under a ceiling). Spans
  resting on other water are looked at every tick (they fall when that water goes).
- Tried and taken out (no measurable gain): keeping each run's ceiling and each link's neighbour run
  per ground epoch; packing a node's substep fields into its first 64 bytes (kept: harmless). The node
  as `alignas(64)` made Windows Defender quarantine the DLL as a trojan (a heuristic false positive,
  `DLLHijack.MK!MTB`); the plain struct is not flagged.

**Measured** (quiet machine, 2026-12-18; tick ms mean / worst):

| | step 5 | now |
|---|---|---|
| `--flood` (the game, 20 cm) | 35-44 / 58-87 | 25.1 / 39.0 |
| bench breach 20 cm | 16.3 / 24.5 | 10.3 / 16.3 (1 thread: 15.6) |
| bench breach 10 cm (40,000 a tick) | 27.8 / 34.0 | 14.8 / 17.2 |
| bench pond spill 20 cm | 8.3 / 12.6 | 6.1 / 9.7 |

The `--flood` split now: decide 6.8, making the nodes 8.9, substeps 4.5 (on 4 threads), write-back
3.0, fixes 1.3 ms. Frames are unchanged (0 of 23,658 over 20 ms, mean 1.67 ms).

**Next, if the worker's cost matters again:** making the nodes is now the largest part (~22 ns a seed,
the rest linking neighbours: creating nodes, finding existing ones). Keeping the node graph between
ticks would remove most of it. Water under a ceiling still has no pressure.


## 13. Water past 100 m (2026-12-18)

`core/gpu_layout.h` ("Far water"), `core/water` (`pack_far`), VoxelWater (the far table and pool,
`take_far_uploads`), the renderer (a third water buffer, binding 7; flag bit 3), `shaders/voxel_water.glsl`
(the far walk). Probes: `water_ring_probe` 11 (1 new), `--water` 16 (2 new: the pond from 230 m).

**What was wrong:** simulated water was drawn only through the 64 x 64 tile table around the camera
(~100 m). Water the player left behind (frozen past the simulation region) or past the pool's slots
was not drawn at all: walk away from a pond and it vanished.

**The far summary (3.4, as planned):** every wet tile in a 256 x 256 tile window (819 m, 410 m each
way) that the near table does not draw (outside its window, or past its pool) gets a summary of 8 x 8
cells of 40 cm: per cell one span, from the lowest bottom to the highest top of the top spans of the
columns over it (the sea is left out: its plane draws it; a tile with only sea gets no slot). 256 bytes
a tile, uploaded when the tile's version changes (frozen water: once), within the frame's upload cap
after the near tiles. A pool of 2,048 summaries (512 KB) and a 256 x 256 table of {key, slot + 1}
(512 KB), with the box of all far water.

**Drawing:** after the near walk, rays that enter the far box walk it a cell at a time (a tile with no
far water in one step, up to 512 steps, as far as 406 m), and the first cell's span hit nearer than the
terrain (and than near water) is shaded as water: depth tint, fresnel, glint, fog; no foam or sheets
(their motion words are near only).

**Measured** (RTX 3070 Ti, uncapped): the pond from 230 m (past the table and the region): 20 far tiles,
water pass 0.030 ms. The pass with the pond near and no far water is as before (0.077 ms above, 0.107
grazing). The `--flood` gate unchanged (no far tiles there): 0 of 23,744 frames over 20 ms, water pass
0.447 ms mean, the water's tick 25.1 ms.

**Not yet:** the far rings draw the terrain coarser (40-80 cm voxels past 80 m), so water in a small pit
can be hidden by a coarse rim or show a coarse edge; water past 410 m; motion (foam, falls) far away.


## 14. Under water, and bodies in water (2026-12-18)

`shaders/voxel_water.glsl` (the surface from below, the water's light, caustics, depth under water
where the march saw sky), `core/bodies` (buoyancy, drag, density), VoxelPhysics (`set_body_density`,
the water given to the bodies), VoxelWater (`surface_between`, columns kept between ticks). Probes:
`water_ring_probe` 14 (3 new), `--water` 16 (a new picture: looking up from the pond's floor).

**Under water** (the camera in a span or the sea):
- A ray going up leaves the water at its surface: water is counted only to there, and the surface is
  seen from below: the sky inside Snell's window (48.6 degrees from straight up; its edge wobbles with
  ripples, the sun shows in it), the water's own light outside it (total internal reflection).
- The water's light (what it scatters, the colour far things fade to) is lit by the sun and the sky
  and dims with the camera's depth (red first). Seen from above the same light is used.
- **Caustics:** the ground under water gets moving bright lines (two ridged noises multiplied), by
  the sun's height, fading with the ground's depth under the surface and with distance; from above
  and from below.
- Found on the way: under water, wherever the march saw sky (depth 0) the composite put Godot's sky
  back over the water's colour (it drops depth-0 pixels), so the view up and sideways out of a pond
  showed the plain sky. The water pass now writes the depth of the point where the ray leaves the
  water there.
- Cost: the pond 0.080 ms from above, 0.110 grazing (`--water`, as before); the `--flood` pass's water
  pass 0.487 ms mean (0.447 before: the caustics under the flood's water), 0 of 23,213 frames over
  20 ms, the water's tick 24.7 ms mean, busiest 38.5 (quiet rerun; a first run at 32.6 ms had other
  load on the machine).

**Bodies in water:** each update, a live body's bounds are sampled on a 3 x 3 grid for the water's
surface (`surface_between`); each ninth is pushed up by the weight of the water it displaces (its
share of the body's voxel volume, under the surface), at the middle of its wet part, so a slab tips
and a block rights itself. Drag: 1/2 rho Cd A v^2 (A the bounds' face along the motion, Cd 1),
solved implicitly, plus a little linear drag and spin damping, all by the share under water. A body
asleep is woken only when the water around it changes (by a tenth), so a piece resting on a lake's
floor still sleeps and is written back. Bodies are rock and earth (2,000 kg/m^3): they sink, slowed;
`VoxelPhysics.set_body_density` makes lighter ones (under 1,000 floats). There are no materials with
their own density yet.
- `water_ring_probe`: a 1.4 x 0.4 x 0.4 m arm of rock cut loose 1 m over a 2 m pool enters at 4.4 m/s
  and crosses the water at 3.9 m/s on average (free fall: 6.1), then rests on the floor; the same arm
  at 500 kg/m^3 floats at rest with the surface between its bottom and top (~60% under).
- **The water surface for many columns:** `surface_between` keeps each column it is asked about and
  `frame` reads them all again between ticks, so while a tick runs (a third of the time in a flood)
  they answer with the last tick's water instead of none (swimming used one column only).

**Not yet:** splashes and waves from bodies (a body does not move the water; the water does not
carry it sideways: no current); materials with their own density; god rays.

## 15. The pipes' node graph kept between ticks (2026-12-19)

`core/water` (`flow_keep`, the node's and link's records), VoxelWater (`set_flow_keep_graph`, stats
`flow_kept_last`, `flow_links_kept_last`). `water_bench_probe` 12 (new: the breach with the graph
made anew each tick against kept).

Each tick made every pipe node again (a node per column run with water, and the dry runs beside it)
and looked up each node's four neighbours in the ground. Now the last tick's graph is kept and
checked instead:
- **A node stays** while its tile's ground epoch is unchanged, its run holds one span resting on its
  floor (or none, and room for one), and its ceiling still holds (looked up again only when its
  water rose past where it was looked up to). It is refreshed from its span (volume, fraction,
  outflows) as a new node would be. A node made while a ground sector was missing is not kept.
- **Kept:** the nodes of columns with finite water this tick looks at (the seeds), and those that
  nodes with water to give link to (the ring a wave reaches first): the same set a fresh build makes.
- **A link stays** while the neighbour tile's ground epoch is unchanged and a look-up from the
  node's present water would find the same run: the link records the range of look-up tops for
  which that holds (from the run's floor to its ceiling, or up to the top used when nothing open was
  found). Links a neighbour set from its side are set again from it; walls that were walls for one
  tick only (no slot, no room, the cap, ground missing) are looked up again.
- The checks run on the substeps' team; ceilings looked up again, the keep marks, compaction and the
  pairs on the tick's thread.

A first version dropped links whenever the water rose a voxel (it kept the exact top looked up):
the build fell only to 55%. The water is the same: the bench's breach ends at the same hash with the
graph kept as made anew, on 1 thread and on 4.

**Measured** (quiet, 2026-12-19): bench breach 20 cm 8.14 ms a tick mean / 12.6 worst (anew in the
same run 13.0 / 20.6; section 12: 10.3 / 16.3); building the nodes 2.0 ms a tick (anew 6.0), 99% of
nodes kept. `--flood`: the water's tick 22.8 ms mean (24.7), building 4.96 ms (8.9), busiest 36.8;
frames 1.69 ms mean, 0 of 23,325 over 20 ms.

`water_ring_probe`'s pit was found to be only 25 cm deep on its low side (the ground slopes): the
pour's slosh left a puddle over the rim or not by the last float bits. The pit now has rock walls.

## 16. Splashes and currents (2026-12-19)

`core/water` (`splash`), `core/bodies` (the current in the drag, splash events), VoxelPhysics (bodies'
and the player's splashes to the water), VoxelWater (`splash`, the splash list for the renderer, the
surface velocity in `surface_between`), `gpu_layout.h` (8 splashes after the water table and box),
`shaders/voxel_water.glsl` (spray, rings). Probes: `water_ring_probe` 16 (2 new), `--water` 18 (2 new,
pictures shots/water_splash*_20cm.png).

**Currents:** `surface_between` gives the water's surface velocity with its top (the column's motion
word, section 11: the pipes' outflow for finite water, 1 m/s along a stream for fed water). A body's
drag (section 14) now works on its motion relative to that velocity (level), so a current carries
what floats or drifts in it; a sleeping body is woken when the current around it changes by 0.5 m/s.
`water_ring_probe`: a 500 kg/m^3 plank dropped into a spring-fed channel drifts 1.6 m down it in 8 s.

**Splashes:** a body whose wet share goes from none to some while falling faster than 1.5 m/s, or the
player going in faster than 3 m/s, calls `VoxelWater.splash(at, radius, speed, volume)`:
- **Drawn:** a list of the 8 newest splashes (centre on the surface, strength from speed and size,
  start time on the water pass's clock, radius) after the table. The water pass draws, for up to 4 s:
  a crown of spray (a thin cylinder wall of droplet streaks around where it went in, rising and
  falling back in ~1 s, widening), a jet in its middle a moment later, white water where it went in,
  and rings (a crest and a smaller one behind it) running out at ~1.4 m/s with foam on the crest.
  Spray is drawn in front of water or ground (also where no water is behind it), not from under water.
- **Simulated:** finite water under the body (its top within 8 voxels of where it went in) is pushed
  out to a ring twice as wide, each column keeping its voxel, and given outward momentum in its top
  20 cm; the pipes carry the wave on. A quarter of the body's volume at most (less the slower it
  fell): the water knows nothing of bodies, so taking what the body displaces lowered the surface it
  floats by. Fed water (the sea, streams) is not changed (drawn only). Volume is kept to the unit.
- Found on the way: the outward momentum first scaled with the column's whole depth; in the 2 m pool
  that emptied the columns under the rock and it sank at 4.6 m/s. The rock now crosses the pool at
  4.1 m/s (3.9 without splashes: the cavity lets it in a little faster).
- Cost: the water pass with a splash in view 0.128 ms (the pond grazing: 0.111 without).

**Not yet:** splashes from water falling on water (waterfalls make foam, section 11), from bodies
moving fast along the surface; sound.

## 17. The bucket drawn (2026-12-19)

`scripts/edit/bucket_view.gd` (`BucketView`, a child of the camera made by EditTool), EditTool (B
drives it). `--water` 19 (new: the bucket in view; pictures shots/water_bucket_20cm.png and
water_bucket_pour_20cm.png).

- A wooden bucket held at the bottom right of the view: one procedural mesh (20 staves in two shades,
  two iron hoops, the rim, the bottom, a handle arc; a Godot mesh, not voxels: the composite keeps
  opaque meshes in front of the march), a disc of water at its fill (`bucket_units` over the bucket's
  1 m^3), and a stream for pouring.
- The water sloshes: the view's turn and its acceleration push a damped spring that tilts the disc.
- B: scooping dips it forward and down and it comes up full; pouring tips it forward (0.9 s) with a
  stream falling from its lip, and the poured water lands with a splash (section 16: drawn only, the
  water poured is new). Pressing B with nothing to scoop or nowhere to pour shows it.
- Shown while it holds water and for 4 s after B; hidden while a test drives the camera unless
  `force_visible` (the shot pass).
- Cost: one mesh of ~1,000 triangles and two small transparent meshes, drawn by Godot.

## 18. Sea waves (2026-12-19)

`core/water.h` (`sea_wave`, `SEA_SWELLS`), VoxelWater (`sea_waves`, `get_sea_surface`, the sea's
surface and velocity in `surface_between`), the renderer (the camera under the waves), `gpu_layout.h`
(the waves' uvec4 after the splashes), `shaders/voxel_water.glsl` (`sea_wave`, `sea_trace`,
`sim_sea`). `--water` 21 (2 new and one changed: the waves move, they cost under 0.5 ms close by,
swimming finds the wavy surface; picture shots/water_sea_waves_20cm.png), `water_probe` 87 (its
swimming check takes the waves).

- **The swell:** four sine swells from about the same way (31, 19, 11 and 6.5 m long, a share each of
  `sea_waves`, default 0.4 m: the highest crest over the level), moving at deep water's speed, each a
  whole number of cycles an hour so the pass's clock wrapping each hour is seamless. The same function
  in C++ and GLSL (change both together).
- **Drawn as a height field:** the sea is traced between the crests and the troughs (24 steps, finer
  near the camera, then 6 bisections) out to ~300 m, past it the plane at the level; its normal takes
  the swell's slope, the shorter swells thinned with distance. Sea columns the water simulates (sources
  up to the level, near the camera) are drawn by the same traced surface (the column walk skips them
  while the camera is over the sea), so no flat patch sits in the waves.
- **Shallows:** where the generated sea is under 3 m deep, the crests foam (waves breaking at the
  beach).
- **Swimming and bodies:** the sea's surface is the level plus the swell where asked, and its velocity
  the swell's orbit, so a swimmer or a floating body bobs and sways with it. The camera counts as under
  the sea by the swell over it.
- Cost (quiet, RTX 3070 Ti): looking along the sea from 2.5 m over it, the water pass 0.104 ms; from
  the mountain 0.036, at the coast 0.083.
- Not yet: waves running up the beach (the sea is drawn only where the generated ground is under the
  level), waves on lakes and simulated water, weather.

## 19. Water past 410 m (2026-12-19)

`gpu_layout.h` (distant water after the far pool), `core/water` (`pack_distant`), VoxelWater (the far
bookkeeping as two levels: `FarLevel`, `pack_level`; `debug_take_uploads` gives `dist_entries`), the
renderer (flag bit 5, `water_dist_entries`), `shaders/voxel_water.glsl` (`far_walk`, run for both
levels). `water_ring_probe` 17 (new: from 600 m the pit is distant, near again when back), `--water`
23 (new: the pond from ~700 m, against the same view without the water pass; pictures
shots/water_pond_700m_20cm.png and its enlarged crop).

- **Distant water:** wet tiles past the far table's window (410 m), or past its 2,048 slots, are
  grouped in entries of 8 x 8 tiles (25.6 m), a cell a tile: one span from the tile's lowest water to
  its highest top (the sea left out). A 256 x 256 entry table (6.5 km: out to ~3.3 km, where the last
  ring ends), 1,024 slots of 64 uints, a box; ~0.8 MB more in the far buffer. An entry's version is a
  hash of its tiles' versions, so frozen water is sent once.
- **The far walk** (section 13) is now one function walked for each level (cells of 40 cm in tiles,
  then cells of 3.2 m in entries), only through each level's box.
- **Coarse ground:** far away the rings' voxels are 2^L of ring 0's, and a pond in a small pit lay
  under its coarse rim (at 700 m only a sliver showed; section 13 listed this as not done). Far and
  distant water now show through ground up to two of that ring's voxels in front of them (from ring 3
  on), and are drawn at least a metre deep.
- Cost: the pond from 700 m, 2 distant entries: water pass 0.036-0.039 ms. The `--flood` pass (no far
  water) unchanged: see below.

**Measured again** (2026-12-19 afternoon, quiet by tasklist, RTX 3070 Ti, uncapped): the `--flood`
pass's water tick was 26.3-27.0 ms mean (busiest 44-46) where it was 22.8 in the morning. An A/B in
the same hour, this morning's build (section 15) against today's last: 26.8 against 27.0 ms, frames
1.70 against 1.74 ms mean (0 over 20 ms in both), water pass 0.479 against 0.509 ms. So sections 16-19
did not slow the tick (the bench, the simulation alone, is unchanged too: 8.18 ms); the machine was
slower in the afternoon. The water pass's +0.03 ms is the sea's trace and the splash checks. Fly
pass: 1.45 ms frame mean (baseline 1.43), 0 over 20 ms.

## 20. Density by material (2026-12-20)

`core/bodies.h` (`material_density`), BodySet (a body's density at creation), VoxelPhysics
(`set_body_density`: 0, the default, is by material). `water_ring_probe` 18 (new: an arm of snow
floats).

- A new body's density is the mean of its voxels' materials' densities: rock 2,600 kg/m^3, sand
  1,600, dirt 1,500, grass (turf) 1,300, snow 450, others 2,000. Water is 1,000: snow floats, the rest
  sink (rock fastest). Jolt's mass and the buoyancy use it. `set_body_density(d > 0)` still makes every
  new body `d` (the probes' rock and light arms).
- Seen once: the first `water_ring_probe` run right after a library build failed three timing-bound
  checks (the splash moved no water, the light arm still bobbing, the plank not carried); the next two
  runs passed all 18. The probe ticks the water on its worker every frame, so slow first frames (shader
  compiles) shift when ticks land against the bodies. Not chased further.

## 21. Waves running up the beach (2026-12-20)

`shaders/voxel_water.glsl` (the sea's acceptance and its shallows foam). `--water` 24 (new: the
shore line moves between two pictures 1.5 s apart; shots/water_beach_a_20cm.png and _b).

- The traced sea (section 18) is drawn also over beach ground whose generated top is under the
  crests' height (the level plus `sea_waves`); where the sand is higher than the wave the march's
  depth hides it. So crests wash over the sand and troughs leave it, and the shore line moves with the
  swell. The run-up's thin edge (under 25 cm of water over the generated ground) is white.
- Drawn only: swimming and bodies still find the sea only where the generated ground is under the
  level. The run-up is the swell's own height (no amplification on the slope, no backwash flow).
- Cost (quiet, RTX 3070 Ti, uncapped): the coast 0.087 ms (0.083 before), along the sea 0.110 ms; the
  rest of `--water` unchanged (pond 0.067 / 0.120, splash 0.133, far 0.038, distant 0.028).
- A first, unmeasured `--water` run of this change overlapped another chat's Godot (its timings were
  thrown away; the quiet rerun above waited for the machine to be quiet for a minute).

## 22. A sea channel cut off from the sea (2026-12-20)

`core/water` (`sea_cut_check`, the join rule, a pipe stop rule), `water_probe` 96 (3 new a size).

- A dug sea column (one that joined the sea, not generated sea) that is woken searches the sea spans
  open at the level around it for generated sea open at the level, at the start of the tick, once a
  channel a tick (the columns it visits are stamped). Not found: every sea span of the channel becomes
  finite water at the level (a pond: it drains, spills and is scooped as any water; counted in
  `units_cut_off`). Found, or over `sea_cut_max_columns` (16,384) visited: it stays sea. Ground not
  known yet counts as no wall (the start looks again next tick).
- Only an edit wakes a dug sea column (sea spans never wake their neighbours), so the search runs when
  the ground beside a channel changes: digging a channel costs one search a tick along it (the probe:
  19 searches over 288 columns for a 32-column channel at 20 cm).
- The join rule no longer takes a neighbour filled in at the level (its sea span is displaced when it
  is decided) as the way to the sea: the pond beside a filled-in mouth was joined again in the same tick.
- Digging the mouth open again joins the pond to the sea a column a tick, as any channel.
- Left: a walled-off part of the generated sea stays sea (generated columns are sea wherever woken,
  and the drawing and swimming read them as the sea function).

**Found on the way: a slosh that never calmed.** At 20 cm a pond level with the water of a deeper pit
beside it (both 11 voxels deep) stayed active for ever: two columns traded 11/256 of a voxel every two
ticks, the pipe's flux (0.013-0.015 voxel a substep) just over the stop threshold, the rounding to
1/256 feeding the slosh. With or without the kept graph; at 10 and 40 cm the same pond calmed. Now a
pipe between water at least 4 voxels deep on both sides, still running against a head under 1/8 voxel
with under 0.04 voxel a substep, stops (the turn of the slosh; `level_body` levels what is left).
Tried first and taken back: the same rule for any depth. It stopped thin sheets spreading on their
momentum, and a pour beside the pit dried before it reached it (`water_probe` 2 failures).

**Measured** (2026-12-20 afternoon, quiet by tasklist, RTX 3070 Ti, uncapped): `water_probe` 96,
`body_probe` 11, `water_bench_probe` 12, `water_ring_probe` 18. The bench's breach at 20 cm 7.08 ms a
tick (8.14-8.18 before; build 773 ms, 32% of nodes made anew); the slosh rule leaves its front as it
was (33.0 m at 10 s, 77.2 m at 40 s, 72% of the lake left). `--flood` 8/8, an A/B in the same hour
with main's library: frames 1.71 ms mean both, water pass 0.500 against 0.496 ms, the water's tick
28.4 against 26.8 ms (it wanders 23-28 ms run to run on the same build). A first `--flood` run passed
`--no-vsync` before the scene (capped at 60 Hz: its frame numbers were thrown away), and the first
uncapped run was slower in every number (frames 2.23 ms) and was run again.

## 23. Water touches the voxels: the banks (2026-12-22)

`core/water_bank.cpp`, both water shaders and the planet pass, `water_probe` 105 (3 new a size),
`--planet-shots --part=water` close-ups (`planet_channel_bank_*`, `planet_pond_bank`, `_off` without).

**The gaps.** A column is 4 x 4 voxels and blocked where any of them is solid, so along a bank the open
voxels of a partly solid column held no water: dry gaps up to three voxels wide, in steps of 20 cm. A
ledge one voxel under the surface stayed dry too (water steps down only two voxels). Columns of one voxel
would be 16 times the columns, active and drawn; the flow keeps its 20 cm and the drawing fills the rest.

- **Banks:** at the layer under a wet column's surface the water is let voxel by voxel into the open
  voxels of the dry columns beside it, through at most two of them, where ground is under it. A wall one
  voxel thick stops it, and it does not hang over a drop or widen a spill on open ground.
- **Rough floors:** a span rests on the highest voxel of its column's floor; it is drawn down to the
  lowest one within a column's width, so a film's edge does not float.
- **Drawn only:** the simulation, its volume, the save, swimming and the far summaries know nothing of it.
  The probe runs a pour with and without: the same state every tick.
- Worked out on the worker at the end of a tick, around the columns that changed (`bank_touch`). On the GPU
  a dry column's first word is the span, its second the mask of its 4 x 4 cells (kind 0: no span). At
  40 cm columns a cell is two voxels.
- **Surf on dug ground:** the sea's white edge was drawn wherever the generated ground is near the level,
  so a channel dug through a beach had white 20 cm squares along its banks. Where the ground seen is well
  under the generated one there is no surf now; a dug ledge as high as the sea is still washed over.

**Measured** (RTX 3070 Ti, uncapped, no other Godot running, one run of each build): `--flood` 8/8 with
both. Frames 1.86 ms mean, 4.0 worst (main: 1.74, 8.8); the water's tick 39.65 ms mean, 70.6 worst (39.91,
85.0), the banks 1.9 ms of it; the water pass 0.603 ms (0.517); 499 tiles drawn (488). Four more runs
overlapped another project's Godots, and the two timing checks failed in both builds (worst frames 12-91 ms,
worst ticks 127-1734 ms): that is what the earlier 7/8 runs were.

Left: a gap farther than two columns from the water (a crack one voxel wide running on) stays dry; a pond's
own level may still differ by a voxel from column to column.

### 23b. Steep dug pits (2026-12-22, from the user's own save)

The checks above only looked at calm ponds. In a pit dug by hand beside the sea, 605 open voxels in partly
solid columns stood dry beside water with nothing but air over them, and blue panes stood in the water.

- **A bank has its own word** (the 4th a column, `water_pack_bank`; the pool is 4 MB, was 3): it was kept in the
  span words, so a column with any water lower down (a cave, a stream) could have none. Tops are over a base
  kept in the tile's width word (bits 8-31).
- **It runs down** to the ground under each voxel, or to the column's own water, 10 m at most. Before, only
  voxels with ground within a column's width of the neighbour's floor were filled: slots stayed open.
- **An open column with both spans used** is filled too (the simulation has no span left for that water).
- **The panes** were small bodies of ordinary water under the sea's surface (pockets under ledges), their sides drawn
  before the sea was laid over them. A ray that has gone into the sea now stops looking for other water.
- **Shallow sea over dark soil** looked dry: the planet's sea has a little of its own colour there too.

Measured on that save: 605 dry voxels -> 76, of them 67 the generated sea's edge (drawn by the planet pass) and 9 left:
more than two columns from the water. `water_probe` 108 (slots in a pool's wall, down to ground and to water).
The flat world's water pass, one run each, alone but for one other Godot: 0.109 ms over the pond, 0.138 grazing.

### 23c. Dug ground and the waves (2026-12-22)

The banks were worked out at the flat sea level, but the sea is drawn 0.4 m up and down from it: at a trough water
was missing under ledges, at a crest low ledges and slopes stayed dry, and a dug mouth foamed like a beach.

- **`sea_reach`**: near the simulated sea, a voxel fill over the waves' height (8 voxels either way, 24 from the sea).
  Under the level it takes all that is open and joined to the sea. Over it, only what is washed over from beside with
  ground or water right under it: up slopes, over low walls, never down into a dry hole behind one. It becomes the
  columns' sea bank; the shaders' "ledge beside" guess is gone. Drawing only, as before.
- **Dug mouths**: where the ground seen is well under the generated ground, its real depth is used: no surf.
- Kept per tile until its ground or sea changes. Tiles whose ground is not there (water left far away) are asked for
  again every 16 ticks, not every tick: that cost 20 ms a tick on the user's save, now 0.1.

Limits: the height is fixed at 0.4 m (higher `sea_waves` are cut off in dug ground), and 1.2 m from the simulated sea.
Measured on a copy of the user's save, sampled rays that should show sea and do not, wave high / middle / low: from
above 58 / 13 / 58 -> 6 / 6 / 7 (of about 4700 / 3500 / 2700); from the side 25 / 31 / 21 (of 3600 / 2300 / 1350; the
count before was not comparable). `water_probe` 111 (slope, ledge, low wall, dry hole).

## 24. Down into holes, and a look that moves (2026-12-30)

`core/water` (`drop_dirs`, `film_down`, `source_gives`, `note_came`), `shaders/voxel_planet_water.glsl`, `pw_tint` in `planet_water.glslinc`.
Probes: `water_hole_probe` 7 (new), `water_probe` 120 (40 a size, `--size=` runs one), `--planet-shots --part=flow` (new, pictures).

The user's report: it does not look good, spreads flat instead of running into a hole and filling it, its sides are not always drawn, and
flowing water should move by whole voxels changing tint, without textures.

**What was wrong.** A spring gave Minecraft's streams: 20 cm deep at most, so no hole was ever filled. Poured water left its last voxel on every
column it crossed, on slopes too, and those films dried: of 1 m^3 poured 1 m from a pit nothing was in the pit after 60 s.

- **The way down:** water on the level looks for the nearest drop within 3.2 m (a search over the columns, kept 6 s, 20,000 columns a tick for all of
  them). A film with a drop in reach moves there whole, its fraction with it. Deeper water has to stand 3 voxels higher to spread over dry ground
  away from the drop. Shallow water the pipes cannot start (less than a voxel a tick) steps on by the voxel.
- **Two kinds only:** sources (springs, the sea) and finite water. A source gives finite water to lower neighbours up to its own top: a spring 12 litres
  a tick, the sea 8 units a side through openings under its level, none while 1,000 m^3 are held (`spring_cap`). Counted in `units_sprung`.
  This replaces sections 3.3's and 8's fed water; streams in old saves are taken away when woken and run again from their spring.
- A spring on flat ground is never calm: it spreads until as much dries as it gives (some 2,500 columns). Near one with a full pit the same.
- Nothing is put under water that is still falling in the same run (it overlapped and was lost; the shaft check).
- **The look (planet):** each voxel of water has one of five tints, from noise at the voxel's middle carried along by the flow; light ones run with
  fast water, down the falls and the sides. It has a colour of its own however thin it is, sides more than tops: before, a side was clear
  glass and seen only edge-on. The sea has a side where it ends in a trench it is still coming into (the motion word's edges on sea columns).
- The flat world's shader keeps the old look.

**Measured** (other projects' Godots were running): 1 m^3 beside a pit: 0 -> over 60% of it in the pit (the check's limit); down a slope 7% -> over 90%; a
spring fills a 2.6 m^3 pit in 44 s, before never. Bench breach at 20 cm 13.7 -> 16.4 ms a tick mean, worst 25.5 -> 23.9, the front the same. `--flood` 8/8, its tick 43.4 ->
41.2 ms. The planet's water pass from close by 0.603 -> 0.610 ms with the old and the new shaders on the same water.

**Open:** `--water` 3 fails: over the pond at a grazing angle 0.55-0.68 ms (limit 0.5, before 0.37): the spring in view gives more water now. Water that
reaches the edge of the simulated region (96 m away) piles up there until it is nearer. Tops are still steps of 5 cm, not sloped.

## 25. Off every edge, and a surface that does not jump (2026-12-31)

`core/water` (`find_slot`, `run_floor`, `flow_damping`, `flow_friction_back`, `update_shown`), both water shaders, `gpu_layout.h` (ease words, a tile's
time). Probes: `water_edge_probe` 7 (new), `--planet-shots --part=edge` 1 (new, pictures).

The user's report: water three voxels tall stays on the edge of a cliff, and it jumps and jitters while it fills or drains (mostly solved in brickcity).

- **Ragged edges.** A column is blocked where any of its 16 voxels is solid. The planet's ground has stones one to three voxels high all over, so nearly
  every brink was a wall to the water though it was full of gaps. Water with a wall beside it now looks voxel by voxel for a way between the stones
  (`find_slot`, up to two columns on, kept until the ground changes): films, the pipes (one way, while it stands over a voxel higher) and the search for
  the nearest drop all use it. A wall without a gap holds as before.
- **Deep falls.** A floor more than 51 m down, or past the loaded region, counted as a wall. It is looked for 102 m down now, and where the ground is not
  known but 10 m of air are, water falls to the lowest place known and waits there.
- **The jitter was mostly real:** in a pit draining into a shaft the columns swung by up to 5 voxels a tick and went on for 15 s and more. Short waves are damped
  (against a surface rising faster than the one beside it), and deep water running on slowly against the head has more friction. A flood, near a wave's own speed, keeps its.
- **Drawn smoothly** (as brickcity eases its tops): the surface's real height, parts of a voxel included, evened with the columns beside it, 45% of the way a tick (15% when
  it would turn round), moved by the shader between ticks. New water is there at its height at once, water that goes away sinks. A step of up to a
  voxel in one surface has no side. Swimming and bodies use the drawn height.
- **Found on the way, in the old build too:** the pipes filled a shaft under water still falling in it, and what overlapped was lost (3,600 of 5,600 units in the probe).
  Falling water drops 50 cm a tick, before 20.

**Measured:** ledges with a clean and a toothed edge are empty after 6 s (the toothed one held its water like a wall). Six cliffs dug in generated ground: 18-24
columns stood still at the brink, now 2-3. Turns of a column's surface while a pit fills: 22 in 10 s -> 9 simulated, 0.1 drawn. A drained pit is quiet
after 4 s. Bench breach (20 cm): front 30.4 m at 10 s, 66.6 m at 40 s (33.0, 77.8: calmer water is somewhat slower), 12.0 -> 13.6 ms a tick. `--flood` 8/8, its tick 30.7 -> 38.3 ms (worker), no frame over 20 ms. The planet's water pass from close by
0.527 -> 0.521 ms. `--water` 24/24. The pool is 6 MB (4).

**Open:** where a cliff's face is ragged more than two columns deep a few columns may still stand until they dry. The look for gaps is within one layer: it does not climb down.

### 25b. Thin water lies on the ground, and streams do not blink (2026-12-31)

The user, with pictures: films still stood as slabs 3-4 voxels tall on slopes ("maybe only one voxel tall"), and flowing water still jittered.

- **The slabs were one voxel of water,** on the highest of the 16 voxels under a column, drawn down to the lowest. Thin water (two deep at most, nothing deeper by it)
  is a film now: a voxel thick on each voxel of the floor, in the lower ones; stones stand out of it (`Low::cells`, two more words a column: the pool is 8 MB). Three deep
  it is a flat body again.
- **The blinking:** a film goes on by a column a tick, so each place in a stream was wet and dry 24 times in 10 s. What is drawn stays a second after its water
  went and then sinks: 2.4 times. A column that piles up for a tick is not drawn over those beside it.
- **The look's velocity** (`Drift`) follows the water's slowly and in steps: the light voxels are carried by it, and a new velocity was another pattern each tick. Steps under 40 cm are no falls.

Probe: `water_edge_probe` 10 (a stream down a stony slope). `--flood` 8/8, its tick 47.7 ms mean, 71.7 at most (38.3 before, on the worker). The planet's water pass along a stream 0.45 -> 0.32 ms. Drawing only: the simulation is as in section 25.
