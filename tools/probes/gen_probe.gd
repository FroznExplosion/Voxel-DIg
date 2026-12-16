extends "res://tools/probes/probe.gd"
## The Phase 1 terrain generator (core/terrain_gen.*; Docs/Phase1Plan.md step 1). Headless.
##   - deterministic: the same seed gives the same heights, another seed different ones;
##   - integer-only maths gives exact answers at large coordinates and both signs;
##   - classify_brick agrees with fill_brick (an "empty" brick fills with air, a "uniform" one with
##     its value) at every ring level used (0-7);
##   - far levels drop fine octaves but stay close to the full-detail height;
##   - the top of the ground at far levels is grass, sand, snow or cliff, never dirt (user, 2026-12-07);
##   - the sea (terrain_gen.h SEA_LEVEL, Docs/WaterPlan.md step 4): beaches and the sea bed are sand,
##     and no cave is open under the sea level where the surface is under it + SEA_SEAL (the sea
##     never meets a cave);
##   - cost: ns per height, us per brick.
##     godot --headless --path . --script res://tools/probes/gen_probe.gd


func _run() -> void:
	var a := VoxCore.gen_height(7, 1234, -5678, 0)
	check("same seed, same height", a == VoxCore.gen_height(7, 1234, -5678, 0), str(a))
	var differ := 0
	for i in 50:
		if VoxCore.gen_height(7, i * 1000, i * 777, 0) != VoxCore.gen_height(8, i * 1000, i * 777, 0):
			differ += 1
	check("another seed gives other terrain", differ > 40, "%d of 50 differ" % differ)
	# Far from the origin (+-100 km) and across zero: heights stay in the designed range.
	var lo := 1 << 30
	var hi := -(1 << 30)
	for i in 2000:
		var x := (i * 104729) % 4000000 - 2000000
		var z := (i * 7919) % 4000000 - 2000000
		var h := VoxCore.gen_height(7, x, z, 0)
		lo = mini(lo, h)
		hi = maxi(hi, h)
	note("heights over +-100 km: %.1f .. %.1f m" % [lo * 0.05, hi * 0.05])
	check("heights stay within -100 .. +600 m", lo > -2000 and hi < 12000, "%d..%d" % [lo, hi])
	# Neighbouring columns differ by little at full detail (no seams at lattice or zero crossings).
	var jump := 0
	for x in range(-300, 300):
		jump = maxi(jump, absi(VoxCore.gen_height(7, x + 1, 17, 0) - VoxCore.gen_height(7, x, 17, 0)))
	check("adjacent columns differ by under 1 m", jump < 20, "%d voxels" % jump)
	# Far levels: dropped octaves change the height by at most their amplitudes (5 + 22 + 90).
	var dev := 0
	for i in 500:
		var x := i * 397 - 100000
		var z := i * 211 + 3000
		dev = maxi(dev, absi(VoxCore.gen_height(7, x, z, 7) - VoxCore.gen_height(7, x, z, 0)))
	check("level 7 height within 117 voxels of full detail", dev <= 117, "%d" % dev)
	for level in [0, 1, 3, 5, 7]:
		var r: Dictionary = VoxCore.gen_check_bricks(7, level, 60)
		note("level %d: %d empty, %d uniform, %d mixed bricks; top voxel grass/sand/snow/cliff in %d of %d columns" % [
				level, r.empty, r.uniform, r.mixed, r.surface_grass_sand_snow_or_cliff, r.surface_columns])
		check("level %d: classify agrees with fill" % level, r.mismatched_voxels == 0, str(r.mismatched_voxels))
		check("level %d: the surface is grass, sand (beaches, sea bed), snow or cliff (not dirt)" % level,
				r.surface_grass_sand_snow_or_cliff * 100 >= r.surface_columns * 99, "%d of %d" % [r.surface_grass_sand_snow_or_cliff, r.surface_columns])
	_sea()
	var b: Dictionary = VoxCore.gen_bench(7)
	note("cost: %.0f ns per height, %.1f us per brick (heights + fill)" % [b.ns_per_height, b.us_per_brick_column_and_fill])
	check("a height costs under 1 us", b.ns_per_height < 1000.0, "%.0f ns" % b.ns_per_height)


const SEA_LEVEL := 3600  ## terrain_gen.h SEA_LEVEL, SEA_BEACH, SEA_SEAL
const SEA_BEACH := 30
const SEA_SEAL := 60


func _sea() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	# Columns under the level + the seal (sea, shore), within 20 km.
	var cols := []
	var tries := 0
	while cols.size() < 160 and tries < 20000:
		tries += 1
		var x := rng.randi_range(-400000, 400000)
		var z := rng.randi_range(-400000, 400000)
		var h := VoxCore.gen_height(7, x, z, 0)
		if h < SEA_LEVEL + SEA_SEAL:
			cols.append(Vector3i(x, h, z))
	note("sea: %d sea or shore columns found in %d tries" % [cols.size(), tries])
	# The top voxel of a beach or sea-bed column is sand (or cliff rock on a steep slope).
	var sand := 0
	var beach := 0
	var cliff := 0
	for c in cols:
		if c.y >= SEA_LEVEL + SEA_BEACH:
			continue
		beach += 1
		var m := (VoxCore.gen_voxel(7, 0, c.x, c.y - 1, c.z) >> 16) & 0xFF
		sand += 1 if m == 7 else 0
		cliff += 1 if m == 3 else 0
	check("sea: the top of beaches and the sea bed is sand (cliffs rock)", beach > 50 and sand + cliff == beach and sand * 2 >= beach,
			"%d sand, %d cliff of %d" % [sand, cliff, beach])
	# Under the sea level in those columns: no air below the surface (no cave), 0-40 m down.
	var air := 0
	var tested := 0
	for c in cols:
		for k in 6:
			var y: int = mini(c.y, SEA_LEVEL) - 1 - rng.randi_range(0, 800)
			tested += 1
			air += 1 if VoxCore.gen_voxel(7, 0, c.x, y, c.z) == 0 else 0
	check("sea: no cave under the sea level near the sea", air == 0, "%d air of %d voxels" % [air, tested])
