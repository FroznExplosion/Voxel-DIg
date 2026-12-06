extends "res://tools/probes/probe.gd"
## CPU cost of a 100k-voxel carve (Handoff-Phase0.md 4.5) in the test world, and of packing its
## dirty bricks for upload. Headless; a timing, so only trustworthy with the editor closed and
## nothing else running (CLAUDE.md, "Measuring performance"). The P2 gate (100k voxels edited in
## one frame, no frame over 20 ms) is the bar this is heading for; here it is a sanity check.
##     godot --headless --path . --script res://tools/probes/edit_timing_probe.gd

const RUNS := 8


func _run() -> void:
	var w := VoxelWorld.new()
	w.generate_test_world(7, OS.get_processor_count())
	w.auto_gpu_capacity(1.5)
	while w.get_dirty_sector_count() > 0:
		w.pack_uploads(256 << 20)
	# A sphere of radius 28.8 voxels holds 100k voxel centres.
	var r := pow(100000.0 * 3.0 / (4.0 * PI), 1.0 / 3.0)
	var size: Vector3i = w.get_size_voxels()
	var carve_ms := []
	var pack_ms := []
	var pack_bytes := []
	var removed := 0
	for i in RUNS:
		# Centres on the terrain surface (part air, part ground: the usual dig), spread out.
		var x := 600 + i * 500
		var z := 900 + (i * 1733) % 3000
		var c := Vector3(x, _surface(w, x, z, size.y), z)
		var under := Vector3i(c) - Vector3i(0, 10, 0)  # ground half a metre below the surface
		var solid_before := w.get_voxel(under) != 0
		var t0 := Time.get_ticks_usec()
		w.fill_sphere(c, r, 0)
		var t1 := Time.get_ticks_usec()
		if solid_before and w.get_voxel(under) == 0:
			removed += 1
		var bytes := 0
		while w.get_dirty_sector_count() > 0:
			bytes += w.pack_uploads(64 << 20)
		var t2 := Time.get_ticks_usec()
		carve_ms.append((t1 - t0) / 1000.0)
		pack_ms.append((t2 - t1) / 1000.0)
		pack_bytes.append(bytes)
	note("carve 100k voxels (r %.1f): mean %.2f ms, max %.2f ms" % [r, _mean(carve_ms), carve_ms.max()])
	note("pack its dirty bricks: mean %.2f ms, max %.2f ms, mean %.0f KB" % [_mean(pack_ms), pack_ms.max(), _mean(pack_bytes) / 1024.0])
	# The timing means nothing unless the carves dug into ground.
	check("every carve removed ground under the surface", removed == RUNS, "%d of %d" % [removed, RUNS])
	check("a 100k-voxel carve takes under 20 ms on the CPU (P2's frame bar)", carve_ms.max() < 20.0, "%.2f ms" % carve_ms.max())
	check("packing it for upload takes under 5 ms", pack_ms.max() < 5.0, "%.2f ms" % pack_ms.max())


func _surface(w: VoxelWorld, x: int, z: int, top: int) -> int:
	for y in range(top - 1, 0, -1):
		if w.get_voxel(Vector3i(x, y, z)) != 0:
			return y
	return 0


func _mean(a: Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / max(1, a.size())
