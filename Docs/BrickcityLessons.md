# What brickcity Already Teaches This Project

[brickcity](https://github.com/FroznExplosion/brickcity) ("Printed Brick City") is a LEGO-style
brick game, not a micro-voxel game. Its terrain and buildings are brick pieces on a stud grid,
drawn as meshes and MultiMesh instances. But it runs on the same stack this project
recommends: Godot 4.6, Jolt, and a C++ GDExtension that owns the grid. It also has months of
measurements on a Legion Go.

This file lists what carries over. **Nothing in brickcity was changed.** The research session had
read-only access, and nothing found needed a change there.

---

## 1. Measurements that set this project's rules

| brickcity measured | Source | Rule for this project |
|---|---|---|
| Main-thread renderer waits of 4–35 ms: band attach 4–7 ms, spawn node step 7–12 ms, `MeshInstance3D.new()` 0.7–5 ms, one-off 33–35 ms stalls | Docs/WhereWorkRuns.md 3.1 | **No meshes for the voxel world.** Voxels live in GPU storage buffers updated per dirty brick |
| Worst collapse ticks of 8–42 ms come from making nodes and Jolt bodies on the main thread | Docs/EngineChoice.md, WhereWorkRuns.md 3.2 | **No node per debris piece.** Debris and pieces are rows in C++ arrays, with bodies in the extension's own Jolt world |
| Instancing a box per brick beat baking meshes: a 3,293-brick tower went from 28–31 ms to 0.5 ms, 6.2 MB to 0.25 MB | EngineChoice.md, "Instancing bricks" | Data-driven drawing beats per-object meshes. Ray marching takes this to its limit (no instances at all) |
| Crumbs moved to the GPU: the path is written once and the vertex shader animates it. Worst barrage tick 141.7 ms → 4–71 ms | Docs/GpuOffload.md 2.1 | The same technique as the video's "GPU-predicted flight". Use it for every spill and blast |
| The separate render thread model was tried. Inconclusive, experimental in Godot | WhereWorkRuns.md 3.1 | Write the code with **no renderer read-backs and no waits on workers** from day one (brickcity's CLAUDE.md rules), so the switch stays possible |
| The Legion Go shares one power and heat budget between CPU and GPU, and sits at 90–99 °C under test runs | GpuOffload.md 1, CLAUDE.md | GPU work costs CPU clock on this machine. Budget both, and measure warm, with the editor closed |
| The GPU frame was 20–21 ms in the dearest city view before the far tier; ~10 ms mean on a street walk | GpuOffload.md 1, PerfCaps.md | The iGPU is the bottleneck for heavy views. Render at 720p internal + upscale |
| The AMD driver holds memory it never returns (13 GB after 19 days up) | CLAUDE.md | Keep the brick pool a fixed-size allocation and reuse it. Never reallocate per edit |
| Terrain noise on the GPU is worth it only if streaming stalls. Collision needs the heights on the CPU, bit-identical | GpuOffload.md 2.3 | The same catch as GPU terrain generation here: deterministic integer hashing on both sides |

---

## 2. C++ worth borrowing (read first, then adapt)

All in `gdextension/brick/src/`:

| File | What it does | Use here |
|---|---|---|
| `brick_fluid.h/.cpp` | Water and lava on the brick grid: a sparse layer separate from terrain, levels in half-tile units, source / flow / fall / still kinds, conserved still water, calm water costs nothing, ticks on a worker the main thread never waits on | **Patterns** for the liquids layer: water as its own layer reading terrain occupancy, active-set updates, worker tick with polling. The cell model differs (here: integer fill per voxel with pressure) |
| `strength_tree.h/.cpp` | Bricks clustered by joint strength into a tree. A hit's energy walks it and cuts the weakest joints. Integer and deterministic | The **coarse load graph** idea for structure (Research.md, Structure) and deterministic fracture |
| `terrain_collapse.h/.cpp` | Surveys the cells around a terrain edit, packs them into virtual bricks with material-dependent bonds (rock > dirt > sand), runs the structural solve. Loose sand and gravel never hang | **Directly relevant** to soil collapse after digging: cohesive vs non-cohesive materials, and a worker-only survey around each edit |
| `sdf_form.h/.cpp` | One SDF for an asset's block-out (the asset workshop) | A reference for SDF evaluation and sampling in C++ |
| `brick_world`, `brick_pools` | The grid, pools, bakes on threads | Pooling and threading patterns |
| `swarm/` | Many entities in flat arrays | How to keep crowds out of the scene tree |

Docs worth reading before building the matching system: Docs/MineWater.md (the water layer's
rules and units), Docs/TerrainCollapse.md, Docs/DestructionFirstPrinciples.md,
Docs/BrickFailure.md (tension-only joints), Docs/GpuOffload.md, Docs/WhereWorkRuns.md and
Docs/EngineChoice.md (which also rejects Bevy and a full custom engine for reasons that apply here).

---

## 3. Setup to copy for a new repository

- **godot-cpp as a submodule**, SCons build (`python -m SCons` in the extension folder), and the
  junction trick for worktrees (brickcity CLAUDE.md, "Building")
- **Probes:** headless acceptance scripts with numbered checks, plus windowed passes for timing.
  "Nothing here is believed without a probe."
- **The work rules:** per-tick millisecond budgets, no read-backs and no waits during play, and
  workers that write Godot arrays on the worker
- **The `override.cfg` test-window trick,** so test runs don't steal the keyboard
- **Measurement discipline:** editor closed, machine cool, other runs noted

---

## 4. Ideas from this research that could help brickcity (not applied)

Brickcity draws LEGO-scale bricks as meshes and MultiMesh instances, and that works at its scale.
The voxel-specific parts (ray marching, the 64-tree, clipmap rings) do not apply. These do,
listed with the brickcity area that would own each one (brickcity CLAUDE.md, Areas). Nothing was
changed in brickcity: it is read-only from the research session. Each item is for that area's
chat to measure and decide.

| # | Idea | Why it may help brickcity | Area | First step |
|---|---|---|---|---|
| 1 | **Dynamic resolution** on top of the existing render scale and FSR 2.2 | Holds 60 fps when the Legion Go heats and throttles (the heat log shows 90–99 °C) instead of dropping frames | Shared (menu settings) | Scale `render_scale` between e.g. 0.6 and 0.85 from the GPU frame time, with hysteresis. Compare frames over 25 ms on the street walk, warm |
| 2 | **Check motion vectors of shader-animated things under FSR 2.2 / TAA** (crumbs, particles, ice shards, wind sway) | Godot builds motion vectors from transforms. Motion made in a vertex shader from a clock may be missing, which smears or ghosts under FSR 2.2 | Weapons and effects; build mode (sway) | Select FSR 2.2 at scale 0.67, throw a crumb barrage and look for trails. If present, fall back to FSR 1 or Bilinear for those passes, or move fast crumbs to a path that writes velocity |
| 3 | **Height fog and aerial perspective** for the far city and planets | Fog is only used underwater today. Distance haze sells scale and hides shell and impostor tier changes | Lighting (LightRig), terrain | Turn on Environment height or depth fog tinted from the sky colour in `LightRig.build_day`. Check the far tier pictures |
| 4 | **Exposed-only colour averaging** for coarse tiers, stand-ins and impostors | Averaging a building's interior bricks into its far colour darkens or greys it. Exposed faces only keep the facade's colour | City and buildings | Compare `BuildingShell.build_coarse_mesh` colours against the near view in a shot |
| 5 | **Bit-parallel flood fill** (64 cells per operation on bitmasks) for islands and connectivity | The island tick is 8–12 ms and fracture ticks reach 42 ms (WhereWorkRuns.md 2, 3.2). Connectivity on bitmasks is many times faster than per-brick BFS | City and buildings (`brick_world`, `strength_tree`) | Prototype on one tower in C++ against the current BFS in a probe |
| 6 | **Column max-height skip** for ground queries | Applies to "ground snow without a ray a cell" (WhereWorkRuns.md 3.6): one height per column answers most rays | Terrain and water | Store the max solid height per terrain column and short-cut the snow rays above it |
| 7 | **Stochastic (dithered) tier transitions** wherever a tier still pops | Several systems already use `visibility_range` fades. The shell ladder or impostors may not | City and buildings | List where tiers pop in the `--lod` pass and add dither fades there |

Already done in brickcity, so nothing to add: GPU-predicted crumbs (the video's crowd technique),
AgX tonemapping, soft sun shadows, FSR 2.2 and render scale, per-tick budgets, impostors,
instanced boxes for standing buildings.
