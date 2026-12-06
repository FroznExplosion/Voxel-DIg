# Heavy Machinery, Dirt Simulation and the SDF Question

What Dirt Town and Zirtola's Dirt Digger show, whether they use signed distance fields, and what
changes in this project once excavators, dozers and trucks are central.

---

## 1. The two games

### Dirt Town (Skyturns)

- **Store:** [Steam app 5275590](https://store.steampowered.com/app/5275590/Dirt_Town/). A free
  [demo](https://store.steampowered.com/app/5471710/Dirt_Town_Demo/) has been out since
  2026-11-13, and Early Access started 2026-12-04. Windows and Apple Silicon Mac. Online co-op
  for up to 4 players.
- **What the store page says:** you push dirt to make roads, fell trees, move rocks and haul
  gravel. "Plowing, digging and stacking material is possible anywhere on the map." "Sand is
  very different from soil." Moisture affects grip, water flows, and rocks and trees interact
  with dirt and vehicles.
- **Developer wording (quoted on store and listing pages):** the whole site is one
  simulation, "nothing is faked with decals or pre-baked holes", and "every cubic metre you move
  stays there" ([VGDB listing](https://www.vgdb.co/games/dirt-town),
  [ModDB](https://www.moddb.com/games/dirt-town)).
- **Third-party guides** (unofficial, treat as unverified): the site is one persistent volume
  with distinct layers of sand, clay, gravel and rock. Material settles at its angle of repose,
  and bulldozers respond to uneven ground, rocks and deeply buried blades
  ([dirttowngame.com](https://dirttowngame.com/road-building/),
  [dirttownhub.wiki](https://dirttownhub.wiki/guide/dirt-physics/),
  [madinfinite](https://www.madinfinite.com/news/in-dirt-town-heavy-machines-shape-a-persistent-and-destructible-terrain)).
  One fan site lists an RTX 3060 and 16 GB RAM as the minimum. It reportedly reached a peak of
  12,000 players at Early Access launch
  ([Yomimono](https://yomimono.id/dirt-town-digs-into-early-access-with-12-000-peak-players-on-steam)).
- **Engine:** not named in any source found.

### Dirt Digger (Zirtola Devs)

- **Where:** [zirtola.com](https://www.zirtola.com/), the
  [Dirt Digger page](https://www.zirtola.com/games/dirt-digger) and its
  [changelog](https://www.zirtola.com/games/dirt-digger/changelog), and the YouTube channel
  (devlogs, "LIVE" sessions, the
  [Early Access trailer](https://www.youtube.com/watch?v=xSNt-S0IHZE)). It is in early
  access.
- **The game:** placer gold mining on an Alaska claim, with an excavator, dozer, wheel loader,
  dump truck and wash plant.
- **The machines:** "every machine runs on simulated hydraulics and carries its real weight";
  every machine is a physics model, not an animation.
- **The dirt:** "every bucket is real soil, counted to the cubic metre from the face to the truck
  to the pile". The changelog describes piles with sloped sides, a rounded front, clods tumbling
  down the face, and ridged windrows beside a deep cut. It also says the rolling of dirt in front
  of the blade is not finished.
- **Devlogs:** [Devlog 07, construction](https://www.youtube.com/watch?v=Ta9tqyprVTw);
  [Devlog 08, mining with real dirt and real machines](https://www.youtube.com/watch?v=sS3cJf1MsJ8)
  (including a 75-ton excavator).
- **Engine:** not named in any source found.

### Others in the same space

[Go! Go! Shovelcar!](https://store.steampowered.com/app/5218890/Go_Go_Shovelcar/) (deformable
granular dirt, trenching), [Groundwork Simulator](https://store.steampowered.com/app/5306540/Groundwork_Simulator/)
(hydraulic feedback), Gold Mining Simulator 2 (real-time editable terrain), and
[A Game About Digging A Hole Together](https://game.shochiku.co.jp/games/a_game_about_digging_a_hole_together/)
(voxel digging, Dec 4 2026). None of them publishes its terrain technique either.

---

## 2. Do they use SDFs?

**Unconfirmed for both.** Neither developer has said how its dirt works, and the research session
could not open their pages or videos. What can be said:

- Both describe a **smooth, volume-conserving** dirt surface with no visible cubes, piles that
  settle at a slope, and exact cubic-metre accounting.
- Three common designs produce that:

| Design | How it works | Typical tells |
|---|---|---|
| **SDF or density grid** (voxel field + marching cubes / surface nets, or ray-marched directly as in Claybook) | Each grid cell stores a distance or a fill amount. The surface is the iso-level, so it is smooth | Overhangs and tunnels that hold. An undercut can stay up. The cut faces show the grid's resolution in fine detail |
| **Layered height field + particles** | Each column stores the heights of its material layers. Clods and spills are particles or rigid bodies that rejoin the height field when they land | No true overhangs: an undercut immediately slumps into the column. Very smooth, cheap, huge sites |
| **Particles / DEM (often multiscale)** | Soil near the tool is particles and becomes a height field when at rest (the [Algoryx](https://www.algoryx.se/papers/terrain/multiscale_terrain.pdf) style) | Granular rolling in front of the blade and individual clods everywhere. Expensive |

**A checklist to decide from their footage:**

1. Dig under a ledge. Does the overhang stay (field), or collapse into a vertical column straight
   away (height field)?
2. Can you tunnel? Tunnels need a volumetric field.
3. Do clods look like separate rigid lumps that later vanish into the surface (particles joining
   a height field or field)?
4. Do steep cut walls keep fine vertical detail, or are they smoothed per column?
5. Is the surface faceted at a fixed spacing close up? That is the grid resolution of a field
   or height field.

Dirt Digger's notes ("clods tumbling down the face", "rolling dirt in front of the blade not
finished") fit a height field or field with separate clod particles. Dirt Town's "one persistent
volume with layers" fits either a layered height field or a volumetric field. Watching for overhangs
settles it.

**SDF precedent:** [Claybook](https://gdcvault.com/play/1025030/Advanced-Graphics-Techniques-Tutorial-GPU)
(Second Order, 2018) shipped a fully deformable SDF world ray traced on the GPU at 60 fps on
consoles, with a GPU clay and fluid simulation on top of Unreal Engine 4. Unity's
[Digger](https://ofux.github.io/Digger-Documentation/CustomVoxelGenerator.html) stores an SDF value
per voxel for runtime digging.

---

## 3. What changes in this project with heavy machinery

> **Superseded on 2026-12-06.** The user chose an all-voxel look at 5 cm, with no smooth soil
> and no 10 cm field, and voxel-grid machines. The current machinery design is
> [SystemDesign.md §10](SystemDesign.md). Sections 3.1, 3.3 (contacts and meshes) and 3.5 below
> are kept as the alternative that was considered. Still valid: 3.2 (swell, compaction,
> moisture, layers, resistance) and the bucket cycle in 3.4, with "fill" read as "voxel count".

The engine stack (Godot shell, C++ core, compute renderer) does not change. The terrain, contact
and soil models do.

### 3.1 Soil becomes a fill-fraction field (the main change)

Each soil voxel stores **how full it is**: one byte, 0–255, plus the material. Structures,
buildings and props stay binary cube voxels.

Why fill fraction instead of a true SDF:

- **Exact volume.** Total fill is the soil's volume, so "every cubic metre stays" is automatic.
  A true SDF has no volume to conserve. Editing one changes volume silently.
- **Smooth rendering.** The surface is the iso-level at half full, found by trilinear
  interpolation inside the brick the ray hits. Normals come from the field gradient. It looks like
  Dirt Town, not Minecraft.
- **One simulation for soil and water.** Both are "move fill between neighbouring cells":

| | Soil | Water |
|---|---|---|
| Moves when | The slope to a neighbour exceeds the angle of repose (which depends on moisture) | Any level difference |
| Resists by | Cohesion (clay holds steep faces, dry sand doesn't) | Viscosity only |
| Pressure | No | Slight overfill lets water rise (U-bends, siphons) |
| Sleeps | When all slopes are under the repose angle | When level |

- **Cheap skipping.** Brick-level occupancy still marks empty and full bricks, so ray marching
  keeps its big jumps. Only surface bricks need the field.

**Resolution.** The field interpolates a smooth surface, so soil can use **10 cm** cells and still
look fine. Cube structures keep **5 cm**. One way to mix them: a top-level cell of 0.8 m holds
either one 8³ soil brick at 10 cm, or eight 8³ cube bricks at 5 cm.

### 3.2 Earthmoving soil properties

| Property | What it does | Store |
|---|---|---|
| **Swell / shrink** | Dug soil takes more room loose than in the ground (bank vs loose cubic metres; typical swell is roughly 10–30% for soils, more for blasted rock). Real-industry volume accounting makes good economy design | Per-voxel state: bank, loose or compacted |
| **Compaction** | Tracks, wheels and rollers turn loose soil back into bank or compacted volume. Roads get firmer | The same state, plus a compaction counter |
| **Moisture** | Raises cohesion (steeper faces, sticky buckets), lowers grip, and makes mud past a point | A per-voxel byte. Water infiltrates from the water layer |
| **Layers** | Topsoil, clay, gravel, rock, pay dirt (gold!) | The material id per voxel. Generated by strata |
| **Digging resistance** | Force needed to cut. Rock needs a ripper or blasting | Per material, scaled by moisture and compaction |

### 3.3 Machines and how they touch the ground

- **Machines are Godot meshes driven by your own Jolt**, not voxel grids. Exception: a machine
  that must be blown apart gets a voxel proxy at that moment.
  - Jolt's `TrackedVehicleController` covers excavators and dozers.
  - `WheeledVehicleController` covers loaders and trucks.
  - The boom, arm, bucket and blade are hinge or slider constraints with motors.
- **Hydraulics** are motors with **force limits** that stand in for relief pressure. A bucket
  driven into rock stalls instead of cutting through it, which is the feel Dirt Digger
  advertises.
- **Ground contact uses height-field patches.** Under each machine, keep a small Jolt
  `HeightFieldShape` (for example 16 × 16 m at 10 cm) built from the field's top surface.
  Refresh it only where the field changed. Jolt's height fields are fast and robust for wheels
  and tracks. Raw 5 cm cubes would make every wheel bump over voxel edges, as Teardown's
  vehicles do. Overhangs under a machine are rare; where they matter, a custom shape samples the
  field directly.
- **Tracks and wheels sink and compact.** Contact pressure above the soil's bearing strength
  lowers the field (ruts) and raises compaction.

### 3.4 The bucket and blade cycle

1. **Cut.** The tool's swept volume overlaps the field. Each tick, take fill from the overlapped
   cells. The cut rate is limited by the cutting force the hydraulics can deliver against the
   soil's resistance. A simple model scales resistance with depth, width, material and moisture.
   The full model is the classic earthmoving equation (Reece / McKyes). Its form is in the
   Algoryx paper's references.
2. **Carry.** The bucket holds a volume and a material mix as numbers, not voxels. Mass and centre
   of mass go to Jolt, so a full bucket loads the machine.
3. **Spill and dump.** Past a tilt angle, material pours from the lip at a rate set by the tilt. It
   flies as GPU ballistic particles (the video's crowd technique), lands, and is added back as
   fill, swollen to loose volume.
4. **Settle.** The soil kernel slumps the new pile to its angle of repose. Clods (cohesive lumps)
   can be short-lived rigid bodies that break into fill on impact.
5. **Blade push.** The blade sweeps fill forward into a growing berm. The kernel spills its
   sides into windrows. Rolling dirt in front of the blade is the berm's face slumping
   continuously.

The cost is per touched cell, not per voxel moved, because nothing is tracked individually while
it is in the bucket. Hundreds to thousands of voxels per scoop are cheap.

### 3.5 Resolution and scale for work sites

Work sites are big: 200–500 m. With 10 cm soil, the dominant memory is surface bricks:

| Site (open terrain) | Soil at 10 cm | Soil at 5 cm |
|---|---|---|
| 300 × 300 m, 1 byte fill + 1 byte material | ~0.2–0.3 GB | ~0.9–1.1 GB |

(The estimate is mixed bricks ≈ area × 1.5 ÷ brick face area, at about 1 KB per brick. See the
calculator in [plan.html](plan.html).) Use 10 cm soil in the simulated core and coarser LOD rings
beyond it.

### 3.6 What stays the same

Ray-marched rendering, 8³ bricks, LOD rings, dirty-brick uploads, free-flying debris,
GPU-predicted crowds, structural islands and load, liquids in the same brick layout, the
Godot-shell / C++-core split and the gated roadmap. Machinery adds systems; it doesn't replace
any.

---

## 4. Ranked: terrain representation for a machinery + destruction game

> As ranked before the decision. The user chose rank 2 (cubes everywhere, at 5 cm), with
> vehicles as voxel grids. Cylinder-cast wheels remove most of its contact downside.

| Rank | Approach | Fit | Notes |
|---|---|---|---|
| 1 | **Hybrid: fill-fraction soil field (10 cm, smooth, volume-exact) + cube voxels for structures (5 cm)** | 9/10 | Dirt Town feel for dirt, Teardown feel for buildings, one ray marcher with two brick types |
| 2 | Cubes everywhere (5 cm), soil as granular cube automaton | 7/10 | Simplest, a consistent look. Bumpy vehicle contacts unless you use height-field patches. Steps visible in piles |
| 3 | True SDF everywhere (Claybook style) | 6/10 | Beautiful and smooth, but no inherent volume conservation. Cube destruction loses its look |
| 4 | Layered height field + particles (likely what some dirt games do) | 6/10 | Cheapest for huge sites. No tunnels, overhangs or building destruction |
| 5 | Particle DEM soil | 4/10 | Most physical. Too heavy alongside everything else |

---

## 5. Sources

- Dirt Town: [Steam](https://store.steampowered.com/app/5275590/Dirt_Town/),
  [demo](https://store.steampowered.com/app/5471710/Dirt_Town_Demo/),
  [ModDB](https://www.moddb.com/games/dirt-town), [VGDB](https://www.vgdb.co/games/dirt-town),
  [first look video](https://www.youtube.com/watch?v=nRWx8_2-bBs),
  [univers-simu](https://en.univers-simu.com/news/dirt-town-demo-gratuite-physique-terrain-simulation-234356/),
  fan guides listed above (unofficial)
- Dirt Digger / Zirtola: [zirtola.com](https://www.zirtola.com/),
  [game page](https://www.zirtola.com/games/dirt-digger),
  [changelog](https://www.zirtola.com/games/dirt-digger/changelog),
  [trailer](https://www.youtube.com/watch?v=xSNt-S0IHZE),
  [First Look](https://www.youtube.com/watch?v=UcRY6JFFaiM),
  [Devlog 08](https://www.youtube.com/watch?v=sS3cJf1MsJ8)
- Claybook GDC talk: [GDC Vault](https://gdcvault.com/play/1025030/Advanced-Graphics-Techniques-Tutorial-GPU)
- Real-time earthmoving: [Algoryx multiscale terrain](https://www.algoryx.se/papers/terrain/multiscale_terrain.pdf),
  [wheel-loader sim-to-real gap](https://arxiv.org/html/2310.05765v3),
  [voxel sands and soils (U. Regina)](https://ourspace.uregina.ca/handle/10294/6563)
- Digger (Unity) SDF voxels: [docs](https://ofux.github.io/Digger-Documentation/CustomVoxelGenerator.html)
