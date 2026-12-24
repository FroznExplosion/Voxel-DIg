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
- **Tests:** `--shadow --part=lamp-check | lamp-steady | lamp-time | lamp-shots` (`tools/shots/lamp_tests.gd`), both scenes.

Not yet: glints of it on water; lamps that stand in the world, and glowing voxels (V13: many lights need lists of them, this pass is for one).
