# Notes: Shattergrid and the Terabase voxel destruction addon

Two open Godot projects, read as source on 2026-12-22 for what Voxel-DIg can take from them. **Neither
was run**: every number of theirs below is the author's own, on other hardware. The "Voxel-DIg today"
column is from our code and Status.md at 29e0152.

- [JulianDr14/shattergrid](https://github.com/JulianDr14/shattergrid) at a951cd6 (v0.2.0-alpha,
  2026-08-29), Apache-2.0. A Teardown-style sandbox: Godot 4.7, C++17 extension, 10 cm voxels, loads
  Teardown maps the user supplies. `kimxilxyong/shattergrid` is another copy, not read. Comments and
  docs are in Spanish. The author has verified it on macOS only, never built it on Windows.
- [Terabase-Studios/Godot-Voxel-Destruction](https://github.com/Terabase-Studios/Godot-Voxel-Destruction)
  at f6b7959, MIT. An addon for breaking `.vox` props; a full rewrite is announced.

Copying Shattergrid code means keeping its licence, copyright and NOTICE text, and marking changed files.

## Shattergrid against Voxel-DIg

| Area | Shattergrid | Voxel-DIg today |
|---|---|---|
| World | Separate "Shapes" (2,252 in its test map, 79 M voxels), each a dense 1-byte grid; 8^3 bricks with content go to a GPU atlas | One world: 64-tree, LOD rings, generator plus op log, a planet |
| Drawing | One full-screen triangle, post-opaque; a BVH over Shapes, then a DDA with 8^3 skips; writes `gl_FragDepth` | Compute march, then a composite pass; height pyramid, rings |
| Far view, terrain, caves | None | Built |
| Water | Flat map polygons: refraction, reflections, floating | Simulated, volume exact |
| **Sun shadows** | **Built** | **None** (R14, R15, V9 open) |
| Lamps | 32 lights, 8 of them with voxel shadows | None |
| **Size of a piece that can fall** | **No limit** | 16.8 M voxels (a solid 12.8 m cube) and 51 m since 2026-12-23; past either it counts as anchored |
| **Breaking on impact** | **Built**, both bodies | A big piece breaks into chunks since 2026-12-23 ([BreakPlan.md](BreakPlan.md)); what it hits does not |
| Fast bodies | CCD, off for big slow ones | No CCD |
| Awake bodies | 128 advised, 192 in a blast | 32 |
| Joints, doors, ropes, cars, a tank | Built | None (P4) |
| Stress | None, on purpose: "a real neck of one voxel is still a path" | None (P3b) |
| Break effects | Chips, dust, sparks from a sample of the removed voxels | None (V8) |

Its speed: 9.35 ms GPU p95 for the whole frame on a Radeon Pro 5300M, 1600 x 900 at **0.4** render
scale (640 x 360), capped at 60 fps. Not comparable with our numbers.

## What carries over, most useful first

1. **Sun shadows by climbing and descending levels** (`trace_sun_shadow`, `voxel_dda_dedicated.glsl`).
   Start at the coarsest level. Empty: step one cell of that level, then go up a level. Occupied: go down
   a level and test the same point again, without moving. Occupied at the finest level: shadow. At most
   40 steps, 80 m. Two earlier versions failed, and both are traps for R14 and R15:
   - a level chosen by distance with fixed strides jumped through one-voxel walls (shadows "not
     noticeable"), and rays to open sky read the finest, largest volume: 17 ms by view direction;
   - occupancy volumes that scrolled with the camera cost 82-144 ms in one frame, because the CPU filled
     the incoming slab. They now cover the whole map and never move.
   We need no second volume: ring masks are already hierarchical and filled on the GPU. **An any-hit
   march over the ring masks** was simulated and works ([Handoff-SunShadows.md](Handoff-SunShadows.md)). `ARCHITECTURE.md` still
   describes the scrolling version; the code is newer.
2. **Pieces of any size** (`rebuild_macro_connectivity`, `find_components_6_classified`,
   `voxel_shape_data.cpp`). Each 8^3 block keeps its local components and their links to the six
   neighbours; an edit rebuilds the touched blocks and a union-find over components decides support. A
   crater in a 1.6 M voxel Shape: 82.5 ms before, 6.4 ms after a set of changes that includes this one.
   Our limits make any solid piece over 3.2 m hang in the air, which the 50 m collapse gate
   (SystemDesign 12) cannot pass.
   - **Measured since** ([Handoff-BigPieces.md](Handoff-BigPieces.md)): our bit-parallel fill handles 8 M
     voxels in ~40 ms on a worker, so their index is not needed for this. The masks, the object pool and
     the write-back are what break first.
   - The same blocks and links are the nodes and edges the P3b stress graph needs.
3. **Impacts that break things.** Energy = 1/2 x impulse x closing speed, ignored under 180; radius
   0.10 + 0.0065 x sqrt(energy), 0.16 to 1.25 m. Contacts are only recorded in the physics step. The
   carving is queued: 16 waiting at most, 2 a frame or 4 ms. Needs bodies that can be carved while they
   move, which we lack too.
   - One of their bugs to avoid: if the target is freed while its impact waits, the carve hit the
     attacker instead. Check both ids again when the impact is taken from the queue.
4. **CCD for small, thin or fast bodies only.** Off for a big body under 14 m/s, whose every box would be
   swept each step. We never set Jolt's motion quality, so a small fast piece may pass through a
   5 cm floor. Worth a probe.
5. **A box limit per body.** 64 boxes; over it, coarser cells, each shrunk to the voxels in it. Filling
   the whole coarse cell had made invisible ledges that held towers up. Large collapse: physics p95 7.14
   -> 6.46 ms from 128 to 64 boxes; 32 was worse. Our `BodySet` has no limit, and a natural 10 m
   cube is 15,211 boxes (Handoff-BigPieces.md step 4).
6. **Weight of hollow things.** Solid-voxel mass made props and towers far too heavy: they use 10% for
   structures that fall and 2.5% for authored props. Our terrain pieces are solid and right as they are;
   buildings and vehicles will need a fill factor.
7. **A tree for the objects pass** when 32 bodies is not enough: a moving body rewrites only its record
   and the path to the root (48 bytes a node). Rebuilding all of it each frame had dropped them to 3-11
   fps. Tile lists (R18) are the other way.
8. **Hits that read well:** a repeatable sample of up to 256 removed voxels gives where and what colour;
   96 chips, 128 dust puffs and 32 sparks a hit at most.
9. **For P4:** joints find their two bodies by solid voxels near the joint, move to the piece that keeps
   the anchor when a body splits, and break when that material is gone. Ropes are point chains (Verlet),
   not bodies. Their tank's track links move in the shader; the grid does not change.

## Leave

- **Its proxy-box renderer**, which the author dropped: 54 ms once the camera was inside a volume.
- **Dense grids per object for the world**, game logic in GDScript, and damage on the main thread
  (19.9 ms p95 a call in its destruction run).
- **Dithering between levels without a temporal filter:** "pure noise", in their words.

## Terabase addon

Not a base for us: a box mesh instance per voxel, GDScript, the Compatibility renderer, and the largest
piece stays up whether or not it touches the ground. Worth keeping:

- One manager runs last in the frame, works out what time is left and spends only that.
- A new piece stays frozen (0.05 s) until the collision it came from is gone. Shattergrid does the same
  with a physics tick, and so do we (`WAITING`).
- **A trap:** `_dispatch` passes microseconds to two functions that take milliseconds and multiply by
  1,000, so that budget limits nothing. Put the unit in the name and test that a budget stops work.
