extends "res://tools/probes/probe.gd"
## GPU-generated LOD rings (Docs/GpuGenPlan.md step 3). Not headless: the generation passes run in
## the renderer's frame. Ring 0 stays on the CPU; rings 1+ are generated and encoded by
## shaders/gen_sectors.glsl into pages popped from GPU stacks. The checks:
##   - the generator shaders compile and the rings settle;
##   - every ring holds exactly what the generator says (voxels sampled from the GPU pools with
##     shaders/voxel_sample.glsl, the march's own walk; a read-back, fine in a probe): ring 0 tests
##     the CPU part of the split pools, rings 1+ the GPU encoder and its page allocation;
##   - after moves along every axis both ways (slabs freed and regenerated, pages reused) the rings
##     follow the camera and the content still matches;
##   - no page ran out (no magenta bricks), and how many pages the terrain takes;
##   - GPU ms of the generation passes per frame (indicative: a probe, not a timing run);
##   - edit ops (carve, fill, paint, and loose pieces' own ops: Docs/Handoff-BigPieces.md step 2): GPU rings regenerate the sectors an op
##     touches and apply it, so every ring, around every op, holds the generator plus the ops;
##   - the terrain_gen setting switched while running (RingScene._switch_generation): a new ring set
##     given to the same renderer, all-CPU and then GPU again. The renderer reallocates its pools
##     for the new layout, every ring matches the generator again, and collision is rebuilt from
##     the new ring 0.
##     godot --path . --script res://tools/probes/gpu_ring_probe.gd [-- --no-ring1-caves]   (from a worktree with override.cfg)

const RINGS := 8
const SEED := 7
const SAMPLES := 400

var rings: VoxelRings
var renderer: VoxelRenderer
var cam: Camera3D
var gen_ms: Array[float] = []
var gen_sectors: Array[int] = []


func _run() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	rings = VoxelRings.new()
	rings.gpu_from_ring = 1
	rings.ring1_caves = not ("--no-ring1-caves" in OS.get_cmdline_user_args())
	note("ring-1 caves %s" % ("on" if rings.ring1_caves else "off (-- --no-ring1-caves)"))
	rings.gpu_sectors_per_frame = 2048
	rings.create(RINGS, SEED, 0)
	renderer = VoxelRenderer.new()
	renderer.set_rings(rings)
	renderer.set_gather_stats(true)
	var comp := Compositor.new()
	comp.compositor_effects = [renderer]
	cam = Camera3D.new()
	cam.compositor = comp
	cam.far = 8000.0
	holder.add_child(cam)
	cam.make_current()

	var p := Vector3(100.0, 0.0, -50.0)
	p.y = rings.terrain_height(p.x, p.z) + 20.0
	await _frames(p, 3)
	var st: Dictionary = renderer.get_stats()
	if not check("generator shaders compile", st.gen_pipelines, str(st.status)):
		return
	if not check("rings settle at the start", await _settle(p, "start")):
		return
	await _check_contents(p, "start")
	# Moves: 40 m along +x, then -z 30 m, then up 25 m, then back past the start (as ring_probe). Last a cut of 250 m
	# in one frame: the fine rings are left behind and built anew, the next move many layers at once.
	rings.gpu_sectors_per_frame = 256
	gen_ms.clear()
	gen_sectors.clear()
	var moves := [Vector3(40, 0, 0), Vector3(0, 0, -30), Vector3(0, 25, 0), Vector3(-90, -20, 45), Vector3(210, 10, -130)]
	for m in moves:
		var target: Vector3 = p + m
		for i in 20:
			p = p.lerp(target, 0.25) if i < 19 and m.length() < 200.0 else target
			await _frames(p, 1)
		if not check("rings settle after moving %s" % m, await _settle(p, "move %s" % m)):
			return
		await _check_contents(p, "after %s" % m)
	var n := 0
	var sum := 0.0
	var mx := 0.0
	var secs := 0
	for i in gen_ms.size():
		if gen_sectors[i] > 0:
			n += 1
			sum += gen_ms[i]
			mx = maxf(mx, gen_ms[i])
			secs += gen_sectors[i]
	note("moves: %d frames generated %d sectors (%.0f per frame); generation GPU %.2f ms mean, %.2f max per frame (%.3f ms per sector)" % [
			n, secs, secs / maxf(1, n), sum / maxf(1, n), mx, sum / maxf(1, secs)])
	st = renderer.get_stats()
	var rs: Dictionary = rings.get_stats()
	note("GPU sectors generated %d (sent %d); bricks %d" % [st.gen_sectors_made, rs.gpu_sectors_total, st.gen_bricks_made])
	_pages(st)
	check("no page ran out (no magenta bricks or sectors)", st.gen_overflow_bricks == 0 and st.gen_overflow_sectors == 0,
			"%d bricks, %d sectors" % [st.gen_overflow_bricks, st.gen_overflow_sectors])
	check("the CPU part of the pools did not overflow", rs.gpu_overflows == 0, str(rs.gpu_overflows))
	await _edits(p)
	await _switch(p)


