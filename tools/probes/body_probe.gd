extends "res://tools/probes/probe.gd"
## Voxel bodies (Docs/IslandPlan.md step 3), all rings on the CPU. Headless.
##   - a tower is filled up from the ground and cut through 3 m up (islands on): its top becomes one
##     body with exactly the voxels that came loose;
##   - the body waits until the terrain collision around it is rebuilt without it, then falls: it
##     ends lower than it was cut, comes to rest (asleep) and never sinks into the ground (its
##     lowest corner stays near or above the generator's ground and the stump);
##   - asleep for a moment, it is written back into the world (IslandPlan step 5): the body leaves,
##     and ring 0 around where it lay gains as many tower voxels as the body had (within 2%: the
##     voxelization resamples a body that turned), and ring 1 holds them too;
##   - the main-thread step and the worker's shape build are timed.
##     godot --headless --path . --script res://tools/probes/body_probe.gd

const RINGS := 8
const SEED := 7
const DT := 1.0 / 60.0
const MAX_FRAMES := 1800  # 30 s of simulated time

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


func _frame(cam: Vector3) -> void:
	rings.update(cam, 8.0, 64 << 20)
	phys.update(cam, false, 4.0)
	phys.step_bodies(DT)


## The lowest y of a body's box (grid corner, rotation, size in voxels).
func _lowest(b: Dictionary, vs: float) -> float:
	var q: Quaternion = b.rotation
	var p: Vector3 = b.position
	var s: Vector3 = Vector3(b.size) * vs
	var low := INF
	for i in 8:
		var c := Vector3(s.x if i & 1 else 0.0, s.y if i & 2 else 0.0, s.z if i & 4 else 0.0)
		low = minf(low, (p + q * c).y)
	return low


## Voxels of `value` in ring 0 within the box (level-0 voxels).
func _count(lo: Vector3i, hi: Vector3i, value: int) -> int:
	var n := 0
	for z in range(lo.z, hi.z):
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				if rings.debug_voxel(0, Vector3i(x, y, z)) == value:
					n += 1
	return n


