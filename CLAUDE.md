# Voxel-DIg: working here

A destruction and earthmoving sandbox built entirely from 5 cm voxels. A Godot 4.8 shell (voxcore
is built against the 4.6 API, which 4.8 loads) around a C++20 GDExtension core (`voxcore`) with its
own Jolt. Voxels are drawn by our compute ray marcher
inside Godot's frame.

**The design authority is [Docs/SystemDesign.md](Docs/SystemDesign.md).** The feature catalogue
with phases and tiers is [Docs/PerfAndVisuals.md](Docs/PerfAndVisuals.md). What runs today is
[Docs/Status.md](Docs/Status.md). The current phase's handoff is in `Docs/Handoff-*.md`.

## One chat, one worktree

- Each chat works in its **own git worktree on its own branch**, never in another chat's folder.
  The main folder (`C:\dev\voxel-dig`, branch `main`) is where the user runs Godot. Work reaches
  it by merging. Worktrees go in `C:\dev\voxel-dig\.claude\worktrees\<name>`.
- **Nothing lives in OneDrive.** The project is stored locally and on GitHub only; never create or
  copy project files under `C:\Users\lbaun\OneDrive`.
- Before each task, bring your branch up to date with `main`.
- **When something works, merge it into `main` promptly**: a feature or a fix, not a week of work.
  `git merge --no-ff <branch>` from the main folder, then `git push origin main`.
- Stage only your own files. Never commit another chat's half-finished work, and never stash or
  overwrite someone else's uncommitted edits. Tell the user instead.
- **Worktrees and the godot-cpp junction:** link the main folder's built godot-cpp instead of
  rebuilding it (as brickcity does). **Remove the junction first**
  (`cmd /c rmdir <worktree>\gdextension\voxcore\godot-cpp`), check it is gone, then run
  `git worktree remove`. A forced remove follows the junction and empties the main folder's
  godot-cpp. JoltPhysics cannot be a junction (its `.git` is a relative gitfile): check it out with
  `git submodule update --init --reference C:\dev\voxel-dig\gdextension\voxcore\thirdparty\JoltPhysics gdextension/voxcore/thirdparty/JoltPhysics`.

## Where code goes

- `gdextension/voxcore/src/core/`: engine-agnostic C++. **No Godot headers.** This is what would
  move to another shell if Godot's limits ever force it.
- `gdextension/voxcore/src/godot/`: thin GDExtension classes that expose the core.
- `shaders/`: GLSL compute and raster shaders. Keep GPU buffer layouts in one shared header,
  documented on both sides.
- `scripts/`: `core/` (clocks, settings, test window), `render/`, `world/`, `ui/`, then feature
  folders as phases add them. No loose scripts at the top of `scripts/`.
- `tools/probes/`: every `*_probe.gd`. `tools/shots/`: pictures and tables.
- Docs go in `Docs/`. Probe and shot output goes in `user://dev/` or `shots/` (gitignored).

## Rules for every change (performance is the product)

- **Voxels are never Godot meshes, and there is never a node per voxel object or piece.** Pieces,
  bodies and debris are rows in C++ arrays, in our own Jolt world.
- **No renderer read-backs during play** (`get_image`, buffer reads, RenderingServer getters in a
  tick, a frame, a hit or a spawn). The CPU keeps what it needs.
- **No waiting on a worker during play.** Poll `is_task_completed` and come back next tick.
- **Budget everything expensive in milliseconds per tick.** It may finish next tick.
- **A feature lands with its measurement:** a probe for correctness, a timing for cost. Update
  Docs/Status.md and tick its row in Docs/PerfAndVisuals.md.

## Building

- `godot-cpp` is a submodule at `gdextension/voxcore/godot-cpp`, pinned to match Godot 4.6.2.
  JoltPhysics is a submodule under `gdextension/voxcore/thirdparty/`.
- Build: `python -m SCons` from `gdextension/voxcore`. The library is built per checkout and never
  committed.
- Toolchain (installed 2026-12-15): Git, Python 3.12 + SCons (pip `--user`), Visual Studio Build
  Tools 2022 (C++ workload). A shell opened before an install needs its PATH refreshed from the
  machine and user PATH.
- Refresh Godot's caches once per checkout before running scripts:
  `Godot_v4.8-stable_win64_console.exe --headless --path . --import`.

## Testing

- Console Godot: `C:\dev\godot\Godot_v4.8-stable_win64_console.exe` (the editor exe is beside it).
- Probes: `--headless --path . --script res://tools/probes/<name>_probe.gd`.
- **Test windows stay out of the user's way.** Once per worktree, run
  `cp tools/test_window.cfg override.cfg` (never in the main folder). Launch from Bash. Do not pass
  `--resolution`. Tests run on the settings defaults and **never save settings**.
- Before running or trusting a probe, read what each check is for. Remove checks that measure
  things the game no longer has, in the same change, and say why. Never delete a failing check
  that still matters.

## Measuring performance (the desktop is the baseline since 2026-12-14)

- The machine: Ryzen 7 7700X, RTX 3070 Ti (plus the CPU's Radeon iGPU), 31 GB RAM. Numbers from
  before 2026-12-14 were taken on a Legion Go and are not comparable; compare only with baselines
  taken on this desktop.
- **Check which GPU Godot used**: the run's first lines name the Vulkan device. A run on the Radeon
  iGPU is not a measurement of the game.
- **Windowed passes run uncapped (`--no-vsync`).** A test window is parked off the screen; with vsync
  on, Windows gives it about 4 presents a second and the GPU drops to idle clocks (fly pass: 3.9 fps,
  march "5 ms" instead of 0.7). A vsync-on run in a test window measures nothing on this PC, and
  dropped-frame counts against vblanks mean nothing there either.
- Timing runs only with the user's **Godot editor closed** (it inflates frame times
  several-fold). If it is open, do other work and come back later. Never close it yourself.
- **Heat:** the CPU temperature cannot be read (Windows' thermal zone reports a fixed 16.9 °C), so
  watch the GPU. During every windowed or long run, log it in the background:
  `nvidia-smi --query-gpu=timestamp,temperature.gpu,clocks.gr,power.draw,clocks_event_reasons.active --format=csv -lms 1000 -f <scratch>\gpu_heat.csv`,
  stop that process when the run ends, and report the peak GPU temperature and whether any
  thermal or power reason (anything other than 0x1 idle / 0x0) held the clocks back. If it was held
  back, wait until the GPU is under 70 °C before the next windowed run. Do not run windowed passes
  at the same time as another chat.
- Report numbers taken with other runs going, or with low RAM, as unreliable.
- If runs hit low memory, check driver memory before blaming the game (brickcity CLAUDE.md, "Low
  memory that is not the game").
