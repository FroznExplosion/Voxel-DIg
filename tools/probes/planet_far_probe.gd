extends SceneTree

## Far editing on the planet (Docs/PlanetPlan.md section 14), headless: VoxelRings.raycast's curved ray.
##  1. Far rays (100 m - 1.5 km, from 60-400 m up) end on the straight world ray, in a solid voxel, the
##     voxel before it open, and nothing solid on the ray before that (sampled every 2.5 cm by
##     expected_voxel: the generator and the ops, no walk).
##  2. The same through ring 0's voxels (settled) into the ground near the camera.
##  3. A 20 m dig 200 m and 1 km away lowers the ground there; a ball put 1 km away is hit in the air.
##  4. The same edits replayed on a second set of rings (as an area switch does) read the same.
##  5. After compaction (the ops one Delta) the rays still end in the same voxels.
##     godot --headless --path . --script res://tools/probes/planet_far_probe.gd

const SEED := 7
var rings: VoxelRings
var chart := Quaternion.IDENTITY
var up := Vector3.UP  ## the chart's centre direction
var _n := 0
var _bad := 0


func _init() -> void:
	_run.call_deferred()


func check(what: String, ok: bool, detail: String) -> void:
	_n += 1
	if not ok:
		_bad += 1
	print("[planet_far] %2d %s  %s  (%s)" % [_n, "ok  " if ok else "FAIL", what, detail])


func _new() -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(chart)
	r.create(1, SEED, 0)
	return r


## Metres from the centre to the generated ground along `d` (from 400 m over the sea, down).
func _ground(r: VoxelRings, d: Vector3) -> float:
	var h: Dictionary = r.raycast(d * 2400.0, -d, 700.0)
	return -1.0 if h.is_empty() else (h.position as Vector3).length()


## Metres along the ray to the first solid sample, every 2.5 cm up to `far` metres (-1: none).
func _brute(r: VoxelRings, o: Vector3, d: Vector3, far: float) -> float:
	var t := 0.0
	while t < far:
		var g: Vector3 = r.world_to_grid(o + d * t)
		if r.expected_voxel(0, Vector3i(floori(g.x), floori(g.y), floori(g.z))) != 0:
			return t
		t += 0.025
	return -1.0


func _tangent(d: Vector3, ang: float) -> Vector3:
	var a := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
	return a.rotated(d, ang)


func _rays(what: String, r: VoxelRings, count: int, lo: float, hi: float, h_lo: float, h_hi: float, want_far: bool) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var g0 := maxf(_ground(r, up), 2000.0)
	var missed := 0
	var off_ray := 0.0
	var wrong := 0
	var early := 0
	var not_far := 0
	var ms := 0.0
	var ms_max := 0.0
	for i in count:
		var o := up * (g0 + rng.randf_range(h_lo, h_hi))
		var arc := rng.randf_range(lo, hi)
		var td := up.rotated(_tangent(up, rng.randf() * TAU), arc / 2000.0)
		var d := (td * _ground(r, td) - o).normalized()
		var hit: Dictionary = r.raycast(o, d, 2000.0)
		if hit.is_empty():
			missed += 1
			continue
		ms += hit.ms
		ms_max = maxf(ms_max, hit.ms)
		var p: Vector3 = hit.position
		var t := (p - o).dot(d)
		off_ray = maxf(off_ray, (o + d * t).distance_to(p))
		if r.expected_voxel(0, hit.hit) == 0 or r.expected_voxel(0, hit.before) != 0:
			wrong += 1
		var b := _brute(r, o, d, t + 0.1)
		if b >= 0.0 and b < t - 0.1:
			early += 1
		if hit.far != want_far:
			not_far += 1
	check(what, missed == 0 and wrong == 0 and early == 0 and not_far == 0 and off_ray < 0.06,
			"%d rays: %d missed, %d not at a surface, %d went through solid voxels, %d by the wrong part, worst %.3f m off the ray; %.2f ms mean, %.2f max" % [
				count, missed, wrong, early, not_far, off_ray, ms / maxi(1, count - missed), ms_max])


