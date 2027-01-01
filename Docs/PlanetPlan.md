# The planet (Phase 6 track): a real round world you can leave for space

A 2 km cubed-sphere planet of 5 cm voxels in its own scene (`scenes/planet.tscn`), next to the flat
world. The user's choices (2026-12-20): radius 2 km; the first version has terrain, digging, walking
on it and flying up until the whole planet is in view. Water and bodies come later. Background and
prior art: `E:\Game Projects\sta\Docs\23_CUBED_SPHERE_BLOCKY.md` (designed and measured there for
1.5 m blocks).

## 1. Steps

1. **The grid and the terrain** (done, section 2-3): `core/planet.h`, `shaders/planet.glslinc`,
   `TerrainGen::planet_height`.
2. **The planet from afar** (done, section 4): a height map of the six faces, traced by the
   renderer's planet pass; the sea; the atmosphere (sky shader and haze); the planet scene with a fly
   camera from the ground to orbit.
3. **Voxels near the ground** (done, section 5): the LOD rings on the grid of the face under the camera, generated from
   `planet_height` (CPU and GPU), drawn by a march through the curved cells (section 5).
4. **Walking and digging** (done, section 6): the player in grid coordinates (gravity toward the core is -y there),
   colliding with ring 0 as on the flat world; edits in grid coordinates.
5. **Crossing a face's edge** (done, section 6): the rings rebuilt on the next face's grid past a margin, the edits
   carried over (section 5).
6. Later: caves (3D noise from world positions), water (columns point at the core: the grid's y),
   bodies, the far pass faster (tile maxima), the sea's waves.

## 2. The grid (core/planet.h)

- Six cube faces (+X, -X, +Y, -Y, +Z, -Z), each a flat voxel grid (a, y, b): a and b across the
  face, y radial. In the grid, everything the flat world has works unchanged: storage, rings, the
  generator's columns, edits, the march's column-height skip, the player's AABB collision.
- Across a face: x = tan(THETA t) / tan(THETA), t = a / 32768. THETA = 0.57 is the best of this
  family (measured, scratch script): cells square to **1.6%** over the whole face (sta's linear blend
  0.48: 3.8%; gnomonic and equiangular: 1.414:1 at the edges), widths 0.59..0.89 of the mean (1.5:1,
  as sta's), and the inverse is one `atan` (sta's blend needs Newton). The grid runs on past a face's
  edge: 2.0% at t = 1.05, 2.7% at 1.1, 4.6% at 1.2.
- 65,536 cells along a face edge: at the sea's radius cells are 3.6..5.4 cm wide (mean ~4.6), 5 cm
  tall. y = 3600 (the flat world's sea level) is the sea's radius, 2000 m; y = 0 is 1820 m; bedrock
  at y = -2400 (1700 m, 0.85 R: sta's one-shell decision, cells 15% smaller there).
- The planet's centre is the world origin. Positions are metres (float precision at 2 km: 0.24 mm).

## 3. The terrain

`TerrainGen::planet_height(p, level)`: the flat world's octaves as 3D value noise at the column's
direction on the sea's sphere (in level-0 voxels: radius 40,000), so faces meet without a seam and
the terrain does not depend on which face's grid generates it. Base 2900 (the sea covers about half),
mountains up to +200 m (mask cell 2^15). Highest ground with seed 7: 256 m over the sea. No caves yet:
the flat world's caves are 3D noise in grid coordinates and would change shape from one face's grid
to the next.

## 4. The planet from afar (step 2)

- **VoxelPlanet** bakes a height map: 1024 x 1024 texels a face (~3 m), int16 y, octaves finer than
  the texels dropped; plus 16 x 16 tile maxima (not used yet). 91-95 ms on all cores at start.
- **The planet pass** (`shaders/voxel_planet.glsl`, after the march, before bodies and water): pixels
  the voxels did not draw are traced against the map (from the shell over the highest ground, steps of
  0.4 x the height over the ground, then 8 bisections), shaded by height and slope (sand, grass, rock,
  snow as the voxel generator's). The sea is a sphere at 2000 m, drawn over whatever is behind it
  (voxels too), reflecting the atmosphere along the reflected ray. Without rings it draws alone.
- **The atmosphere**: a shell 600 m thick, density exp(-h / 140 m), Rayleigh-like colours. The sky
  shader (`shaders/planet_sky.gdshader`, sky in real time: it reads the camera position) and the
  planet pass's haze use the same model and constants; past it, space with the sun's disc and stars.
  The sun's strength 35: a blue day sky on the ground and a clear planet from orbit (60 made it milky
  from orbit; 12 left the day sky navy with stars).
- **PlanetCamera**: up is away from the centre wherever the camera is; speed 0.6 m/s per metre over
  the ground (4 m/s to 4 km/s); never under the ground or the sea's surface.
- Cost (`--planet-shots`, NOT quiet: another chat's Godot and the editor were running; frames capped
  at 60 Hz): the planet pass 0.18 ms from orbit, 0.37 at the terminator, 0.2 from 1.5 km, 0.87 from
  150 m, **3.1 ms on the ground** (grazing rays take many steps). To do: tile maxima, and starting the
  trace where the voxel rings end once they draw the near ground (done in step 3).

## 5. Voxels near the ground (step 3)

- One RingSet on the grid of the face under the camera (its **home face**), running past the face's
  edge (|t| <= 1.3; air beyond). The rings, packer, uploads and GPU generation are the flat world's;
  the generator's column height comes from `planet_height` at the column's direction.
- The march (a variant of `voxel_rings_march.glsl`): cells are the same boxes in grid coordinates,
  but a box's sides are planes through the planet's centre (a and b constant) and spheres (y
  constant), so the ray leaves a box at the nearest of four ray-plane and two ray-sphere crossings
  instead of three axis-aligned ones; the next cell from the inverse map. sta's estimate: 2-3x the
  arithmetic of a flat step.
- The planet pass then draws only what the rings do not hold (the far land, the sea, the haze).
- Past a margin beyond the home face's edge (~100 m), the rings are rebuilt on the next face's grid
  (the far pass shows the land meanwhile) and the edit log is carried over by mapping each op through
  the world.
- As built: `shaders/voxel_planet_march.glsl` (face in push flags bits 8-10). A face coordinate along a
  straight ray only ever grows or only shrinks (x = (oU + t dU) / (oN + t dN)), so a box is left
  through one a side, one b side, or a sphere: two plane tests and two sphere tests a step. Plane
  crossings are worked out from the camera's own grid position (tan u - tan v = sin(u - v) /
  (cos u cos v)) and spheres in the stable quadratic form, so float error stays a small fraction of a
  voxel 2 km from the centre. A one-voxel box needs no inverse map (only the exit axis changes).
  Misses write depth -t (where the ray left the rings); the planet pass traces the map from there.
- The generator: `TerrainGen::set_planet_face` (CPU) and the passes compiled with `TG_PLANET_FACE`
  (GPU, one variant a face, made on first use); air past |t| = 1.3; no caves. The heights' noise
  points are quarter voxels (whole voxels stepped neighbouring columns by 2: cliff speckles), and the
  two finest octaves are calmer than the flat world's (3D noise along a row is steeper than 2D).
- Sectors over the planet's highest possible ground (y 14,000) are air without computing heights.
- A jump of more than 300 m in a frame builds the rings anew (they move a sector a step: following a
  2 km jump took 15 s; anew 0.14-0.33 s).

## 6. Walking, digging, crossing faces (steps 4-5)

- **PlanetWalker**: a box 0.6 x 1.8 m in ring 0's grid (`VoxelRings.move_box`: y, then x, then z,
  stopped at solid voxels, ledges up to 0.55 m climbed, voxels outside ring 0 count as solid). Each
  frame's move is worked out in metres and turned into grid units through the face's grid, so the
  cells' 3.6..5.4 cm widths are accounted for. The overlap test ignores 3% of a voxel: positions are
  float32 world metres (~0.005 voxel at 2 km) and a body resting on a voxel came back a hair inside
  it, blocked by the ground it stood on (65 of 300 frames blocked; now 15, walking 18-20 m in 5 s).
- **PlanetTool**: left button digs a sphere where the view meets the ground (10 m), right fills one
  with dirt; `VoxelRings.raycast` and the edits map through the face's grid.
- **Faces**: past 4% beyond the home face's edge (~60 m) the rings move to the next face. Edits
  are kept by the scene in world metres and played into every new set of rings. (Section 8: the next
  face's rings are built out of sight first.)
- V switches walking and flying. `--planet-shots` checks: standing, a 5 s walk on gentle ground, a
  dig, the hole after the rings are built anew (4/4).

## 7. Measured (2026-12-21, quiet by tasklist, RTX 3070 Ti, uncapped, `--planet-shots`)

| view | march | planet pass | frame |
|---|---|---|---|
| orbit (5 km) | 0.47 ms | 0.17 ms | 1.26 ms |
| terminator | 0.46 | 0.20 | 1.28 |
| 1.5 km up | 0.75 | 0.02 | 1.40 |
| 150 m up | 0.85 | 0.03 | 1.55 |
| on the ground | 1.31 | 0.03 | 1.98 |
| coast, 30 m | 1.00 | 0.04 | 1.68 |

The curved march is about twice the flat world's (`--fly` the same hour: 0.36-0.66 ms, unchanged by
this work). Flat-world probes after the shared changes: gen 18, ring 16, edit 14, far 10, island 6,
gpu_gen 8, gpu_ring 49, all passing.

**Left:** caves; water (the sea is drawn, not simulated; no swimming); bodies (pieces cut loose are
not detected on the planet); box edits mapped to a new face's grid are approximate (spheres are
exact); the far pass's tile maxima unused. (Crossing a face and the march's cost: section 8.)

