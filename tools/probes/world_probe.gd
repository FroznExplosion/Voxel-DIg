extends "res://tools/probes/probe.gd"
## The core world (Handoff-Phase0.md 4.3; SystemDesign.md 2): the sparse 64-tree on the CPU.
## Headless.
##   - get/set round trip: random voxels written, all read back, nothing else changed;
##   - popcount packing: a brick's payload holds exactly one entry per solid voxel of its
##     non-uniform leaves, and decode -> encode gives the same bytes;
##   - uniform collapse and expand: a brick or sector of one value is one value; one voxel changed
##     inside expands it, changing it back collapses it again;
##   - fill and carve (box and sphere) match a voxel-by-voxel reference;
##   - palette overflow switches a brick to the direct 3-byte mode and still round-trips;
##   - memory per surface leaf on the test world (SystemDesign.md 2.2 estimated ~48 B);
##   - the GPU packer fits the test world in pools sized by auto_gpu_capacity, with no overflow.
##     godot --headless --path . --script res://tools/probes/world_probe.gd


func _run() -> void:
	_round_trip()
	_uniform()
	_fill_and_carve()
	_overflow()
	_test_world()


func _value(r: RandomNumberGenerator) -> int:
	return VoxelWorld.make_value(Color(r.randf(), r.randf(), r.randf()), r.randi_range(1, 6))


func _round_trip() -> void:
	var w := VoxelWorld.new()
	w.create(Vector3i(2, 2, 2))
	var r := RandomNumberGenerator.new()
	r.seed = 1234
	var written := {}
	for i in 3000:
		# Clustered, so bricks get many voxels and several leaves.
		var p := Vector3i(r.randi_range(10, 90), r.randi_range(10, 90), r.randi_range(10, 90))
		var v := _value(r)
		w.set_voxel(p, v)
		written[p] = v
	var bad := 0
	for p in written:
		if w.get_voxel(p) != written[p]:
			bad += 1
	check("get/set round trip: %d voxels read back" % written.size(), bad == 0, "%d wrong" % bad)
	var stray := 0
	for i in 20000:
		var p := Vector3i(r.randi_range(0, 127), r.randi_range(0, 127), r.randi_range(0, 127))
		if not written.has(p) and w.get_voxel(p) != 0:
			stray += 1
	check("voxels never written stay air", stray == 0, "%d not air" % stray)
	check("outside the world reads air", w.get_voxel(Vector3i(-1, 5, 5)) == 0 and w.get_voxel(Vector3i(128, 5, 5)) == 0)
	# Overwrite with air: everything empty again, memory back to nothing.
	for p in written:
		w.set_voxel(p, 0)
	var st: Dictionary = w.get_stats()
	check("clearing every voxel frees every brick and sector", st.bricks_mixed == 0 and st.sectors_mixed == 0, str(st.bricks_mixed))

	# Popcount packing on one well-filled brick.
	var w2 := VoxelWorld.new()
	w2.create(Vector3i(1, 1, 1))
	for z in 16:
		for y in 16:
			for x in 16:
				if (x * 7 + y * 3 + z * 5) % 4 != 0:
					w2.set_voxel(Vector3i(x, y, z), VoxelWorld.make_value(Color(0.1 * (x % 3), 0.5, 0.2 * (z % 4)), 2))
	var b: Dictionary = w2.debug_brick(Vector3i(0, 0, 0))
	note("brick: %s, %d leaves, palette %d, %d voxel bytes, %d solid payload voxels" % [b.brick_state, b.leaves, b.palette, b.voxel_bytes, b.payload_solid])
	check("popcount packing: one payload byte per solid voxel of non-uniform leaves", b.voxel_bytes == b.payload_solid, "%d vs %d" % [b.voxel_bytes, b.payload_solid])
	check("decode -> encode gives the same brick", b.reencode_equal)


func _uniform() -> void:
	var w := VoxelWorld.new()
	w.create(Vector3i(2, 2, 2))
	var rock := VoxelWorld.make_value(Color(0.5, 0.45, 0.4), 3)
	var gold := VoxelWorld.make_value(Color(1.0, 0.8, 0.1), 7)
	w.fill_box(Vector3i(16, 16, 16), Vector3i(32, 32, 32), rock)  # exactly brick (1,1,1)
	var b: Dictionary = w.debug_brick(Vector3i(1, 1, 1))
	check("a brick of one value is a uniform node", b.brick_state == "uniform" and b.value == rock, str(b))
	w.fill_box(Vector3i(64, 0, 0), Vector3i(128, 64, 64), rock)  # exactly sector (1,0,0)
	check("a sector of one value is a uniform node", w.debug_brick(Vector3i(4, 0, 0)).sector_state == "uniform")
	var before: Dictionary = w.get_stats()
	w.set_voxel(Vector3i(70, 10, 10), gold)
	var e: Dictionary = w.debug_brick(Vector3i(4, 0, 0))
	check("one voxel changed expands the uniform sector and brick", e.sector_state == "mixed" and e.brick_state == "mixed", str(e))
	check("expanded neighbours keep the value", w.get_voxel(Vector3i(71, 10, 10)) == rock and w.get_voxel(Vector3i(127, 63, 63)) == rock)
	check("the changed voxel reads back", w.get_voxel(Vector3i(70, 10, 10)) == gold)
	check("the expanded brick stores uniform leaves for its full, one-value leaves", e.leaves == 64 and e.leaves_uniform == 63, str(e))
	w.set_voxel(Vector3i(70, 10, 10), rock)
	check("changing it back collapses to a uniform sector again", w.debug_brick(Vector3i(4, 0, 0)).sector_state == "uniform")
	var after: Dictionary = w.get_stats()
	check("collapse frees the bricks it made", after.bricks_mixed == before.bricks_mixed and after.sectors_uniform == before.sectors_uniform, "%d/%d" % [after.bricks_mixed, before.bricks_mixed])


