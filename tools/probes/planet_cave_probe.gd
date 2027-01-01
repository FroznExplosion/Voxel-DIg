extends SceneTree

## The planet's caves (Docs/CavePlan.md), headless, from the generator (VoxCore.gen_brick_dense):
##  1. One shape in every area: caves found on one area's grid are air at the same world points on a
##     neighbouring area's (its cells turned and placed otherwise), but for the voxels at their walls. A
##     brick wrongly ruled out as cave-free on either grid would show as a missing block.
##  2. No cave opens under the sea's level where the ground is under SEA_LEVEL + SEA_SEAL.
##  3. Tunnels break the surface somewhere (entrances) and ring 1 (sampled directly) has ring 0's shallow
##     tunnels.
##  4. What a brick costs, with caves and without.
##     godot --headless --path . --script res://tools/probes/planet_cave_probe.gd

const SEED := 7
var _n := 0
var _bad := 0


func _init() -> void:
	_run.call_deferred()


func check(what: String, ok: bool, detail: String) -> void:
	_n += 1
	if not ok:
		_bad += 1
	print("[planet_cave] %2d %s  %s  (%s)" % [_n, "ok  " if ok else "FAIL", what, detail])


var _cache := {}


func _voxel(chart: Quaternion, which: int, level: int, v: Vector3i) -> int:
	var b := Vector3i(v.x >> 4, v.y >> 4, v.z >> 4)
	var key := [which, level, b]
	if not _cache.has(key):
		_cache[key] = VoxCore.gen_brick_dense(SEED, level, b.x, b.y, b.z, chart)
	return _cache[key][(v.x & 15) + 16 * ((v.y & 15) + 16 * (v.z & 15))]


