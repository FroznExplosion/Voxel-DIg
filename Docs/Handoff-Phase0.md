# Handoff: Phase 0 (Foundations) for Voxel-DIg

For a Claude Code chat running **on the user's Windows machine (Legion Go, Ryzen Z1 Extreme)**,
with Godot 4.6.2 and the brickcity checkout available. Written 2026-12-06 by the research chat,
which had no Godot, no GPU and no Windows. That is why Phase 0 is handed to you.

---

## 1. What this project is

**A destruction and earthmoving sandbox built entirely from 5 cm voxels.** Teardown-style
destruction and stress collapse, heavy machinery in the spirit of Dirt Town and Dirt Digger, a far
view through LOD rings, and volume-conserving liquids. Nothing is smooth: dirt, water, buildings
and vehicles are all voxels.

**Decisions already made by the user** (do not reopen them):
- Everything is voxels, at 5 cm everywhere.
- The Legion Go is the baseline target, with settings to scale up.
- The build order is terrain generation → terrain editing → destruction → stress collapse, then
  vehicles, liquids and lighting.
- Vehicles and machinery are destructible voxel grids.
- **Stack:** a Godot 4.6 shell plus a C++20 GDExtension core with its own Jolt. Voxels are drawn by
  our own compute ray marcher inside Godot's frame (CompositorEffect + RenderingDevice), never as
  Godot meshes.
- C++, not Rust.

## 2. Read first, in this order

1. [SystemDesign.md](SystemDesign.md), sections 0–6, 11 and 12. **This is the authority.**
2. [PerfAndVisuals.md](PerfAndVisuals.md), the rows marked P0 (R1–R7, D1–D6).
3. [GodotRenderingAndLanguage.md](GodotRenderingAndLanguage.md): how the compute renderer plugs
   into Godot, and its limits.
4. [BrickcityLessons.md](BrickcityLessons.md): measured rules and the build setup to copy.
5. [../CLAUDE.md](../CLAUDE.md): working rules for this repo.

Background only: Research.md, QuickVerdict.md, HeavyMachinery.md, VideoNotes.md, plan.html.

## 3. Where things are on the machine

