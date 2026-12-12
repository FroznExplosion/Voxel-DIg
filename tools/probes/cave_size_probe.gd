extends "res://tools/probes/probe.gd"
## How big the caves are (Docs/CavePlan.md), from the CPU generator. Headless.
## Random level-0 columns; down each, cave voxels (air under the surface); from each, the clear
## height (air run along y) and the narrower of the widths along x and z. The player is 1.8 m tall
## and 0.6 m wide (PlayerCharacter): a cave they can walk in needs ~2 m clear height and ~1 m width.
##     godot --headless --path . --script res://tools/probes/cave_size_probe.gd

const SEED := 7
const COLUMNS := 3000
const VS := 0.05


func _run_len(x: int, y: int, z: int, d: Vector3i) -> int:
	var n := 1
	for sgn in [1, -1]:
		var p: Vector3i = Vector3i(x, y, z) + d * int(sgn)
		while n < 400 and VoxCore.gen_voxel(SEED, 0, p.x, p.y, p.z) == 0:
			n += 1
			p += d * int(sgn)
	return n


func _run() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var heights := []
	var widths := []
	var tunnel_cols := 0
	for i in COLUMNS:
		var x := rng.randi_range(-40000, 40000)
		var z := rng.randi_range(-40000, 40000)
		var h := VoxCore.gen_height(SEED, x, z, 0)
		# Every 10 cm from 1 m to 40 m down; the first cave voxel found per column.
		for d in range(20, 800, 2):
			var y := h - d
			if VoxCore.gen_voxel(SEED, 0, x, y, z) == 0:
				tunnel_cols += 1
				var run := _run_len(x, y, z, Vector3i(0, 1, 0))
				heights.append(run)
				# Widths at the middle of the clear height (y is its top: the first air from above).
				var ym := y - run / 2
				widths.append(mini(_run_len(x, ym, z, Vector3i(1, 0, 0)), _run_len(x, ym, z, Vector3i(0, 0, 1))))
				break
	var walkable := 0
	for k in heights.size():
		if heights[k] * VS >= 2.0 and widths[k] * VS >= 1.0:
			walkable += 1
	heights.sort()
	widths.sort()
	var pct := func(a: Array, q: float) -> float: return a[int(q * (a.size() - 1))] * VS if a.size() > 0 else 0.0
	note("%d of %d columns cross a cave within 40 m" % [tunnel_cols, COLUMNS])
	note("clear height m: p10 %.2f  median %.2f  p90 %.2f" % [pct.call(heights, 0.1), pct.call(heights, 0.5), pct.call(heights, 0.9)])
	note("narrower width m: p10 %.2f  median %.2f  p90 %.2f" % [pct.call(widths, 0.1), pct.call(widths, 0.5), pct.call(widths, 0.9)])
	note("walkable (2 m high, 1 m wide) where crossed: %.0f%%" % [100.0 * walkable / maxi(1, heights.size())])
	check("caves exist", tunnel_cols > 0, "%d columns" % tunnel_cols)
