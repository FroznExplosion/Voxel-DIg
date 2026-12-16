# Handoff: water (Phase 5), after step 3 (2026-12-16; first written 2026-12-13)

Read CLAUDE.md first, then Docs/Status.md (newest entries on top), Docs/BackendPlan.md (what the
terrain back end does now) and Docs/WaterPlan.md (the plan; **sections 6, 7 and 8 are steps 1, 2 and
3 as built**). Branch `p5-water`.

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
- **Water steps 1-3 done:** `core/water` (WaterSim: 20 cm columns, 2 spans, finite water conserved to
  the unit, fed water seeking the nearest drop, ponds draining into streams, buckets),
  `godot/voxel_water` (ground from the simulation region, edits wake it, a worker tick every 100 ms,
  tile uploads, raycast, scoop, pour, the surface for swimming), the renderer's water pass
  (`shaders/voxel_water.glsl`, 0.30-0.39 ms with water in view), swimming in `PlayerCharacter`.
  Keys **B** bucket (scoop / pour 1 m^3), **N** spring. Probes `water_probe` 57, `water_ring_probe`
  10, `water_bench_probe` 9; shot pass `--water` 4.
- **20 cm is settled** (clean A/B and by eye: WaterPlan section 6).
- **First desktop baselines** taken (Status.md): fly uncapped 1.43 ms frame mean, march 0.70 ms.

## Start here: WaterPlan.md build order step 4

Generated sea level (CPU + GLSL bit-exact, `gpu_gen_probe` covers it), far drawing:
- **Generated water is a function, stored nowhere until disturbed** (WaterPlan 3.2): below a sea
  level, open columns the generator makes are source water. The generator is `core/terrain_gen` and
  `shaders/terrain_gen.glslinc` (bit-exact pair; `gen_probe` and `gpu_gen_probe` compare them).
  WaterSim needs it where it reads a column with no tile yet: a generated column is a source at sea
  level once something wakes it (an edit beside the sea lets it pour in).
- **Far drawing:** today water is drawn within the 16 x 16 uploaded tiles (~25 m). The generated sea
  can be drawn by the ring march itself (a flat plane at sea level where the terrain is below it);
  changed water past the window as a per-tile top summary (WaterPlan 3.4).
- Left from step 3 (WaterPlan section 8): waterfalls drawn falling, fed water filling ponds (left out
  on purpose: unbounded), bodies floating, underwater fog, the bucket drawn.
- The `--water` pass now also shoots under the pond and the spring's stream (no checks on them).

What the water gives the next steps:
- `VoxelWater.frame(camera, cap)` once a frame does everything (wake, poll, pack, tick); between ticks
  (`poll()` true) the sim may be read and commanded directly; `raycast`, `scoop`, `pour_units`,
  `surface_at` are for the main thread.
- GPU layout: `core/gpu_layout.h`, "Water" (header + packed spans per slot), mirrored in
  `shaders/voxel_water.glsl`: change both together.
- `get_stats()` carries `ground_waits_last`, `drop_searches_last`, `ops_woken`, `units_scooped`,
  `upload_bytes_*`, the tick's phase split.

## How to test (details in CLAUDE.md)

- Headless probes: `--headless --path . --script res://tools/probes/<name>_probe.gd`. Exception:
  `options_probe` runs as a scene (`res://tools/probes/options_probe.tscn`), because the menu needs
  the autoloads.
- GPU probes (`gpu_gen_probe`, `gpu_ring_probe`) need a window: run them without `--headless` in a
  worktree with `override.cfg`.
- Windowed passes, always with `--no-vsync` on this PC (CLAUDE.md): `res://scenes/rings.tscn -- --fly | --edit |
  --fall | --faredit | --walk | --water | --options`, `--rings=N` to fly with fewer rings, `--water-cols=8`
  for 40 cm water. Wait for no other Godot first, log the GPU with
  nvidia-smi and report its peak after (CLAUDE.md, "Heat"). Other chats may run gates on
  this machine: wait for them, do not run windowed passes alongside.
- Probes that read islands or edits right after an op must update a few frames first: edits apply
  within a frame budget and detection runs on a worker (see `edit_probe` `_drain`).

## Known, not done

- Water: finite floods spread without momentum (20 m in 40 s at 20 cm): decide at step 5 (WaterPlan
  section 6). Water is drawn only within the 16 x 16 uploaded tiles (~25 m); past them, nothing yet.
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

## The user

- Plays with **vsync off and a frame-rate limit**; turns the limit off only to test. Defaults stay
  vsync on because the gate counts dropped frames against vblanks.
- The main folder `C:\dev\voxel-dig` (moved out of OneDrive 2026-12-15: the user wants nothing in
  OneDrive) has uncommitted `project.godot` and
  `scripts/player/player_controller.gd`. They are the user's: never commit or stash them. Godot may
  regenerate a `.uid` file there that blocks a merge; if it matches the branch's copy, delete it and
  merge.
- Rebuild the main folder's library after merging C++ (`python -m SCons -j16 pdb=yes` in
  `gdextension/voxcore`).
