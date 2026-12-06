# Micro-Voxel Dig and Destruction Game: Research

Full research and ranked approaches for every system. The short version is
[QuickVerdict.md](QuickVerdict.md). The heavy machinery and SDF question is in
[HeavyMachinery.md](HeavyMachinery.md). Godot rendering and C++ vs Rust are in
[GodotRenderingAndLanguage.md](GodotRenderingAndLanguage.md). The same content, with a live
ray-marching diagram and memory calculator, is in [plan.html](plan.html).

Compiled 2026-12-06. Fit scores (x/10) are engineering judgement for this project, not
benchmarks.

---

## Conclusion

- **Rendering is feasible.** Ray marching only ever touches visible voxels, so hidden cubes and
  faces cost nothing, with no separate culling pass. It is proven by Teardown (10 cm) and the
  Dec 2026 AI-built engine (2.5 cm, ~9 B voxels, 57+ fps worst case).
- **Stack:** a Godot 4.6+ shell and a C++20 core as a GDExtension, with its own Jolt. Voxels are
  drawn by compute passes in a CompositorEffect. The core is engine-agnostic, so the shell can be
  swapped.
- **World:** all 5 cm voxels, nothing smooth. A sparse 64-tree (sector 64³ → brick 16³ →
  leaf 4³) stores a 1-byte palette index per solid voxel. Clipmap LOD rings carry the view to
  kilometres. Machines are destructible voxel grids. The authoritative design is
  [SystemDesign.md](SystemDesign.md).
- **Lighting:** start with Teardown-level shadows and AO, then add a per-voxel-face radiance
  cache filled by path tracing.

## Architecture

```
Godot 4.6+ shell (GDScript/C#)
  player controller logic · UI · audio · input · character meshes
  · level scripting · economy · save/load
        │  carve() sweep_capsule() spawn_vehicle() pour()  ▲ transforms, events
        ▼                                                  │
voxcore: C++20 GDExtension (no Godot types inside), own Jolt
  world store (64-tree + clipmap LOD rings) · edits and debris · structure (islands + load graph)
  · physics (Jolt: voxel-grid machines as box compounds, cylinder-cast wheels, hydraulics)
  · granular voxel soil · liquids · streaming and job system
        │  dirty bricks, body transforms, particle spawns (ring buffer)
        ▼
GPU passes (SPIR-V compute on Godot's RenderingDevice, CompositorEffect)
  primary ray march + depth · shadow/AO rays · face radiance cache · ballistic debris
  · water and soil kernels · terrain generation · streaming decode + feedback
  · mips and column heights · denoise, TAA, upscale
```

## The video shows that a few skip structures matter more than raw speed

From the transcript of “AI Wrote Its Own Voxel Engine in 2 Days” (Dec 5, 2026). The engine is about 14,000 lines, with no general-purpose engine underneath. The cost model to remember: *you pay per ray step, not per cube*. Every fix below either removes steps or removes per-voxel CPU work. The author also lists what was missing: an editor, animated characters and water. A Godot shell supplies the first two.

- **Bricks with empty skip** (at 3:39, ~300 fps): A 2-billion-voxel mountain renders this fast because a ray jumps any empty brick in one step.
- **LOD rings** (at 5:13, 8 B+ voxels): Each ring doubles the voxel size and starts where one voxel is about one pixel. The farm is ~600 M voxels; the land around it is over 8 B.
- **Height-map ray skip** (at 6:05, ~½ the steps): A map of land height per place lets rays above the terrain skip whole blocks. That paid for fog, sky and long shadows.
- **Column max height** (at 8:10, 20 → 56 fps): Thin grass blocked empty-skipping for shadow rays. Storing one tallest-grass height per brick column fixed it with no visual change.
- **Debris leaves the world** (at 7:30, 15× faster): Moving a voxel inside the world cost ~70 changes and a GPU upload. Cut voxels now fly free and re-enter only when they stop.
- **GPU-predicted flight** (at 9:49, 2 → 80 fps): With 4 M+ voxels airborne, each new voxel gets its landing spot and time once. The GPU animates the flight with no further CPU work.
- **Script-built assets** (at 4:48, 1 M+ plants): Plants are modelled by a Blender script and voxelised by a second script. Even the skill-tree icons are voxel models.
- **Measure, then fix** (at 7:04, tractor ≈ free): The suspected bottleneck (the tractor model) was nearly free. Profiling found the real costs: debris and grass shadows.


## Keep Godot as a shell; the engine is your own library