func _run() -> void:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(RINGS, SEED, 0)
	var vs := rings.get_voxel_size()
	var t := Vector3(30.0, 0.0, -15.0)
	var g := rings.terrain_height(t.x, t.z)
	t.y = g
	var cam := t + Vector3(0.0, 15.0, -10.0)
	if not check("rings settle", await _settle(cam, "start")):
		return
	phys = VoxelPhysics.new()
	phys.create(rings)
	phys.write_back = false  # first the fall; the write-back below
	rings.islands_enabled = true

	# The tower, then the cut. Let the collision around the tower build first.
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var t_lo := t + Vector3(-0.75, -2.0, -0.75)
	var t_hi := t + Vector3(0.75, 9.0, 0.75)
	rings.edit_box(t_lo, t_hi, 1, rock)
	for i in 30:
		_frame(cam)
		await process_frame
	var cut_lo := t + Vector3(-1.0, 3.0, -1.0)
	var cut_hi := t + Vector3(1.0, 3.5, 1.0)
	rings.edit_box(cut_lo, cut_hi, 0, 0)

	var spawn_y := NAN
	var voxels := 0
	var live_at := -1
	var rest_at := -1
	var step_max := 0.0
	var step_sum := 0.0
	var steps := 0
	var bodies: Array = []
	for f in MAX_FRAMES:
		_frame(cam)
		var st: Dictionary = phys.get_body_stats()
		if st.live > 0:
			step_max = maxf(step_max, st.step_ms_last)
			step_sum += st.step_ms_last
			steps += 1
		bodies = phys.get_bodies()
		if bodies.size() == 1 and is_nan(spawn_y):
			spawn_y = bodies[0].position.y
			voxels = bodies[0].voxels
		if live_at < 0 and st.live > 0:
			live_at = f
		if live_at >= 0 and rest_at < 0 and f > live_at + 30 and st.awake == 0:
			rest_at = f
			break
		await process_frame
	var st: Dictionary = phys.get_body_stats()
	note("bodies: %s" % st)
	check("the cut top becomes one body", bodies.size() == 1, "%d bodies" % bodies.size())
	if bodies.size() != 1:
		return
	var b: Dictionary = bodies[0]
	var size: Vector3i = b.size
	check("the body holds exactly the tower above the cut",
			voxels == size.x * size.y * size.z and size.x == 30 and size.z == 30 and b.voxels == voxels,
			"size %s, %d voxels (at spawn %d)" % [size, b.voxels, voxels])
	check("the body is added once the terrain collision is rebuilt", live_at >= 0, "live at frame %d" % live_at)
	note("shape: %d boxes, %.2f ms on a worker; step mean %.3f ms, max %.3f ms over %d steps" % [
			st.boxes_last, st.shape_ms_last, step_sum / maxi(1, steps), step_max, steps])
	var fell: float = spawn_y - b.position.y
	var low := _lowest(b, vs)
	# Resting on the stump (top at t.y + 3.0) or toppled onto the ground beside it.
	var ground := rings.terrain_height(b.position.x, b.position.z)
	note("rest: frame %d (%.1f s after added), corner %s, fell %.2f m, lowest %.2f, ground %.2f, stump top %.2f" % [
			rest_at, (rest_at - live_at) * DT, b.position, fell, low, ground, t.y + 3.0])
	check("the body falls", fell > 0.3 or low < cut_hi.y - 0.3, "fell %.2f m" % fell)
	check("the body comes to rest", rest_at >= 0, "awake %d after %d frames" % [st.awake, MAX_FRAMES])
	check("the body does not sink into the ground", low > minf(ground, t.y) - 0.3, "lowest %.2f, ground %.2f" % [low, ground])
	check("the body is not dropped", st.dropped_total == 0, "%d dropped" % st.dropped_total)

	# Write-back: the region the body lies in, counted before and after.
	var lo := Vector3i((b.position / vs).floor()) - Vector3i(40, 40, 40)
	var hi := Vector3i((b.position / vs).floor()) + Vector3i(size.x + 40, size.y + 40, size.z + 40)
	# The body is upright (or nearly) on the stump: its box is the region; a margin for a tilt.
	var q: Quaternion = b.rotation
	note("rest rotation %.1f deg" % rad_to_deg(q.get_angle()))
	var before := _count(lo, hi, rock)
	phys.write_back = true
	var settled_at := -1
	for f in 600:
		_frame(cam)
		if phys.get_body_stats().settled_total > 0:
			settled_at = f
			break
		await process_frame
	st = phys.get_body_stats()
	# It stays drawn and solid until the world has it (a second at most), and never goes before.
	var kept := 0
	while not phys.get_bodies().is_empty() and kept < 90:
		_frame(cam)
		kept += 1
		await process_frame
	var there := _count(lo, hi, rock) - before
	check("the resting body is written back into the world, and goes when it is there", settled_at >= 0 and kept >= 1 and kept <= 61 and absi(there - voxels) <= voxels / 50,
			"settled after %d frames, gone %d later with %d voxels there, %d bodies left; voxelized %d voxels in %.2f ms on a worker" % [settled_at, kept, there, phys.get_bodies().size(), st.settled_voxels_last, st.settle_ms_last])
	# The write-back ops are applied to the rings within a per-frame budget (BackendPlan B1).
	for f in 120:
		_frame(cam)
		if int(rings.get_frame_stats().edits_queued) == 0:
			break
		await process_frame
	var after := _count(lo, hi, rock)
	var gained := after - before
	check("ring 0 gains the body's voxels where it lay", absi(gained - voxels) <= voxels / 50,
			"gained %d, body had %d" % [gained, voxels])
	var c: Vector3 = b.position + q * (Vector3(size) * vs * 0.5)
	var c1 := Vector3i((c / (vs * 2.0)).floor())
	check("ring 1 holds it too", rings.debug_voxel(1, c1) != 0 and rings.expected_voxel(1, c1) == rings.debug_voxel(1, c1),
			"ring 1 at %s: %x (expected %x)" % [c1, rings.debug_voxel(1, c1), rings.expected_voxel(1, c1)])
	rings.islands_enabled = false
