# Handoff: ambient light that knows what is over it (2026-12-23; closed 2026-12-24)

Read CLAUDE.md first, then this. Background: [Handoff-SunShadows.md](Handoff-SunShadows.md) (done; its walk, tests and
lessons are reused here), SystemDesign.md section 11, PerfAndVisuals.md rows V5, V10, V13, R14, R19, R20.

**Goal:** caves, overhangs, rooms and deep pits get darker the less sky they see, in the flat world and on the planet, and
the corners of voxels get a little contact shade. Today the ambient light is the same everywhere: a cave with no way out is
as bright as open shade, and sun shadows made that easier to see.

**Not in this handoff:** bounce light (R20, V18), lamps and glowing voxels (V13), sky and time of day (V3).

## What is there now

- Ambient = `mix(ground_color, sky_color, up . n * 0.5 + 0.5) * albedo`, no occlusion. It is worked out in
  `voxel_rings_march.glsl`, `voxel_planet_march.glsl` (times `0.15 + 0.85 * day`), `voxel_objects.glsl` (loose pieces) and
  `voxel_planet.glsl` (land past the rings). Colours: `ring_scene.gd` and the constants of `planet_scene.gd`.
- Pass order (`VoxelRenderer::_render_callback`): march, loose pieces, sun shadows, water, planet, composite. A lighting pass
  belongs before the water, so that water, fog on it and haze go over shaded ground.
- With sun shadows on, the march keeps the sun's part in its own image and the colour image holds the rest: **ambient with
  the flat world's fog already mixed in**. So that image cannot simply be darkened: the fog would darken too. With shadows
  Off the sun is in it as well. Occlusion must work with every shadow setting.
- To start a ray: `img_depth_`; the face in `img_normal_`, whose alpha holds the ring level (on the planet the face's axis
  and side too; 255 = a loose piece). `voxel_shadow.glsl` shows how, on both worlds.
- The walks to share: `rings_walk.glslinc`, `planet_walk.glslinc`, `object_grid.glslinc`, all with `WALK_SUN`.
- `blue_noise.glslinc` and `sun_seen()` in `voxel_shadow.glsl`: one ray a pixel a frame, averaged by FSR2.
- Push constants: the planet march's are full (128 bytes). `ShadowPush` has 96.

## What it costs today (RTX 3070 Ti, uncapped, quiet)

| | Flat, `--fly` | Planet, standing |
|---|---|---|
| March | 0.70 ms | 0.49-1.03 ms |
| Sun shadows, Hard or Soft | 0.30 | 0.53-0.84 at 45 degrees, 0.53-1.26 at 16 |
| Whole GPU frame | 1.46 | not measured |

A sun ray takes 9-46 steps when it reaches the sky and 2-21 when something stops it. An occlusion ray can stop after a few
metres, so it should be cheaper than a sun ray. That is a guess until measured.

## Steps (each measured and merged alone)

1. **Done (Status.md, 2026-12-23): nothing had to be stored.** **Keep the ambient part apart**, as the sun's is, and add it back unchanged. The picture must not change, with shadows Off
   and Hard, flat and planet, and neither may the march's time beyond noise. Extra code in the march has slowed it before
   (MarchExperiments.md, rounds 1-2). One idea to try: the sun image's alpha is unused.
2. **Done (Status.md, 2026-12-23), on by default at 50% (the user's choice).** **Corner shade (V5):** from the voxels around the face that was hit. Near only, fading out before voxels are a pixel wide.
   This gives edges and contacts, **not** dark caves.
3. **Done (Status.md, 2026-12-23).** **Sky seen (V10):** a ray a pixel a frame over the face's hemisphere by blue noise, up to a length to be found, averaged by
   FSR2. Loose pieces block and receive. This is the step that darkens caves.
4. **Done (2026-12-23).** **Settle the look with the user**, then the docs.

## Settings (user decision, 2026-12-06)

Every lighting feature is an option in the game with an Off or cheap choice, in both worlds. Ray-traced lighting is opt-in on
Low and Medium, and the game must look right without it.

## Gate (agreed with the user, 2026-12-23)

| | Target |
|---|---|
| Corners | As the voxels around say at 99% of a few hundred points; gone before voxels are a pixel wide |
| Sky seen | Within 0.05 on average of many exact rays, at a few hundred points |
| Extremes | A sealed room sees under 2% sky; open flat ground keeps at least 97% of its light |
| Digging | A hole in a roof shows within 5 frames; a dug hole is 97% final in its first frame (FSR2's own limit, not met: 72-89% in the first frame, 93-98% after five; Status.md, dug holes) |
| Cost | Corners 0.1 ms in both worlds; everything 0.4 ms flat, 0.7 ms on the planet |
| Smoothness | No `--fly` frame over 17.5 ms; under 0.5 of 255 a frame standing still; nothing crawls while walking |

How it ended (Status.md, 2026-12-24): all met but two. **Digging:** a dug hole's first frame is 92-97% final. **Standing still:** one steep view moves 0.62-0.64;
it moves 0.53 without any shade, by FSR2, and no more for its detail with it.

As first proposed:

- **Right:** the share of open sky at a few hundred points against many exact CPU rays from each (`VoxelRings.raycast`). A sealed
  room goes dark, open flat ground keeps its light. A hole dug in the roof shows within a few frames.
- **Cost:** SystemDesign.md gives AO 0.4 ms. Measure it as its own number, on the planet with care: its rays cost about twice
  the flat world's. `--fly` keeps no frame over 17.5 ms.
- **Still:** as steady as now with the camera still (under 0.5 of 255 a frame, `--shadow --part=soft`), nothing crawling while
  walking, and a dug hole does not ghost (97% of its final picture in the first frame today).

## Learned the hard way in the shadows work

- **Look for `ERROR:` in the log before believing a pass.** A push constant of the wrong size makes Godot skip the whole pass,
  and the checks then compare two equal pictures and say ok. Sizes are multiples of 16.
- **A grid of sample points does not see lone wrong pixels.** `--shadow --part=specks` looks at every one.
- **The GPU's `sin` and `atan` are not exact for small angles.** On the planet use `sin_small` and `atan_small`.
- **The composite writes alpha 0 on purpose:** it is FSR2's "do not average here" mask.
- **After a Godot update run `scene_data_probe`.** `scene_data.glslinc` must match the engine that runs.
- **Without FSR2 nothing is averaged:** a ray a pixel then needs a fallback (`scene.data.taa_jitter == vec2(0)`).
- **Half resolution** was wrong on 2-8% of the pixels for hard shadows. Occlusion is smoother, so it may do better (R19).
- An exact ray in a test must start on the ray itself, not lifted off the face.
- Judge pictures with the haze that came back on 2026-12-23. Older ones under Godot 4.8 have hardly any.

## Decided with the user (2026-12-23)

- A sealed cave keeps 15% of its ambient light. **Pitch black (0%) waited for a light to carry**; both came on 2026-12-24 ([Lamp.md](Lamp.md)).
- "Corners and sky" is the default **where the graphics card can run ray-traced lighting; elsewhere Corners, and no sun shadows** (the user, 2026-12-24; `Settings.rays`).
- The ambient colours stay (2026-12-24): they are the drawn sky's own.

As asked before:

- **How dark a sealed cave gets.** Pitch black needs a light to carry, and there is none yet.
- Which setting is the default.
- Whether the ambient colours should change once corners and caves are darker.
