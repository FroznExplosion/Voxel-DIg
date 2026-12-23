# Plan: big pieces break when they land hard

Status: **approved 2026-12-23, rough chunks. All three steps done** (Status.md): big pieces break in the game.
Follows [Handoff-BigPieces.md](Handoff-BigPieces.md).

## What was measured

Other projects' tests ran at the same time (CPU 20-60%), so the ms are rough; the strengths, counts and voxels are exact
(steps of 1/60 s).

**How hard pieces land** (`impact_probe`). Strength = the energy one physics step takes from the piece, per kg, written as
the speed it is worth, sqrt(2 E / m). It does not depend on the piece's size.

| Piece | Hardest step | Next ones |
|---|---|---|
| 10 m cube, 0.4 m drop, flat | 2.2 m/s (then it rolled downhill: 4.9) | 3.0 |
| 10 m cube, 2 m | 7.1 | 4.9, 2.7 |
| 10 m cube, 5 m | 10.2 | 5.2, 3.2 |
| 10 m cube, 20 m | 19.5 | 4.4, 3.3 |
| 6 x 30 x 6 m tower topples | 12.3 | 6.5, 6.1 |
| 6 x 45 x 6 m tower topples | 17.4 | 5.0, 4.4 |

A clean fall gives nearly all its energy in **one step**, at one to fifteen contacts within a metre or two. Settling and slow
rolling stay under about 3 m/s.

**Splitting** 8 M voxels (one worker, no voxel lost in any run): 50-80 ms into 8, 72-93 ms into 16, 120-145 ms into 30;
13 M voxels up to 180 ms. That is 3 to 11 frames: too late if it starts at the hit.

**The fragments' physics is what decides the design.** Worst physics step after the break:

| Break | 5 cm boxes, as pieces have now | One convex hull a fragment |
|---|---|---|
| 10 m cube into 8 | 65-76 ms | 6.7 ms |
| 10 m cube into 16 | 354-1,157 ms | 21.8 ms |
| 10 m cube into 30 | 151-159 ms | 20.3 ms |
| 30 m tower into 16 | 82-92 ms | 6.3 ms |
| 45 m tower into 16 | 215-230 ms | 7.9 ms |
| 45 m tower into 30 | 272-838 ms | 9.0 ms |

A slanted face of boxes is a staircase of thousands, against another one. The voxels fill 79-93% of their hulls.
The 20 ms that was left, late, when many hulls lie on the ground, was Jolt testing each against every ground box in its
upright bounds: under 1 ms since step 1 (`core/compound_collide`).

## How it will work

1. **When.** A step worth **5 m/s or more** breaks a piece of over 0.2 M voxels (a 3 m cube). Smaller ones land whole, as now.
2. **Ready before the hit.** Once a piece falls faster than 4 m/s its fragments are made on a worker, smaller towards the end
   that leads, and their grids go to the GPU. At the hit they take its place in the same frame, so nothing lags or blinks. Made
   again if it gets much faster. Not ready, or no room for them: it lands whole.
3. **How many.** By the hit: about 6 at 5 m/s, 16 at 10, 24 at 15 and more; on average at least 0.1 M voxels each (a 2.3 m
   cube), and never more than there is room for under the 32 bodies. A break never pushes another piece out.
4. **How they move.** Each keeps its place and half of the speed and spin its part of the piece had before the hit, so the top
   comes down on the bottom instead of stopping in the air. *(As built: and up to 6 m/s outwards, or a block landing square on a level
   floor only cracks.)*
5. **Again.** A fragment over 1 M voxels (a 5 m cube) may break once more by the same rule. No others: 20 to 90 later hits over
   4 m/s were counted a fall.
6. **What they collide as.** Their convex hull, with the voxels' exact mass. One that fills under 70% of its hull (a shell, an
   arch) keeps its boxes and does not count as breakable into more than 8.
7. **Voxels.** Each goes to exactly one fragment. Loose crumbs of a split (under 64 voxels) stay with the fragment they touch.
   *(As built: anything under a 1 m cube goes with the neighbour it touches most.)* Written
   back when at rest, as now.

## Steps, each probed, measured and merged on its own

1. *(Done.)* **The split and the hulls** (`core/body_break`, hulls in `BodySet`), still off in the game: the split faster (whole bricks
   copied, several workers), fragments in one connected piece each, saves and the planet's switches keep them. Probe: no voxel
   lost, over solid, hollow and thin pieces.
2. *(Done.)* **Breaking on impact**, in the game: recording hits, getting ready while falling, the swap, the limits above. Probe: nothing breaks under the limit, voxels before = after across a break, caps and a full pool.
3. *(Done; timed with other programs running, see Status.md.)* **Seen and timed**: `--fall --big` with breaking (no frame over 20 ms, 33 for the 45 m tower, on a quiet machine; in the
   picture in every frame), the planet's parts, the numbers above tuned, Status.md and PerfAndVisuals.md.

## Not in this plan

Dust and chips (V8), craters where it lands, breaking what it lands on, and stress (P3b).

## The look: rough chunks (the user's choice, 2026-12-23)

`shots/break_looks.png` (from the prototype; `--fall --break-looks` makes pictures of the game's own breaks since): a 10 m cube of natural ground, dropped 5 m. Left to right: its
fragments held apart, 0.7 s after the hit, at rest.

- **Rough chunks**, more of them the harder it hits (`8_rough`, `16_rough`, `30_rough`): chosen.
- **Smooth chunks** (`8_smooth`): flat cuts.
- **Layered slabs** (`16_layers`): splits along the rock's beds. Costs the same.
