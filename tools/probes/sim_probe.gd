extends "res://tools/probes/probe.gd"
## The simulation region (Docs/BackendPlan.md B6, SystemDesign 2.2, core/sim_region): full-detail
## occupancy of 60 x 32 x 60 sectors (192 m) around the camera, CPU only. All rings on the CPU. Headless.
##   - it builds on its own workers (timed) and holds generator + ops, voxel for voxel, on sampled
##     sectors inside and outside ring 0's window; its memory is measured (under 150 MB);
##   - an edit 60 m away (outside ring 0, inside the region) reaches it: the sectors are worked out
##     again from the new log and equal generator + ops;
##   - the edit ray hits ground 70 m away through the region (not the far walk), and is cheap;
##   - the camera moves 100 m: the region follows and still holds generator + ops.
##     godot --headless --path . --script res://tools/probes/sim_probe.gd

const RINGS := 6
const SEED := 7
const SIM := 60

var rings: VoxelRings
var cam := Vector3.ZERO


func _wait(label: String) -> int:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 180000:
		rings.update(cam, 8.0, 64 << 20)
		if rings.is_settled() and bool(rings.get_sim_stats().ready):
			var ms := Time.get_ticks_msec() - t0
			note("%s: rings and the region ready in %d ms" % [label, ms])
			return ms
		await process_frame
	return -1


