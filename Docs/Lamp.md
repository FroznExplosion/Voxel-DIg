# The lantern: a light to carry

Asked for on 2026-12-24, so that caves can be pitch black (Handoff-Lighting.md left both for later). Both worlds. **L** lights it and puts it out.

- **What it is:** `Lantern` (`scripts/light/lantern.gd`), a child of the camera: a flame in the left hand, 77 cm from the eye and off to the side, so that
  its shadows show. A ray on the CPU draws it in from a wall before it; inside one it would light nothing. The renderer gets its place in the camera's own axes
  (`VoxelRenderer.set_lamp`), so it moves with the very picture it is drawn in.
- **Its light:** `shaders/voxel_lamp.glsl`, only while it is lit, in two dispatches. LIGHT, before the ambient pass: each pixel's own colour is worked out from its
  ambient light, still whole there, so the marches store nothing for it. ADD, after the sun pass, before the water. Strength 2.2 at the flame (the sun is 1.1),
  half of it at 1.6 m, nothing past 16 m: ring 0 is all round that far.
- **Its shadows:** a ray from each pixel it reaches, through the sun's own walks (`light_ray.glslinc`; `RAY_END` stops it at the flame). Loose pieces cast and
  receive. No noise, nothing to average. No bounced light: 5% of it goes round corners (`FILL`), so that its shadows are not holes.
- **Water:** foam, falls and deep water take the lamp's light from the ground behind them (`lamp_image`'s alpha).
- **Setting `lamp`:** Off, Light, Light and shadows. The last is the default where the graphics card can run ray-traced lighting, else Light.
- **Tests:** `--shadow --part=lamp-check | lamp-steady | lamp-time | lamp-dark | lamp-shots` (`tools/shots/lamp_tests.gd`), both scenes.

## Torches and flashlights (2026-12-31)

Asked for by the user: light in the hand and when put down. On the planet.

- **Items** `torch` and `flashlight` (`data/items.json`, kind `light`: reach, half-strength distance, strength, colour, cone). In either hand they shine; the off-hand leaves the drill in the other. Right-click puts
  one down: on the ground, a torch on a wall too (it falls when its wall is dug away). Right-click one: out, or lit. A left click takes it. Saved with the planet. In survival 10 L of coal and 10 L of rock make 4 torches; a flashlight is made at the
  workbench of glass, copper and iron.
- **`CarriedLights`** (`scripts/light/carried_lights.gd`) hands the renderer the nearest 22 within 120 m (`VoxelRenderer.set_lights`); the lamp pass goes through them (at most 24 with the lantern), a shadow ray each. The setting `lamp` holds for all.
- **Cost:** lamp pass 0.42 ms with 3, 3.2 ms with 23 standing close together. Test: `--planet-shots --part=lights` 5.
- Not yet: in the flat world; their own colour on water (it takes the lantern's); through the multiplayer link.

## Pitch black

- **Setting `cave_dark`:** Pitch black, what sees no sky keeps none of its light (**the default**, the user's choice of 2026-12-24), or Dim, 15%. It needs `ambient_shade` at Corners and
  sky: where that is off by default (graphics built into the processor) caves are as light as open shade.
- **What shone by itself in a cave** and no longer does (`sky_here.glslinc`): water (the sky and sun in it), the flat world's fog, the planet's haze, by the sky the
  most open ground around the pixel sees (`open_around`, 0.03 ms in a cave, nothing outdoors): all of that light from a quarter of the half dome on, so open
  water is as it was. By the pixel's own ground alone, notches in the sea's floor put black grain all over the open sea. Haze is also lit when the camera sees the sky.
- **The camera's own sky** is `EyeLight` (`scripts/light/eye_light.gd`): 32 fixed rays on the CPU, one a frame, 20 m long: a roof higher than that counts as sky. The
  bucket in the hand, a Godot mesh, is lit by it and by the lantern.
- **Test:** `--part=lamp-dark` (the hollow, the open ground, the open sea's grain).

Not yet: glints of it on water; glowing voxels (V13).
