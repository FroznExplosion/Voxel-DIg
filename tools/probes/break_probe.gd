extends "res://tools/probes/probe.gd"
## Big pieces broken into rough chunks (Docs/BreakPlan.md, core/body_break). Headless, all rings on the CPU.
##   - `split`: blocks of natural ground, and shapes that could go wrong (a hollow box, a plate 4 voxels thick, a comb of
##     bars, two blocks on a thin neck, a small cube) broken in several ways. Every voxel must be in exactly one fragment with
##     its value; every fragment one piece that hangs together, none under a 1 m cube unless the whole is, none too many; its
##     weight and middle as counted voxel by voxel; the same again when broken again, and read back from a save's bytes.
##   - `drop`: blocks dropped on a flat floor (core/bodies BREAK_AT, 5 m/s): one that lands at 4.4 m/s stays whole, one at 5.7 breaks;
##     more pieces the harder it lands; a 2.5 m cube never; under a cap of bodies never over it, and whole with room for none;
##     a hollow box as well as a solid one; from 15 m, square on a level floor, it does not only crack and stand there;
##     whole when the renderer has not got the fragments (or has no room), and never missing for it. Each: all its voxels in the bodies
##     after the break, and in the world once they are written back (within 2%: they lie turned).
##   - `topple`: a 30 m tower let go past its balance on natural ground breaks, and comes to rest with nothing lost.
## Times are printed, not checked.
##     godot --headless --path . --script res://tools/probes/break_probe.gd [-- --part=split|drop|topple] [--only=N]

const LEAST := 8000

var rings: VoxelRings
var phys: VoxelPhysics


func _run() -> void:
	var only := -1
	var part := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = int(a.trim_prefix("--only="))
		elif a.begins_with("--part="):
			part = a.trim_prefix("--part=")
	if part in ["", "split"]:
		await _split(only)
	# In real time: the fragments are made on a worker while the piece falls.
	Engine.max_fps = 60
	if part in ["", "drop"]:
		await _drop(only)
	if part in ["", "topple"]:
		await _topple()


func _world() -> bool:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(6, 1, 0)
	phys = VoxelPhysics.new()
	phys.create(rings)
	return true


func _box(lo: Vector3i, hi: Vector3i, mode: int) -> void:
	rings.edit_box((Vector3(lo) + Vector3.ONE * 0.25) * 0.05, (Vector3(hi) + Vector3.ONE * 0.25) * 0.05, mode, VoxelRings.make_value(Color(0.5, 0.45, 0.4), 3))


func _split(only: int) -> void:
	_world()
	var h := int(rings.terrain_height(0.0, 0.0) * 20.0)
	var top := Vector3i(3, h + 400, 5)  # in the air, not at a brick's corner
	# Name, low corner, size, chunks asked for.
	var cases := [
		["natural 3 m cube", Vector3i(7, h - 70, 9), Vector3i(60, 80, 60), 6],
		["natural 10 m cube into 8", Vector3i(-90, h - 230, -95), Vector3i(200, 200, 200), 8],
		["natural 10 m cube into 24", Vector3i(-90, h - 230, -95), Vector3i(200, 200, 200), 24],
		["natural 6 x 45 x 6 m into 24", Vector3i(-50, h - 940, -55), Vector3i(120, 900, 120), 24],
		["hollow box", top, Vector3i(150, 150, 150), 16],
		["plate", top + Vector3i(400, 0, 0), Vector3i(200, 4, 200), 12],
		["comb", top + Vector3i(800, 0, 0), Vector3i(160, 160, 40), 16],
		["two blocks on a neck", top + Vector3i(1200, 0, 0), Vector3i(200, 60, 60), 8],
		["1 m cube", top + Vector3i(1600, 0, 0), Vector3i(20, 20, 20), 8],
	]
	for i in cases.size():
		if only >= 0 and only != i:
			continue
		var c: Array = cases[i]
		var lo: Vector3i = c[1]
		var hi: Vector3i = lo + c[2]
		match i:
			4:
				_box(lo, hi, 1)
				_box(lo + Vector3i.ONE * 6, hi - Vector3i.ONE * 6, 0)
			5, 8:
				_box(lo, hi, 1)
			6:
				_box(lo, Vector3i(hi.x, lo.y + 20, hi.z), 1)
				for k in 8:
					_box(lo + Vector3i(k * 20, 20, 0), Vector3i(lo.x + k * 20 + 9, hi.y, hi.z), 1)
			7:
				_box(lo, lo + Vector3i(60, 60, 60), 1)
				_box(hi - Vector3i(60, 60, 60), hi, 1)
				_box(lo + Vector3i(60, 30, 30), lo + Vector3i(140, 32, 32), 1)
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 20000:
			rings.update(Vector3(0, h * 0.05 + 6.0, 0), 8.0, 64 << 20)
			await process_frame
			if int(rings.get_frame_stats().edits_queued) == 0:
				break
		for salt in ([1, 2] if c[2].y < 300 else [1]):
			var d: Dictionary = phys.debug_break_check(lo, hi, {"chunks": c[3], "at": Vector3(c[2]) * Vector3(0.5, 0.0, 0.3), "salt": salt})
			var whole: bool = int(d.voxels) < 2 * LEAST
			check("%s: every voxel in one fragment, each in one piece" % c[0], int(d.wrong) == 0 and int(d.pieces) == int(d.parts) and int(d.voxels) > 0,
					"%d voxels, %d wrong; %d fragments in %d pieces" % [d.voxels, d.wrong, d.parts, d.pieces])
			check("%s: as many as asked for, or fitting; none too small; weights right; the same again" % c[0],
					bool(d.same) and int(d.parts) <= 32 and (int(d.parts) == 1 if whole else int(d.parts) >= 2) and (whole or int(d.least) >= LEAST)
					and float(d.mass_off) < 1e-4 and float(d.mid_off) < 0.01,
					"%d for %d; %d to %d voxels; weight off %.6f, middle %.4f voxels" % [d.parts, c[3], d.least, d.most, d.mass_off, d.mid_off])
			note("%s: %.1f ms (the best of 3); %.2f MB on the GPU, %.2f as one" % [c[0], d.ms, d.uints * 4 / 1e6, d.was_uints * 4 / 1e6])


