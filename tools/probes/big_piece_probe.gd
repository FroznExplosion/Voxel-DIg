extends "res://tools/probes/probe.gd"
## Big loose pieces (Docs/Handoff-BigPieces.md), all rings on the CPU, no renderer. Headless. Each part has its
## own world:
##   - `table`: pieces of 1 m to 45 m cut out of the generated ground. One within IslandLimits must come loose as
##     one body, fit the objects pass's pool, land and be written back, the world's voxels before = after (within 2%
##     if it turned), across a compaction of the log while it falls. One past them must be SAID to hang: counted as too big, once however often it is dug at,
##     and not a voxel of the world changed;
##   - `room`: no room in the edit log for a cut piece: it is kept, a compaction is asked for, and it falls after
##     it by itself. Every voxel is still there;
##   - `cap`: a body put out by the cap (32; 1 here) while the log takes nothing: it stays, solid (a second piece
##     lands on it) and counted as waiting, is not lost, and is written once there is room;
##   - `many`: a cut that leaves more pieces (40) than one detection takes (16) and than there may be bodies (32): all fall;
##   - `drawn`: with a renderer (a pretended one) a piece leaves the world only once its grid is on the GPU: held
##     until then; looked at again when the world changed under it meanwhile; with the pool full it waits and is
##     said to; one bigger than the pool hangs and is said to; a renderer that never answers does not hold it for
##     ever; leaving the world (write_bodies) loses none.
## Times are printed, not checked: worker ms, and the main thread's worst update.
##     godot --headless --path . --script res://tools/probes/big_piece_probe.gd [-- --part=table|room|cap|many|drawn] [--piece=N (of the table)]

const SEED := 1
const RINGS := 6
const DT := 1.0 / 60.0
const TRENCH := 8  # voxels cut away around and under a piece

## Name, size (voxels) of the block cut out. Its top follows the ground.
const PIECES := [
	["1 x 2 x 1 m", Vector3i(20, 40, 20)],
	["3 x 5 x 3 m", Vector3i(60, 100, 60)],
	["5 m cube", Vector3i(100, 100, 100)],
	["8 m cube", Vector3i(160, 160, 160)],
	["10 m cube", Vector3i(200, 200, 200)],
	["6 x 30 x 6 m", Vector3i(120, 600, 120)],
	["6 x 45 x 6 m", Vector3i(120, 900, 120)],
	["14 m cube", Vector3i(280, 280, 280)],        # over 16 M voxels
	["3 x 53 x 3 m", Vector3i(60, 1060, 60)],      # over 1,024 voxels long
]

var rings: VoxelRings
var phys: VoxelPhysics
var cam := Vector3.ZERO
var spot := Vector2.ZERO  # x, z in metres
var worst_update := 0.0
var worst_of := [0.0, 0.0, 0.0]  # the rings', the collision's and the bodies' part of it, each its own worst


func _run() -> void:
	var part := ""
	var only := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--part="):
			part = a.trim_prefix("--part=")
		elif a.begins_with("--piece="):
			only = int(a.trim_prefix("--piece="))
			part = "table"
	if part in ["", "table"]:
		for i in PIECES.size():
			if only < 0 or only == i:
				await _table(PIECES[i][0], PIECES[i][1])
	if part in ["", "room"]:
		await _room()
	if part in ["", "cap"]:
		await _cap()
	if part in ["", "many"]:
		await _many()
	if part in ["", "drawn"]:
		await _drawn()


