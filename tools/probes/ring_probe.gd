extends "res://tools/probes/probe.gd"
## The LOD rings' storage (core/rings.*; Docs/Phase1Plan.md step 2). Headless.
##   - rings build on worker threads and settle (every ring's render window full), polled, never
##     waited on;
##   - every ring holds exactly what the generator says at that ring's level (sampled voxels);
##   - each ring's window is centred on the camera (16 sectors, camera within 2 sectors of centre);
##   - after the camera moves (several sectors, every axis, both ways) the rings follow, and the
##     content still matches the generator: the toroidal slots and the window protocol are right;
##   - memory per ring and generation time.
##     godot --headless --path . --script res://tools/probes/ring_probe.gd

const RINGS := 8
const SEED := 7


func _settle(rings: VoxelRings, cam: Vector3, label: String) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		rings.update(cam, 8.0, 64 << 20)
		if rings.is_settled():
			note("%s: settled in %d ms" % [label, Time.get_ticks_msec() - t0])
			return true
		await process_frame
	return false


func _compare(rings: VoxelRings, cam: Vector3, samples: int) -> int:
	var bad := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var vs := rings.get_voxel_size()
	for ring in RINGS:
		var s := 1 << ring
		var w: Dictionary = rings.debug_window(ring)
		var lo: Vector3i = w.lo * 64
		var hi: Vector3i = w.hi * 64
		for i in samples:
			# Half the samples near the terrain surface (where the content is), half anywhere.
			var x := rng.randi_range(lo.x, hi.x - 1)
			var z := rng.randi_range(lo.z, hi.z - 1)
			var y := rng.randi_range(lo.y, hi.y - 1)
			if i % 2 == 0:
				var h := VoxCore.gen_height(SEED, x * s + s / 2, z * s + s / 2, ring)
				y = clampi(h / s + rng.randi_range(-3, 2), lo.y, hi.y - 1)
			var got := rings.debug_voxel(ring, Vector3i(x, y, z))
			var want := VoxCore.gen_voxel(SEED, ring, x, y, z)
			if got != want:
				bad += 1
				if bad <= 5:
					note("ring %d at %s: stored %d, generator %d" % [ring, Vector3i(x, y, z), got, want])
	return bad


func _centred(rings: VoxelRings, cam: Vector3) -> bool:
	for ring in RINGS:
		var w: Dictionary = rings.debug_window(ring)
		var size := 64.0 * (1 << ring) * rings.get_voxel_size()
		var cs := Vector3i((cam / size).floor())
		var centre: Vector3i = w.lo + Vector3i(8, 8, 8)
		if w.hi - w.lo != Vector3i(16, 16, 16):
			return false
		var d := (cs - centre).abs()
		if d.x > 1 or d.y > 1 or d.z > 1:
			note("ring %d: camera sector %s, window centre %s" % [ring, cs, centre])
			return false
	return true


func _run() -> void:
	var rings := VoxelRings.new()
	rings.create(RINGS, SEED, 0)
	var cam := Vector3(100.0, 0.0, -50.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 20.0
	if not check("rings settle at the start", await _settle(rings, cam, "start")):
		return
	var st: Dictionary = rings.get_stats()
	note("generation %.0f ms of worker time; voxel data %.1f MB; GPU pools %.0f MB, live %.1f MB, overflows %d" % [
			st.gen_ms_total, st.packed_bytes / 1e6, st.gpu_pool_bytes / 1e6, st.gpu_bytes_reserved / 1e6, st.gpu_overflows])
	for r in RINGS:
		var rd: Dictionary = st.per_ring[r]
		note("  ring %d (%.2f m voxels): %.1f MB, %d bricks, %d leaves" % [r, 0.05 * (1 << r), rd.packed_bytes / 1e6, rd.bricks, rd.leaves])
	check("no GPU pool overflow", st.gpu_overflows == 0, str(st.gpu_overflows))
	check("windows centred on the camera", _centred(rings, cam))
	var bad := _compare(rings, cam, 400)
	check("ring contents match the generator at every level", bad == 0, "%d of %d samples differ" % [bad, RINGS * 400])
	# Moves: 40 m along +x, then -z 30 m, then up 25 m, then back past the start.
	var moves := [Vector3(40, 0, 0), Vector3(0, 0, -30), Vector3(0, 25, 0), Vector3(-90, -20, 45)]
	for m in moves:
		# In steps, like a moving camera, letting each step settle partly.
		var target: Vector3 = cam + m
		for i in 20:
			cam = cam.lerp(target, 0.25) if i < 19 else target
			rings.update(cam, 8.0, 64 << 20)
			await process_frame
		if not check("rings settle after moving %s" % m, await _settle(rings, cam, "move %s" % m)):
			return
		check("  windows centred after the move", _centred(rings, cam))
		bad = _compare(rings, cam, 200)
		check("  contents still match the generator", bad == 0, "%d differ" % bad)
	st = rings.get_stats()
	note("moves %d, sectors committed %d, generation %.0f ms total" % [st.moves, st.sectors_committed, st.gen_ms_total])
