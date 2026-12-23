extends SceneTree

## The planet's edits kept per area (Docs/PlanetPlan.md section 19), headless: VoxelPlanetEdits. The
## reference is the plain way: every edit of the planet, one after another, into fresh rings.
##  1. The voxels near many random edits (spheres, pieces) are the same either way, in several areas.
##  2. An area's rings get the edits within their reach only.
##  3. Left (its log compacted or not) and come back to, edits made meanwhile included: the same voxels.
##  4. Big pieces, more than one log can hold: none is lost (the plain way loses some).
##  5. A dropped set of rings and its successor from one kept log do not disturb each other.
##  6. A piece of 8 mixed values made on one area's grid keeps each value where it was on another's.
##  7. What a switch costs the main thread with 100,000 edits over the whole planet (printed).
##     godot --headless --path . --script res://tools/probes/planet_store_probe.gd

const SEED := 7
var planet := VoxelPlanet.new()
var rng := RandomNumberGenerator.new()
var dirs: Array[Vector3] = []
var charts: Array[Quaternion] = []
var _n := 0
var _bad := 0


func _init() -> void:
	_run.call_deferred()


func check(what: String, ok: bool, detail: String) -> void:
	_n += 1
	if not ok:
		_bad += 1
	print("[planet_store] %2d %s  %s  (%s)" % [_n, "ok  " if ok else "FAIL", what, detail])


func _rings(a: int) -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(charts[a])
	r.create(1, SEED, 2)
	return r


func _store() -> VoxelPlanetEdits:
	var s := VoxelPlanetEdits.new()
	for a in dirs.size():
		s.add_area(dirs[a], charts[a])
	return s


## Edits are [centre, radius, mode, value] or VoxelMaskEdits.
func _add(s: VoxelPlanetEdits, list: Array) -> void:
	for e in list:
		if e is VoxelMaskEdits:
			s.add_masks(e)
		else:
			s.add_sphere(e[0], e[1], e[2], e[3])


func _play(r: VoxelRings, list: Array) -> void:
	for e in list:
		if e is VoxelMaskEdits:
			r.play_mask_edits(e)
		else:
			r.edit_sphere(e[0], e[1], e[2], e[3])
	while r.is_catching_up():  # big pieces of another grid are worked out on a worker
		r.update(Vector3.UP * 2000.0, 8.0, 64 << 20)
		OS.delay_msec(1)


## Rings of area `a` started from the store, their log landed.
func _started(s: VoxelPlanetEdits, a: int) -> VoxelRings:
	var r := _rings(a)
	s.start_rings(a, r)
	while r.is_waiting_for_edits():
		r.update(dirs[a] * 2100.0, 1.0, 1 << 20)
		OS.delay_msec(1)
	return r


func _at(a: int, arc_m: float) -> Vector3:
	var t := dirs[a].cross(Vector3.UP if absf(dirs[a].y) < 0.9 else Vector3.RIGHT).normalized().rotated(dirs[a], rng.randf() * TAU)
	return dirs[a].rotated(t, arc_m / 2000.0)


## `n` edits lying over one another in clumps around area `a`, and the clumps' places.
func _clump(a: int, n: int, spots: Array) -> Array:
	var out := []
	var at := Vector3.ZERO
	for i in n:
		if i % 10 == 0:
			var d := _at(a, rng.randf_range(0.0, 420.0))
			at = d * planet.surface_radius(d)
			spots.append(at)
		var c := at + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		var mode := rng.randi_range(0, 2)
		if i % 5 == 4:
			var r := VoxelRings.new()
			r.set_planet_chart(charts[a])
			var g: Vector3 = r.world_to_grid(c)
			out.append(VoxelMaskEdits.debug_box(charts[a], Vector3i(g), Vector3i(rng.randi_range(5, 90), rng.randi_range(5, 40), rng.randi_range(5, 40)), mode % 2, 1000 + i))
		else:
			out.append([c, rng.randf_range(0.3, 1.5), mode, 1000 + i])
	return out


