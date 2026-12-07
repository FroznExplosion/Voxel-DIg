# Notes: Caelix voxel engine (betairylia)

Video: "My Voxel Engine Finally Has Good Lighting - Caelix voxel engine #03"
([watch?v=chsNHzGgtc4](https://www.youtube.com/watch?v=chsNHzGgtc4)). The video itself, its
description and captions could not be read from here; these notes come from the author's public
repositories, read 2026-12-06: [Caelix](https://github.com/betairylia/Caelix) (Unity URP package,
GPL-3.0, archived 2026-11-01, v0.2.0 the last public release),
[Caelix-Renderer](https://github.com/betairylia/Caelix-Renderer) (native Vulkan, C++20, MIT, "vibe
coded" per its README), [Caelix-Core](https://github.com/betairylia/Caelix-Core) (storage) and
[Caelix-physics](https://github.com/betairylia/Caelix-physics) (a fork of Unity DOTS Physics).
The Unity-side source (Runtime/) and the renderer's docs/ folder were not readable.

## What it does

| Area | Caelix | Voxel-DIg today (Phase 0) | Voxel-DIg design |
|---|---|---|---|
| Storage | "VDB-like": sector 16^3 bricks (128 voxels a side) -> dense 8^3 brick, 16-bit block id per voxel (65,536-entry material table). No palettes, no uniform nodes. Renderer record 1096 B per brick (~2.14 B/voxel); test world 1.1 M bricks, ~1.2 GB of records | 64-tree: sector 64^3 -> brick 16^3 -> leaf 4^3, 64-bit masks, popcount packing, uniform sector/brick/leaf, brick fill mask, 1-byte palette index. 228 MB for the 256 m test world, 78.5 B per surface leaf | Same, plus LOD rings |
| Drawing | Hardware ray tracing: Vulkan `RayQuery` over a TLAS of per-group BLASes whose primitives are per-brick AABBs (tight occupied bounds), then a 2-level occupancy DDA inside the 8^3 brick (a coarse byte + 512-bit micro mask). RTX 5080 | Software march in compute: top grid -> sector -> brick -> leaf -> voxel, leaving each empty node through its far face | Same + beam pre-pass, column max-height skip, rings |
| Hidden voxels | A per-brick "finalize" pass marks a voxel alive only if one of its six neighbours is not opaque; enclosed voxels leave the occupancy and the brick AABB | Not done: a ray that starts inside solid stops at once, so underground voxels show when the camera is inside terrain | Not specified (to add) |
| Lighting | Path tracing (1 spp, default 4 bounces), sun NEE, per-brick light records in a light BVH with MIS, subsurface walk, SH sky; NVIDIA NRD REBLUR denoiser (0.23-0.33 ms at 720p on the 5080) or DLSS Ray Reconstruction | Sun N.L + sky/ground ambient, no shadows | Low: cached sun shadow map, voxel-corner AO; High: RT AO, soft shadows, face radiance cache |
| Outputs | colour, albedo, normal, device depth (reverse Z), motion, view_z, voxel id | colour, device depth, normal, motion | same |
| Uploads | Device-local record pages; 18,432 records/frame took 15.3 ms with many copy regions, 0.31 ms written through ReBAR (host-visible VRAM) | Coalesced byte ranges, `buffer_update`, 2 MB/frame cap | same |
| LOD / skips | None found (worlds "at most 8192 units across") | None | Rings, height skip, beam |

## What carries over

1. **Enclosed voxels are never hit.** Caelix removes them from occupancy. For a ray marcher the
   cheaper equivalent is to accept a hit only where a ray crosses from air into solid: a ray that
   starts inside solid skips solid (uniform nodes in one step) until it reaches air. This is what
   mesh face culling looks like from inside the ground.
2. **Tight per-brick bounds** inside the brick give rays a shorter path through mostly empty
   bricks. Candidate march experiment.
3. **Many small upload copies are slow** (15.3 ms vs 0.31 ms in their measurement): keep coalescing
   ranges. On the Z1 Extreme the device-local heap is host-visible (memory type 2), so direct writes
   would be the UMA equivalent of ReBAR, but Godot's RenderingDevice does not expose mapping.
4. **Hardware ray tracing over brick AABBs** is their whole traversal. Godot's RenderingDevice has no
   ray queries before 4.7, and the Legion Go's RDNA3 iGPU has weak RT units: a later experiment, not a
   Phase 1 path.
5. Path tracing with NRD/DLSS is far beyond the Legion Go's budget; the light-tree and per-brick light
   records are worth reading when High-tier GI is designed.

## The video itself ("Caelix 03: MANY LIGHTS"), from the on-screen text the user transcribed

The user could not get the audio transcript; this is the video's on-screen text (2026-12-07), with
some gaps.

- Scenes, mostly AI-generated: Rootfall, Concorecore, Emberdeep, Ancient Shroom Forest, Doverley
  (map from Watabou). The point of the episode is lighting: "it used to struggle underground at
  night, and now it's finally lit".
- The previous renderer had no proper denoiser, and many lights "fell apart".
- Better denoising and DLSS in Unity URP need native plugins, and Unity's ray-tracing API gave
  trouble, so the renderer moved to a native **Vulkan plugin** ("with LLMs it was a quick move").
  It now has **NVIDIA NRD (ReBLUR)** and **DLSS Ray Reconstruction**; the video compares the raw
  signal, ReBLUR and DL-RR Quality ("really good").
- **Many lights** defeat any denoiser: random paths rarely find a tiny lamp. Games normally sample
  the lamps directly, but with many moving lights "listing them is not easy".
- Tried **without light lists** (an NRD ReSTIR GI variant): it still flickered.
- **Compromise kept:** a light list only for bright, rarely moving lights, held in a **BVH** and
  sampled directly; also tried something like **ReGIR** (the test scenes were too complex for it).
  BVHs are "a bit slower, it's okay". Updating voxels and entities is handled; "way better than
  before".
- Next: back to Unity, volumetrics.

**For Voxel-DIg:** all of this is ray-traced, denoised lighting on an RTX-class GPU, which is the
opt-in High tier here (SystemDesign.md 11). The lesson to keep for any light-heavy scene (caves,
night, lamps, fire): emissive voxels need explicit light lists for the bright ones; relying on rays
finding them by chance flickers even with ReSTIR.