## 8. Seams without a gap, a cheaper march, free flight (2026-12-21)

- **The next face built out of sight.** The scene keeps two VoxelRenderers in the compositor; one
  draws, the other is `hidden` (it takes its rings' uploads and runs their GPU generation, draws
  nothing). Over the home face's edge (the face under the camera is another) that face's rings start
  building on the hidden renderer, with gentler budgets (4 ms of commits, 16 MB of uploads, 2 GPU ms of
  generation a frame). Past the 4% margin, once every ring's window has been full for 3 frames, the two
  swap: no frame without voxels near the camera. If they are still not ready at t = 1.22 (the home
  face's grid is good to 1.3), the old rebuild happens (counted: `face_rebuilds`). Back at t < 0.97 on
  the home face they are dropped. Edits go to both sets.
- **No stall at the swap.** Three things made the first frame of the hidden build 20-30 ms, fixed:
  creating its ~300 MB of GPU pools (now made at the start with throwaway rings, and reused by any new
  rings of the same size, which clear only their sectors, ring windows and column heights); making that
  face's generation shaders (now every face's, one a frame in the first frames, for both renderers; the
  SPIR-V is compiled once a process and shared); the planet scene's GPU generation had no ms budget
  (now 2 ms a frame once the rings are loaded, a fixed 2048 sectors while loading, as in the ring
  scene). "Loading" is now "a ring's window not full", not "not settled": moving, new sectors are
  always on the way and the loading budgets cost smooth frames.
- **T: a jump to the next seam** (Shift + T back): the 12 edges, then the 8 corners, 15 m before the
  seam, 1.7 m over the ground, looking across it (walking: the walker is put there).
- **Flying has no collision** (it passed into the ground at 1.5 m over the map before). Underground,
  speed goes by the depth.
- **The march.** Rays that cannot meet a voxel no longer march: the sphere over the highest ground any
  ring holds (each ring's whole-ring column maximum, edits included, plus 8 m for the far map's
  coarser ground) bounds them: a ray that misses it never marches (the planet pass traces it all), one
  that leaves it stops there. Each step reuses the plane and sphere crossings it already worked out (a
  one-cell step changes one side of the box), a plane's sin and cos serve both of its terms, and the
  exit cell skips the axis it left by.
- Measured (`--planet-shots`, RTX 3070 Ti, uncapped; quiet at the start, another chat's Godot started
  during the run; the shots agree with three earlier runs within 0.05 ms):

| view | march before | march now | frame before | frame now | steps a ray |
|---|---|---|---|---|---|
| orbit (5 km) | 0.47 ms | 0.03 ms | 1.26 ms | 0.88 ms | 11.3 -> 0 |
| terminator | 0.46 | 0.04 | 1.28 | 0.87 | 10.9 -> 0 |
| 1.5 km up | 0.75 | 0.31 | 1.40 | 0.98 | 13.9 -> 1.6 |
| 150 m up | 0.85 | 0.64 | 1.55 | 1.35 | 18.8 -> 15.1 |
| on the ground | 1.31 | 1.13-1.18 | 1.98 | 1.81-1.90 | 30.8 -> 28.5 |
| coast, 30 m | 1.00 | 0.87-0.88 | 1.68 | 1.58-1.64 | 21.8 -> 19.9 |

  On the ground the curved march still costs ~1.8x the flat world's per step (`--fly` near: 24 steps,
  0.65 ms); what is left is the curved exit cell of multi-cell boxes (two atan) and the plane and
  sphere crossings of each new box.
- Crossing (checks 5-6): flown at 15 m/s 3 m over the ground, the next face's rings were ready 0.3 s
  after the edge and swapped in at the margin; 0 of ~3500 frames lacked complete rings; worst frame
  9-12 ms (was 21-31 ms before the stall fixes). Walked over the gentlest edge: the walker never
  waited for ground. T through all 20 seams: rings settled within 0.1-0.3 s at each, ground under every
  land seam. `--planet-shots` 7/7. Flat-world probes after the renderer changes: gen 18, ring 16,
  edit 14, far 10, island 6, gpu_gen 8, gpu_ring 49, all passing.
- GPU memory: the second renderer's pools stay allocated (~300 MB) for the session.

## 9. Leaks in the curved march; the seams shown (2026-12-21)

