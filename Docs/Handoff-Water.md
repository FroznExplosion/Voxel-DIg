# Handoff: water (Phase 5), after step 5, the P5 gate (2026-12-19; first written 2026-12-13)

Read CLAUDE.md first, then Docs/Status.md (newest entries on top), Docs/BackendPlan.md (what the
terrain back end does now) and Docs/WaterPlan.md (the plan; **sections 6-10 are steps 1-5 as built**).
Branch `p5-water`.

## Where things stand

- **Terrain back end done (BackendPlan B1-B8):** big edits spread over frames (3 ms a frame); the edit
  log shares chunks and has a box index; pieces cut loose anywhere (far ones on a worker); the log
  compacts into a Delta op at 2,048 live ops (GPU reads it from a moving base, spare-half upload);
  a 192 m **simulation region** (`core/sim_region`: level-0 occupancy, 108 MB, own lowest-priority
  workers) that collision, aiming, island detection and water read; all island detection on
  workers (0.06 ms main thread a cut); specks under 64 voxels drop and are written at once; over the
  32-body cap the most rested body is written back, not deleted.
- **Settings (Esc menu, `scripts/ui/options_menu.gd`):** every setting the scene uses, with
  descriptions and a Keys tab. Menu choices are saved; F-key switches are not. Tests run on the
  defaults.
- **Step 5, the P5 gate, done (2026-12-17):** finite water has momentum (virtual pipes: one flux
  an edge, kept between ticks, 2-16 substeps; WaterPlan section 10); the `--flood` pass breaches a
  reservoir on the mountain: 0 of 25,619 frames over 20 ms, the worker 35 ms a tick (58 at most),
  the front 80 m down in 40 s. Budget 100,000 columns a tick; the column pool holds 1,024 tiles at
  20 cm. `set_flow_substeps(0)` is the old rule without momentum.
- **Water steps 1-4 done:** `core/water` (WaterSim: 20 cm columns, 2 spans, finite water conserved to
  the unit, fed water seeking the nearest drop, ponds draining into streams, buckets, the generated
  sea as sources where woken), `godot/voxel_water` (ground from the simulation region, edits wake
  it, a worker tick every 100 ms, a 64 x 64 tile table and a 2 MB column pool for the renderer, raycast,
  scoop, pour, the surface for swimming; the sea answered as a function where never simulated), the
  renderer's water pass (`shaders/voxel_water.glsl`: simulated water up to 100 m clipped to its box,
  the sea plane to the last ring; 0.02-0.08 ms), swimming in `PlayerCharacter`. **Sea level 180 m**
  in `core/terrain_gen` (+ GLSL): sand beaches and bed, caves sealed under it. Keys **B** bucket
  (scoop / pour 1 m^3), **N** spring, **T** to the nearest beach; a position readout bottom left
  (`RingScene.hud_text`, hidden in test windows unless `--hud`). Probes `water_probe` 96, `water_ring_probe` 18,
  `water_bench_probe` 12, `gen_probe` 18, `gpu_gen_probe` 8; shot passes `--water` 24, `--flood` 8.
- **20 cm is settled** (clean A/B and by eye: WaterPlan section 6).
- **Desktop baselines** (Status.md): fly uncapped 1.43 ms frame mean (1.44 with the sea pass, quiet
  rerun 2026-12-17), march 0.69 ms.

- **Waterfalls and foam (2026-12-18, WaterPlan section 11):** a motion word per column (falls,
  foam, surface velocity) packed with each tile; the water pass draws falling sheets, foam and
  drifting ripples. `debug_motion(column)` reads a word. The column pool's slots are 3 uints a column.

- **Cheaper pipes (2026-12-18, WaterPlan section 12):** the substeps on 4 threads (deterministic),
  neighbour tiles kept, resting spans remembered. The flood's water tick is 25 ms (was ~44), busiest 39.

- **Water past 100 m (2026-12-18, WaterPlan section 13):** wet tiles the near table does not draw are
  drawn from per-tile summaries out to 410 m (a third water buffer, binding 7).

- **Under water and buoyancy (2026-12-18, WaterPlan section 14):** the surface from below, depth
  light, caustics; bodies float or sink by density (rock sinks, slowed), with drag.

- **2026-12-19 (WaterPlan sections 15-19):** the pipes' node graph kept between ticks (bench breach
  8.1 ms a tick, was 10.3); splashes (spray, rings, a wave in the sim; `VoxelWater.splash`) and
  currents carrying bodies; the bucket drawn (`scripts/edit/bucket_view.gd`); sea waves
  (`VoxelWater.sea_waves`, `core/water.h sea_wave` mirrored in the shader); distant water out to
  ~3.3 km (a span a tile). The `--flood` tick measured 27 ms on an afternoon machine where the
  morning gave 22.8 (an A/B showed it was the machine, section 19).

## Start here: after the P5 gate

The build order (WaterPlan section 4) is done. What is left, as the user wants it:
- Per-material density: done (section 20). (Done: waterfalls and
  foam, under water, buoyancy, splashes, currents, the bucket drawn: sections 11, 14, 16, 17.)
