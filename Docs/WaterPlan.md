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

1. **Water sectors and the column rules on the CPU**, headless: `water_probe` (a bucket spill
   thins to 5 cm and dries; a pit fills level; volume conserved to the unit; a cut-off stream dries
   back; nothing moves in a calm world); `water_bench_probe` (rules ns a column, busy-tick ms for a
   pond spill and a valley breach, a calm tick).
2. **Drawing ring-0 water in the march** (surface, see-through, depth tint) and an upload budget;
   windowed shot pass; GPU ms uncapped.
3. **Sources and flowing water**, springs, buckets (place, scoop), the player swimming (Jolt
   character in water: slower, floating).
4. **Generated sea level** (CPU + GLSL bit-exact, `gpu_gen_probe` covers it), far drawing.
5. **The P5 gate:** a dam breach floods a valley with no frame over 20 ms; heat reported.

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