## A world around the flattest ground for something `across` metres wide, near the origin (`spot`).
func _world(across: float) -> bool:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(RINGS, SEED, 0)
	var best := INF
	for i in 31:
		for k in 31:
			var at := Vector2(i - 15, k - 15) * 8.0
			var lo := INF
			var hi := -INF
			for j in 25:
				var h := rings.terrain_height(at.x + (j % 5 - 2) / 4.0 * across, at.y + (j / 5 - 2) / 4.0 * across)
				lo = minf(lo, h)
				hi = maxf(hi, h)
			if hi - lo < best:
				best = hi - lo
				spot = at
	cam = Vector3(spot.x, rings.terrain_height(spot.x, spot.y) + 6.0, spot.y)
	note("at %s: the ground differs by %.2f m over %.0f m" % [spot, best, across])
	var t0 := Time.get_ticks_msec()
	while not rings.is_settled() and Time.get_ticks_msec() - t0 < 60000:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	phys = VoxelPhysics.new()
	phys.create(rings)
	rings.islands_enabled = true
	worst_update = 0.0
	return rings.is_settled()


func _frame() -> void:
	var t := [Time.get_ticks_usec(), 0, 0, 0]
	rings.update(cam, 8.0, 64 << 20)
	t[1] = Time.get_ticks_usec()
	phys.update(cam, false, 4.0)
	t[2] = Time.get_ticks_usec()
	phys.step_bodies(DT)
	t[3] = Time.get_ticks_usec()
	worst_update = maxf(worst_update, (t[3] - t[0]) / 1000.0)
	for i in 3:
		worst_of[i] = maxf(worst_of[i], (t[i + 1] - t[i]) / 1000.0)
	await process_frame


## Frames until `done` says so; false after `ms`.
func _until(done: Callable, ms: int) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < ms:
		await _frame()
		if done.call():
			return true
	return false


## A box of whole voxels [lo, hi).
func _vbox(lo: Vector3i, hi: Vector3i, mode: int, value: int) -> void:
	var vs := rings.get_voxel_size()
	rings.edit_box((Vector3(lo) + Vector3.ONE * 0.25) * vs, (Vector3(hi) + Vector3.ONE * 0.25) * vs, mode, value)


func _quiet() -> bool:
	return int(rings.get_frame_stats().edits_queued) == 0 and rings.are_islands_idle() and int(rings.get_island_stats().looks_pending) == 0


## Cut a block of `size` whose top is over the ground at (x, z) loose: four trenches, then the slab under it.
## Returns its box, the ground over it included.
func _cut_out(what: String, size: Vector3i, x: float, z: float) -> Array:
	var vs := rings.get_voxel_size()
	var top := -100000
	var low := 100000
	for i in 9:
		for k in 9:
			var h := int(rings.terrain_height(x + (i - 4) / 8.0 * size.x * vs, z + (k - 4) / 8.0 * size.z * vs) / vs)
			top = maxi(top, h)
			low = mini(low, h)
	var c := Vector3i(floori(x / vs), low, floori(z / vs))
	var lo := c - Vector3i(size.x / 2, size.y, size.z / 2)
	var hi := Vector3i(lo.x + size.x, top + 12, lo.z + size.z)
	var t := TRENCH
	rings.islands_enabled = false  # crumbs of the trenches' rims are not what this is about
	_vbox(Vector3i(lo.x - t, lo.y - t, lo.z - t), Vector3i(lo.x, hi.y, hi.z + t), 0, 0)
	_vbox(Vector3i(hi.x, lo.y - t, lo.z - t), Vector3i(hi.x + t, hi.y, hi.z + t), 0, 0)
	_vbox(Vector3i(lo.x, lo.y - t, lo.z - t), Vector3i(hi.x, hi.y, lo.z), 0, 0)
	_vbox(Vector3i(lo.x, lo.y - t, hi.z), Vector3i(hi.x, hi.y, hi.z + t), 0, 0)
	await _until(_quiet, 60000)
	var lim: Dictionary = rings.get_island_stats()
	if _fits(lim, rings.debug_count_solid(lo, hi), hi - lo):
		_cost(what, lo, hi, rings.debug_count_solid(lo, hi), int(lim.log_room))
	worst_update = 0.0
	worst_of = [0.0, 0.0, 0.0]
	rings.islands_enabled = true
	_vbox(Vector3i(lo.x, lo.y - t, lo.z), Vector3i(hi.x, lo.y, hi.z), 0, 0)
	return [lo, hi]