- Water far away: done to ~3.3 km (sections 13, 19).
- The sea: waves done, running up the beach too (sections 18, 21); a dug channel cut off from the sea
  is a pond (section 22). Left: a walled-off part of the generated sea stays sea, sea deeper than 51 m
  is never simulated.
- The pipes (WaterPlan sections 10, 12, 15): the node graph is kept between ticks; decide is now the
  largest part of a flood's tick; water in a passage under a ceiling has no pressure; a flood past the
  100,000 nearest columns waits.

What the water gives the next steps:
- `VoxelWater.frame(camera, cap)` once a frame does everything (wake, poll, pack, tick); between ticks
  (`poll()` true) the sim may be read and commanded directly; `raycast`, `scoop`, `pour_units`,
  `surface_at` are for the main thread (`surface_at` and the sea also while a tick runs).
- GPU layout: `core/gpu_layout.h`, "Water" (the table + box + 8 splashes + the waves, the pool of spans
  and motion words, the far buffer: far and distant levels), mirrored in
  `shaders/voxel_water.glsl`: change both together. The sea's push constants: `sea` (level, seed,
  rings, flags) after the rings' 112 bytes.
- `get_stats()` carries `ground_waits_last`, `drop_searches_last`, `sea_filled`, `ops_woken`,
  `units_scooped`, `upload_bytes_*`, the tick's phase split, the pipes' `flow_*` (nodes, substeps,
  moving, fixes, ms), `frac_pool`, `tick_ms_max`. `debug_flow(column, slot)` reads a span's flux.

## How to test (details in CLAUDE.md)

- Headless probes: `--headless --path . --script res://tools/probes/<name>_probe.gd`. Exception:
  `options_probe` runs as a scene (`res://tools/probes/options_probe.tscn`), because the menu needs
  the autoloads.
- GPU probes (`gpu_gen_probe`, `gpu_ring_probe`) need a window: run them without `--headless` in a
  worktree with `override.cfg`.
- Windowed passes, always with `--no-vsync` on this PC (CLAUDE.md): `res://scenes/rings.tscn -- --fly | --edit |
  --fall | --faredit | --walk | --water | --flood | --options`, `--rings=N` to fly with fewer rings, `--water-cols=8`
  for 40 cm water. Wait for no other Godot first (heat is no longer logged on
  this desktop: CLAUDE.md, "Heat"). Other chats may run gates on
  this machine: wait for them, do not run windowed passes alongside.
- Probes that read islands or edits right after an op must update a few frames first: edits apply
  within a frame budget and detection runs on a worker (see `edit_probe` `_drain`).

## Known, not done

- Water: simulated water is drawn in full within the 64 x 64 tile table (~100 m), as summaries to 410 m.
  A rebuilt world (lod_rings, sim_region, generation, caves, F9 load) starts with no water. With
  `sim_region` off water waits everywhere (it reads its ground from the region).
- Edit pass on the desktop (uncapped): 41 of 1,024 frames over 20 ms (p99 21.2 ms); not looked into.
- (Legion Go) GPU frame in the capped fly went from ~10.9 to ~12.5 ms after B4/B6. Not separated: heat (90-95 C
  peaks) or the region's workers sharing the power budget. A fly with `sim_region` off would tell.
- GPU pools 317 MB (the delta area adds 2 x 32 MB in `BUF_GEN_MASKS`).
- The region takes ~7 s to catch up after a 100 m move; fast flying outruns it (collision then falls
  back to ring 0 and far sectors, which is correct, just less ready).
- Crumbs (specks) vanish and appear on the ground: no flight drawn (S2/V8 later).
- Saves hold the Delta (megabytes; F8 writes zstd-compressed).
- The `--edit` pass had 1 dropped frame in 600 (one frame at 34.5 ms); `--faredit` check 3 (pixel
  change vs TAA noise) is flaky, ~1 run in 3.
- Deferred by the user (may revisit): a softer look up close (PerfAndVisuals V21).
- Another chat runs probes and windowed gates on this machine (another project, from `C:\Tools\Godot`),
  often back to back: check `tasklist` for Godot right before each timing run, not only before a
  batch (a 2026-12-17 flood run overlapped its `--gate=tgen` and was thrown away).

## The user

- Plays with **vsync off and a frame-rate limit**; turns the limit off only to test. Defaults stay
  vsync on because the gate counts dropped frames against vblanks.
- **OneDrive is uninstalled (2026-12-16)**; every project lives in `C:\dev` (voxel-dig, brickcity,
  beat-em), and a "Godot Games" shortcut on the Desktop opens it. Until 2026-12-16 the user's Godot
  editor still opened the old OneDrive copy (code from 12-13): if the user cannot see a feature,
  first check which folder their Godot runs (`%APPDATA%\Godot\projects.cfg`, the game's log in
  `%APPDATA%\Godot\app_userdata\Voxel-DIg\logs`).
- The main folder `C:\dev\voxel-dig` has uncommitted `project.godot` and
  `scripts/player/player_controller.gd`. They are the user's: never commit or stash them. Godot may
  regenerate a `.uid` file there that blocks a merge; if it matches the branch's copy, delete it and
  merge.
- Rebuild the main folder's library after merging C++ (`python -m SCons -j16 pdb=yes` in
  `gdextension/voxcore`).
