extends "res://tools/probes/probe.gd"
## What digs take, by material, and the ore in the planet's rock (Docs/PlanetPlan.md section 24). Headless.
##  1. A dig's count is the voxels a slow walk over the generated bricks finds in the ball, material by material.
##  2. The same dig again takes nothing; two that overlap take together what one walk over both finds.
##  3. Dug out of a fill: the fill's material.
##  4. A dig past ring 0, and with the rings not built yet, is counted the same.
##  5. The same balls on two areas' grids take the same ore to a few percent: deposits lie in the world, not in a grid.
##  6. There is ore, all four kinds, a small share of the rock; no gold high up.
##  7. What it costs: the main thread's part of a dig, the worker's for the biggest.
##     godot --headless --path . --script res://tools/probes/dig_count_probe.gd

const SEED := 7
const ORE_NAMES := ["coal", "iron ore", "copper ore", "gold ore"]
var planet := VoxelPlanet.new()
var rng := RandomNumberGenerator.new()


func _rings(q: Quaternion) -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(q)
	r.create(1, SEED, 6)
	r.count_digs = true
	return r


func _counted(r: VoxelRings) -> Dictionary:
	var sum := {}
	while r.is_counting_digs():
		r.take_filled()
		var got := r.take_dug()
		for m: int in got:
			sum[m] = int(sum.get(m, 0)) + int(got[m])
		OS.delay_msec(1)
	return sum


func _dig(r: VoxelRings, at: Vector3, radius: float) -> Dictionary:
	r.edit_sphere(at, radius, 0, 0)
	return _counted(r)


func _total(d: Dictionary) -> int:
	var n := 0
	for m: int in d:
		n += int(d[m])
	return n


## By hand: the generator's voxels whose centres are in any of the balls [grid corner, radius in voxels].
func _walk(q: Quaternion, balls: Array) -> Dictionary:
	var lo := Vector3i.MAX
	var hi := Vector3i.MIN
	for b: Array in balls:
		lo = lo.min(b[0] - Vector3i.ONE * b[1])
		hi = hi.max(b[0] + Vector3i.ONE * b[1])
	var out := {}
	for bz in range(lo.z >> 4, (hi.z >> 4) + 1):
		for by in range(lo.y >> 4, (hi.y >> 4) + 1):
			for bx in range(lo.x >> 4, (hi.x >> 4) + 1):
				var v: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, bx, by, bz, q)
				for i in 4096:
					if v[i] == 0:
						continue
					var c := Vector3(bx * 16 + (i & 15) + 0.5, by * 16 + ((i >> 4) & 15) + 0.5, bz * 16 + (i >> 8) + 0.5)
					for b: Array in balls:
						if c.distance_squared_to(Vector3(b[0])) <= float(b[1] * b[1]):
							var m := (v[i] >> 16) & 255
							out[m] = int(out.get(m, 0)) + 1
							break
	return out


