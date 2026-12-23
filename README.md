# Voxel-DIg

A destruction and earthmoving sandbox built entirely from **5 cm voxels**: dig it, cut it, blow it
up, drive machines through it, and every piece stays.

- Teardown-style destruction and **structural stress collapse**
- **Heavy machinery** (excavators, dozers, loaders, trucks) built as **destructible voxel grids**,
  moving hundreds of voxels per scoop with exact volume
- **Far view:** voxel clipmap LOD rings carry the view out to kilometres
- Volume-conserving **liquids** on the voxel world
- **Ray-marched rendering:** at most one visible voxel face per pixel, so hidden cubes are never
  touched
- **Runs on a Legion Go** at the Low preset, with settings to scale up

**Stack:** Godot 4.6 (shell: UI, input, audio, gameplay scripting) + a C++20 GDExtension engine core
(`voxcore`: world, simulation, its own Jolt) + compute-shader ray marching in Godot's frame.

## Status

Planning done. **Phase 0 (foundations) is next:** see [Docs/Handoff-Phase0.md](Docs/Handoff-Phase0.md).
What runs today: [Docs/Status.md](Docs/Status.md).

## Docs

| File | What |
|---|---|
| [Docs/SystemDesign.md](Docs/SystemDesign.md) | **The design authority:** per-voxel data, the sparse 64-tree, clipmap LOD, frame pipeline, destruction and stress, vehicles as voxel grids, settings tiers, roadmap |
| [Docs/PerfAndVisuals.md](Docs/PerfAndVisuals.md) | Every performance and visual feature, with its phase, tier and source |
| [Docs/Handoff-Phase0.md](Docs/Handoff-Phase0.md) | The brief for the chat that builds Phase 0 |
| [Docs/Status.md](Docs/Status.md) | What runs, what it measures, known limits |
| [Docs/GodotRenderingAndLanguage.md](Docs/GodotRenderingAndLanguage.md) | Why not Godot's mesh renderer for voxels, how the compute renderer plugs in, C++ vs Rust |
| [Docs/BrickcityLessons.md](Docs/BrickcityLessons.md) | Measured lessons and code to borrow from brickcity, and ideas that could help brickcity |
| [Docs/HeavyMachinery.md](Docs/HeavyMachinery.md) | Dirt Town, Zirtola's Dirt Digger, the SDF question, earthmoving soil properties |
| [Docs/Research.md](Docs/Research.md) | Full research: ranked approaches per system, games studied, code and papers |
| [Docs/QuickVerdict.md](Docs/QuickVerdict.md) | Short answers and decisions |
| [Docs/Handoff-SunShadows.md](Docs/Handoff-SunShadows.md) | The brief for sun shadows on terrain, pieces and the planet |
| [Docs/Handoff-BigPieces.md](Docs/Handoff-BigPieces.md) | The brief for pieces up to 16 M voxels falling and landing |
| [Docs/BreakPlan.md](Docs/BreakPlan.md) | Big pieces that break into chunks when they land hard: the plan and its measurements |
| [Docs/ShattergridNotes.md](Docs/ShattergridNotes.md) | What two other Godot destruction projects do, and what to take from them |
| [Docs/VideoNotes.md](Docs/VideoNotes.md) | Techniques from "AI Wrote Its Own Voxel Engine in 2 Days" |
| [Docs/plan.html](Docs/plan.html) | The illustrated plan (open in a browser) |

Working rules for contributors and AI chats: [CLAUDE.md](CLAUDE.md).