func _edits(p: Vector3) -> void:
	var g := rings.terrain_height(p.x, p.z)
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var red := VoxelRings.make_value(Color(0.9, 0.1, 0.1), 3)
	var c1 := Vector3(p.x, g, p.z)
	var c2 := c1 + Vector3(5.0, 3.0, 0.0)
	var c3 := c1 + Vector3(-60.0, 0.0, 40.0)
	c3.y = rings.terrain_height(c3.x, c3.z)
	var c4 := c1 + Vector3(0.0, 25.0, 30.0)  # a floating ball: the heights pyramid must rise for it
	var ops := [[c1, 2.0], [c2, 1.5], [c3, 14.0], [c4, 6.0]]
	rings.edit_sphere(c1, 2.0, 0, 0)
	rings.edit_sphere(c2, 1.5, 1, rock)
	rings.edit_sphere(c3, 14.0, 0, 0)
	rings.edit_sphere(c4, 6.0, 1, rock)
	rings.edit_box(c1 - Vector3(4, 3, 1), c1 + Vector3(4, 0.5, 1), 2, red)
	ops.append([c1, 4.5])
	# Islands: a tower cut 3 m up; its top leaves every ring as one Delta carve op (BUF_GEN_DELTAS).
	var t := c1 + Vector3(-10.0, 0.0, -8.0)
	t.y = rings.terrain_height(t.x, t.z)
	rings.islands_enabled = true
	rings.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, rock)
	rings.edit_box(t + Vector3(-1.0, 3.0, -1.0), t + Vector3(1.0, 3.5, 1.0), 0, 0)
	# The cut is applied within a per-frame budget (BackendPlan B1); islands are looked for after.
	var det: Array = rings.take_detached()
	for i in 120:
		if det.size() > 0:
			break
		await _frames(p, 1)
		det.append_array(rings.take_detached())
	rings.islands_enabled = false
	check("edits: the cut tower's top comes loose (one island of 99,000 voxels)", det.size() == 1 and det[0].voxels == 99000,
			"%d islands%s" % [det.size(), (", %d voxels" % det[0].voxels) if det.size() > 0 else ""])
	ops.append([t + Vector3(0.0, 3.5, 0.0), 6.0])
	# Pieces' ops of every kind of brick: one value, up to 16, more.
	_piece(ops, c1 + Vector3(9.0, 0.0, 6.0), Vector3i(50, 50, 50), 1, red, 1)
	_piece(ops, c1 + Vector3(9.0, 1.0, 8.0), Vector3i(37, 41, 60), 1, rock, 8)
	_piece(ops, c1 + Vector3(12.0, 0.5, 6.0), Vector3i(40, 33, 35), 1, rock, 40)
	_piece(ops, c1 + Vector3(9.5, 0.5, 7.0), Vector3i(20, 60, 20), 0, 0, 1)
	if not check("edits: rings settle", await _settle(p, "edits")):
		return
	await _edit_samples(p, ops, "edits")
	# B4: the log compacted into a Delta (uploaded to the other half of the delta area, then the GPU
	# ops switch); the GPU rings regenerate what the ops reached. Then more ops on top of it.
	var before: int = int(rings.get_compaction_stats().done)
	rings.compact_now()
	for i in 600:
		await _frames(p, 1)
		if int(rings.get_compaction_stats().done) > before:
			break
	var cst: Dictionary = rings.get_compaction_stats()
	note("compaction: %s" % [cst])
	check("compaction lands (Delta on the GPU)", int(cst.done) > before and int(cst.delta_uints) > 0 and int(cst.gpu_base) == int(cst.base), str(cst))
	if not check("compacted: rings settle", await _settle(p, "compacted")):
		return
	await _edit_samples(p, ops, "compacted")
	var c5 := c1 + Vector3(3.0, 0.0, -3.0)
	rings.edit_sphere(c5, 1.5, 0, 0)
	rings.edit_sphere(c5 + Vector3(0.0, 2.0, 0.0), 1.0, 1, red)
	ops.append([c5, 2.5])
	_piece(ops, c5 + Vector3(-3.0, 0.0, -4.0), Vector3i(45, 45, 45), 1, red, 8)
	# And one of 6 MB, more than a frame sends, past ring 0 (whose brick pool so many mixed voxels would fill). Then
	# a carve in it: it must come after.
	var far := c1 + Vector3(60.0, 4.0, 14.0)
	_piece(ops, far, Vector3i(320, 96, 256), 1, rock, 8)
	rings.edit_sphere(far + Vector3(8.0, 2.4, 6.4), 3.0, 0, 0)
	note("pieces: %d uints" % rings.get_compaction_stats().piece_uints)
	# So much starts a compaction by itself; until it lands the coarse voxels at a ball's edge are still to change.
	before = int(rings.get_compaction_stats().done)
	for i in 1200:
		await _frames(p, 1)
		if int(rings.get_compaction_stats().done) > before:
			break
	check("that many uints of pieces start a compaction, and it lands", int(rings.get_compaction_stats().done) == before + 1 and
			int(rings.get_compaction_stats().piece_uints) == 0, str(rings.get_compaction_stats()))
	if not check("after compaction + new ops: rings settle", await _settle(p, "after")):
		return
	await _edit_samples(p, ops, "compacted + new ops")
	_pages(renderer.get_stats())
	check("the CPU part of the pools did not overflow with the pieces in it", int(rings.get_stats().gpu_overflows) == 0, str(rings.get_stats().gpu_overflows))
	_piece(ops, c5 + Vector3(-3.0, 2.0, 3.0), Vector3i(30, 30, 30), 1, rock, 8)
	# The same log saved and loaded into new rings: it starts with a compacted head, then pieces.
	var saved := rings.save_edits()
	rings = VoxelRings.new()
	rings.gpu_from_ring = 1
	rings.ring1_caves = not ("--no-ring1-caves" in OS.get_cmdline_user_args())
	rings.gpu_sectors_per_frame = 2048
	rings.create(RINGS, SEED, 0)
	check("loaded: the log is taken", rings.load_edits(saved))
	renderer.set_rings(rings)
	if check("loaded: rings settle", await _settle(p, "loaded")):
		await _edit_samples(p, ops, "loaded")


