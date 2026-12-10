extends "res://tools/probes/probe.gd"
## Terrain edits on the LOD rings (Docs/EditPlan.md step 1), all rings on the CPU. Headless.
##   - ops (carve, fill and paint; spheres and boxes) change every ring that holds them: sampled
##     voxels in and around each op equal the generator plus every op evaluated directly
##     (VoxelRings.expected_voxel), at each ring's own level;
##   - an op made while slabs are being rebuilt reaches them (build-time snapshot or commit-time
##     catch-up), and slabs generated after the op carry it: the camera moves away and back;
##   - collision follows: a player standing where a crater is dug falls to its floor (the terrain
##     collision rebuilds the ring 0 sectors an op changed);
##   - the ray through ring 0 hits the surface, and the bottom of a hole after a carve;
##   - the log saves and loads: a new ring set with the loaded log holds the same voxels;
##   - main-thread cost of a 100k-voxel op (the gate is 100k voxels in one frame, no frame over
##     20 ms), ring 0 alone and with every ring on the CPU.
##     godot --headless --path . --script res://tools/probes/edit_probe.gd

const RINGS := 8
const SEED := 7
const SAMPLES := 300

var rings: VoxelRings
var ops := []  # [centre or lo, radius or hi, kind] for sampling


func _settle(r: VoxelRings, cam: Vector3, label: String) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		r.update(cam, 8.0, 64 << 20)
		if r.is_settled():
			note("%s: settled in %d ms" % [label, Time.get_ticks_msec() - t0])
			return true
		await process_frame
	return false


func _make(gpu_from: int) -> VoxelRings:
	var r := VoxelRings.new()
	r.gpu_from_ring = gpu_from
	r.create(RINGS, SEED, 0)
	return r


## Voxels in and around every op so far, in every ring whose window holds them: stored vs expected.
func _check_ops(r: VoxelRings, label: String) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var vs := r.get_voxel_size()
	var bad := 0
	var n := 0
	var differs_from_gen := 0
	for ring in RINGS:
		var s := 1 << ring
		var w: Dictionary = r.debug_window(ring)
		var wlo: Vector3i = w.lo * 64
		var whi: Vector3i = w.hi * 64
		for op in ops:
			var lo: Vector3 = op[0] if op[2] == "box" else op[0] - Vector3.ONE * op[1]
			var hi: Vector3 = op[1] if op[2] == "box" else op[0] + Vector3.ONE * op[1]
			var vlo := Vector3i(((lo - Vector3.ONE * 0.3) / (vs * s)).floor())
			var vhi := Vector3i(((hi + Vector3.ONE * 0.3) / (vs * s)).ceil())
			for i in SAMPLES / 4:
				var p := Vector3i(rng.randi_range(vlo.x, vhi.x), rng.randi_range(vlo.y, vhi.y), rng.randi_range(vlo.z, vhi.z))
				if p.x < wlo.x or p.y < wlo.y or p.z < wlo.z or p.x >= whi.x or p.y >= whi.y or p.z >= whi.z:
					continue
				n += 1
				var got := r.debug_voxel(ring, p)
				var want := r.expected_voxel(ring, p)
				if want != VoxCore.gen_voxel(SEED, ring, p.x, p.y, p.z):
					differs_from_gen += 1
				if got != want:
					bad += 1
					if bad <= 5:
						note("ring %d at %s: stored %x, expected %x" % [ring, p, got, want])
	note("%s: %d samples, %d of them edited" % [label, n, differs_from_gen])
	check("%s: every ring holds generator + ops" % label, bad == 0 and differs_from_gen > 0, "%d of %d differ, %d edited" % [bad, n, differs_from_gen])


