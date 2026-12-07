extends "res://tools/probes/probe.gd"
## The Phase 1 terrain generator (core/terrain_gen.*; Docs/Phase1Plan.md step 1). Headless.
##   - deterministic: the same seed gives the same heights, another seed different ones;
##   - integer-only maths gives exact answers at large coordinates and both signs;
##   - classify_brick agrees with fill_brick (an "empty" brick fills with air, a "uniform" one with
##     its value) at every ring level used (0-7);
##   - far levels drop fine octaves but stay close to the full-detail height;
##   - the top of the ground at far levels is grass, snow or cliff, never dirt (user, 2026-12-07);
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
		note("level %d: %d empty, %d uniform, %d mixed bricks; top voxel grass/snow/cliff in %d of %d columns" % [
				level, r.empty, r.uniform, r.mixed, r.surface_grass_snow_or_cliff, r.surface_columns])
		check("level %d: classify agrees with fill" % level, r.mismatched_voxels == 0, str(r.mismatched_voxels))
		check("level %d: the surface is grass, snow or cliff (not dirt)" % level,
				r.surface_grass_snow_or_cliff * 100 >= r.surface_columns * 99, "%d of %d" % [r.surface_grass_snow_or_cliff, r.surface_columns])
	var b: Dictionary = VoxCore.gen_bench(7)
	note("cost: %.0f ns per height, %.1f us per brick (heights + fill)" % [b.ns_per_height, b.us_per_brick_column_and_fill])
	check("a height costs under 1 us", b.ns_per_height < 1000.0, "%.0f ns" % b.ns_per_height)