Seen close to the ground (reported with screenshots): light dashes along voxel edges, long thin lines
through the view, once a terrain-coloured streak in the sky. `--planet-closeups` (tools/shots/
planet_closeups.gd: 0.4 m over the ground at seams, `--seam=N`, `--nudge=m`, `--debug=view`,
`--topdown`, `--passview`) reproduces them. Three causes, all in shaders/voxel_planet_march.glsl:

- **The next cell from the world position.** Leaving a box of many cells, the cell was found from the
  ray's world point, 2 km from the centre in float32: ~0.002 voxel off sideways, so up to ~10 cm early
  or late along a ray that crosses a plane at a shallow angle, in disagreement with the crossings.
  Now `cell_at_t` works each axis out from the camera's own grid position: a as x(t) - x_cam =
  t k / (oN + t dN) and the atan difference formula, y as (2 t o.d + t^2) / (|p| + |o|). Cheaper too
  (no world point, no length).
- **Ties.** Where the ray passes along an edge two sides tie; the second, worked out a hair behind the
  ray, was skipped and the ray went on in the wrong cell (the dashes). A side the ray moves towards,
  within 2 mm + 1e-4 t behind, is now left at once; for the spheres only the way the ray goes at t
  (outer while going up, inner while going down), else a grazing ray stepped down and up to the step
  cap. Not further behind: a ray whose way along a slows to nothing before the next plane never meets
  it, and its "crossing" is behind the camera (that was the streak in the sky).
- **Never back.** The recomputed cell of a box's exit is never behind the current cell along a or b
  (one way along a ray) or y (the way it goes at t): a hair behind, the cell went back, its side was
  again a hair behind and left at once, back and forth to the step cap.
- The denominator of the plane crossing is k + (x_cam - x_A) dN, k worked out once a ray (taken
  directly, two numbers ~0.7 apart by ~1e-5 for rays near the camera's own plane).

What is not a bug: the long straight lines of terrain on even slopes are the one-voxel terraces along
the contours, seen edge-on (top-down views at an edge and at mid-face look alike). Steps a ray and the
march's cost are unchanged (A/B under the same load: ground 2.66-2.69 vs 2.68-2.75 ms; that run's GPU
was ~2.3x slower than in section 8 for every pass, the unchanged planet pass included). Max steps a ray
back to 174-255 (the cap, 512, was reached while the tie rule allowed both ways). `--planet-shots` 7/7.

**G** shows the seams (debug view 7): voxels past the home face's edge tinted orange, the first row past
it white. Seamless otherwise: T lands next to a seam you cannot see.

## 10. Surface patches from the sphere, not the grid (2026-12-21)

Near a cube corner the grid is skewed (60 degrees at the corner, ~70 at 350 m; any cube-based grid,
see the corner-cells comparison). The voxels' skew is hard to see; the grass-shade patches, counted
on the grid (8 x 8 columns, ~40 cm), showed it as a field of diamonds. On the planet
(`TerrainGen::planet_value_for`, `tg_planet_value_for`) every surface patch is now picked from the
column's point on the sphere, the noise point the heights use: grass shades from two smooth 3D noises
(~40 cm cells) thresholded together (four irregular blobs), sand and snow shades the same, the dry
grass areas and the snow line's jitter from 3D noise too (they were 2D on the face's grid and jumped at
the faces' edges), dirt in ~20 cm blobs. The flat world is unchanged. Top-down albedo views 100-250 m
from a corner: diamonds before, blobs after.

Curved cell walls (to make the skew fade faster) were measured and set aside: the corner stays
60/120 degrees in any mapping; the Nowell map reaches 72 degrees at 150 m (64 now) with cells 3.5-6.1 cm
(3.6-5.4 now); a stand-in for its wall crossings in the march cost +45% on the ground (1.10 -> 1.59 ms,
same machine back to back), before the derivatives and edge care a real one needs.

**Found on the way:** the planet's GPU generator was never compared with the CPU's. `gpu_gen_probe`
now does (faces 0, 2 and 5, levels 0-3, surface bricks and their neighbours): about 1 voxel in 1500
differs (height, material or patch), because the column's point on the sphere is float32 on the GPU
and double on the CPU and rounds the other way. The GPU makes only rings 1+ and the CPU ring 0, so
nothing draws the same spot twice; the check allows 0.1% (a real port error differs in a quarter to
half of all voxels). Exact agreement would need a shared table of the warp and integer normalising.

## 11. The corners under the sea; M shows them (2026-12-21)

On seed 7 all 8 cube corners are under the sea (39-94 m) and 18% of the edges are land (32% of the
planet). Over seeds 1-20: corners 30% land, edges 40%, the planet 45%. Not chance: the largest octave
and the mountain mask have cells of 2^16 quarter voxels (~820 m), aligned with the cube's axes and the
same in every seed, so every corner sits at the same place in its cell (all three fractions ~0.41),
every edge at the same place along two axes (~0.73): near a cell's middle, where trilinear value noise
varies least; the sea is over the mean height, so less variation is less land. A seed-dependent offset
per octave would end it but moves every coast; kept as it is (the corners, where the grid is most
skewed, are mostly hidden under the sea). **M** puts beacons at the 8 corners: a pillar from the sea
floor to 150 m over the sea, a label seen through the ground (on the camera's half of the planet) with
the corner's name, the sea's depth and the distance. `--planet-closeups --beacons` takes pictures.

## 12. A grid centred under the camera (2026-12-21)

On the cube's faces the cells were skewed over most of the planet (sampled over the sphere: 54% of
the surface more than 5 degrees off square, 31% more than 10, 16% more than 15, 60 at the corners):
on a 2 km planet a face is ~3 km across and you are never far from its skewed part. The rings now sit
on a **chart**: a cube face's grid (the same warp, the same planes through the centre and spheres)
turned to be centred under the camera. Its skew is 0.1 degrees 100 m out, 0.6 at 300 m, 1.8 at 500 m,
6.9 at 1 km: only the far, coarse rings ever see it. A grid per LOD ring (ring 0 under the camera,
the rest on the faces) was considered and set aside: the visible re-snap is ring 0's either way, ring 1
starts 25 m out (its skew would show from there), and rings on different lattices do not meet cell to
cell at their boundaries.

- A chart is a rotation quaternion (x, y, z, w) taking the x, y, z axes to u, n x u, n (core/planet.h
  `planet_chart`, `planet_chart_quat`; shaders/planet.glslinc `pl_chart`): four float32s, the basis
  worked out in double on the CPU and in float32 on the GPU. The six faces are six charts.
