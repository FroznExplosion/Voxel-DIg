extends "res://tools/probes/probe.gd"
## Edit log compaction (Docs/BackendPlan.md B4), all rings on the CPU. Headless.
##   - a session's ops (spheres and boxes; carve, fill, paint; an island cut loose: a Delta of its own) are
##     compacted on a worker into one Delta op that takes their place in the log;
##   - level 0 is exact: sampled level-0 voxels in and around every op are the same before and after
##     (the Delta is the voxels the ops changed);
##   - every ring holds generator + ops after it (the coarse rings regenerate what the ops reached:
##     a coarse voxel follows the Delta by the level-0 voxel holding its centre);
##   - more ops, then a second compaction (a Delta over a Delta): still exact;
##   - the log saves and loads with its Delta (smaller than the ops), and a new ring set from it holds
##     the same voxels;
##   - the Delta's build is timed (a worker), and the main thread's landing.
##     godot --headless --path . --script res://tools/probes/compaction_probe.gd

const RINGS := 6
const SEED := 7
const SAMPLES := 200

var rings: VoxelRings
var ops := []  # [centre or lo, radius or hi, kind] for sampling
var cam := Vector3.ZERO


func _settle(r: VoxelRings, label: String) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		r.update(cam, 8.0, 64 << 20)
		if r.is_settled():
			note("%s: settled in %d ms" % [label, Time.get_ticks_msec() - t0])
			return true
		await process_frame
	return false


func _make() -> VoxelRings:
	var r := VoxelRings.new()
	r.gpu_from_ring = 0
	r.create(RINGS, SEED, 0)
	return r


## Level-0 samples in and around every op (fixed seed: the same voxels every call).
func _level0(r: VoxelRings) -> PackedInt64Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var vs := r.get_voxel_size()
	var out := PackedInt64Array()
	for op in ops:
		var lo: Vector3 = op[0] if op[2] == "box" else op[0] - Vector3.ONE * op[1]
		var hi: Vector3 = op[1] if op[2] == "box" else op[0] + Vector3.ONE * op[1]
		var vlo := Vector3i(((lo - Vector3.ONE * 0.2) / vs).floor())
		var vhi := Vector3i(((hi + Vector3.ONE * 0.2) / vs).ceil())
		for i in SAMPLES:
			var p := Vector3i(rng.randi_range(vlo.x, vhi.x), rng.randi_range(vlo.y, vhi.y), rng.randi_range(vlo.z, vhi.z))
			out.append(r.expected_voxel(0, p))
	return out


func _same(a: PackedInt64Array, b: PackedInt64Array) -> int:
	var bad := 0
	for i in mini(a.size(), b.size()):
		bad += 1 if a[i] != b[i] else 0
	return bad + absi(a.size() - b.size())


## Stored voxels of every ring against generator + ops (as edit_probe).
func _check_rings(r: VoxelRings, label: String) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var vs := r.get_voxel_size()
	var bad := 0
	var n := 0
	var edited := 0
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
			for i in 40:
				var p := Vector3i(rng.randi_range(vlo.x, vhi.x), rng.randi_range(vlo.y, vhi.y), rng.randi_range(vlo.z, vhi.z))
				if p.x < wlo.x or p.y < wlo.y or p.z < wlo.z or p.x >= whi.x or p.y >= whi.y or p.z >= whi.z:
					continue
				n += 1
				var got := r.debug_voxel(ring, p)
				var want := r.expected_voxel(ring, p)
				if want != VoxCore.gen_voxel(SEED, ring, p.x, p.y, p.z):
					edited += 1
				if got != want:
					bad += 1
					if bad <= 5:
						note("ring %d at %s: stored %x, expected %x" % [ring, p, got, want])
	check("%s: every ring holds generator + ops" % label, bad == 0 and edited > 0, "%d of %d differ, %d edited" % [bad, n, edited])


