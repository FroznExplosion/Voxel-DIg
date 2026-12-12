# Caves: plan

Written 2026-12-10 for Handoff-Phase2.md priority 4 (PerfAndVisuals D11: 3D noise only in cave and
overhang bands, in both generators). The design authority stays SystemDesign.md.

## Decisions

1. **Integer 3D value noise** (`value_noise3`, `tg_noise3`): hash of (x, y, z) per lattice corner,
   smoothstep weights, blended along z, then y, then x, with floor rounding. Bit-exact on CPU and
   GPU (`gpu_gen_probe` compares cave bricks voxel by voxel).
2. **Two cave kinds, judged at each voxel's centre, only in a band under the surface** (0-40 m):
   tunnels where two 12.8 m-lattice noises are both within 1,100 of their middle (two zero-sets meet
   in a line; tunnels may break the surface: entrances), chambers from 4 m down where
   (2 A + B) / 3 > 50,000 (A on a 6.4 m lattice, B on 1.6 m).
3. **Exact brick bounds, so solid rock stays uniform.** A blend never leaves the range of its
   cell's corners, and changes at most 1.5 x the largest corner difference per cell along each axis:
   the noise's range over a brick is its value at the centre voxel plus that slope bound, clipped to
   the corners. A brick whose range cannot meet either condition is cave-free (`cave_blocks` /
   `tg_cave_flags`): classification keeps it uniform and fill skips the noise.
4. **Per-voxel cost.** CPU: each brick hashes its cells' corners once (`NoiseBlock`) and evaluates rows
   along x with one blend per voxel. GPU (when rings 1+ carve caves): the sector's corners are hashed
   once into shared memory by all threads; brick flags only need to be conservative (they choose
   which voxels are tested, never a voxel's value).
5. **Which rings.** For now **ring 0 only** (5 cm voxels, the 51 m around the player, CPU). Ring 1
   with caves triples its mixed bricks underground and the GPU sector pass, which walks a sector's
   bricks one at a time, then dropped 35 frames in the gate flight (generation p99 32 ms). Ring 1
   caves were to come back after the sector pass was split per brick (GpuGenPlan, "After step 4").
   **2026-12-11:** the per-brick pass did worse (54 dropped, generation p99 23.9 ms; Status.md), so
   ring 1 stays without the band. **Built the same day:** rings 1+ carve tunnels only, and only in
   the top 5 m (`CAVE_DEPTH_SHALLOW`, flag bit 2 on the GPU), so entrances show past ring 0. Gate
   flight passed (3,602 frames in 60 s, one 33.6 ms frame; Status.md). The GPU code is in place behind `TG_CAVE_MAX_LEVEL`; `gpu_gen_probe` covers levels
   0..`CAVE_LEVELS`-1.

## Sizes (2026-12-12)

Tunnels on a 25.6 m lattice, width 1800 (of 32768) on both noises; chambers 12.8 m and 3.2 m
octaves. `cave_size_probe` measures them: median clear height 2.25 m, width 2.95 m, 55% walkable.
Ring 1's tunnels-only top 5 m is the `ring1_caves` setting (F10).

## Not done

- Ring 1+ caves (see 5): cave entrances show within ~25 m only.
- Overhangs (a 3D band at the surface): not yet.
- Caves are not tuned by eye; parameters are in `terrain_gen.cpp` / `terrain_gen.glslinc` (change both).