## A box as a loose piece's op, `size` voxels from `at` on; noted in `ops` for the samples.
func _piece(ops: Array, at: Vector3, size: Vector3i, mode: int, value: int, values: int) -> void:
	var vs := rings.get_voxel_size()
	var lo := Vector3i((at / vs).floor())
	rings.play_mask_edits(VoxelMaskEdits.debug_box(Quaternion(), lo, size, mode, value, values))
	ops.append([(Vector3(lo) + Vector3(size) * 0.5) * vs, maxi(size.x, maxi(size.y, size.z)) * 0.5 * vs])


## Samples in and around each op, in every ring whose window holds them: the GPU's voxels (read
## back, a probe) against generator + ops.
func _edit_samples(p: Vector3, ops: Array, label: String) -> void:
	# Samples in and around each op, in every ring whose window holds them.
	var rng := RandomNumberGenerator.new()
	rng.seed = 17
	var pts := PackedInt32Array()
	var want := PackedInt32Array()
	var vs := rings.get_voxel_size()
	for ring in RINGS:
		var s := 1 << ring
		var w: Dictionary = rings.debug_window(ring)
		var wlo: Vector3i = w.lo * 64
		var whi: Vector3i = w.hi * 64
		for op in ops:
			var lo := Vector3i(((op[0] - Vector3.ONE * (op[1] + 0.3)) / (vs * s)).floor())
			var hi := Vector3i(((op[0] + Vector3.ONE * (op[1] + 0.3)) / (vs * s)).ceil())
			for i in 120:
				var q := Vector3i(rng.randi_range(lo.x, hi.x), rng.randi_range(lo.y, hi.y), rng.randi_range(lo.z, hi.z))
				if q.x < wlo.x or q.y < wlo.y or q.z < wlo.z or q.x >= whi.x or q.y >= whi.y or q.z >= whi.z:
					continue
				pts.append_array([q.x, q.y, q.z, ring])
				want.append(rings.expected_voxel(ring, q))
	renderer.request_samples(pts)
	var got := PackedInt32Array()
	for i in 120:
		await _frames(p, 1)
		got = renderer.get_samples()
		if got.size() > 0:
			break
	if not check("%s: samples read back" % label, got.size() == want.size(), "%d of %d" % [got.size(), want.size()]):
		return
	var bad := [0, 0]
	var edited := 0
	var shown := 0
	for i in want.size():
		var ring := pts[4 * i + 3]
		if want[i] != VoxCore.gen_voxel(SEED, ring, pts[4 * i], pts[4 * i + 1], pts[4 * i + 2]):
			edited += 1
		if got[i] != want[i]:
			bad[0 if ring == 0 else 1] += 1
			if shown < 6:
				shown += 1
				note("ring %d at (%d, %d, %d): GPU %x, expected %x" % [ring, pts[4 * i], pts[4 * i + 1], pts[4 * i + 2], got[i], want[i]])
	note("%s: %d samples, %d edited" % [label, want.size(), edited])
	check("%s: ring 0 (CPU) holds generator + ops" % label, bad[0] == 0, "%d differ" % bad[0])
	check("%s: rings 1-%d (GPU) hold generator + ops" % [label, RINGS - 1], bad[1] == 0 and edited > 0, "%d differ, %d edited" % [bad[1], edited])


