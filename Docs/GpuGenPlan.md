# GPU terrain generation: plan

Written 2026-12-08 for Handoff-Phase2.md priority 2 (PerfAndVisuals D12, D13; SystemDesign.md 7:
"the GPU copy for rendering is generated, not uploaded"). The design authority stays
SystemDesign.md; this file records the decisions where it leaves room.

## The problem

Today every ring is generated on CPU workers, kept as a CPU `World` and uploaded. The GPU pools are
allocated by the CPU `GpuPacker`. Generating on the GPU means the GPU must allocate its own pool
space, and nothing may be read back during play (D3).

## Decisions

1. **Which rings.** Ring 0 (5 cm, 51 m) stays CPU-generated and CPU-authoritative: physics,
   collision and edits read it (and later the D15 simulation region replaces it as the CPU source).
   Rings 1+ are generated on the GPU and have no CPU copy. A setting keeps "all rings on the CPU"
   for comparison and for machines where it is faster (A/B).
2. **In-frame compute, not a local RenderingDevice.** A local RD cannot write the main RD's
   buffers; generation runs as compute passes in the compositor callback, before the march, with a
   per-frame budget in bricks (D6). The CPU still decides what to generate (ring moves), so it knows
   the order of every pass without reading anything back.
3. **Layout unchanged.** The march keeps reading sectors, refs, bricks, leaf masks, leaf data and
   payload as today (gpu_layout.h). Each pool is split: a low part the CPU packer allocates from
   (ring 0, as now) and a high part made of fixed pages the GPU allocates from. The march cannot
   tell who wrote a brick.
4. **GPU allocation: per-sector packing into pages from atomic free stacks.** Page sizes: refs 64
   (one sector), brick slots 64 (one sector), leaf entries 256, payload 2048 uints (a brick's block
   never crosses a page; the largest block is ~1,100 uints). Generation per batch of sectors:
   (a) per brick: values from the GLSL generator into a scratch buffer, plus the brick's sizes
   (stored leaves, palette, payload) and kind; (b) per sector: prefix sums, pages popped from the
   stacks, offsets assigned, the slot's page list recorded; (c) per brick: encode into the pools;
   (d) the column height pyramid for the march. When a slab is regenerated, a free pass pushes the
   old sectors' pages back first (same queue order, so a page is never reused while referenced).
   Out of pages: the brick is drawn magenta and a counter (read asynchronously, overlay only) says so.
   The GPU encoding need not match the CPU's byte for byte (palette order, fill value choice):
   the VALUES must.
   **As built (step 3):** refs are not paged but fixed, 64 per GPU sector slot (a ref page per
   sector is the same size and needs no stack). Passes (a)-(c) became one 256-thread workgroup per
   sector that walks its 64 bricks with shared-memory prefix sums and pops pages as it goes
   (thread 0), so no scratch buffer of brick sizes is needed. Pops count up a separate counter
   (`atomicAdd`), pushes another, a settle pass folds them after each chunk, so a pop never races
   a push. Each slot's page list (64 uints) is kept in the state buffer.
5. **Bit-exact port.** `shaders/terrain_gen.glslinc` ports `core/terrain_gen` with the same integer
   maths (int64 where the CPU uses it: the device has shaderInt64). A probe generates bricks on the
   GPU into a scratch buffer and compares every voxel with the CPU generator (a read-back in a probe
   is allowed; never in play).
6. **Window protocol unchanged.** Shrink the ring's render window, free + generate the slab on the
   GPU (over as many frames as the budget needs), grow the window after the last generation pass of
   the slab has been recorded. Window updates already travel in the ordered upload stream.

## Steps

| # | Step | Measured by |
|---|---|---|
| 1 | Heap layout (decision 3) for the CPU path: packer, both marches, layout header | probes unchanged; march ms A/B against the old layout |
| 2 | GLSL generator + bit-exact probe (**done 2026-12-08**: 1,088 bricks, 2 seeds, levels 0-7, out to 100 km, every voxel equal) | `gpu_gen_probe`: every voxel of N bricks per level equal |
| 3 | GPU slab generation with page allocation for rings 1+ (**done 2026-12-09** behind `--gpu-gen`; `gpu_ring_probe` 23/23; numbers in Status.md) | fly pass: frame times, main-thread ms, CPU worker ms, memory |
| 4 | A/B setting CPU / GPU generation; Status, PerfAndVisuals (**done 2026-12-09**: setting `terrain_gen`, GPU by default, F7; switching rebuilds the rings; GPU ms budget; column-heights cache; `gpu_ring_probe` 35/35) | fly pass both ways |

## After step 4: what the timings showed

- **The sector pass is latency-bound.** One 256-thread workgroup walks a sector's 64 bricks in
  turn, each mixed brick a chain of ~12 barriers. A frame's generation costs about its slowest
  sector until the GPU is full, so fewer sectors barely save time: a budget in ms per sector (the
  first try) spiralled down to the minimum batch and generated every frame. The budget now scales
  the last measured frame's count by budget / ms (at least 64 sectors).
- Per-pass GPU timestamps (stats only, `gen_pass_ms`): heights ~0.1 ms, sectors ~2 ms, the rest
  < 0.03 ms a generating frame at the vsync clock.
- Next if it is still the long pole: more parallel sector work (a values-and-encode pass per brick
  column into staging, then a per-sector allocate-and-copy pass).
- **Done 2026-12-11, and not kept as the default:** `gen_bricks.glsl` runs three dispatches per chunk
  (measure a workgroup per brick, alloc a workgroup per sector, write a workgroup per stored brick).
  Correct (`gpu_ring_probe` 40), but in the uncapped mountains flight it cost 0.89 ms a generating
  frame against the sector pass's 0.65 (it computes each mixed brick twice), and it did not carry
  ring-1 caves through the gate either (Status.md). `VoxelRenderer.gen_bricks` (default false) keeps
  it for later tries: values stashed between measure and write, or uniform bricks skipped with a
  compacted list and an indirect dispatch.