## Within the limits: `box` holds the piece and some air over it.
func _fits(lim: Dictionary, voxels: int, box: Vector3i) -> bool:
	return voxels <= int(lim.max_voxels) and maxi(box.x, maxi(box.y - 12, box.z)) <= int(lim.max_extent)


func _table(what: String, size: Vector3i) -> void:
	if not check("%s: the world settles" % what, await _world(maxf(size.x, size.z) * 0.05 + 1.0)):
		return
	var lim: Dictionary = rings.get_island_stats()
	var box: Array = await _cut_out(what, size, spot.x, spot.y)
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	var around := [lo - Vector3i(60, 60, 60), hi + Vector3i(60, 20, 60)]
	var piece := rings.debug_count_solid(lo, hi)
	var before := rings.debug_count_solid(around[0], around[1])
	var fits := _fits(lim, piece, hi - lo)
	# The body as it comes loose: on a busy machine it can land and be written back before the look for big pieces is over.
	var b: Array = []
	if fits:
		await _until(func(): return not phys.get_bodies().is_empty(), 60000)
		b = phys.get_bodies()
	else:
		await _until(_quiet, 60000)
	var st: Dictionary = rings.get_island_stats()
	note("%s: %.2f M voxels, box %s; fill %.1f ms + fetch %.1f ms (worker), the look for big pieces %.1f + %.1f ms, %d sectors (worker)" % [
			what, piece / 1e6, hi - lo, st.fill_ms - st.fetch_ms, st.fetch_ms, st.look_ms_last - st.look_fetch_ms_last, st.look_fetch_ms_last, st.look_sectors_last])
	if not fits:
		check("%s: too big, and it says so" % what, int(st.refused_size) == 1 and int(st.refused_size_voxels_max) == piece and phys.get_bodies().is_empty(),
				"%d refused, the largest %d voxels (it has %d)" % [st.refused_size, st.refused_size_voxels_max, piece])
		# Dug at again: the same piece, not another.
		_vbox(lo, lo + Vector3i(4, 4, 4), 0, 0)
		await _until(_quiet, 60000)
		st = rings.get_island_stats()
		check("%s: dug at again it is not counted again, and no other voxel changed" % what,
				int(st.refused_size) == 1 and rings.debug_count_solid(around[0], around[1]) == before - 64,
				"%d refused, %d voxels gone" % [st.refused_size, before - rings.debug_count_solid(around[0], around[1])])
		note("%s: worst main-thread update %.2f ms" % [what, worst_update])
		return
	check("%s: it comes loose as one body of its voxels" % what, b.size() == 1 and int(b[0].voxels) == piece, "%d bodies, %s of %d voxels" % [
			b.size(), b[0].voxels if b.size() > 0 else 0, piece])
	if b.is_empty():
		return
	check("%s: the objects pass has room for it" % what, int(b[0].gpu_uints) <= int(phys.get_body_stats().pool_uints), "%d uints of %d" % [
			b[0].gpu_uints, phys.get_body_stats().pool_uints])
	var start_ms: float = 0.0
	var done0 := int(rings.get_compaction_stats().done)
	rings.compact_now()
	var angle := [0.0]
	var home := await _until(func():
		var now: Array = phys.get_bodies()
		if not now.is_empty():
			# (Not get_angle: from w alone nothing under 0.04 degrees shows, half a voxel at 45 m.)
			var q: Quaternion = now[0].rotation
			angle[0] = rad_to_deg(2.0 * asin(minf(1.0, Vector3(q.x, q.y, q.z).length())))
		return now.is_empty() and _quiet(), 60000)
	await _until(func(): return int(rings.get_compaction_stats().done) > done0 and _quiet(), 60000)
	var bs: Dictionary = phys.get_body_stats()
	start_ms = bs.start_ms_last
	var after := rings.debug_count_solid(around[0], around[1])
	note("%s: %d boxes, shape %.1f ms, write-back %.1f ms (workers), %.0f ms from out of the world to falling, worst main-thread update %.2f ms (rings %.2f, collision %.2f, bodies %.2f), turned %.5f degrees" % [
			what, bs.boxes_last, bs.shape_ms_last, bs.settle_ms_last, start_ms, worst_update, worst_of[0], worst_of[1], worst_of[2], angle[0]])
	check("%s: it lands and is written back, the log compacted meanwhile" % what, home and int(bs.settled_total) == 1 and int(rings.get_compaction_stats().done) > done0, "%d settled, %d compactions" % [
			bs.settled_total, int(rings.get_compaction_stats().done) - done0])
	# It lands in its own pit, so nothing is buried: exact unless it turned. By a hair (under 0.1 degrees; the 45 m tower
	# by 0.05): a voxel here and there falls to the next one's place at its top.
	var off := absi(after - before)
	check("%s: no voxel lost" % what, off <= (0 if angle[0] < 0.0001 else (piece / 50000 if angle[0] < 0.1 else piece / 50)), "%d before, %d after, turned %.5f degrees" % [before, after, angle[0]])
	_no_trouble(what)


