# Handoff: after Phase 1 — make it playable (Phase 2 and the foundations under it)

Written 2026-12-07 by the chat that built Phase 0 and Phase 1, for the chat that takes over. Same
machine (Legion Go, Z1 Extreme), same repo (`C:\Users\lbaun\Documents\voxel-dig`, branch `main`).

## 1. Read first, in this order

1. [../CLAUDE.md](../CLAUDE.md): working rules (one worktree per chat, merge small working steps,
   performance is the product, no read-backs, never wait on workers, measure with the editor closed).
2. [Status.md](Status.md): what runs, every measurement, every known limitation (Phase 1 section first).
3. [Phase1Plan.md](Phase1Plan.md): ring layout, toroidal slots, the window protocol, decisions.
4. [MarchExperiments.md](MarchExperiments.md): how the march got fast, and **round 4: measure GPU pass
   costs uncapped (`--no-vsync`)**; with vsync the iGPU lowers its clock and timestamps double.
5. [SystemDesign.md](SystemDesign.md) sections 2, 7, 9, 10, 11, 12 (authority for the design).
6. [CaelixNotes.md](CaelixNotes.md), [BrickcityLessons.md](BrickcityLessons.md) as background.

## 2. Where things stand (2026-12-07)

- **Phase 0** (foundations) done: 64-tree world, GPU upload ring, C++ CompositorEffect ray marcher
  writing colour/depth/velocity into Godot's frame, own Jolt (`jolt_probe` only so far).
- **Phase 1** core done, gate met for flight: integer terrain generator (`core/terrain_gen`), 8 LOD
  rings streaming on workers (`core/rings`, `VoxelRings`), multi-ring march
  (`shaders/voxel_rings_march.glsl`), Godot-matched fog. 50 m/s flight with a 3.3 km view on Low:
  1 dropped frame in 20 s; march 2.74 ms uncapped. Scene: `scenes/rings.tscn`.
- **Two scenes:** `scenes/main.tscn` = the Phase 0 CPU test world (editable `VoxelWorld`, its probes
  and `--bench`/`--sweep`); `scenes/rings.tscn` = the generated world (`--fly` pass). The project's
  main scene is still `main.tscn`.
- **User's verdict:** the LOD and the view from under the terrain "all looks great".
- **Uncommitted in the main folder:** `project.godot` lost lines equal to Godot's defaults (likely the
  user's editor re-saved it). Not ours: leave it unless the user says otherwise.
- **Worktree** `.claude/worktrees/p0` belongs to the previous chat; make your own. Before removing any
  worktree: `cmd /c rmdir <worktree>\gdextension\voxcore\godot-cpp` (the junction) FIRST.

## 3. The user's priorities, in this order (2026-12-07)

The user wants **a solid system first, then everything else made to work on it**: build the pieces
other features depend on before features that would have to be retrofitted.

1. **A player:** a character controller that walks on the voxel terrain (collision against voxels,
   steps of a few voxels, slopes), plus a **no-clip fly mode** toggle (the current free-fly camera).
   Use our own Jolt world (never Godot physics for voxels): voxel collision from the CPU world near the
   player (SystemDesign D16: cached box compounds per sector, rebuilt on edit on a worker), or a custom
   character sweep against the occupancy masks. The player stands in the ring world.
2. **The GPU generator, soon** (D12, D13): port `terrain_gen` bit-exactly to GLSL (it is integer-only
   on purpose) and generate ring slabs on a local RenderingDevice or in-frame compute, so the far
   rings stop costing CPU and the design's "generated on the GPU, not uploaded" holds. This decides
   where generated data lives, so do it before editing builds on top. A probe must compare GPU and CPU
   output bit for bit. Mind the allocation problem: the GPU pools are allocated by the CPU
   `GpuPacker`; GPU generation needs GPU-side allocation (or fixed per-slot budgets) — design it.
3. **Phase 2: terrain editing** (SystemDesign 12): dig / place / carve / paint tools, an edit store of
   sector deltas over the deterministic generator (D9), save/load, mip propagation of edits to the
   coarser rings, the editable full-res simulation region on the CPU (D15: 192 m on Low), voxel
   collision updated on edit. Gate: 100k voxels edited in one frame with no frame over 20 ms; edits
   visible at every ring.
