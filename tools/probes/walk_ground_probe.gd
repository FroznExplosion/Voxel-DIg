extends "res://tools/probes/probe.gd"

## The planet's walker where ring 0 is not built yet, and rings the camera has left behind (Docs/PlanetPlan.md
## section 22). Headless.
##   1. Flown 800 m at 30, 60 and 100 m/s: in how much of the flight ring 0 is under the camera, and how long until it
##      is once it stops (a ring left behind moves by as many layers as it is behind).
##   2. The same walk on ground ring 0 does not hold and on ring 0 itself: the same places to the last bit, over a dug
##      hole too. A walker stopped, or on other ground than it will see, is what this is for.
##   3. How long it stands still after a jump, and what a step costs the main thread.
##     godot --headless --path . --script res://tools/probes/walk_ground_probe.gd

const SEED := 7
const HALF := Vector3(6.5, 18.0, 6.5)
const STEPS := 240

var planet: VoxelPlanet
var east: Vector3
var dir: Vector3


func _rings(d: Vector3) -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(planet.chart_centred(d, east))
	r.set_gpu_from_ring(1)
	r.sim_sectors = 60
	r.create(8, SEED, 0)
	return r


## Ring 0 around `p` alone holds a body there (`far`: not in a library from before this probe).
func _in_ring0(r: VoxelRings, p: Vector3) -> bool:
	var m: Dictionary = r.move_box(r.world_to_grid(p), HALF, Vector3(0, -0.5, 0), 11.0)
	return not m.is_empty() and not bool(m.unknown) and not bool(m.get("far", false))


func _until(r: VoxelRings, p: Vector3, commit: float, limit_ms: int) -> int:
	var t := Time.get_ticks_msec()
	while not _in_ring0(r, p) and Time.get_ticks_msec() - t < limit_ms:
		r.update(p, commit, 1 << 20)
		await process_frame
	return Time.get_ticks_msec() - t


## Down onto the ground, then walked east: every place it was at, and the frames it had to wait for.
func _walk(r: VoxelRings, from: Vector3, at: Vector3, trickle: bool) -> Dictionary:
	var pos: Vector3 = r.world_to_grid(from)
	var out: Array[Vector3] = []
	var waited := 0
	var first := -1
	var far := 0
	var slow := 0
	var t0 := Time.get_ticks_msec()
	while out.size() < STEPS and waited < 600:
		var u := Time.get_ticks_usec()
		r.update(at, 0.0 if trickle else 2.0, 1 if trickle else 1 << 20)
		var t := Time.get_ticks_usec()
		if t - u > 20000:
			note("update %d took %.0f ms: commit %s" % [out.size() + waited, (t - u) / 1000.0, r.get_frame_stats()])
		var m: Dictionary = r.move_box(pos, HALF, Vector3(0.0 if out.size() < 60 else 1.5, -3.0, 0), 11.0)
		slow = maxi(slow, Time.get_ticks_usec() - t)
		if m.is_empty() or bool(m.unknown):
			waited += 1
		else:
			if first < 0:
				first = Time.get_ticks_msec() - t0
			far += 1 if bool(m.get("far", false)) else 0
			pos = m.position
			out.append(pos)
		await process_frame
	return {"places": out, "waited": waited, "first": first, "far": far, "slow": slow / 1000.0}


func _run() -> void:
	Engine.max_fps = 60
	planet = VoxelPlanet.new()
	planet.create(SEED, 256)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	while true:
		dir = Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		east = dir.cross(Vector3(0.3, 0.5, 0.8)).normalized()
		if planet.surface_radius(dir) > 2010.0 and planet.surface_radius((dir + east * 0.2).normalized()) > 2005.0:
			break
	var ground := planet.surface_radius(dir)
	var start := dir * (ground + 1.5)
	var angle := 800.0 / 2000.0
	var d2 := (dir * cos(angle) + east * sin(angle)).normalized()
	var stop := d2 * (planet.surface_radius(d2) + 1.5)

	var r := _rings(dir)
	note("ring 0 at the start: %d ms" % await _until(r, start, 12.0, 20000))
	for speed: float in [30.0, 60.0, 100.0]:
		await _until(r, start, 12.0, 20000)
		var held := 0
		var frames := 0
		var gone := 0.0
		var slow := 0
		var last := Time.get_ticks_usec()
		while gone < 800.0:
			var a := gone / 2000.0
			var d := dir * cos(a) + east * sin(a)
			var p := d * (planet.surface_radius(d) + 3.0)
			var u := Time.get_ticks_usec()
			r.update(p, 2.0, 1 << 20)
			slow = maxi(slow, Time.get_ticks_usec() - u)
			held += 1 if _in_ring0(r, p) else 0
			frames += 1
			await process_frame
			gone += speed * minf((Time.get_ticks_usec() - last) / 1e6, 0.05)
			last = Time.get_ticks_usec()
		var ms := await _until(r, stop, 2.0, 30000)
		var st: Dictionary = r.get_stats()
		# At 100 m/s ring 0 is more than the workers can make: only the wait after it counts.
		check("%.0f m/s: ring 0 is under the camera%s" % [speed, "" if speed < 90.0 else " soon once it stops"], (held > frames * 0.9 or speed > 90.0) and ms < 1000,
				"%.0f%% of %d frames, %d ms after; slowest update %.1f ms; %d moves, %d rings built anew so far" % [100.0 * held / frames, frames, ms, slow / 1000.0, st.moves, st.get("restarts", 0)])

	# Fresh rings, fed next to nothing: ring 0 stays away for the whole walk.
	r = _rings(dir)
	var u0 := Time.get_ticks_usec()
	r.update(start, 0.0, 1)
	var u1 := Time.get_ticks_usec()
	r.edit_sphere(dir * ground + east * 6.0, 1.5, 0, 0)
	note("first update %.1f ms, the edit %.1f ms" % [(u1 - u0) / 1000.0, (Time.get_ticks_usec() - u1) / 1000.0])
	for i in 3:  # the frame that freed the rings before these is not the walker's
		var f := Time.get_ticks_msec()
		await process_frame
		note("frame %d: %d ms" % [i, Time.get_ticks_msec() - f])
	var a := await _walk(r, dir * (ground + 4.0), start, true)
	check("it walks where ring 0 is not", a.places.size() == STEPS and a.far == STEPS, "%d of %d steps, %d of them outside ring 0" % [a.places.size(), STEPS, a.far])
	check("it waits only a moment for the ground", a.first >= 0 and a.first < 250, "first step after %d ms, %d frames waited in all; slowest step %.2f ms" % [a.first, a.waited, a.slow])
	await _until(r, start, 12.0, 20000)
	var b := await _walk(r, dir * (ground + 4.0), start, false)
	var same := 0
	for i in mini(a.places.size(), b.places.size()):
		same += 1 if a.places[i] == b.places[i] else 0
	check("the same walk on ring 0 goes the same way", b.far == 0 and same == STEPS, "%d of %d places the same; %d outside ring 0" % [same, STEPS, b.far])
	if b.places.size() == STEPS:
		var low := INF
		for p in b.places:
			low = minf(low, p.y)
		note("walked %.1f m, %.2f m down at most" % [(b.places[-1].x - b.places[0].x) * 0.05, (b.places[59].y - low) * 0.05])
	var none := _rings(dir)
	var m: Dictionary = none.move_box(none.world_to_grid(start), HALF, Vector3(0, -1, 0), 11.0)
	check("ground not worked out yet is said to be unknown", m.is_empty() or bool(m.unknown))
