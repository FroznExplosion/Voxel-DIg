extends "res://tools/probes/probe.gd"
## Debris (Docs/BackendPlan.md B7), all rings on the CPU. Headless.
##   - a speck (a piece under 64 voxels: a 15 cm cube on a 1-voxel post, the post cut at its foot)
##     is not a body: it drops straight down as it is until it rests on what is under it (here the
##     floor of the 2-voxel cut) and is written there at once, every voxel kept;
##   - over the body cap (set to 1 here), the body most at rest is written back where it is instead
##     of being deleted: two towers cut one after the other, and in the end the world holds as many
##     of their voxels as came loose (within 2%: write-back resamples a body that turned), nothing
##     dropped.
##     godot --headless --path . --script res://tools/probes/debris_probe.gd

const RINGS := 6
const SEED := 7
const DT := 1.0 / 60.0

var rings: VoxelRings
var phys: VoxelPhysics
var cam := Vector3.ZERO


func _frames(n: int) -> void:
	for i in n:
		rings.update(cam, 8.0, 64 << 20)
		phys.update(cam, false, 4.0)
		phys.step_bodies(DT)
		await process_frame


## A box of whole voxels [lo, hi) (edit_box floors metres; a quarter voxel in keeps it exact).
func _vbox(lo: Vector3i, hi: Vector3i, mode: int, value: int) -> void:
	var vs := rings.get_voxel_size()
	rings.edit_box((Vector3(lo) + Vector3.ONE * 0.25) * vs, (Vector3(hi) + Vector3.ONE * 0.25) * vs, mode, value)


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
	cam = Vector3(40.0, 0.0, -25.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 6.0
	for i in 600:
		rings.update(cam, 8.0, 64 << 20)
		if rings.is_settled():
			break
		await process_frame
	phys = VoxelPhysics.new()
	phys.create(rings)
	rings.islands_enabled = true
	var vs := rings.get_voxel_size()

	# 1. A speck: a 3 x 3 x 3 voxel cube on a 1-voxel post 1 m high; the post's foot is cut.
	var red := VoxelRings.make_value(Color(0.9, 0.1, 0.1), 3)
	var p := cam + Vector3(3.0, 0.0, 2.0)
	var g := rings.terrain_height(p.x, p.z)
	var v := Vector3i(floori(p.x / vs), floori(g / vs) + 1, floori(p.z / vs))  # first voxel above ground
	_vbox(v, v + Vector3i(1, 20, 1), 1, red)                              # the post: 20 voxels
	_vbox(v + Vector3i(-1, 20, -1), v + Vector3i(2, 23, 2), 1, red)       # the cube: 27
	await _frames(5)
	var before := _count(v - Vector3i(4, 2, 4), v + Vector3i(5, 26, 5), red)
	_vbox(v, v + Vector3i(1, 2, 1), 0, 0)  # the foot: 2 voxels
	var t0 := Time.get_ticks_msec()
	var st: Dictionary = {}
	for i in 300:
		await _frames(1)
		st = phys.get_body_stats()
		if int(st.specks_landed) > 0 and int(rings.get_frame_stats().edits_queued) == 0:
			break
	await _frames(3)
	# It drops as it is (upright) until it rests on what is under it: rows of 1 (the post) then 3 of 9
	# (the cube), with solid ground right under its lowest voxel.
	var rows := []
	for y in range(-20, 24):
		rows.append(_count(v + Vector3i(-4, y, -4), v + Vector3i(5, y + 1, 5), red))
	var r0 := rows.find(1)
	var shape_ok := r0 >= 0 and r0 + 21 <= rows.size()
	if shape_ok:
		for k in 18:
			shape_ok = shape_ok and rows[r0 + k] == 1
		for k in 3:
			shape_ok = shape_ok and rows[r0 + 18 + k] == 9
	var total := 0
	for n in rows:
		total += n
	var under := rings.debug_voxel(0, v + Vector3i(0, r0 - 20 - 1, 0)) if r0 >= 0 else 0
	note("speck: %d voxels before the cut (2 in the cut foot), landed after %d ms (%.2f ms main thread); now %d, dropped %d voxels, rows %s" % [
			before, Time.get_ticks_msec() - t0, st.get("speck_ms_last", 0.0), total, 22 - r0, rows.slice(maxi(0, r0 - 1), r0 + 22)])
	check("a speck is not a body", int(st.get("specks_landed", 0)) == 1 and int(st.get("added_total", -1)) == 0,
			"%d specks landed, %d bodies added" % [st.get("specks_landed", 0), st.get("added_total", -1)])
	check("the speck drops as it is onto what is under it, every voxel kept", total == before - 2 and shape_ok and under != 0 and under != red,
			"%d voxels (want %d), shape %s, under it %x" % [total, before - 2, shape_ok, under])

	# 2. The cap: one body at most; two towers (20 x 20 x 100 voxels, 20 of them in the ground) cut
	# a second apart through 6 rows: 20 x 20 x 94 must remain of each, wherever it ends up.
	phys.set_max_bodies(1)
	var cols := [VoxelRings.make_value(Color(0.2, 0.7, 0.2), 3), VoxelRings.make_value(Color(0.2, 0.2, 0.8), 3)]
	var boxes := []
	for k in 2:
		var t := cam + Vector3(-6.0 + 8.0 * k, 0.0, 6.0)
		var tv := Vector3i(floori(t.x / vs), floori(rings.terrain_height(t.x, t.z) / vs), floori(t.z / vs))
		_vbox(tv + Vector3i(-10, -20, -10), tv + Vector3i(10, 80, 10), 1, cols[k])
		await _frames(3)
		_vbox(tv + Vector3i(-12, 30, -12), tv + Vector3i(12, 36, 12), 0, 0)
		boxes.append([tv - Vector3i(90, 40, 90), tv + Vector3i(90, 100, 90)])
		await _frames(60)
	for i in 1200:
		await _frames(1)
		st = phys.get_body_stats()
		if phys.get_bodies().is_empty() and int(rings.get_frame_stats().edits_queued) == 0 and int(st.added_total) >= 2:
			break
	await _frames(3)
	var want := 20 * 20 * 94
	var lost := 0
	var detail := ""
	for k in 2:
		var now := _count(boxes[k][0], boxes[k][1], cols[k])
		lost += absi(now - want)
		detail += "tower %d: %d voxels; " % [k, now]
	st = phys.get_body_stats()
	note("cap 1: %s(want %d each) %d evicted (written back where they were), %d dropped, %d settled" % [detail, want, st.evicted_total, st.dropped_total, st.settled_total])
	check("over the cap a body is written back, not deleted", int(st.evicted_total) >= 1 and int(st.dropped_total) == 0, str(st))
	check("no voxels are lost (within 2%)", lost <= 2 * want / 50, "%s off by %d" % [detail, lost])
