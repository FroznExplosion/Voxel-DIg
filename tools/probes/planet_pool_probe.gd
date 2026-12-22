extends SceneTree

## Do ring 0's caves fit its GPU pools (Docs/PlanetPlan.md section 16)? Headless: the CPU packs ring 0
## whether or not anything draws it. At places over the planet, on the ground and in the cave band (20
## and 40 m down, where ring 0's window holds the most cave), rings built there and then moved about: no
## brick may miss its pool (it would be drawn solid magenta), and how full each pool ever got.
## `-- --flat`: the flat world's ring 0 instead (the same pools and cave noises).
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


func _run() -> void:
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