## One op takes it out and one writes it back, whole, and the log has room for both, square or at a slant.
func _cost(what: String, lo: Vector3i, hi: Vector3i, piece: int, room: int) -> void:
	var most := 0
	var off := 0
	var ops := 0
	var pool := 0
	var wrong := 0
	var kept := true
	for deg in [0.0, 45.0, 80.0]:
		var c: Dictionary = phys.debug_piece_cost(lo, hi, Vector3(1.0, 0.3, 0.2), deg)
		note("%s at %d degrees: out %d uints in %.1f ms, back %d uints in %.1f ms (%d of %d voxels)" % [
				what, deg, c.carve_uints, c.carve_ms, c.settle_uints, c.settle_ms, c.settle_voxels, c.voxels])
		most = maxi(most, int(c.carve_uints) + int(c.settle_uints))
		off = maxi(off, absi(int(c.settle_voxels) - piece) - (0 if deg == 0.0 else piece / 50))
		ops = maxi(ops, int(c.ops))
		pool = int(c.pool_uints)
		wrong += int(c.grid_wrong)
		kept = kept and bool(c.save_same)
	check("%s: one op each way, every voxel in it, and room for them" % what, ops == 1 and off <= 0 and most <= room, "%.1f MB of %.1f" % [most * 4 / 1e6, room * 4 / 1e6])
	check("%s: saved while it falls and read back it is the same piece" % what, kept)
	var has := int(phys.get_body_stats().pool_uints)
	check("%s: its grid holds the world's voxels, and the objects pass has room for it" % what, wrong == 0 and pool <= has, "%d voxels wrong, %.2f MB of %.1f" % [wrong, pool * 4 / 1e6, has * 4 / 1e6])


## Nothing refused, nothing lost.
func _no_trouble(what: String) -> void:
	var st: Dictionary = rings.get_island_stats()
	var bs: Dictionary = phys.get_body_stats()
	check("%s: nothing refused or lost" % what, int(st.refused_size) + int(st.refused_count) + int(st.refused_room) + int(st.refused_pool) + int(bs.refused_write) + int(bs.lost_total) == 0,
			"size %d, count %d, room %d, write %d, lost %d" % [st.refused_size, st.refused_count, st.refused_room, bs.refused_write, bs.lost_total])


## A pillar of `value` standing on the ground at (x, z), `n` voxels wide and `h` high. Returns its foot.
func _pillar(x: float, z: float, n: int, h: int, value: int) -> Vector3i:
	var vs := rings.get_voxel_size()
	var v := Vector3i(floori(x / vs), floori(rings.terrain_height(x, z) / vs), floori(z / vs))
	_vbox(v - Vector3i(n / 2, 30, n / 2), v + Vector3i(n - n / 2, h, n - n / 2), 1, value)
	return v