func _frame(cam: Vector3) -> void:
	rings.update(cam, 8.0, 64 << 20)
	phys.update(cam, false, 8.0)
	phys.step_bodies(1.0 / 60.0)
	await process_frame


## Name, size, m its underside is over the floor, [least, most] fragments (1: whole), bodies at most, the renderer pretended (-1: none).
const DROPS := [
	["10 m cube, 1 m (4.4 m/s)", Vector3i(200, 200, 200), 1.0, [1, 1], 32, -1],
	["10 m cube, 1.65 m (5.7 m/s)", Vector3i(200, 200, 200), 1.65, [4, 12], 32, 2],
	["10 m cube, 5 m (9.9 m/s)", Vector3i(200, 200, 200), 5.0, [6, 32], 32, 2],  # 15, or on a busy machine those made for a softer hit
	["10 m cube, 15 m (17 m/s)", Vector3i(200, 200, 200), 15.0, [12, 32], 32, -1],
	["2.5 m cube, 10 m", Vector3i(50, 50, 50), 10.0, [1, 1], 32, -1],
	["10 m cube, 5 m, 9 bodies at most", Vector3i(200, 200, 200), 5.0, [4, 9], 9, -1],
	["10 m cube, 5 m, 1 body at most", Vector3i(200, 200, 200), 5.0, [1, 1], 1, -1],
	["10 m cube, 5 m, a renderer that never answers", Vector3i(200, 200, 200), 5.0, [1, 1], 32, 0],
	["10 m cube, 5 m, a renderer without room", Vector3i(200, 200, 200), 5.0, [1, 1], 32, 1],
	["hollow 10 m box, 5 m", Vector3i(200, 200, 200), 5.0, [2, 32], 32, -1],
]