func _switch(p: Vector3) -> void:
	for gpu in [false, true]:
		var label := "switched to %s" % ("GPU" if gpu else "CPU")
		rings = VoxelRings.new()
		rings.gpu_from_ring = 1 if gpu else 0
		rings.ring1_caves = not ("--no-ring1-caves" in OS.get_cmdline_user_args())
		rings.gpu_sectors_per_frame = 2048
		rings.create(RINGS, SEED, 0)
		renderer.set_rings(rings)
		var physics := VoxelPhysics.new()
		physics.create(rings)
		if not check("%s: rings settle" % label, await _settle(p, label)):
			return
		var st: Dictionary = renderer.get_stats()
		check("%s: the renderer took the new layout" % label, (st.gen_brick_pages > 0) == gpu and int(rings.get_stats().gpu_from_ring) == (1 if gpu else 0),
				"%d brick pages, rings from %d" % [st.gen_brick_pages, rings.get_stats().gpu_from_ring])
		await _check_contents(p, label)
		var feet := Vector3(p.x, rings.terrain_height(p.x, p.z) + 0.1, p.z)
		var ready := false
		for i in 300:
			await _frames(p, 1)
			physics.update(feet, true, 4.0)
			if physics.is_ready_at(feet):
				ready = true
				break
		check("%s: collision rebuilt from the new ring 0" % label, ready)


