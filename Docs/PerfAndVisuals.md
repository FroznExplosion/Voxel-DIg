# Performance and Visual Features: the Full Catalogue

Every performance and visual idea from the research passes, in one place. Each row says which
phase builds it, which settings tier turns it on, and where it came from.

- The design these plug into: [SystemDesign.md](SystemDesign.md).
- Phases: P0 foundations, P1 terrain generation + LOD, P2 terrain editing, P3a destruction,
  P3b stress collapse, P4 vehicles and machinery, P5 liquids, P6 lighting and polish, "Later"
  for after that.
- Tiers: Low (Legion Go), Medium, High, Ultra. "All" means always on.

**Rule for every row:** nothing is believed without a probe or a timing. A feature lands with its
measurement, taken with the editor closed and the machine warm (brickcity's discipline).

---

## 1. Rendering performance

| # | Feature | What it buys | Phase | Tier | Source |
|---|---|---|---|---|---|
| R1 | **Ray marching instead of meshes** | At most one voxel face shaded per pixel. Hidden voxels and faces are never touched. No remeshing, no mesh uploads | P0, **Built** (0dc04c3) | All | Teardown; the video; brickcity's measured mesh-upload stalls |
| R2 | **Sparse 64-tree** (sector 64³ → brick 16³ → leaf 4³), popcount child addressing | Fewer steps than octrees or brickmaps, compact nodes | P0, **Built** (0dc04c3) | All | [dubiousconst282](https://dubiousconst282.github.io/2024/10/03/voxel-ray-tracing/) |
| R3 | **Masks stored apart from payload**: rays read bits only, colour fetched once at the hit | Cache-friendly traversal, cheap secondary rays | P0, **Built** (0dc04c3) | All | Teardown's 1-bit shadow volume |
| R4 | **Uniform nodes** (all air or all one material = one value) | Solid ground costs nothing. Memory follows surface | P0, **Built** (0dc04c3): sector, brick and leaf uniform nodes, plus a per-brick fill mask | All | Common practice; Voxagon 3D bitmaps |
| R5 | **Step cap per ray** with a fog or sky fallback | Bounded worst case at grazing angles | P0, **Built** (0dc04c3): default cap 256, sky fallback | All | — |
| R6 | **8×8 thread tiles in Morton order** | Ray coherence, fewer divergent warps | P0, **Built** (0dc04c3) | All | — |
| R7 | **Render scale + FSR2 upscale**, with voxel **depth and motion vectors** written into Godot's buffers | 2–2.5× fewer rays at near-native look. Stable under TAA | P0, **Built** (0dc04c3): FSR2 at 0.67; depth and velocity via the composite pass (Status.md spikes 1-2) | All (scale varies) | Godot FSR2; brickcity's FSR 2.2 option |
| R8 | **Per-column max-height skip** for primary, shadow and AO rays | Video: ~half the steps; the worst case went from 20 to 56 fps in grass | P1, **Built** early (MarchExperiments.md): voxel-exact max-height pyramid, also per ring | All | The video |
| R9 | **Beam pre-pass**: march at 1/8 resolution for a conservative start depth per tile | Primary rays skip the empty space above terrain | P1 | All | [ESVO, Laine & Karras](https://research.nvidia.com/sites/default/files/publications/laine2010tr1_paper.pdf) |
| R10 | **Clipmap LOD rings**: the voxel size doubles where a voxel reaches about 1 px. Every ring is about 1024 voxels across | Each doubling of view distance costs one ring (5–10 MB). About 13 km at 720p with ten rings | P1, **Built** (Phase 1, 2026-12-07): 8 rings of 16^3 sectors, 5 cm to 6.4 m, 3.3 km | Rings: 7 / 8 / 9 / 10 | The video; [NVIDIA 3D clipmaps](https://cgvr.cs.uni-bremen.de/theses/finishedtheses/VoxelConeTracing/S4552-rt-voxel-based-global-illumination-gpus.pdf) |
| R11 | **Toroidal (wrap-around) ring addressing**: moving one sector regenerates one slab, nothing is copied | Camera motion costs a thin slab per ring | P1, **Built** (Phase 1, 2026-12-07) | All | [GPU Gems 2 ch. 2](https://developer.nvidia.com/gpugems/GPUGems2/gpugems2_chapter02.html) |
| R12 | **Far rings generated directly** at their own resolution | A far view without full-res data | P1, **Built** (Phase 1, 2026-12-07): CPU workers | All | — |
| R13 | **Hysteresis** on slab updates | No regeneration churn while the camera sits at a sector edge | P1, **Built** (Phase 1, 2026-12-07): a ring moves when the camera is 2 sectors past centre, by as many layers as it is behind (2026-12-30) | All | — |
| R14 | **Secondary rays step to coarser rings** as they travel (cone rule `level = max(ring, log2(t/d0))`) | Far shadows and large AO in a few steps. Sun rays do it by leaving ring after ring; coarser sooner saved 2-18% of the steps (Handoff-SunShadows.md) | P1, **built** for sun shadows that way | All | Voxel cone tracing |
| R15 | **Cached light-space sun shadow map**, time-sliced and refreshed for edited regions | Replaces a shadow ray per pixel on Low (the sun moves slowly, edits are local) | P1, **not needed** so far: a sun ray per pixel costs about 0.3 ms, on the planet 0.5-1.2 (Status.md, sun shadows steps 2 and 3) | Low, Medium | Brickcity's baked sun shadows (Terrain.md 19.9) |
| R16 | **Dynamic resolution** to a frame-time target | Holds 60 fps through heat throttling on the Legion Go | P1 | All | Brickcity heat log: 90–99 °C under load |
| R17 | **Stochastic ring boundaries** (blue-noise jitter of switch distance ±10%, resolved by TAA) | No visible LOD lines, with no extra rays | P1, **Built** (Phase 1, 2026-12-07): per-pixel jitter of 0 or 1 sector, resolved by TAA | All | [NVIDIA spatiotemporal blue noise](https://developer.nvidia.com/blog/rendering-in-real-time-with-spatiotemporal-blue-noise-textures-part-1) |
| R18 | **Objects pass with per-tile object lists** (vehicles, debris bodies, each marched in object space) | Dozens of machines and hundreds of bodies without per-object full-screen cost | P3a | All | Teardown's box raster + march |
| R19 | **Half-res AO and shadows**, bilateral upsample | ~4× fewer secondary rays; tried for hard sun shadows: 2-8% of the pixels wrong, not used (Status.md, sun shadows step 3) | P6 | Medium+ | — |
| R20 | **Per-voxel-face radiance cache** (path-traced GI amortised over frames) | Bounce light at a fixed ray budget. Discrete faces make stable cache keys | P6 | High, Ultra | DoonEngine; [NAADF](https://www.cg.tuwien.ac.at/research/publications/2026/ulschmid-2026-naadf/ulschmid-2026-naadf-paper.pdf) |
| R21 | **Previous-frame depth as a ray start hint**, validated by a short back-step | Fewer primary steps in static views. Must be off where edits happened | Later | Optional | — |
| R22 | **Hardware RT** (AABB intersection shaders) for GI rays, if Godot 4.7+ exposes it | Faster incoherent rays on desktop GPUs | Later | Ultra | [Voxagon](https://blog.voxagon.se/2024/12/29/year-summary.html); [Godot 4.7 RT](https://phoronix.com/news/godot-4.7-dev-1-vulkan-rt) |

## 2. Data, upload and CPU performance

| # | Feature | What it buys | Phase | Tier | Source |
|---|---|---|---|---|---|
| D1 | **1 byte per solid voxel**: a palette index into the brick's palette (RGB565 + material). Direct 3-byte mode on palette overflow | Billions of voxels in feasible memory. Every voxel keeps its colour | P0, **Built** (0dc04c3) | All | [Dolonius et al.](https://www.cse.chalmers.se/~uffe/dolonius2017i3d.pdf) (why colour dominates) |
| D2 | **Dirty-brick upload ring**: coalesced per frame, with a byte cap | No upload spikes during big collapses | P0, **Built** (0dc04c3): coalesced per frame, byte cap 2 MB in play | All | Brickcity's per-tick budgets |
| D3 | **CPU-authoritative world, no GPU read-backs during play** | No stalls, and the separate render thread stays possible | P0, **Built** (0dc04c3) | All | Brickcity CLAUDE.md |
| D4 | **Never wait on a worker during play.** Poll `is_task_completed` | No main-thread blocks | P0, rule followed (no workers run during play yet; generation threads join at load) | All | Brickcity CLAUDE.md |
| D5 | **No Godot node per object or piece.** Flat C++ arrays, its own Jolt world | Brickcity measured 8–42 ms ticks from node and body creation | P0, **Built** (0dc04c3): voxels are rows in C++ arrays; own Jolt world compiled in (jolt_probe) | All | Brickcity EngineChoice.md |
| D6 | **Per-tick millisecond budgets** for edits, uploads, generation, solves | A tick may run out of time and finish next tick | P0, **partly built** (0dc04c3): uploads are byte-capped per frame; edits: ~2 ms at once, 3 ms a frame after (BackendPlan B1, 2026-12-12) | All | Brickcity |
| D7 | **Bit-parallel mask operations** (64 voxels per instruction), including a **bit-parallel flood fill** for islands | Island detection and edits many times faster than per-voxel loops | P2–P3a | All | — |
| D8 | **Sparse side layers** for damage, fluid, fire, moisture | Zero cost where inactive | P2+; fluid **Built** (WaterPlan step 1, 2026-12-15): water columns in 3.2 m tiles where water is; finite water with momentum (virtual pipes, step 5, 2026-12-17): a dam breach floods 80 m down a mountain in 40 s, no frame over 20 ms (`--flood`) | All | Brickcity `BrickFluid` |
| D9 | **Edit store as compressed sector deltas** over the deterministic generator | Small saves. Edits can be re-applied at any LOD | P2, **Built as an op log** (2026-12-10, EditPlan.md), **compacted into brick deltas** (2026-12-12, BackendPlan B4, `compaction_probe`): ordered shape ops (sphere / box; carve / fill / paint) in integer level-0 voxels, evaluated per voxel centre at any level on CPU and GPU; save = the log (36 B an op); `edit_probe`, `gpu_ring_probe` | All | — |
| D10 | **GPU mip rebuild of dirty sectors** (exposed-colour averaging) | Edits show at every ring without CPU work | P2, **replaced** (2026-12-10): GPU rings regenerate the sectors an op touches with the op applied (generator-made rings, SystemDesign 4.3), so no downsampling; per-voxel deltas would need this later | All | — |
| D11 | **2.5D-first generation**: column heights and strata, 3D noise only in cave and overhang bands | Slab generation an order of magnitude cheaper | P1, **Built** (Phase 1, 2026-12-07); **caves** 2026-12-10 (CavePlan.md): tunnels and chambers 0-40 m under the surface, exact brick bounds keep rock uniform, ring 0 only for now; overhangs not yet; **sea level** 180 m (WaterPlan step 4, 2026-12-16): sand beaches and sea bed, caves sealed under the sea, the sea itself a function (drawn, simulated only where woken) | All | — |
| D12 | **Deterministic integer-hash generator, identical on CPU and GPU** | Physics (CPU) and rendering (GPU) agree to the bit, with no uploads of generated terrain | P1, **Built** (2026-12-09; GPU by default, setting `terrain_gen` CPU / GPU): integer-only generator on the CPU; GLSL port bit-exact (`gpu_gen_probe`); rings 1+ generated on the GPU with no uploads (`gpu_ring_probe`) | All | Brickcity GpuOffload.md 2.3 |
| D13 | **Background generation on a local RenderingDevice** | Generation off the render thread | P1, **replaced**: a local RD cannot write the main RD's buffers, so generation runs as budgeted compute passes in the frame (GpuGenPlan.md decision 2) | All | Godot `create_local_rendering_device` |
| D14 | **Streaming feedback buffer**: the ray marcher flags missing sectors and the CPU loads them | Loads exactly what is seen | P1–P2 | All | Virtual texturing |
| D15 | **Simulation region** at full res around the player: 192 / 256 / 384 m | CPU memory ~90 / 160 / 350 MB | **Built** 2026-12-12 (BackendPlan B6): occupancy only, 128 / 192 / 256 m setting, 192 m = 108 MB (`sim_probe`) | Varies | SystemDesign.md 2.2 |
| D16 | **Terrain collision as cached box compounds per sector** near bodies, rebuilt on edit on a worker | Robust Jolt contacts with native box-box | P2, **Built** for the player (2026-12-08): occupancy snapshot from ring 0 on the main thread, greedy boxes + Jolt `StaticCompoundShape` on a worker, rebuilt when a sector is regenerated or edited (2026-12-10); ~1,270 boxes per surface sector, 0.15 ms per build (Status.md) | All | Brickcity merged boxes |
| D17 | **Separate render thread** when Godot's mode matures | Removes renderer waits from the main thread | Later | All | Brickcity WhereWorkRuns.md 3.1 |

## 3. Simulation performance

| # | Feature | What it buys | Phase | Tier | Source |
|---|---|---|---|---|---|
| S1 | **Debris leaves the world** and re-enters only at rest | Video: 15× faster than rewriting the world | P3a, **Built** 2026-12-11: pieces leave as one carve op each, become bodies, and are written back as one op with all their values after 30 frames asleep; they stay in the world until the GPU has them, so none is missing from the picture (2026-12-22, `--fall`; Status.md) | All | The video |
| S2 | **GPU-predicted crowd flight**: landing spot and time computed once, the GPU animates | Video: 2 → 80 fps with 4 M voxels airborne. Brickcity crumbs: worst tick 141.7 → 4–71 ms | P3a | All | The video; brickcity GpuOffload.md 2.1 |
| S3 | **Islands by bounded flood fill**, brick level first, early exit at an anchor | Collapse detection in ms | P3a, **Built** 2026-12-10: bit-parallel rows, 0.2-1.1 ms of fill (`core/islands`); pieces to 16.8 M voxels and 51 m since 2026-12-23, 0.1 s on a worker; larger ones are counted (`big_piece_probe`) | All | [Voxel continuity](https://legalian.github.io/voxel/2018/03/19/voxel-continuity-algorithm.html) |
| S4 | **Box-compound bodies built on workers** (greedy box decomposition) | No main-thread spikes when parts split off | P3a, **Built** 2026-12-11: 64^3 tiles, 0.06 ms for a 99k-voxel tower (`core/bodies`); voxels by brick, 10 m cube 1.6 MB (`core/body_grid`, 2026-12-22); contacts of big slanted pieces found by their turned box, 16 -> 0.1 ms (`core/compound_collide`, `piece_boxes_probe`); a 45 m tower falls with no frame over 10 ms (`--fall --big`); **big pieces break into rough chunks when they land hard**, colliding as hulls (`core/body_break`, 2026-12-23, `break_probe`) | All | Brickcity |
| S5 | **Debris caps and sweeping** | Bounded cost in long sessions | P3a, **partly built** 2026-12-13 (BackendPlan B7): specks land at once, over the 32-body cap the most rested is written back (`debris_probe`), and waits, solid and drawn, while the edit log has no room (`big_piece_probe`); a cut into more pieces than the cap lets them go in turn | Cap per tier | Brickcity PerfCaps.md |
| S6 | **Stress on a coarse cluster graph** (leaf or brick nodes), async, cascading | ~500× fewer nodes than voxels | P3b | All | Brickcity `strength_tree` |
| S7 | **Terrain cohesion rules instead of a stress solve** (rock holds, dirt holds small spans, sand never hangs) | Cheap believable ground collapse | P3b | All | Brickcity `terrain_collapse` |
| S8 | **Active-leaf sets and sleeping** for sand and water | A calm world costs nothing | P4–P5; water **Built** (WaterPlan step 1, 2026-12-15): active columns, 100k a tick nearest first (step 5; was 20k), calm tick 0.0002 ms | All | Brickcity `BrickFluid` |
| S9 | **Bucket contents as a count and a colour/material histogram**, drawn as a pile | Hundreds of voxels per scoop with no per-voxel tracking | P4 | All | — |
| S10 | **Cylinder-cast wheels + suspension** | Smooth driving over 5 cm steps | P4 | All | Jolt vehicles |

## 4. Visual features (all keep the blocky look)

| # | Feature | What it adds | Phase | Tier | Source |
|---|---|---|---|---|---|
| V1 | **Per-voxel palette colour + hashed per-material variation** (±4–8% value) | Grain and speckle with no memory cost | P0–P1, **Built** in P0 (0dc04c3): ±3–8% by material in the march shader | All | Teardown look |
| V2 | **Exposed-colour downsampling + per-material occupancy threshold** for far rings | Far terrain keeps its true colours. Thin things (poles, trunks) survive LOD | P1, **partly built**: far rings take the top voxel's colour (grass) and a 3/8 occupancy rule at generation; downsampling of edits comes with P2 | All | The video's "balls on sticks" |
| V3 | **Physically based sky + aerial perspective** (LUT-based) | Scale and depth in far views. Hides LOD. Day and night colour for free | P1 | All | [Hillaire 2020](https://diglib.eg.org/handle/10.1111/cgf14050) |
| V4 | **Height fog** | Valleys and atmosphere | P1, **Built** (Phase 1, 2026-12-07): Godot Environment fog applied in the march with Godot's formula (setting Fog) | All | — |
| V5 | **Voxel-corner AO** from neighbour masks at the hit | Crisp contact darkening near the camera | P1, **built** (2026-12-23, setting `ambient_shade`: Corners, or with V10's sky), flat world, planet and loose pieces | All | Classic voxel AO |
| V6 | **Tonemap (AgX), exposure, colour grading LUT, FSR sharpening (RCAS)** | A finished image | P1 | All | Brickcity LightRig (AgX, its own exposure) |
| V7 | **Per-voxel scorch, wet and paint** (recolour the palette entry or switch the brick to direct mode) | Destruction leaves marks | P3a | All | — |
| V8 | **Dust, smoke and spark GPU particles** on breaks | Weight and impact | P3a | All | — |
| V9 | **Soft sun shadows** (jittered sun rays + TAA) | Long evening shadows with soft edges | P6; **built**, hard (default) and soft, for terrain and loose pieces, flat world and planet (2026-12-23, setting `sun_shadows`), Handoff-SunShadows.md | High+ | The video's evening light |
| V10 | **Ray-traced AO** (half res on Medium) | Large-scale occlusion indoors and under overhangs | P6, **built** (2026-12-23, setting `ambient_shade`: Corners and sky, the default where the card can run it, `Settings.rays`; a ray per four pixels, its own averaging), flat world, planet, loose pieces | Medium+ | Teardown |
| V11 | **Face-edge lines** (a faux bevel) near the camera, fading with distance | Teardown-like crispness on 5 cm cubes, with no shimmer far away | P6 | Optional (Medium+) | — |
| V12 | **Volumetric light shafts** (froxels, shadowed by coarse occupancy) | God rays through dust after destruction | P6 | High+ | — |
| V13 | **Emissive voxels + bloom** (light lists; ReSTIR DI later) | Lamps, lava, fire | P6; **the first lamp is built**: one lantern to carry, with shadows (2026-12-24, setting `lamp`, [Lamp.md](Lamp.md)) | All / High+ | — |
| V14 | **Blue-noise dithered transparency + TAA** for glass and leaves | Transparency without sorting | P6 | All | [Teardown breakdown](https://juandiegomontoya.github.io/teardown_breakdown.html) |
| V15 | **Water voxels**: animated top-face normals, ray-marched reflections, depth tint, edge foam | Blocky but alive | P5; **Built** in part (WaterPlan steps 2 and 4, 2026-12-15/16): a water pass over simulated water up to 100 m (a 64 x 64 tile table, a pool of 1,024 tiles at 20 cm, rays clipped to the water's box; 0.32 ms mean during the `--flood` pass) and the generated sea to the last ring; animated normals, fresnel sky, depth tint, glint; 0.06-0.08 ms with a pond in view, 0.02-0.04 with the sea; **waterfalls and foam** (WaterPlan section 11, 2026-12-18): falling sheets over drops, foam where water lands or runs fast, ripples drifting with the flow (0.46 ms mean in the `--flood` pass); far water drawn from per-tile summaries out to 410 m (section 13); under water: Snell's window, depth light, caustics (section 14); splashes (spray crown, jet, rings; section 16); sea waves traced as a height field with foam in the shallows (section 18; 0.10 ms looking along the sea); distant water out to ~3.3 km, a span a tile (section 19); `--flood` water pass 0.51 ms mean (2026-12-19); **one moving tint a voxel** on the planet (section 24, 2026-12-30); no terrain reflections yet | All | — |
| V16 | **Short reflection rays** for wet and metal voxels | Puddles and steel catch light | P6 | High+ | — |
| V17 | **Clouds + cloud shadows** (2D layer first) | Moving light over a far landscape | P6 | Medium+ | — |
| V18 | **Per-voxel-face radiance cache GI** | Real bounce light and interiors | P6 | High, Ultra | See R20 |
| V19 | **Rain and snow particles, wetness accumulation** (colour darkening per voxel) | Weather | Later | All | — |
| V20 | **Photo mode extras**: depth of field, film grain, vignette | Screenshots | Later | Optional | — |
| V21 | **A softer look up close** (lighting smoothed across neighbouring faces, rounded-edge shading), an option | Less harsh cubes at arm's length | Later, **deferred by the user** 2026-12-12 (may revisit) | Optional | — |

## 5. Settings tiers at a glance

See [SystemDesign.md §11](SystemDesign.md). In short:

- **Low (Legion Go):** 1280 × 800 output at 0.67 scale + FSR2, 7 rings (~3 km), cached shadow map,
  voxel-corner AO, sky + aerial perspective + height fog, no GI. Dynamic resolution on.
- **Medium:** half-res RT AO, a low-budget face cache.
- **High:** per-pixel soft shadows, light shafts, k = 2.
- **Ultra:** 10 rings (13 km+), more GI samples.
