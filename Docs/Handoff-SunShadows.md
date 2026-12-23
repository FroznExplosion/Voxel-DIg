# Handoff: sun shadows (2026-12-22)

Read CLAUDE.md first, then this. Background: SystemDesign.md section 11 (lighting is always the player's
choice), [MarchExperiments.md](MarchExperiments.md), [ShattergridNotes.md](ShattergridNotes.md) item 1.

**Goal:** the ground, buildings and loose pieces cast sun shadows on each other, in the flat world and on
the planet, at every distance the rings reach. Today sunlight is `N.L` only: no shadow, no AO.

**The approach:** march the same rings once more from each sunlit pixel towards the sun, and stop at the
first solid voxel. **No shadow map (R15), no second volume, no distance limit, no bias to tune.**

## What was measured

A headless simulator (C++ on a cloud machine) built the real rings from main at c4c2a2f (8 rings, seed 7,
CPU generation) plus a few built things, and ran a port of `voxel_rings_march.glsl`'s walk, then a sun ray
from each hit. 640 x 400, four views at each of three places. **It counts steps, not GPU time**; the flat
world only, no loose pieces.

| Place | Main march, steps a pixel | Pixels that need a sun ray | Steps a sun ray (45 / 16 / 5 degree sun) | Longest |
|---|---|---|---|---|
| Standing at the spawn | 17 | 37% | 21 / 21 / 17 | 158 |
| 60 m above it, hits mostly 200 m - 3 km | 23 | 38% | 16 / 20 / 21 | 203 |
| In a valley | 25 | 43% | 26 / 22 / 18 | 246 |

- Per screen pixel that is **about 30-45% of the main march's steps**, and a sun ray never reads colour. From
  the march's 0.5-0.7 ms here, expect 0.2-0.35 ms in the flat world and more on the planet, whose march
  costs about twice as much. An estimate until measured.
- **The rings already do the "coarser as it travels" of R14:** a ray leaves ring 0 after at most ~50 m. Going
  coarser sooner saved 2-18% of the steps and changed up to 0.8% of the pixels: not worth it now.
- **Ring boundaries need nothing special.** Skipping solid right after a ring change (against false
  shadows) changed 0.00-0.02% of the pixels.
- **Shadows hold still.** After moving the camera 13 m, none of ~70,000 ground points seen at the same ring
  level changed.
- **Do not cut the distance.** 100 m loses 5% of the pixels at a 16 degree sun and 12% at 5 degrees, from the
  high place: the mountains' shadows.
- **Do not lower the step cap to 64:** wrong on up to 2.3%, and it barely lowers the average. Use 256.
- **Low sun makes stepped slopes dark:** 26-30% of sun-facing pixels near the ground are in shadow at 45
  degrees, 62-75% at 16. Much of it is voxel steps shading their neighbours: at 45 degrees, over half
  comes from blockers within 4 voxels. That is correct for this world. Ignoring near blockers costs up to three times
  the steps and leaks a line of light under roofs, so do not hide it that way.

## Design

**Its own pass**, `shaders/voxel_shadow.glsl`, after the march and the objects pass and **before** water and
the planet pass, so that refraction, fog on water and haze go over shaded ground. A separate pass because:
the planet march's push constants are full (128 bytes); extra code in the march slowed it before
(MarchExperiments rounds 1-2); terrain and pieces are then handled once.

**The sun's part apart.** The march and the objects pass write colour without direct sun, and a new
`rgba16f` image with `albedo * sun * N.L * (1 - fog)` (on the planet times `day`; its haze comes later).
The shadow pass adds that image where the sun is seen. With the setting off, the march adds it itself as
now and the pass does not run. Debug views write zero to it.

**Where the ray starts.** Not a small offset: the empty **cell** in front of the face that was hit, at the
hit's own ring level. That is why there is no acne and no gap. The pass needs the level: put it in
`img_normal_`'s alpha, which nothing reads today. Position from `img_depth_`, then
`cell_at(L, p + n * 0.5 * 2^L)`, with `in_solid = false`. Never start in a finer ring than the hit's.