func _run() -> void:
	var planet := VoxelPlanet.new()
	planet.create(SEED, 256)
	# Land about 60 m over the sea.
	for i in 4000:
		var y := 1.0 - (float(i) + 0.5) / 2000.0
		var rr := sqrt(maxf(0.0, 1.0 - y * y))
		var d := Vector3(cos(i * 2.39996323) * rr, y, sin(i * 2.39996323) * rr)
		var h := planet.surface_radius(d) - 2000.0
		if h > 40.0 and h < 90.0:
			up = d
			break
	chart = planet.chart_centred(up, _tangent(up, 0.4))
	rings = _new()
	_rays("far rays follow the planet's curve to the first solid voxel", rings, 40, 100.0, 1500.0, 60.0, 400.0, true)

	var cam := up * (_ground(rings, up) + 3.0)
	for i in 3000:
		rings.update(cam, 20.0, 64 << 20)
		await process_frame
		if int(rings.get_frame_stats().get("rings_ready", 0)) == 1 and int(rings.get_frame_stats().get("jobs_pending", 0)) == 0:
			break
	_rays("near rays through ring 0 do too", rings, 40, 1.0, 12.0, 1.0, 6.0, false)

	var spots := []
	for arc in [200.0, 1000.0]:
		var d := up.rotated(_tangent(up, 1.0), arc / 2000.0)
		var before := _ground(rings, d)
		rings.edit_sphere(d * before, 20.0, 0, 0)
		var after := _ground(rings, d)
		spots.append([d, after])
		check("a 20 m dig %.0f m away lowers the ground there" % arc, absf(before - after - 20.0) < 0.3, "%.2f m lower" % (before - after))
	var bd := up.rotated(_tangent(up, 2.5), 0.5)
	var bg := _ground(rings, bd)
	rings.edit_sphere(bd * (bg + 40.0), 8.0, 1, VoxelRings.make_value(Color(0.5, 0.4, 0.3), 2))
	var top := _ground(rings, bd)
	spots.append([bd, top])
	check("a ball put in the air 1 km away is hit", absf(top - bg - 48.0) < 0.3, "its top %.2f m over the old ground" % (top - bg))

	# Many small ops, then replayed on new rings, then compacted.
	var ops := [[spots[0][0] * (spots[0][1] + 20.0), 20.0, 0, 0], [spots[1][0] * (spots[1][1] + 20.0), 20.0, 0, 0],
			[bd * (bg + 40.0), 8.0, 1, VoxelRings.make_value(Color(0.5, 0.4, 0.3), 2)]]
	var t0 := Time.get_ticks_usec()
	var r2 := _new()
	for e in ops:
		r2.edit_sphere(e[0], e[1], e[2], e[3])
	var worst := 0.0
	for s in spots:
		worst = maxf(worst, absf(_ground(r2, s[0]) - s[1]))
	check("replayed on new rings the edits read the same", worst < 0.11, "worst %.3f m apart" % worst)
	var many := _new()
	t0 = Time.get_ticks_usec()
	for i in 10000:
		many.edit_sphere(up.rotated(_tangent(up, i * 0.1), (i % 1000) / 2000.0) * 2060.0, 20.0, 0, 0)
	print("[planet_far]    replaying 10000 edits into new rings: %.1f ms" % (float(Time.get_ticks_usec() - t0) / 1000.0))
	many = null

	rings.compact_now()
	for i in 3000:
		rings.update(cam, 20.0, 64 << 20)
		await process_frame
		if int(rings.get_compaction_stats().get("done", 0)) > 0:
			break
	print("[planet_far]    compaction: %s" % rings.get_compaction_stats())
	worst = 0.0
	for s in spots:
		worst = maxf(worst, absf(_ground(rings, s[0]) - s[1]))
	check("after compaction the far rays end in the same places", worst < 0.001, "worst %.3f m apart" % worst)
	_rays("far rays after compaction", rings, 20, 100.0, 1500.0, 60.0, 400.0, true)
	print("[planet_far] %d checks, %d failed" % [_n, _bad])
	quit(0 if _bad == 0 else 1)