## `count` ops around the camera: craters, placed spheres, painted boxes.
func _dig(count: int, seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var paint := VoxelRings.make_value(Color(0.9, 0.1, 0.1), 3)
	for i in count:
		var c := cam + Vector3(rng.randf_range(-14.0, 14.0), 0.0, rng.randf_range(-14.0, 14.0))
		c.y = rings.terrain_height(c.x, c.z) + rng.randf_range(-1.5, 1.0)
		var k := rng.randi_range(0, 9)
		if k < 6:
			var rad := rng.randf_range(0.3, 2.0)
			rings.edit_sphere(c, rad, 0, 0)
			ops.append([c, rad, "sphere"])
		elif k < 8:
			var rad := rng.randf_range(0.3, 1.2)
			rings.edit_sphere(c, rad, 1, rock)
			ops.append([c, rad, "sphere"])
		else:
			var lo := c - Vector3(1.0, 0.5, 1.0)
			var hi := c + Vector3(1.0, 0.5, 1.0)
			rings.edit_box(lo, hi, 2, paint)
			ops.append([lo, hi, "box"])
		if i % 20 == 0:
			rings.update(cam, 8.0, 64 << 20)


func _compact(label: String) -> Dictionary:
	var before: Dictionary = rings.get_compaction_stats()
	rings.compact_now()
	var t0 := Time.get_ticks_msec()
	var land_ms := 0.0
	while Time.get_ticks_msec() - t0 < 60000:
		var u0 := Time.get_ticks_usec()
		rings.update(cam, 8.0, 64 << 20)
		land_ms = maxf(land_ms, (Time.get_ticks_usec() - u0) / 1000.0)
		var st: Dictionary = rings.get_compaction_stats()
		if int(st.done) > int(before.done) or int(st.failed) > int(before.failed):
			note("%s: %d ops -> base %d (%d live); Delta %d bricks, %d uints, built in %.1f ms on a worker; longest update meanwhile %.2f ms" % [
					label, st.ops, st.base, st.live_ops, st.bricks_last, st.delta_uints, st.ms_last, land_ms])
			return st
		await process_frame
	return {}


func _run() -> void:
	rings = _make()
	cam = Vector3(40.0, 0.0, -25.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 15.0
	if not check("rings settle", await _settle(rings, "start")):
		return
	rings.islands_enabled = true
	_dig(400, 1)
	# An island: a tower filled up and cut (a Delta carve op).
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var t := cam + Vector3(-6.0, 0.0, 9.0)
	t.y = rings.terrain_height(t.x, t.z)
	rings.edit_box(t + Vector3(-0.5, -1.0, -0.5), t + Vector3(0.5, 5.0, 0.5), 1, rock)
	ops.append([t + Vector3(-0.5, -1.0, -0.5), t + Vector3(0.5, 5.0, 0.5), "box"])
	rings.edit_box(t + Vector3(-0.8, 2.0, -0.8), t + Vector3(0.8, 2.4, 0.8), 0, 0)
	ops.append([t + Vector3(-0.8, 2.0, -0.8), t + Vector3(0.8, 2.4, 0.8), "box"])
	if not check("rings settle after the ops", await _settle(rings, "ops")):
		return
	var islands := rings.take_detached().size()
	note("islands cut loose: %d" % islands)
	var a := _level0(rings)
	var saved_ops := rings.save_edits()

	var st := await _compact("first compaction")
	check("the log compacts into one Delta", not st.is_empty() and int(st.done) == 1 and int(st.live_ops) <= 2,
			"%s" % [st])
	if not check("rings settle after it", await _settle(rings, "compacted")):
		return
	check("level 0 is exact (sampled voxels in and around every op)", _same(a, _level0(rings)) == 0,
			"%d of %d differ" % [_same(a, _level0(rings)), a.size()])
	_check_rings(rings, "after compaction")

	_dig(150, 2)
	var st2 := await _compact("second compaction (a Delta over a Delta)")
	check("a second compaction lands", not st2.is_empty() and int(st2.done) == 2)
	if not check("rings settle after the second", await _settle(rings, "second")):
		return
	var b := _level0(rings)
	_check_rings(rings, "after the second compaction")

	var saved := rings.save_edits()
	note("save: %d bytes with the Delta (the first 400 ops alone were %d bytes)" % [saved.size(), saved_ops.size()])
	var again := _make()
	check("the compacted log loads", again.load_edits(saved))
	rings = again
	if await _settle(again, "loaded"):
		check("loaded: level 0 the same", _same(b, _level0(again)) == 0, "%d differ" % _same(b, _level0(again)))
		_check_rings(again, "loaded")
