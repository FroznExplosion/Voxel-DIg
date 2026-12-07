# Phase 1 plan: terrain generation and LOD rings

Written 2026-12-07 by the chat that built Phase 0, after the user asked to continue. The design
authority stays [SystemDesign.md](SystemDesign.md) (sections 4, 6, 7, 8, 12); this file records the
order of work and the decisions taken where the design leaves room.

**Gate (SystemDesign.md 12):** 60 fps on Low with a 3 km view while flying at 50 m/s. No visible ring
lines. Generation within budget. Measured as Phase 0 was: editor closed, warm, nothing else running,
pass costs uncapped (`--no-vsync`, MarchExperiments.md round 4), heat reported.

## Decisions

1. **Rings are cubes of 16^3 sectors (1024 voxels a side) centred on the camera.** Ring *i* has
   voxels of 5 cm x 2^i, so its half-size is 25.6 m x 2^i: ring 0 51 m across, ring 7 (6.4 m voxels)
   6.6 km across. That matches the LOD rule of SystemDesign.md 4.1 (a ring ends where its voxel is
   about one pixel at 720p, k = 1), so **the march uses the finest ring that contains the point**,
   with the boundary jittered per pixel (R17). Low uses 8 rings (0-7): a 3.3 km view radius.
2. **Toroidal slots (R11).** A ring's sector at absolute sector coordinate *c* lives in slot
   *c mod 16* on each axis. Moving one sector regenerates one slab of 16 x 16 sectors; nothing is
   copied.
3. **Generation on CPU worker threads first, with integer-only maths** (D11, D12). The GPU pools are
   allocated by the CPU packer, so GPU-side generation would need GPU-side allocation; that is
   deferred until generation cost is measured to need it. The generator uses fixed-point integer
   arithmetic only, so a GPU port (D13) gives the same bits.
4. **Far rings are generated at their own resolution (R12)** from the same 2.5D height function,
   sampled at the coarse column centre: a coarse voxel is solid when at least 3/8 of its height span is
   under the surface (SystemDesign.md 4.3's ">= 3 of 8 children"), and a coarse voxel with air above it
   takes the surface material, so far hills keep their grass (V2, user report 2026-12-07).
5. **Slab updates never show stale data.** Each ring has a render window (the sectors the march may
   use) apart from its storage origin. On a move the window first shrinks to drop the trailing slab,
   the new slab is generated and uploaded, then the window grows over it. Window changes travel in the
   same ordered upload queue as the voxel data. Hysteresis (R13): a ring moves only when the camera is
   more than one sector past centre.
6. **Never wait on a worker (D4).** Slab jobs run on worker threads; the main thread polls, commits
   finished sectors within a per-frame millisecond budget (D6), and packs uploads under the byte cap.
7. **The Phase 0 test world stays** (scenes/main.tscn) for its probes; the ring world gets its own
   scene.

## Steps (each merged to main when it works)

| # | Step | Measured by |
|---|---|---|
| 1 | Deterministic 2.5D generator (heights, strata, biome colours, coarse sampling) | `gen_probe`: determinism, coarse/fine agreement, ns per column |
| 2 | Ring storage: toroidal worlds, shared GPU pools, ring info buffer, multi-ring march; static rings around a point | `ring_probe` + pictures; march ms |
| 3 | Moving rings: slab jobs on workers, window protocol, hysteresis, upload budget | fly pass at 50 m/s: frame times, slab latency |
| 4 | Sky, aerial perspective, height fog (V3, V4); stochastic ring boundaries (R17) | pictures; ms |
| 5 | Dynamic resolution (R16); beam pre-pass (R9) if the march needs it | gate pass |
| 6 | Gate measurement, Status.md, PerfAndVisuals ticks | section 12 gate |

Later in Phase 1 or Phase 2 as measured need says: GPU generation on a local RenderingDevice (D13),
caves in 3D-noise bands, streaming feedback (D14), the editable full-res simulation region (D15).