func _run() -> void:
	var planet := VoxelPlanet.new()
	planet.create(SEED, 256)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var air := 0
	var air_same := 0
	var rock := 0
	var rock_same := 0
	var bricks := 0
	var cave_bricks := 0
	var sea_open := 0
	var sea_seen := 0
	var shallow := 0
	var shallow_same := 0
	var entrances := 0
	var t_end := Time.get_ticks_msec() + 40000
	while cave_bricks < 60 and Time.get_ticks_msec() < t_end:
		# Two areas' grids ~600 m apart, turned otherwise, a place between them.
		var c := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var tan := c.cross(Vector3(rng.randfn(), rng.randfn(), rng.randfn())).normalized()
		var charts := [planet.chart_centred(c, tan), planet.chart_centred(c.rotated(tan, 0.3), tan.rotated(c, 0.7))]
		for k in 200:
			var d := c.rotated(tan, rng.randf_range(0.0, 0.3)).rotated(c, rng.randf_range(-0.05, 0.05))
			var g := planet.chart_to_grid(charts[0], d * 2000.0)
			var bx := floori(g.x / 16.0)
			var bz := floori(g.z / 16.0)
			var h := VoxCore.gen_height(SEED, bx * 16 + 8, bz * 16 + 8, 0, charts[0])
			var by := (h - rng.randi_range(8, 780)) >> 4
			bricks += 1
			var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, bx, by, bz, charts[0])
			if dense.count(0) == 0 or by * 16 + 32 > h:
				continue
			cave_bricks += 1
			for i in range(0, 4096, 7):
				var v := Vector3i(bx * 16 + (i & 15), by * 16 + ((i >> 4) & 15), bz * 16 + (i >> 8))
				var col := VoxCore.gen_height(SEED, v.x, v.z, 0, charts[0])
				if v.y >= col:
					continue
				var w := planet.chart_to_world(charts[0], Vector3(v) + Vector3.ONE * 0.5)
				var g2 := planet.chart_to_grid(charts[1], w)
				var other := _voxel(charts[1], 1, 0, Vector3i(floori(g2.x), floori(g2.y), floori(g2.z)))
				if dense[i] == 0:
					air += 1
					air_same += 1 if other == 0 else 0
				else:
					rock += 1
					rock_same += 1 if other != 0 else 0
			_cache.clear()
		# Shallow tunnels: ring 1's voxels against ring 0's, and columns whose top voxel is gone.
		for k in 120:
			var g := planet.chart_to_grid(charts[0], c.rotated(tan, rng.randf_range(0.0, 0.2)) * 2000.0)
			var bx := floori(g.x / 32.0)
			var bz := floori(g.z / 32.0)
			var h := VoxCore.gen_height(SEED, bx * 32 + 16, bz * 32 + 16, 1, charts[0])
			var by := (h - 40) >> 5
			var one: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 1, bx, by, bz, charts[0])
			for i in range(0, 4096, 5):
				if one[i] != 0:
					continue
				var v := Vector3i(bx * 32 + 2 * (i & 15), by * 32 + 2 * ((i >> 4) & 15), bz * 32 + 2 * (i >> 8))
				if v.y > VoxCore.gen_height(SEED, v.x, v.z, 0, charts[0]) - 8:
					continue  # the surface
				shallow += 1
				shallow_same += 1 if _voxel(charts[0], 0, 0, v) == 0 or _voxel(charts[0], 0, 0, v + Vector3i.ONE) == 0 else 0
			_cache.clear()
	for k in 40000:
		if entrances >= 3 or Time.get_ticks_msec() > t_end + 10000:
			break
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var r := planet.surface_radius(d)
		if r < 2004.0:
			continue
		var chart := planet.chart_centred(d, d.cross(Vector3(0.2, 0.5, 0.8)).normalized())
		var h := VoxCore.gen_height(SEED, 0, 0, 0, chart)
		var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, 0, (h - 2) >> 4, 0, chart)
		if dense[16 * ((h - 2) & 15)] == 0:
			entrances += 1
			print("[planet_cave]    an entrance at direction %s, %.0f m over the sea" % [d, r - 2000.0])
	# Under the sea and its shore (the cave noises are as likely to carve there), and as deep well inland.
	var inland_open := 0
	for k in 60000:
		if sea_seen > 400000 or Time.get_ticks_msec() > t_end + 20000:
			break
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var r := planet.surface_radius(d)
		if r < 1990.0 or r > 2015.0:
			continue
		var chart := planet.chart_centred(d, d.cross(Vector3(0.2, 0.5, 0.8)).normalized())
		var h := VoxCore.gen_height(SEED, 8, 8, 0, chart)
		var by := (mini(h, 3600) - rng.randi_range(40, 400)) >> 4
		var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, 0, by, 0, chart)
		if h < 3630:
			sea_seen += 4096
			sea_open += dense.count(0)
		elif h > 3700:
			inland_open += dense.count(0)
	check("caves have one shape in every area", cave_bricks >= 30 and air_same > air * 0.93 and rock_same > rock * 0.93,
			"%d of %d bricks hold one; %d of %d cave voxels are air on a neighbouring area's grid, %d of %d rock ones rock" % [
				cave_bricks, bricks, air_same, air, rock_same, rock])
	check("no cave opens under the sea", sea_open == 0 and sea_seen > 100000 and inland_open > 0, "%d of %d voxels; %d inland" % [sea_open, sea_seen, inland_open])
	check("ring 1 shows ring 0's shallow tunnels", shallow > 200 and shallow_same > shallow * 0.93, "%d of %d open in both" % [shallow_same, shallow])
	check("tunnels break the surface", entrances >= 3, "%d entrances" % entrances)
	var chart := planet.chart_centred(Vector3(0.3, 1.0, 0.2).normalized(), Vector3.RIGHT)
	var ms := [0.0, 0.0]
	var count := [0, 0]
	for k in 3000:
		var bx := rng.randi_range(-600, 600)
		var bz := rng.randi_range(-600, 600)
		var by := (VoxCore.gen_height(SEED, bx * 16, bz * 16, 0, chart) - rng.randi_range(40, 780)) >> 4
		var t0 := Time.get_ticks_usec()
		var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, bx, by, bz, chart)
		var dt := float(Time.get_ticks_usec() - t0)
		var which := 1 if dense.count(0) > 0 else 0
		ms[which] += dt
		count[which] += 1
	print("[planet_cave]    a brick (heights included): %.0f us without a cave (%d), %.0f us with one (%d)" % [
			ms[0] / maxi(1, count[0]), count[0], ms[1] / maxi(1, count[1]), count[1]])
	print("[planet_cave] %d checks, %d failed" % [_n, _bad])
	quit(0 if _bad == 0 else 1)
