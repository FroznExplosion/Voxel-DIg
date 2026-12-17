# Handoff: water (Phase 5), after step 4 (2026-12-16; first written 2026-12-13)

Read CLAUDE.md first, then Docs/Status.md (newest entries on top), Docs/BackendPlan.md (what the
terrain back end does now) and Docs/WaterPlan.md (the plan; **sections 6, 7, 8 and 9 are steps 1, 2,
3 and 4 as built**). Branch `p5-water`.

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
- **Water steps 1-4 done:** `core/water` (WaterSim: 20 cm columns, 2 spans, finite water conserved to
  the unit, fed water seeking the nearest drop, ponds draining into streams, buckets, the generated
  sea as sources where woken), `godot/voxel_water` (ground from the simulation region, edits wake
  it, a worker tick every 100 ms, a 64 x 64 tile table and 256-slot pool for the renderer, raycast,
  scoop, pour, the surface for swimming; the sea answered as a function where never simulated), the
  renderer's water pass (`shaders/voxel_water.glsl`: simulated water up to 100 m clipped to its box,
  the sea plane to the last ring; 0.02-0.08 ms), swimming in `PlayerCharacter`. **Sea level 180 m**
  in `core/terrain_gen` (+ GLSL): sand beaches and bed, caves sealed under it. Keys **B** bucket
  (scoop / pour 1 m^3), **N** spring, **T** to the nearest beach; a position readout bottom left
  (`RingScene.hud_text`, hidden in test windows unless `--hud`). Probes `water_probe` 75, `water_ring_probe` 10,
  `water_bench_probe` 9, `gen_probe` 18, `gpu_gen_probe` 8; shot pass `--water` 14.
- **20 cm is settled** (clean A/B and by eye: WaterPlan section 6).
- **Desktop baselines** (Status.md): fly uncapped 1.43 ms frame mean (1.46 with the sea pass), march
  0.70 ms.

## Start here: WaterPlan.md build order step 5, the P5 gate

**A dam breach floods a valley with no frame over 20 ms.** The breach is best a body of sources (a
lake of SEA-like sources or springs behind a dam: fed water moves a column a tick, WaterPlan section
6) or a finite reservoir; decide which, and whether finite floods need momentum (they spread 20 m in
40 s at 20 cm). Build it as a windowed pass (`--flood`?) that digs a reservoir, fills it, breaks the
dam and logs frame times, the water tick (on its worker) and uploads; plus the bench's breach
numbers. Then the step-3/4 leftovers as the user wants them:
- Waterfalls drawn falling, bodies floating (buoyancy), underwater fog and light (now a tint), the
  bucket drawn, foam.
- Water past the 100 m table (frozen water outside the region): the per-tile top summary (3.4).
- The sea: waves; a channel cut off from the sea stays sea (sources); sea deeper than 51 m is never
  simulated.

What the water gives the next steps:
- `VoxelWater.frame(camera, cap)` once a frame does everything (wake, poll, pack, tick); between ticks
  (`poll()` true) the sim may be read and commanded directly; `raycast`, `scoop`, `pour_units`,
  `surface_at` are for the main thread (`surface_at` and the sea also while a tick runs).
- GPU layout: `core/gpu_layout.h`, "Water" (the table + box, the pool), mirrored in
  `shaders/voxel_water.glsl`: change both together. The sea's push constants: `sea` (level, seed,
  rings, flags) after the rings' 112 bytes.
- `get_stats()` carries `ground_waits_last`, `drop_searches_last`, `sea_filled`, `ops_woken`,
  `units_scooped`, `upload_bytes_*`, the tick's phase split.

## How to test (details in CLAUDE.md)

- Headless probes: `--headless --path . --script res://tools/probes/<name>_probe.gd`. Exception:
  `options_probe` runs as a scene (`res://tools/probes/options_probe.tscn`), because the menu needs
  the autoloads.
- GPU probes (`gpu_gen_probe`, `gpu_ring_probe`) need a window: run them without `--headless` in a
  worktree with `override.cfg`.
- Windowed passes, always with `--no-vsync` on this PC (CLAUDE.md): `res://scenes/rings.tscn -- --fly | --edit |
  --fall | --faredit | --walk | --water | --options`, `--rings=N` to fly with fewer rings, `--water-cols=8`
  for 40 cm water. Wait for no other Godot first (heat is no longer logged on
  this desktop: CLAUDE.md, "Heat"). Other chats may run gates on
  this machine: wait for them, do not run windowed passes alongside.
- Probes that read islands or edits right after an op must update a few frames first: edits apply
  within a frame budget and detection runs on a worker (see `edit_probe` `_drain`).

## Known, not done

- Water: finite floods spread without momentum (20 m in 40 s at 20 cm): decide at step 5 (WaterPlan
  section 6). Simulated water is drawn within the 64 x 64 tile table (~100 m); past it, nothing yet.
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
- Step 4's GPU numbers (water pass 0.02-0.08 ms, fly 1.46 ms) were taken while another chat's headless
  probes ran: repeatable to the hundredth, but rerun the `--water` and `--fly` passes on a quiet
  machine before quoting them as clean baselines.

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
