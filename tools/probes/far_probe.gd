extends "res://tools/probes/probe.gd"
## Terrain past ring 0 (core/far_terrain), all rings on the CPU. Headless.
##   - a sector worked out from the generator and the log equals ring 0's, voxel for voxel, with and
##     without ops in it (the far sectors collision wakes are the real terrain);
##   - the far ray (edit aiming past ring 0) ends on the ground at 100 m - 1.5 km: its hit is within
##     a voxel of the generator's surface where nothing was edited, and inside a far crater after a
##     carve there; timed (main thread, once a click);
##   - a body cut loose, with the camera then flown 300 m away (its sectors leave ring 0), still waits
##     for collision, lands on its stump and rests: far sectors are woken for it;
##   - a tower cut 600 m away (past ring 0) comes loose: its islands are found on a worker from the
##     generator and the log (BackendPlan B3), it becomes one body of exactly the tower's voxels and
##     lands on its stump.
##     godot --headless --path . --script res://tools/probes/far_probe.gd

const RINGS := 8
const SEED := 7

var rings: VoxelRings
var phys: VoxelPhysics


func _settle(cam: Vector3, label: String) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		rings.update(cam, 8.0, 64 << 20)
		if rings.is_settled():
			note("%s: settled in %d ms" % [label, Time.get_ticks_msec() - t0])
			return true
		await process_frame
	return false