func _fill_and_carve() -> void:
	var w := VoxelWorld.new()
	w.create(Vector3i(2, 2, 2))
	var stone := VoxelWorld.make_value(Color(0.6, 0.6, 0.6), 3)
	var lo := Vector3i(5, 7, 9)
	var hi := Vector3i(70, 41, 100)
	w.fill_box(lo, hi, stone)
	var c := Vector3(60.3, 40.7, 50.2)
	var rad := 21.5
	w.fill_sphere(c, rad, 0)
	var bad := 0
	for z in range(0, 110):
		for y in range(0, 50):
			for x in range(0, 80):
				var p := Vector3i(x, y, z)
				var in_box := x >= lo.x and y >= lo.y and z >= lo.z and x < hi.x and y < hi.y and z < hi.z
				var in_sphere := (Vector3(p) + Vector3(0.5, 0.5, 0.5)).distance_squared_to(c) <= rad * rad
				var want := stone if in_box and not in_sphere else 0
				if w.get_voxel(p) != want:
					bad += 1
	check("fill box then carve sphere match the voxel-by-voxel reference", bad == 0, "%d wrong" % bad)
	var wood := VoxelWorld.make_value(Color(0.6, 0.4, 0.2), 6)
	w.fill_sphere(Vector3(30, 30, 30), 12.0, wood)
	bad = 0
	for z in range(15, 46):
		for y in range(15, 46):
			for x in range(15, 46):
				var inside := (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5)).distance_squared_to(Vector3(30, 30, 30)) <= 144.0
				if inside and w.get_voxel(Vector3i(x, y, z)) != wood:
					bad += 1
	check("fill sphere sets every voxel whose centre is inside", bad == 0, "%d wrong" % bad)
	w.fill_box(Vector3i(0, 0, 0), Vector3i(128, 128, 128), 0)
	var st: Dictionary = w.get_stats()
	check("carving the whole world leaves nothing stored", st.sectors_mixed == 0 and st.sectors_uniform == 0 and st.bricks_mixed == 0)


func _overflow() -> void:
	var w := VoxelWorld.new()
	w.create(Vector3i(1, 1, 1))
	var want := {}
	for z in 16:
		for y in 16:
			for x in 16:
				var v := VoxelWorld.make_value(Color8(x * 16, y * 16, z * 16), 1)
				want[Vector3i(x, y, z)] = v
	# Built with fill_box per voxel? Too slow: set_voxel re-encodes a brick. Use set_voxel anyway:
	# 4096 calls on one brick is the worst case of the slow path and still fast enough here.
	for p in want:
		w.set_voxel(p, want[p])
	var b: Dictionary = w.debug_brick(Vector3i(0, 0, 0))
	check("more than 256 distinct values switch the brick to direct mode", b.brick_state == "direct", str(b.brick_state))
	var bad := 0
	for p in want:
		if w.get_voxel(p) != want[p]:
			bad += 1
	check("direct mode round-trips every value", bad == 0 and b.reencode_equal, "%d wrong" % bad)
	check("direct mode payload is 3 bytes per solid voxel", b.voxel_bytes == 3 * 4096, str(b.voxel_bytes))


func _test_world() -> void:
	var w := VoxelWorld.new()
	var ms := w.generate_test_world(7, OS.get_processor_count())
	var st: Dictionary = w.get_stats()
	note("test world generated in %.0f ms: %d mixed sectors, %d bricks (+%d uniform), %d leaves (%d uniform, %d surface), palette entries %d, direct bricks %d" % [
			ms, st.sectors_mixed, st.bricks_mixed, st.bricks_uniform, st.leaves, st.leaves_uniform, st.leaves_surface, st.palette_entries, st.bricks_direct])
	note("memory: GPU encoding %.1f MB, CPU heap %.1f MB, %.1f bytes per surface leaf (design estimate ~48)" % [
			st.packed_bytes / 1e6, st.heap_bytes / 1e6, st.bytes_per_surface_leaf])
	check("test world has terrain", st.leaves_surface > 100000, str(st.leaves_surface))
	# Pass mark: within 2x of the design's estimate. The number itself goes to Docs/Status.md.
	check("memory per surface leaf under 96 bytes", st.bytes_per_surface_leaf < 96.0, "%.1f" % st.bytes_per_surface_leaf)
	w.auto_gpu_capacity(1.25)
	var t0 := Time.get_ticks_usec()
	var total := 0
	while w.get_dirty_sector_count() > 0:
		total += w.pack_uploads(256 << 20)
	var pack_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var g: Dictionary = w.get_stats()
	note("packed %.1f MB for upload in %.0f ms; GPU pools %.1f MB, live data reserved %.1f MB" % [total / 1e6, pack_ms, g.gpu_pool_bytes / 1e6, g.gpu_bytes_reserved / 1e6])
	check("the whole test world fits its GPU pools (no overflow)", g.gpu_overflows == 0, str(g.gpu_overflows))
	check("every byte of the world was packed", total >= st.packed_bytes - st.top_slots * 16, "%d vs %d" % [total, st.packed_bytes])
