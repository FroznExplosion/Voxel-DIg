# Handoff: water (Phase 5), after the back-end pass (2026-12-13)

Read CLAUDE.md first, then Docs/Status.md (newest entries on top), Docs/BackendPlan.md (what the
terrain back end does now) and Docs/WaterPlan.md (the plan to build). Everything below is merged to
`main` and pushed; no branch is open.

## Where things stand

- **Terrain back end done (BackendPlan B1-B8):** big edits spread over frames (3 ms a frame); the edit
  log shares chunks and has a box index; pieces cut loose anywhere (far ones on a worker); the log
  compacts into a Delta op at 2,048 live ops (GPU reads it from a moving base, spare-half upload);
  a 192 m **simulation region** (`core/sim_region`: level-0 occupancy, 108 MB, own lowest-priority
  workers) that collision, aiming and island detection read; all island detection on workers
  (0.06 ms main thread a cut); specks under 64 voxels drop and are written at once; over the
  32-body cap the most rested body is written back, not deleted.
- **Settings (Esc menu, `scripts/ui/options_menu.gd`):** every setting the scene uses, with
  descriptions and a Keys tab. New ones: `lod_rings` 4-8, `ring_edge` hard (default) or dithered,
  `sim_region` off/128/192/256 m, `fly_max_speed` slider to 1000 m/s (Shift ramps up over 3 s),
  `vsync`, `max_fps`. Menu choices are saved; F-key switches are not. Tests run on the defaults.
- **Water is next** (memory: priorities). Nothing of it is built yet.

## Start here: WaterPlan.md build order step 1

Water sectors and the column rules on the CPU, headless, with `water_probe` (a bucket spill thins
to 5 cm and dries; a pit fills level; volume conserved; a cut-off stream dries back; a calm world
does nothing) and `water_bench_probe` (rules ns a column, busy-tick ms for a spill and a breach, a
calm tick). Do the A/B the plan asks for (10 / 20 / 40 cm columns) before committing to 20 cm.

What the back end now gives water:
- **Floors:** `SimRegion::get` / `get_current` (any thread) give a sector's level-0 occupancy out
  to 96 m; ring 0's `RingSet::sector_occupancy(0, ...)` inside 25 m. The region is the natural home
  for water sectors (WaterPlan 3.1 says "on the sim region").
- **Edits waking water:** new ops are visible as the log grows (`EditLog::size`, `EditList::touching`
  for the columns an op reaches). SimRegion already rebuilds sectors ops touch: hook the wake there or
  beside it.
- **Workers:** `JobPool` (core/rings.h), `lowest` priority flag for background work. Never wait on a
  worker on the main thread.
- **Drawing (step 2):** the ring march is `shaders/voxel_rings_march.glsl`; push-constant `flags`
  has bit 0 used (ring edge dither). GPU buffer layouts live in `core/gpu_layout.h`, mirrored in
  `shaders/gen_common.glslinc` / `voxel_layout.glslinc`: change both together.

## How to test (details in CLAUDE.md)

- Headless probes: `--headless --path . --script res://tools/probes/<name>_probe.gd`. Exception:
  `options_probe` runs as a scene (`res://tools/probes/options_probe.tscn`), because the menu needs
  the autoloads.
- GPU probes (`gpu_gen_probe`, `gpu_ring_probe`) need a window: run them without `--headless` in a
  worktree with `override.cfg`.
- Windowed passes: `res://scenes/rings.tscn -- --fly | --edit | --fall | --faredit | --walk |
  --options`, and `--rings=N` to fly with fewer rings. Wait for no other Godot and < 80 C first, and
  report heat after (`python tools/heat_sum.py` in brickcity). Other chats run brickcity gates on
  this machine: wait for them, do not run windowed passes alongside.
- Probes that read islands or edits right after an op must update a few frames first: edits apply
  within a frame budget and detection runs on a worker (see `edit_probe` `_drain`).

## Known, not done

- GPU frame in the capped fly went from ~10.9 to ~12.5 ms after B4/B6. Not separated: heat (90-95 C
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
- `C:\Users\lbaun\Documents\voxel-dig` (main folder) has uncommitted `project.godot` and
  `scripts/player/player_controller.gd`. They are the user's: never commit or stash them. Godot may
  regenerate a `.uid` file there that blocks a merge; if it matches the branch's copy, delete it and
  merge.
- Rebuild the main folder's library after merging C++ (`python -m SCons -j8 pdb=yes` in
  `gdextension/voxcore`).