func _run() -> void:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(RINGS, SEED, 0)
	var vs := rings.get_voxel_size()
	var cam := Vector3(30.0, 0.0, -15.0)
	var g := rings.terrain_height(cam.x, cam.z)
	cam.y = g + 15.0
	if not check("rings settle", await _settle(cam, "start")):
		return

	# 1. Far sectors equal ring 0's: the surface sectors under the camera, then with ops in them.
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var sx := floori(cam.x / (vs * 64))
	var sz := floori(cam.z / (vs * 64))
	var sy := floori(g / (vs * 64))
	var bad := 0
	var n := 0
	for dz in range(-1, 2):
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var m := rings.debug_far_mismatch(Vector3i(sx + dx, sy + dy, sz + dz))
				if m >= 0:
					n += 1
					bad += m
	check("far sectors equal ring 0's (generator)", n == 27 and bad == 0, "%d sectors, %d voxels differ" % [n, bad])
	var c := Vector3(cam.x, g, cam.z)
	rings.edit_sphere(c, 1.5, 0, 0)
	rings.edit_box(c + Vector3(2, -1, -1), c + Vector3(3, 2, 1), 1, rock)
	for i in 5:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	bad = 0
	n = 0
	for dz in range(-1, 2):
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var m := rings.debug_far_mismatch(Vector3i(sx + dx, sy + dy, sz + dz))
				if m >= 0:
					n += 1
					bad += m
	check("far sectors equal ring 0's (with ops)", n == 27 and bad == 0, "%d sectors, %d voxels differ" % [n, bad])

	# 2. Far rays: down onto the ground 100 m - 1.5 km out, plain and into a far crater.
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var off := 0
	var misses := 0
	var ms_max := 0.0
	var ms_sum := 0.0
	var rays := 0
	for i in 40:
		var dist := rng.randf_range(100.0, 1500.0)
		var ang := rng.randf() * TAU
		var tx := cam.x + cos(ang) * dist
		var tz := cam.z + sin(ang) * dist
		var ty := rings.terrain_height(tx, tz)
		var from := Vector3(cam.x, maxf(cam.y, ty + 60.0), cam.z)
		var hit: Dictionary = rings.raycast(from, Vector3(tx, ty, tz) - from, dist * 1.5)
		rays += 1
		if hit.is_empty():
			misses += 1
			continue
		ms_max = maxf(ms_max, hit.ms)
		ms_sum += hit.ms
		var p: Vector3 = hit.position
		# Where the ray hit, it is on the generator's ground (caves aside: a ray may enter a mouth).
		var gh := rings.terrain_height(p.x, p.z)
		if absf(p.y - gh) > 0.15 and not (p.y < gh):
			off += 1
	note("far rays: %d, %d missed; main thread %.2f ms mean, %.2f max" % [rays, misses, ms_sum / maxi(1, rays - misses), ms_max])
	check("far rays end on the ground", misses == 0 and off == 0, "%d missed, %d not on the surface" % [misses, off])
	var far_c := Vector3(cam.x + 600.0, 0.0, cam.z + 200.0)
	far_c.y = rings.terrain_height(far_c.x, far_c.z)
	rings.edit_sphere(far_c, 6.0, 0, 0)
	var from2 := Vector3(far_c.x, far_c.y + 80.0, far_c.z - 40.0)
	var h2: Dictionary = rings.raycast(from2, far_c - from2, 300.0)
	check("a far ray ends inside a far crater", not h2.is_empty() and h2.far and h2.position.y < far_c.y - 1.0,
			"hit %s, old ground %.2f" % [h2.get("position", "nothing"), far_c.y])

	# 3. A body whose ground leaves ring 0 before it lands.
	phys = VoxelPhysics.new()
	phys.create(rings)
	rings.islands_enabled = true
	var t := Vector3(cam.x - 8.0, 0.0, cam.z + 6.0)
	t.y = rings.terrain_height(t.x, t.z)
	rings.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, rock)
	for i in 5:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	rings.edit_box(t + Vector3(-1.0, 3.0, -1.0), t + Vector3(1.0, 3.5, 1.0), 0, 0)
	var away := cam + Vector3(300.0, 0.0, 0.0)
	away.y = rings.terrain_height(away.x, away.z) + 15.0
	# The rings move away and settle before physics sees the piece: its ground is no longer ring 0's.
	for i in 10:
		rings.update(cam.lerp(away, (i + 1) / 10.0), 8.0, 64 << 20)
		await process_frame
	if not check("rings settle away", await _settle(away, "away")):
		return
	check("the tower is outside ring 0 now", rings.debug_far_mismatch(Vector3i(floori(t.x / (vs * 64)), floori(t.y / (vs * 64)), floori(t.z / (vs * 64)))) == -1)
	var spawn_y := NAN
	var rest := -1
	for f in 1200:
		var at := away
		rings.update(at, 8.0, 64 << 20)
		phys.update(at, false, 4.0)
		phys.step_bodies(1.0 / 60.0)
		var b: Array = phys.get_bodies()
		if b.size() == 1 and is_nan(spawn_y):
			spawn_y = b[0].position.y
		var st: Dictionary = phys.get_body_stats()
		if f > 60 and st.live == 1 and st.awake == 0:
			rest = f
			break
		await process_frame
	var bodies: Array = phys.get_bodies()
	var fs: Dictionary = phys.get_frame_stats()
	note("far sectors: %d cached, %d generated, last %.2f ms on a worker" % [fs.far_cached, fs.far_generated_total, fs.far_gen_ms_last])
	var ok := bodies.size() == 1 and rest >= 0
	var detail := "%d bodies, rest at frame %d" % [bodies.size(), rest]
	if ok:
		var y: float = bodies[0].position.y
		detail += ", corner y %.2f, spawned %.2f, stump top %.2f" % [y, spawn_y, t.y + 3.0]
		ok = y > t.y + 2.5 and y < spawn_y
	check("a body over sectors that left ring 0 lands on its stump", ok and fs.far_generated_total > 0, detail)

	# 4. Digging far away cuts pieces loose (BackendPlan B3): a tower 600 m from the camera, cut; the
	# islands are found on a worker from the generator and the log, the piece leaves the world and
	# becomes a body there (and lands on its stump, collision from woken far sectors).
	var ft := Vector3(away.x + 600.0, 0.0, away.z - 100.0)
	ft.y = rings.terrain_height(ft.x, ft.z)
	rings.edit_box(ft + Vector3(-0.75, -2.0, -0.75), ft + Vector3(0.75, 9.0, 0.75), 1, rock)
	rings.edit_box(ft + Vector3(-1.0, 3.0, -1.0), ft + Vector3(1.0, 3.5, 1.0), 0, 0)
	var t_det := Time.get_ticks_msec()
	var found := -1
	var far_rest := -1
	var fb: Dictionary = {}
	for f in 1500:
		rings.update(away, 8.0, 64 << 20)
		phys.update(away, false, 4.0)
		phys.step_bodies(1.0 / 60.0)
		for b in phys.get_bodies():
			if Vector2(b.position.x - ft.x, b.position.z - ft.z).length() < 5.0:
				fb = b
		if found < 0 and not fb.is_empty():
			found = Time.get_ticks_msec() - t_det
		var st: Dictionary = phys.get_body_stats()
		if found >= 0 and f > 90 and st.awake == 0:
			far_rest = f
			break
		await process_frame
	var ist: Dictionary = rings.get_island_stats()
	note("far islands: %d components, %d anchored, %d sectors read, %.1f ms on a worker" % [ist.components, ist.anchored, ist.sectors_read, ist.fill_ms])
	var fd := "found after %d ms" % found
	var fok := not fb.is_empty() and int(fb.voxels) == 30 * 110 * 30
	if not fb.is_empty():
		fd += ", %d voxels, corner y %.2f, stump top %.2f, rest at frame %d" % [fb.voxels, fb.position.y, ft.y + 3.0, far_rest]
	check("a tower cut 600 m away comes loose as one body (found on a worker)", fok, fd)
	check("... and lands on its stump", fok and far_rest >= 0 and fb.position.y > ft.y + 2.5, fd)