func _pages(st: Dictionary) -> void:
	note("pages in use: brick %d of %d, leaf %d of %d, payload %d of %d" % [
			st.gen_brick_pages - st.gen_brick_pages_free, st.gen_brick_pages,
			st.gen_leaf_pages - st.gen_leaf_pages_free, st.gen_leaf_pages,
			st.gen_payload_pages - st.gen_payload_pages_free, st.gen_payload_pages])


func _frames(pos: Vector3, count: int) -> void:
	for i in count:
		cam.position = pos
		rings.update(pos, 8.0, 64 << 20)
		await process_frame
		var st: Dictionary = renderer.get_stats()
		gen_ms.append(st.gen_gpu_ms)
		gen_sectors.append(st.gen_sectors)


func _settle(pos: Vector3, label: String) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		await _frames(pos, 1)
		if rings.is_settled():
			await _frames(pos, 4)  # the last chunks reach the GPU on the next frame
			note("%s: settled in %d ms" % [label, Time.get_ticks_msec() - t0])
			return true
	return false


func _check_contents(pos: Vector3, label: String) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 99 + int(pos.x)
	var pts := PackedInt32Array()
	var want := PackedInt32Array()
	for ring in RINGS:
		var s := 1 << ring
		var w: Dictionary = rings.debug_window(ring)
		var lo: Vector3i = w.lo * 64
		var hi: Vector3i = w.hi * 64
		for i in SAMPLES:
			# Most samples near the terrain surface (where the encoding is), the rest anywhere.
			var x := rng.randi_range(lo.x, hi.x - 1)
			var z := rng.randi_range(lo.z, hi.z - 1)
			var y := rng.randi_range(lo.y, hi.y - 1)
			if i % 4 != 0:
				var h := VoxCore.gen_height(SEED, x * s + s / 2, z * s + s / 2, ring)
				y = clampi(h / s + rng.randi_range(-6, 3), lo.y, hi.y - 1)
			pts.append_array([x, y, z, ring])
			want.append(rings.expected_voxel(ring, Vector3i(x, y, z)))
	renderer.request_samples(pts)
	var got := PackedInt32Array()
	for i in 120:
		await _frames(pos, 1)
		got = renderer.get_samples()
		if got.size() > 0:
			break
	if not check("%s: samples read back" % label, got.size() == want.size(), "%d of %d" % [got.size(), want.size()]):
		return
	var bad := [0, 0]  # ring 0, rings 1+
	var solid := 0
	var shown := 0
	for i in want.size():
		var ring := pts[4 * i + 3]
		if want[i] != 0:
			solid += 1
		if got[i] != want[i]:
			bad[0 if ring == 0 else 1] += 1
			if shown < 5:
				shown += 1
				note("ring %d at (%d, %d, %d): GPU %x, generator %x" % [ring, pts[4 * i], pts[4 * i + 1], pts[4 * i + 2], got[i], want[i]])
	note("%s: %d samples, %d solid" % [label, want.size(), solid])
	# Ring 0 is packed by the CPU into the low part of the pools: unchanged by GPU generation.
	check("%s: ring 0 (CPU) matches the generator" % label, bad[0] == 0, "%d of %d differ" % [bad[0], SAMPLES])
	# Rings 1+ generated and encoded on the GPU (or all on the CPU after a switch): values bit-exact,
	# wherever the march reads them.
	check("%s: rings 1-%d (%s) match the generator" % [label, RINGS - 1, "GPU" if rings.gpu_from_ring > 0 else "CPU"], bad[1] == 0,
			"%d of %d differ" % [bad[1], SAMPLES * (RINGS - 1)])
	if rings.gpu_from_ring > 0:
		_pages(renderer.get_stats())
