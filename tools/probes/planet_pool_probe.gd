extends SceneTree

## Do ring 0's caves fit its GPU pools (Docs/PlanetPlan.md section 16)? Headless: the CPU packs ring 0
## whether or not anything draws it. At places over the planet, on the ground and in the cave band (20
## and 40 m down, where ring 0's window holds the most cave), rings built there and then moved about: no
## brick may miss its pool (it would be drawn solid magenta), and how full each pool ever got.
## `-- --flat`: the flat world's ring 0 instead (the same pools and cave noises).
## `-- --jumps`: one set of rings in the flat world taken from ground to other ground and back, over and over: what the
## last place left free must do for the next (size classes that were never joined missed bricks from the third jump on).
##     godot --headless --path . --script res://tools/probes/planet_pool_probe.gd

const SEED := 7
const PLACES := 7


func _init() -> void:
	_run.call_deferred()


func _settle(r: VoxelRings, p: Vector3) -> void:
	for i in 600:
		r.update(p, 30.0, 64 << 20)
		await process_frame
		var st: Dictionary = r.get_frame_stats()
		if i > 3 and int(st.get("jobs_pending", 0)) == 0 and int(r.get_stats().get("dirty_sectors", 1)) == 0:
			break


func _jumps() -> void:
	var r := VoxelRings.new()
	r.set_gpu_from_ring(1)
	r.create(8, SEED, 0)
	# Standing, 60 m up, on a mountain, in a valley, over a slope, in a cave (the places of `--shadow`).
	var eyes := [Vector3(0, 652.9, 0), Vector3(0, 711.2, 0), Vector3(0, 657, -150), Vector3(550, 270.1, -1250), Vector3(44, 635.4, 34), Vector3(6.1, 649.7, -37.2)]
	var line := ""
	var most := 0
	var slow := 0
	var early := 0.0  # the voxel pool's reach after six places: all four have been seen
	for i in 12:
		var p: Vector3 = eyes[[0, 1, 2, 3, 4, 3, 4, 5, 3, 1, 3, 4][i]]
		for k in 600:
			var t := Time.get_ticks_usec()
			r.update(p, 2.0, 1 << 20)  # as in play: a little a frame, the old ground still there beside the new
			slow = maxi(slow, Time.get_ticks_usec() - t)
			await process_frame
			if k > 20 and int(r.get_stats().jobs_pending) - int(r.get_stats().gpu_jobs_queued) == 0 and int(r.get_stats().builds_waiting) == 0 and int(r.get_stats().dirty_sectors) == 0:
				break
		var st: Dictionary = r.get_stats()
		most = maxi(most, int(st.gpu_bricks_live))
		early = st.gpu_pool_fullness.w if i == 5 else early
		line += "  %.0f%% (%d)" % [st.gpu_pool_fullness.w * 100.0, st.gpu_bricks_live]
	var missed := int(r.get_stats().gpu_overflows)
	var full: Vector4 = r.get_stats().gpu_pool_fullness
	var ok := missed == 0 and most > 10000 and maxf(maxf(full.x, full.y), maxf(full.z, full.w)) < 0.85 and full.w - early < 0.05
	print("[planet_pool]  1 %s  going from ground to ground no brick misses its pool  (%d missed; at most %d stored; voxel pool in use up to%s; slowest update %.1f ms)" % ["ok  " if ok else "FAIL", missed, most, line, slow / 1000.0])
	print("[planet_pool] 1 checks, %d failed" % (0 if ok else 1))
	quit(0 if ok else 1)


func _run() -> void:
	if "--jumps" in OS.get_cmdline_user_args():
		await _jumps()
		return
	var planet := VoxelPlanet.new()
	planet.create(SEED, 256)
	var rng := RandomNumberGenerator.new()
	rng.seed = 21
	var worst := Vector4.ZERO
	var over := 0
	var most := 0
	var n := 0
	var flat := "--flat" in OS.get_cmdline_user_args()
	while n < PLACES:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var ground := planet.surface_radius(d)
		if ground < 2010.0:
			continue
		n += 1
		var at := Vector3(d.x, 0.0, d.z) * 4000.0
		var side := d.cross(Vector3(0.3, 0.5, 0.8)).normalized()
		var r := VoxelRings.new()
		if not flat:
			r.set_planet_chart(planet.chart_centred(d, side))
		r.set_gpu_from_ring(1)
		r.create(8, SEED, 0)
		var line := ""
		for step in [[0.0, 2.0], [0.0, -20.0], [0.0, -40.0], [40.0, -25.0], [80.0, -25.0]]:
			if flat:
				at.y = r.terrain_height(at.x, at.z)
				await _settle(r, at + Vector3(step[0], step[1], 0.0))
			else:
				await _settle(r, d * (ground + step[1]) + side * step[0])
			var st: Dictionary = r.get_stats()
			var f: Vector4 = st.gpu_pool_fullness
			worst = Vector4(maxf(worst.x, f.x), maxf(worst.y, f.y), maxf(worst.z, f.z), maxf(worst.w, f.w))
			most = maxi(most, int(st.gpu_bricks_live))
			line += "  %d" % int(st.gpu_bricks_live)
		over += int(r.get_stats().gpu_overflows)
		print("[planet_pool]    place %d, %.0f m over the sea: bricks stored%s; bricks that missed %d" % [n, ground - 2000.0, line, int(r.get_stats().gpu_overflows)])
	var ok := over == 0 and maxf(maxf(worst.x, worst.y), maxf(worst.z, worst.w)) < 0.85
	print("[planet_pool]  1 %s  ring 0's caves fit its GPU pools  (%d bricks missed; at most %d stored; fullest: refs %.0f%%, bricks %.0f%%, leaves %.0f%%, voxels %.0f%%)" % [
			"ok  " if ok else "FAIL", over, most, worst.x * 100.0, worst.y * 100.0, worst.z * 100.0, worst.w * 100.0])
	print("[planet_pool] 1 checks, %d failed" % (0 if ok else 1))
	quit(0 if ok else 1)