func _room() -> void:
	if not check("room: the world settles", await _world(12.0)):
		return
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	phys.write_back = false  # only what the cuts need
	var a := _pillar(spot.x - 4.0, spot.y, 20, 90, rock)
	var b := _pillar(spot.x + 4.0, spot.y, 20, 90, rock)
	await _until(_quiet, 20000)
	_vbox(a + Vector3i(-12, 26, -12), a + Vector3i(12, 30, 12), 0, 0)
	await _until(func(): return _quiet() and phys.get_bodies().size() == 1, 20000)
	check("room: the first piece falls", phys.get_bodies().size() == 1, "%d bodies" % phys.get_bodies().size())
	# Room for one of them: the other is as big, give or take a brick's layer (it stands on other ground).
	rings.set_log_room(int(rings.get_island_stats().piece_uints) * 3 / 2)
	var done0 := int(rings.get_compaction_stats().done)
	_vbox(b + Vector3i(-12, 26, -12), b + Vector3i(12, 30, 12), 0, 0)
	var said := await _until(func(): return int(rings.get_island_stats().refused_room) == 1, 20000)
	check("room: the second has no room, and it says so", said, str(rings.get_island_stats().refused_room))
	var fell := await _until(func(): return phys.get_bodies().size() == 2, 30000)
	await _until(_quiet, 20000)
	var st: Dictionary = rings.get_island_stats()
	check("room: it is kept, the log is compacted for it, and it falls by itself", fell and int(rings.get_compaction_stats().done) > done0 and
			int(st.refused_room_waiting) == 0, "%d bodies, %d compactions, %d waiting" % [phys.get_bodies().size(), int(rings.get_compaction_stats().done) - done0, st.refused_room_waiting])
	var n := 0
	for p in phys.get_bodies():
		n += int(p.voxels)
	check("room: refused once, both pieces whole", int(st.refused_room) == 1 and int(st.refused_room_never) == 0 and n == 2 * 20 * 20 * 60, "%d voxels in the bodies" % n)
	# Bigger than all the room there is: it never fits. It hangs and is counted, without a compaction a frame.
	rings.set_log_room(100)
	var c := _pillar(spot.x, spot.y - 4.0, 20, 90, rock)
	await _until(_quiet, 20000)
	done0 = int(rings.get_compaction_stats().done)
	_vbox(c + Vector3i(-12, 26, -12), c + Vector3i(12, 30, 12), 0, 0)
	await _until(func(): return int(rings.get_island_stats().refused_room_never) == 1, 20000)
	for i in 120:
		await _frame()
	st = rings.get_island_stats()
	check("room: one that can never fit is counted and asks for nothing", int(st.refused_room_never) == 1 and int(st.refused_room_waiting) == 0 and
			int(rings.get_compaction_stats().done) == done0, "%d never, %d waiting, %d compactions" % [st.refused_room_never, st.refused_room_waiting, int(rings.get_compaction_stats().done) - done0])