- TerrainGen, RingSet and VoxelRings take a chart (`set_planet_chart`; `set_planet_face` still gives a
  face's). The GPU generation passes are compiled once for the planet (TG_PLANET) and get the chart in
  their push constant (GenPush 64 -> 80 bytes); the march gets it after RingsPush (PlanetRingsPush, 128
  bytes; the water and bodies passes keep RingsPush).
- The scene re-centres once the camera is `recentre_m` (500 m) over the sea's sphere from the chart's
  centre: a chart centred under it (its x axis the old one's, made tangent: the grid keeps its heading)
  is built out of sight by the hidden renderer and swapped in when its windows are full (section 8);
  again if the camera gets 500 m from that one first; at once (the map shows) past 1200 m. A re-centre
  re-voxelises the ground near you onto the new grid, as a face change did: dug spheres keep their
  shape, other edits are mapped approximately.
- G (the seam view) is gone (there are no seams); T and M still go to and mark the cube's edges and
  corners, where the old grid was worst.
- `--planet-shots` 8/8: flying 650 m at 60 m/s re-centres once with no frame lacking rings (worst frame
  19.7 ms); walking through a re-centre (recentre_m 25 m) the walker never waits for ground; at all 20
  of T's spots the cells under the camera are within 0.14 degrees of square (sides 5.4-5.7 cm).
  `gpu_gen_probe` compares the GPU and CPU generators on the three faces and three charts at random
  orientations: 0.09% of voxels differ (0.06% on the faces, whose bases are exact), allowed 0.2%.
  Flat-world probes (gen 18, ring 16, edit 14, far 10, island 6, gpu_gen, gpu_ring 49) pass; `--fly`
  unchanged (0.49-0.66 ms).

## 13. Fixed areas: every place has one grid (2026-12-21)

With a chart re-centred wherever the camera happened to be (section 12), a place's grid depended on
how you came to it: what was built there was mapped onto a different lattice on every visit, and
"the voxel at this spot" had no fixed meaning (saving, multiplayer). Now the planet is cut into 150
fixed **areas**: on each cube face a 5 x 5 lattice of centres at face coordinates (2i + 1) / 5 - 1
(never on an edge; ~630 m apart on the sea's sphere), each with a fixed chart centred on it (the face's
own x axis made tangent there). The rings use the area whose centre is nearest the camera, switching
once another's is 40 m nearer (`switch_margin_m`: no flipping back and forth along a boundary), built
out of sight and swapped in (sections 8, 12; at once past 900 m from the current centre).

- In an area, cells are at most ~1.5 degrees off square (~450 m from its centre at worst); at T's 20
  cube-edge and corner spots 0.40 degrees.
- Edits stay a list in world metres, replayed into each set of rings: on the same area's grid the same
  double-precision mapping gives the same cells, so a build comes back voxel for voxel whenever you are
  in its area. Seen from a neighbouring area (a boundary within a few hundred metres) it is mapped onto
  that area's lattice, approximately.
- `--planet-shots` 9/9. New: fills and a dig near the camera, the rings built in another area 1.5 km
  off, then back: 225 of 225 rays meet the ground at the same point; the control, the same place on
  the neighbouring area's grid, matches 5 of 225 (the check tells a moved build from a kept one).
  Flying 900 m at 60 m/s: 2 area switches, no frame lacking rings (worst frame 24.2 ms, other programs
  running). Walking over a cube edge (an area boundary): the walker never waits for ground.

**Left:** see the end of section 14.

## 14. Far editing (2026-12-21)

Digging and building up to 2 km away, balls up to 20 m in radius, as in the flat world
(`PlanetTool`: REACH, SIZES; Ctrl + wheel).

- **The ray.** Straight in the world, it is a curve in the rings' grid; taken as straight there it was
  right for a few metres only. `planet_raycast` (core/far_terrain) follows it in pieces between points
  mapped to the grid: 2 m pieces through ring 0's voxels, then, past ring 0's window, pieces of a
  quarter of the height over the ground (0.2 to 3.2 m), walked voxel by voxel near the ground or a Fill
  op. A compacted log (one Delta whose box can span the area) is looked up by its sectors, so it does
  not turn the whole ray into a voxel walk.
- **The tool.** A crosshair while the mouse is captured; the HUD shows the last target's distance; held,
  the next edit waits until the last one is applied. A fill is centred on the open voxel in front of
  the surface, as in the flat world (it was put wholly in front of it), and is refused if it would bury
  the walker.
- **Checked.** `tools/probes/planet_far_probe.gd` (headless, 8 checks): 40 rays of 100 m - 1.5 km and 40
  near ones end in a solid voxel at most 4.2 cm off the straight ray, with nothing solid before it on
  the ray (sampled every 2.5 cm from the generator and the ops); 20 m digs 200 m and 1 km away; a ball
  in the air 1 km away; the edits replayed on new rings; the log compacted. `--planet-shots
  --part=far` (3 checks): digs 355 m and 1.1 km from the camera lower the ground by 20 m, seen from
  afar and after flying there (another area's rings), and a fill at 1.1 km stands in the view.
- **Cost** (other programs running, so rough): a far ray 2.1-2.4 ms mean, 10 ms at most (grazing rays;
  one per edit, every 0.12 s while held); near rays 0.01 ms. Replaying 10,000 edits into new rings:
  5.5 ms on the main thread, so the edit list is not yet a reason to keep edits per area.
- `--planet-shots --part=shots|walk|cross|seams|build|far` runs one part of the pass.

**Limits.** An area's grid ends about 1.9 km from the area's centre, so from its edge (~450 m out) a
target past about 1.5 km in that direction may not be reached; only seen from high up (the horizon is
90 m away at eye height, 640 m from 100 m up). Compacting a log of 20 m balls is slow on its worker
(6 s for three ops, 80,000 bricks); it starts at 2048 ops.

**Left:** see the end of section 15.

## 15. Edits on the far map (2026-12-21)

Past the rings (from orbit) the planet is drawn from the baked height map; digs and fills now change it
(`VoxelPlanet::edit_sphere`, called by the scene's `edit_sphere`, once per edit: the map outlives the
area switches).

- **An edited texel keeps its column**: the solid runs (bottom, top), starting as the full-detail
  generated ground; each edit cuts or adds the stretch of the ball over the texel's centre, and the
  map takes the topmost run's top. No replay of older edits, and digs into fills, fills in digs and
  floating balls come out right. Runs under 3 voxels thick left by a dig are dropped (a skin over a
  hole). Paint does not change the map.
- **The ball is the voxels' ball**: round in cells, so ~9% wider than tall in metres. As a true sphere
  12-16% of the changed texels were over 1.5 m off; now 3 of 2443.
- **Uploads**: the map is 12.6 MB and each renderer has its own copy, so it is uploaded whole only the
  first time; after that, the 4 KB stretches changed since that renderer's version (a mutex between
  the main thread's edits and the render thread).
- **Checked.** `tools/probes/planet_map_probe.gd` (headless, 5 checks): 29-30 edits each at mid-face, over
  a cube edge and at a cube corner against the voxels under the same edits; the rest of the map and the
  tile maxima; a shaft of 24 small digs. `--planet-shots --part=map` (3 checks): a 30 m crater and a
  30 m ball seen from 4 km up; the other renderer's copy catches up.
- **Cost** (not a quiet run): 0.07 ms for a 20 m ball on the main thread, 0.001 ms for 0.5 m.

**Limits.** A texel is ~3 m: digs under a couple of metres seldom show. The map colours by height and
slope, so a crater's floor and a ball of dirt look like grass from orbit. `surface_radius` (the camera's
altitude) is still the ground without edits; V uses the ground as it is (section 16).

**Left:** see the end of section 16.

## 16. Caves (2026-12-21)

**Replaced on 2027-01-01 by level storeys of galleries and caverns: [CavePlan.md](CavePlan.md).** What follows on the noises is history.

The flat world's caves (tunnels where two noises are both near their middle, chambers 4-40 m down where
a third is high; Docs/CavePlan.md) with the noises sampled at the voxel's point **in the world**
(`planet_cave_point`: the column's direction times the radius, in quarter voxels), not in the grid: a cave
has one shape whichever area's grid it is seen in.

- **Ring 0 (CPU)** samples the noises every 4 voxels, at grid points neighbouring bricks share, and
  blends between them (`TerrainGen::planet_cave_hits`). **Ring 1 (GPU)**, only tunnels in the top 5 m,
  samples every voxel. The bound that rules a brick out uses the box around its corners in the
  noise's space (the brick is turned there).
- **The sea is only where the generated ground is under its level** (`sea_at`, voxel_planet.glsl), as in
  the flat world. It was a sphere drawn over everything, so caves, and pits dug, under its level inland
  looked flooded. The far map's texels carry a land bit (heights are 15 bits now); at a shore the
  shader works the exact height out. Near the sea caves stay sealed (`sea_sealed`).
- **Ring 0's voxel pool was too small** for the caves on the planet's rougher ground: bricks that miss it
  are drawn solid magenta (seen inside a cave). 24 -> 35 MB a renderer on the planet (the buffer stays
  under 128 MiB); at seven places on the ground and in the cave band none misses and it is at most 73%
  full. The flat world's peaks at 77% of its own.
- **V** stands on the ground as it is: on a fill, in a hole, on a cave's floor when flying inside one.
- **Far rays** read whole bricks past ring 0, not voxel by voxel: 2.2 -> 0.3 ms mean.
- **Old rings are freed on a worker** after an area switch: on the main thread it cost a slow frame.
- **Checked.** `planet_cave_probe` (4: 99% of voxels the same on two areas' grids, the rest at the walls;
  none open under the sea; ring 1 as ring 0; entrances), `planet_pool_probe` (1), `gpu_gen_probe` (24 of
  3.9 M voxels of deep bricks differ between GPU and CPU; flat still exact), `--planet-shots --part=caves`
  (6). All 21 checks of `--planet-shots`, run in parts, pass.
- **Cost** (other programs running): a brick 113 us without a cave, 118 with one; ring 1's caves change
  neither the march nor the time to build the rings measurably; the planet pass 0.02-0.2 ms as before.

**Open.** At the second area switch of `--part=cross` about one run in three still had a frame of ~35 ms
(22-64 ms in every run before the change above; 8-15 ms in the others). Measured with a game running:
to be looked at on a quiet machine. Caves have no darkness of their own: they are lit by the ambient light,
as in the flat world.

**Left:** see the end of section 17.

## 17. Falling pieces and water (2026-12-22)

Both run as in the flat world, in the grid of the area the rings are on: Jolt and the water's columns see
"grid metres" (grid cells x 5 cm, y up), where down is -y everywhere. Places and turns are changed to
and from the world where they come in and go out.

- **At an area switch** (`core/planet_carry`) the next rings have their own physics and water. Falling
  pieces are taken over with their place, turn and speed. Water stands still while a worker lays it on
  the new grid, its volume kept by the cells' real size. After a jump (> 300 m) falling pieces are
  written where they are.
- **What the simulation cuts loose and sets down is an edit** (`VoxelMaskEdits`, kept in the scene with
  the area it was made in): replayed exactly on that area's grid, column by column on another's.
- **The sea moves**: five swells, plane waves through the world's space, so nothing jumps between
  areas; the same in `core/water.h` and `planet_water.glslinc` (change both together). Surf at the
  shore, an underwater view, splashes. `sea_waves` 0.4 m. Ponds, streams and falls are a pass of
  their own (`voxel_planet_water.glsl`), before the planet pass.
- **Walking**: wades, floats and swims (Space up, C down), carried by the current. **B** bucket, **N** spring.
- **Fixed on the way.** The simulated region kept a reference to a generator that could be freed before it
  (a crash at exit or when the rings are built anew, in the flat world too): it has its own copy. That
  copy was then made before the area's grid was set, so the simulation saw the flat world's ground: now
  after, and `--part=spring` compares the two. With the eyes within the near plane of the water, the sea
  in front of them was not drawn.
- **Checked.** `--planet-shots` parts `fall` (4), `water` (8), `spring` (2) and all the earlier parts; the
  headless and GPU probes; the flat world's `--fly`, `--water`, `--fall`, `--flood`. No quiet timing run.

**Known limits.** (Pieces set down are on the far map since section 21.) A pond loses a little depth at a switch (1.06 -> 1.01 m). A piece dropped straight down on its own
stump can stay standing, though its weight is to one side: probably the ragged rims, on one grid, lock.
With the sea nearly flat and the eyes 2 cm over it, a few pixels at the horizon are black.

**Left:** see the end of section 18.

## 18. The walker among loose pieces; the slow frame at a switch (2026-12-22)

- **To the walker a loose piece is solid voxels where it is now** (`BodySet::Near`), by the rule that writes
  a settled piece into the ground, so nothing changes underfoot when one settles. `VoxelPhysics.walk_box` is
  `move_box` with them in it: they stop it, it climbs and stands on them.
- **It goes with the piece it stands on**: the point under its feet is followed from step to step (it
  walks at 60 steps a second, whatever the frame rate). A piece that comes into it pushes it the shortest
  free way out; if there is none, pieces do not count for that step, so it is never trapped.
- **To the pieces it is a kinematic box**, so one that falls on it stops on its head. The box is 6 cm
  inside the walker's own at the sides and is moved without a speed: a kinematic body pushes with endless
  force (at first it sent 7 t off at 2 m/s). Pushing is an impulse instead (600 N, up to 1.5 m/s): a ball
  of 100 kg rolls, 7 t stays. It shoves one under 75 kg before it climbs it.
- A piece touching its head or sides does not settle, and is woken when it leaves.
- **Checked.** `--planet-shots --part=bodies` (6), 12 times over, three at once. What it costs was not measured.
- **The slow frame of section 16** did not come back in 12 runs of `--part=cross` one after another on a quiet
  machine (24 switches: none over 25 ms, worst 23.4, most runs 11-14), nor in 3 with a second copy of the
  game running (worst 21.9). Earlier ones (35-45 ms) were with more running at once.

**Left:** see the end of section 19.

## 19. Edits kept per area (2026-12-22)

Until now every edit of the whole planet was played into every new set of rings, on the main thread. A log
also holds 8 MB of cut pieces' masks at most: past that the rest were left out, so after a few very big
falls pieces could be missing in the next area.

- **`VoxelPlanetEdits`** (core/planet_edits) keeps each edit once, in the order made, under the area it lies
  in. New rings get those of the areas their grid reaches only (~1.9 km); an edit past it is not theirs.
- **An area's log is kept when it is left** (the 16 left last), compacted or not. Come back to, it starts with
  that and what was made within its reach since.
- **The log is made on a thread**; until it is done (a frame, usually) the rings' `update` does nothing:
  none of the ground is built without its edits. Where they are more than a log holds, it is compacted there first,
  so nothing is left out. A log that starts compacted is sent to the GPU 4 MB a frame, before any sector.
- **Fixed on the way (the flat world too): holes filled up when seen from afar.** Compacting noted only the voxels
  that differ from the 5 cm ground. The coarser rings' ground stands a little over that, and a film of it
  came back over every hole. Air that was carved within 12.8 m over the ground is now noted too.
- **Checked.** `planet_store_probe` (6): the same voxels as playing every edit in turn, in 4 areas, left and come
  back to (compacted or not, edited meanwhile); of 24 big pieces none lost, 8 the old way. `--planet-shots
  --part=keep` (3): the drawn picture is the same after leaving and after compacting (0.8% of it changed by
  compacting before the fix; the edits are 2.4%).
- **Cost** (other programs running, so rough): with 100,000 edits over the planet 1-2 ms on the main thread, 15 ms on
  the thread; the old way 45-60 ms on the main thread. 24 big pieces: 1.4-2 s on the thread, once.

**Known limits.** A plank in a stream sometimes sticks, with and without this change (`water_ring_probe` 17).
(The pond of `--part=water` that read 2.29 m before a switch and 1.07 after: found, section 20.)

**Left:** see the end of section 20.

## 20. A planet is saved (2026-12-22)

- **By itself** (`PlanetSaver`): 20 s after a change at the soonest, on F8, and when the scene ends; it is there the
  next time. Killed (the editor's Stop), what was done since the last save is lost. Shift + F9 twice: a new planet; the
  old one's file stays beside it with the time in its name (rename it back to `planet_7.save` to return to it).
- **In it** (`core/planet_save`, `VoxelPlanetSave`): every edit in the order made, the water of every area, the pieces
  still falling with their speed, where the player is and looks, the brush and the bucket. Not the ground, only its seed:
  **a change to the terrain generator moves the ground under old saves**.
- **The file**, `user://planet_7.save`: tagged parts (unknown ones are passed over), zstd, a checksum. Written beside the
  old one, which then becomes `.bak`: at every moment there is a whole save. A damaged one is kept as `.bad` and the
  `.bak` loaded; a newer version's or another planet's is left alone and nothing is saved.
- **Without a hitch**: the edits stay where they are and are read on a thread, the water is copied by its own worker
  between two ticks, the main thread takes the pieces' poses.
- **Tests never touch the player's save**: test windows, headless runs and runs with flags do not save, unless given a file
  of their own (`--save=FILE`).
- The scene built its rings twice at the start (its first frame took the start for a jump): once now.
- **Fixed on the way: water and pieces waited ~9 s for the ground after a jump.** A dig sends its sectors to the
  simulation's region to be worked out again; they went behind the whole region (3,600 columns) when that was
  still being built. Poured water stood there as a tower. They go first now: 16-23 ms, was 9,151 (`sim_probe` 12).
- **Fixed: every area switch lost some water.** What a column holds past its whole voxels was dropped (3% of a small
  pond); it is carried now, and saved. The pond of `--part=water` keeps 9.60 of 10 m3 over a switch, was 9.27.
- **Checked.** `planet_save_probe` (8): the same voxels, the same bytes when saved again, damaged and half-written files,
  refusals. `--planet-shots --part=save --save=FILE`, then `--part=load` (also with `--die`: killed after a save): edits,
  far map, the player, a pillar in mid-fall, a pond (10.00 of 10.00 m3), a spring; a new planet.
- **Cost** (other programs running): 100,000 edits and 24 big pieces: 90 MB, 2.3 MB in the file; 0.1 ms on the
  main thread, 117 ms on the other; loaded in 0.2 s. A small planet: a few kB, 1-3 ms.

**Known limits.** One planet at a time, no list of saves. Two games open at once write the same file: the last wins.

**Left:** see the end of section 21.

## 21. Loose pieces on the far map (2026-12-22)

Digs and fills changed the map (section 15), but a piece that came loose or was set down did not: a tower built and
then felled still stood there from afar.

- `VoxelPlanet::edit_piece`: under a texel's middle, the voxels of the piece's own column are cut out of the texel's
  solid stretches, or added to them, by the code digs and fills go through. The scene hands it every piece's edit as it
  notes it (`_sync_masks`), and a save's when it is loaded (saves made before this too).
- **Checked.** `planet_map_probe` 6 and 7: 72 pieces at mid-face, a cube edge and a corner, a third of them made on another
  area's grid: 738 texels changed, one over 0.3 m from the voxels (a piece's edge). `--planet-shots --part=fall` 3: the map
  has the pillar at its height, then the ground once it has fallen.
- **Cost** (other programs running): 0.1 ms a piece of 2-15 m on the main thread; digs cost what they did.

**Limits.** The map looks at one column every ~3 m, so most small pieces fall between. A piece still falling is not on it.

**Left:** nothing planned here.

## 22. Walking where ring 0 is not yet; rings that catch up (2026-12-30)

The walker held still wherever ring 0 did not hold the ground: after a fast flight, for seconds.

- **The true ground everywhere.** `VoxelRings::walk_box` asks ring 0, then the simulation region, then works the sector
  out from the generator and the log on a worker (`walk_far_`, a `FarSectors`). All three hold the same 5 cm voxels, so
  it is not the coarse ring's ground: the walker may stand a little in or over what is drawn until ring 0 is there. It
  waits only for a sector none of them has (a frame or so), and while new rings' edits are still being gathered.
- **Catching up.** A ring moved one 3.2 m layer a round of the workers, however far behind. Now it moves as many layers
  as it is behind, in one round, keeping what still overlaps; with nothing left to keep it is built anew around the
  camera. Never while a build is under way: a flight faster than the builds would throw each one away.
- `rings_ready` counted full windows, also of a ring far behind the camera. New: `rings_near` (drawn 3 sectors past the
  camera's, every way), which the flight check uses now, and `rings_built` (whole once), which an area switch waits for.
- **Checked.** `walk_ground_probe` 7 (new): 240 steps with ring 0 away and with it, over a dug hole: the same places to the
  last bit. `gpu_ring_probe` 60: a 250 m cut, no voxel off the generator. The planet pass, all parts but the three below.
- **Measured** (the PC was busy with other programs in all of it, so compare within a row only):

| | before | now |
|---|---|---|
| 60 m/s, ring 0 under the camera (both probes at once) | 7% of frames, 1.8 s after stopping | 92%, 0 s |
| the same, one probe alone | 90% | 97-100% |
| 100 m/s (both at once) | 7%, 4.9 s after | 14%, 0.55 s after |
| the flight pass, frames lacking a ring near the camera, of ~850 | 359, 626 | 5 to 140 (8 runs) |
| the same pass, frames over 25 ms | 82, 91, 81 | 57, 93, 102 |

**Limits.** Ring 0 costs about 5 of the CPU's cores at 60 m/s; at 100 it is more than the workers can make. The flight
check (`--part=cross` 1) asks for no lacking frame and FAILS: 12 and 14 on a nearly quiet PC (the old check passed: its full ring was far behind). Failing on main before this too:
`--part=keep` 1 and 3 (1.2% and 5% of the picture differs on coming back), `--part=caves` 5 (the dry pit's colour).

**Left:** ring 7 (6.4 m voxels, 3.3 km each way) is wider than the planet and coarser than the far map (~3 m): try 7 or 6 rings.

## 23. Six rings, smooth far ground, no gaps in flight (2026-12-30)

- **6 rings, not 8.** Voxels to ~820 m, then the height map. Its hills shade each other now (`sun_over_hills`) and it is lit as the voxels are, so
  the change-over is not seen. From 1.5 km up only the map is drawn.
- **Smooth light on far voxels** (`voxel_planet_march.glsl`, `VoxelRenderer.far_smooth`): from 30 m away, wholly from 140 m, ground is lit by the
  map's slope instead of each voxel's face. The shapes stay voxels; the grain of dark lines goes. Not in caves, under overhangs or on dug walls (where the
  voxel is not at the map's height). Its sun rays start over the voxel's top.
- **Rings rest in one place.** A ring moved only when the camera was two sectors off its centre, so where it rested depended on the way there, and far
  hills came back in other detail. A camera that stands still has its rings centred: `--part=keep` 1 and 3, failing since before section 22 with 1.2% and 5.6%, are at 0.000%.
- **Rings lead the camera** by up to 3 sectors in flight. `is_settled` asks for them centred.
- **The next area** is built by workers of the lowest priority, and swapped in once its rings are around the camera, not just whole once.
- **Ring 0 costs the workers 2.7 times less**, voxel for voxel the same (8.4 M samples over six rings, old library and new): the noises' corners hashed once a
  brick, the ground's colour once a column, and bricks a cave only might have crossed settled by the cave noise's own samples: 72% of the
  bricks filled voxel by voxel were plain rock.

| | before | now |
|---|---|---|
| ring 0 built around a place, worker time (`gen_cost_probe`, new, mean of 3) | 3702 ms | 1379 ms |
| flight at 60 m/s, frames lacking the ground near the camera (PC with room) | 1-2% | 0 of 3581, 4993 and 4837 |
| march, 2 m / 150 m / 1.5 km up | 1.40 / 0.65 / 0.40 ms | 1.22 / 0.64 / 0.02 ms |
| planet pass, the same | 0.05 / 0.04 / 0.03 ms | 0.06 / 0.11 / 0.20 ms |

**Limits.** With other programs taking 90% of the CPU the flight still had gaps (701 of 3202 frames). Hills past 820 m throw no shadow onto the voxels. The height
map's texels are 3 m: digs under ~2 m vanish past 820 m. Still failing, as before: `--part=caves` 5 (the dry pit's colour).

## 24. What digs take, ore, and light thrown back (2026-12-31)

Two ideas from Svet ([SvetNotes.md](SvetNotes.md)), built our own way, and what the first is for.

- **Digs are counted** (`core/far_terrain.h count_dig`, `VoxelRings.count_digs`, `take_dug`): the solid voxels inside each carve, by material, in the world the generator and the
  log before it make. On workers, so the main thread pays nothing, and the same whatever the rings hold: far digs, digs while ring 0 is still built, digs just before the rings are
  left. Shown under the crosshair, kept as totals (`PlanetScene.mined`) in the save. A voxel is taken as 5 cm cubed (0.125 L), though the grid's are 3.6 to 5.4 cm wide.
  Not counted: pieces that break off and fall. Building costs nothing yet, so dirt can be made and dug again.
- **Ore** (`core/terrain_gen.cpp ore_*`, `shaders/terrain_gen.glslinc tg_ore_*`): coal, iron, copper and gold, lumps of up to 2.7 m in reach in the planet's rock (gold half that, and only below 40 m over
  the sea). The world is cut into cells of 12.8 m; a third hold one, wholly inside, so a voxel asks its own cell alone. It lies at points of the world, so every area's
  grid has the same. Rock only: it shows on cliffs, in caves and in digs, never through soil. 0.39% of deep rock. Rings 1 and 2 show it in the top 10 m, coarser ones not.
  Old saves load: a dig stays a dig, untouched rock may be ore now. Not in the flat world.
- **Light thrown back** (`voxel_sky.glsl` BOUNCE, setting `bounce_light`): the sky pass's rays, where they meet ground, look on to the sun; what is lit sends its colour
  back. One bounce, of the sun alone (not the lantern's, not the sky's), averaged with the open sky. The planet only, with Ambient Shade at Corners and sky. Off, the old shader runs.

| | before | now |
|---|---|---|
| ring 0 built, worker time (`gen_cost_probe`, two runs each, in turn) | 1457, 1443 ms | 1530, 1517 ms |
| ring 0's voxel pool at its fullest (`planet_pool_probe`, limit 85%) | 73% | 76% |
| sky pass, open ground / pit / overhang | 0.42 / 0.35 / 0.36 ms | 0.91 / 0.56 / 0.66 ms |
| a 20 m dig counted, to the last voxel | - | 0.6 s (2.8 s of the workers') |

**Checked.** `dig_count_probe` 7 (new: the count is what a walk over the ground finds, to the voxel; nothing twice; two grids take the same ore to 2%), `gpu_gen_probe` 12, `gpu_ring_probe` 60,
`--planet-shots --part=ore` 4 (new), `--shadow --part=ambient-bounce` 3 (new: within 0.010 of exact CPU rays on average, of 0.054-0.060). Known to fail, on the build before too: `ambient-apart` 25 (the cube edge, shadows Off).

**Not settled: the fastest flight.** With other programs taking 20-75% of the CPU, `walk_ground_probe` had ring 0 under the camera at 60 m/s in 100 and 95% of frames (the build before: 85 and 71%), at 100 m/s in
24 and 7% (52 and 10%). `--part=cross` was not rerun. Both want a quiet PC.

## 25. Clouds, fog on the ground, glass (2026-12-31)

- **Clouds** (`shaders/clouds.glslinc`, `voxel_air.glsl`): a shell of air 290 to 430 m over the sea, its density from a small 3D noise that repeats (`core/cloud_noise.h`, 64^3, 0.5 MB) at points of the
  world: no seam, no pole. Marched at half the width and height after everything else, averaged over the frames. Seen from the ground, from among them and from space. They drift once round in an hour. Their
  shadows fall on voxels (the sun pass), far land and the sea. Setting `clouds`: Off, A few (default), Many, Overcast.
- **Ground fog**: banks up to 14 m deep over the height map's ground, more low down and over the sea, lit by the sun through the clouds. None under the ground. Setting `ground_fog`: Off, Thin (default), Thick.
- Godot draws the sky after us, only where nothing is; before the sky a cloud or glass has the same sky drawn under it here (`sky_behind`: change it with `planet_sky.gdshader`).
- **Glass** (material 13, keys 3 to 8 when building: clear, red, amber, green, blue, violet; 1 and 2 dirt and rock): solid to walk on and dig, but rays go through it and lose light by its colour and the length of
  the way (`planet_walk.glslinc` GLASS). The eye's, the sun's, the lantern's, the open sky's and the thrown back light's: the sun lays a pane's colour on the floor. The sky is mirrored in its first face.
  These are passes of their own, made on a thread when the first glass is built (~2 s, until then it looks like stone); a planet without glass never uses them.

| GPU, ms | |
|---|---|
| clouds and fog, from the ground / above / space (Off: 0.000) | 0.16-0.25 / 0.14 / 0.15 |
| their shadows in the sun pass | 0.41 -> 0.41-0.42 |
| a hut with four panes: march / sky pass, glass seen through and as stone | 0.30 against 0.28 / 0.83 against 0.70 |
| passes with all of it off, against the build before | the same to 0.01 |

**Checked.** `--planet-shots --part=air` 4 and `--part=glass` 3 (new). As before: `keep` 3, `water` 8, `bodies` 6, `save` 3, `load` 7, `--shadow --part=check` 10, `ambient-sky` 9, `ambient-bounce` 3, `lamp-check` 8,
`ring`, `edit`, `planet_store`, `planet_save`, `planet_map`, `planet_far`, `water_hole`, `dig_count`, `options`. `--part=caves` 5 passes now (it failed for a while, on the dry pit's colour).
`--part=cross`, builds in turn with other programs at 60-97% of the CPU: 0 of 3822 frames lacking at best, 931 of 2119 at worst (the builds before: 0 and 15). At 100 m/s ring 0 is under the camera in 41-52% of frames (48% before).

**Limits (some mended in section 26).** Loose pieces of glass are drawn as stone, and glass has no bending of light. Water seen through glass is tinted, but glass under water is not mirrored rightly. No clouds in the flat world. The sun lights the fog through the clouds
but not past voxels: no shafts of light through a cave's mouth. The moving clouds do not change the ambient light below them. Once in some twenty runs the graphics driver crashed in a test, with 1.4 GB of memory free
and 14 other Godots running; not seen again.

## 26. Light shafts, loose glass, the flat world's air, faster flight (2026-12-31)

- **Light shafts** (setting `light_shafts`; `voxel_air.glsl` RAYS). Of the fog a texel sees one place is picked, the brighter the likelier, and a ray goes from there through the voxels
  and loose pieces to the sun: hills and walls throw shadows into the fog. Under a roof (2 m or more below the top of its 0.8 m column) there is a little dust in the air, seen only where the sun gets in:
  two rays a texel, within 40 m. Glass colours them. Averaged over the frames with the clouds.
- **Loose glass** (`glass.glslinc`, `object_grid.glslinc`): pieces' voxels of glass let rays through as the ground's do, the eye's and all the light's. Compiled with the other glass passes.
- **The flat world** has all of it (clouds, fog, shafts, glass; keys 5 to 8). Its clouds are 520 to 690 m over the sea, over the highest mountain, round a ball of 60 km so that they go down
  behind the horizon; its fog lies on the rings' column heights; its sky is `flat_sky.gdshader`, drawn the same behind clouds. The test passes switch the air off; `--air` has its own.
- **Ring 0 in fast flight** (from 35 m/s): 9 sectors wide instead of 16 across the way, 16 along it, and whole again below 25 m/s (`RingSet::try_reshape`).
- **Workers keep no lock while they are put aside** (`core/worker_lock.h`): normal priority from before the lock until after it.
- **Shaders are compiled one at a time.** Two renderers' glass threads wrote to the same table of compiled shaders at once. That can crash; whether it was the one crash of section 25 is not known.
- **A planet camera that stands still, does.** Its heading was worked out anew each frame and wandered in the last digit: pixels on voxels' edges changed. It was what `ambient-apart` 25 failed on.
- The pond from 700 m (`--water` 11) was judged by one pixel, now by all of it.

| | before | now |
|---|---|---|
| ring 0 under the camera, 60 m/s, 5 / 3 worker threads, four probes at once | 28% / 5% of frames | 70% / 60% |
| the same at 100 m/s | 7% / 3% | 43% / 46%; with the locks 94% / 83%, 49 to 84% in another run |
| `--part=cross`, 60 m/s, frames lacking ground | 0 to 931 | 0 of 4724 |
| air pass, thick fog and clouds, without / with shafts | 0.14-0.15 ms | 0.49-0.50 ms |
| air pass in a dark room with a shaft | 0 | 0.47-0.48 ms |
| march, sun, sky, ambient pass on open ground | 0.494, 0.523, 0.493, 0.096 ms | the same to 0.003 |

**Checked.** New: `--planet-shots --part=shafts` 3, `--part=loose` 2, `rings.tscn -- --air` 6. As before: planet parts `air`, `glass`, `keep`, `caves`, `water`, `bodies`, `cross`, `fall`, `far`, `save`, `load`; `--shadow` in both worlds:
`check`, `ambient-sky`, `lamp-check`, on the planet `ambient-bounce`, `ambient-apart` (three places), in the flat world `pieces`, `soft`; `--water` 24, `--fall` 7, `--fly`; the probes, `gpu_gen` 12 and `gpu_ring` 60 among them.
`--flood` 4 and 5 (a frame over 20 ms, a water tick over 100 ms) failed on the build before and on this one, with other programs taking a third to a half of the CPU.

**Limits.** At 100 m/s on a loaded PC ring 0 still has gaps (10 cm ground is there). The dust knows nothing of the wind; the lantern throws no shafts. Glass does not bend light. The planet's roofs are found
by the rings: past them there are no shafts.

## 27. Inventory, ore put to use, the scanner (2026-12-31)

All of it in [Inventory.md](Inventory.md). In the core: fills are counted as digs are (`count_dig`, `VoxelRings.take_filled`: what they made, and the ground they took the place of), and
`VoxelRings.scan_ore` / `take_ore` find the deposits around a point and count what is left of each, every edit so far included, on the workers.

## 28. Clouds without trails (2026-12-31)

The user: clouds smear across the screen when moving and looking around. The air pass averages over frames and looked up last frame's cloud at the mean distance of all the ray met: with ground
fog on, that was a few metres, and a step to the side found another part of the sky. It is the clouds' own distance now. Also: the lookup was a quarter texel off, and the bare sky told FSR2 it stood still.
Test: `--planet-shots --part=turning` 1 (a picture taken in a turn, walking in fog at night, was 610% of the sky's light off the same view at rest; now 6%, stars under a pixel).
An fps counter stands at the top right.