| What | Where |
|---|---|
| This repo | Clone [FroznExplosion/Voxel-DIg](https://github.com/FroznExplosion/Voxel-DIg). Suggested: `C:\Users\lbaun\Documents\voxel-dig` (branch `main`) |
| Brickcity (reference only, do not change it from this task) | `C:\Users\lbaun\Documents\brickcity` |
| Godot console | `C:\Users\lbaun\Downloads\godot_bin_tmp\Godot_v4.6.2-stable_win64_console.exe` (from brickcity's CLAUDE.md) |
| Heat log and summary | Brickcity's `tools/heat_log.ps1` (already runs at login) and `tools/heat_sum.py` |

## 4. Phase 0 scope

Work on a branch in your own worktree, and merge to `main` in small working steps.

### 4.1 Project skeleton

- `project.godot`: Godot 4.6, **Forward+** (the Compositor needs Forward+ or Mobile). Disable
  SDFGI, VoxelGI, SSR, SSAO, SSIL and volumetric fog. Scaling: FSR2 at 0.67 by default.
- Layout:

```
project.godot
addons/voxcore/              voxcore.gdextension, bin/ (built, ignored by git)
gdextension/voxcore/         SConstruct, src/, godot-cpp (submodule), thirdparty/JoltPhysics (submodule)
  src/core/                  engine-agnostic C++: NO Godot headers here
  src/godot/                 thin GDExtension bindings (classes Godot sees)
shaders/                     GLSL compute and raster shaders (compiled to SPIR-V)
scripts/core/ scripts/render/ scripts/world/ scripts/ui/
scenes/                      main.tscn (test scene)
tools/probes/                headless *_probe.gd acceptance scripts
tools/test_window.cfg        copied from brickcity
shots/.gdignore
Docs/                        already here
```

### 4.2 Build setup (copy brickcity's)

- Add `godot-cpp` as a submodule at `gdextension/voxcore/godot-cpp`, **pinned to the commit
  brickcity uses**. Run `git submodule status` in brickcity's main folder to get it. It matches
  Godot 4.6.2.
- Adapt brickcity's `gdextension/brick/SConstruct` and `addons/brick/brick.gdextension`. Build
  with `python -m SCons` from `gdextension/voxcore`.
- Worktrees: link the main folder's built godot-cpp with a junction, exactly as brickcity's
  CLAUDE.md describes. Note its warning: remove the junction **before** `git worktree remove`.
- Add **JoltPhysics** as a submodule under `gdextension/voxcore/thirdparty/` and compile its
  sources into the extension. This is our own Jolt world, separate from Godot's built-in Jolt,
  which extensions cannot extend.
  - Smoke test: create a `JPH::PhysicsSystem`, drop a box onto a static box, step 60 times, check
    that it rests.

### 4.3 The core world (`src/core`, no Godot types)

The sparse 64-tree from SystemDesign.md §2:
- sector 64³ → brick 16³ → leaf 4³ → 5 cm voxel,
- 64-bit child masks, popcount-packed children,
- uniform nodes (all air or all one material is a single value),
- a 1-byte palette index per solid voxel, with a palette per brick (RGB565 + material) and a
  direct 3-byte overflow mode,
- masks stored apart from payload.

Operations:
- get / set,
- fill and carve with box and sphere,
- dirty-brick tracking,
- memory accounting,
- packing into GPU buffer layouts (node pool, leaf masks, payload, palettes).

Keep the GPU layout in one header shared by C++ and documented for GLSL.

### 4.4 GPU side

- **Storage buffers** on `RenderingDevice` for nodes, masks, payload and palettes. An **upload
  ring**: dirty bricks per frame, coalesced, with a byte cap. No read-backs during play.
- **`VoxelRenderer` as a C++ `CompositorEffect` subclass** implementing `_render_callback`.
  - Get camera matrices and TAA jitter from the render data.
  - Dispatch the **primary march** compute shader in 8×8 tiles. It walks the top grid → sector →
    brick → leaf → voxel with 64-bit masks, using `uvec2` + `bitCount`, not int64, unless int64
    is confirmed supported.
  - It returns albedo from the palette, the face normal from the last step axis, linear depth and
    motion vectors.
- **Minimal shading:** sun N·L + sky ambient + hashed per-material colour variation (V1). A
  step cap with a sky colour fallback (R5).
- **Debug views:** step-count heat map (the main performance tool), normals, depth.

### 4.5 Test scene and tools

- A CPU-generated test world at 5 cm, about 256 × 256 m of simple noise terrain with strata
  colours, a few tall columns and a hollow box "building". A free-fly camera in GDScript.
- An **F1 overlay:** fps, GPU frame ms, primary-march ms, average and max steps per ray, voxel
  memory.
- **Settings scaffold:** render scale, upscaler, step cap, debug view. Tests run on defaults and
  **never save settings** (brickcity's rule).
- Copy brickcity's `tools/test_window.cfg` and `scripts/core/test_window.gd`, so test windows stay
  out of the user's way.
- **Probes** (headless):
  - `world_probe`: get/set round-trip, popcount packing, uniform collapse and expand, carve and
    fill correctness, memory per surface leaf.
  - `jolt_probe`: the smoke test above.
  - `edit_timing_probe`: 100k-voxel carve timing on the CPU.

## 5. Spikes to do first (the risky unknowns)

Do these before building much on top, and write what you find in `Docs/Status.md`:

1. **Depth into Godot's frame.** Godot's depth buffer is a depth format and is normally not
   usable as a compute storage image. Expected path:
   1. Compute writes colour, linear depth, normal and velocity to our own storage images.
   2. A **raster pass** draws a full-screen triangle into Godot's colour and depth framebuffer
      with an `RD` draw list, writing `gl_FragDepth` and the colour.
   3. Pick the callback stage (pre-opaque vs post-opaque) that lets Godot's own meshes and
      particles depth-test against voxels.
   Confirm what works in 4.6.
2. **Motion vectors.** Find Godot's velocity buffer in `RenderSceneBuffersRD` in 4.6 and write
   voxel motion into it, so FSR2 and TAA do not smear. If it is not writable, record that and use
   FSR1 or Bilinear for now.
3. **CompositorEffect from C++.** Subclassing `CompositorEffect` in godot-cpp with
   `_render_callback`, creating pipelines from SPIR-V, and binding uniform sets each frame.
   Confirm that it works and what it costs.
4. **Buffer limits on the Z1 Extreme.** The largest storage buffer and the total VRAM budget the
   driver allows. This sizes the node and payload pools.
5. **The shader int64 / subgroup question.** Use `uvec2` masks unless int64 compiles and runs
   correctly.

## 6. Phase 0 gate (done means)

- The test scene renders correctly: right colours, normals and depth, and Godot meshes (a test
  cube) occlude and are occluded by voxels correctly.
- All probes pass headless.
- **Measured on the Legion Go**, Low (1280 × 800 output, scale 0.67), editor closed, machine
  warm, nothing else running:
  - primary-march GPU ms,
  - average and max steps per ray in a few fixed camera shots,
  - voxel memory,
  - peak temperature and throttling from `heat_sum.py`.
- `Docs/Status.md` records what runs, those numbers, the spike answers, and every known
  limitation. Tick the P0 rows built in `Docs/PerfAndVisuals.md` (add a "Built" note with the
  commit).

## 7. Do not

- Draw voxels as Godot meshes or MultiMesh, or create a node per voxel object.
- Use Godot's physics for voxel bodies.
- Put Godot types in `src/core`.
- Read back from the renderer or wait on workers during play.
- Run timing passes with the Godot editor open. Do not run several windowed runs back to back
  while the machine is hot: check the heat log (brickcity CLAUDE.md has the procedure).
- Start Phase 1 (generation, LOD rings) inside Phase 0. Leave it for the next handoff. Do keep the
  top grid shaped so that LOD rings (toroidal sector slots per ring) can drop in.

## 8. After Phase 0

Phase 1 is terrain generation and LOD:
- a deterministic 2.5D generator, identical on CPU and GPU,
- clipmap rings with toroidal slabs,
- exposed-colour downsampling,
- sky, aerial perspective and height fog,
- dynamic resolution,
- the beam pre-pass and the column max-height skip.

Gate: 60 fps on Low with a 3 km view while flying at 50 m/s. See SystemDesign.md §4 and §12.