4. **Caves:** 3D noise only in cave and overhang bands (D11), in both CPU and GPU generators;
   cave walls and the surface are the only faces drawn (exposed-faces march already does this).
5. **Voxel islands with physics** (Phase 3a): detached pieces become bodies in our Jolt world with
   their own voxel grids, debris, the objects render pass (SystemDesign 9, 10; PerfAndVisuals S*).
6. **Water** (Phase 5): voxel water layer, volume-conserving, sleeping (brickcity `BrickFluid` lessons).
7. **Deferred:** physically based sky (V3), dynamic resolution (R16), beam pre-pass (R9), AO, shadows.
   Lighting features are always in-game options; ray-traced lighting is opt-in (SystemDesign 11).

## 4. How the code is laid out (what you will touch)

| Path | What |
|---|---|
| `gdextension/voxcore/src/core/` | Engine-agnostic C++ (no Godot headers): `world` (64-tree, edits, `SectorBuild`/`commit_sector`), `gpu_layout.h` (THE buffer layout, mirrored in `shaders/voxel_layout.glslinc`), `gpu_packer` (upload ring, regions, heights pyramid, ring windows), `terrain_gen`, `rings` (RingSet, JobPool), `test_world`, `physics_smoke` |
| `gdextension/voxcore/src/godot/` | Thin bindings: `VoxelWorld`, `VoxelRings`, `VoxelRenderer` (CompositorEffect, two modes), `VoxCore` (static probe helpers) |
| `shaders/` | Runtime-compiled GLSL (`.gdignore`d): `voxel_march.glsl` (Phase 0 world, flags), `voxel_rings_march.glsl` (rings), `voxel_composite.glsl`, includes `.glslinc` |
| `scripts/` | `core/` (settings, test window, free-fly camera), `world/` (VoxelScene, RingScene), `ui/` (F1 overlay) |
| `tools/probes/` | headless: `jolt`, `world`, `edit_timing`, `gen`, `ring`; windowed: `render_spike`, `gpu_caps` |
| `tools/shots/` | `bench_pass` (`--bench`), `march_sweep` (`--sweep`), `fly_pass` (`--fly`) |

## 5. Things learned the hard way (do not rediscover)

- **Measure GPU costs uncapped** (`--no-vsync`); capped numbers are ~2x from the iGPU's lower clock.
  Another process loading the GPU makes ours look faster. Check no other Godot runs (other chats run
  brickcity probes on this machine) and report heat with brickcity's `tools/heat_sum.py`.
- **Never call `VoxelRings.get_stats()` every frame**: it scans every ring world. Use
  `get_frame_stats()`.
- A camera **inside solid** costs ~9 ms (rays skip solid until air); keep scripted cameras above
  ground.
- New `class_name` scripts need `--headless --path . --import` before a `--script` run sees them.
- Python on this machine writes cp1252 by default: always `encoding='utf-8'`. Heredoc `\n` inside
  Python-replaced C++ string literals turned into real newlines several times: use the Edit tool for
  lines with escapes.
- `TerrainGen g(uint32_t(seed))` is a function declaration (most vexing parse): use braces.
- The editor's import of the main folder creates `.uid` files that block merges: commit the `.uid`
  files of your new scripts in your branch.
- Godot does not fog our voxels (composited after mesh shading): the ring march applies Godot's fog
  itself from the scene-data UBO. Do the same for any Environment effect that should match.
- Each worktree's first SCons build recompiles godot-cpp through the junction (~5 min, harmless).

## 6. Working agreements with the user

- Small working steps merged to `main` and pushed; rebuild the main folder's library after a merge
  (`python -m SCons` in `gdextension/voxcore`) so the user can run it.
- When several approaches are cheap, build them behind switches and benchmark them against each other
  (see MarchExperiments.md); record results with machine state in Docs.
- Lighting and atmosphere are always player options.
- The user tests in the editor and sends screenshots; act on what they see (e.g. far-LOD colour,
  buried faces were fixed from screenshots).
