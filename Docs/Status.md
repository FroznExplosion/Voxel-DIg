# Status

What runs today, what it measures, and every known limitation, written down rather than
discovered.

## 2026-12-06

Nothing is built yet. Planning is complete:
- the design is [SystemDesign.md](SystemDesign.md),
- the feature catalogue is [PerfAndVisuals.md](PerfAndVisuals.md),
- Phase 0 is handed off in [Handoff-Phase0.md](Handoff-Phase0.md).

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

None yet. Each one records the machine, the preset, editor closed (yes or no), peak temperature
and throttling, and other runs going.
