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

## Next candidates

- Leaf-exact column heights (4-voxel columns, exact max y) so rays skimming terrain skip until
  they are really at the surface.
- Shrink the shader (register pressure): split debug views and LOD into specialisation constants
  so the default pipeline carries no unused code.
- Beam pre-pass (R9); tight per-brick bounds (Caelix); the LOD rings (Phase 1).
- Re-measure all of this with no other runs going.
