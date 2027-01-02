# Status

What runs today, what it measures, and every known limitation, written down rather than
discovered.

## 2027-01-02: Rings, the Milky Way, auroras, meteors; ice in space; caves dark again

[Space.md](Space.md) "The sky's show" and "Ideas kept for later"; [Lamp.md](Lamp.md) "Lamps' light kept apart" and "Weak graphics cards".

## 2027-01-02: Cave light without grain, and cheaper; moonlight; still on rocks

[Lamp.md](Lamp.md) "Light kept by place"; [Space.md](Space.md) "Light from moons and planets".

## 2027-01-02: Light in caves; an eclipse's shadow; real orbits; rocks to walk on

[Lamp.md](Lamp.md) "The sun in caves": no fog, no blots, shafts without grain, no lamp light through walls. [Space.md](Space.md): 5 to 30 km between planets, days of 33 to 47 minutes (89 on Cinder), years and moons by Kepler; an eclipse's round shadow runs over
the ground; looking up one flies straight out; out of fly mode one falls or floats; floating rocks pull by their size, are walked and built on, and are seen from kilometres off. New: `rocks_probe` 10, `--planet-shots --space --part=space_walk` 8, `space_belt` 2, `space_up` 1, `rock_cut` 1.

## 2027-01-01: A solar system to fly through; eclipses; floating rocks

[Space.md](Space.md). Before it: lamps' light thrown back no longer fades near a wall (`seen_near`); the sun in the air of caves is worked out in a grid of boxes (air pass 1.7 -> 0.3 ms in the hut, no grain, nothing trails) and never comes
through a whole roof (`seen_roof`); no spikes hang from a roof that is not there; small planets keep their voxels to the horizon (rings to 820 m, grids to 71 degrees), cave mouths to 820 m; what is built in the air is no wall in the far map.
Known: `cross` fails when other heavy runs go on beside it; the far map does not show bridges; an eclipse's edge is not seen running over far ground.

## 2027-01-01: Make a planet; rocks down to 10 m; what was seen on small planets put right

[PlanetBodies.md](PlanetBodies.md): any mix of ground, colours, landmark, caves, air, sea and ore. F1: frames, processor, memory and the card's memory top right (`StatsCorner`, `VoxCore.memory`).
Put right: a band at the height of the eye across far hills (a ray that turned from down to up inside one empty box came out as high as it went in: `planet_walk.glslinc`); holes down to the core while the next area was on
its way; a shaft of light in the open over deep water; grain in lamps' light thrown back ([Lamp.md](Lamp.md)). New: `--planet-shots --part=seen_line|seen_beam|seen_hole|seen_grain`, 1 each.

## 2027-01-01: Planets of other sizes and kinds, asteroids; caves twice as big, oval