## Sectors sampled over the region's footprint near the surface: generator + ops vs the region.
func _check_region(label: String, count: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var sv := rings.get_voxel_size() * 64.0
	var bad := 0
	var n := 0
	var outside0 := 0
	var w0: Dictionary = rings.debug_window(0)
	for i in count:
		var x := cam.x + rng.randf_range(-90.0, 90.0)
		var z := cam.z + rng.randf_range(-90.0, 90.0)
		var y := rings.terrain_height(x, z) + rng.randf_range(-4.0, 2.0)
		var s := Vector3i(floori(x / sv), floori(y / sv), floori(z / sv))
		var m := rings.debug_sim_mismatch(s)
		if m < 0:
			continue
		n += 1
		bad += 1 if m != 0 else 0
		var w_lo: Vector3i = w0.lo
		var w_hi: Vector3i = w0.hi
		if s.x < w_lo.x or s.z < w_lo.z or s.x >= w_hi.x or s.z >= w_hi.z:
			outside0 += 1
	check("%s: the region holds generator + ops" % label, n > count / 2 and bad == 0 and outside0 > n / 2,
			"%d sectors (%d outside ring 0), %d differ" % [n, outside0, bad])


func _run() -> void:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.sim_sectors = SIM
	rings.create(RINGS, SEED, 0)
	cam = Vector3(40.0, 0.0, -25.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 2.0
	var ms := await _wait("start")
	if not check("the region builds", ms >= 0):
		return
	var st: Dictionary = rings.get_sim_stats()
	note("region %s sectors (%.0f m), %.1f MB" % [st.sectors, st.metres, int(st.heap_bytes) / 1e6])
	check("the region is 192 m across and under 150 MB", absf(float(st.metres) - 192.0) < 0.5 and int(st.heap_bytes) < 150_000_000,
			"%.0f m, %.1f MB" % [st.metres, int(st.heap_bytes) / 1e6])
	_check_region("start", 400)

	# An edit 60 m away: outside ring 0 (25 m), inside the region (96 m).
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var t := cam + Vector3(60.0, 0.0, 10.0)
	t.y = rings.terrain_height(t.x, t.z)
	rings.islands_enabled = true
	rings.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, rock)
	rings.edit_box(t + Vector3(-1.0, 3.0, -1.0), t + Vector3(1.0, 3.5, 1.0), 0, 0)
	var t0 := Time.get_ticks_msec()
	var det := []
	var vs := rings.get_voxel_size()
	var ts := Vector3i(floori(t.x / (vs * 64)), floori((t.y + 3.0) / (vs * 64)), floori(t.z / (vs * 64)))
	var back := -1
	for f in 600:
		rings.update(cam, 8.0, 64 << 20)
		det.append_array(rings.take_detached())
		# Held again after the last op (the cut, then the island's op): worked out from the log.
		if det.size() > 0 and rings.debug_sim_mismatch(ts) >= 0:
			back = Time.get_ticks_msec() - t0
			break
		await process_frame
	check("a tower cut 60 m away comes loose", det.size() == 1 and int(det[0].voxels) == 99000,
			"%d islands%s" % [det.size(), (", %d voxels" % det[0].voxels) if det.size() > 0 else ""])
	var ist: Dictionary = rings.get_island_stats()
	note("island detection (a worker, B8): %d sectors read from the region, %d generated; fill %.2f ms there, %.3f ms on the main thread" % [
			ist.sectors_from_region, ist.sectors_generated, ist.fill_ms, ist.ms])
	check("island detection reads the region (B8)", int(ist.sectors_from_region) > 0 and float(ist.ms) < 1.0,
			"%d from the region, %d generated, main thread %.3f ms" % [ist.sectors_from_region, ist.sectors_generated, ist.ms])
	check("the region has the edits (the cut sector worked out again)", back >= 0 and rings.debug_sim_mismatch(ts) == 0,
			"back after %d ms, %d differ" % [back, rings.debug_sim_mismatch(ts)])

	# The edit ray from a point 70 m out (outside ring 0, inside the region), straight down.
	var g := cam + Vector3(-50.0, 0.0, -50.0)
	g.y = rings.terrain_height(g.x, g.z)
	var from := g + Vector3(0.0, 12.0, 0.0)
	var h: Dictionary = rings.raycast(from, Vector3.DOWN, 40.0)
	check("the edit ray hits ground 70 m away through the region", not h.is_empty() and h.get("sim", false) and absf(h.position.y - g.y) < 0.2,
			"hit %s (sim %s), ground %s, %.3f ms" % [h.get("position", "nothing"), h.get("sim", "-"), g, h.get("ms", 0.0)])

	# Move 100 m: the region follows.
	var from_cam := cam
	var to := cam + Vector3(100.0, 0.0, 0.0)
	to.y = rings.terrain_height(to.x, to.z) + 2.0
	var mv0 := Time.get_ticks_msec()
	for i in 50:
		cam = from_cam.lerp(to, (i + 1) / 50.0)
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	var ms2 := await _wait("moved 100 m")
	note("moved 100 m and caught up in %d ms" % (Time.get_ticks_msec() - mv0))
	if check("the region follows the camera", ms2 >= 0):
		_check_region("after moving", 400)

	# A jump of 400 m (a pass's camera cut, a respawn): the whole region is rebuilt, its columns sent
	# a few a frame, so no frame's update stalls the main thread.
	cam = cam + Vector3(-400.0, 0.0, 250.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 2.0
	var worst := 0.0
	var worst_sim := 0.0
	var worst_upd := 0.0
	var tj := Time.get_ticks_msec()
	while Time.get_ticks_msec() - tj < 180000:
		var u0 := Time.get_ticks_usec()
		rings.update(cam, 2.0, 2 << 20)
		worst = maxf(worst, (Time.get_ticks_usec() - u0) / 1000.0)
		var fs2: Dictionary = rings.get_frame_stats()
		worst_sim = maxf(worst_sim, fs2.sim_update_ms)
		worst_upd = maxf(worst_upd, fs2.last_update_ms)
		if rings.is_settled() and bool(rings.get_sim_stats().ready):
			break
		await process_frame
	note("jump 400 m: region rebuilt in %d ms, longest update %.2f ms (region %.2f, rings' own %.2f)" % [Time.get_ticks_msec() - tj, worst, worst_sim, worst_upd])
	# The region's own part (the rest is the rings', all on the CPU in this probe: not B6's).
	check("a jump does not stall the main thread (region's update under 6 ms)", worst_sim < 6.0 and bool(rings.get_sim_stats().ready), "%.2f ms" % worst_sim)
	_check_region("after the jump", 300)

	# A dig at the player's feet while the region is still being built after a jump: its ground is worked out
	# before the rest (water and pieces there wait for it; they once waited for the whole region).
	cam = cam + Vector3(500.0, 0.0, 300.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 2.0
	var at := Vector3(cam.x, cam.y - 2.0, cam.z)
	var sec := Vector3i(floori(at.x / (vs * 64)), floori(at.y / (vs * 64)), floori(at.z / (vs * 64)))
	var dug := 0
	var shown := -1
	var all := -1
	var tk := Time.get_ticks_msec()
	while Time.get_ticks_msec() - tk < 180000 and (shown < 0 or all < 0):
		rings.update(cam, 2.0, 2 << 20)
		await process_frame
		var held := rings.debug_sim_mismatch(sec) >= 0
		if dug == 0:
			# (Once the columns are all with the workers.)
			if held and Time.get_ticks_msec() - tk > 700:
				rings.edit_sphere(at, 1.0, 0, 0)
				rings.update(cam, 2.0, 2 << 20)
				dug = Time.get_ticks_msec()
		elif shown < 0 and held:
			shown = Time.get_ticks_msec() - dug
		if dug > 0 and all < 0 and bool(rings.get_sim_stats().ready):
			all = Time.get_ticks_msec() - dug
	check("a dig while the region is being built is not kept waiting for the rest of it", shown >= 0 and shown < 300 and shown * 3 < all,
			"its ground back after %d ms, the whole region after %d" % [shown, all])
