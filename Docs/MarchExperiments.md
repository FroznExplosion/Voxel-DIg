# Primary march experiments

The Phase 0 gate measured the primary march at 4.7-7.8 ms on the Legion Go (Low), against a
2.5 ms budget (Status.md). Rule from the user (2026-12-06): when several approaches are cheap to
try, build them behind switches and measure them against each other, then keep the best
combination. Every switch is a bit of `VoxelRenderer.march_flags`, so one build compares them all
(`res://scenes/main.tscn -- --sweep`, tools/shots/march_sweep.gd).

| Flag value (name) | Approach | Changes the picture? | Source |
|---|---|---|---|
| 1 (E) | **Exposed faces only:** a hit counts only where a ray crosses from air into solid; a ray that starts inside solid skips solid until air. Fixes buried voxels showing when the camera is inside terrain | Only with the camera inside solid | User report; Caelix's enclosed-voxel culling (CaelixNotes.md) |
| 2 (C) | **Column height skip:** a pyramid of max solid heights per column (16, 64, 256, 1024 voxels wide); a ray above a column's max height leaves that whole column in one step | No | The video's height-map skip (VideoNotes.md); PerfAndVisuals R8 |
| 4 (L) | **Leaf / brick LOD:** past a distance a non-empty 20 cm leaf, and 4x further a non-empty 80 cm brick, counts as a hit | Yes, far away (slightly bloated far geometry) | A cheap stand-in for the LOD rings (R10) |
| 8 (R) | **Row-major threads** in the 8x8 tile instead of Morton order | No | R6 check |
| 16 (64) | **int64 masks** (`GL_ARB_gpu_shader_int64`) instead of `uvec2` | No | Spike 5 |
| 64 (S) | **Specialised pipelines:** switches, debug view and stats compiled in, so the pipeline carries no unused code | No | Round 1 finding (register pressure) |
| 32 (K) | **Node cache:** keep the current sector and brick between steps, so a voxel step reads only the leaf mask | No | Round 1 finding |

Later, if the first round leaves the budget unmet: tight per-brick bounds (Caelix), the beam
pre-pass (R9), the real LOD rings (Phase 1).

Results go below, each with machine state (editor closed, heat, other runs).

## Round 1, 2026-12-06 16:43-16:51 (Legion Go, Low, 857 x 536 internal, step cap 256)

Editor closed; **other chats' headless probes were running** throughout, and the machine was warm
(peaks 87-93 C, never held back). Absolute numbers are therefore a little high; compare within a run.
"Picture diff" is the mean absolute difference from the baseline picture; FSR2/TAA noise alone gives
0.5-1.8 %, so only values clearly above that mean a visible change.

Run A (all single switches; the column check then ran on every step):

| Config | Mean march, 5 shots | Steps avg (grazing) | Notes |
|---|---|---|---|
| base | 6.65 ms | 51.8 | |
| E | 6.67 | 51.8 | same cost outside the ground |
| C | 6.02 | 15.7 | steps -60 to -70 %, time only -10 %: the check cost 4 reads on every step |
| L (40 m) | 6.15 | 50.0 | overview -17 % |
| R | 6.67 | 51.8 | no effect: keep Morton |
| 64 | 6.62 | 51.8 | within noise |
| E+C+L | 4.90 | 14.7 | |
| E+C+L+64 | 4.84 | 14.7 | |

The step heat maps showed C removes the sky cost entirely; what remains is rays grazing the
ground, which walk leaves and voxels. The mean of each 8x8 tile's slowest ray is only ~20 % above
the mean steps, so cost is per step, not a long tail.

Run B (column check only after a coarse empty step; node cache K added): base 7.54, C 6.71, K 7.32,
C+K 6.31, E+C+L+K 5.41, E+C+L+64+K 5.32 ms. The extra code made the base itself slower (register
pressure; 6.65 -> 7.5 ms with all switches off).

Run C (in-solid skipping capped at 32 steps, then the material is shown darkened):

| Config | Mean march | spawn | building | quarry | grazing | overview | buried |
|---|---|---|---|---|---|---|---|
| base | 7.51 | 7.44 | 7.31 | 6.16 | 8.14 | 8.48 | 0.52 |
| **E+C+64+K (default)** | **5.94** | 5.53 | 5.62 | 5.27 | 6.10 | 7.18 | 5.26 |
| E+C+L+64+K (far LOD on) | 5.02 | 5.41 | 5.30 | 4.92 | 4.88 | 4.59 | 5.27 |

**Kept:** E, C (gated), K and 64 are always on (`VoxelScene.MARCH_FLAGS`); L is the `far_lod`
setting (off by default until the look is approved). R is dropped. Still over the 2.5 ms budget:
what is left is per-step cost near the ground.

## Round 2, 2026-12-06 16:54-17:00 (same machine; other chats' headless runs still going, warm,
peaks 87-90 C, never held back)