The video's reason to skip Godot, Unity and Unreal was that they turn cubes into triangles. That objection disappears when your compute shader draws the voxels and Godot only hosts it. Godot's [Compositor](https://docs.godotengine.org/en/4.5/tutorials/rendering/compositor.html) lets you dispatch your own compute passes inside its Vulkan frame (Forward+ and Mobile renderers only). You write voxel depth there, so Godot's meshes, such as characters, hands and tools, depth-test correctly against the voxel world. The real limits come from the [RenderingDevice](https://docs.godotengine.org/en/4.6/classes/class_renderingdevice.html) abstraction. Hardware ray tracing is only arriving with [Godot 4.7's Vulkan RT work](https://phoronix.com/news/godot-4.7-dev-1-vulkan-rt). You also don't get your own async-compute queue or full memory control. So write the core with no Godot types and its shaders as plain SPIR-V. If those limits bite, you replace the shell, not the engine.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Godot 4.6+ shell + engine-agnostic C++20 core (GDExtension) with its own Jolt, voxels drawn by your compute passes** | 9/10 | Editor, UI, audio, input and animation for free. Characters and held tools can be meshes that depth-test against voxel depth. Gameplay iterates in GDScript. Godot’s built-in Jolt is not exposed to extensions, so the core links its own. | RenderingDevice abstraction: no hardware RT until the 4.7 work lands, no async-compute queue control, callbacks run on the render thread. Player collision against voxels is still yours to write. | Start here |
| 2 | **Standalone C++20 + Vulkan 1.3 (SDL3, volk, VMA, Dear ImGui, Tracy, Jolt)** | 8/10 | Full control: hardware RT, async compute, bindless, frame pacing. This is the route Teardown, Voxagon and the video took. | You build the editor, UI, audio, asset pipeline and animation yourself. That adds months before the game is fun. | Move here if Godot limits you |
| 3 | **Rust core (ash or wgpu) with its own shell, or inside Godot via godot-rust** | 7/10 | Memory safety for heavily threaded simulation. Octo shows Rust + wgpu ray marching works, natively and in WASM. | Fewer voxel and rendering references. Jolt only through bindings. wgpu hides Vulkan features, and its ray queries are experimental. | If the team prefers Rust |
| 4 | **Bevy** | 5/10 | A strong ECS for gameplay and many entities. Experimental ray-traced lighting (Solari). | You would replace its renderer and physics for every heavy system, leaving little but ECS and windowing. Breaking releases every few months, and no editor. | Not recommended |
| 5 | **Unreal or Unity** | 3/10 | Mature tools. | Triangle engines. Voxel plugins mesh the voxels, which is exactly what fails at 2.5 cm (video, 2:25). | No |

**C++ or Rust?** The language matters less than GPU access. Both can reach Vulkan directly: C++ with volk and VMA, Rust with ash. C++ wins on reference code (BrickMap, NVIDIA papers, Teardown-style articles), on first-party `godot-cpp`, on native Jolt and on Tracy profiling. Rust is a fine choice if your team knows it, and [godot-rust (gdext)](https://godot-rust.github.io/docs/gdext/master/godot/classes/struct.RenderingDevice.html) exposes RenderingDevice too. Bevy adds an ECS but routes rendering through wgpu, which hides some Vulkan features. You would bypass most of Bevy for the heavy systems anyway.

**The player controller in Godot** still needs your voxel collision. `CharacterBody3D` can't see the voxel world, so the shell's controller calls `voxcore.sweep_capsule()` and moves itself. The controller logic stays in GDScript; only the collision query runs in C++.


## Store the world as a sparse 64-tree with one byte per voxel; give every moving object its own grid

Every level has a 4³ fan-out with a 64-bit child mask: sector 64³ → brick 16³ → leaf 4³ → 5 cm voxel. Children are packed and found by popcount. A solid voxel stores one byte, an index into its brick's palette of colour + material. Masks live apart from that payload, so shadow and AO rays read only bits. Nodes that are all air or all one material are stored as a single value, so solid ground costs almost nothing and memory follows surface area, not volume. Gustafsson's next engine uses a related idea: [8×8×8 chunks tracked by a 3D bitmap](https://blog.voxagon.se/2024/12/29/year-summary.html). The world gets a sparse brick grid. Vehicles, props and debris bodies each get a small grid with a transform.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Sparse 64-tree, 3 levels (sector 64³ → brick 16³ → leaf 4³), masks apart from a 1-byte palette payload, uniform nodes, per-column max height, under a clipmap grid per LOD ring** | 10/10 | Popcount addressing, very fast traversal (dubiousconst282), memory follows surface, local edits, bricks as the upload unit. | More complex to build than flat bricks. | World and every LOD ring |
| 2 | **Flat brickmap: pointer grid → 8³ bricks with 512-bit masks** | 8/10 | Simplest O(1) edits. Used by the video and, as 8³ chunks, by Voxagon’s next engine. | Larger top grid, more steps through empty bricks than a 64-tree. | Fallback if the 64-tree stalls |
| 3 | **Dense small volume per object, with mips (Teardown style)** | 8/10 | Trivial to move or rotate as a whole, and you march it in object space. | Memory scales with the bounding box. | Vehicles, props, debris bodies |
| 4 | **SVO / SVDAG (ESVO, Aokana)** | 5/10 | Extreme compression: Aokana renders tens of billions of voxels with up to 9× less memory. | Deduplicated nodes make every edit expensive, which is a poor fit for destruction. | Read-only distant rings |
| 5 | **Run-length columns (Voxlap)** | 4/10 | Compact for heightfield-like terrain. | Awkward to traverse on a GPU, and overhangs fragment the runs. | Historical reference |


## Ray marching only touches visible voxels, so hidden cubes cost nothing

Your idea of finding the visible cubes and then drawing them is already built into ray marching. Each pixel's ray stops at the first solid voxel, so voxels and faces behind it are never read. The axis of the last DDA step gives the face normal, so every hit is a true flat square with no triangles. Speed comes from skipping. A height map or column-height test skips whole columns while the ray is above the terrain. Brick occupancy skips empty 8³ boxes, and voxel bits are read only inside the brick that is hit.

The diagram is in [plan.html](plan.html). The step count in its caption is computed live from the diagram.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Compute-shader DDA over the brickmap with hierarchical skips (column heights → brick bits → voxel bits)** | 10/10 | Proven: 2 B voxels at ~300 fps in the video. Cost is per step, and hidden geometry is free. | Thin features (grass, fences) defeat empty-skipping unless you store column heights. | Static world |
| 2 | **Rasterise bounding boxes, then march inside (Teardown)** | 9/10 | The hardware does culling and depth, and the output mixes naturally with Godot meshes. | Overdraw with many overlapping boxes. Sort front to back and use Hi-Z. | Dynamic bodies |
| 3 | **Hardware RT, AABB intersection shaders (Voxagon)** | 7/10 | A TLAS over thousands of moving bodies, and fast incoherent secondary rays. | Needs an RT-capable GPU. Godot is only gaining RT plumbing in 4.7. Destruction forces BLAS refits. | Phase 2 option for GI rays |
| 4 | **Binary greedy meshing + raster** | 4/10 | Works in any engine, at about 50–200 µs per 64³ chunk. | At 2.5 cm the triangle counts explode, and every cut forces a remesh. | Far LOD or tools only |
| 5 | **Point splatting** | 3/10 | Simple for static scans. | Holes, overdraw, and no clean cube faces. | No |


### Level of detail and the remaining tricks

- **LOD rings (clipmap).** As in the video, each ring has voxels twice as large as the ring inside it, starting where a voxel covers about one pixel: 5 cm to 26 m at 720p, 10 cm to 51 m, and so on to 25.6 m voxels at 13 km. Every ring is about 1024 voxels across, so each doubling of view distance adds one ring of a few MB. Rings are wrap-around grids: moving one sector regenerates one slab. Far rings come straight from the generator. Coarse voxels average only exposed children's colours.
- **Mips per brick.** Teardown traces into mipmapped volumes, which act as an octree for skipping. Use the same mips for distant LOD and for cheap secondary rays.
- **Coarse depth pre-pass.** March at 1/8 resolution to find conservative start distances, then start the full-resolution rays from there.
- **Hi-Z occlusion** for box-rasterised dynamic objects, as in [Aokana](https://arxiv.org/abs/2505.02017v1).
- **Upscale and TAA.** Trace at 67–77% resolution and reconstruct. Secondary rays can run at half resolution.


## Path-traced lighting is possible; cache it per voxel face to keep it cheap

Teardown uses no global illumination, only ray-traced AO, soft shadows and specular occlusion. Gustafsson's new prototype is a [full path tracer using hardware RT with intersection shaders](https://blog.voxagon.se/2024/12/29/year-summary.html), and John Lin reported noiseless path tracing at 60 fps HD. Cubes have one big advantage here. Every surface is a discrete face, which makes a natural key for a world-space light cache. Destroying a voxel simply evicts its six faces from the cache.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Sun shadow rays per pixel + per-voxel-face radiance cache filled by a budget of path-traced rays each frame, with TAA** | 9/10 | Faces are natural cache keys, so lighting stays stable under motion and denoises cheaply. DoonEngine lights per voxel. | Cache memory. Lighting lags fast changes, so tune the update rate near edits. | Target GI |
| 2 | **Screen-space ReSTIR DI/GI + SVGF denoise** | 8/10 | Highest quality, many lights. NAADF (2026) reports 2× faster voxel GI. | Complex. Ghosting and disocclusion noise during heavy destruction. | Many-light scenes later |
| 3 | **Teardown baseline: RT AO, soft shadows, specular occlusion, no GI** | 7/10 | Proven at 60 fps on modest GPUs, and simple. | Flat-looking interiors. | Ship first |
| 4 | **Probe GI (DDGI, radiance cascades)** | 5/10 | Cheap and smooth. | Light leaks through thin 2.5–5 cm walls unless the probes are dense. | Outdoor fill only |
| 5 | **Voxel cone tracing (SVOGI)** | 3/10 | Well documented. | Leaky and blurry. Superseded. | No |


## Edit in brick jobs, upload only dirty bricks, and take falling voxels out of the world

The CPU owns the voxel truth, because physics and structure need it. An edit is a CSG operation (sphere, box, capsule, or another body's grid) applied as one job per touched brick. Each job updates the occupancy bits, marks the brick dirty and emits the removed voxels as debris. Each frame uploads only dirty bricks through a staging ring with a fixed byte budget. Log edits deterministically: Teardown syncs multiplayer destruction [through determinism, not voxel data](https://80.lv/articles/teardown-developer-breaks-down-multiplayer-and-voxel-destruction-tech).

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Carved voxels leave the world as free particles and re-enter only at rest** | 10/10 | The video measured 15× faster than rewriting the world each frame. | Particles need simple collision against bricks, but no world writes. | Always |
| 2 | **Crowd mode: past N airborne voxels, solve the landing analytically at spawn; the GPU animates the flight** | 9/10 | 2 → 80 fps with 4 M voxels in the air (video). | Landing ignores later changes. Re-check on arrival and stack upward if the target cell is full. | Mass cutting, explosions, spills |
| 3 | **Clusters above a size threshold become rigid bodies with their own grid (Teardown)** | 9/10 | Chunks tumble and collide believably. | Needs voxel collision and body splitting. | Walls, beams, vehicle parts |
| 4 | **Moving voxels by rewriting the world every frame** | 1/10 | Simple. | About 70 changes plus a GPU upload per voxel per move. This was the original slow path. | Never |


## Detect islands first, add stress second, and run both off the main thread

Collapse has two layers. Connectivity asks whether a piece still reaches the ground. Load asks whether it can carry its own weight. Ship connectivity first: it is what Teardown players feel most. Then add a coarse load graph so long spans and gutted floors fail believably.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Connectivity: bounded flood fill from the neighbours of carved voxels, brick level first, voxel level inside touched bricks only** | 10/10 | Exact and incremental. Anything that can’t reach an anchor becomes a body. | Large flood fills spike. Run them as an async job with a frame-delayed result. | Ship first |
| 2 | **Coarse load graph: 4³–8³ voxel nodes with mass and material strength; accumulate load along support paths to anchors and break overloaded links** | 8/10 | Long spans sag and gutted floors drop. It is cheap because the graph is about 500× smaller than the voxels. | Tuning, and links must be re-derived after edits. | Second layer |
| 3 | **Per-block support values (7 Days to Die: max load ÷ mass; vertical support free, horizontal limited)** | 6/10 | Cheap and easy to read, and players can learn the rules. | Gamey, with chain failures that feel arbitrary. | Fallback |
| 4 | **Spring networks or FEM per voxel** | 2/10 | Physically rich. | Far too slow at millions of voxels. | Only on a coarse graph |

For incremental connectivity, see the [voxel continuity algorithm](https://legalian.github.io/voxel/2018/03/19/voxel-continuity-algorithm.html) write-up and union-find labelling. Bound the flood fill: once a fill touches an anchored brick, that whole region is supported and the search stops early.


## Use Jolt for bodies, vehicles and joints; write the voxel collision yourself

A movable voxel grid is a rigid body that carries its own dense volume or small brickmap. It is drawn by rasterising its oriented box and marching inside it in object space. A carve on a body runs the same island split as the world, so a car can be cut in half. Contacts come from sampling the surface voxels of body A against the occupancy or distance field of body B. That is the particle method from [GPU Gems 3, chapter 29](https://developer.nvidia.com/gpugems/GPUGems3/gpugems3_ch29.html), and the approach Teardown uses on the CPU.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Jolt Physics linked into the core: voxel-grid parts as bodies with greedy box compounds, TrackedVehicleController and WheeledVehicleController with cylinder casts, force-limited hinge and slider motors as hydraulics, joints that break when anchor voxels go** | 9/10 | MIT licence, multithreaded, battle-tested. Tracked vehicles out of the box. Force limits make a bucket stall in rock. | Not built for piles of tens of thousands of tiny bodies. The voxel-vs-voxel shape needs careful contact reduction. | Start here |
| 2 | **Custom substepping solver (XPBD or small steps) with parallel islands** | 8/10 | Gustafsson’s new engine replaces solver iterations with substeps and solves large piles on many threads. | A big build. | When debris piles outgrow Jolt |
| 3 | **GPU rigid bodies (Harada particles, AVBD)** | 6/10 | Huge counts: the three-avbd demo ran 94,000 voxel bodies in a Teardown-like city. | Gameplay needs results read back to the CPU, and coupling to vehicles is hard. | Cosmetic debris |
| 4 | **Godot’s built-in physics** | 2/10 | Already there. | No voxel shapes, and not built for this load. | No |


## Heavy machinery: voxel-grid machines, a bucket that carves voxels, and soil that settles as cubes

Every machine part (chassis, boom, arm, bucket, blade, wheels, tracks) is its own 5 cm voxel grid, destructible like the terrain. Jolt bodies are built from greedy box compounds of each part’s voxels. Wheels use cylinder casts with suspension, so 5 cm steps feel like gravel. Hydraulics are motors with force limits, so a bucket stalls in rock. Terrain voxels inside the bucket are carved into its contents: a count plus a colour and material mix, drawn as a voxel pile filling the bucket, which keeps volume exact. Dumping turns the pile into debris voxels that fly on the GPU, land, and settle under a cube automaton. Each material’s slide distance sets its angle of repose.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **Cubes everywhere (5 cm): bucket carves voxels into a counted voxel pile, dumps as GPU debris, granular cube automaton with slide distance per material (chosen)** | 9/10 | One look and one data format. Volume-exact. Hundreds to thousands of voxels per scoop for little cost. Reuses the debris and particle systems. | Steps visible in piles (intended). Wheels need cylinder casts and suspension. | Recommended (decided) |
| 2 | **Smooth fill-fraction soil field (10 cm) + cube structures** | 6/10 | Dirt Town-style smooth dirt. | Two looks and two brick types. Rejected: everything is voxels. | Rejected |
| 3 | **Heightfield soil with erosion (like RoadCraft or Mudrunner)** | 6/10 | Fast and smooth. | No tunnels or overhangs, and not cubes. | No |
| 4 | **Particle DEM / multiscale granular (Algoryx)** | 5/10 | Accurate. The multiscale model runs over 1000× faster than its reference while staying within 10–25%. | Still heavy for a game, and commercial. | Reference only |
| 5 | **Marching-cubes soil mesh (U. Regina thesis)** | 3/10 | GPU real-time soil behaviour. | A mesh to rebuild on every edit, the cost ray marching avoids. | No |

Do Dirt Town and Zirtola's Dirt Digger use SDF terrain? Unconfirmed: neither developer has published how its dirt works. Both describe a smooth, volume-conserving surface that settles at a slope, which fits an SDF or density grid but also a layered height field plus particles. To tell from their footage, dig under a ledge: if the overhang holds, it is a volumetric field; if it slumps into a column at once, it is a height field. Claybook (2018) shows a fully SDF world ray traced at 60 fps on consoles.


## Water as volume-conserving 5 cm voxels that sleep when calm

Plan liquids into the data layout from day one, and share the kernel with soil: both move fill between cells, with different rules. Every brick gets an optional fluid payload, so water knows where the solids are by reading the same occupancy bits. Store water as integer amounts so volume is conserved exactly. Each tick moves water down, then levels it with neighbours, then lets a cell overfill slightly under pressure, which lets U-bends and siphons rise. Water cells are the same 5 cm voxels, each holding an amount (255 is a full voxel), drawn as blocky water voxels. Active bricks and sleeping keep the cost down, and large calm bodies collapse into one level per column. Bricks with settled water go to sleep and wake when a neighbour is edited, so breaching a dam wakes exactly the right region.

| Rank | Approach | Fit | Strengths | Weaknesses | Use |
|---|---|---|---|---|---|
| 1 | **3D automaton with integer amounts per cell: down → sideways equalise → slight overfill for pressure; GPU kernels over active bricks; the same 5 cm cells** | 9/10 | Volume is conserved exactly, it reads solids straight from the occupancy bits, and destruction wakes it naturally. | Flow looks viscous unless you add velocity. | Recommended core |
| 2 | **Virtual pipes / shallow water per column (multi-layer)** | 8/10 | Rivers, lakes and dam breaks look great and are cheap. The Engineer devlog uses virtual pipes for flow maps. | No 3D flow inside caves or pipes. | Large calm bodies |
| 3 | **Momentum automaton (Utrecht thesis: advection + compression constraints, GPU)** | 7/10 | Splashes and momentum while staying a simple automaton. | Research code, so more tuning. | Upgrade path |
| 4 | **FLIP on a sparse grid (GVDB-FLIP)** | 4/10 | Beautiful splashes. | High particle counts. A heavy GPU cost on top of path tracing. | Cutscene-scale only |
| 5 | **SPH** | 2/10 | Common in demos. | Compressible-looking, and expensive at scale. | No |


### Rendering and coupling

- **Surface.** March the fluid level field: a cell's level sets the surface height inside it, and normals come from neighbour levels. Absorption depends on depth, the reflection comes from the same rays as specular, and a flow map drives foam.
- **Buoyancy.** Displaced fluid cells × density pushes bodies, and flow velocity drags debris.
- **Materials.** Water plus soil becomes mud with a lower angle of repose. Water also adds weight to the structure load graph.


## GPU compute: give it everything the screen needs or that can wait a frame

The rule that decides placement is latency. A GPU result reaches the CPU one to three frames late. Work that only the screen needs, or that tolerates that delay, belongs on the GPU: rendering, cosmetic simulation, generation, streaming support, acceleration-structure rebuilds. Work that gameplay needs in the same frame stays on the CPU: player collision, Jolt bodies, the authoritative voxel copy and connectivity. Terrain generation and streaming are both strong GPU jobs, each with one catch, noted in the table.

| Job | GPU fit | How | Watch out for |
|---|---|---|---|
| **Rendering: ray march, shadows, AO, radiance cache, denoise, TAA** | 10/10 | Already planned as compute passes. | Keep the march coherent: tile rays in 8×8 groups and sort secondary rays by direction. |
| **Acceleration rebuild after edits: brick occupancy, mips, column heights, per-brick distance fields** | 10/10 | One dispatch over the dirty-brick list each frame, so the CPU never downsamples. | The CPU needs its own column heights for physics queries. Rebuild those cheaply there too. |
| **Terrain and world generation** | 9/10 | Evaluate noise, erosion, caves and biome rules per brick in compute. Write the results straight into the GPU brick pool and stream far LOD rings this way. That is thousands of bricks per frame instead of tens. | Physics needs the same voxels on the CPU. Either read back only the bricks near the player, or run the same deterministic generator on the CPU for the simulated core. Keep generator math identical on both, using integer hashes rather than float trig. |
| **Streaming: feedback, page table, decompression** | 9/10 | The ray marcher writes “brick or LOD missing here” into a feedback buffer, like virtual texturing. The CPU reads it back and loads from disk. A compute pass decodes palette or RLE-compressed bricks into the pool and updates the brick pointer table. | Disk I/O and priorities stay on the CPU. Keep a coarse LOD resident so a missing brick shows lower detail instead of a hole. |
| **Asset voxelising (mesh → voxels)** | 9/10 | Conservative voxelisation in compute at load time, or at runtime for props spawned from meshes. This replaces the video’s offline Blender script step. | Thin parts need solid-fill rules (inside or outside tests) to stay watertight. |
| **Debris particles and ballistic crowds** | 10/10 | Spawn buffers in, flight fully on the GPU, landing events back to the CPU so voxels re-enter the world. | Landing events arrive late, so re-validate the target cell before writing. |
| **Water and sand automata** | 9/10 | Integer kernels over the active-brick list, double-buffered, with atomics for exact volume. | Buoyancy and other gameplay readers get the data a frame late. That is fine for water, not for the player’s feet, so keep a CPU copy of water levels near the player. |
| **Batched gameplay ray queries (AI sight, bullets, sound occlusion)** | 7/10 | Queue hundreds of rays per frame and answer them all with the renderer’s traversal code. | Answers are one frame late. Shots that must hit this frame use the CPU brickmap. |
| **Edits (CSG) on the GPU copy** | 7/10 | Apply the same edit op to the GPU pool instead of uploading whole bricks. Use this for big explosions. | Both copies must stay bit-identical, so use deterministic integer shapes. |
| **Connectivity labelling for huge collapses** | 5/10 | GPU label propagation can find islands across millions of voxels at once. | The latency and readback make the CPU’s bounded flood fill better for normal edits. |
| **Cosmetic rigid debris (AVBD or particle bodies)** | 6/10 | Tens of thousands of tumbling chunks that gameplay ignores. | Never let these affect gameplay or networking. |
| **Player collision, vehicles, Jolt, structure decisions** | 1/10 | Keep on the CPU. | Same-frame answers and branchy logic. GPU round trips would add input lag. |

In Godot, `RenderingServer.create_local_rendering_device()` gives you a second device for compute on another thread, which suits generation and voxelising. It is a separate device, so its results return through CPU memory rather than being shared directly with the renderer.


## What to take from the games and engines studied

| Game or engine | Scale and status | How it works | Take this |
|---|---|---|---|
| **Teardown (Tuxedo Labs)** | 10 cm voxels, released | OpenGL 3.3. Rasterises each object’s box and ray marches its volume, with mips as an octree. RT AO, soft shadows and specular occlusion, no GI. Large levels hold ~0.5 B voxels. CPU voxel-vs-voxel collision. MagicaVoxel assets. | Box-raster + march for bodies, island splitting, deterministic multiplayer |
| **Voxagon’s next engine (Gustafsson)** | In development, single-player game | Vulkan path tracer using hardware RT with intersection shaders and importance sampling. 8³ chunks tracked by a 3D bitmap. Substepped, parallel physics solver. | 8³ bricks, substeps over iterations, path tracing as the end goal |
| **AI-built engine in the video** | 2.5 cm, ~9 B voxels, Dec 2026 | Bricks, LOD rings, a height-map skip, column heights for shadow rays, free-flying debris, GPU-predicted crowds. No water, editor or animation. | The step-cost mindset and all eight fixes above |
| **Voxile (VoxRay Games)** | Micro-voxels, early access since Mar 2025 | Its own ray-traced engine and its own language (Lobster). Build and destroy at the level of single voxels. | Proof that a tiny team can ship a ray-traced micro-voxel game |
| **Lay of the Land (solo developer)** | Pixel-sized voxels, 1.0 on Apr 8, 2026 | Simulated fire, collapsing sand, flowing water and gas. Procedural shape building. 80.lv reports Unreal Engine 5 (unverified). | Layered simulations as gameplay, and sand plus water together |
| **John Lin’s sandbox** | Prototype | Claimed noiseless path tracing at 60 fps HD. Water physics PC Gamer called the best it had seen. | The quality bar for water and GI |
| **Octo (Douglas Dwyer)** | Rust engine | Compute-shader ray marching, native and WebGPU/WASM, WASM mods. | A Rust reference design |
| **A Game About Digging A Hole Together** | Dec 4, 2026, 4-player co-op | Voxel digging, with voxel technology from Solarpunk. | Digging as the core loop |
| **Dirt Town (Skyturns)** | Early access Dec 4, 2026, Windows and Apple Silicon Mac | One persistent volume with layers of sand, clay, gravel and rock. Angle of repose, moisture changes grip, flowing water, every cubic metre stays. Technique and engine unpublished. | Volume accounting, materials that differ, moisture as gameplay |
| **Dirt Digger (Zirtola Devs)** | Early access | Placer gold mining with excavator, dozer, loader, truck and wash plant. Simulated hydraulics and real weights. Soil counted per cubic metre, piles with sloped sides, clods tumbling down the face, windrows. Technique unpublished. | Hydraulic feel, bucket-to-truck volume, clods |
| **Claybook (Second Order)** | Shipped 2018 | A fully deformable SDF world ray traced on the GPU, with a clay and fluid simulation, 60 fps on consoles, on top of UE4. | Proof that a ray-traced deformable field runs at 60 fps |
| **Go! Go! Shovelcar! · Groundwork Simulator** | Late 2026 releases | Heavy machinery in deformable, granular dirt. Voxel use unconfirmed. | Trenching, hydraulics |
| **7 Days to Die** | Block-based | Structural integrity from mass, vertical and horizontal support. A visualiser shows weak blocks. | Readable stress rules and a debug view |
| **DwarfCorp** | Block-based | Water cells per voxel with a level of 0–255, a flow vector and a fluid type. | A compact fluid cell layout |
| **Voxlap (Ken Silverman)** | 2005 source release | A CPU voxel renderer using run-length columns. | History. Ports exist on GitHub |


## Where the code and the best explanations are

Items tagged code have source you can read. Check each licence before you copy anything. I couldn't open GitHub from this session, so stars, licences and activity are unverified.


### Rendering and world data

- [A guide to fast voxel ray tracing using sparse 64-trees](https://dubiousconst282.github.io/2024/10/03/voxel-ray-tracing/): The best modern traversal write-up, comparing brickmaps and 64-trees with node layouts and timings.
- [stijnherfst/BrickMap](https://github.com/stijnherfst/BrickMap) *(code)*: A real-time CUDA voxel path tracer built on brickmaps. Port its traversal to GLSL.
- [Aokana (arXiv 2505.02017)](https://arxiv.org/abs/2505.02017v1): GPU-driven SVDAG with LOD, streaming and Hi-Z. Tens of billions of voxels.
- [Efficient Sparse Voxel Octrees (Laine and Karras)](https://nvidia.com/docs/io/88972/nvr-2010-001.pdf) *(code)*: The classic ESVO paper. Its reference code is open source.
- [cgerikj/binary-greedy-meshing](https://github.com/cgerikj/binary-greedy-meshing) *(code)*: Bitmask meshing in 50–200 µs per chunk, with a Rust crate port. For far LOD and tools.
- [Teardown frame teardown (Steven Wittens)](https://acko.net/blog/teardown-frame-teardown/): A pass-by-pass analysis of a real Teardown frame.
- [Teardown breakdown](https://juandiegomontoya.github.io/teardown_breakdown.html): Box raster, DDA with mips, renderer structure.

### Lighting

- [Voxagon blog: year summary 2024](https://blog.voxagon.se/2024/12/29/year-summary.html): Gustafsson on a hardware-RT path tracer, 8³ chunks and the substep solver.
- [NAADF voxel ReSTIR (TU Wien, 2026)](https://www.cg.tuwien.ac.at/research/publications/2026/ulschmid-2026-naadf/ulschmid-2026-naadf-paper.pdf): A multilayer distance cache, 2× faster voxel GI, SVGF and TAA baseline.
- [frozein/DoonEngine](https://github.com/frozein/DoonEngine) *(code)*: Voxel path tracing with lighting stored per voxel, close to the face-cache idea.
- [swr06/VoxelPathTracer](https://github.com/swr06/VoxelPathTracer) *(code)*: An open real-time voxel path tracer to study denoising choices.
- [Surfel radiance cascades](https://github.com/II-Day-II/src-dgi) *(code)*: Experimental diffuse GI, MIT licence.
- [Dynamic voxel-based GI (CGF 2025)](https://diglib.eg.org/bitstreams/16460d30-fb65-401e-8473-375c528bc25b/download): Traces static and dynamic content separately to cut recompute.

### Physics, structure and destruction

- [Jolt Physics](https://github.com/jrouwe/JoltPhysics) *(code)*: MIT licence, with wheeled and tracked vehicles, constraints and custom shapes.
- [GPU Gems 3, ch. 29: rigid bodies as particles](https://developer.nvidia.com/gpugems/GPUGems3/gpugems3_ch29.html): One particle per voxel for collisions between arbitrary shapes.
- [sbobyn/three-avbd](https://github.com/sbobyn/three-avbd/wiki) *(code)*: A GPU AVBD solver with a Teardown-style city of 94,000 voxel bodies.
- [Teardown creator’s new physics engine (80.lv)](https://80.lv/articles/see-what-s-new-in-teardown-creator-s-custom-voxel-physics-engine): Substepping and a parallel pile solver.
- [Voxel continuity algorithm](https://legalian.github.io/voxel/2018/03/19/voxel-continuity-algorithm.html): Incremental detection of disconnected pieces.
- [Teardown multiplayer and destruction tech (80.lv)](https://80.lv/articles/teardown-developer-breaks-down-multiplayer-and-voxel-destruction-tech): Determinism instead of sending voxel data.
- [Software Engineering Daily: Teardown interview](https://softwareengineeringdaily.com/wp-content/uploads/2024/12/SED1772-Teardown.txt): The full transcript with Gustafsson on engine design.

### Liquids and soil

- [Cellular automata fluid physics for voxel engines (Utrecht)](https://studenttheses.uu.nl/handle/20.500.12932/42762): A GPU automaton with momentum and compression constraints, running in real time.
- [GPU Gems 3, ch. 30: real-time 3D fluids](https://developer.nvidia.com/gpugems/gpugems3/part-v-physics-simulation/chapter-30-real-time-simulation-and-rendering-3d-fluids): Grid fluids on the GPU, including rendering.
- [How water works in DwarfCorp](https://gamedeveloper.com/programming/how-water-works-in-dwarfcorp): A compact cell layout and flow ordering.
- [Engineer devlog: water rendering (Godot)](https://engineer-game.org/devlog/2025/12/22/water-rendering.html): Virtual pipes per slice for flow maps.
- [Engineer devlog: playing with water](https://engineer-game.org/devlog/2025/05/14/playing-with-water.html): Pressure lets water rise, and stable water sleeps (based on a Zylann demo).
- [Claybook GDC talk (Aaltonen): GPU clay simulation and ray tracing](https://gdcvault.com/play/1025030/Advanced-Graphics-Techniques-Tutorial-GPU): An SDF world ray traced and simulated on the GPU at 60 fps.
- [Dirt Digger changelog (Zirtola)](https://www.zirtola.com/games/dirt-digger/changelog): Piles, clods, windrows and blade behaviour as they were built.
- [Real-time multiscale terrain (Algoryx)](https://www.algoryx.se/papers/terrain/multiscale_terrain.pdf): Excavator digging, over 1000× faster than the reference model.
- [Voxel-based real-time sands and soils (U. Regina)](https://ourspace.uregina.ca/handle/10294/6563): GPU soil behaviour on a voxel grid.

### Godot integration

- [Godot docs: The Compositor](https://docs.godotengine.org/en/4.5/tutorials/rendering/compositor.html): Custom compute passes inside Godot’s frame.
- [Godot docs: RenderingDevice](https://docs.godotengine.org/en/4.6/classes/class_renderingdevice.html): The low-level GPU API. Includes local devices for compute on other threads.
- [Godot 4.7 Vulkan ray tracing work (Phoronix)](https://phoronix.com/news/godot-4.7-dev-1-vulkan-rt): The first RT plumbing in 4.7 dev builds.
- [GodotCon Amsterdam 2026 talk](https://talks.godotengine.org/godotcon-ams-2026/talk/JDYVQ3/): Hardware RT exposed through RenderingDevice.
- [Zylann/godot_voxel](https://github.com/Zylann/godot_voxel) *(code)*: A mature C++ Godot voxel module (meshing-based). Good for integration patterns.

### Engines, tools and assets

- [Octo engine (Douglas Dwyer)](https://relatedrepos.com/gh/DouglasDwyer/octo-release): A Rust and WebGPU ray-marched voxel engine.
- [Voxolith](https://voxolith.github.io/) *(code)*: An MIT WebGPU voxel engine written mostly by Claude under human direction.
- [vengi](https://vengi-voxel.github.io/vengi/blog/devlog_26_03) *(code)*: An open-source voxel editor and converter for your asset pipeline.
- [Voxlap source (Ken Silverman)](https://dcmpx.remotevs.com/net/advsys/www/PL/ken/voxlap/voxlap05.htm) *(code)*: The 2005 source release. Historical.
- [Voxile: own engine and own language](https://dev.to/guy_d/voxile-a-ray-traced-game-made-in-its-own-engine-and-programming-language-41ja): How a ray-traced micro-voxel game shipped on a custom stack.


## Memory follows surface area, and halving the voxel size quadruples it

Uniform bricks are nearly free, so memory is roughly *mixed bricks × (512 voxels × bytes per voxel + 72 bytes)*. The number of mixed bricks scales with surface area divided by the brick face area. In [plan.html](plan.html) you can edit the play area to see why 2.5 cm everywhere needs LOD rings and streaming, and why 5 cm is the safer default for the simulated core.

| Voxel | Mixed bricks | Memory |
|---|---|---|
| 10 cm (Teardown) | 281 K | 164 MB |
| 5 cm | 1.1 M | 657 MB |
| 2.5 cm (video) | 4.5 M | 2.63 GB |

This is an estimate for full-resolution storage, before LOD rings. Mixed bricks ≈ footprint × detail × 1.5 ÷ brick face area. The design keeps full resolution only in the simulation region (192–384 m) and uses clipmap rings of about 5–10 MB each beyond it.


### Frame budget at 1440p and 60 fps (16.6 ms)

| GPU pass | Target |
|---|---|
| Primary ray march + depth | 3.0 ms |
| Dynamic bodies (box raster + march) | 1.5 ms |
| Shadow and AO rays (half resolution) | 2.0 ms |
| Face radiance cache update | 2.5 ms |
| Water, sand and debris kernels | 2.0 ms |
| Denoise, TAA, upscale | 1.5 ms |
| Godot meshes, UI, post | 1.5 ms |
| Brick uploads | 0.5 ms |
| Headroom | 2.1 ms |

These are starting targets to profile against, not measurements. The CPU runs in parallel: physics, edits and structure on worker threads (6–8 ms across cores), plus 1–2 ms for Godot's main thread and gameplay.


## Roadmap: terrain generation, editing, destruction, then stress collapse

- **P0** (2–3 weeks): Foundations. New repo. Godot 4.6 shell, C++ GDExtension with its own Jolt, the sparse 64-tree, upload ring, compositor ray marcher writing depth and velocity, settings tiers, headless probes. *Gate: a static scene renders correctly and probes pass on the Legion Go.*
- **P1** (4–6 weeks): Terrain generation and LOD. A deterministic 2.5D generator (biomes, strata, colours, caves in bands), identical on CPU and GPU. Clipmap rings with wrap-around slab updates, exposed-colour downsampling, sky and aerial perspective. *Gate: 60 fps on Low with a 3 km view while flying at 50 m/s, and no visible ring lines.*
- **P2** (4–6 weeks): Terrain editing. Dig, place, carve and paint tools. Sector-delta edit store with save and load, mip propagation to far rings, voxel collision boxes, a player controller on voxels. *Gate: 100,000 voxels edited in one frame with no frame over 20 ms.*
- **P3a** (4–6 weeks): Destruction. Free-flying debris, GPU crowd mode, islands that become Jolt bodies with their own grids, the damage hash, the objects render pass. *Gate: a 50 m structure collapses at 60 fps mean, worst frame under 33 ms.*
- **P3b** (3–4 weeks): Stress collapse. A cluster graph with a bond table per material pair and structure ids, cascading on workers. *Gate: long spans and gutted floors fail believably, with the solve under 3 ms a tick.*
- **P4–P6** (Ongoing): Machines, liquids, light. Voxel-grid machinery and digging, the voxel water layer, then RT AO, soft shadows and the face radiance cache. *Gate: an excavator loads a truck at 60 fps on Low, and the High preset holds 60 fps on a mid desktop GPU.*

**About the sources.** I couldn't open the YouTube video, GitHub or most article pages from this session, so the video section uses the transcript you supplied. Other facts come from search-result summaries, linked where cited. Fit scores and frame budgets are my engineering judgement for this project, not benchmarks.


---

## Source caveat

YouTube, Steam, GitHub and most article pages could not be opened from the research session.
The video section uses the transcript the user supplied ([VideoNotes.md](VideoNotes.md)). Other
facts come from web search summaries, linked where cited. Repository stars, licences and
activity were not verified: check each licence before copying code.