[PlanetBodies.md](PlanetBodies.md): P goes to green, ice, desert and ash planets and moons of 400 m to 4 km across, and asteroids of 100 to 380 m. [CavePlan.md](CavePlan.md): bigger, oval caves.
New: `planet_body_probe` 58, `--planet-shots --part=body` 7 or 8, `--part=travel` 3. "No brick missed its GPU pool" now reads the count it is about (the generator's comes back only while stats are gathered).

## 2027-01-01: Level caves with caverns; many lights for the price of three

[CavePlan.md](CavePlan.md): galleries and caverns in storeys, mouths in the hillsides. [Lamp.md](Lamp.md): shadow maps, light from torches thrown back, lights seen from 3 km, water and glass colour their light.
New: `cave_size_probe` 6, `--planet-shots --part=cavern` 2, `--part=maps` 5, `--part=crowd` 4. Known to fail, on main before this too: `--shadow --part=lamp-dark` 2 and 4 on the planet (a few pixels at 11 of 255; no sea in its
view), `options_probe` 12 when its window has no focus.

## 2026-12-31: Thin water, torches and flashlights, clouds without trails

[WaterPlan.md](WaterPlan.md) 25b, [Lamp.md](Lamp.md), [PlanetPlan.md](PlanetPlan.md) 28. Films lie a voxel thick on the ground and streams do not blink; torches and flashlights shine in the hand and put down;
clouds leave no trails; an fps counter. New: `water_edge_probe` 10, `--planet-shots --part=lights` 5, `--part=turning` 1.

## 2026-12-31: Water off every edge, without jitter

[WaterPlan.md](WaterPlan.md) section 25. Water finds the gaps between the stones of a ragged edge and falls down cliffs of any depth; sloshing dies out; its surface is drawn moving smoothly between ticks.
Water lost in a shaft filling under falling water is fixed. New: `water_edge_probe` 7, `--planet-shots --part=edge` 1. Worst flood tick 30.7 -> 38.3 ms mean on the worker.

## 2026-12-31: Inventory, crafting, ore put to use, the ore scanner

[Inventory.md](Inventory.md), ported from brickcity. On the planet: hotbars, off-hand, backpacks, chests, workbench, furnace, dropped things; creative (as planets start) and survival, where digs and builds are
counted to the litre and ore makes better drills and scanners. The scanner shows ore through the ground. New: `inventory_probe` 11, `--planet-shots --part=items` 18.

## 2026-12-31: Light shafts, loose glass, the flat world's air, faster flight

[PlanetPlan.md](PlanetPlan.md) section 26. The sun is seen in fog and in the dusty air of caves and rooms (`light_shafts`, 0.35-0.5 ms); broken-off glass is glass; the flat world has clouds, fog, shafts and glass;
ring 0 is narrow in fast flight. `--water` 24 and `ambient-apart` pass again. New: `--planet-shots --part=shafts` 3, `--part=loose` 2, `rings.tscn -- --air` 6.

## 2026-12-31: Clouds, ground fog, coloured glass; groundwork for playing together

[PlanetPlan.md](PlanetPlan.md) section 25: clouds and fog on the planet (0.14-0.25 ms), glass that colours the light. [MultiplayerPlan.md](MultiplayerPlan.md): copies of a planet kept alike by messages; no connection yet.
New: `--planet-shots --part=air` 4, `--part=glass` 3, `world_link_probe` 7. `--part=caves` passes whole again.

## 2026-12-31: Digs are counted, ore in the rock, light thrown back

[PlanetPlan.md](PlanetPlan.md) section 24. On the planet every dig says what it took, by material, and the save keeps the totals; coal, iron, copper and gold lie in the rock;
ground in the sun lights what is around it (setting `bounce_light`, 0.2-0.5 ms). New: `dig_count_probe` 7, `--planet-shots --part=ore` 4, `--shadow --part=ambient-bounce` 3.

## 2026-12-30: Six rings, smooth far ground, no gaps in flight

[PlanetPlan.md](PlanetPlan.md) section 23. Voxels to 820 m, then the smooth map; far voxels are lit by the slope. Edits look the same on coming back (`--part=keep` 3/3),
a 60 m/s flight lacks no frame when the PC has room (`--part=cross` 2/2), and ring 0 costs 2.7 times less. Every `--planet-shots` part passes but `caves` 5.
Probes: `gen_cost` 1 (new), `ring` 16, `gpu_ring` 60, `gpu_gen` 12, `walk_ground` 7, `edit` 14, `sim` 12. [SvetNotes.md](SvetNotes.md): another voxel engine compared.

## 2026-12-30: Water runs into holes and fills them; tints that move with it

[WaterPlan.md](WaterPlan.md) section 24. Water heads for the nearest drop and leaves no film behind; springs and the sea give real water, so what they run
into fills. On the planet every voxel of water has a tint that moves with the flow, and all its sides are seen. `water_hole_probe` 7, `water_probe` 120,
`water_ring_probe` 18, `--flood` 8, planet parts water 8, spring 3, fall 5, bodies 6. Fails: `--water` 3 (a pond with a spring at a grazing angle, 0.55 ms of 0.5).

## 2026-12-30: Walking before ring 0 is there; rings catch up in one move

[PlanetPlan.md](PlanetPlan.md) section 22. The planet's walker stands on the true 5 cm ground wherever it is, ring 0 or not. A ring left
behind by a fast flight moves many layers at once: ring 0 is there 0-0.6 s after stopping, before 1.8-4.9 s (busy PC, both alike).
`walk_ground_probe` 7, `gpu_ring_probe` 60. `ray_watch.gd` has no script warnings any more.
`--planet-shots --part=cross` 1 fails: it asks now for rings around the camera in every frame of a 60 m/s flight, and some 1-2% lack one.
Known to fail, on main before this too: `--planet-shots --part=keep` 1 and 3, `--part=caves` 5.

## 2026-12-24: A light to carry (`lamp`)

**L** lights a lantern in the left hand, in both worlds ([Lamp.md](Lamp.md)). Its light falls off within 16 m, and voxels and loose pieces cast
shadows in it. Setting `lamp`: Off, Light, Light and shadows (the default where the graphics card can run rays, else Light).

- `lamp-check`: its shadows are the exact rays' at every one of 6,193 points in a cave, a pit and an overhang, and 7,262 on the planet (4 more there lie on a
  shadow's edge); its brightness is the formula's to 2%; a loose block's shadow at 3,842 of 3,842 points. Against a wall it is drawn in and lights it.
- **GPU time of the pass by itself (ms):** light alone 0.03-0.04; with shadows 0.24-0.45 flat, 0.49-0.69 on the planet; out 0.000. The other passes take what they did.
  On this PC's Radeon (graphics in the processor), flat: light alone 0.6-0.7, with shadows 7.4-10.0, so Light is the default there.
- `lamp-steady`: standing 0.09-0.23 of 255 a frame, walking 0.45-0.54 on faces from the settled picture (0.33-0.51 without it).
- **Pitch-black caves: setting `cave_dark`, Pitch black (the default, the user's choice of 2026-12-24) or Dim (15%, as before).** Water, fog, haze and the bucket in the hand shone by themselves
  in a cave; they go dark with it now, in Dim too. `lamp-dark`: a hollow deep in the ground with a pond in it, the bucket in view: the brightest pixel is 0 of 255 in
  both worlds (Dim: 87), 254 by lamplight. Open ground differs by 2.5-2.9 of 255 on average (0.7 by itself), in the gaps between voxels. Finding the sky at the
  camera takes 0.01-0.02 ms of a frame on the CPU.
- **The open sea had black grain from that** (each pixel went by its own bit of the sea's floor, and a notch there sees no sky): 44,582 of the sea's 80,689 pixels in the
  flat world, 4,881 of 908,894 on the planet. Now by the most open ground around: 143 (notches seen through clear shallows) and 2. `lamp-dark` counts them.
- `ambient-walk` walked through the cave's wall (2.7 m sideways) and measured other caves seen from inside the rock; it goes where there is room now: 0.53 of 255
  at pitch black, 0.22 without the sky's rays.
- Out, nothing changes: `ambient-same` 12 and 12 to the byte. `--fly` GPU frame 1.66 ms, none over 17.5; `--water` 24, `--flood` 8, `options_probe` 16; with the dark caves in: `ambient-sky`
  and `ambient-room` in both worlds, planet water 8, fall 5.

## 2026-12-24: The lighting handoff closed: rays only where they run, magenta ground, dug holes, what flickered

- **Ray-traced lighting is on by default where the graphics card can run it, off elsewhere** (the user's rule). A dedicated card: sun shadows
  Hard, ambient shade Corners and sky. Graphics built into the processor: shadows Off, Corners. A dedicated card on which the voxel passes
  take over 13 ms a frame for some 8 s of play has them turned off, and that is remembered for the card (`RayWatch`, `Settings.drop_rays`). What is chosen
  in Options always stays; "Reset to defaults" looks at the card afresh and writes no defaults down any more. Test windows: on, on any machine.
  - Measured on this PC's own Radeon (2 cores), 1280 x 800 at 0.67, ms: flat spawn march 8.0, sun 5.0, sky and ambient pass 6.1 (Corners alone 1.8);
    planet ground march 16.4, sun 12.6, sky and ambient 10.1 (1.8). So sun shadows go too, not only the sky's rays.
  - `options_probe` 16 (7 new). Not tried: a slow dedicated card (there is none here; the rule is checked with made-up times), a Legion Go.
- **Magenta ground after long moves: mended.** Not the GPU's pages, as written below, but ring 0's own part of the pools: `RangeAlloc` gave out size classes,
  each with a free list, never split or joined. On other ground other sizes are asked for, and the voxel pool ran full with about half of it in use. Each long
  jump missed some 100 bricks more, and they stayed magenta. Now the smallest free range that fits is split, and freed ones join their neighbours.
  - `--shadow`'s places back and forth, 12 jumps: 870 bricks missed before, 0 now; the pool peaked at 80%, 87% in one probe run
    of four, so the flat world's voxel pool is as large as the planet's now (24 -> 35 MB). `planet_pool_probe -- --jumps` (new) is
    the same headless: 198 missed before, 0 now. Slowest update as before (3-5 ms alone). The planet's pools at seven places are at most 66% full (73 before).
- **Dug holes: the first frame has 3-8% of the old picture (24-33% before), 2-6% after five** (`ambient-hole`; the target was 3%). Reactive is not enough for
  FSR2: it keeps old colours that are like the new ones around. For 8 frames after an edit a new surface's motion points out of the picture, and
  FSR2 finds no frames before. Not when only the camera moves (it made walking in a cave a little rougher, 0.67 to 0.73 of 255).
  Something dug away with the sky behind it does not ghost (0%; now checked). Tried and dropped: 4 or 8 rays at once for a new face, no better, 0.15 ms more over `--fly`.
- **The steep view's movement (0.62-0.64 of 255 a frame, agreed on: 0.5) is not the rays:** with averages all but frozen it is the same (0.63). FSR2 moves edges, 0.53 without
  any shade, and shade gives them more contrast: for the picture's detail it moves as little as without (2.8% of it, both). `ambient-walk` compares that now where
  0.5 is passed.
- **The planet's slower runs were another program on the graphics card,** as far as can be told: 20 runs in a row the same to 1%, with old and new library and freshly compiled
  shaders. The slow ones all had the same 0.24 ms more in some passes, and the card was 14% busy before they started; a small GPU program
  run beside the pass on purpose does the like. (Three of them also had the step counter since removed.) Look at `utilization.gpu` before timing; `ambient-time` prints how the frames spread.
- **Put right: `ambient-sky`'s "at most 0.050" below was a lucky sample.** The check has 20 s a place and went from the top of the picture down, so what it saw hung on how
  fast the PC was; the flat world's steep view read 0.052-0.068 in other runs. It takes points all over the picture now: 0.028 on average flat, 0.042 on the planet
  (the gate, 0.05), single places at most 0.050, steep 0.046. One place alone may have 0.065. The sky pass is not changed.
- Checked with all of it: `--shadow` check 13, still 2, soft 6, pieces 5, ambient-same 12 and 12 (to the byte), ambient-sky 9 and 9, ambient-walk 12 and 8, ambient-hole 2 and 3,
  ambient-ghost 4, planet check 10; `--fall` 7, `--water` 24, `--flood` 8, planet fall 5, water 8, cross 2; `gpu_ring_probe` 56 and the headless probes of rings, edits, islands,
  water and the planet. `--fly`: GPU frame 1.84 ms, no frame over 17.5 ms.
- The ambient colours stay: the flat world's is the colour of the sky it draws (0.62 : 0.76 : 1, drawn 0.59 : 0.76 : 1).

## 2026-12-23: Ambient light, step 3: caves, overhangs and pits get dark (`ambient_shade`: Corners and sky)

Plan: [Handoff-Lighting.md](Handoff-Lighting.md). Both worlds, loose pieces too. **The default, and what sees no sky
keeps 15% of its ambient light (`VoxelRenderer.sky_floor`): the user's choices (2026-12-23).** Since 2026-12-24 it keeps none: `cave_dark`, above.

- **How:** `voxel_sky.glsl`, before the ambient pass, at half the width and height. A ray from one pixel of each 2 x 2 into the half dome over its
  face, through the rings and loose pieces to its end (`light_ray.glslinc`, the sun pass's own rays, shared). Averaged over up to 48 rays, here
  and not by FSR2, for each face by itself: `surface.glslinc` numbers faces by their very plane, `was_there.glslinc` asks last frame's depth.
  Then smoothed over the face, the wider the fewer rays it has.
- **What it costs is its longest rays.** One still without an answer after 64 steps is not counted: as exact as with 256, a third cheaper.
  Counted as open sky it made valleys 0.1 too light and let light into sealed hollows. A face with 8 rays gets one every other frame.
  Tried and dropped: going on in coarser rings (no faster), shorter rays (valleys too light), 96-ray averages (no better).
- **Digging:** `VoxelRings` tells the renderer what was dug or built (`take_changed`); within 30 m of it averages start nearly afresh.
- `--shadow` parts (`ambient_tests.gd`), corner shade off:
  - `ambient-sky`, against 256 exact CPU rays a point, 97-327 points a place, 10 places: **off by 0.006 (a cave) to 0.050 on average**, no lean
    (-0.004 to +0.024). Beyond 8 m on rough ground 0.05-0.07: a voxel is 2-3 pixels there, and a ray serves four.
  - A sealed room and three hollows deep in the planet see no sky, not one pixel over 0.02. Flat ground beside the room 0.976 (exact 0.975). A hole
    in the roof gives half its light after 4-5 frames.
  - `ambient-pieces`: under a loose block off by 0.006. 32 blocks about: 0.05 ms more.
  - `ambient-walk`: on voxels' faces the picture walking is within 0.3-1.3 of 255 of the one standing (0.1-1.1 without). Standing still, it moves by
    0.09-0.37 a frame; **steep 0.64-0.67, over the 0.5 agreed on, as it is without any of this (0.52-0.54).**
  - `ambient-hole`: a dug hole's first frame has 24-33% of the old picture (13-26 without), 4-9% after five frames.
- GPU time, uncapped, RTX 3070 Ti: **sky and ambient pass together 0.18-0.38 ms flat (agreed on: 0.4), 0.35-0.53 on the planet (0.7)**. Over `--fly`
  0.19 and 0.04 ms; the whole GPU frame 1.66-1.72 ms (1.44 with Corners), no frame over 17.5 ms.
- On the planet a whole run is now and then slower at some places (corner: sun 1.07 for 0.84, sky 0.70 for 0.44 ms), with the sun shader
  from before this too. (2026-12-24, above: another program on the card.)
- With it as the default: `--fall` 7, `--water` 24 (its pond from 700 m is looked at with Corners: the dry hollow is darker with sky shade, nearer to
  the water's colour), `--flood` 8, planet fall 5 and water 8. The `--shadow` checks run with Corners: rays are never still to the byte.
- Found on the way: 16-bit floats round down at each step of a long average and sank it by 0.023 in some hundred frames; it has 32 bits. A counter in
  the shared ray took the planet's sun pass 40% longer; only the sky pass has it (`RAY_LOST`).

## 2026-12-23: Dug holes no longer show the old ground under FSR2

- **Why they did:** FSR2 looks for newly seen ground in a last frame's depth that it works out from this frame's depth and motion (AMD's README).
  Ground that is dug away does not move, so it found nothing and went on averaging the old ground in.
- **Now** the renderer keeps last frame's own depth (`img_prev_depth_`), and `voxel_composite.glsl` gives a surface that is not in it to FSR2 as
  reactive (0.9, AMD's most) for that one frame. Compared with the depths of 3 x 3 pixels there, so jitter, slopes and edges do not count.
  Only with FSR2. Forgetting FSR2's whole picture on that frame did no better: no pixel that matters is missed.
- Of the old picture, a 1 m ball of stone dug from 4 m, camera still, after 1, 5, 10 and 20 frames (`--shadow --part=ambient-ghost`):

  | | Without | With |
  |---|---|---|
  | Flat, spawn | 26 13 10 6% | 12 2 2 1% |
  | Flat, steep | 55 35 27 19% | 28 7 6 5% |
  | Planet, steep | 20 11 9 6% | 14 4 3 2% |
  | Planet, ground | 16 8 6 4% | 11 4 3 2% |

  The measure is fair: right after a cut, with no old frames at all, it says 0-2%. What is left of the first frame is FSR2's own.
- Nothing else moves more (still, with the water running, walking: all within 0.03 of 255 or 2%). GPU time: the composite takes 0.003-0.007 ms more
  (0.015-0.023 before). Without FSR2 the picture is the one before, to the byte.
- `--fall` 7, `--water` 24, planet fall 5 and water 8, `--part=soft` 6; `--fly` GPU frame 1.39 ms, no frame over 17.5.
- A hole through which the sky is seen: no ghost (checked 2026-12-24).

## 2026-12-23: Ambient light, step 2: corner shade (setting `ambient_shade`: Off, Corners)

Plan: [Handoff-Lighting.md](Handoff-Lighting.md). Both worlds. **Corners is the default, at 50%: the user's choice (2026-12-23).**

- Each corner of a voxel's face is shared by four cells in front of it; the more of them are solid, the darker the ambient light there, evenly
  in between (`voxel_ambient.glsl`, `ring_cells.glslinc`). The darkest corner loses half (`VoxelRenderer.corner_dark`, 0.5). Sunlight is not
  touched. Edges and steps show; caves are as bright as before (step 3).
- It fades out between 4 and 1.5 pixels to a 5 cm voxel (about 6.5 to 17 m at 1280 x 800 in full, 4.4 to 12 m at 0.67), by distance alone:
  by each ring's own voxels it came back in a band where a ring starts.
- A loose piece's faces look at the piece's own voxels, not at the ground beside it, nor the ground at the piece.
- Debug view "Ambient": the share of the ambient light left, white all of it.
- New parts of `--shadow` (`ambient_tests.gd`):
  - `ambient-corners`: at 10 places the shade is what the CPU's voxels say at 99.8-100% of 296-1443 points (within 0.03). A lump is the same in the
    world and as a piece (0 of 1,024,000 pixels apart flat, 484 planet). From places with nothing near, the picture is the one without it, to the byte.
  - `ambient-steady`: a still picture moves as before (0.07-0.52 of 255 a frame with it, 0.07-0.54 without); walking, the picture is no further
    from the settled one, for the detail it has.
  - `ambient-hole`: without FSR2 a hole and its shade are whole in the first frame, to the byte.
  - `ambient-shots`: open ground, a pit, an overhang, a cave.
- (Mended the same day, above.) **FSR2 keeps a dug hole's old picture longer than written down below (97% new in the first frame; how that was measured is not known).** The same
  1 m ball dug from 4 m, camera still, corner shade off: 14-57% of the old picture shows in the first frame, 6-27% after ten, 4-18%
  after 20. Corner shade adds up to 5 points in the first frame and 1-2 after 20.
- GPU time, uncapped, RTX 3070 Ti, other chats' headless probes at times: **the pass 0.031-0.079 ms near the ground in the flat world, 0.047-0.073
  on the planet** (target 0.1), 0.010 from high up. March and sun pass unchanged. `--fly` with it: 0.018 ms mean, GPU frame 1.44 (1.42 without), no
  frame over 17.5 ms.
- `options_probe` 8 fails when the user's own settings have a frame limit (they did; 60): the probe reads them. Nothing of this step.

## 2026-12-23: Ambient light, step 1: a pass that knows the ambient part (off; nothing looks different)

Plan: [Handoff-Lighting.md](Handoff-Lighting.md). Nothing is darker yet, and no setting leads here.

- New `voxel_ambient.glsl`, after the march and the loose pieces and before the sun pass: it works out the fog again from the depth,
  and what is left of the colour is the ambient part. **The marches and the objects pass are not changed.** (Handing the fog over in the
  sun image's alpha, the handoff's idea, made the flat march 0.002-0.007 ms slower in every pair of runs.)
- With shadows Off, the pass has the sun's part kept apart as well, and adds it itself.
- `VoxelRenderer.ambient_share` (tests only): below 0, the default, the pass does not run; 0 to 1 is the share of the ambient light left.
- New parts of `--shadow`, both worlds, a loose piece in every picture (`tools/shots/ambient_tests.gd`):
  - `ambient-same`: with the pass off, the picture is the build before's **to the byte**: 12 views, shadows Off and Hard.
  - `ambient-apart`: with all the light left, to the byte the picture without the pass (at most 1 of 255 with shadows Off: 16-bit floats
    rounded twice). With none left, the picture of a world with a black sky, at most 1 of 255 apart. 36 checks in each world.
  - These wait until three pictures are the same: just after a jump some ground is still on its way, though the scene says it is settled.
- GPU time, uncapped, RTX 3070 Ti, other chats' headless probes running at times: the pass 0.008-0.017 ms when on (`ambient_gpu_ms`), nothing
  when off. March 0.29-0.81 flat, 0.49-1.03 planet, the same with it on or off. `--fly`: march 0.689, sun 0.296, GPU frame 1.45 ms (1.46
  before), no frame over 17.5 ms (worst 6.9). `--shadow` pieces 5 and 2.
- Seen on the way, in the build before too: after the 1.2 km jump from `--shadow`'s valley to its steep place, some ground came out magenta
  (mended 2026-12-24, above: ring 0's voxel pool, not the GPU's pages).

## 2026-12-23: Big pieces break when they land hard (breaking on impact, steps 2 and 3)

Plan and the falls it was measured on: [BreakPlan.md](BreakPlan.md). On in both worlds (`VoxelPhysics.breaking`).

- **What breaks:** a piece of 0.2 M voxels or more (a 3 m cube) that one physics step stops by 5 m/s' worth or more (a fall of about 1.3 m,
  a toppling tower). Into 6 rough chunks at 5 m/s, 16 at 10, 24 from 14 on, smaller near the hit. A chunk of 1 M voxels or more
  (a 5 m cube) breaks once more. Smaller pieces and softer landings stay whole.
- **No wait at the hit:** from 4 m/s on the fragments, their hulls and their grids on the GPU are made while the piece falls (one worker,
  60-170 ms for big ones; again when it gets half as fast again). They take its place in the frame of the hit, 0.02-0.1 ms on the main
  thread (0.6 for a hollow one, whose fragments keep their boxes).
- They keep half the speed and spin their part had, and up to 6 m/s outwards: without that, a block landing square on a level floor only cracked
  and stood there.
- **Whole instead:** no room under the 32 bodies (a break never pushes another piece out), no room on the GPU, or not ready within
  0.25 s of the hit. F1 counts those without room.
- The GPU's pool for loose pieces is 48 MB (was 16): a big piece and its fragments are in it together. A painted 45 m tower takes 11 MB, and
  did not break until then.
- `break_probe` (new parts `drop`, `topple`): 4.4 m/s whole, 5.7 breaks; the caps, a renderer without room or that never answers; **every
  voxel in the bodies in every frame, and in the world once written back**.
- `--fall --big`: both towers break, and every fragment is in the picture in every frame (71,000 and 55,000 looks). The 10 m cube, which
  falls 1 m in its pit, stays whole.
- A hull's contacts were not always all Jolt finds in step 1: near touches (a gap of 2 cm) up to 3 mm past the margin were left out, for Jolt's
  hulls stand out of their own faces a little. The margin is their skin now; the same in 1,900 poses.
- **Frame times, `--fall --big` with the pieces breaking** (RTX 3070 Ti, uncapped, sun shadows on), quiet machine, four runs of each tower and three of the cube, two each of
  them with corner shade at its default 50%: 30 m tower worst frame 6.3-6.9 ms (limit 20), 45 m tower 6.7-6.9 (33), 10 m cube 7.0-7.2
  (20; it lands whole); means 1.9-2.1. Physics step 99% under 0.85 ms, worst 2.4. No run had a frame over its limit: the single frames
  of 20-190 ms seen before were in runs beside another project's tests (up to 16 Godots).
- The planet: `big` (the ball's voxels all through the switch), `fall`, `bodies`, `save` and `load`, also `--waiting`.
- Known limits: what it lands on is not damaged, and there is no dust (V8). Square on a level floor from 5 m the sides come off
  and the middle stands. Two big pieces falling at once share the 32 bodies.

## 2026-12-23: A loose piece can be split into rough chunks (breaking on impact, step 1; off in the game)

Plan and measurements: [BreakPlan.md](BreakPlan.md). Nothing breaks in play yet: that is step 2.

- `core/body_break` splits a loose piece's bricks: each voxel to the nearest of some seeds (denser near the hit), faces strayed by up to 3
  voxels of smooth noise; what does not hang together becomes a fragment of its own, and bits under a 1 m cube go with the neighbour they
  touch most. `break_probe` (34 checks: natural blocks to 6 x 45 x 6 m, a hollow box, a plate, a comb, two blocks on a neck): **every
  voxel in exactly one fragment with its value**, each fragment in one piece, weight and middle exact.
- On one worker, best of 3 on a busy machine: 10 m cube into 8 or 24, 68-116 ms; 45 m tower into 24, 89 ms; 3 m cube 7 ms.
- **Fragments collide as their convex hull** (those that fill 70% of it; others keep their boxes), with the voxels' exact mass. With 5 cm
  boxes, stairs on both sides of every break, a step took 65-1,157 ms.
- `core/compound_collide` finds a hull's contacts with the ground 10-25 times faster than Jolt (boxes wholly outside one of its faces are left
  out), the same contacts at every look (`impact_probe --break`). A 10 m cube broken into 16, quiet machine: physics step mean 0.4 ms, 99%
  under 1.0, worst 0.9-8.1.
- New `impact_probe`: how hard pieces land (BreakPlan.md has the table).
- Planet saves have a new part, how often each falling piece was broken off a bigger one; older saves are read.
- Every other headless probe passes (`edit_index_probe` 3, a timing, failed once with five probes at once; 0.02 ms alone).

## 2026-12-23: Sun shadows, step 4: Soft; and FSR2 averages again

Plan: [Handoff-SunShadows.md](Handoff-SunShadows.md). `sun_shadows` is Off, Hard (the default) or Soft, in both worlds.

- **Soft:** each pixel's one ray goes to another point of the sun's disc (0.27 degrees) every frame, by blue noise
  (`tools/blue_noise.py`), and FSR2 averages them. An edge is ~1 cm wide a metre from what casts it, so on the ground's own voxels it
  looks as Hard; long shadows of built things show it. Without FSR2 it is Hard, to the byte.
- `--shadow --part=soft`: an edge is as light as the share of the sun's disc seen from it, within 0.046 on average (hard 0.200) and
  -0.001 all told; a still picture is as still as with Hard.
- GPU time, uncapped, RTX 3070 Ti, quiet: over `--fly` 0.299 ms with Hard and with Soft (GPU frame 1.46 and 1.45, Off 1.16; no frame over
  6 ms). Standing, Soft is 0.00-0.03 ms more than Hard; the planet's ground 0.53 ms at 45 degrees and 1.06 at 16.
- **Two faults found on the way, in every picture of the game under Godot 4.8:**
  - 4.8 put 16 bytes more into the scene data our shaders read. The fog, the jitter and all of last frame's camera were misread: false
    motion vectors, and hardly any haze in the flat world. **With it right the haze is back as the setting "Normal" was made.**
    New `scene_data_probe` holds our copy against the engine's own source: run it after every Godot update.
  - The voxels were written with alpha 1, which Godot gives FSR2 as "do not use the frames before". It averaged nothing.
  - A still picture changed by 9.4 (steep), 5.6 (from above) and 10.6 (mountain) of 255 a frame, now by 0.5, 0.2 and 0.3.
  - A new 1 m hole is 97% its final picture in its first frame; falling pieces leave no trail in the pictures.
- `water_pass` 11 waits 60 frames for the water to be gone (FSR2 keeps it for some 20) and looks without haze: 24. `--flood` 8, `--fall` 7,
  planet water 8, fall 5; all of `--shadow`.
- Pictures and look comparisons from before this under 4.8 were taken without haze and without averaging.

## 2026-12-23: Pieces up to 16.8 M voxels and 51 m fall (big pieces, step 5)

Details: [Handoff-BigPieces.md](Handoff-BigPieces.md). `IslandLimits` are 2^24 voxels and 1,024 long (was 262,144 and 256), raised in
three stages with the probes run at each. A piece past them still hangs, and F1 says so.

- Natural ground cut out, dropped and written back (`big_piece_probe`): **not a voxel fewer**, across a compaction while it falls
  (the 45 m tower turns by 0.05 degrees as it settles: at most 101 more, of 13 M).
  Worker times:

  | Piece | Voxels | Found | Write back at 80 degrees | Out of the world to falling |
  |---|---|---|---|---|
  | 5 m cube | 0.99 M | 48 ms | 21 ms | 16 ms |
  | 8 m cube | 4.5 M | 115 ms | 68 ms | 36 ms |
  | 10 m cube | 8.9 M | 108 ms | 116 ms (the handoff's 982) | 0.07 s |
  | 6 x 30 x 6 m | 8.9 M | 99 ms | 129 ms (1,254) | 0.05 s |
  | 6 x 45 x 6 m | 13.2 M | 94 ms | 135 ms (2,366) | 0.38 s |

- **In the window, every frame from the cut to the write-back** (new `--fall --big`; RTX 3070 Ti, uncapped, sun shadows on, nothing else
  running): 10 m cube worst 7.4 ms, 30 m tower toppling 9.5, 45 m tower toppling 5.4; means 1.8-1.9. The towers are in the
  picture in every frame. The gate was 20 and 33 ms.
- What it took:
  - Writing back walks the piece's bricks, not every voxel of its turned box, for the very same op. It has a worker of its own, so it does
    not hold up new pieces' shapes.
  - A settled piece stays drawn and solid until the ground that replaces it is in the picture and has its collision (a second at most);
    it blinked for some frames before. A loosened one is drawn as a body from the very frame the ground lets go of it, and
    starts to fall once the whole cut is through.
  - The ground's collision around a piece that is gone is dropped 0.5 ms a frame (was 15 ms in one).
  - A cut that leaves more than 16 pieces takes the next ones when there is room under the 32-body cap: 40 at once all fall.
  - The planet: a piece cut or settled while the next area is prepared is worked out for its grid on a worker (100 ms on the main thread
    before), later edits wait their turn, and the switch waits for it. A 12 m ball (7.2 M voxels) falls through a switch
    whole; slowest frame 12-23 ms, as a switch without it (`--planet-shots --part=big`).
  - Planet saves hold falling pieces as their bricks (older saves are read). A piece that waits for room in the GPU's pool is saved as
    cut loose, and falls after loading (`--part=save --waiting`).
- Step 4's single long physics steps (25-240 ms) were other programs: on a quiet machine the 45 m tower's worst is 1.9 ms, but for
  6.5 at the first step when it is dropped tilted; the 10 m cube's 3.3.
- **What was too big to fall before now does.** `--shadow`'s pillar stood on a slab of 18 x 18 m in mid-air, which fell with it: it has a post now.
- Checks: `big_piece_probe` 93, `island_probe` 7 (its slab is 18 M voxels now, and a 52 m bar), `body_probe` 11; every other headless probe;
  `gpu_gen` 12, `gpu_ring` 56, `gpu_caps` 9; `--fall` 7, `--pieces` 2; `--shadow` check 13 and pieces 5, on the planet 10 and 2;
  `--planet-shots` cross 2, keep 3, map 3, fall 5, bodies 6, big 1, spring 3, save 3 and load 8. With the CPU busy `water_bench_probe` 3
  and 9 and `edit_probe` 3 (timings) fail now and then, in main too.
- Known:
  - ~~A piece lands whole however hard it falls~~ (it breaks since, see above). A tower on a neck one voxel wide still stands.
  - The log's compacted head holds 8.4 M uints, about four 45 m towers lying at a slant. Past that a compaction fails, and
    new pieces that find no room stay in the ground, counted on F1.
  - Pieces refused for lack of room in the log, or still being looked for (0.1 s after the cut), are saved as ground: loaded, they hang
    until they are dug at.
  - A long thin piece at a slant takes up to 130 MB for a moment while it is found (a bit per voxel of its box).

## 2026-12-23: Water placed by hand (F)

- F makes a ball of water as big as the dig size, standing on the ground aimed at (planet: within 60 m; flat world too). It is
  finite water: it falls, spreads and ponds. Walls and roofs clip it: only columns joined to the aimed point get any.
- 8 m at most (2,080 m^3). That one, on the planet with other programs running: 10 ms at the press, frames 16.7 ms median, 21.4 p99,
  32.4 max; water ticks up to 348 ms on the worker, so so much water moves slowly.
- Limits: poured on open flat ground it spreads to a film and dries up, as all finite water; none is made inside the sea.
- `water_probe` 120, `--planet-shots --part=spring` 3 (the key press itself is not driven by a test).

## 2026-12-22: Big pieces fall at a small cost, on their exact boxes (big pieces, step 4)

Details: [Handoff-BigPieces.md](Handoff-BigPieces.md). The limits are still as they were: nothing bigger falls yet.

- Measured before changing anything, with pieces of the generated ground dropped standing, on their heads and tilted, on gentle
  ground and on a cliff (new `piece_boxes_probe`). On gentle, level spots all was cheap. The 45 m tower, falling over, took 7-15 ms
  in a usual step, and a 10 m cube rolling down the cliff 5-12 ms.
- **Not because of the pieces' boxes.** At the same poses the tower's contacts took 16 ms to find with 3,797 boxes, with 174 (20 cm
  cells) and with 30,139. Jolt takes every ground box inside a piece's upright bounds: for a slanted tower, the hillside.
- `core/compound_collide` takes the ground boxes that meet the piece's turned box. The contacts are exactly Jolt's own (the same
  pairs, as deep, at every pose compared). So there are **no coarser collision cells**: pieces keep their 5 cm boxes.

  | Piece | Boxes | Finding contacts, before | Now | A usual step now | 99 of 100 steps under |
  |---|---|---|---|---|---|
  | 3 x 5 x 3 m | 790-2,394 | 0.1-0.3 ms | 0.01 | 0.02 ms | 1.1 ms |
  | 5 m cube | 2,479-6,293 | 0.1-0.9 | 0.00-0.23 | 0.01-0.13 | 2.1 |
  | 8 m cube | 6,990-15,166 | 0.1-5.2 | 0.01-0.60 | 0.01-0.24 | 1.8 |
  | 10 m cube | 11,118-25,348 | 0.4-9.6 | 0.01-2.4 | 0.02-0.62 | 2.6 |
  | 6 x 30 x 6 m | 3,777-10,717 | 1.7-3.5 | 0.01-0.03 | 0.03-0.05 | 3.0 |
  | 6 x 45 x 6 m | 3,797-10,756 | 3.6-17 | 0.02-0.08 | 0.03-0.10 | 1.2 (one run 10.6) |

  Medians over a fall, the range over the six ways. Other programs were running (most during the tower's): single steps of 25 to 240 ms
  in its runs come and go with the load (step 5: they were the load).
- All of them come to rest, none in the ground by a layer of voxels (at most 520 voxels of 9 million), and no step was without room for
  a contact; F1 says so if one ever is. A 5 m and a 10 m cube falling in a slot 5 cm wider than they are, and a pile of 16: the same.
- `body_probe` 11, `debris_probe` 4, `island_probe` 6, `player_probe` 8, `jolt_probe` 3, `big_piece_probe` 63, `water_ring_probe` 18 and
  `sim_probe` 12; `--fall` 7, `--planet-shots` parts fall 5, bodies 6. With the CPU over 90% busy `water_ring_probe` fails now and then
  (2, 4, 5, 14, 15 or 17), in main as here, and passes otherwise.

## 2026-12-22: Loose pieces are bricks, and never missing from the picture (big pieces, step 3)

Details: [Handoff-BigPieces.md](Handoff-BigPieces.md). The limits are still as they were: nothing bigger falls yet.

- A piece's voxels are stored by 16^3 brick (`core/body_grid.h`), the same for physics and the GPU: a brick of one value is one
  record, others are bits and 4-bit palette indices. The objects pass crosses empty bricks in one step
  (`shaders/object_grid.glslinc`). MB in its 16.8 MB pool, before (the handoff's count) and now:

  | Piece | Before | Now |
  |---|---|---|
  | 3 x 5 x 3 m | 1.4 | 0.14 |
  | 5 m cube | 4.0 | 0.43 |
  | 8 m cube | 17.2 | 0.84 |
  | 10 m cube | 34.2 | 1.57 |
  | 6 x 30 x 6 m | 34.6 | 0.98 |
  | 6 x 45 x 6 m | 51.9 | 1.29 |

- **A piece is cut out of the world only once its grid is on the GPU**, sent at most 4 MB a frame. If the world changes under
  it meanwhile it is looked at again. With the pool full it waits in the world and falls by itself once there is room; one
  bigger than the pool hangs; F1 says both. A renderer that never answers holds it for 120 updates, no longer. On the planet
  the renderer of the next area is sent the pieces before the switch.
- Drawn, a 3 m and a 10 m block of ground as loose pieces look exactly as they did in the world: 0.00% of the pixels differ in
  normals, depth and albedo (new `--fall --pieces`).
- Objects pass, RTX 3070 Ti, uncapped, one piece: median 0.018-0.035 ms for all sizes to 6 x 45 x 6 m, filling the view or at
  three times the distance (no other Godot running).
- Planet saves are unchanged on disk: a falling piece is written in the old form and read back into bricks.
- `big_piece_probe` 63 (new part `drawn`: held, dug at while held, pool full, too big for it, no answer, leaving the world; and
  each piece saved and read back), `--fall` 7 (the tower's top is in every frame while it waits and as it comes loose), `--fall
  --pieces` 2, `--planet-shots` parts fall 5, bodies 6, save 3 and load 8, cross 2, map 3, keep 3. Every other probe passes;
  `edit_probe` 3 (6.7 ms, limit 6) and `water_bench_probe` 3 (128 ms, limit 100) failed with four probes at once and passed alone.
- Known: a piece still waiting for room in the pool when the planet is saved is saved as ground, and hangs after loading
  until it is dug at.

## 2026-12-22: Sun shadows, step 3: loose pieces and the planet cast and receive

Plan: [Handoff-SunShadows.md](Handoff-SunShadows.md). The setting `sun_shadows` (Off, Hard) works in both worlds; the planet has
the options menu now too (Esc).

- The planet's pass walks the march's own text (`planet_walk.glslinc`), from the exact grid face that was hit. Every sun ray also walks
  the loose pieces' voxels, and a piece's pixels send rays as the ground's do.
- **A fault in the planet's march, there before the shadows:** about one ray in 10,000 went past the ground's first voxels, one cell beside
  themselves. It showed as dark specks once there were shadows. The GPU's `sin` and `atan` are good to ~1e-7 whatever the angle: 0.005
  voxels at 10 m, several mm of way for a ray slow along that axis. Small angles are worked out as series now (`planet_ray.glslinc`).
- `--shadow` checks (flat, and `planet_shadow_pass.gd`: open and steep ground, two areas' border, a cube edge, a cube corner; 45 and 16
  degrees): all sampled ring 0 points as the exact ray says, 5028 flat and 6600 planet. New `--part=specks`: every lone dark or lone lit
  pixel against the exact ray; at most 1 wrong in a view (it was up to 53). Turned pieces' shadows where geometry says; a lump looks the
  same in the world and as a piece (flat 0 pixels apart, planet 92-132 of 1,024,000); a cut pillar's shadow is in every frame and
  falls with it. `--fall` 7, `--planet-shots --part=fall` 5, `options_probe` 9.
- GPU time, uncapped, RTX 3070 Ti, quiet: flat `--fly` 0.27-0.29 ms mean, p99 0.53-0.61, GPU frame 1.39-1.44 ms with Hard and 1.12-1.15
  with Off, no frame over 7 ms. One loose piece in view +0.01 ms, 8 +0.06, 32 +0.24.
- Planet, the pass alone (gate 0.7 ms on the ground; **over it with a low sun**):

  | View | Sun 45 | Sun 16 |
  |---|---|---|
  | Ground | 0.51 ms | 1.00 |
  | Far, from 30 m | 0.54 | 0.97 |
  | Areas' border | 0.59 | 0.93 |
  | Steep | 0.55 | 0.83 |
  | Cube edge | 0.73 | 0.53 |
  | Cube corner | 0.81 | 1.21 |

- Half resolution was tried for that (R19). One ray per 2x2 pixels: 0.67 ms on the ground at 16 degrees, but 2-8% of the sun-facing pixels
  wrong and 7 of the 10 exact-ray checks failed. With a ray more wherever a block covers several faces: right, and slower than full
  resolution at 16 degrees (1.14 ms). Not used.
- One planet timing run read 2-4 ms for the pass; no run since has, with the same shader. Not explained.
- Limits: Godot meshes neither cast nor receive; planet land past the rings (the far map) neither; water glints, foam and caustics keep the
  full sun; under an overhang it is as bright as in open shade (V5 and V10 are next for that).

## 2026-12-22: Sun shadows, step 2: the flat world's terrain casts and receives

Plan: [Handoff-SunShadows.md](Handoff-SunShadows.md). Setting `sun_shadows`: Off or Hard (the default), in the
options menu of the flat world.

- From each pixel with a sun part `voxel_shadow.glsl` walks the rings towards the sun, from the empty cell in front of
  the face at the hit's own ring level. No shadow map, bias or distance limit. The walk is the march's own text
  (`rings_walk.glslinc`). Debug view "Shadow": white sun, red shadow, blue facing away, grey a loose piece.
- New `--shadow` pass (`tools/shots/shadow_pass.gd`). At 45 and 16 degrees: 5027 of 5028 ring 0 points as the exact
  CPU ray says; a tower's shadow where geometry says (13326 of 13326 points); a pit dark in the first frame that shows
  it; sunlit pixels as with Off (0 of 900971 apart). While the rings move 32 of 2592 looks at known points changed
  (1.2%; a point is met again within 12 mm, so shadow edges are the likely cause, not confirmed). `--fall` 5/5, planet
  `--sun` 6/6.
- GPU time, uncapped, RTX 3070 Ti, no editor open. The pass over `--fly` (two runs): mean 0.28-0.29 ms, p99 0.62-0.64,
  max 1.75-2.86 (gate: mean 0.35). Standing: 0.13-0.39 ms, a steep slope with the sun at 16 degrees 0.50. The GPU frame
  1.41-1.44 ms with Hard, 1.11-1.17 with Off; no frame of either over 17.5 ms (worst 10.4). March: the same with Off and Hard.
- Limits: Godot meshes neither cast nor receive; water glints, foam and caustics keep the
  full sun; under an overhang it is as bright as in open shade (no ambient occlusion yet).

## 2026-12-22: Water touches the voxels in steep dug pits too

From the user's screenshot and save: the first version (below) left slots in steep walls dry and blue panes in the
water. The filled voxels have their own word a column now and run down to the ground or to the water under
them; other water under the sea's surface has no sides drawn; shallow sea over dark soil has some colour.
On that save 605 dry voxels in sight became 76 (67 of them the ocean's own edge). `water_probe` 108, planet
water 8, flat water 24, flood 8 (4.10 ms worst frame). Also gone: two warnings from `planet_saver.gd`.
WaterPlan section 23b.

## 2026-12-22: Water touches the voxels
- Water is drawn into every open voxel it touches along a bank and down to a rough floor: no more dry gaps
  up to 15 cm wide beside its 20 cm columns, on the planet and in the flat world. The flow is unchanged.
- In dug ground by the sea the water also follows the waves: under ledges at a trough, up slopes and over low
  walls at a crest, no surf at a dug mouth (`Docs/WaterPlan.md` 23c).
- No white surf squares along a channel dug in from the sea.
- `--flood` 8/8 on a quiet machine, before and after: the earlier 7/8 runs were other programs' load.
Details: [WaterPlan.md](WaterPlan.md) section 23.

## 2026-12-22: Loose pieces on the planet's far map

[PlanetPlan.md](PlanetPlan.md) section 21. A piece cut loose leaves the far map, one set down is on it (before, a tower that
had been felled still stood there from afar); in loaded saves too. `planet_map_probe` 7/7, `--planet-shots --part=fall` 5/5.
0.1 ms a piece. The map looks at one column every ~3 m: most small pieces fall between.

## 2026-12-22: The planet is saved

Details: [PlanetPlan.md](PlanetPlan.md) section 20.

- By itself (20 s after a change at the soonest, F8, and at the end), and loaded at the start: edits, water, pieces still
  falling, the player. The save before is kept; a damaged one falls back to it. Shift + F9 twice: a new planet.
- New `planet_save_probe` 8/8; `--planet-shots --part=save` 3/3 then `--part=load` 8/8, and 3/3, 6/6 when killed after a save.
- Fixed, the flat world too: after a jump, water and pieces waited for the ground of a fresh dig until the whole
  simulation region was built (9,151 ms, now 16-23: `sim_probe` 12). Poured water stood as a tower meanwhile.
- Fixed: a switch of area lost ~3% of a small pond. The renderer leaked a shader and a pipeline.
- Still busy-machine checks, in main as here: `edit_probe` 3 (one of two runs in each), `sim_probe` 10 (6.0-8.0 ms side by
  side in both, limit 6). `water_ring_probe` 2 failed once (its pour fell into a running tick), then passed 3 of 3.
- Other programs were running: the times are for scale.

## 2026-12-22: Sun shadows, step 1: the sun's part apart

Plan: [Handoff-SunShadows.md](Handoff-SunShadows.md). No shadows yet, and nothing looks different.

- `VoxelRenderer.sun_shadows` = 1: the marches (flat and planet) and the objects pass write colour without the
  direct sun and the sun's part into its own image; a new pass (`voxel_shadow.glsl`) adds it, before the water.
  0, the default: as before. No setting leads there until the pass walks rays. The debug views never split.
- New `--sun` pass (`tools/shots/sun_pass.gd`, both scenes) and `VoxelWater.hold_clock` (tests: the sea stands
  still, so two pictures can be compared to the byte).
- Picture, 9 views, bilinear, the sea held: split against not at most 1 of 255 apart (0.4-2.0% of the pixels:
  16-bit floats rounded twice). Off against the build before: at most 2 pixels of a million apart, by 1 (the
  planet's loose piece aside: it does not hang in the same place in every run).
- GPU time, uncapped, no other window, builds in turn, two rounds of medians: planet march unchanged (0.54-1.12 ms,
  +-0.003); flat march 0.002-0.013 ms slower (of 0.29-0.66, about 1%, split or not); the objects pass unchanged
  (0.015-0.018); the new pass 0.008-0.012 ms when on (`shadow_gpu_ms`).
- `--fall` 5/5, `--planet-shots --part=fall` 4/4.

## 2026-12-22: One compact edit per loose piece (big pieces, step 2)

Details: [Handoff-BigPieces.md](Handoff-BigPieces.md). The limits are still as they were: nothing bigger falls yet.

- **A piece cut loose is one Delta op, and so is one written back**, with all its values (`core/edit_ops.h`
  `DeltaWriter`, `EditDelta`). Before, each was a box of bits, and settling took one per value, up to 16, the rarer values
  changed into the commonest. A brick of one value takes 6 uints when full and 134 when not.
- Room in the log is counted in uints: 4.2 M (`GEN_PIECE_UINTS`, 16 MB; it was 8). GPU memory for edits: 84 MB, was 76.
  A compaction starts at a quarter of it. What the handoff's pieces take, cut out and written back, in M uints:

  | Piece | Out | Back, square | Back, at 45 degrees | Writing back at 45 (worker) |
  |---|---|---|---|---|
  | 5 m cube | 0.04 | 0.11 | 0.19 | 45 ms |
  | 8 m cube | 0.07 | 0.21 | 0.76 | 120 ms |
  | 10 m cube | 0.16 | 0.39 | 1.38 | 207 ms |
  | 6 x 30 x 6 m | 0.17 | 0.24 | 1.43 | 192 ms |
  | 6 x 45 x 6 m | 0.25 | 0.32 | 2.08 | 294 ms |

  The 45 m tower takes 9.3 MB both ways, over half the room: a second one waits for the compaction after the first.
- A piece's data goes to the GPU at most 4 MB a frame; ops after it, and sectors to generate, wait for it.
- **Saves are version 4. Versions 1 to 3 still load**, their boxes of bits read as Deltas: new `edit_save_probe` 10/10
  on two saves made with the build before (`tools/probes/data/edits_v3.bin`). A build before this one refuses new saves.
- A crumb of a few voxels takes more room than it did (at least 142 uints): 400 digs with 329 crumbs save 333 kB, was 125.
- Probes: `gpu_ring_probe` 56 (pieces of one, 8 and 40 values, one of 6 MB, and a loaded save on the GPU),
  `planet_store_probe` 7, `big_piece_probe` 42, `compaction_probe` 12 (the same bricks as before). A piece carried to another
  area's grid is the same voxel for voxel as the old build made it (800,000 looked at, 40 pieces).
- `player_probe` took over 3 minutes, 177 s of it in its box check, which generated a whole brick for each voxel it compared
  (it was first taken for a freeze in the player's step: there is none). It generates each brick once now, compares every
  voxel rather than every third layer, and takes about 15 s.
- `player_probe` 5 took a walk into a cave for a fall through the ground (1 run in 10: the path shifts with the frames the
  player waits for collision). It now looks for solid voxels in the body, and a new check walks into that cave and
  stands on its floor. In 85 other walks near the start the body was never in the ground.
- `big_piece_probe` 2 failed once on a busy machine: it looked for the small piece's body after it had landed and been
  written back whole. It now catches the body as it comes loose.
- Windowed: `gpu_gen_probe` 12, `--fall` 5, `--planet-shots` parts fall 4 and bodies 6, all pass.
- Other programs were running: the times are for scale.

## 2026-12-22: Loose pieces that cannot fall say so, and none is lost (big pieces, step 1)

Details: [Handoff-BigPieces.md](Handoff-BigPieces.md). The limits are as they were: a solid piece over 3.2 m
across still hangs. Now it is counted.

- F1 (and the planet's text, when there is something to say) names pieces too big to fall, cuts into more than
  16 pieces, pieces with no room in the edit log, pieces solid but not drawn, and voxels lost. Each piece counts once.
- **A piece the edit log has no room for is kept**, a compaction is asked for, and it falls after it. Before, it and the
  rest of its cut hung for good.
- **A body over the 32 cap is no longer deleted when it cannot be written.** It stays where it stopped, drawn and solid
  (it used to leave the physics at once), until there is room. On the planet, pieces written back as an area is left are
  noted for the next rings when the log is full.
- Finding out that a piece is too big takes a second fill with wide limits, on a worker at the lowest priority, after
  the pieces that do fall are handed over. After a 1 m dig: 4.3 ms median, 22 ms at most with the simulation region (32 and
  175 ms without). The main thread takes the finds in under 0.2 ms.
- New `big_piece_probe` (parts `table`, `room`, `cap`): the handoff's six pieces, 0.36 to 13.2 M voxels, are each
  refused once, with their exact voxel count and nothing else changed; a 1 x 2 x 1 m piece lands with every voxel.
- Other programs were running: the times are for scale. `edit_probe` 3 (6 ms a frame) fails now and then on a busy
  machine with and without this; run side by side ten times, main's worst was 4.66 ms and this 4.72.

## 2026-12-22: The planet's edits kept per area

Details: [PlanetPlan.md](PlanetPlan.md) section 19.

- An area gets the edits within its reach only, gathered on a thread, and keeps its log for the next visit.
  Big cut pieces are no longer left out when there are many.
- Fixed, flat world too: once the edit log was compacted, holes seen from afar were filmed over with ground.
- New `planet_store_probe` 6/6, `--planet-shots --part=keep` 3/3; the other parts and probes pass, but for two checks
  that fail now and then on a busy machine, the same without this change (`water_ring_probe` 17, `--part=water` 7).

## 2026-12-22: Walking among loose pieces on the planet

Details: [PlanetPlan.md](PlanetPlan.md) section 18.

- Loose pieces stop the walker; it stands on them, rides them down, is pushed aside by them, and shoves
  light ones. New `--planet-shots --part=bodies` 6/6.
- The ~35 ms frame at area switches: none over 25 ms in 12 quiet runs (24 switches), worst 23.4 ms.

## 2026-12-22: Falling pieces and water on the planet

Details: [PlanetPlan.md](PlanetPlan.md) section 17.

- Pieces cut loose fall toward the planet's centre, come to rest and are voxels again; they go on falling
  through an area switch.
- The sea moves (swells, surf, underwater view); channels dug in from it fill; water poured (B) and
  springs (N) flow and pond; you wade, float and swim (Space up, C down).
- Fixed: a crash when the rings are built anew or at exit (flat world too).
- `--planet-shots` parts fall 4/4, water 8/8, spring 2/2, the earlier parts, 20 probes and the flat
  world's fly/water/fall/flood pass. No quiet timing run.
- Known limit: pieces set down are not on the far map.

## 2026-12-21: Caves on the planet

Details: [PlanetPlan.md](PlanetPlan.md) section 16.

- The flat world's tunnels and chambers, sampled at points in the world: the same caves whichever area
  they are seen from. Inland caves and pits under the sea's level are dry; the sea is only over
  generated sea floor.
- Ring 0's voxel pool is 11 MB larger a renderer on the planet: caves overflowed it (magenta blocks).
- V stands on the ground as it is (fills, holes, cave floors). Old rings are freed on a worker.
- `planet_cave_probe` 4/4, `planet_pool_probe` 1/1, `gpu_gen_probe` 12/12, `--planet-shots` (in parts)
  21/21, flat-world probes pass.
- Open: a ~35 ms frame at some area switches (one run in three, with other programs running).

## 2026-12-21: Edits show on the planet's far map

Details: [PlanetPlan.md](PlanetPlan.md) section 15.

- Digs and fills are seen from orbit: the height map's texels take the top of the edited ground, and only
  the changed parts are uploaded. 0.07 ms for a 20 m ball (not a quiet run).
- New `planet_map_probe` 5/5 (the map against the voxels at mid-face, a cube edge and a corner);
  `--planet-shots` (in parts) 15/15; flat-world probes pass.
- Known limits: the map's colours come from height and slope (a dirt ball looks like grass from orbit);
  edits under a couple of metres seldom show.

## 2026-12-21: Far editing on the planet

Details: [PlanetPlan.md](PlanetPlan.md) section 14.

- Dig and build up to 2 km away on the planet, balls up to 20 m in radius (Ctrl + wheel). The ray now
  follows the planet's curve; a far ray takes ~2 ms, 10 ms at worst (not a quiet run).
- Fills are centred on the surface as in the flat world, and refused where they would bury the walker.
- New `planet_far_probe` 8/8; `--planet-shots` (run in parts) 12/12; gen 18, ring 16, edit 14, far 10,
  island 6, gpu_gen 11, gpu_ring 49 pass.
- Known limits: an area's grid ends ~1.9 km from its centre, so some targets past ~1.5 km are out of
  reach.

## 2026-12-21: Planet areas: every place has one grid

Details: [PlanetPlan.md](PlanetPlan.md) section 13.

- 150 fixed areas (5 x 5 per cube face, ~630 m apart), each with its own grid centred on it; the rings
  switch area out of sight. Cells near you stay square (under 1.5 degrees in any area), and a build
  comes back voxel for voxel whenever you are in its area (checked: 225 of 225 rays, against 5 of 225
  on a neighbouring area's grid). `--planet-shots` 9/9.

## 2026-12-21: The planet's voxel grid is centred under you

Details: [PlanetPlan.md](PlanetPlan.md) section 12.

- The rings sit on a grid centred under the camera (a cube face's grid turned there), re-centred out
  of sight every 500 m: cells near you are square everywhere (under 0.2 degrees at the old corners,
  where they were 60). Before, 31% of the planet was more than 10 degrees off square.
- The GPU generator gets the grid as a quaternion at run time (one planet variant). G is gone.
  `--planet-shots` 8/8; flat-world probes pass.

## 2026-12-21: Planet surface patches follow the sphere

Details: [PlanetPlan.md](PlanetPlan.md) section 10.

- Grass shades, sand, snow, dry land and dirt patches on the planet are picked from the point on the
  sphere, not the face's grid: no diamond patches near cube corners, no jumps at face edges.
- `gpu_gen_probe` compares the planet's GPU generator with the CPU's for the first time: ~1 voxel in
  1500 differs (float32 against double for the sphere point), never drawn twice; allowed up to 0.1%.
- Curved cell walls measured and set aside (+45% march for a modest gain; the corner stays 60/120).

## 2026-12-21: Planet march leaks fixed; G shows the seams

Details: [PlanetPlan.md](PlanetPlan.md) section 9.

- Light dashes along voxel edges, lines through the view and a streak in the sky were rays leaving a
  cell wrongly: the next cell is now worked out from the camera's grid position (not a float32 world
  point 2 km out), edge ties are taken together, a cell never steps back. Same cost.
- G tints voxels past the home face's edge (seams are otherwise invisible). `--planet-closeups` for
  close views. `--planet-shots` 7/7.

## 2026-12-21: Planet seams without a gap; a cheaper march; T jumps to seams

Details: [PlanetPlan.md](PlanetPlan.md) section 8.

- Crossing a cube face: the next face's rings are built out of sight by a second, hidden renderer and
  swapped in once complete; no frame lacks voxels (checked flying and walking). The stalls that made
  were removed: GPU pools made once and reused, every face's generation shaders made at the start,
  a GPU generation budget on the planet.
- The march skips rays that cannot meet a voxel (a sphere over the rings' highest ground): from orbit
  0.47 -> 0.03 ms, 1.5 km up 0.75 -> 0.31 ms, on the ground 1.31 -> ~1.15 ms.
- T / Shift + T jumps between the 12 edges and 8 corners; flying has no collision.
  `--planet-shots` 7/7; flat-world probes all passing.
- The second renderer keeps ~300 MB of GPU pools for the session.

## 2026-12-21: A round planet you can leave for space

Details: [PlanetPlan.md](PlanetPlan.md). Scene `scenes/planet.tscn`.

- A 2 km cubed-sphere planet of 5 cm voxels: from orbit its height map is traced with the sea and an
  atmosphere; near the ground the LOD rings sit on the grid of the cube face under you, drawn by a
  march through curved cells. Fly from the ground to orbit; V walks (gravity toward the core); the
  mouse digs and builds; edits survive the rings being rebuilt on the next face.
- Frames 1.3-2.0 ms (3070 Ti): the march 1.3 ms on the ground (twice the flat world's), the planet
  pass 0.03 ms there and 0.17 ms from orbit. `--planet-shots` 4/4.
- Not yet: caves, water simulation, falling pieces on the planet.

## 2026-12-20: A sea channel cut off from the sea is a pond

Details: [WaterPlan.md](WaterPlan.md) section 22.

- Fill in the mouth of a channel dug from the shore and the channel becomes still finite water at the
  sea level (it drains and spills as any water); dig the mouth open and it joins the sea again. A
  walled-off part of the generated sea still stays sea.
- Fixed on the way: at 20 cm a pond level with a deeper pit beside it never went calm (half a
  millimetre sloshing between two columns for ever). Bench breach 7.08 ms a tick (8.14 before).
- `water_probe` 96 (3 new a size), `body_probe` 11, `water_bench_probe` 12, `water_ring_probe` 18,
  `--flood` 8/8 (frames 1.71 ms, water pass 0.500 ms; main's library in the same hour 1.71 / 0.496).

## 2026-12-20: Waves running up the beach

Details: [WaterPlan.md](WaterPlan.md) section 21.

- The sea's swell now washes over the sand and pulls back (drawn over beach ground under the crests),
  with white water at its thin edge. Drawn only (swimming still stops at the generated shore line).
- `--water` 24 (quiet): the coast 0.087 ms, the sea close by 0.110 ms.

## 2026-12-20: Density by material

Details: [WaterPlan.md](WaterPlan.md) section 20.

- Pieces cut loose weigh what their materials do: rock 2,600 kg/m^3, sand 1,600, dirt 1,500, grass
  1,300, snow 450. Snow floats; the rest sink. `set_body_density(0)` (the default) is by material.
- `water_ring_probe` 18 (an arm of snow floats). One flaky first run after a build (3 timing-bound
  checks), then 18/18 twice.

## 2026-12-19: Water past 410 m

Details: [WaterPlan.md](WaterPlan.md) section 19.

- Water left behind is drawn out to ~3.3 km (the last ring): past the 410 m far table, a span per
  3.2 m tile in entries of 25.6 m. Far water also shows through coarse far ground near it (a pond in a
  small pit was hidden by its coarse rim).
- Measured: the pond from 700 m, water pass 0.04 ms. `--flood` A/B in the same hour (this morning's
  build against today's last): water tick 26.8 against 27.0 ms, water pass 0.479 against 0.509, 0 of
  22,706 frames over 20 ms. The machine was slower than this morning (the morning's 22.8 ms is not
  comparable). Fly 1.45 ms frame mean.
- Probes: `water_ring_probe` 17, `--water` 23, `water_probe` 87, `water_bench_probe` 12, `body_probe` 11,
  `--flood` 8.

## 2026-12-19: Sea waves

Details: [WaterPlan.md](WaterPlan.md) section 18.

- The sea has a moving swell (four swells, crests up to 0.4 m: `VoxelWater.sea_waves`), drawn as a
  height field near the camera, with foam on the crests in the shallows. Swimmers and floating bodies
  bob and sway on it (the same wave function on the CPU).
- Cost: the water pass 0.104 ms looking along the sea close by (0.036 from the mountain, 0.083 at the
  coast).
- Probes: `--water` 21, `water_probe` 87.

## 2026-12-19: The bucket drawn

Details: [WaterPlan.md](WaterPlan.md) section 17.

- B now shows a wooden bucket at the bottom right of the view, with its water sloshing as you turn;
  it dips to scoop, tips forward with a stream to pour, and the poured water lands with a splash.
  Shown while full and for 4 s after B.
- `--water` 19 (pictures shots/water_bucket_20cm.png, water_bucket_pour_20cm.png).

## 2026-12-19: Splashes and currents

Details: [WaterPlan.md](WaterPlan.md) section 16.

- **Currents:** the drag on bodies in water works on their motion relative to the water's surface
  velocity, so a current carries what floats (a light plank drifts 1.6 m down a stream in 8 s).
- **Splashes:** a body or the player falling into water splashes: a crown of spray, a jet, white
  water and rings with foam running out (drawn, 0.128 ms with one in view), and in simulated water
  the water under it pushed out to a ring with outward momentum, a wave the pipes carry (volume kept).
  `VoxelWater.splash(at, radius, speed, volume)` for scripts.
- Rock now crosses the 2 m test pool at 4.1 m/s (3.9 before: the splash's cavity).
- Probes: `water_ring_probe` 16, `--water` 18 (pictures shots/water_splash_20cm.png, _ring, _rings).

## 2026-12-19: The pipes' node graph kept between ticks

Details: [WaterPlan.md](WaterPlan.md) section 15.

- The pipes keep last tick's nodes and links while their ground and water hold, instead of making
  them all again. The same water (bench hash unchanged), on 1 or 4 threads.
- Measured (quiet): bench breach 20 cm 8.1 ms a tick (was 10.3; anew in the same run 13.0), node
  building 2.0 ms (6.0). `--flood`: water tick 22.8 ms mean (24.7), building 5.0 ms (8.9), busiest
  36.8; 0 of 23,325 frames over 20 ms.
- `water_bench_probe` 12, `water_ring_probe` 14 (its pit now has rock walls: the sloping ground made
  one side 25 cm deep).

## 2026-12-18: Under water, and bodies in water

Details: [WaterPlan.md](WaterPlan.md) section 14.

- **Under water:** the surface from below (the sky in Snell's window, the water's own light outside
  it), light that dims with depth, caustics on the ground under water (from above too). Fixed: the
  composite put the sky back over the water wherever the march saw sky, so looking up or out from
  under water showed the plain sky.
- **Bodies in water:** buoyancy sampled over each body (3 x 3), quadratic drag, spin damping; rock
  (2,000 kg/m^3) sinks slowed and rests on the floor, a light body (`set_body_density(500)`) floats.
  A body asleep wakes only when the water around it changes.
- `VoxelWater.surface_between` (bodies, swimming) keeps the columns asked about and reads them again
  between ticks.
- Probes: `water_ring_probe` 14 (rock arm through a 2 m pool at 3.9 m/s, free fall 6.1; a light arm
  floats), `body_probe` 11, `--water` 16 (new picture shots/water_under_up_20cm.png), `--flood` 8
  (quiet: 0 of 23,213 frames over 20 ms, water pass 0.487 ms mean (was 0.447: caustics), the water's
  tick 24.7 ms mean, busiest 38.5).
- Not yet: splashes, currents carrying bodies, per-material density.

## 2026-12-18: Water past 100 m (frozen water is drawn out to 410 m)

Details: [WaterPlan.md](WaterPlan.md) section 13.

- **Water left behind stays visible:** wet tiles the near table does not draw (past ~100 m, or past its
  pool) are drawn from a per-tile summary (8 x 8 cells of 40 cm, a span each), out to 410 m. Before,
  a pond vanished once you walked ~100 m from it.
- A third water buffer (~1 MB: a 256 x 256 tile table, a pool of 2,048 summaries, their box); a
  summary is 256 bytes, sent when its tile changes (frozen water: once).
- Measured (quiet, RTX 3070 Ti, uncapped): the pond from 230 m, 20 far tiles, water pass 0.030 ms;
  `--flood` unchanged (0 of 23,744 frames over 20 ms, water pass 0.447 ms).
- Probes: `water_ring_probe` 11 (new: from 150 m the pit is a far summary, near again when back, calm
  sends nothing), `--water` 16 (new: the pond drawn from 230 m; far water under 0.5 ms), `--flood` 8.
  Picture: shots/water_pond_230m_20cm.png.
- Not yet: the coarse far rings can hide water in a small pit behind a coarse rim; past 410 m;
  foam and falls far away.

## 2026-12-18: Cheaper pipes (the flood's water tick 44 -> 25 ms)

Details: [WaterPlan.md](WaterPlan.md) section 12.

- **Measured first:** the flood's tick (43.9 ms at 35-40 s) was substeps 18.6 ms, decide 10.2, making
  the nodes 8.8, write-back 3.6. ~65,000 of ~80,000 active columns are water still moving; films
  waiting to dry are ~15,000 (not the cost the handoff guessed).
- **The pipes' substeps run on 4 threads** (a fork-join team, 3 helpers below normal priority, used
  from 16,384 nodes) in gather form: the same water to the hash on any number of threads
  (`water_bench_probe` check). `VoxelWater.set_flow_threads(n)`; 1 turns it off.
- **Neighbour tiles kept** (no hash lookup across a tile's edge) and **resting spans remembered**
  while their tile's ground is unchanged.
- **Now** (quiet machine): `--flood` water tick 25.1 ms mean, busiest 39.0 (was ~44 / 87 today, 35 / 58
  on 12-17); split decide 6.8, nodes 8.9, substeps 4.5, write-back 3.0. Bench breach at 20 cm 10.3 ms
  (was 16.3), worst 16.3 (24.5); at 10 cm 14.8 (27.8); pond spill 6.1 (8.3). Frames unchanged: 0 of
  23,658 over 20 ms.
- On the way: an `alignas(64)` node made Windows Defender quarantine the built DLL as
  `Trojan:Win64/DLLHijack.MK!MTB` (a heuristic false positive on our debug build); the plain struct is not
  flagged. Ad hoc timings taken while Unreal Editor ran (~1 core) were thrown away.
- Probes: `water_probe` 87, `water_ring_probe` 10, `water_bench_probe` 10 (1 new), `--flood` 8,
  `--water` 14.
- Next if it matters: keep the node graph between ticks (making the nodes is now the largest part).

## 2026-12-18: Waterfalls and foam (water poured over a drop is drawn falling)

Details: [WaterPlan.md](WaterPlan.md) section 11.

- **Waterfalls:** where water pours over a drop (a breach over the platform's edge, a stream off a
  ledge, a flood down steps), a sheet is drawn against the edge from the water below up to the top
  of the water pouring in: clear water streaked white with air, the streaks running down. Before,
  the pipes moved the water straight to the foot of the drop and the rock between was dry.
- **Foam** where water lands (6 a metre of fall) and where it runs fast (over 1.5 m/s), blended
  between columns; the ripples and the foam **drift with the water** (a two-phase flow map from each
  column's surface velocity: the pipes' net flux for finite water, 1 m/s downstream for streams).
- How: a **motion word** per column (falls in over which edges, how high, the sheet's thickness,
  foam, velocity), packed with the tile from the spans and the pipes' outflows; the column pool's
  slots are 3 uints a column (3 MB, the same slot counts). Calm water's word is 0.
- **Cost** (quiet, RTX 3070 Ti, uncapped): `--flood` 0 of 23,459 frames over 20 ms (mean 1.68 ms,
  p99 2.02, max 5.38); water pass 0.46 ms mean, 2.2 max (was 0.32 / 0.98) with up to 1,437 falling
  columns at the dam's foot; uploads 335 MB in 40 s (was 205). `--water` pond 0.076 / 0.105 / 0.019
  ms (above, grazing, away; was 0.063 / 0.091 / 0.017). `--fly` 1.42 ms (baseline 1.44). The worker's
  bench is unchanged (an A/B with the new bookkeeping off read the same).
- Probes: `water_probe` 87 (new a column size: finite water off a 2 m ledge falls into the column
  below as high as the drop, with foam; the water below runs away from the ledge; calm water has no
  motion word; a stream off the ledge falls and runs on), `--flood` 8 (new: water falling in at the
  dam's foot at 2 s: 71 columns, 2.8 m), `--water` 14, `water_ring_probe` 10, `water_bench_probe` 9.
  Pictures: shots/flood_falls.png, flood_falls_up.png (close-ups after the timed 40 s).
- Not yet: sheets arcing out from the lip, spray and mist, foam that lingers after the water calms,
  shore foam, foam on the sea.

## 2026-12-17: Water step 5, the P5 gate (a dam breach floods down a mountain; finite water with momentum)

Details: [WaterPlan.md](WaterPlan.md) section 10.

- **The gate passes:** `--flood` (new) lays a rock platform on the mountain near the spawn, fills it
  with 22 x 22 x 4 m of water (1,918 m^3), cuts 10 m out of its downhill wall and watches the flood
  run down the slope for 40 s, water on its worker as in play. Quiet machine, RTX 3070 Ti, uncapped:
  **0 of 25,619 frames over 20 ms** (mean 1.54 ms, p99 1.91, max 5.33); march 0.52 ms, water pass
  0.32 ms mean (0.98 max) with up to 456 tiles drawn; the water's worker 35 ms a tick mean, 58 ms at
  most (80,000 active columns); the front 40 m down at 10 s, 80 m at 40 s (into a cave); volume
  exact. 7 checks.
- **The decision:** the breach is a finite reservoir, and finite water now has momentum. A body of
  sources would never drain and moves a column a tick; the old finite rule spread like heat (20 m in
  40 s). **Virtual pipes:** one flux per edge between neighbouring runs, kept between ticks, 2-16
  substeps a tick (5 for a lake at 20 cm), friction, depths kept with 1/256 fractions so volume is
  still exact to the unit. `set_flow_substeps(0)` is the old rule.
- **Bench** (20 cm, quiet): a 30 x 30 m lake breached into a 100 m valley: front 33 m at 10 s, 77 m at
  40 s (old rule 5 m and 20 m); 28% of the lake gone in 40 s (2%); tick 16.3 ms mean, 24.5 worst
  (3.7 / 8.2). A pond spill 8.3 ms a tick (was 3.3). A calm tick 0.0002 ms as before.
- **Budget 100,000 columns a tick** (was 20,000, a 16 m circle at 20 cm that stopped the front). 10 cm
  needs 4x the columns and 2x the substeps: the bench runs it at 40,000.
- **The column pool is sized by bytes:** 1,024 tiles at 20 cm (was 256 at every size; a flood is
  ~450), 4,096 at 40 cm, 256 at 10 cm, in the same 2 MB.
- Found on the way (probes at each column size, then the pass): a pit that never calmed at 10 cm (two
  one-way pipes per edge pumped a counterflow: one signed flux now); a slosh at 40 cm (the old thin
  rule moving whole voxels under moving water); a flooded shaft that set 15 substeps for the whole
  flood (the depth the substeps are picked for is capped at 3 m); ceiling searches up through open
  sky (half of a flood's tick); a flooded cave passage that made a million write-back fixes a tick
  (the room under a ceiling now limits a pipe).
- **Consequences:** water poured on flat ground spreads wider before it stops, so more of it dries as
  films (the pit probe: 56% against 35%); a flood leaves a 5 cm film on every column it crossed and
  keeps the worker busy (~35 ms a tick) while those run and dry.
- **Quiet reruns of step 4's numbers** (no other Godot, editor closed): `--water` 14/14, water pass
  0.063 ms from above, 0.091 grazing, 0.017 away, sea 0.024 / 0.037 (as quoted); `--fly` frame mean
  1.44 ms (baseline 1.43), p99 2.40, GPU frame 1.12, march 0.69, none over 17.5 ms. Step 4's numbers
  stand as clean.
- Probes: `water_probe` 75, `water_ring_probe` 10, `water_bench_probe` 9 (the breach with and without
  the pipes), `--flood` 7, `--water` 14. Pictures: shots/flood_full.png, flood_2s/10s/20s/40s.png.

## 2026-12-16: Water step 4 (the generated sea; water drawn across the simulation region)

Details: [WaterPlan.md](WaterPlan.md) section 9.

- **A sea at 180 m.** Valleys and lowlands under it are sea with islands (13% of the land within
  2 km of the spawn, 57% within 10 km); the spawn mountain stands above it. Beaches and the sea bed
  are sand; caves are sealed under the sea (generator, CPU and GPU bit-exact: `gpu_gen_probe`).
- **The sea is a function, not stored:** drawn by the water pass as a plane to the last ring
  (the coast follows each ring's own terrain), simulated only where something wakes it: digging
  beside the sea, pouring into it. A trench dug from the shore below the level fills to the level
  (a column every 100 ms); water poured into the sea is absorbed (counted); a dug sea bed fills to its
  new floor. Swimming and the bucket work anywhere in the sea (it never runs dry). The sea cannot be
  drained: its columns are sources.
- **Simulated water is drawn up to 100 m** (was 25 m): a 64 x 64 tile table (205 m, the simulation
  region) pointing into a pool of 256 column slots (2 MB, as before). Past it (frozen water outside
  the region) nothing is drawn yet.
- **The water pass got cheaper:** the box of all drawn water is uploaded with the table, and rays
  that miss it skip the walk. 3070 Ti, internal 857 x 536, uncapped: pond in view 0.06 ms from above
  (was 0.25), 0.08 grazing (was 0.35), 0.02 looking away (was 0.09); the sea from the mountain 0.02,
  at the coast 0.04. Fly pass: frame mean 1.46 ms (baseline 1.43), p99 2.46 (2.42), GPU frame 1.13
  (1.10), none over 17.5 ms: the pass now runs every frame for the sea. Taken while another chat's
  headless probes ran (CPU only; the GPU numbers repeated to the hundredth): close, not clean.
- Probes: `gen_probe` 18 (sand on beaches, no cave under the sea), `gpu_gen_probe` 8 (sea bricks in
  its comparison), `water_probe` 75 (6 new a size: nothing made until woken, the channel, only the sea
  beside it made, poured water absorbed, dug bed and built ground, raycast / bucket / swimming in sea
  never simulated), `--water` pass 12 (the pond from 65 m, a coast found, the sea drawn and its cost,
  under the sea, swimming there, the trench, the overlay). Every headless probe passes;
  `gpu_ring_probe` 49. Found by the pass and fixed: a dry column beside the sea woken while its ground
  was being rebuilt was dropped (the trench stayed dry).
- Pictures: shots/water_coast_20cm.png, water_sea_far_20cm.png (from the mountain),
  water_sea_under_20cm.png, water_sea_trench_20cm.png, water_pond_far_20cm.png.
- **Finding the sea:** **T** takes you to the nearest beach (searched to 4 km; from the spawn it
  is 1.2 km away, at x -344, z 1128), standing on the sand facing the water. A position readout at
  the bottom left (x, y, z, heading, ground height, sea level) is always on, except in test windows
  (`--hud` shows it there). The default spawn stays on the mountain (the fly pass and its baseline
  start there).
- Heat is no longer logged on this desktop (the user, 2026-12-16: its cooling is far better than the
  Legion Go's): CLAUDE.md.

## 2026-12-16: Water step 3 (streams seek drops, buckets, swimming)

Details: [WaterPlan.md](WaterPlan.md) section 8.

- **Streams find their way down:** fed water on the level flows only toward the nearest drop within
  2 m (Minecraft's rule, a breadth-first search per stream column a tick while it moves; all round
  when there is none). A spring on a slope now runs downhill as a stream instead of a 2 m puddle.
- **Ponds drain into lower streams** (absorbed, counted). A stream does not fill a pond or a pit
  (left out on purpose: it would make water without end where the pond overflows).
- **Bucket on B:** empty, it scoops 1 m^3 from the water aimed at (within 6 m), taking it evenly
  off the whole pond; full, it pours it where you aim. A spring fills it and never runs dry.
  Conserved: `units_scooped` joins the count.
- **Swimming** (C++, `PlayerCharacter`; no script change): buoyancy by the share of the body under
  water, floating chest deep; slower (half speed fully under); Space held swims up. In a 2 m pool:
  floats 63% under, 2.3 m/s for 4.5 asked.
- Probes: `water_probe` 57 (8 new a column size: drops, all round, dry back, pond into stream,
  bucket exact and even, spring, raycast, count), `water_ring_probe` 10 (swimming 3). Every
  headless probe passes. The step-1 stream check's staircase got walls: its stream now (rightly) ran
  off the nearer back edge.
- Not measured: the bench rerun read 392-465 ns a column (was 341) with the same water, Steam and the
  Godot editor running: unreliable, the clean table stands.
- `--water` pass 4 (3070 Ti, uncapped): water pass 0.25 ms above, 0.35 grazing, 0.09 looking away;
  new pictures shots/water_spring_20cm.png (the spring runs downhill as a stream) and
  water_under_20cm.png (under the surface: tinted only). No heat reading: the GPU logger wrote nothing
  this run (a 10 s pass).

## 2026-12-15: Water step 2 (drawn, on the real ground); first baselines on the desktop

Details: [WaterPlan.md](WaterPlan.md) section 7 (step 2), section 6 (the A/B, now a clean run).

- **Water is in the game:** VoxelWater reads its ground from the simulation region, edits wake it,
  it ticks on its own worker at 10 Hz (polled, never waited on), and changed tiles near the camera
  upload (256 KB a frame at most, nothing when calm). **B** pours 1 m^3 where you aim, **N** puts a
  spring there (or takes it away); the F1 overlay has a water line.
- **Drawn** by a pass of its own after the march (`shaders/voxel_water.glsl`): see-through with a
  depth tint, fresnel sky, animated normals, a sun glint, fogged; it writes depth, normal and
  velocity. 0.30 ms with a pond in view, 0.39 grazing, 0.09 with none in view (3070 Ti, internal
  857 x 536, uncapped). Pictures: shots/water_*_20cm.png and _40cm.png.
- `water_ring_probe` 7 (rings on the CPU, headless): a pit dug in the generated terrain fills level
  on its carved floor; volume exact; a fill into the water displaces it and a carve under it drains
  it, both through the op's wake; uploads only when water changes; `frame` 0.004 ms. `--water` shot
  pass 4. Two bugs found by it and fixed: a column whose ground was being rebuilt after an edit was
  dropped from the active list and never looked at again; span bottoms in 16 bits would wrap at
  1,638 m (the spawn is at ~645 m): now 20 bits.
- **A/B rerun clean** (nothing else running): ~305-350 ns a column at every size; at 20 cm a pond
  spill 3.3 ms a tick mean, 5.1 worst; a breach 3.4 mean, 7.5 worst; front 20 m in 40 s. By eye 40 cm
  is too coarse: **20 cm stays**.
- **Desktop baselines** (RTX 3070 Ti, test window, `--no-vsync`): fly 1000 m in 20 s, 14,024 frames,
  frame mean 1.43 ms, p99 2.42, none over 17.5 ms; march 0.70 ms mean, GPU frame 1.10. Edit pass
  1,024 frames of ~100k-voxel ops: frame mean 9.77 ms, p99 21.2, 41 over 20 ms. `gpu_ring_probe` 49,
  `gpu_gen_probe` 8. GPU peak 48.7 C, no thermal slowdown.
- **On this PC a test window must run uncapped:** parked off the screen with vsync on, Windows gives
  it ~4 presents a second and the GPU idles (fly: 3.9 fps, march "5 ms"). Vsync-on passes in a test
  window measure nothing here (CLAUDE.md).

## 2026-12-15: Water step 1 (columns on the CPU); the new PC

Details, the rules as built and the A/B: [WaterPlan.md](WaterPlan.md) section 6.

- **Water columns** (`core/water` WaterSim, `godot/voxel_water` VoxelWater): a sparse layer of
  20 cm columns (setting: 10 / 20 / 40 cm) with up to 2 spans each, heights in 5 cm voxels, kept in
  3.2 m tiles only where water has been; ground read as level-0 occupancy through a callback (a box
  ground for now). Finite water conserved to the unit (falls, flows by head, thins outward to a 5 cm
  film, films dry in 15-45 s, calm uneven bodies levelled as one); fed water (sources, flowing:
  Minecraft's strengths, dries back when cut off). Only active columns run (20,000 a tick, nearest
  first); a calm world costs 0.0002 ms a tick. Ticks run here or on the water's own worker
  (`start_tick`, then `poll`: never a wait; commands meanwhile are queued).
- `water_probe` 33 (11 at each size): at 20 cm a bucket dropped 1 m lands in 0.5 s, is a 5 cm film
  over 3.2 m^2 at 1.8 s and dry at 46 s; a pit fills level (top within one voxel); volume exact every
  tick in every scenario; ground filled into water deletes it, counted; a calm world does nothing; a
  stream runs down 10 steps, is calm while fed and dries back in 11 s when cut off; worker ticks give
  the same water as ticking in place.
- `water_bench_probe` 9 (one thread): ~380 ns a column at every size; at 20 cm a pond spill
  (10 x 10 x 1 m) 2.6 ms a tick mean, 5.0 worst; a valley breach 4.0 mean, 14.4 worst. Taken with
  the Godot editor open: superseded by the clean run in the entry above.
- Known: finite floods spread without momentum (13 m in 40 s at 20 cm); water poured beside a pit
  spreads as film and about a third dries before reaching it; water is not yet on the simulation
  region, drawn, or woken by edits (steps 2-3).
- **New PC** (Ryzen 7 7700X, RTX 3070 Ti, 31 GB): the project moved out of OneDrive to
  `C:\dev\voxel-dig`; Godot 4.8 (console at `C:\dev\godot`), voxcore still built against the 4.6
  API, loads clean; every headless probe passes on 4.8 (15 probes, 162 checks). Timings from the
  Legion Go are not comparable: GPU and windowed baselines are still to take.

## 2026-12-13: Back end B7 (debris) and B8 (island detection on workers)

Details: [BackendPlan.md](BackendPlan.md) B7, B8. All of B1-B8 is now done.

- **B8** Every carve's islands are found on a worker, reading the simulation region (shared sector
  bits) and generating the rest. Main thread per cut ~3 ms -> 0.06 ms. Pieces appear a frame or two
  after the cut.
- **B7** Specks (under 64 voxels) drop straight down as they are and are written onto the ground at
  once (no body, no flight drawn yet). Over the 32-body cap the most rested body is written back
  where it is instead of deleted. `debris_probe` 4.
- The simulation region no longer stalls on a camera jump (30 -> 3-5 ms; freed and sent over frames).
- `edit_index_probe` check 3 now uses the mean append (0.36 us) with a 1 ms ceiling: a single
  maximum (0.25 ms once) was the OS's while another chat's probes ran.

## 2026-12-12: Back end B4 (log compaction) and B6 (simulation region)

Details and numbers: [BackendPlan.md](BackendPlan.md) B4, B6.

- **B4 Log compaction.** At 2,048 live ops a worker folds the log into one Delta op (level-0 voxels
  that differ from the generator, per brick); it lands in place of those ops, the GPU switches to it
  after uploading it to the spare half of a 2 x 32 MB area, the coarse rings regenerate what the old
  ops reached. Level 0 exact. Removes the 65,536-op and mask-word limits for long sessions. Saves are
  format 3; F8 writes them zstd-compressed. `compaction_probe` 12, `gpu_ring_probe` 49.
- **B6 Simulation region.** 192 m of level-0 occupancy around the camera (108 MB), built on its own
  lowest-priority workers, rebuilt where ops touch it. Collision: ring 0, then the region, then far
  sectors; aiming walks it (0.02 ms at 70 m). Setting `sim_region` (off / 128 / 192 / 256 m).
  `sim_probe` 8. A first try as a second ring in the render format was 364 MB and was dropped.
- F1 shows the region (held / building / MB) and the edit log (live ops, compactions, Delta size).
- **vsync** (on / off / adaptive) and **max_fps** (unlimited, 30-144) settings, applied by Settings for
  every scene; F1's first line names them. The user saw frame cpu < 1 ms with CPU generation and
  1-2 ms with GPU: that figure is the render-setup time only (GPU generation queues its passes and
  op lists there; CPU generation runs on workers it does not count). GPU ~10 ms in both: vsync
  lets the iGPU clock down (memory: measure uncapped). `options_probe` 9.
- `edit_probe` check 3's ceiling is 6 ms (was 5): with every ring on the CPU one coarse sector can
  run ~2.5 ms past the 3 ms budget (5.45 ms seen twice); in play only ring 0 sectors are applied on
  the CPU.

## 2026-12-12: Settings: LOD rings, ring edge, fly speed

- **lod_rings** (Esc menu, rebuilds): 4-8 rings (~400 m - 6.5 km). Fly gate, capped, 1000 m in 20 s
  (12:46, peak 76.1 C, not held back), 5 rings vs 8: 0 vs 0 dropped frames; GPU sectors generated
  95,552 vs 98,886 (streaming is the near rings'); march 4.50 vs 5.96 ms mean; GPU pools 168 vs
  250 MB. Default stays 8. Passes take `--rings=N`.
- **ring_edge**: Hard (new default) or Dithered (R17's per-pixel switch, blended by TAA; looked
  fuzzy). Push-constant flag bit 0 in voxel_rings_march.glsl.
- **fly_max_speed** (slider 50-1000 m/s, default 300): holding Shift ramps from 48 m/s to it over 3 s
  (exponential). Past ~100 m/s ring 0 cannot keep up.
- Fixed the options menu's INCOMPATIBLE_TERNARY warning.

## 2026-12-12: Back end: big edits over frames, the log's index, pieces loose past ring 0

Plan for the rest: [BackendPlan.md](BackendPlan.md) (B4 log compaction next).

- **B1 Big edits over frames.** Sector edits are queued per ring and applied ~2 ms at once, 3 ms a
  frame after; islands wait for ring 0 to have the op. The edit tool now allows 16 m near the
  player; held buttons wait for the queue. `edit_probe` 14: 12 m crater (every ring on the CPU) over
  56 frames, max 4.2 ms a frame (was ~156 ms in one). Windowed `--edit` 0 dropped frames
  (08:11, peak 95.1 C, not held back).
- **B2 The log without copies, with an index.** Snapshots share 256-op chunks (appending no longer
  copies the log); block and chunk boxes skip ops that cannot touch. `edit_index_probe` 4: exact on
  20k ops, 2.1 vs 141 us a lookup.
- **B3 Pieces loose past ring 0.** Carves past ring 0 are flood-filled on a worker from the generator
  and the log; pieces leave as Mask ops and become bodies. `far_probe` 10: a tower cut 600 m away
  falls as one 99,000-voxel body 22 ms later and lands on its stump.
- Windowed `--faredit` check 3 (pixels around a far crater vs a control patch, TAA noise) failed
  once in three runs (19% vs 10%); it passed the other two. A flaky picture check, not the edit.
- Esc options menu: the mouse-wheel line now says 0.25 - 16 m.

## 2026-12-12: Options menu (Esc)

- **Esc opens the options** (`scripts/ui/options_menu.gd`), in both scenes: every setting the scene
  applies (its `USED_SETTINGS`), each with a drop-down or number box and its description, a Keys tab
  listing every control, Reset to defaults and Resume. Opening frees the mouse and holds the camera,
  the walking player and the edit tool (`camera.scripted`); closing captures the mouse again if it
  was captured. Choices made here are saved to user://settings.cfg (F-key switches stay in memory).
  Test windows never open it (no Esc taken) and still run on the defaults.
- `options_probe` 6 (run as a scene: `godot --headless --path . res://tools/probes/options_probe.tscn`,
  the menu needs the autoloads); `--options` (tools/shots/options_shot.gd) takes
  shots/options_settings.png and options_keys.png.

## 2026-12-12: Editing and landing past ring 0, bigger caves, settings for caves, the quit crash

- **Bodies land past ring 0.** Collision reads ring 0, and where ring 0 has nothing it now "wakes"
  the sector: `core/far_terrain` FarSectors works out its level-0 occupancy from the generator and
  the edit log on a worker (0.5 ms a sector), cached (256 sectors, LRU), dropped and rebuilt when a
  new op touches it. Bodies keep collision 3 m further below them while they fall. `far_probe` 8: far
  sectors equal ring 0's voxel for voxel (with and without ops); a body whose ground left ring 0
  lands on its stump (16 sectors woken).
- **Editing from afar.** `VoxelRings.raycast` walks ring 0, then past it through the generator's
  height field and the ops (coarse steps, then a voxel walk where the ray may be in the ground):
  40 rays 100 m - 1.5 km, 0.35 ms mean, 1.4 ms max on the main thread; ends inside a far crater.
  The edit tool reaches 2 km; radii go to 16 m for targets past ring 0 (inside ring 0 at most 4 m:
  ops there are applied in place on the main thread and are not yet spread over frames).
  `--faredit` (far_edit_pass 3): a 16 m crater dug 600 m away shows on the far rings
  (shots/far_edit_close.png).
- **Bigger caves:** tunnel lattice 12.8 -> 25.6 m and width 1100 -> 1800, chambers 6.4/1.6 ->
  12.8/3.2 m. `cave_size_probe`: median clear height 1.05 -> 2.25 m, median width 1.35 -> 2.95 m,
  walkable (2 m x 1 m) 19 -> 55% of the places a cave is crossed. CPU/GPU bit-exact (gpu_gen 8,
  gpu_ring 40). Gate flight 17:18-17:19 (capped, mountains, peak 70.1 C, not held back): 3,601
  frames in 60 s, one frame over 33 ms (frame 9, the start); GPU generation p99 6.57 ms.
- **Ring-1 caves are a setting** (`ring1_caves`, **F10**, rebuilds the rings): off, or tunnels in the
  top 5 m. The GPU sector passes are compiled with `TG_CAVE_MAX_LEVEL 0` on first use when off.
  `gpu_ring_probe -- --no-ring1-caves` 40.
- **The crash at quit** (signal 11 after the results, ~60% of windowed runs) found with a small
  ctypes debugger: GPU read-back callbacks (`buffer_get_data_async` with `callable_mp(this, ...)`)
  arrived after the VoxelRenderer was freed. They now carry its instance id and drop the data when
  it is gone: 6 of 6 clean exits.
- Not done: far edits do not detach islands (detection reads ring 0 only); big ops inside ring 0
  still need spreading over frames.

## 2026-12-11: Ring-1 caves near the surface; water plan

- Rings 1+ carve **tunnels only, in the top 5 m** (ring 0 keeps the whole 40 m band with chambers):
  entrances now show past ring 0's 25 m without generating the band. CPU and GPU bit-exact:
  `gpu_gen_probe` 8 (covers levels 0-1; ring 1's band starts at the surface, so its "mixed with
  air" count is a note, not a check), `gpu_ring_probe` 40, `gen_probe` 16, `ring_probe` 16.
- Gate flight 14:11-14:13 (capped, `--fly --mountains`, gen_sectors, no other Godot, peak 81.1 C,
  not held back): **3,602 frames in 60 s (none dropped)**, 2 frames over 33 ms (35.0 ms at frame 25
  during the start, 33.6 ms mid-flight; without ring-1 caves the worst was 28.4). GPU generation
  mean 1.93 ms, p99 7.18 (3.45 without), the sector pass 1.93 ms a generating frame (1.55 without).
  Not judged by eye yet.
- [WaterPlan.md](WaterPlan.md): brickcity's mine-world water (infinite fed water + finite conserved
  water, active set, 10 Hz worker) on 20 cm columns with 5 cm levels; a per-voxel copy at 5 cm is
  412x brickcity's cells and not feasible.

## 2026-12-11: Voxel islands (falling pieces) and the GPU sector pass A/B

Plan: [IslandPlan.md](IslandPlan.md), steps 1-5 built. Scene: `scenes/rings.tscn`, setting
**islands** (default On).

### What runs

- **Detection and removal** (steps 1-2): after every carve, a bounded bit-parallel flood fill
  (`core/islands`) finds ring 0 pieces that no longer reach the ground; each leaves every ring as a
  Mask carve op (box + one bit per voxel; CPU and GPU, save format v2).
- **Bodies** (step 3, `core/bodies` BodySet): each piece becomes a Jolt dynamic body in our own world,
  its shape the greedy boxes of 64^3 tiles built on a worker; it is added once the terrain collision
  around it is rebuilt without it. At most 32; ones that fall 200 m are dropped. `ring_scene.gd`
  steps them every frame (`VoxelPhysics.step_bodies`).
- **Objects pass** (step 4, `shaders/voxel_objects.glsl`): after the ring march, per pixel, every
  body's box is ray-tested in object space and its grid walked with a DDA; nearer hits replace
  colour, depth, normal and velocity (motion from the last pose). Grids are uploaded once per body
  into a 16 MB pool (first-fit ranges, freed when the body goes); rows of 128 bytes per frame. No
  read-backs.
- **Settling back** (step 5): a body asleep for 30 frames is voxelized on a worker (each world voxel
  whose centre falls in one of its voxels, so no holes when turned) into Fill Mask ops, one per
  value (at most 16), and leaves; the world is again the generator plus the op log.
- **GPU sector pass:** both passes stay (`VoxelRenderer.gen_bricks`); the default is back to the
  one-workgroup-per-sector pass (`gen_sectors.glsl`), which won the A/B below. fly_pass takes
  `--gen-sectors` / `--gen-bricks`.

### Probes

`body_probe` 11 (a cut tower's 99,000-voxel top becomes one body, waits for fresh collision, falls
0.51 m onto its stump, sleeps 0.8 s later, is written back: ring 0 gains exactly 99,000 voxels and
ring 1 matches), `fall_pass` 5 (windowed: a red tower toppled off a narrow stump is drawn where
physics has it, then written back), `island_probe` 6, `edit_probe` 13, `player_probe` 7,
`jolt_probe` 3, `gpu_gen_probe` 8 (10 with ring-1 caves on), `gpu_ring_probe` 40 (both passes): all
pass.

### Measurements (2026-12-11 10:45-11:01, editor closed, no other Godot, peak 84.1 C, not held back)

- Bodies: shape build 0.06 ms on a worker (2 boxes for the tower), step 0.03-0.05 ms mean with one
  body; write-back voxelization 2.1 ms on a worker for 99,000 voxels (95,665 kept after an 88 degree
  topple: the resample loses some at a slant).
- Objects pass: 0.11 ms median, 0.23-0.49 ms max, one body, vsync clock.
- **Sector pass A/B**, uncapped mountains flight (`--fly --no-vsync --mountains`, 60 s), back to back:

  | | frames | p99 | max | GPU gen mean / p99 | sector pass per generating frame |
  |---|---|---|---|---|---|
  | gen_bricks | 10,285 | 7.67 ms | 12.8 ms | 0.30 / 2.40 ms | 0.89 ms (measure 0.38, alloc 0.13, write 0.38) |
  | gen_sectors | 10,268 | 7.53 ms | 12.9 ms | 0.23 / 2.22 ms | 0.65 ms |

- **Ring-1 caves, capped gate flight** (`--fly --mountains`, 60 s at 60 Hz = 3,600 frames): with
  gen_bricks 3,546 frames (54 dropped), GPU generation p99 23.9 ms (measure 1.74 ms a generating
  frame); the old pass dropped 35 in the 2026-12-10 try. Without ring-1 caves, gen_sectors: 3,604
  frames, **0 dropped**, generation p99 3.45 ms. Ring-1 caves stay off (CavePlan.md decision 5).

### Not done yet (known)

- Ring-1 caves of the whole band: neither pass carries them through the gate (now: shallow tunnels
  only, entry above).
- One windowed flight (gen_sectors, uncapped) crashed with signal 11 at quit, after its results;
  not seen in 7 other windowed runs. Not yet traced.
- Islands: specks (voxels left touching at an edge or corner) become bodies too; with the cap of
  32 the oldest live bodies are dropped (their voxels are lost). Debris as particles (S2) later.
- Bodies sleeping on terrain that is then dug away stay asleep in the air (Jolt does not wake them
  when a static body is replaced); they are written back after 30 frames anyway.
- Detection and the detach run on the main thread (2-5 ms for the tower); the GPU mask buffer
  (2M uints) fills over a long session (log compaction later).
- The objects pass tests every body per pixel (no screen tiles yet); fine for 32.

## 2026-12-10: Caves (ring 0)

Plan: [CavePlan.md](CavePlan.md). Tunnels (which can open at the surface) and chambers, 0-40 m under
the surface, from integer 3D value noise, identical on CPU and GPU. Exact per-brick bounds keep
solid rock uniform. **Ring 0 only for now** (the 51 m around the player): ring 1 caves made the GPU
sector pass drop 35 frames in the gate flight and wait for the per-brick sector pass.

- Probes: `gpu_gen_probe` (8: adds 192 cave-band bricks per seed, ~21 holding a cave, every voxel
  equal on the GPU), `ring_probe`, `gpu_ring_probe` 39, `edit_probe` 11, `player_probe`, `gen_probe`:
  all pass.
- Cost (headless `ring_probe`, every ring on the CPU, rings 0-1 carving while it was tried): worker
  time to build all rings 3.4 s without caves; the first version 18.5 s (every voxel hashed 4 noises),
  then 13.1 s (centre + slope bounds), 7.1 s (rows along x, one blend a voxel). Ring 0 at 5 cm:
  8,051 -> 11,028 mixed bricks (11.8 -> 13.7 MB).
- Fly pass 2026-12-10 02:10-02:22 (peak 97.1 C, not held back): capped, GPU default: **0 dropped**,
  GPU generation 1.48 ms mean, p99 3.8; uncapped with every ring on the CPU: 41.1 s of worker time
  over the flight (33.4 s without caves), p99 16.8 ms.
- The GPU cave code is compiled out while the GPU rings carve none: present but unused it cost ~40%
  of the sector pass (registers).

## 2026-12-10: Phase 2: terrain editing (dig, place, paint, save / load)

Plan: [EditPlan.md](EditPlan.md), steps 1-3 done, step 4 measured. Scene: `scenes/rings.tscn`.

### What runs

- **Edit log** (`core/edit_ops`, PerfAndVisuals D9): ordered ops (sphere or box; carve, fill or
  paint) in integer level-0 voxels. The world is the generator plus the ops in order; an op applies
  to a voxel of any ring by the voxel's centre, identically on the CPU and the GPU.
- **Every ring shows edits.** CPU rings apply a new op in place on the main thread (ring 0 always;
  all rings with the CPU setting) and to every sector they generate later (workers take a log
  snapshot; a commit catches up ops made while it was built). GPU rings regenerate the sectors an op
  touches with the op applied (a sector queued for several ops goes once and carries all of them);
  placed voxels raise the column heights the march skips by.
- **Collision follows:** ring 0 sectors an op changes are rebuilt by the terrain collision like
  regenerated ones (a player standing where a crater is dug falls in).
- **Tools** (`EditTool`, `scripts/edit/`): with the mouse captured, left button digs, right places,
  middle paints (held: repeats every 0.12 s), wheel sets the radius (0.25-4 m), 1-4 the material
  (dirt, rock, sand, snow). The target is the first solid voxel of ring 0 along the view (a CPU ray
  walk, no read-back), up to 20 m. Placing never buries the player. A crosshair while captured.
- **Save / load:** F8 writes the log to `user://edits.bin` (36 bytes an op), F9 loads it and rebuilds
  the rings. The CPU / GPU switch keeps the edits.
- F1 overlay: an "edit" line (radius, material, last op ms, ops).
- Probes: `edit_probe` (11, headless, CPU rings: every ring equals generator + ops after ops, moves
  and a reload; the crater fall; the ray), `gpu_ring_probe` (39: adds GPU rings after ops, sampled on
  the GPU). Pass: `res://scenes/rings.tscn -- --edit [--no-vsync] [--cpu-gen]`
  (tools/shots/edit_pass.gd: one ~100k-voxel op every frame for 10 s, digging and placing).

### Measurements (2026-12-10 01:40-01:50, editor closed, peak 93.1 C, not held back; RAM >= 5.3 GB)

Main-thread cost of a 100k-voxel op (`edit_probe`, headless): **1.7 ms** with ring 0 on the CPU
(GPU generation), 2.3 ms with every ring on the CPU.

Edit gate pass, one ~100k-voxel op EVERY frame (7x the tool's repeat rate):

| | GPU generation (default) | CPU generation |
|---|---|---|
| Capped (as played) | **0 dropped** (600 frames in 600 vblanks); op 1.42 ms mean, max 1.83; GPU regeneration 3.7 ms mean, max 6.4 | 0 over 20 ms beyond vsync jitter; op 1.64 ms mean, max 2.6 |
| Uncapped | 916 frames, mean 10.9 ms, p99 18.1, **5 over 20 ms** (max 31.2); regeneration 4.9 ms mean, max 15.9 | 1415 frames, mean 7.1 ms, p99 9.9, **max 11.8, none over 20 ms**; op 2.6 ms mean |

(The 01:40-01:47 runs overlapped another project's headless probe; the final GPU runs at 01:49-01:50
did not, peak 73 C.)

**Gate (SystemDesign 12):** 100k voxels in one frame with no frame over 20 ms: **met as played**
(no dropped frame with an op every frame) and uncapped on the CPU setting; uncapped on the GPU
setting 5 of 916 frames went over 20 ms under that unrealistic op rate. Edits visible at every
ring: probed (CPU and GPU rings).

The first GPU version scanned every op of a sector for every voxel (a ring-7 sector sees the
whole log): 9.1 ms of regeneration a frame and a 44 ms frame. Per-brick op lists (collected in
shared memory, back in log order) and coalescing queued edit jobs brought it to 3.7 ms.

### Not done yet (known)

- Ops apply in the frame they are made, whatever their size: a 12 m crater is ~156 ms with every
  ring on the CPU (fine with GPU generation: ring 0 only). Big ops should be spread over frames.
- GPU regeneration is a whole sector per op; one slow sector is still the frame's floor (the
  latency-bound sector pass, GpuGenPlan.md).
- Every GPU sector job scans the whole log for its ops: a spatial index when logs get long.
- No per-voxel deltas (the user painting single voxels, settled debris): a later op kind.
- The simulation region (D15) is still ring 0 (51 m), not 192 m.

## 2026-12-09: GPU terrain generator, step 4: a setting, a time budget, a heights cache

Plan: [GpuGenPlan.md](GpuGenPlan.md), done. GPU generation is now the default.

### What runs

- **Setting "terrain_gen"** (CPU / GPU, default GPU; F7 in the F1 overlay cycles it, in memory
  only): who generates rings 1+. Switching while running rebuilds the rings and the collision
  (`RingScene._switch_generation`): a new `VoxelRings` given to the same renderer, which sees a new
  generation number (now unique over every ring set) and reallocates its pools for the new layout;
  the player keeps its place and waits for the collision as at a spawn. The rings build again in
  about a second. `--cpu-gen` / `--gpu-gen` choose it for one run (passes, A/B). If the generation
  shaders do not compile on the device, the scene falls back to the CPU with a warning.
- **A GPU time budget** instead of a sector count: `VoxelRings.gpu_gen_ms` (2 ms a frame in play).
  The renderer's timestamps carry the sector count of the frame they timed ("VoxelGen end N"), the
  rings keep a running cost per sector from them (up fast, down slowly), and each frame sends
  budget / cost sectors, 16 to 256. While loading: 2048 a frame, no budget.
- **Column-heights cache on the GPU** (`BUF_GEN_SCRATCH`, gpu_layout.h): the heights pass keeps each
  sector column's 18 x 18 heights per brick column, tagged with the column it holds, per GPU ring
  and toroidal column slot. A vertical move finds its columns there and only rewrites the height
  pyramid cells; a horizontal one computes the new columns. 37.6 MB for 7 rings (was a 5.4 MB
  per-chunk scratch).
- F1 overlay: "terrain generation: CPU / GPU" line with the budget and cost per sector.
- Fly pass: follows the setting (GPU by default), `--cpu-gen` for the comparison, `--mountains` for a
  60 s flight from the highest ground within 40 km; reports GPU generation p99, the sector budget
  range and the most pages in use.
- `gpu_ring_probe` adds the switch: all-CPU then GPU again on the same renderer, each time the
  renderer takes the new layout, every ring matches the generator and collision is rebuilt from
  the new ring 0.

### Measurements

Fly passes 2026-12-09 17:56-18:08, Legion Go Low, editor closed, each run started on a quiet
machine under 80 C. 18:01-18:08 **peak 83.1 C, not held back**, nothing else running. The capped GPU
run at 17:56 started as another project's gate ended and the machine was still hot (held back until
17:56:27): its numbers are unreliable and match the clean mountain run anyway.

| | CPU (`--cpu-gen`) | GPU (default) |
|---|---|---|
| Uncapped, 1 km, 20 s: frames | 3410, mean 5.87 ms, p99 15.6, max 22.4 (8 over 20 ms) | 3498, mean 5.72 ms, p99 14.1, max 18.5 (none over 20 ms) |
| Uncapped: rings update (main thread) | 0.41 ms mean, max 13.3 | **0.10 ms mean**, max 3.4 |
| Uncapped: GPU generation | - | **0.29 ms mean** a generating frame (255 sectors), p99 3.0, max 4.6 |
| Uncapped: CPU worker time | 33.4 s | 9.3 s (ring 0) |
| Mountains, capped, 3 km, 60 s: dropped | 0 (60.0 fps) | 0 (60.0 fps) |
| Mountains capped: rings update | 0.68 ms mean, max 8.1 | **0.20 ms mean**, max 2.0 |
| Mountains capped: GPU generation | - | 1.63 ms mean a generating frame (109 sectors), p99 3.7, max 9.6 |
| Mountains capped: uploads | 826 MB | **107 MB** |
| Mountains capped: CPU worker time | 39.7 s | 14.9 s |
| CPU voxel data / GPU pools | 58.5 MB / 209 MB | 0.5 MB / 239 MB |

- **GPU pages, sized:** the mountain flights used at most brick 3,139 / 5,250, leaf 5,780 / 9,800,
  payload 7,429 / 11,900 (60%, 59%, 62%): the same peak as the flat flight and the probe, so the
  sizes stay; no overflow anywhere.
- **Heights cache** (A/B, capped, cache off by a shader edit): heights pass 0.28 ms a generating
  frame without, 0.10 ms with.
- **Sector pass:** the leaf loops (shape, fill choice, byte offsets, sector node) were one thread
  walking 64 leaves; one thread per leaf now. Capped: generation 2.24 -> 1.60 ms mean, p99 5.1 ->
  3.8, max 12.4 -> 7.4 ms; `gpu_ring_probe` moves 1.72 -> 1.23 ms mean.
- By pass (capped, mountains): heights 0.11, free 0.02, sectors 1.65, settle / pyramid / upload
  < 0.01 ms. The sector pass is the long pole (GpuGenPlan.md, "After step 4").
- The first budget (ms per sector) spiralled down to 16 sectors a frame and generated every frame
  (sector cost is latency, not count); replaced by scaling the last frame's count (at least 64).

### Not done yet (known)

- A generating frame at the vsync clock can still take up to ~10 ms of GPU (one slow sector: a
  workgroup walking 64 mixed bricks). No frame dropped in any flight; splitting the sector pass is
  the next step if it shows.
- Switching the setting rebuilds everything (about a second of loading), including ring 0.

## 2026-12-09: GPU terrain generator, step 3: rings 1+ generated on the GPU

Plan: [GpuGenPlan.md](GpuGenPlan.md). Behind a flag for now: `res://scenes/rings.tscn -- --gpu-gen`
(the property `VoxelRings.gpu_from_ring`, 0 = off; step 4 makes it a setting). Without the flag
everything runs as before.

### What runs

- **Ring 0 stays on the CPU** (physics, collision and later edits read it); rings >= `gpu_from_ring`
  are generated on the GPU and have no CPU copy. The CPU still decides what to generate: ring moves
  queue sector jobs (`RingSet::take_gpu_jobs`) instead of worker jobs, and the main thread sends
  them as chunks (<= 256 sectors) in the same ordered upload stream as the window changes, so the
  shrink / regenerate / grow protocol is unchanged and nothing is read back.
- **Pools split** (`GenLayout`, gpu_layout.h): the low part of each pool is the CPU packer's (ring 0),
  the high part is pages the GPU allocates from: brick pages of 64 slots, leaf pages of 256 entries,
  payload pages of 2048 uints, each from an atomic free stack in a state buffer. Refs are fixed:
  64 per GPU sector slot (a page per brick slot was the first try: deep sectors of uniform rock
  bands ran the brick pages out). Each slot records its pages so the next regeneration returns them.
- **Passes per chunk** (`shaders/gen_passes.glsl`, `gen_sectors.glsl`), in the compositor callback
  before the march: column heights (18 x 18 per brick column, with min / max) and the level-0 height
  pyramid cells; free the slots' old pages; **one 256-thread workgroup per sector**: classify each
  brick from its column's range, values from the bit-exact generator, leaf masks, full one-value
  leaves, fill value, a hashed palette, voxel bytes, pages popped, refs and the sector node; settle
  the stacks; rebuild the height pyramid of the rings touched.
- Out of pages: the brick is drawn magenta and a counter goes up (read asynchronously when the F1
  overlay asks; never in play otherwise).
- Budget: `gpu_sectors_per_frame` (2048 while the rings load, 128 in play).
- F1 overlay: a "GPU generation" line (sectors, GPU ms, pages free). Fly pass `--gpu-gen` reports the
  generation cost.
- Probe **`gpu_ring_probe`** (windowed, 23 checks): ring 0 is CPU, rings 1-7 GPU; voxels sampled on
  the GPU (a probe-only shader and read-back) equal `gen_voxel` in every ring, at the start and after
  four camera moves; no page overflow; the CPU part does not overflow.

### Measurements

Fly pass (1 km at 50 m/s, 20 s, Legion Go Low), 2026-12-09 11:08-11:10, editor closed, no other
Godot runs, heat avg 82 C, **peak 90.1 C, not held back**, RAM >= 4.2 GB free. Each pair run back to
back, CPU generation vs `--gpu-gen`:

| | CPU (all rings) | GPU (rings 1+) |
|---|---|---|
| Uncapped frames | 3071, mean 6.51 ms, p99 15.1, max 19.2 (3 over 17.5 ms) | 3080, mean 6.49 ms, **p99 9.6**, max 17.4 (none over 17.5 ms) |
| Uncapped march / GPU frame | 3.20 / 5.70 ms mean | 2.99 / 5.68 ms mean |
| GPU generation (uncapped) | - | **0.67 ms mean** in the 759 frames that generate, max 4.2 (128 sectors a frame, 97,152 sectors) |
| Capped (vsync, as played) | 0 dropped (60.1 fps) | 0 dropped (60.1 fps); generation 1.9 ms mean, max 9.9 at the lowered clock |
| Rings update, main thread (uncapped) | 0.39 ms mean, max 15.6 | **0.12 ms mean**, max 2.9 |
| Rings update, main thread (capped) | 0.79 ms mean, max 8.3 | 0.21 ms mean, max 2.4 |
| CPU worker time over the flight (uncapped / capped) | 28.2 s / 15.7 s | **9.3 s / 5.6 s** (ring 0 only) |
| Uploads | 305 MB (97 KB a frame) | **38 MB** (ring 0 and window changes) |
| CPU voxel data | 51.7 MB | **1.7 MB** (ring 0) |
| GPU pools allocated | 209 MB | 207 MB |

GPU generation moves the cost of rings 1+ off the CPU (worker time down two thirds, main-thread
spikes from packing gone, uploads down 8x, CPU memory down 50 MB) for under 1 ms of GPU a busy frame
uncapped. The march and the frame are the same within noise. Rings build from nothing in about the
same time (0.9-1.1 s both ways).

`gpu_ring_probe` (moves of 256 sectors a frame): 1.73 ms mean, 5.1 max a frame (~0.007 ms a
sector); pages used at most: bricks 3,214 / 5,250, leaves 5,882 / 9,800, payload 7,516 / 11,900.

### Not done yet (known)

- No setting yet (step 4): the flag is a command line switch.
- Vertical moves regenerate the column heights (the CPU path caches them).
- A busy frame at the vsync clock can spend up to ~10 ms generating (128 sectors); no frame was
  dropped, but the play budget may need to come down or be set in ms instead of sectors.
- Pools for the GPU part are sized from the probe's peak (brick pages 61%, leaf 60%, payload 63%
  used at most); not yet from a long flight over the mountains.

## 2026-12-08: GPU terrain generator, step 2: the GLSL port is bit-exact

Plan: [GpuGenPlan.md](GpuGenPlan.md). `shaders/terrain_gen.glslinc` ports `core/terrain_gen`
(hash, value noise with 64-bit products, floor division, heights, classify, fill) and
`shaders/gen_dense.glsl` fills one dense 16^3 brick per 256-thread workgroup. Nothing in the game
uses it yet: rings are still generated on the CPU (step 3 is GPU slab generation for rings 1+).

- `gpu_gen_probe` (windowed, local RenderingDevice; a read-back is fine in a probe): seeds 7 and
  1234567, 544 bricks each over levels 0-7 (surface, above, below, deep, and columns out to
  +-100 km with negative coordinates), about 62% mixed. **Every voxel equal** to
  `VoxCore.gen_brick_dense` (classify_brick + fill_brick). 9-13 ms per 544 bricks including
  upload, sync and read-back (not a cost figure for the game).
- Heat during the run: avg 92 C, peak 97.1 C, not held back; another project's headless probes
  were running.

## 2026-12-08: Phase 2 step 1: the player walks on the voxel terrain

Scene: `scenes/rings.tscn` (open it and run it: F6 in the editor; the project's main scene is still
the Phase 0 test world). Handoff: [Handoff-Phase2.md](Handoff-Phase2.md), priority 1.

### What runs

- **Our own Jolt world** (`core/physics_world`, `VoxelPhysics`): a `JPH::PhysicsSystem` with shared
  layers (`core/physics_layers.h`), separate from Godot's physics.
- **Terrain collision as box compounds per sector** (PerfAndVisuals D16): sectors overlapping the
  region around the player (capsule + 1.5 m, 2 m down, 3.5 m up) get a static Jolt body. The main
  thread reads the sector's occupancy from ring 0's masks (`World::sector_occupancy`, 32 KB of bits,
  no payload decode), a worker (2 threads, below normal priority) decomposes it into greedy boxes
  (`core/occupancy`: exact cover, disjoint) and builds a `StaticCompoundShape`, the main thread adds
  the body. Sectors more than 6.4 m from the region are dropped. A sector the rings regenerate is
  rebuilt (the old body stays until the new one is in). Nothing waits on a worker; snapshots are
  budgeted (1 ms a frame). Collision follows the player only while walking.
- **The player** (`PlayerController`, `scripts/player/`): a Jolt `CharacterVirtual` capsule (1.8 m,
  radius 0.3 m, eyes at 1.65 m): WASD (camera-relative), Shift run (9 m/s, walk 4.5), Space jump
  (~1.2 m), steps up to 35 cm walked up with the eye eased over them, slopes up to 50 degrees,
  steeper ground slides; enhanced internal-edge removal so the box edges inside flat ground do not
  catch. While the collision around it is not built (spawn, leaving no-clip far away) the player
  waits where it is instead of falling.
- **No-clip** (V): the free-fly camera's controls. Leaving no-clip puts the feet under the camera;
  inside terrain the player is moved up to the first free spot (`unstick`, 10 cm steps).
- **Mouse:** click captures it (Esc frees it); holding the right button still looks as before.
- F1 overlay: a player line (mode, speed, ground, step ms, collision sectors / bodies / boxes).
- Probe `player_probe` (7 checks); pass `res://scenes/rings.tscn -- --walk [--no-vsync]`
  (`tools/shots/walk_pass.gd`).

### Measurements

Headless (`player_probe`, 2026-12-08 ~09:30, other chats' probes running: indicative only):

| | |
|---|---|
| Box decomposition, generated surface sectors (40) | **~1,270 boxes per sector** (max ~1,810); XZY (terraces) and XYZ (walls) give the same count; 0.06-0.10 ms per sector |
| Occupancy read from the masks | 0.014 ms per sector |
| Build on a worker (boxes + Jolt compound) | 0.15 ms per sector (163 builds, 406 boxes mean incl. small ones) |
| Player step (`CharacterVirtual::ExtendedUpdate`) | **0.089 ms mean**, 0.92 ms max (1,200 steps walking over hills) |
| Collision kept while walking | ~34 sectors, 26 bodies, ~15,700 boxes |
| Synthetic course | settles at y 0.000; climbs the 30 cm step to 0.300; stops at the wall at x 4.68 (capsule radius + padding from 5.0); walks the 27 deg slope to 2.000 m; stops at the foot of the 63 deg slope; unsticks from 1 m inside the floor to 0.000 |

Windowed walk pass (`--walk`), 2026-12-08 09:53-09:54, Low preset, run at 9 m/s with turns and jumps
for 20 s. Machine warm (avg 82 C, **peak 95.1 C, not held back**, RAM >= 2.8 GB free); other chats'
headless probes ran, and the user's editor opened during the uncapped run: **indicative only**.

| | Capped (vsync) | Uncapped |
|---|---|---|
| Frames | **1201 in 1200 vblanks: 0 dropped** | 4021, 4.97 ms mean, p99 8.7 (max 58: editor opening) |
| Player step | 0.072 ms mean, max 1.8 | 0.099 ms mean, max 0.86 |
| Collision upkeep (main thread) | 0.019 ms mean, max 0.50 | 0.008 ms mean, max 0.68 |
| Collision builds (worker) | 350, 0.14 ms each, 388 boxes mean | 293, 0.23 ms each |
| Frames waiting for collision | 0 | 0 |
| Lowest feet - ground under the centre | -0.00 m | -0.00 m |

### Not built yet (known)

- Collision reads **ring 0** (5 cm, 51 m cube centred on the camera): enough for the player. Bodies
  farther away (islands, debris, machines) will need the editable full-res simulation region (D15),
  which will become the collision's voxel source.
- Positions are 32-bit floats in Jolt (and Godot): ~8 mm precision 100 km out. Fine near the spawn;
  a floating origin (or Jolt double precision) later if play goes that far.
- The player has no body in the Jolt world yet (`mInnerBodyShape`), so future rigid bodies will not
  be pushed by it; the player is invisible (first person).
- The project's main scene is still `scenes/main.tscn` (the Phase 0 test world): the user's
  uncommitted `project.godot` is left alone.

## 2026-12-07: Phase 1 (terrain generation and LOD rings): gate met for flight

Plan and decisions: [Phase1Plan.md](Phase1Plan.md). Scene: `scenes/rings.tscn` (the Phase 0 test
world stays in `scenes/main.tscn`).

### What runs

- **Generator** (`core/terrain_gen`): 2.5D, integer-only fixed-point value noise (hills, mountains
  under a low-frequency mask, -74..+526 m over +-100 km), grass / dry grass / snow (above ~420 m) /
  cliff (steep) surface, 0.8 m dirt, strata bands; generates any ring level at its own resolution
  (3/8 occupancy rule, fine octaves dropped). 70 ns per height, 39 us per brick.
- **LOD rings** (`core/rings`, `VoxelRings`): 8 cubes of 16^3 sectors, 5 cm to 6.4 m voxels, a
  3.3 km view radius, toroidal slots. Built on worker threads (below-normal priority, near rings
  first, 12 threads), committed and packed on the main thread within time and byte budgets, never
  waited on. Moves: shrink the render window, regenerate the slab, grow it back (in the same ordered
  upload stream), with hysteresis; column heights cached so vertical moves reuse them.
- **Ring march** (`shaders/voxel_rings_march.glsl`): the finest ring holding each point, ring
  boundaries jittered per pixel (0 or 1 sector) for TAA to blend; exposed faces only, column skip
  clamped to each ring's window, node cache; Godot's own Environment fog applied with Godot's formula
  so voxels, meshes and sky fade together and the last ring's edge is hidden. Debug view "Rings".
- Settings: Fog (Off / Light / Normal, F6). Probes: `gen_probe` (16), `ring_probe` (16), passing.
  Flight pass: `res://scenes/rings.tscn -- --fly [--no-vsync]` (tools/shots/fly_pass.gd).

### Gate measurement, 2026-12-07 08:44-08:45

Legion Go, Low (1280 x 800, scale 0.67, FSR2, internal 857 x 536), 8 rings (3.3 km), fog Normal.
Editor closed, no other Godot runs, warm (avg 74-77 C), **peak 88.1 C, not held back**, RAM >= 4.9 GB
free. Flight: straight 1 km at **50 m/s**, 30 m above the highest ground ahead, 20 s.

| | Capped (vsync, as played) | Uncapped (full GPU clock) |
|---|---|---|
| Frames | **1199 in 1200 vblanks: 1 dropped (59.9 fps)** | 3431 (5.83 ms mean, p99 13.2, max 25.3) |
| Primary march | 7.08 ms mean (lowered clock) | **2.74 ms mean**, max 8.9 |
| GPU frame | 11.16 ms mean, max 15.6 | 4.83 ms mean, max 13.8 |
| Rings update (main thread) | 0.64 ms mean, max 6.9 | 0.37 ms mean, max 11.5 |
| Streaming | 929 ring moves, ~300 MB uploaded (~250 KB/frame), never more than 1 MB a frame | |

Static views (uncapped): near 2.3 ms, horizon 2.5, high 1.9 ms march. Rings build from nothing in
1.4 s. Voxel data ~51-81 MB for 8 rings (GPU pools allocated 209 MB, live ~55-88 MB, no overflow).

**Gate (SystemDesign.md 12):** 60 fps on Low with a 3 km view at 50 m/s: **met** (1 dropped frame
in 20 s). No visible ring lines: rings switch at a jittered boundary and the ring debug view shows
smooth bands; not yet checked by a probe. Generation within budget: workers keep up (the main
thread's share is 0.4-0.6 ms a frame).

### Phase 1 not built yet (known)

- Physically based sky / aerial perspective LUTs (V3): Godot's procedural sky + fog stand in.
- Dynamic resolution (R16), beam pre-pass (R9): not needed for the gate so far.
- GPU generation (D13) and the bit-exact GPU port of the generator (D12 is CPU-only for now).
- Caves (3D noise bands), streaming feedback (D14), the editable full-res simulation region (D15).
- Ring transitions are not measured by a probe; "no visible lines" is by eye.
- Uniform sectors under the ground are generated but never drawn; a camera deep inside terrain in
  the ring scene costs as in Phase 0 (rays skip solid until air).
- Pools are sized by hand (209 MB) instead of from measurement.

## 2026-12-06: Phase 0 (foundations) built

### What runs

- **Build:** Godot 4.6.2 Forward+ (Vulkan) shell, `voxcore` C++20 GDExtension built with
  `python -m SCons` from `gdextension/voxcore` (godot-cpp pinned to brickcity's 9ae37ac; JoltPhysics
  v5.7.0 compiled in, objects in `gdextension/voxcore/build/`). AVX2 is on (the Z1 Extreme is Zen 4).
- **Core world** (`src/core`, no Godot headers): sparse 64-tree, sector 64^3 -> brick 16^3 -> leaf
  4^3 -> 5 cm voxel, 64-bit masks, popcount-packed children, uniform sectors / bricks / leaves, a
  per-brick fill mask (full leaves of the brick's main value cost nothing), 1-byte palette indices
  with a per-brick palette (RGB565 + material) and a direct 3-byte mode past 256 entries, masks kept
  apart from payload. get / set, fill and carve with box and sphere, dirty-brick tracking, memory
  accounting. The GPU layout is in `src/core/gpu_layout.h`, mirrored in `shaders/voxel_layout.glslinc`.
- **Upload ring:** `GpuPacker` turns dirty sectors into coalesced byte ranges of six fixed-size GPU
  pools (size-class allocators, deferred frees), byte-capped per frame (64 MB while loading, 2 MB
  in play); the renderer applies them with `buffer_update` at its next frame. No read-backs.
- **Renderer:** `VoxelRenderer`, a C++ `CompositorEffect` at `POST_OPAQUE`: primary march compute
  (8x8 Morton tiles, top grid -> sector -> brick -> leaf -> voxel with `uvec2` masks, step cap with
  sky fallback) writing colour, device depth, normal and velocity; a raster composite into Godot's
  colour + velocity + depth. Shading: sun N.L + sky/ground ambient + hashed per-material variation.
  Debug views: shaded, step heat map, normals, depth, albedo, motion.
- **Test scene** (`scenes/main.tscn`): the 256 x 51.2 x 256 m test world at 5 cm (noise hills,
  grass / dirt / six rock strata, a stepped quarry showing the strata, a hollow brick building with
  floors, door and windows, five concrete columns up to 45 m), a free-fly camera (right mouse looks,
  WASD/QE, Shift fast), a Godot test cube half sunk in the ground, the F1 overlay (F2 debug view,
  F3 upscaler, F4 step cap), and the settings scaffold (render scale, upscaler, step cap, debug view;
  tests run on defaults and never save).
- **Probes:** headless `jolt_probe` (3 checks), `world_probe` (24), `edit_timing_probe` (3), all
  passing in the main folder; windowed `render_spike_probe` (9) and `gpu_caps_probe` (9), passing.
  Measurement pass: `res://scenes/main.tscn -- --bench` (tools/shots/bench_pass.gd).

## Phase 0 spike answers

Answered 2026-12-06 on the Legion Go (Z1 Extreme, AMD driver 32.0.23044.19, Vulkan 1.4.344, Godot
4.6.2, Forward+). Probes: `tools/probes/render_spike_probe.gd` and `tools/probes/gpu_caps_probe.gd`
(both windowed, run from a worktree with `override.cfg`). Pictures: `shots/spike_*.png` (not committed).

| Spike | Answer | Date / commit |
|---|---|---|
| Depth into Godot's frame | **Works, at `POST_OPAQUE`.** The compute march writes colour, device depth, normal and velocity to our own storage images; a raster pass draws one full-screen triangle into a framebuffer of Godot's own colour + velocity + depth textures (`FramebufferCacheRD`), writing `gl_FragDepth` with a `GREATER_OR_EQUAL` test (Godot uses reverse Z) and discarding sky pixels. `PRE_OPAQUE` cannot work: Godot's opaque pass clears colour (`render_forward_clustered.cpp`, `DRAW_CLEAR_COLOR_ALL`). At `POST_OPAQUE` meshes are already in the depth buffer, so the depth test settles both directions, and Godot's sky (drawn after) only fills depth-0 pixels. Probe: a cube behind a voxel wall is hidden where the wall is in front, a cube in front covers the wall, sky stays. Godot's depth texture is `D32_SFLOAT_S8_UINT` with no storage bit, so compute cannot write it directly: the raster pass is required. | 2026-12-06, p0-spikes |
| Motion vectors / velocity buffer | **Writable.** `RenderSceneBuffersRD.get_velocity_texture()` is `R16G16_SFLOAT` with colour-attachment and (Forward+) storage usage; `CompositorEffect.needs_motion_vectors = true` guarantees it. We write it as the composite's second colour attachment. Format, from `scene_forward_clustered.glsl`: `motion = prev_uv - cur_uv`, `uv = (clip.xy / clip.w - taa_jitter) * 0.5`, with current and previous matrices and jitter read from Godot's own scene-data UBO (`RenderSceneDataRD.get_uniform_buffer()`, layout copied in `shaders/scene_data.glslinc`). Under FSR2 Godot clears velocity to a (-1, -1) "derive from depth" sentinel after the opaque pass; our explicit vectors replace it for voxel pixels (needed later for moving voxel bodies). Probe: during a pan the voxels' mean vector (1.84 internal px/frame) matches the camera motion (1.28 px at sample points nearer the wall); Godot's motion-vector debug view shows them as explicit (yellow). FSR2 stays the default upscaler. | 2026-12-06, p0-spikes |
| CompositorEffect from C++ | **Works.** `VoxelRenderer : CompositorEffect` in godot-cpp overrides `_render_callback`; shaders are GLSL compiled at runtime with `shader_compile_spirv_from_source` (our own `#include` expansion; `shaders/` has a `.gdignore` so the editor does not import them: an export will need them added as non-resource files), uniform sets come from `UniformSetCacheRD` each frame, pipelines are made once (the composite's again only if the framebuffer format changes). Cost: the callback's CPU time is 0.08 ms; the composite pass 0.12-0.43 ms GPU at 857 x 536 (editor open, unreliable). GPU timing uses `RenderingDevice.capture_timestamp` (results in ns, of an earlier frame, no stall); step statistics use `buffer_get_data_async` (no stall) only while gathering is on. | 2026-12-06, p0-spikes |
| Storage buffer limits on Z1 Extreme | **One buffer: 2 GiB** (created, last uint written and read back at 0.5, 1 and 2 GiB - 16 B). vulkaninfo: `maxStorageBufferRange` 4 GiB but `maxBufferSize` and `maxMemoryAllocationSize` 2 GiB, and `storage_buffer_create` takes a uint32 size anyway. **Memory:** device-local heap 5.23 GiB with a driver budget of 4.97 GiB (it is system RAM: the BIOS carve-out is 512 MiB), plus a 2.62 GiB host-visible heap. Sizing rule: each pool (sectors, refs, bricks, leaf masks, leaf data, payload) under 2 GiB (`VoxelWorld.set_gpu_capacity` clamps); all voxel pools together well under ~1.5 GiB on Low, because the same RAM feeds the CPU world and the game. Other limits: push constants 256 B, compute shared memory 32 KiB, 1024 invocations per group. | 2026-12-06, p0-spikes |
| int64 / subgroups in shaders | **Both work.** Godot enables `shaderInt64` when the device has it (it does); a shader with `GL_ARB_gpu_shader_int64` compiles and gives right answers. Subgroups: size 64 in compute (32-64 supported with size control), ballot works; vulkaninfo lists basic, vote, arithmetic, ballot, shuffle, clustered and quad ops. The march keeps `uvec2` masks + `bitCount` for now (portable; no measured reason to change); an int64 variant is a candidate for a later timing comparison. | 2026-12-06, p0-spikes |

## Measurements

### Phase 0 gate, 2026-12-06 11:05-11:06 (commit 0dc04c3)

Legion Go (Z1 Extreme), Low preset: 1280 x 800 window, render scale 0.67 (internal 857 x 536),
FSR2, step cap 256, vsync on. **Editor closed.** Machine warm (a warm-up run just before), 73 C
average, **peak 85.1 C, not held back** (heat_sum.py 11:05-11:06: no 99 C sample, passive 100 %, no
throttle reason). Other runs: none at the start; another chat's headless brickcity probe started near
the end. The numbers match two earlier runs that day within 1 %, so they are taken as reliable.
Free RAM never under 4.1 GB. Each shot: 60 warm-up frames, then 180 measured.

| Shot | Primary march GPU ms (mean / max) | GPU frame ms (mean / max) | Steps per ray (avg / max) | Rays that hit |
|---|---|---|---|---|
| spawn (3 m up, toward the building) | 5.74 / 5.93 | 9.24 / 9.53 | 38.5 / 256 | 73 % |
| building (corner view, 3 m up) | 5.76 / 5.97 | 9.15 / 9.51 | 38.0 / 256 | 58 % |
| quarry (looking down into it) | 4.68 / 4.90 | 8.22 / 8.86 | 28.9 / 256 | 100 % |
| grazing (1.7 m up, across the whole world) | 7.57 / 7.84 | 10.90 / 11.33 | 51.8 / 256 | 52 % |
| overview (45 m up, over the world) | 7.77 / 8.33 | 10.99 / 11.76 | 49.8 / 256 | 53 % |

Frame time is vsync-bound at 16.67 ms in every shot (worst frame 23 ms). The composite pass takes
0.1-0.4 ms GPU; the renderer callback 0.08 ms CPU.

**Voxel memory (test world):** 2.90 M surface leaves; the GPU encoding is **227.5 MB** (78.5 bytes
per surface leaf, against the design's estimate of ~48); GPU pools allocated 367 MB (headroom 1.3 and
size-class rounding); the CPU world holds 298 MB. 239 k mixed bricks, 1.50 M uniform bricks, 12.0 M
non-empty leaves of which 9.0 M are full one-value leaves. No direct-mode bricks.

**Load:** generation 2.3 s on all threads, upload 228 MB in 1.6 s (64 MB per frame), ready 3.9 s.

**CPU edit cost** (`edit_timing_probe`, headless, another chat's headless probes running, so
unreliable): carving a 100k-voxel sphere at the surface takes 0.56-0.68 ms; packing its dirty bricks
for upload 0.05-0.09 ms (~31 KB).

**Update 2026-12-07 (Docs/MarchExperiments.md):** these gate numbers were taken with vsync on, where
the iGPU lowers its clock, and before the march work. Measured uncapped (full clock), quiet machine,
the default primary march is now **2.12 ms** over the same five shots (base 3.54 ms), within the
2.5 ms budget; capped at 60 fps it reads 5.1-5.2 ms because of the lower clock.

### Known limitations

- **(Resolved 2026-12-07: 2.12 ms at full clock, MarchExperiments.md.)** The primary march was over its budget:
  4.7-7.8 ms against SystemDesign.md 5's 2.5 ms (measured with vsync on). Rays
  over open terrain spend 40-50 steps on average and grazing rays reach the 256-step cap and fall back
  to the sky colour (small sky-coloured specks along the far ridge line in the grazing shot). Phase 1 brings what is
  designed to cut this: the beam pre-pass (R9), the column max-height skip (R8) and the LOD rings
  (R10). An int64-mask variant of the march is untested for speed.
- Memory per surface leaf is 78.5 B, not ~48 B: leaf entries are 12 bytes (mask + data) and many
  surface leaves are half full (32 payload bytes). Candidates: smaller leaf data (16-bit offsets),
  sharing palettes between bricks.
- **No shadows or AO on voxels;** voxels do not receive Godot's shadows and Godot meshes are not
  shadowed by voxels (the cube's shadow shows on nothing). Planned: SystemDesign.md 5 passes 6-7.
- Lighting constants (sky and ground ambient) are set by the scene, not taken from the Environment.
- Perspective cameras only have been tested (the ray set-up supports orthographic in principle).
- Shaders are compiled at runtime from `res://shaders/` (a `.gdignore` keeps the editor from
  importing them): an exported build must include them as non-resource files. A shader error shows
  as `VoxelRenderer: shader compile failed` and nothing is drawn.
- `VoxelWorld.set_voxel` re-encodes a whole brick (~10 us); fine for tools and probes, not for
  per-voxel loops (use fill_box / fill_sphere, which work brick by brick).
- The world is a fixed grid of sectors (80 x 16 x 80 for the test world); the top grid has no
  toroidal addressing yet (Phase 1's rings).
- GPU pools are sized once from the world (`auto_gpu_capacity`); a brick that does not fit shows
  magenta and counts in `gpu_overflows`. Growing them means new buffers and a full re-upload.
- Step statistics and GPU timestamps for the overlay come from an async copy and RenderingDevice
  timestamps of an earlier frame: they lag one or two frames.
- Each worktree's first build recompiles godot-cpp (~1,000 files) through the junction: SCons keeps
  its signatures per checkout. It does not break anything; it costs a few minutes once.