- **S (specialised pipelines):** everything-off 7.57 -> 6.70 ms (the unused code's cost), but the
  default only 6.19 -> 6.16 ms: the default's cost is real per-step work. Kept on (one compile per
  combination of switches, debug view and stats, on first use).
- **Voxel-exact column heights:** the pyramid stored heights rounded up to the brick (up to 0.75 m
  too high), so the skip never fired in the surface band where grazing rays spend their steps.
  Heights are now the top occupied voxel row of the column's highest brick. Default (E+C+64+K+S):
  6.19 -> 4.48 ms; steps avg on the grazing shot 16.5 -> 11.1. Picture diffs against the base equal
  the lossless control's (R: 0.6-1.8 %, TAA noise), so no geometry is lost.

| Config (one run) | spawn | building | quarry | grazing | overview | Mean |
|---|---|---|---|---|---|---|
| base | 7.43 | 7.18 | 6.14 | 8.11 | 8.23 | 7.42 |
| **default E+C+64+K+S** | 4.38 | 4.66 | 4.15 | 4.27 | 5.07 | **4.51** |
| default + far LOD (previous run) | 4.30 | 4.43 | 3.84 | 3.36 | 3.11 | 3.81 |

Still over the 2.5 ms budget (default 4.5 ms, 3.8 ms with far LOD).

## Round 3, 2026-12-07 00:44-00:47 (user feedback on the look)

- **Far LOD colour:** a leaf or brick seen from far away took its first stored voxel, which is its
  bottom (dirt), so far hills turned brown. It now takes the top voxel of the top leaf (grass).
- **LOD by chunk:** the level is chosen per sector (3.2 m) from the camera's distance to the
  sector's centre, not per ray distance, so LOD boundaries follow the chunk grid instead of a circle
  sliding with the camera. (Proper per-sector rings with toroidal streaming are Phase 1.)
- **Inside the terrain:** the 32-step cap made a "sphere" around the camera (inside it solid was
  skipped, beyond it buried voxels were drawn darkened). The cap is gone: a ray inside solid skips
  until air, so only faces touching air are ever drawn, as with mesh face culling (with caves, the
  cave walls and the surface show). Full leaves are skipped whole while inside solid. Cost with the
  camera buried: ~9.5 ms (only while inside the ground).

| Config (one run) | spawn | building | quarry | grazing | overview | Mean | buried |
|---|---|---|---|---|---|---|---|
| base | 2.88 | 2.92 | 2.47 | 4.63 | 6.18 | 3.82 | 0.22 |
| **default E+C+64+K+S** | 1.72 | 1.94 | 1.75 | 2.84 | 3.51 | **2.35** | 9.49 |
| default + far LOD | 1.68 | 1.80 | 1.60 | 1.74 | 2.19 | 1.80 | 9.34 |

Same steps per ray as rounds 1-2 (base spawn 38.5), but every time is far lower: earlier runs
overlapped other chats' CPU-heavy probes, and on the Legion Go CPU and GPU share one power budget.
Another chat's windowed bench ran during this one too. **All absolute march times so far are
therefore unreliable; the within-run ratios hold** (default 0.62 x base, far LOD 0.47 x).
A quiet re-measure is the next step.

## Round 4, 2026-12-07 05:23-05:29: quiet re-measure, and why the numbers swung

Editor closed, no other Godot runs (one may have started just before the last run), on AC, Balanced
power plan, warm (avg 74-80 C, peaks 84-98 C, never held back; the last run waited until under 80 C).

| Run | base | default E+C+64+K+S | + far LOD |
|---|---|---|---|
| vsync on (60 fps cap), run 1 | 7.45 | 5.24 | 4.35 |
| vsync on, run 2 | 7.46 | 5.12 | 4.25 |
| **vsync off** (uncapped) | **3.54** | **2.12** | **1.84** |

Per shot, vsync off: default spawn 1.64, building 1.83, quarry 1.66, grazing 2.12, overview 3.33 ms;
buried 9.2 ms.

**Why the swing:** with frames capped at 60 fps the iGPU sits idle part of each frame and the
driver lowers its clock, so every GPU timestamp roughly doubles. Round 3's fast numbers came from
another chat's GPU-heavy bench holding the clock up. So:
- **Cost of a pass (for comparisons and the 2.5 ms budget): measure uncapped** (`--no-vsync`).
- **What the player gets:** capped at 60 fps the frame still fits (GPU frame ~9 ms of 16.7), the
  clock just drops; the uncapped number is the headroom.
- Rounds 1-2 were measured capped: their ratios hold, their absolute times are clock-limited.

**Result:** at full clock the default march is **2.12 ms**, inside the 2.5 ms budget
(SystemDesign.md 5); 1.84 ms with far LOD. The overview shot (45 m up, whole world in view) is the
worst at 3.33 ms (2.21 with far LOD).

## Next candidates

- Beam pre-pass (R9): rays start at a conservative depth per 8x8 tile.
- Tight per-brick bounds (Caelix).
- The LOD rings (Phase 1), which replace the far LOD switch.
- Re-measure all of this with no other runs going.
