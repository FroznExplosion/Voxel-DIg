# Caves

## What they are now (2027-01-01)

Asked for by the user: the old caves "just generate weird", were only narrow, and should lie level with much larger caverns in places. Both worlds.

**Later the same day, asked for by the user: nearly twice the size, and oval.** Storeys 20 m apart, galleries about 10 m wide and 5.6 m high, caverns up to 24 m high and 40 to 90 m across, both with the
cross-section of an ellipse about their middle line (`cave_oval`), down to 60 m. Ring 2 has the caverns at every depth, galleries only near the surface. 2.5 m of rock stay over a gallery and 8 m over the highest cavern, but at the mouths; the flat world's start (80 m round its middle) has none. `cave_size_probe`: clear height 5.8 m in the middle
(2.8 before), width 12.6 m (7.4). The numbers below are those of the first version.

- **Storeys** lie 13 m apart, level with the sea (`CAVE_STOREY`; `terrain_gen.cpp` and `terrain_gen.glslinc` `tg_cave_*`, change both). Each has, at every point of the map, a floor that rises and sinks
  gently (about 8 m either way over 25 m) and an opening over it. All of it is noise over the map, none of it 3D: a column of bricks works its storeys out once, at 5 x 5 points, and a voxel only asks whether
  it is between a floor and a roof.
- **Galleries** run along the line where one noise is at its middle: about 5 m wide, 3 m high, in rings and forks; another noise says where there are any. **Caverns**, where a third noise is high: up to 16 m over a
  hollowed floor, 20 to 50 m across, with stone hanging from the roof, standing on the floor, and pillars where the two meet.
- Storeys meet where a floor sinks or a cavern is high. Where a storey meets a hillside it opens into it; elsewhere 2.5 m of rock stay over it (`roof`), or galleries would be trenches in flat ground.
- Under 38 m they close up; under the sea and its shore they stay sealed.
- **Rings 1 and 2** show them too (the GPU, in the heights pass): ring 1 all of them, or a cavern's far side would be a wall 25 m away; ring 2 the top 10 m, the mouths. The `ring1_caves` setting turns both off.
- **Measured** (`cave_size_probe`, three blocks of 77 x 77 m): 5% of the ground down to 45 m, clear height 2.8 m in the middle and 11 m at the 90th percentile, width 7 and 23 m, 70% of the floor can be walked upright, the
  largest cave of a block holds 79% of its room, some open to the air in every block. (Before: 2.25 m high, 2.95 m wide, 55%.) Ring 0 takes the workers as long as before.
- **Checks:** `cave_size_probe` 6, `planet_cave_probe` 4, `gpu_gen_probe` 12 (the flat world to the bit at levels 0-2), `--planet-shots --part=caves` 6, `--part=cavern` 2.
- **Old planets** get the new caves: what was dug and built stays, the old caves are gone.

The rest of this file is the plan of the caves before.

# The first caves: plan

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
