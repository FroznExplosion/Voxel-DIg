# Quick Verdict: Micro-Voxel Dig and Destruction Game

> **The current design is [SystemDesign.md](SystemDesign.md)** (v2, 2026-12-06):
> - everything is voxels at 5 cm,
> - vehicles are voxel grids,
> - the Legion Go is the baseline, with settings to scale up,
> - the build order is terrain generation → editing → destruction → stress collapse.

## TL;DR

**Can you build it?** Yes. Every hard part has a shipped or demonstrated precedent:
- Teardown: destruction at 10 cm voxels.
- The Dec 2026 AI-built engine: 2.5 cm, ~9 B voxels, 57+ fps worst case.
- Dirt Town and Dirt Digger: heavy machinery in volume-conserving dirt.
- Voxile and Lay of the Land: tiny voxels with simulation.

**What is the fastest stack?** A Godot 4.6+ shell, plus a C++20 engine core as a GDExtension with
its own linked Jolt. The voxels are drawn by your own compute-shader ray marcher inside Godot's
frame.

**What is the biggest risk?** Doing everything at once. Build in the chosen order, and pass a
60 fps gate on the Legion Go at each phase before starting the next.

---

## The answers

### Would Godot's standard rendering be too slow?

**For the voxels, yes, so they don't use it.** Godot's standard path draws triangle meshes. For
voxels at 5 cm that means:
- remeshing on every edit,
- main-thread mesh uploads (brickcity measured 4–35 ms renderer waits and 28–31 ms bakes),
- millions of triangles.

Instead, a `CompositorEffect` dispatches compute shaders on Godot's `RenderingDevice`. They
ray march the voxel world and write colour, depth and motion vectors into Godot's frame.

Godot's standard renderer still draws the UI, particles and any meshes. Details:
[GodotRenderingAndLanguage.md](GodotRenderingAndLanguage.md).

### Rust in Godot?

**No, C++.** Both run at the same speed. The deciding reason is Jolt: Godot's built-in Jolt
isn't exposed to extensions, so the core links its own Jolt, and Jolt is C++. C++ also lets you
reuse brickcity's toolchain and code.

### Do Dirt Town and Zirtola's Dirt Digger use SDFs?

**Unconfirmed.** Neither developer has published how its dirt works. To tell from their footage,
dig under a ledge: an overhang that holds means a volume field, one that slumps into a column
means a height field. See [HeavyMachinery.md](HeavyMachinery.md).

### "Billions of cubes on screen with unseen faces removed"

Ray marching shades at most one visible voxel face per pixel. Hidden voxels and faces are never
reached, so there is nothing to cull.

The data structure is a **sparse 64-tree**: 4³ fan-out per level and 64-bit masks, with uniform
nodes for solid interiors. Masks are stored apart from the 1-byte-per-voxel colour palette index.

**Clipmap LOD rings** double the voxel size each time a voxel shrinks to about one pixel.
- Every ring is about 1024 voxels across, so **each doubling of view distance adds one ring**
  (a few MB).
- Ten rings reach about 13 km at 720p.

### What does a voxel carry?

- **One byte:** an index into its brick's palette. Each palette entry is a colour plus a material.
- **Damage** is a sparse hash.
- **Bonds to neighbours** are derived from the material pair and structure id, not stored per pair.
- **Stress** is solved on demand on a coarse cluster graph.
- **Fluid, fire and moisture** are separate sparse layers.

---

## Recommended stack

| Layer | Choice |
|---|---|
| Shell | Godot 4.6+ (Forward+). GDScript for gameplay, UI and menus |
| Core | C++20 GDExtension (godot-cpp), engine-agnostic, its own Jolt, a job system |
| Voxel rendering | Compute ray marcher in a CompositorEffect. Writes colour, depth and velocity. FSR2 upscale |
| World data | Sparse 64-tree (sector 64³ → brick 16³ → leaf 4³ → voxel 5 cm). 1-byte palette index per solid voxel |
| LOD | Voxel clipmap rings with toroidal slab updates. Far rings generated directly. Exposed-colour downsampling |
| Lighting | Low: cached sun shadow map, voxel-corner AO, physically based sky. Up the scale: RT AO, soft shadows, face radiance cache |
| Vehicles | Voxel-grid parts. Jolt bodies from box compounds, cylinder-cast wheels, tracked controller, force-limited hydraulics |
| Destruction | CPU-authoritative edits, dirty-brick uploads, free-flying debris, GPU-predicted crowds |
| Structure | Islands by bounded flood fill, then a cluster-graph stress solve. Terrain uses cohesion rules |
| Soil and water | Granular cube automaton (slide distance sets the repose angle). Voxel water layer with conserved volume |

---

## Top risks

| Risk | Mitigation |
|---|---|
| Legion Go iGPU and heat (shared CPU/GPU power, 90–99 °C under load) | Low preset at 1280 × 800 × 0.67 + FSR2, cached shadows, dynamic resolution, about 8 ms of frame headroom |
| Godot RenderingDevice limits (no HW RT until 4.7, no async-compute queue) | Software traversal is the plan anyway. The core is engine-agnostic, so the shell can be swapped |
| CPU and GPU world copies | CPU is authoritative. The GPU gets dirty bricks or regenerates from the same generator. No read-backs |
| Wheels on 5 cm steps | Jolt cylinder casts + suspension. Tune early in P4 |
| Scope | The gated roadmap in SystemDesign.md §12 |

---

## Decisions (answered 2026-12-06)

1. Look: everything is voxels, nothing smooth.
2. Target: as low as possible, the Legion Go first, settings to scale up.
3. Order: terrain generation, terrain editing, destruction, stress collapse.
4. A new repo for the engine and game.
5. Research merged into the ideas repo's main branch.