func _run() -> void:
	rings = _make(0)
	var cam := Vector3(40.0, 0.0, -25.0)
	var g := rings.terrain_height(cam.x, cam.z)
	cam.y = g + 15.0
	if not check("rings settle", await _settle(rings, cam, "start")):
		return

	# The ray hits the surface straight below the camera.
	var hit: Dictionary = rings.raycast(cam, Vector3.DOWN, 40.0)
	check("ray down hits the ground", not hit.is_empty() and absf(hit.position.y - g) < 0.2,
			"hit %s, ground %.2f" % [hit.get("position", "nothing"), g])

	# A player standing on the ground where the first crater will be.
	var phys := VoxelPhysics.new()
	phys.create(rings)
	var feet := Vector3(cam.x, g + 0.05, cam.z)
	phys.player_set_position(feet)
	for i in 240:
		rings.update(cam, 8.0, 64 << 20)
		phys.update(phys.get_player_position(), true, 4.0)
		phys.player_step(1.0 / 60.0, Vector3.ZERO, false)
		if i > 30 and phys.is_player_on_ground():
			break
		await process_frame
	var stood: float = phys.get_player_position().y

	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var paint := VoxelRings.make_value(Color(0.9, 0.1, 0.1), 3)
	# A crater at the surface, a fill above it, a painted box across the edge, a big crater.
	var c1 := Vector3(cam.x, g, cam.z)
	ops.append([c1, 2.0, "sphere"])
	note("carve r 2 m: %.2f ms" % rings.edit_sphere(c1, 2.0, 0, 0))
	var c2 := c1 + Vector3(4.0, 1.0, 0.0)
	ops.append([c2, 1.5, "sphere"])
	note("fill r 1.5 m: %.2f ms" % rings.edit_sphere(c2, 1.5, 1, rock))
	var b_lo := c1 + Vector3(-3.0, -2.0, -1.0)
	var b_hi := c1 + Vector3(3.0, 0.5, 1.0)
	ops.append([b_lo, b_hi, "box"])
	note("paint box 6 x 2.5 x 2 m: %.2f ms" % rings.edit_box(b_lo, b_hi, 2, paint))
	var c3 := c1 + Vector3(-30.0, 0.0, 20.0)
	c3.y = rings.terrain_height(c3.x, c3.z)
	ops.append([c3, 12.0, "sphere"])
	note("carve r 12 m: %.2f ms" % rings.edit_sphere(c3, 12.0, 0, 0))
	await _settle(rings, cam, "after ops")
	_check_ops(rings, "after ops")
	for i in 300:
		rings.update(cam, 8.0, 64 << 20)
		phys.update(phys.get_player_position(), true, 4.0)
		phys.player_step(1.0 / 60.0, Vector3.ZERO, false)
		await process_frame
	var fell: float = stood - phys.get_player_position().y
	check("the player falls into the crater dug under it", fell > 1.0, "stood at %.2f, fell %.2f m" % [stood, fell])

	# The ray down now ends at the crater's floor (or deeper), not at the old surface.
	hit = rings.raycast(Vector3(c1.x, cam.y, c1.z), Vector3.DOWN, 40.0)
	check("ray down ends in the crater", not hit.is_empty() and hit.position.y < g - 1.5,
			"hit %s, old ground %.2f" % [hit.get("position", "nothing"), g])

	# Away and back: slabs are regenerated with the ops (build-time snapshot); an op made right
	# after a move starts reaches builds already in flight (commit-time catch-up).
	var away := cam + Vector3(300.0, 0.0, 0.0)
	for i in 10:
		rings.update(cam.lerp(away, (i + 1) / 10.0), 8.0, 64 << 20)
		await process_frame
	var c4 := c1 + Vector3(0.0, 0.0, 6.0)
	ops.append([c4, 1.0, "sphere"])
	rings.edit_sphere(c4, 1.0, 0, 0)
	if not check("rings settle away", await _settle(rings, away, "away")):
		return
	for i in 10:
		rings.update(away.lerp(cam, (i + 1) / 10.0), 8.0, 64 << 20)
		await process_frame
	var c5 := c1 + Vector3(-6.0, 0.0, 0.0)
	ops.append([c5, 1.0, "sphere"])
	rings.edit_sphere(c5, 1.0, 1, rock)
	if not check("rings settle back", await _settle(rings, cam, "back")):
		return
	_check_ops(rings, "after moving away and back")

	# Save and load: a new ring set with the loaded log.
	var saved := rings.save_edits()
	var again := _make(0)
	check("the log loads", again.load_edits(saved) and again.get_edit_count() == rings.get_edit_count(),
			"%d bytes, %d ops" % [saved.size(), again.get_edit_count()])
	if await _settle(again, cam, "loaded"):
		_check_ops(again, "loaded")

	# Cost of a 100k-voxel op (r 29 voxels = 1.45 m) on the main thread.
	var c6 := c1 + Vector3(10.0, 0.0, -10.0)
	c6.y = rings.terrain_height(c6.x, c6.z)
	var ms_all := rings.edit_sphere(c6, 1.45, 0, 0)
	var ring0 := _make(1)
	if await _settle(ring0, cam, "ring 0 only"):
		var ms_0 := ring0.edit_sphere(c6, 1.45, 0, 0)
		note("100k-voxel carve: %.2f ms with every ring on the CPU, %.2f ms ring 0 alone (GPU generation)" % [ms_all, ms_0])
		check("100k-voxel op under 8 ms on the main thread (ring 0)", ms_0 < 8.0, "%.2f ms" % ms_0)