func _same(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for m: int in a:
		if int(a[m]) != int(b.get(m, -1)):
			return false
	return true


func _land(least: float, most := 1e9) -> Vector3:
	while true:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var h := planet.surface_radius(d) - planet.get_radius()
		if h > least and h < most:
			return d
	return Vector3.UP


func _run() -> void:
	planet.create(SEED, 256)
	rng.seed = 11
	var d := _land(15.0)
	var side := d.cross(Vector3(0.3, 0.5, 0.8)).normalized()
	var q := planet.chart_centred(d, side)
	var ground := planet.surface_radius(d)
	var top := d * ground
	var r := _rings(q)
	# (The dig's middle in the grid, as edit_sphere rounds it: a corner's own point stays that corner.)
	var g := Vector3i(0, roundi((ground - planet.get_radius()) / 0.05) + 3600, 0)
	var at := r.grid_to_world(Vector3(g))
	var first := _dig(r, at, 0.8)
	var by_hand := _walk(q, [[g, 16]])
	check("a dig's count is what a walk over the ground finds", _total(first) > 4000 and first.size() >= 3 and _same(first, by_hand), "%s; by hand %s" % [PlanetTool.volumes(first), by_hand])
	var again := _dig(r, at, 0.8)
	var g2 := g + Vector3i(9, -4, 3)
	var second := _dig(r, r.grid_to_world(Vector3(g2)), 0.8)
	var both := _walk(q, [[g, 16], [g2, 16]])
	for m: int in first:
		second[m] = int(second.get(m, 0)) + int(first[m])
	check("nothing is counted twice", again.is_empty() and _same(second, both), "again %s; two that overlap %s, by hand %s" % [again, second, both])
	r.edit_sphere(at, 0.5, 1, VoxelRings.make_value(Color(0.8, 0.8, 0.2), 7))
	var filled := _dig(r, at, 0.5)
	var ball := 0
	for z in range(-10, 10):
		for y in range(-10, 10):
			for x in range(-10, 10):
				ball += 1 if Vector3(x + 0.5, y + 0.5, z + 0.5).length_squared() <= 100.0 else 0
	check("a fill dug out is its own material", filled.size() == 1 and int(filled.get(7, 0)) == ball, "%s of a ball of %d" % [filled, ball])

	# These rings were never updated, so ring 0 holds nothing at all: the same counts as rings standing there.
	var built := _rings(q)
	while int(built.get_frame_stats().get("rings_ready", 0)) < 1:
		built.update(top, 50.0, 1 << 26)
		await process_frame
	var near := _dig(built, at, 0.8)
	var far_g := Vector3i(2400, 0, 0)  # 120 m off: past ring 0
	far_g.y = VoxCore.gen_height(SEED, far_g.x, far_g.z, 0, q)
	var far_built := _dig(built, built.grid_to_world(Vector3(far_g)), 0.8)
	check("the count does not ask what the rings hold", _same(near, first) and _same(far_built, _walk(q, [[far_g, 16]])) and _total(far_built) > 4000,
			"built %s; 120 m away %s" % [near, far_built])

	var t := Time.get_ticks_usec()
	for k in 50:
		built.edit_sphere(built.grid_to_world(Vector3(far_g + Vector3i(40 * k, 0, 0))), 0.5, 0, 0)
	var with_count := (Time.get_ticks_usec() - t) / 50.0
	_counted(built)
	built.count_digs = false
	t = Time.get_ticks_usec()
	for k in 50:
		built.edit_sphere(built.grid_to_world(Vector3(far_g + Vector3i(40 * k, 0, 200))), 0.5, 0, 0)
	var without := (Time.get_ticks_usec() - t) / 50.0
	var one := _rings(q)
	t = Time.get_ticks_usec()
	_dig(one, d * (ground - 15.0), 20.0)
	var took := (Time.get_ticks_usec() - t) / 1000.0

	# Ore: balls of 10 m deep in the rock at places over the planet, on two grids each.
	var sums := [{}, {}]
	var high_gold := 0
	for k in 24:
		var high := k >= 18
		var p := _land(95.0) if high else _land(5.0, 60.0)
		var c := p * (planet.surface_radius(p) - (25.0 if high else 30.0))
		for which in 2:
			var axis := p if which == 0 else p.rotated(p.cross(Vector3.UP).normalized(), 0.04)
			var rr := _rings(planet.chart_centred(axis, axis.cross(Vector3(0.2 + which, 0.9, 0.1)).normalized()))
			var got := _dig(rr, c, 10.0)
			for m: int in got:
				sums[which][m] = int(sums[which].get(m, 0)) + int(got[m])
			if high:
				high_gold += int(got.get(12, 0))
	var ore := [0, 0]
	var apart := 0.0
	var all_kinds := true
	for m in [9, 10, 11, 12]:
		for which in 2:
			ore[which] += int(sums[which].get(m, 0))
		all_kinds = all_kinds and int(sums[0].get(m, 0)) > 0
		apart = maxf(apart, absf(float(sums[0].get(m, 0)) / maxf(1.0, float(sums[1].get(m, 0))) - 1.0))
	note("24 balls of 10 m: %s" % [PlanetTool.volumes(sums[0])])
	note("the same on other grids: %s" % [PlanetTool.volumes(sums[1])])
	check("ore lies in the world, not in a grid", apart < 0.1, "the most any kind differs: %.1f%%" % (apart * 100.0))
	var share := float(ore[0]) / _total(sums[0])
	check("all four ores, a small share of the rock, no gold high up", all_kinds and share > 0.001 and share < 0.02 and high_gold == 0, "%.2f%% of the voxels" % (share * 100.0))
	check("a dig costs the main thread no more for being counted, the biggest is counted within a second", with_count - without < 100.0 and took < 1000.0,
			"0.5 m dig %.0f us with the count, %.0f without; 20 m ball %.0f ms, %.0f of the workers'" % [with_count, without, took, one.get_dig_count_ms()])
