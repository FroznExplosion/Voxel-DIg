# Notes: "AI Wrote Its Own Voxel Engine in 2 Days"

YouTube, uploaded 2026-12-05, [watch?v=UZ0Gs95shx0](https://www.youtube.com/watch?v=UZ0Gs95shx0).
Taken from the transcript the user supplied (the video itself could not be opened from the
research session). The engine and game were written by an AI model from scratch in two days, about
14,000 lines, with no general-purpose engine underneath.

## Scale

- One voxel is about 2.5 cm (~1 inch). Teardown's is 10 cm, and halving the size means 8× the
  voxels, so 2.5 cm is 64× Teardown's count for the same volume.
- The world is almost 9 B voxels: the farm ~600 M, the land around it over 8 B.
- 1 M+ plants in the wheat field. Each plant is modelled by a Blender script, then voxelised by a
  second script.
- Rules set by the author: tiny cubes, a pretty world, 60+ fps.

## Why no Godot, Unity or Unreal (2:21)

"These engines are built to draw triangles." Cubes this small become millions of triangles, and
every cut rebuilds them. "You want an engine that thinks in cubes from the start." The cost
the author lists: no editor, no animated characters, no water.

> This project's answer: Godot as a shell only, with voxels drawn by your own compute pass, so
> the triangle objection does not apply, and the editor and animated characters come back.

## Techniques, in order

| Time | Technique | Number |
|---|---|---|
| 3:39 | One ray per pixel. The world is cut into **bricks**, and an empty brick is jumped in one step. "The engine pays for every step of every ray," not for every cube | 2 B-voxel mountain at ~300 fps |
| 5:13 | **LOD rings.** Around the farm, each ring's voxels are 2× bigger. A ring starts where one voxel is about one pixel on screen, so the change is invisible. Far trees are the same models | Farm 600 M, land 8 B+ |
| 5:45 | **Height map ray skip.** A small map of land height. A ray above everything jumps whole blocks of bricks | ~half the ray steps. Paid for evening sky, fog and long shadows |
| 7:04 | **Measure first.** The suspected cost (the tractor model) was "almost free" | — |
| 7:30 | **Debris leaves the world.** A voxel in the air used to be deleted and rewritten every move (~70 changes per voxel, each sent to the GPU), with ~80 K voxels in the air behind the tractor. Now a cut voxel flies free and re-enters the world only when it stops | 15× faster |
| 7:54 | **Column max height for shadow rays.** One sun ray per pixel. Thin grass made every brick non-empty, so rays crawled cube by cube. Fix: one number per brick column, the tallest grass. A ray above it jumps the whole column | Worst case 20 → 56 fps, same picture |
| 9:46 | **GPU-predicted crowds.** Cutting the whole field put 4 M+ voxels in the air: 2 fps for 17 s. Past a threshold, each new voxel's landing spot and time are computed once at spawn, and the GPU animates the flight with no CPU work until landing | 2 → ~80 fps, worst 57 |

## Gameplay loop shown

Cut wheat, collect voxels in a sack, throw them in a trailer, get paid per voxel. $5,000 buys a
tractor, and a skill tree speeds up collection. The skill icons are voxel models made in Blender.

## Result

Normal play reached almost 100 fps, with a worst moment of 59. The full-field cut afterwards held
~80 fps, with a worst moment of 57.

## What it lacks, which this project must add

Water, animated characters, an editor, structural collapse (crops only fall), vehicles as
destructible grids, and lighting beyond direct sun, shadows and fog.