## Voxels that differ around `spots`: [differing, not the bare ground].
func _differ(x: VoxelRings, y: VoxelRings, bare: VoxelRings, spots: Array, per := 400) -> Array:
	var bad := 0
	var edited := 0
	for s in spots:
		var g: Vector3 = x.world_to_grid(s)
		for k in per:
			var v := Vector3i(g) + Vector3i(rng.randi_range(-45, 45), rng.randi_range(-45, 45), rng.randi_range(-45, 45))
			var a: int = x.expected_voxel(0, v)
			bad += 1 if a != y.expected_voxel(0, v) else 0
			edited += 1 if a != bare.expected_voxel(0, v) else 0
	return [bad, edited]


func _nearest(a: int) -> int:
	var best := -1
	for b in dirs.size():
		if b != a and (best < 0 or dirs[b].dot(dirs[a]) > dirs[best].dot(dirs[a])):
			best = b
	return best


func _compact(r: VoxelRings, a: int) -> bool:
	r.compact_now()
	for i in 3000:
		r.update(dirs[a] * 2100.0, 1.0, 1 << 20)
		await process_frame
		if int(r.get_compaction_stats().get("done", 0)) > 0:
			return true
	return false


func _run() -> void:
	rng.seed = 5
	planet.create(SEED, 256)
	for f in 6:
		var u: Vector3 = planet.chart_axes(VoxCore.planet_face_chart(f))[1]
		for j in 5:
			for i in 5:
				var d := planet.to_world(f, Vector3((-0.8 + 0.4 * i) * 32768.0, 3600.0, (-0.8 + 0.4 * j) * 32768.0)).normalized()
				dirs.append(d)
				charts.append(planet.chart_centred(d, u))

	# 1, 2.
	var s := _store()
	var list := []
	var spots := {}
	var home := [12, 0, 74, 149]  # mid-face, by a corner, two more
	for a in home:
		spots[a] = []
		list.append_array(_clump(a, 60, spots[a]))
	var next := _nearest(0)
	list.append_array(_clump(next, 60, spots[0]))  # over the boundary, on another grid
	_add(s, list)
	var bad := 0
	var edited := 0
	for a in home:
		var x := _started(s, a)
		var y := _rings(a)
		_play(y, list)
		var d := _differ(x, y, _rings(a), spots[a])
		bad += d[0]
		edited += d[1]
	check("rings started from the store hold the voxels every edit in turn makes", bad == 0 and edited > 1000,
			"%d of the voxels looked at differ, %d of them edited; %d edits, 4 areas" % [bad, edited, list.size()])
	var some := s.get_count_within(12)
	check("only the edits within an area's reach are given to it", some >= 60 and some < list.size() and s.get_count_within(149) < list.size(),
			"%d and %d of %d" % [some, s.get_count_within(149), list.size()])

	# 3.
	for compacted in [false, true]:
		var x := _started(s, 0)
		var done := true
		if compacted:
			done = await _compact(x, 0)
		s.keep(0, x)
		var more := _clump(0, 20, spots[0]) + _clump(next, 20, spots[0]) + _clump(149, 10, spots[149])
		_add(s, more)
		list.append_array(more)
		var back := _started(s, 0)
		var y := _rings(0)
		_play(y, list)
		var d := _differ(back, y, _rings(0), spots[0])
		check("left%s and come back to, with edits made meanwhile, the area is the same" % (" with its log compacted" if compacted else ""),
				done and s.get_kept_count() >= 1 and d[0] == 0 and d[1] > 1000 and back.has_all_edits(), "%d differ, %d edited; %s" % [d[0], d[1], back.get_start_stats()])

	# 5. Two sets of rings from one kept log, each edited its own way.
	var p := _started(s, 0)
	var q := _started(s, 0)
	var other := []
	var mine := _clump(0, 40, other)
	var theirs := _clump(0, 40, other)
	for i in 40:  # turn about: both write past the same kept ops
		_play(p, [mine[i]])
		_play(q, [theirs[i]])
	var yp := _rings(0)
	_play(yp, list + mine)
	var yq := _rings(0)
	_play(yq, list + theirs)
	var dp := _differ(p, yp, _rings(0), other, 1000)
	var dq := _differ(q, yq, _rings(0), other, 1000)
	check("two sets of rings from one kept log are apart", dp[0] + dq[0] == 0 and dp[1] > 300 and dq[1] > 300,
			"%d and %d differ, %d and %d edited" % [dp[0], dq[0], dp[1], dq[1]])

	# 4. 7 solid slabs of 8 values in the air, each 12.8 x 3.2 x 12.8 m: over 0.8 M uints each, and a log takes 4.2 M
	# (once a piece's op was a box of bits, 24 of one value were enough).
	var big := _store()
	var slabs := []
	var tops := []
	var probe := _rings(12)
	for k in 7:
		var d := _at(12, 40.0 * k)
		var g: Vector3 = probe.world_to_grid(d * (planet.surface_radius(d) + 30.0))
		slabs.append(VoxelMaskEdits.debug_box(charts[12], Vector3i(g), Vector3i(256, 64, 256), 1, 777 + 10 * k, 8))
		tops.append(Vector3i(g) + Vector3i(128, 32, 128))
	_add(big, slabs)
	var t0 := Time.get_ticks_msec()
	var held := _started(big, 12)
	var took := Time.get_ticks_msec() - t0
	var plain := _rings(12)
	_play(plain, slabs)
	var lost := 0
	var lost_plain := 0
	for k in 7:
		lost += 1 if held.expected_voxel(0, tops[k]) == 0 else 0
		lost_plain += 1 if plain.expected_voxel(0, tops[k]) == 0 else 0
	check("no big piece is lost where they are more than a log can hold", lost == 0 and lost_plain > 0 and held.has_all_edits(),
			"%d of 7 lost, the plain way %d; ready after %d ms: %s" % [lost, lost_plain, took, held.get_start_stats()])

	# 6.
	var here := _rings(12)
	var there := _rings(_nearest(12))
	# Between the two, and well off the line from one to the other, where the grids lie turned and stretched.
	var mid := dirs[12].slerp(dirs[_nearest(12)], 0.4).rotated(dirs[12], 0.35)
	var at: Vector3 = here.world_to_grid(mid * (planet.surface_radius(mid) + 30.0))
	var box := VoxelMaskEdits.debug_box(charts[12], Vector3i(at), Vector3i(70, 40, 50), 1, 5000, 8)
	_play(here, [box])
	_play(there, [box])
	var c: Vector3 = there.world_to_grid(here.grid_to_world(at + Vector3(35, 20, 25)))
	var wrong := 0
	var seen := {}
	var looked := 0
	for k in 20000:
		var v := Vector3i(c) + Vector3i(rng.randi_range(-45, 45), rng.randi_range(-22, 22), rng.randi_range(-45, 45))
		var g: Vector3 = here.world_to_grid(there.grid_to_world(Vector3(v) + Vector3.ONE * 0.5))
		var f := g - g.floor()
		if minf(f.x, minf(f.z, minf(1.0 - f.x, 1.0 - f.z))) < 0.02:
			continue  # too near a voxel's edge for these floats
		var is_: int = there.expected_voxel(0, v)
		wrong += 1 if is_ != here.expected_voxel(0, Vector3i(g.floor())) else 0
		seen[is_] = true
		looked += 1
	check("a piece's values stay in place on another area's grid", wrong == 0 and seen.size() == 9, "%d of %d wrong, %d values and air" % [wrong, looked, seen.size() - 1])

	# 7. Last: closing waits for the compaction of so many, once it has begun.
	var lots := _store()
	var many := []
	for i in 100000:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		many.append([d * 2010.0, 1.0, 0, 0])
	_add(lots, many)
	var t1 := Time.get_ticks_usec()
	_play(_rings(12), many)
	var t2 := Time.get_ticks_usec()
	var made := _rings(12)
	var t3 := Time.get_ticks_usec()
	lots.start_rings(12, made)
	var t4 := Time.get_ticks_usec()
	while made.is_waiting_for_edits():
		made.update(dirs[12] * 2100.0, 1.0, 1 << 20)
		OS.delay_msec(1)
	print("[planet_store]    100,000 edits over the planet, %d in reach: main thread %.2f ms to start; %s; the plain way %.1f ms (with making the rings)" % [
			lots.get_count_within(12), (t4 - t3) / 1000.0, made.get_start_stats(), (t2 - t1) / 1000.0])
	print("[planet_store] %d checks, %d failed" % [_n, _bad])
	quit(0 if _bad == 0 else 1)