func _drop(only: int) -> void:
	for i in DROPS.size():
		if only >= 0 and only != i:
			continue
		var c: Array = DROPS[i]
		var size: Vector3i = c[1]
		_world()
		# A floor 40 m wide in the air over the ground, whole from end to end, and what is on it is counted.
		var top := int(rings.terrain_height(0.0, 0.0) * 20.0) + 300
		var lo := Vector3i(-400, top - 30, -400)
		var hi := Vector3i(400, top, 400)
		_box(lo, hi, 1)
		var cam := Vector3(0, top * 0.05 + 4.0, 0)
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 40000:
			await _frame(cam)
			if rings.is_settled() and int(rings.get_frame_stats().edits_queued) == 0 and Time.get_ticks_msec() - t0 > 500:
				break
		phys.set_max_bodies(c[4])
		phys.debug_fake_gpu(c[5])
		var before := rings.debug_count_solid(lo, hi + Vector3i(0, 700, 0))
		var from := Vector3i(-90, int(rings.terrain_height(0.0, 0.0) * 20.0) - 60 - size.y, -90)
		if i == 9:
			# Walls and floors 30 cm thick, as a building's.
			from = Vector3i(-100, top + 1200, -100)
			_box(from, from + size, 1)
			for f in 4:
				_box(from + Vector3i(6, 6 + f * 49, 6), from + Vector3i(size.x - 6, 49 + f * 49, size.z - 6), 0)
			for k in 60:
				await _frame(cam)
		var mid := Vector3(0, top * 0.05 + c[2] + size.y * 0.025, 0)
		var voxels: int = phys.debug_drop_piece(from, from + size, mid - (Vector3(from) + Vector3(size) * 0.5) * 0.05, Vector3.UP, 0.0)
		var most := 0
		var short := 0
		var fastest := 0.0
		var home := false
		var worst := 0.0
		t0 = Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 45000 and not home:
			await _frame(cam)
			var bs: Dictionary = phys.get_body_stats()
			var n := 0
			var bodies: Array = phys.get_bodies()
			for b in bodies:
				n += int(b.voxels)
			most = maxi(most, bodies.size())
			if int(bs.settled_total) + int(bs.evicted_total) == 0 and n != voxels:
				short += 1
			worst = maxf(worst, bs.step_ms_last)
			home = bodies.is_empty() and int(bs.settled_total) > 0 and int(rings.get_frame_stats().edits_queued) == 0
		for k in 30:
			await _frame(cam)
		var s: Dictionary = phys.get_body_stats()
		var after := rings.debug_count_solid(lo, hi + Vector3i(0, 700, 0))
		var broke: bool = c[3][1] > 1
		check("%s: %s" % [c[0], "breaks into %d to %d" % c[3] if broke else "lands whole"], (int(s.broken_total) >= 1) == broke and most >= c[3][0] and most <= c[3][1],
				"%d broken, %d bodies at most, %d late, %d not ready, %d without room" % [s.broken_total, most, s.broken_late, s.unbroken_unready, s.unbroken_room])
		check("%s: every voxel in its bodies in every frame, and in the world after" % c[0], home and short == 0 and int(s.lost_total) == 0 and absi(after - before - voxels) <= voxels / 50,
				"%d voxels, %d frames short, %d more in the world after, %d lost" % [voxels, short, after - before, s.lost_total])
		if i == 3:  # (from 5 m, square on a level floor, its sides come off and its middle stands)
			var high := rings.debug_count_solid(Vector3i(lo.x, top + 150, lo.z), Vector3i(hi.x, top + 700, hi.z))
			check("%s: it does not stay standing" % c[0], high < voxels / 5, "%.0f%% of it is still over 7.5 m, 25%% if it stood" % (100.0 * high / voxels))
		note("%s: fragments and shapes in %.0f ms on a worker, put in its place in %.2f ms; worst physics step %.1f ms" % [c[0], s.break_ms_last, s.swap_ms_last, worst])


func _topple() -> void:
	_world()
	var h := rings.terrain_height(0.0, 0.0)
	var cam := Vector3(0, h + 6.0, 0)
	var t0 := Time.get_ticks_msec()
	while not rings.is_settled() and Time.get_ticks_msec() - t0 < 40000:
		await _frame(cam)
	var top := -INF
	for i in 81:
		top = maxf(top, rings.terrain_height((i % 9 - 4) * 1.2, (i / 9 - 4) * 1.2))
	var size := Vector3i(120, 600, 120)
	var from := Vector3i(-60, int((h - 20.0) * 20.0) - size.y, -60)
	var up := 15.0 * cos(deg_to_rad(13.0)) + 3.0 * sin(deg_to_rad(13.0)) + 0.05
	var voxels: int = phys.debug_drop_piece(from, from + size, Vector3(0, top + up, 0) - (Vector3(from) + Vector3(size) * 0.5) * 0.05, Vector3(0, 0, 1), 13.0)
	var at_break := 0
	var home := false
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 60000 and not home:
		await _frame(cam)
		var bs: Dictionary = phys.get_body_stats()
		var bodies: Array = phys.get_bodies()
		if at_break == 0 and int(bs.broken_total) > 0:
			for b in bodies:
				at_break += int(b.voxels)
		home = bodies.is_empty() and int(bs.settled_total) > 0
	var s: Dictionary = phys.get_body_stats()
	check("a 30 m tower that topples breaks, and no voxel is lost", home and int(s.broken_total) >= 1 and at_break == voxels and int(s.lost_total) == 0,
			"%d broken into %d (%d late, %d not ready, %d without room); %d of %d voxels; %d written back" % [s.broken_total, s.fragments_total, s.broken_late, s.unbroken_unready, s.unbroken_room, at_break, voxels, s.settled_total])
