# The lantern: a light to carry

Asked for on 2026-12-24, so that caves can be pitch black (Handoff-Lighting.md left both for later). Both worlds. **L** lights it and puts it out.

- **What it is:** `Lantern` (`scripts/light/lantern.gd`), a child of the camera: a flame in the left hand, 77 cm from the eye and off to the side, so that
  its shadows show. A ray on the CPU draws it in from a wall before it; inside one it would light nothing. The renderer gets its place in the camera's own axes
  (`VoxelRenderer.set_lamp`), so it moves with the very picture it is drawn in.
- **Its light:** `shaders/voxel_lamp.glsl`, only while it is lit, in two dispatches. LIGHT, before the ambient pass: each pixel's own colour is worked out from its
  ambient light, still whole there, so the marches store nothing for it. ADD, after the sun pass, before the water. Strength 2.2 at the flame (the sun is 1.1),
  half of it at 1.6 m, nothing past 16 m: ring 0 is all round that far.
- **Its shadows:** a ray from each pixel it reaches, through the sun's own walks (`light_ray.glslinc`; `RAY_END` stops it at the flame). Loose pieces cast and
  receive. No noise, nothing to average. Where nothing is thrown back (the flat world, `bounce_light` off) 5% of it goes round corners (`FILL`), so that its shadows are not holes; on the planet none does: a flashlight was seen through whole walls by it.
- **Water:** foam, falls and deep water take the lamp's light from the ground behind them (`lamp_image`'s alpha).
- **Setting `lamp`:** Off, Light, Light and shadows. The last is the default where the graphics card can run ray-traced lighting, else Light.
- **Tests:** `--shadow --part=lamp-check | lamp-steady | lamp-time | lamp-dark | lamp-shots` (`tools/shots/lamp_tests.gd`), both scenes.

## Torches and flashlights (2026-12-31)

Asked for by the user: light in the hand and when put down. On the planet.

- **Items** `torch` and `flashlight` (`data/items.json`, kind `light`: reach, half-strength distance, strength, colour, cone). In either hand they shine; the off-hand leaves the drill in the other. Right-click puts
  one down: on the ground, a torch on a wall too (it falls when its wall is dug away). Right-click one: out, or lit. A left click takes it. Saved with the planet. In survival 10 L of coal and 10 L of rock make 4 torches; a flashlight is made at the
  workbench of glass, copper and iron.
- **`CarriedLights`** (`scripts/light/carried_lights.gd`) hands the renderer the nearest 250 within 400 m (`VoxelRenderer.set_lights`). The setting `lamp` holds for all.
- Not yet: in the flat world; through the multiplayer link.

## Many lights, light thrown back (2027-01-01)

Asked for by the user: cheaper lights, near ones as they were, cheap fallbacks for crowds and far lights, bounce if it can be afforded. On the planet.

- **By tiles:** each 8 x 8 pixels first find the lights that reach them (`voxel_lamp.glsl`).
- **Rays** for a pixel's three strongest lights, as before; two when more than three reach it, one in a crowd (over eight); none for a light under a tenth of the strongest, and none from 25-33 m away on, but for lights in the hand.
- **Shadow maps** for the others (`lights.glslinc`): how far a light comes in 64 x 64 directions (all round, or over its beam) and the glass on the way, 32 KB each, 192 of them. A map is made by 4,096 rays: those in the hand every frame,
  six a frame of those put down just now, moved, or near something dug, else one a frame in turn. They do not know the shade each 5 cm step throws on the next, so they look a little smoother and lighter.
- **The crowd's fallback:** past the eight strongest one light is picked by chance for all the rest; FSR2 averages it.
- **The far fallback:** a light without a map (more than 192) shines without shadows from 25-33 m away on. From 40 m to 3 km each is also drawn as a point of light (`glow.gdshader`).
- **Thrown back:** the bounce rays (`voxel_sky.glsl`) no longer look for lamps' light (a flashlight's spot was met by one ray in many: grain that swam). Each texel looks at 12 places the maps of the 24 nearest lights say are lit (`lamps_thrown`), and sends one ray to one of them. Smoothed over all faces that look the same way near by. With a light lit some 0.45 ms. With a light in the hand its average is short (4 rays while it moves, one every frame; 14 while it does not), or it would drag behind. Setting `bounce_light`.
- **Colour:** through glass, by rays and maps; on water each light's own; lamp light that came down through water has lost what water takes (red first). The open sea's bed does not do that.
- **Cost** (RTX 3070 Ti, the same view before and after): with 3 / 24 / 240 torches close together 1.6 / 4.6 / 6.0 ms before (22 of them lit at most) and 1.2 / 1.0 / 1.2 ms now, all of them lit. Bounce about 0.15 ms.
- **Tests:** `--planet-shots --part=lights` 5, `--part=maps` 5, `--part=crowd` 4.

## The sun in caves (2027-01-02)

Seen by the user: a fog in caves, blots of light on their walls, grain and smears in the sun's shafts. All three were shortcuts:

- **The sun's map** (`voxel_sun_map.glsl`, `sun_map.glslinc`): 256 x 256 rays side by side along the sun's way over 96 m round the camera, every other frame, 0.3 ms: how far its light comes, and a list of the spots that lie under the ground. Each ray
  starts anew where the next finer ring begins, or thin roofs are not there.
- **Shafts** look on it, at the same places every frame: no chance, so no grain, and nothing averaged, so no smear; they begin softly under a roof's edge. Air pass 0.5 -> 0.2 ms.
- **Light thrown back by the sun's spots in caves** is looked for from the spots' side (`sun_thrown`), as the lamps'. Met by chance, one ray in a hundred, they stood as blots on the walls.
- **The sky's light goes on** from the ground a bounce ray meets, by one ray more; and eyes get used to the dark (`dark_eyes.glslinc`): in a cave the little of the day that comes in counts up to four times. Lamps' light does not.
- **The haze** of the planet is lit only where the way to a pixel is over the ground (`atmosphere_dug`): laid over all of it wherever some sky was in sight, it was the fog.
- It does not know the shade one 5 cm step throws on the next: on open ground light thrown back is some 0.03 of the ambient light too bright.
- **Cost of light thrown back** in a cave: 0.7 ms without, 2.0 with (1.4 before this); with a flashlight 2.3. Setting `bounce_light` turns it off. Picture test: `--planet-shots --part=cave_light` (`--bounce-view`: that light alone).

## Light kept by place (2027-01-02)

What the sky pass's rays find in the dark (open sky, light thrown back) is gathered in cells of the world (`shaders/light_cells.glslinc`): 0.3 m wide near by, wider with the distance, one for each way a face looks, 131072 of them in a table by hash (8 MB).
Before, each texel had its own few rays: where one in fifty out of a cave finds the sky that stood as grain, other grain at every step, and a dig anywhere stirred it. Now a picture taken while walking is 3% off the same one standing (16% before in the worst run),
and a dig out of sight changes nothing. A texel whose cells know its light traces a quarter of the rays: in a cave with light thrown back 1.07 ms (1.87), with a flashlight 1.3 (2.4), without 0.40 (0.51). A swung light: half a frame's memory.
The part of thrown-back light that comes "from all round" (ROUND) is gone under the open sky: the ground behind a flashlight shone. Tests: `--planet-shots --part=cave_grain|lamp_back`, 2 each. All of it is compute shaders: no ray tracing hardware is used.

## Lamps' light kept apart; a card told it was too slow (2027-01-02, later)

- **The player's caves were not dark** because `RayWatch` had put the rays off for an RTX 3070 Ti: a card with little to do runs slowly, so the passes looked slow while no frame was late. Without them (Ambient Shade at Corners) caves are as light as open shade and "Pitch
  black" does nothing. It now asks for late frames too, tells the player, and the old mark is not read any more (`Settings.SLOW_KEY`). FILL (light round corners through walls) is gone wherever lamps have shadows.
- **Lamps have a mean of their own in the cells** (`LightCell.lamp`): half a frame to ten frames long, gone at once when none is lit, forgotten where nothing looked for 12 frames. In one mean with the day's, 16% of a flashlight's light stood for seconds after it was put out. The day's part is kept
  without `dark_eyes`, which is the eye's, not the place's. Cells are half as wide for their distance (0.03): light cannot come through 2 m of rock. `--part=lamp_stale` 3.
- **Shafts shook as the sun went round:** the sun map's grid was hung from the planet's middle, so a hair of the sun's turn slid it half a texel. Hung from a place near by: 6.6% of a shaft's light from frame to frame -> 0.1%, as with the sun still. `--part=shaft_still` 1.

## Weak graphics cards

No pass needs ray tracing hardware; AMD runs it (`--gpu-index 1 ... --part=low_end`: the Ryzen 7700X's own Radeon, 2 units, 1280 x 800): 78 ms a frame with everything, 37 with a weak card's defaults, 25 at half the points, 17 at a third.

## Pitch black

- **Setting `cave_dark`:** Pitch black, what sees no sky keeps none of its light (**the default**, the user's choice of 2026-12-24), or Dim, 15%. It needs `ambient_shade` at Corners and
  sky: where that is off by default (graphics built into the processor) caves are as light as open shade.
- **What shone by itself in a cave** and no longer does (`sky_here.glslinc`): water (the sky and sun in it), the flat world's fog, the planet's haze, by the sky the
  most open ground around the pixel sees (`open_around`, 0.03 ms in a cave, nothing outdoors; the haze no more: above): all of that light from a quarter of the half dome on, so open
  water is as it was. By the pixel's own ground alone, notches in the sea's floor put black grain all over the open sea. Haze is also lit when the camera sees the sky.
- **The camera's own sky** is `EyeLight` (`scripts/light/eye_light.gd`): 32 fixed rays on the CPU, one a frame, 20 m long: a roof higher than that counts as sky. The
  bucket in the hand, a Godot mesh, is lit by it and by the lantern.
- **Test:** `--part=lamp-dark` (the hollow, the open ground, the open sea's grain).

Not yet: glints of it on water; glowing voxels (V13).