func _many() -> void:
	if not check("many: the world settles", await _world(16.0)):
		return
	# A plate on one post, 40 blocks standing apart on it; the plate goes, all in one cut.
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var foot := _pillar(spot.x, spot.y, 8, 60, rock)
	var p := foot + Vector3i(0, 60, 0)
	_vbox(p + Vector3i(-100, 0, -64), p + Vector3i(100, 2, 64), 1, rock)
	for i in 40:
		var at := p + Vector3i((i % 8) * 24 - 96, 2, (i / 8) * 24 - 60)
		_vbox(at, at + Vector3i(10, 10, 10), 1, rock)
	await _until(_quiet, 20000)
	var around := [foot + Vector3i(-160, -100, -130), foot + Vector3i(160, 100, 130)]
	var before := rings.debug_count_solid(around[0], around[1]) - 200 * 2 * 128
	_vbox(p + Vector3i(-100, 0, -64), p + Vector3i(100, 2, 64), 0, 0)
	var most := [0]
	var home := await _until(func():
		most[0] = maxi(most[0], phys.get_bodies().size())
		return int(phys.get_body_stats().added_total) >= 40 and phys.get_bodies().is_empty() and _quiet(), 50000)
	var st: Dictionary = rings.get_island_stats()
	var bs: Dictionary = phys.get_body_stats()
	check("many: a cut into 40 pieces: all fall and are written back, none put out by the cap", home and int(bs.added_total) == 40 and int(bs.settled_total) == 40 and int(bs.evicted_total) == 0 and int(st.refused_count) == 0,
			"%d fell, at most %d at once, %d settled, %d put out, %d cuts given up" % [bs.added_total, most[0], bs.settled_total, bs.evicted_total, st.refused_count])
	var left := rings.debug_count_solid(p + Vector3i(-100, 1, -64), p + Vector3i(100, 13, 64))
	var after := rings.debug_count_solid(around[0], around[1])
	# They tumble: each is written into the ground, or another, by up to a layer of its voxels.
	check("many: none left in the air, no voxel lost (within a layer of each)", left == 0 and absi(after - before) <= 40 * 100, "%d left, %d before, %d after" % [left, before, after])


func _cap() -> void:
	if not check("cap: the world settles", await _world(8.0)):
		return
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	var wide := _pillar(spot.x, spot.y, 40, 40, rock)
	await _until(_quiet, 20000)
	var region := [wide - Vector3i(150, 60, 150), wide + Vector3i(150, 220, 150)]
	# A slab first; it settles on its stump and the log takes nothing more: it cannot be written.
	_vbox(wide + Vector3i(-22, 20, -22), wide + Vector3i(22, 22, 22), 0, 0)
	await _until(func(): return phys.get_bodies().size() == 1, 20000)
	rings.set_log_room(0)
	var said := await _until(func(): return int(phys.get_body_stats().refused_write_waiting) == 1, 20000)
	check("cap: a body the log has no room for waits, and it says so", said and phys.get_bodies().size() == 1, "%d waiting" % phys.get_body_stats().refused_write_waiting)
	# A second piece over it, and room for one body only: the first is put out.
	phys.set_max_bodies(1)
	var post := wide + Vector3i(60, 0, 0)
	_vbox(post + Vector3i(-3, -30, -3), post + Vector3i(3, 80, 3), 1, rock)
	_vbox(post + Vector3i(-54, 74, -3), post + Vector3i(3, 80, 3), 1, rock)  # an arm to over the slab
	_vbox(wide + Vector3i(-6, 60, -6), wide + Vector3i(6, 80, 6), 1, rock)   # the block at its end
	await _until(_quiet, 20000)
	var before := rings.debug_count_solid(region[0], region[1])
	for p in phys.get_bodies():
		before += int(p.voxels)
	# Room for this cut alone (12 bricks of 134 uints at most; the slab takes over 1,900): in an empty log, or the
	# slab would have a compaction made for it.
	var done0 := int(rings.get_compaction_stats().done)
	rings.compact_now()
	await _until(func(): return int(rings.get_compaction_stats().done) > done0 and _quiet(), 20000)
	rings.set_log_room(1700)
	_vbox(wide + Vector3i(6, 60, -6), wide + Vector3i(10, 80, 6), 0, 0)  # the arm, beside the block (4 x 6 x 6 voxels)
	before -= 4 * 6 * 6
	await _until(func(): return int(phys.get_body_stats().added_total) >= 2, 20000)
	rings.set_log_room(0)
	for i in 600:
		await _frame()
	var bodies: Array = phys.get_bodies()
	var bs: Dictionary = phys.get_body_stats()
	var y := []
	for p in bodies:
		y.append(int((p.position.y - wide.y * rings.get_voxel_size()) / rings.get_voxel_size()))
	y.sort()
	check("cap: over the cap it stays, nothing lost", bodies.size() >= 2 and int(bs.lost_total) == 0 and int(bs.evicted_total) == 0,
			"%d bodies (%d live), %d lost, %d waiting" % [bodies.size(), bs.live, bs.lost_total, bs.refused_write_waiting])
	check("cap: put out of the cap it is still solid: the second rests on it", y.size() >= 2 and y[-1] >= 36, "their lowest corners %s voxels over the ground (the slab is 18 high on a stump of 20)" % [y])
	rings.set_log_room(1 << 30)
	var home := await _until(func(): return phys.get_bodies().is_empty() and _quiet(), 30000)
	bs = phys.get_body_stats()
	var after := rings.debug_count_solid(region[0], region[1])
	check("cap: with room again all are written back", home and int(bs.lost_total) == 0 and int(bs.refused_write_waiting) == 0,
			"%d bodies left, %d evicted, %d settled" % [phys.get_bodies().size(), bs.evicted_total, bs.settled_total])
	check("cap: no voxel lost (within 2% of the pieces')", absi(after - before) <= (40 * 40 * 18 + 12 * 12 * 20) / 50, "%d before, %d after" % [before, after])


