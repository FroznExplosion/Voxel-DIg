# Svet, compared with voxel-dig (2026-12-30)

[IgorKonovalov/Svet](https://github.com/IgorKonovalov/Svet): a Rust voxel engine (wgpu, WGSL compute), MIT or Apache-2.0, pre-alpha,
version 0.102. Read: its README, `docs/nfr.md` (its measurements), ADRs 0008, 0012, 0028, 0042, 0095, 0142 and the far shaders. The user's
source was its Episode 1 video. No code was taken.

| | Svet | voxel-dig |
|---|---|---|
| Voxels | 10 cm, 5 cm in some scenes | 5 cm |
| World | flat, scenes up to a few km | a 2 km-radius planet, and a flat world |
| Storage | chunk 64^3 > brick 8^3: one bit a voxel + a palette in bit planes | sector 64^3 > brick 16^3 > leaf 4^3, a 64-bit mask each + a palette index a solid voxel |
| Near drawing | compute ray march, two levels of skipping | compute ray march, three levels, and a height pyramid over the ground; curved cells |
| Far drawing | **triangles**: five coarser levels (2-4 km) greedy-meshed and rasterised (ADR-0095), then a height field to 20 km | the same march through 6 rings (820 m), then a height map of the whole planet |
| Generation | CPU workers | ring 0 on the CPU, rings 1-5 on the GPU |
| Edits | bits cleared in place, exact counts per material | a log of edits, replayed into any sector built later; exact counts per material (since 2026-12-31) |
| Falling pieces | an integer flood over 0.8 m cells, capped; fixed-point bodies | voxel-exact pieces, Jolt bodies, breaking on impact, water |
| Water | wave and optics shaders | flowing columns with conserved volume, and the sea |
| Light | baked and probe bounce light, coloured glass, fog volumes, clouds, night sky | sun shadows, corner and sky shade, a lantern, one bounce of the sun, clouds, ground fog, coloured glass (since 2026-12-31) |
| The rest | sound with occlusion, network play, an editor | none yet (network play: groundwork) |

**Speed.** Not one test on one machine, so only the size of it: Svet's primary rays 1.4-2.2 ms (RTX 3080 Laptop, from 960 x 540) and
10-11 ms for a whole frame with all its light; ours 0.6-1.4 ms (RTX 3070 Ti, from 857 x 536), far fewer effects. Its streaming misses its own limit
(18.7 ms at the 99th percentile where 1.0 is the budget).

**The video's "zero triangles"** holds near the camera. The far land is rasterised quads: they measured that long grazing rays cost more.
On a planet the ground curves away and the height map takes over at 820 m, so that reason is weak here.

**Taken over, our own way**
- Far voxels lit by the slope's normal instead of the face's (its ADR-0042): PlanetPlan section 23.
- What is in front of the player is built first: rings that lead the camera, the next area's build at low priority.

- (2026-12-31, PlanetPlan section 24) Counts per material from a dig; bounce light, one bounce of the sun by the rays the sky pass already has.

- (2026-12-31, PlanetPlan section 25) Clouds, fog on the ground, coloured glass. Groundwork for network play: [MultiplayerPlan.md](MultiplayerPlan.md).

**Left, for when it is wanted:** sound with occlusion, fog volumes put in a place, network play itself.

**Not worth it here:** 8^3 bricks and two levels (our three levels skip 64 voxels at a time and are measured), rasterised far levels.