**The walk** is `march()` without the values: a set bit is a hit, `fetch_voxel` is never called. Share it
with the march through an include and an `#ifdef`, so the two cannot drift apart; check that the march's
time does not change. A pixel with no sun part (facing away, sky, night) does nothing.

**Loose pieces**, both ways:
- a piece's pixel starts its ray half a voxel out along its normal, in the finest ring there, with
  `in_solid = true` (a piece may sit slightly in the ground);
- every sun ray also tests the live pieces' boxes and walks their voxels, as `voxel_objects.glsl` does (`object_walk` in `object_grid.glslinc`, made to be shared: include it after the `pool[]` buffer), only
  when there are any. A piece must not vanish from the shadow in the frame it leaves the ground.

**Setting** `sun_shadows`: Off, Hard (default), and Soft once step 4 lands. Both scenes, with a debug view.

## Steps (each measured and merged alone)

1. **Done (Status.md, 2026-12-22).** **Split the sun out** with shadows off. The picture must not change (compare as `march_sweep.gd` does;
   FSR2 noise alone is 0.5-1.8%), nor the march's time beyond noise.
2. **The pass for the flat world, terrain only.** Fly, spawn, valley and cave views at the scene's sun (45
   degrees) and a low one. Time it as its own timestamp.
3. **Loose pieces**, casting and receiving, then **the planet**: the same pass over `planet_ray.glslinc`'s
   ray, with the sun fixed in the world so its path curves through the grid. Look closely at face seams and
   cube corners, where the march once leaked light.
4. **Soft**, as an option: aim each ray at a random point of the sun's disc (0.27 degrees radius) with
   blue noise and let FSR2 average it. The user found dithered ring edges fuzzy, so Hard stays the default
   and Soft is judged by eye. With FSR2 off there is nothing to average it: fall back to Hard.

**Step 2: done (2026-12-22), numbers in Status.md.** The user chose Hard as the default,
with the kind of shadow a setting in the game, and to keep shadows as dark as they are.

**Step 3: built and checked (2026-12-22), numbers in Status.md.** Over the planet's cost gate with a low sun (1.0 ms on the
ground at 16 degrees, 0.51 at 45), accepted by the user. Half resolution was tried and got 2-8% of the pixels wrong.

**Step 4: built and checked (2026-12-23), numbers in Status.md.** Soft costs what Hard does.

## Gate

- **Right:** a new probe or pass compares the shadow at a few hundred ring 0 points with `far_raycast` towards
  the sun (exact, from the generator and the log): the same for at least 99%. Then: a tower built by the
  tests shades the ground where geometry says, a dug pit goes dark in the same frame as the edit shows,
  and a falling piece's shadow falls with it.
- **Cost**, uncapped, quiet machine, RTX 3070 Ti: **0.35 ms or less** in the flat world's `--fly`, 0.7 ms or
  less on the planet's ground; `--fly` still has no frame over 17.5 ms. If it is over, try half
  resolution (R19) before anything cleverer.
- **Still:** no flicker while flying, when a ring moves (its trailing slab is served by a coarser ring), and
  no acne at any distance.
- Pictures for the user: Off and Hard at 45 and 16 degrees, on the ground, from a mountain and on the planet.
- Status.md, PerfAndVisuals (R14, R15, V9), SystemDesign sections 5 and 11 updated: R15 is not needed on this
  evidence.

## Known limits to write down

- Godot's own meshes (the bucket) neither cast onto voxels nor receive their shadows.
- Water's glints, foam and caustics keep their full sun under a shadow.
- The planet's land past the rings (the planet pass's far map) neither casts nor receives.
- **Caves and overhangs stay as bright as open shade**, because the ambient light has no occlusion. Shadows
  make this more visible. Voxel-corner AO (V5) and short ambient rays (V10) are the next step.

## Decide with the user

- How dark shadows are: **decided (2026-12-22), as they are.**
- The sun is fixed (45 degrees in the flat world). A time of day would show this work best, and is not here.
