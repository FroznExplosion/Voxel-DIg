# Godot Rendering, the Custom Renderer, and C++ vs Rust

## 1. Is Godot's standard rendering too slow?

**For the voxel world, yes. For everything else, no.** (The current design is in
[SystemDesign.md](SystemDesign.md). Everything is voxels, including machines, so Godot's
renderer draws only UI, particles and any character meshes.)

Godot's standard path (`MeshInstance3D`, `MultiMesh`, `RenderingServer` meshes in the Forward+
renderer) draws triangles. Voxels drawn that way must first become triangles:

| Cost | At 2.5–10 cm voxels |
|---|---|
| Meshing | Every cut re-meshes the touched chunks, even with binary greedy meshing (50–200 µs per 64³ chunk, opaque only) |
| Triangles | One wheat field in the video was "millions and millions" of triangles, the reason it skipped engines |
| Uploads | Mesh buffers are created by the renderer at its next main-thread call. brickcity measured 4–7 ms per attach, 7–12 ms node steps per spawn, and 33–35 ms one-off stalls ([BrickcityLessons.md](BrickcityLessons.md)) |
| Nodes | A node or body per piece costs main-thread time (brickcity: 8–42 ms worst ticks during collapses) |

brickcity's own counter-example shows where the line is. Drawing standing LEGO-scale buildings as
**one MultiMesh instance per brick** cut a 3,293-brick tower from 28–31 ms to 0.5 ms. That works
for thousands to millions of bricks. At billions of voxels, though, ray marching's "pay per pixel,
not per voxel" wins.

### What to do instead

```
Godot frame (Forward+)
 ├─ CompositorEffect, PRE_OPAQUE:   voxel ray march (compute) → writes colour + depth
 ├─ Godot opaque pass:              any character or tool meshes (depth-test against voxels)
 ├─ CompositorEffect, POST_OPAQUE:  shadow/AO rays, radiance cache, water surface
 ├─ Godot transparent + particles
 └─ CompositorEffect, POST_TRANSPARENT: denoise, TAA, upscale (or Godot's FSR)
```

- **[The Compositor](https://docs.godotengine.org/en/4.5/tutorials/rendering/compositor.html)**
  runs your callbacks inside Godot's 3D frame on the render thread, with access to the
  render buffers. It is Forward+ and Mobile only, not Compatibility.
- **[RenderingDevice](https://docs.godotengine.org/en/4.6/classes/class_renderingdevice.html)**
  creates storage buffers (the brick pool, the pointer grid), images, compute pipelines from
  SPIR-V, and dispatches. Barriers are inserted automatically.
- **Uploads:** each frame, dirty bricks go from the C++ core into a staging buffer, then a
  `buffer_update` of a bounded size. No meshes, no nodes.
- **Turn off Godot features you replace:** SDFGI, VoxelGI, SSR, SSAO, SSIL and volumetric fog. Your
  passes do lighting for the voxel world.
- **Lighting the meshes consistently:**
  1. Voxels shadow meshes: write a sun shadow texture from a compute pass and sample it in the
     mesh materials.
  2. Meshes shadow voxels: put coarse voxel proxies of characters into the voxel pool
     (Teardown style), so shadow and AO rays hit them. Machines are voxel grids already
     (SystemDesign.md §10).
- **A second device for background compute:**
  `RenderingServer.create_local_rendering_device()` gives you one, for terrain generation and
  voxelising on another thread. Results come back through CPU memory.

### Known limits of doing it inside Godot

| Limit | Impact | Workaround |
|---|---|---|
| No hardware ray tracing in RenderingDevice until 4.7 lands ([Phoronix](https://phoronix.com/news/godot-4.7-dev-1-vulkan-rt), [GodotCon 2026](https://talks.godotengine.org/godotcon-ams-2026/talk/JDYVQ3/)) | Software traversal only | Fine: Teardown, the video and NAADF all trace in software. HW RT is optional later |
| No async-compute queue control | Simulation and lighting share the graphics queue | Budget passes per frame. Move background work to a local device |
| Callbacks on the render thread | Threading discipline needed | Hand data over through ring buffers. Never block |
| Renderer on the main thread by default | brickcity: separate thread model is experimental and unproven there | Design with no read-backs and no waits from day one, so you can switch |
| Less memory control (no sparse residency) | The brick pool is one big buffer | Allocate the pool yourself in one buffer with a free list |

If those limits bite, the core moves to a standalone Vulkan shell (SDL3, volk, VMA, Dear ImGui)
unchanged, because it has no Godot types and its shaders are plain SPIR-V.

---

## 2. C++ or Rust in Godot?

**Use C++.**

| | C++ (godot-cpp) | Rust (godot-rust / gdext) |
|---|---|---|
| Runtime speed | Same | Same |
| Where performance lives | GLSL shaders and data layout, the same in both | Same |
| Jolt with a custom voxel / soil shape | Native: link Jolt into the extension | Bindings (JoltC-style), less mature |
| Godot binding maturity | First-party | Community, good, follows Godot releases |
| Reuse from brickcity | Direct: SCons setup, patterns, `brick_fluid`, `strength_tree`, `terrain_collapse`, `sdf_form` | Rewrite |
| Reference code (voxel tracing, papers, Teardown-style articles) | Mostly C++ / GLSL / CUDA | Some (Octo, voxel-rs) |
| Threaded simulation safety | Manual: asserts, TSAN in debug | Compiler-checked |
| Profiling | Tracy, mature | Tracy via crates, puffin |

**The deciding fact:** Godot's built-in Jolt (in the engine since 4.4) is not exposed to
GDExtensions. You cannot add a custom collision shape to Godot's own Jolt world from an
extension. So the design links its own Jolt into the core, which brickcity's EngineChoice.md
also plans ("a Jolt world linked into the extension"). That is natural in C++.

**Bevy** was ranked lower in [Research.md](Research.md). Its renderer and physics
would both be replaced, leaving mostly the ECS. brickcity rejected it for the same reasons.

---

## 3. Settings to start from (Godot 4.6, Forward+)

- Rendering method: Forward+ (the Compositor needs Forward+ or Mobile)
- Disable: SDFGI, VoxelGI, SSR, SSAO, SSIL, volumetric fog, glow if unused
- Scaling 3D: FSR 2, render scale 0.67–0.77 on the Legion Go
- Physics: your own Jolt in the extension for machines, debris and contacts. Godot's Jolt can
  still serve plain gameplay triggers
- Thread model: default to start. Keep the "no read-back, no wait" rules so Separate can be
  tried later
