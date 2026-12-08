extends "res://tools/probes/probe.gd"
## The player on voxel terrain (Handoff-Phase2.md priority 1; SystemDesign.md 10, PerfAndVisuals D16):
## terrain collision as Jolt static box compounds per sector, built from 5 cm occupancy on workers,
## and a Jolt CharacterVirtual walking on it.
##     godot --headless --path . --script res://tools/probes/player_probe.gd
##
## Checks:
##   - box decomposition: the occupancy read from the masks matches the generator's voxels, and the
##     boxes cover exactly the solid voxels, each once (both merge orders), on generated sectors;
##   - the synthetic course (core/physics_world.cpp): settles on a floor, climbs a 30 cm step, stops
##     at a 60 cm wall, walks up a 27 deg slope, does not climb a 63 deg one, unsticks out of the
##     floor (as after no-clip);
##   - on the generated ring world: the player waits until collision is built, then stands on the
##     ground (feet at the generator's height under it, within its footprint), walks 20 s in four
##     directions without falling through (never under the lowest ground of its footprint) and
##     without sticking (covers distance), and comes out on top when put inside a hill.

const SEED := 7


func _run() -> void:
	_boxes()
	_course()
	await _ring_world()


func _boxes() -> void:
	var r: Dictionary = VoxCore.collision_box_test(SEED, 40)
	note("box decomposition over %d surface sectors: XZY %.0f boxes mean (max %d) %.3f ms, XYZ %.0f mean (max %d) %.3f ms; occupancy read %.3f ms" % [
		r.sectors, r.boxes_xzy_mean, r.boxes_xzy_max, r.decompose_ms_xzy, r.boxes_xyz_mean, r.boxes_xyz_max,
		r.decompose_ms_xyz, r.occupancy_ms])
	# Every sector: occupancy equals the generator's voxels, and both orders cover it exactly.
	check("occupancy matches voxels; boxes cover them exactly", r.exact == r.sectors, "%d of %d" % [r.exact, r.sectors])


func _course() -> void:
	var r: Dictionary = VoxCore.player_course_test()
	note("course: settle y %.3f, step y %.3f, wall stop x %.3f, gentle slope y %.3f, steep slope x %.3f, unstick y %.3f; %d boxes, %d steps %.3f ms mean %.3f max" % [
		r.settle_y, r.after_step_y, r.wall_x, r.slope_gentle_y, r.slope_steep_x, r.unstick_y, r.boxes, r.frames,
		r.step_ms_mean, r.step_ms_max])
	check("synthetic course (step, wall, slopes, unstick)", r.ok, r.fail)


## Lowest and highest generator ground (m) under the capsule's footprint at feet `p`.
func _ground_range(p: Vector3, radius: float) -> Vector2:
	var lo := INF
	var hi := -INF
	var vs := 0.05
	var n := int(ceil(radius / vs))
	for dz in range(-n, n + 1):
		for dx in range(-n, n + 1):
			if dx * dx + dz * dz > n * n:
				continue
			var h := VoxCore.gen_height(SEED, int(floor(p.x / vs)) + dx, int(floor(p.z / vs)) + dz, 0) * vs
			lo = minf(lo, h)
			hi = maxf(hi, h)
	return Vector2(lo, hi)


func _frame(rings: VoxelRings, phys: VoxelPhysics, cam: Vector3) -> void:
	rings.update(cam, 8.0, 64 << 20)
	phys.update(phys.get_player_position(), true, 2.0)
	await process_frame


