# System Design v2: All-Voxel, 5 cm, Far View

The current design. It replaces the earlier ideas of smooth soil and mixed 10 cm / 5 cm
resolutions in the other files. Where they disagree, this file wins.

## 0. Decisions locked (2026-12-06)

| Decision | Choice |
|---|---|
| Look | **Everything is voxels, nothing is smooth.** Dirt, water, buildings, vehicles, debris |
| Voxel size | **5 cm everywhere** (one constant, so it can change later) |
| Target hardware | **As low as possible, with settings to scale up.** The Legion Go (Ryzen Z1 Extreme) is the baseline |
| Order | **Terrain generation → terrain editing → destruction → stress collapse.** Then vehicles, liquids, lighting upgrades |
| Vehicles and machinery | **Voxel grids**, destructible like the terrain |
| Every voxel carries | Its colour and material. Its bond and stress behaviour comes from its material, its neighbours and the structure it belongs to (section 1) |
| Repository | [FroznExplosion/Voxel-DIg](https://github.com/FroznExplosion/Voxel-DIg) |

---

## 1. What a voxel carries

Billions of voxels mean every byte per voxel costs gigabytes. The rule: **store per voxel only
what differs per voxel. Derive the rest from the material, the neighbours or the region.**

| Data | Where it lives | Cost |
|---|---|---|
| Solid or empty | A bit in the leaf's 64-bit occupancy mask | 1 bit |
| **Colour + material** | One byte per solid voxel: an index into its brick's palette. A palette entry is 4 bytes: RGB565 colour + material id. Most bricks need under 256 entries | **1 byte** |
| Colour variation (grain, speckle) | Not stored. A ±4–8% value shift hashed from the voxel position in the shader, scaled per material. It gives life with no palette cost | 0 |
| Damage / health | A sparse hash, holding only damaged voxels (4 bits each) | ~0 until damaged |
| Structure id ("which building or object is this part of") | Per brick, with sparse per-voxel overrides where two structures meet in one brick | ~0 |
| **Bond to each neighbour** | **Not stored per voxel pair.** Derived: two touching voxels of the same structure are bonded with strength `bond(materialA, materialB)` from a table. Different structures only rest on each other (compression and friction, no tension). Welds and glue are explicit sparse records | ~0 |
| **Stress / load** | **Not stored per voxel.** Solved on demand on a coarse cluster graph of the affected structure (section 9) | Transient |
| Fluid level, temperature, fire, moisture | Separate sparse layers, only where active (brickcity's `BrickFluid` lesson: liquid is a layer, not a terrain material) | Only where active |

**Overflow:** a brick whose palette would exceed 256 entries (heavy painting or scorching) switches
to a direct format with 3 bytes per voxel (RGB565 + material). That is rare and local.

**Material table** (≤ 256 entries): density, compressive and tensile strength, cohesion,
friction, granular flag and slide distance (angle of repose), flammability, hardness (tool
resistance), roughness, emissive, liquid flag, and sound and particle ids.

---

## 2. The world data structure

### 2.1 A sparse 64-tree with three levels and a top grid

```
Sector  64³ voxels (3.2 m)  ── 64-bit mask: which of its 4³ bricks are non-empty, + uniform flags
 └ Brick 16³ voxels (0.8 m) ── 64-bit mask: which of its 4³ leaves are non-empty, palette ref
    └ Leaf 4³ voxels (0.2 m) ── 64-bit occupancy mask, payload offset
       └ Voxel 5 cm          ── 1 byte palette index, stored only for set bits (popcount)
Top: a clipmap grid of sector pointers per LOD ring (section 4)
```

- **Every level is a 4³ fan-out with a 64-bit child mask.** Child lookup is
  `popcount(mask & ((1 << i) - 1))`, so children are packed with no empty slots. This is the
  "sparse 64-tree" from the [dubiousconst282 guide](https://dubiousconst282.github.io/2024/10/03/voxel-ray-tracing/).
  It measured faster than brickmaps and octrees for traversal, and 64-bit masks map onto GPU
  bit operations.
- **Uniform nodes.** A brick or sector that is entirely one material, such as solid rock
  underground, is stored as a single value with no children and no payload. Interior terrain
  therefore costs almost nothing, and memory follows surface area.
- **Masks and payload are separate buffers.** Traversal, shadow rays and AO rays read only the
  masks, which stay small and cache-friendly. The colour byte is read once, at the hit. Teardown
  likewise keeps a 1-bit-per-voxel volume for secondary rays.
- **Payload only for solid voxels**, packed by popcount, so empty space inside a leaf costs
  nothing.
- **Edits are local:** rewrite one leaf mask, its payload run, and the parent bits if the leaf
  became empty or full. A brick is the unit of upload (≤ 64 leaves).

### 2.2 Memory

A surface leaf holds about 8 bytes of mask, a payload of roughly 20–40 solid voxels at 1 byte each,
and a few bytes of node overhead: **about 48 bytes per surface leaf**.

| Region | Size | Surface leaves | Memory |
|---|---|---|---|
| Full-res simulation region (CPU, editable, physics) | 192 × 192 m (Low) | ~1.8 M | ~90 MB |
| | 256 × 256 m (Medium) | ~3.2 M | ~160 MB |
| | 384 × 384 m (High) | ~7.3 M | ~350 MB |
| One LOD ring on the GPU (1024 voxels across, section 4) | — | 0.1–0.2 M | 5–10 MB |
| Ten rings to ~13 km | — | 1–2 M | **50–100 MB** |

(Surface factor 2 for the simulation region, 1.5–3 for rings. Estimates, to be replaced by
measurement in the first phase.)

---

## 3. "Billions of cubes on screen, with unseen faces removed"

**Ray marching already is the minimum.** Every pixel's ray stops at the first solid voxel it
meets, so:

- **Hidden voxels and hidden faces are never touched.** Not culled, never reached.
- At most **one voxel face is shaded per pixel**: 0.92 M at 1280 × 720, 2.1 M at 1080p.
  Rasterisation, even with perfect face culling, still draws exposed faces that are behind
  other things (overdraw), plus triangle setup for each.
- The cost is **ray steps**, so the work goes into skipping empty space (2.3, 6) and keeping
  far geometry at the right LOD (4).

Through the LOD rings, the visible world is equivalent to hundreds of billions of 5 cm voxels,
while the GPU stores 1–2 M leaves and shades under a million pixels.

**Rasterising meshes** (binary greedy meshing, vertex pulling, multi-draw indirect) is the
alternative used by Minecraft-style engines and LOD mods such as Distant Horizons and Voxy. It is
rejected for the world: every edit remeshes, and brickcity measured mesh uploads stalling
Godot's main thread. It remains an option only for tools and editors.

---

## 4. LOD for far view: voxel clipmap rings

### 4.1 The rule

Use the coarsest voxels that still look like voxels: a ring switches to voxels twice as big at the
distance where the current voxel shrinks to about **one pixel × k** (k is the quality setting).
The video did exactly this ("every ring starts so far away that one cube is about one pixel").

Pixels per radian = screen height / (2 tan(fov/2)). For a 70° vertical FOV that is 514 at 720p
and 771 at 1080p. Ring *i* has voxels of 5 cm × 2^i and ends at `0.05 × 2^i × px_per_rad × k`.

| Ring | Voxel | Ends at (720p, k = 1) | Ends at (1080p, k = 1) |
|---|---|---|---|
| 0 | 5 cm | 26 m | 39 m |
| 1 | 10 cm | 51 m | 77 m |
| 2 | 20 cm | 103 m | 154 m |
| 3 | 40 cm | 206 m | 308 m |
| 4 | 80 cm | 411 m | 617 m |
| 5 | 1.6 m | 823 m | 1.2 km |
| 6 | 3.2 m | 1.6 km | 2.5 km |
| 7 | 6.4 m | 3.3 km | 4.9 km |
| 8 | 12.8 m | 6.6 km | 9.9 km |
| 9 | 25.6 m | 13 km | 20 km |

Inside a ring, voxels cover 1–2 pixels, and TAA smooths the rest. k = 2 (High) doubles every
distance.

### 4.2 Why it is fast

- **Every ring is the same size in voxels**: about 1024 across horizontally (2 × 514 × k at
  720p). Each ring therefore costs about the same memory and generation work, and **each
  doubling of view distance adds one ring**, a few MB.
- **Toroidal addressing.** Each ring is a wrap-around grid of sector slots. When the camera moves
  one sector (64 voxels at that ring's size), only the new slab of sectors is regenerated. Nothing
  is copied. This is the clipmap technique from geometry clipmaps and voxel cone tracing
  (Losasso & Hoppe; [NVIDIA VXGI clipmaps](https://cgvr.cs.uni-bremen.de/theses/finishedtheses/VoxelConeTracing/S4552-rt-voxel-based-global-illumination-gpus.pdf)).
  Ring 9 moves a slab only every 1.6 km.
- **Far rings are generated directly at their own resolution** by the terrain generator. Far
  terrain never exists at 5 cm, so a 13 km view does not need 13 km of full-res data.
- **Edits reach far rings by downsampling.** An edited sector at full res marks its coarser
  ancestors dirty, and the mip chain is rebuilt for those sectors only (a compute pass, section 7).
- **One ray crosses the rings.** The march picks the ring for its current distance and steps
  through that ring's tree. Moving outward only ever goes to coarser data, so step counts stay
  bounded.

### 4.3 Downsampling rules (the visual quality of the far view)

- **Occupancy:** a coarse voxel is solid if ≥ 3 of its 8 children are solid. Plain majority (≥ 4)
  makes thin things such as poles, fences and tree trunks vanish early, the video's "balls on
  sticks". Any-child makes everything bloated. Make the threshold a per-material setting:
  structural and thin materials use 2.
- **Colour:** average only the children whose faces are exposed to air. Interior children are
  never seen, and averaging them in darkens far terrain toward dirt or rock colour.
- **Material:** the most common among exposed children.
- **Generator-made rings** follow the same rules, computed analytically per coarse voxel, so
  generated and downsampled rings match where they meet.

### 4.4 Hiding ring changes

- **No cracks:** there are no meshes, so the only possible artefact is a detail step.
- **Stochastic boundaries:** jitter each pixel's ring-switch distance with blue noise (±10%) so TAA
  blends the transition instead of showing a line.
- **Aerial perspective** (section 8) fades distant rings into the atmosphere, which hides LOD and
  sells the scale.
- **Hysteresis** on slab updates keeps rings from regenerating while the camera jitters at a sector
  edge.

### 4.5 Beyond the last ring

Past the last ring (13 km at 720p with ten rings), draw a horizon heightfield and the sky.
Settings choose 7–10 rings (section 11).

### 4.6 Secondary rays use coarser rings

Shadow and AO rays switch to coarser levels as they travel, like cone tracing:
`level = max(ring_of_pixel, log2(t / d0))`. Far shadows and large-scale AO then cost a few steps.

---

## 5. Frame pipeline (Legion Go, Low, 1280 × 800 output, render scale ~0.67)

| # | Pass | Notes | Budget |
|---|---|---|---|
| 1 | Upload | Dirty bricks from the CPU core through the staging ring. Coalesced per frame, byte-capped | 0.3 ms |
| 2 | Generation / slab update | Compute pass for new ring slabs and the mip rebuild of dirty sectors. Time-sliced | 0.5 ms |
| 3 | Beam pre-pass | March at 1/8 resolution to get a conservative start depth per 8×8 tile | 0.4 ms |
| 4 | Primary march | Rings, 64-tree, colour fetch, writes albedo, normal, depth, **motion vectors** | 2.5 ms |
| 5 | Objects | Vehicles and debris grids. Per-tile object lists, ray into each object's grid in object space | 0.8 ms |
| 6 | Sun shadow | **Built:** a ray a pixel towards the sun, hard or soft, on every tier (0.3 ms flat, 0.5-1.2 on the planet). No shadow map: not needed | 0.6 ms |
| 7 | AO | Low: voxel-corner AO at the hit from neighbour masks (near). Medium and up: half-res RT AO | 0.4 ms |
| 8 | Shade | Sun, sky ambient, AO, emissive, per-material response, fog and aerial perspective | 0.6 ms |
| 9 | Godot passes | Opaque meshes if any (characters), particles, transparent, UI | 1.5 ms |
| 10 | TAA / FSR2 upscale, sharpen | Godot's FSR2 needs our motion vectors (pass 4) | 1.0 ms |
| | Headroom on a 16.6 ms frame (60 fps) | Thermal and driver margin, which the Legion Go needs (brickcity measured 90–99 °C) | ~8 ms |

The CPU runs in parallel: simulation, edits, physics and structure on worker threads, and Godot's
main thread for gameplay and UI. **No renderer read-backs and no waits on workers during play**
(brickcity's rules).

**Integration detail:** the compositor passes run at the internal resolution, before upscaling.
To stay stable under FSR2 and TAA, they must write depth and **velocity** into Godot's buffers for
voxel pixels.

---

## 6. Performance features, new and carried over

| Feature | Gain | Status |
|---|---|---|
| Sparse 64-tree, popcount children, masks apart from payload | Fewer steps, fewer cache misses | New (replaces 8³ bricks) |
| Uniform nodes for solid interiors | Memory follows surface | New |
| Clipmap LOD rings, generated per ring, toroidal | Constant cost per doubling of view distance | New detail |
| Per-column max-height skip for all rays | Video: worst case 20 → 56 fps | Kept |
| Beam pre-pass (coarse start depth) | ESVO-style. Fewer steps for primary rays | New |
| Secondary rays on coarser rings (cone rule) | Cheap far shadows and AO | New |
| Cached light-space sun shadow map, time-sliced + dirty-region updates | Not needed: the ray a pixel is cheap enough (Status.md, sun shadows) | Dropped |
| Half-res AO and shadows, bilateral upsample | ~4× fewer secondary rays | Kept |
| Debris leaves the world; GPU-predicted crowd flight | Video: 15× faster; 2 → 80 fps | Kept (brickcity built the same for crumbs) |
| 8×8 thread tiles in Morton order | Ray coherence | New |
| Step cap per ray with fog fallback | Bounded worst case at grazing angles | New |
| Dynamic resolution (target frame time) | Holds 60 fps through heat throttling | New |
| Dirty-brick coalescing and a byte cap per frame | No upload spikes during big collapses | Kept |
| CPU: job system, SIMD mask ops, per-sector locks, no Godot nodes per object | Brickcity: node creation was 8–42 ms ticks | Kept |
| 2.5D-first generation (heights per column, 3D noise only in cave and overhang bands) | Far cheaper slab generation | New |

---

## 7. GPU compute jobs (for terrain generation, streaming and the rest)

| Job | GPU | Note |
|---|---|---|
| Terrain generation for ring slabs and far rings | Yes | Deterministic integer hashing, identical to the CPU generator |
| Full-res terrain for the simulation region | CPU and GPU, the same generator | Physics needs the CPU copy. The GPU copy for rendering is generated, not uploaded |
| Mip rebuild after edits | Yes | Dirty sectors only |
| Streaming: feedback, decode, slot updates | Yes, disk I/O on the CPU | Saved edits are stored as compressed sector deltas |
| Debris flight, granular and water kernels (cosmetic and far) | Yes | Gameplay-relevant simulation near the player stays CPU-authoritative |
| Shadow map, AO, lighting cache | Yes | — |

---

## 8. Visual features that keep the blocky look

| Feature | What it adds | Cost | Setting |
|---|---|---|---|
| **Per-voxel colour + hashed variation** | Grain and speckle without palette growth | ~0 | All |
| **Voxel-corner AO** from neighbour occupancy at the hit | Crisp contact darkening, readable edges near the camera | Low | All |
| **Physically based sky + aerial perspective** ([Hillaire 2020](https://diglib.eg.org/handle/10.1111/cgf14050), LUT-based, used in Unreal) | Depth and scale in the far view, and hides LOD | Low (small LUTs) | All |
| Height fog | Valleys and atmosphere | Low | All |
| Soft sun shadows (jittered rays + TAA) | Long evening shadows. **Built** | Medium | Medium+ |
| Ray-traced AO, half res | Large-scale occlusion indoors | Medium | Medium+ |
| Face-edge lines (a faux bevel) near the camera, fading with distance | Teardown-like crispness on 5 cm cubes. Fades out to avoid shimmer | Low | Optional |
| Volumetric light shafts (froxels, shadowed by coarse occupancy) | Dust and god rays after destruction | Medium | High+ |
| Emissive voxels + bloom (light lists; ReSTIR DI later) | Lamps, lava, fire | Low to medium | All / High+ |
| Glass and leaves via blue-noise dithered transparency + TAA (Teardown's method) | Transparency without sorting | Low | All |
| Water as voxels: animated normals on top faces, ray-marched reflections, depth tint | Blocky but alive | Medium | All |
| Per-voxel scorch and wet darkening (the colour is per voxel) | Destruction leaves marks | ~0 | All |
| Dust and smoke GPU particles on breaks | Weight and impact | Low | All |
| Tonemap (AgX), auto exposure, colour grading LUT, FSR sharpening | A finished image | Low | All |
| Per-voxel-face radiance cache (path-traced GI) | Bounce light, real interiors | High | High / Ultra |

---

## 9. Destruction and stress, with the data above

1. **Carve** (CPU, jobs per brick). Clear the bits, emit removed voxels as debris, mark bricks
   dirty, and mark the damage hash for the voxels around the edit (scaled by tool energy and
   material hardness).
2. **Debris.** Removed voxels fly free outside the world. Beyond a crowd threshold, their flight
   is predicted on the GPU. They re-enter the world where they land, or are swept up after a
   while (a cap setting).
3. **Islands.** A bounded flood fill from the neighbours of carved voxels, at brick level first,
   then voxel level in touched bricks. A region that reaches no anchor (bedrock, or ground for
   structures) becomes a rigid body with its own voxel grid.
4. **Stress (structures).** Build a cluster graph of the affected structure. Nodes are 4³ leaves
   or 16³ bricks, with mass from voxel count × density. Link strength is the sum of the bonds
   across the shared face: `bond(matA, matB)` per touching voxel pair, reduced by damage.
   Accumulate load from top to anchors. A link over strength breaks: split, re-solve,
   cascade. It runs on a worker, never waited on. This follows brickcity's tension-only joints
   and `strength_tree`.
5. **Terrain** never runs the stress solve. It uses cohesion rules instead (brickcity's
   `terrain_collapse`): rock holds overhangs, dirt holds small ones, sand and gravel never hang
   and fall as granular voxels.

---

## 10. Vehicles and machinery as voxel grids

| Part | Design |
|---|---|
| **Representation** | Each part (chassis, cab, boom, arm, bucket, blade, wheels, tracks) is its own 5 cm voxel grid (a small 64-tree) with a transform, in the same format and palette scheme as the world |
| **Rendering** | The objects pass (5): per screen tile, a list of object boxes. Each ray enters an object's grid in object space and marches it. Dozens of machines plus hundreds of debris bodies |
| **Shadows and AO** | Objects are inserted into the shadow and AO occupancy at coarse resolution, so machines cast and receive shadows like the world |
| **Physics body** | One Jolt body per part, with a compound of boxes from a greedy box decomposition of the part's voxels. Rebuilt on a worker after damage (brickcity uses merged boxes the same way) |
| **Terrain collision** | Jolt static box compounds per terrain sector near bodies, cached and rebuilt on edit (start here). A custom voxel shape later if needed |
| **Wheels on 5 cm steps** | Jolt `WheeledVehicleController` with **cylinder casts** rather than single rays, plus suspension, so 5 cm steps feel like gravel, not stairs. The voxel wheel grid is drawn spinning |
| **Tracks** | Jolt `TrackedVehicleController` with many road wheels. The track grid is drawn moving |
| **Hydraulics** | Hinge and slider constraints with motors and **force limits**: a bucket in rock stalls |
| **Destruction** | Carving a part runs the same island split. Pieces detach as new bodies. A joint breaks when the voxels holding its anchor are gone. A destroyed cylinder disables its motor |
| **Digging** | Terrain voxels inside the bucket's interior volume are carved into the bucket's contents: a count plus a colour and material histogram, drawn as a voxel pile filling the bucket grid from the bottom. Volume-exact and all voxels. Dumping turns the pile into debris voxels (GPU flight) that land and settle |
| **Granular settling** | A cube automaton: a voxel falls if empty below, then slides diagonally. Materials with a slide distance n > 1 may move n cells sideways per drop, which gives repose angles below 45° (n = 2 ≈ 27°). It runs on active leaves and sleeps when still |

---

## 11. Settings tiers

| Setting | Low (Legion Go) | Medium | High | Ultra |
|---|---|---|---|---|
| Output / render scale | 1280 × 800 / 0.67 + FSR2 | 1600 × 1000 / 0.67 | 1440p / 0.77 | Native |
| LOD pixel factor k | 1 | 1.25 | 2 | 2–3 |
| LOD rings (view distance at 720p, k = 1) | 7 (~3 km) | 8 | 9 | 10 (13 km+) |
| Simulation region | 192 m | 256 m | 384 m | 384 m+ |
| Sun shadows | Per-pixel rays, hard | Per-pixel rays, hard | Per-pixel rays, soft | Soft, more samples |
| AO | Voxel corners | + half-res RT AO | Full-res RT AO | + longer range |
| GI | Sky ambient | Face cache, low budget | Face cache | Face cache, high budget |
| Volumetrics | Height fog | Height fog | Light shafts | Shafts, higher resolution |
| Debris cap / crowd threshold | Low | Medium | High | High |
| Face-edge lines | Off | On, near | On | On |

Every setting is a runtime switch, so tests run on the defaults, as in brickcity.

**Lighting is always player-selectable (user decision, 2026-12-06).** Every lighting feature (sun
shadows, AO, GI, volumetrics, and any real ray-traced lighting) is an in-game option with an Off or
cheap setting, not only a preset. Ray-traced lighting is expected to be too expensive for most
machines: it is opt-in, off on Low and Medium by default, and the game must look right without it.
**On where the computer can run it, off elsewhere (user decision, 2026-12-24):** until there are presets a dedicated
graphics card gets sun shadows and Corners and sky, unless it proves too slow in play; graphics built into the processor
get neither: no sun shadows, Corners (`Settings.rays`, `RayWatch`). The carried lantern's shadows likewise ([Lamp.md](Lamp.md)). That goes before the table's "Per-pixel rays, hard" on Low.

---

## 12. Roadmap, in the order chosen

| Phase | What | Gate (Legion Go, Low, editor closed, warm machine) |
|---|---|---|
| **P0 Foundations** | New repo. Godot 4.6 shell, C++ GDExtension with godot-cpp and its own Jolt. The 64-tree, upload ring, compositor ray marcher writing depth and velocity, settings scaffold, headless probes | One static 64³-sector scene renders correctly. Probes pass |
| **P1 Terrain generation + LOD** | Deterministic 2.5D generator (biomes, strata, colours, caves in bands), CPU and GPU identical. Clipmap rings with toroidal slabs. Downsample rules. Sky and aerial perspective. Fly-through camera | 60 fps with a 3 km view while flying at 50 m/s. No visible ring lines. Generation within budget |
| **P2 Terrain editing** | Dig, place, carve and paint tools. Edit store (sector deltas), save and load, mip propagation, voxel collision boxes, player controller on voxels | 100k voxels edited in one frame with no frame over 20 ms. Edits visible at every ring |
| **P3a Destruction** | Debris (free flight + GPU crowds), islands → Jolt bodies with grids, damage hash, objects render pass | Collapse of a 50 m structure holds 60 fps mean, worst under 33 ms |
| **P3b Stress collapse** | Cluster graph, bond table, cascade on workers | Long spans and gutted floors fail believably. Solve under 3 ms a tick |
| P4 Vehicles and machinery | Voxel-grid machines, wheels and tracks, hydraulics, digging into the bucket, granular settling | An excavator loads a truck at 60 fps |
| P5 Liquids | Voxel water layer, volume-conserving, sleeping | A dam breach floods a valley at 60 fps |
| P6 Lighting and polish | RT AO, soft shadows, face radiance cache, volumetrics | High preset at 60 fps on a mid desktop GPU |

---

## 13. The repository

This repo: [FroznExplosion/Voxel-DIg](https://github.com/FroznExplosion/Voxel-DIg). Phase 0 starts
from [Handoff-Phase0.md](Handoff-Phase0.md). It copies brickcity's build setup: godot-cpp
submodule, SCons, probes and the test-window config ([BrickcityLessons.md](BrickcityLessons.md)).
The full list of performance and visual features is [PerfAndVisuals.md](PerfAndVisuals.md).

---

## Sources for this pass

- [dubiousconst282: sparse 64-trees](https://dubiousconst282.github.io/2024/10/03/voxel-ray-tracing/)
- [ESVO, Laine & Karras (beam optimisation)](https://research.nvidia.com/sites/default/files/publications/laine2010tr1_paper.pdf)
- [NVIDIA VXGI talk: 3D clipmaps, toroidal updates](https://cgvr.cs.uni-bremen.de/theses/finishedtheses/VoxelConeTracing/S4552-rt-voxel-based-global-illumination-gpus.pdf),
  [GPU Gems 2 ch. 2: geometry clipmaps](https://developer.nvidia.com/gpugems/GPUGems2/gpugems2_chapter02.html),
  [Clipmap](https://en.wikipedia.org/wiki/Clipmap)
- [Aokana: SVDAG, LOD, streaming, Hi-Z](https://arxiv.org/abs/2505.02017v1)
- [Dolonius et al.: compressing colour data for voxelized surfaces](https://www.cse.chalmers.se/~uffe/dolonius2017i3d.pdf)
- [Hillaire 2020: sky and atmosphere](https://diglib.eg.org/handle/10.1111/cgf14050),
  [C++ implementation](https://www.Github.com/AirGuanZ/AtmosphereRenderer)
- [NVIDIA spatiotemporal blue noise](https://developer.nvidia.com/blog/rendering-in-real-time-with-spatiotemporal-blue-noise-textures-part-1)
- [Teardown breakdown (1 bit per voxel volume, dithered transparency)](https://juandiegomontoya.github.io/teardown_breakdown.html)
- [Voxagon year summary (8³ chunks, 3D bitmap)](https://blog.voxagon.se/2024/12/29/year-summary.html)
- Far-view LOD mods for comparison: [Distant Horizons](https://modrinth.com/project/distanthorizons),
  [Voxy](https://modrinth.com/mod/voxy) ([DeepWiki](https://deepwiki.com/MCRcortex/voxy))
- [binary greedy meshing (the rasterising alternative)](https://github.com/cgerikj/binary-greedy-meshing)