const UNSENT := 0
const NO_ROOM := 1
const DRAWABLE := 2
const TOP := 20 * 20 * 60  # voxels of a _pillar(20, 90) cut through from 26 to 30


func _drawn() -> void:
	if not check("drawn: the world settles", await _world(16.0)):
		return
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	phys.write_back = false
	var feet := []
	for i in 6:
		feet.append(_pillar(spot.x + (i % 3 - 1) * 4.0, spot.y + (i / 3) * 4.0 - 2.0, 20, 90, rock))
	await _until(_quiet, 20000)
	var cut := func(f: Vector3i) -> void: _vbox(f + Vector3i(-12, 26, -12), f + Vector3i(12, 30, 12), 0, 0)
	var left := func(f: Vector3i) -> int: return rings.debug_count_solid(f + Vector3i(-10, 30, -10), f + Vector3i(10, 90, 10))
	var offered := func() -> bool: return phys.get_offered_count() > 0
	var bodies := func() -> int: return phys.get_bodies().size()
	var voxels := func() -> int:
		var n := 0
		for p in phys.get_bodies():
			n += int(p.voxels)
		return n

	# Held while it is sent.
	phys.debug_fake_gpu(UNSENT)
	cut.call(feet[0])
	await _until(offered, 20000)
	for i in 60:
		await _frame()
	check("drawn: while its grid is on its way a piece stays in the world", bodies.call() == 0 and left.call(feet[0]) == TOP and not rings.are_islands_idle(),
			"%d bodies, %d of %d voxels in the world" % [bodies.call(), left.call(feet[0]), TOP])
	phys.debug_fake_gpu(DRAWABLE)
	await _until(_quiet, 20000)
	check("drawn: once it is there it falls, whole", bodies.call() == 1 and voxels.call() == TOP and left.call(feet[0]) == 0,
			"%d bodies of %d voxels, %d left" % [bodies.call(), voxels.call(), left.call(feet[0])])

	# Dug at while it waits: what falls is what is there now.
	phys.debug_fake_gpu(UNSENT)
	cut.call(feet[1])
	await _until(offered, 20000)
	_vbox(feet[1] + Vector3i(-10, 86, -10), feet[1] + Vector3i(-6, 90, -6), 0, 0)
	for i in 30:
		await _frame()
	var held: bool = bodies.call() == 1
	phys.debug_fake_gpu(DRAWABLE)
	await _until(_quiet, 20000)
	check("drawn: dug at while it waits, it falls once and as it is now", held and bodies.call() == 2 and voxels.call() == 2 * TOP - 64 and left.call(feet[1]) == 0,
			"%d bodies of %d voxels (%d), %d left" % [bodies.call(), voxels.call(), 2 * TOP - 64, left.call(feet[1])])

	# The pool full.
	phys.debug_fake_gpu(NO_ROOM)
	cut.call(feet[2])
	await _until(func(): return int(rings.get_island_stats().refused_pool_waiting) == 1, 20000)
	_vbox(feet[2] + Vector3i(-10, 86, -10), feet[2] + Vector3i(-6, 90, -6), 0, 0)
	for i in 200:  # longer than a silent renderer is waited for
		await _frame()
	var st: Dictionary = rings.get_island_stats()
	check("drawn: with the pool full it waits in the world, counted once, and nothing waits for it", bodies.call() == 2 and left.call(feet[2]) == TOP - 64 and
			int(st.refused_pool) == 1 and int(st.refused_pool_never) == 0 and int(st.refused_pool_waiting) >= 1 and rings.are_islands_idle(),
			"%d bodies, %d voxels in the world, %d counted, %d waiting" % [bodies.call(), left.call(feet[2]), st.refused_pool, st.refused_pool_waiting])
	phys.debug_fake_gpu(DRAWABLE)
	await _until(func(): return bodies.call() == 3 and _quiet(), 20000)
	for i in 30:
		await _frame()
	st = rings.get_island_stats()
	check("drawn: with room again it falls by itself, once", bodies.call() == 3 and voxels.call() == 3 * TOP - 128 and left.call(feet[2]) == 0 and
			int(st.refused_pool) == 1 and int(st.refused_pool_waiting) == 0, "%d bodies of %d voxels (%d), %d left, %d waiting" % [
			bodies.call(), voxels.call(), 3 * TOP - 128, left.call(feet[2]), st.refused_pool_waiting])

	# Bigger than the pool.
	rings.set_pool_room(100)
	cut.call(feet[3])
	await _until(func(): return int(rings.get_island_stats().refused_pool_never) == 1, 20000)
	_vbox(feet[3] + Vector3i(-10, 86, -10), feet[3] + Vector3i(-6, 90, -6), 0, 0)
	await _until(_quiet, 20000)
	st = rings.get_island_stats()
	check("drawn: one bigger than the pool hangs, counted once", bodies.call() == 3 and left.call(feet[3]) == TOP - 64 and int(st.refused_pool_never) == 1 and
			int(st.refused_pool) == 2 and int(st.refused_pool_waiting) == 0, "%d never, %d in all, %d waiting" % [st.refused_pool_never, st.refused_pool, st.refused_pool_waiting])
	rings.set_pool_room(1 << 30)

	# A renderer that does not answer.
	phys.debug_fake_gpu(UNSENT)
	cut.call(feet[4])
	await _until(offered, 20000)
	var frames := 0
	while bodies.call() == 3 and frames < 400:
		await _frame()
		frames += 1
	check("drawn: a renderer that never answers holds it 2 s, not for ever", bodies.call() == 4 and frames > 100 and frames < 140, "%d updates" % frames)

	# The world is left while one waits.
	await _until(_quiet, 20000)
	cut.call(feet[5])
	await _until(offered, 20000)
	var around := [feet[1] - Vector3i(260, 60, 160), feet[1] + Vector3i(260, 160, 240)]
	var before: int = rings.debug_count_solid(around[0], around[1]) + voxels.call()
	phys.write_bodies()
	await _until(_quiet, 20000)
	var after := rings.debug_count_solid(around[0], around[1])
	var bs: Dictionary = phys.get_body_stats()
	check("drawn: leaving the world while one waits loses none (within 2% of the pieces')", bodies.call() == 0 and int(bs.lost_total) == 0 and absi(after - before) <= 5 * TOP / 50,
			"%d before, %d after, %d lost" % [before, after, bs.lost_total])
	phys.debug_fake_gpu(-1)