func _ring_world() -> void:
	var rings := VoxelRings.new()
	rings.create(2, SEED, 0)
	var phys := VoxelPhysics.new()
	phys.create(rings)
	var start := Vector3(12.0, 0.0, -7.0)
	start.y = rings.terrain_height(start.x, start.z) + 0.5
	phys.player_set_position(start)
	# Collision cannot be ready before ring 0 is built: the player must wait, not fall.
	var waited := 0
	var moved_early := false
	while not phys.is_ready_at(phys.get_player_position()) and waited < 600:
		await _frame(rings, phys, start + Vector3(0, 1.65, 0))
		if phys.player_step(1.0 / 60.0, Vector3.ZERO, false):
			break
		if phys.get_player_position().distance_to(start) > 0.001:
			moved_early = true
		waited += 1
	note("collision ready after %d frames" % waited)
	check("player waits while collision is not built", not moved_early and waited > 0 and waited < 600, "%d frames" % waited)

	# Stand: a second of settling.
	for i in 60:
		await _frame(rings, phys, phys.get_player_position() + Vector3(0, 1.65, 0))
		phys.player_step(1.0 / 60.0, Vector3.ZERO, false)
	var p := phys.get_player_position()
	var g := _ground_range(p, 0.3)
	note("standing at %s, ground under footprint %.3f..%.3f, on ground %s" % [p, g.x, g.y, phys.is_player_on_ground()])
	# The capsule's bottom rests on the highest voxel its round bottom touches: between the lowest and
	# the highest ground of its footprint (2 cm slack: Jolt's padding and the box rounding).
	check("stands on the generated ground", phys.is_player_on_ground() and p.y > g.x - 0.02 and p.y < g.y + 0.04, "%.3f in %.3f..%.3f" % [p.y, g.x, g.y])

	# Walk 5 s each way at 4.5 m/s: never below the lowest ground of the footprint, and gets somewhere.
	var dirs := [Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(0, 0, -1)]
	var worst := INF
	var total := 0.0
	var step_ms := 0.0
	var step_max := 0.0
	var steps := 0
	var waits := 0
	for d in dirs:
		var from := phys.get_player_position()
		for i in 300:
			await _frame(rings, phys, phys.get_player_position() + Vector3(0, 1.65, 0))
			if not phys.player_step(1.0 / 60.0, d * 4.5, false):
				waits += 1
				continue
			var s: Dictionary = phys.get_frame_stats()
			step_ms += s.player_step_ms
			step_max = maxf(step_max, s.player_step_ms)
			steps += 1
			var q := phys.get_player_position()
			worst = minf(worst, q.y - _ground_range(q, 0.3).x)
		var moved := Vector2(phys.get_player_position().x - from.x, phys.get_player_position().z - from.z).length()
		note("walked %s: %.1f m, now at %s" % [d, moved, phys.get_player_position()])
		total += moved
	var st: Dictionary = phys.get_frame_stats()
	note("walk: %d steps %.3f ms mean %.3f max, %d waits; collision: %d sectors kept, %d bodies, %d boxes live, %d builds (%.0f boxes mean, %.2f ms mean on a worker)" % [
		steps, step_ms / maxi(1, steps), step_max, waits, st.sectors, st.bodies, st.boxes_live, st.built_total,
		float(st.boxes_total) / maxi(1, st.built_total), st.build_ms_total / maxi(1, st.built_total)])
	# Feet never more than 5 cm under the lowest ground of the footprint: nothing fell through.
	check("never falls through the ground", worst > -0.05, "lowest feet - ground %.3f" % worst)
	# 4 x 5 s at 4.5 m/s is 90 m on flat ground; hills slow it, cliffs stop it. Over half is walking.
	check("walks (covers over 45 m of 90)", total > 45.0, "%.1f m" % total)

	# Out of no-clip inside a hill: 2 m under the surface, unstick lands on top.
	var inside := phys.get_player_position()
	inside.y = rings.terrain_height(inside.x, inside.z) - 2.0
	phys.player_set_position(inside)
	for i in 300:
		await _frame(rings, phys, inside + Vector3(0, 4.0, 0))
		if phys.is_ready_at(inside):
			break
	var ok := phys.player_unstick(10.0)
	var u := phys.get_player_position()
	var gu := _ground_range(u, 0.3)
	check("unstick from inside a hill lands on the surface", ok and u.y > gu.x - 0.02 and u.y < gu.y + 0.15, "%s, %.3f in %.3f..%.3f" % [ok, u.y, gu.x, gu.y])
