extends "res://tools/probes/probe.gd"
## Big pieces broken into rough chunks (Docs/BreakPlan.md, core/body_break). Headless, all rings on the CPU.
##   - `split`: blocks of natural ground, and shapes that could go wrong (a hollow box, a plate 4 voxels thick, a comb of
##     bars, two blocks on a thin neck, a small cube) broken in several ways. Every voxel must be in exactly one fragment with
##     its value; every fragment one piece that hangs together, none under a 1 m cube unless the whole is, none too many; its
##     weight and middle as counted voxel by voxel; the same again when broken again, and read back from a save's bytes.
## Times are printed, not checked.
##     godot --headless --path . --script res://tools/probes/break_probe.gd [-- --only=N]

const LEAST := 8000

var rings: VoxelRings
var phys: VoxelPhysics


func _run() -> void:
	var only := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = int(a.trim_prefix("--only="))
	await _split(only)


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
