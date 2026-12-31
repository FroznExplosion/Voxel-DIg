extends "res://tools/probes/probe.gd"
## Water on the real ground (Docs/WaterPlan.md step 2): VoxelWater attached to the rings' simulation
## region, ticked by `frame` on its worker as the game does, edits waking it. All rings on the CPU,
## headless.
##   - water poured over a pit dug in the generated terrain falls into it and fills it level on the
##     carved floor (the ground is the region's, edits included);
##   - volume is conserved to the unit while it does;
##   - an edit filling ground into the water deletes that water (counted), through the op's wake;
##   - an edit carving a hole under it lets the water drain into the hole;
##   - uploads: the tiles with water are packed for the renderer; a calm pit uploads nothing more;
##   - far water (section 13): with the camera 150 m away the pit's tile is a far summary, near again
##     when it comes back; calm, nothing more is sent;
##   - swimming (step 3): in a 2 m pool the player floats chest deep, moves slower, swims up;
##   - bodies in water (section 14): a rock arm cut loose over the pool sinks slower than it falls and
##     rests on the floor; the same arm at 500 kg/m^3 floats, the surface between its bottom and top;
##   - the main thread's part of `frame` is small.
##     godot --headless --path . --script res://tools/probes/water_ring_probe.gd

const RINGS := 4
const SEED := 7
const SIM := 40

var rings: VoxelRings
var water: VoxelWater
var cam := Vector3.ZERO
var frame_ms := PackedFloat64Array()


func _frames(n: int, cond := Callable()) -> int:
	for i in n:
		rings.update(cam, 8.0, 64 << 20)
		frame_ms.append(water.frame(cam, 256 << 10))
		await process_frame
		if cond.is_valid() and cond.call():
			return i + 1
	return -1


## Units made (over 0) or lost: 0 when every unit is accounted for.
func _volume_off() -> int:
	var s: Dictionary = water.get_stats()
	return water.count_finite() + int(s.units_dried) + int(s.units_displaced) + int(s.units_absorbed) + int(s.units_scooped) - int(s.units_added) - int(s.units_sprung) - int(s.units_cut_off)


func _volume_ok() -> bool:
	return bool(water.get_stats().busy) or _volume_off() == 0


## Spans in the footprint (metres) as dictionaries; waits for the worker to be idle.
func _spans(lo: Vector3, hi: Vector3) -> Array:
	while not water.poll():
		OS.delay_usec(100)
	var a := water.spans_in(floori(lo.x / 0.05), floori(lo.z / 0.05), ceili(hi.x / 0.05), ceili(hi.z / 0.05))
	var out := []
	for k in range(0, a.size(), 6):
		out.append({cx = a[k], cz = a[k + 1], bottom = a[k + 2], depth = a[k + 3], kind = a[k + 4]})
	return out


## Swimming (step 3): a pool 3.2 m square and 2 m deep dug beside the pit; the player (VoxelPhysics on
## the same rings, the water attached) is put on its floor and floats up chest deep, moves slower than
## on land, and swims up with jump held.
func _swim(rock: int) -> void:
	var q := Vector3(32.0, 0.0, 19.2)
	var h := rings.terrain_height(q.x + 1.6, q.z + 1.6)
	var fy := floorf((h - 3.0) / 0.05) * 0.05
	# A rock basin 0.5 m thick up to 3 m over the floor: the ground here slopes, its rim alone may be low.
	rings.edit_box(Vector3(q.x - 0.5, fy - 1.0, q.z - 0.5), Vector3(q.x + 3.7, fy + 3.0, q.z + 3.7), 1, rock)
	rings.edit_box(Vector3(q.x, fy, q.z), Vector3(q.x + 3.2, maxf(h, fy + 3.0) + 4.0, q.z + 3.2), 0, 0)
	await _frames(30)
	while not water.poll():
		OS.delay_usec(100)
	var added := water.add_finite(Vector3i(roundi(q.x / 0.05), roundi(fy / 0.05), roundi(q.z / 0.05)), Vector3i(64, 40, 64))
	await _frames(3000, func() -> bool:
		var s: Dictionary = water.get_stats()
		return not s.busy and int(s.active) == 0)
	var ps := _spans(q, q + Vector3(3.2, 0, 3.2))
	var pt0 := 1 << 30
	var pt1 := -(1 << 30)
	var pb := 1 << 30
	for s in ps:
		pt0 = mini(pt0, s.bottom + s.depth)
		pt1 = maxi(pt1, s.bottom + s.depth)
		pb = mini(pb, s.bottom)
	note("pool: %d columns, bottom voxel %d, top %d..%d (floor asked %d)" % [ps.size(), pb, pt0, pt1, roundi(fy / 0.05)])
	var phys := VoxelPhysics.new()
	phys.create(rings)
	phys.set_water(water)
	var mid := Vector3(q.x + 1.6, fy + 0.1, q.z + 1.6)
	phys.player_set_position(mid)
	var waited := 0
	while not phys.player_step(1.0 / 60.0, Vector3.ZERO, false) and waited < 600:
		await _pframe(phys)
		waited += 1
	var surface := fy + 2.0
	for i in 240:
		await _pframe(phys)
		phys.player_step(1.0 / 60.0, Vector3.ZERO, false)
	var feet := phys.get_player_position().y
	var sub := phys.get_player_submerged()
	var vy := phys.get_player_velocity().y
	note("pool %d units, surface %.2f m; after 4 s: feet %.2f m (%.2f under the surface), %.0f%% under, vy %.2f" % [
			added, surface, feet, surface - feet, sub * 100.0, vy])
	check("in deep water the player floats up and rests chest deep", sub > 0.5 and sub < 0.75 and absf(vy) < 0.3 and feet > fy + 0.3,
			"%.0f%% under, feet %.2f m over the floor, vy %.2f" % [sub * 100.0, feet - fy, vy])
	var top_speed := 0.0
	for i in 24:
		await _pframe(phys)
		phys.player_step(1.0 / 60.0, Vector3(4.5, 0, 0), false)
		var v := phys.get_player_velocity()
		top_speed = maxf(top_speed, Vector2(v.x, v.z).length())
	check("swimming is slower than walking (4.5 m/s asked)", top_speed > 1.0 and top_speed < 3.6, "%.2f m/s" % top_speed)
	var rest := phys.get_player_position().y
	var high := rest
	for i in 30:
		await _pframe(phys)
		phys.player_step(1.0 / 60.0, Vector3.ZERO, true)
		high = maxf(high, phys.get_player_position().y)
	check("jump held swims up", high > rest + 0.15, "%.2f m up" % (high - rest))
	await _bodies(phys, rock, q, fy)
	await _current(phys, rock)


## The lowest and highest y of a body's box (corners rotated): Vector2(low, high).
func _span_y(b: Dictionary) -> Vector2:
	var size: Vector3 = Vector3(b.size) * 0.05
	var rot: Quaternion = b.rotation
	var lo := INF
	var hi := -INF
	for k in 8:
		var c := Vector3(size.x if k & 1 else 0.0, size.y if k & 2 else 0.0, size.z if k & 4 else 0.0)
		var y: float = (b.position + rot * c).y
		lo = minf(lo, y)
		hi = maxf(hi, y)
	return Vector2(lo, hi)


var _bframes := 0
var water_every := 1  ## frames a tick of the water (the game: 6), or a stream fills its pit in a second


func _bframe(phys: VoxelPhysics, focus: Vector3) -> void:
	rings.update(cam, 8.0, 64 << 20)
	phys.update(focus, false, 4.0)
	phys.step_bodies(1.0 / 60.0)
	_bframes += 1
	if _bframes % water_every == 0:
		frame_ms.append(water.frame(cam, 256 << 10))
	await process_frame


## Section 14: an arm of rock cut loose over the pool falls in. Rock (2,000 kg/m^3) sinks, slowed, and
## rests on the floor; the same arm at 500 kg/m^3 floats, the surface between its bottom and top.
func _drop_arm(phys: VoxelPhysics, rock: int, q: Vector3, fy: float, z0: float, density: float, arm := -1) -> Dictionary:
	phys.set_body_density(density)
	var focus := Vector3(q.x + 1.6, fy + 2.0, q.z + 1.6)
	# A pillar from the floor at the pool's -x side, and an arm over the water 1 m above the surface.
	rings.edit_box(Vector3(q.x + 0.3, fy, q.z + z0), Vector3(q.x + 0.7, fy + 3.4, q.z + z0 + 0.4), 1, rock)
	rings.edit_box(Vector3(q.x + 0.7, fy + 3.0, q.z + z0), Vector3(q.x + 2.3, fy + 3.4, q.z + z0 + 0.4), 1, rock if arm < 0 else arm)
	for i in 40:
		await _bframe(phys, focus)
	var before := phys.get_bodies().size()
	rings.edit_box(Vector3(q.x + 0.7, fy + 2.9, q.z + z0 - 0.1), Vector3(q.x + 0.9, fy + 3.5, q.z + z0 + 0.5), 0, 0)
	var track := []  # [frame, low y]
	var id := -1
	var wet_max := 0
	for f in 900:  # 15 s
		await _bframe(phys, focus)
		wet_max = maxi(wet_max, int(phys.get_body_stats().get("in_water", 0)))
		var bs: Array = phys.get_bodies()
		if id < 0 and bs.size() > before:
			for b in bs:
				id = maxi(id, int(b.id))  # the newest
		for b in bs:
			if b.id == id:
				var yy := _span_y(b)
				track.append([f, yy.x, yy.y])
	return {track = track, wet = wet_max}


func _bodies(phys: VoxelPhysics, rock: int, q: Vector3, fy: float) -> void:
	rings.islands_enabled = true
	phys.write_back = false
	var surface := fy + 2.0
	var r := await _drop_arm(phys, rock, q, fy, 1.4, 2000.0)
	var tr: Array = r.track
	if not check("a rock arm cut loose over the pool becomes a body and falls in", tr.size() > 60 and int(r.wet) >= 1,
			"%d frames tracked, %d bodies in water" % [tr.size(), r.wet]):
		return
	# Through the water: from its bottom touching the surface to resting, against free fall's 2 m in 0.64 s.
	var t_in := -1
	var t_floor := -1
	for e in tr:
		if t_in < 0 and e[1] < surface:
			t_in = e[0]
		if t_in >= 0 and t_floor < 0 and e[1] < fy + 0.15:
			t_floor = e[0]
	var last: Array = tr[-1]
	note("rock arm: in the water at frame %d, on the floor at %d (%.2f s through 2 m of water); rests %.2f..%.2f m (floor %.2f, surface %.2f)" % [
			t_in, t_floor, (t_floor - t_in) / 60.0, last[1], last[2], fy, surface])
	# It enters at 4.4 m/s (a 1 m drop): falling freely it would cross 2 m in 0.33 s (6.1 m/s on average).
	# Half its weight borne and the drag of a slab falling flat (terminal ~2.8 m/s, reached over ~1.6 m):
	# well under free fall, under 4.5 m/s on average.
	var secs := (t_floor - t_in) / 60.0
	check("rock sinks through the water slowed by it (under 4.5 m/s; free fall 6.1), and rests on the floor",
			t_in >= 0 and t_floor > t_in and 2.0 / secs < 4.5 and absf(last[1] - fy) < 0.2,
			"%.2f s through 2 m (%.2f m/s), lowest %.2f m over the floor" % [secs, 2.0 / secs, last[1] - fy])
	# Section 16: it splashed: drawn, and the water under it pushed out to a ring (the pool's water moved,
	# its volume kept to the unit).
	while not water.poll():
		OS.delay_usec(100)
	var ws: Dictionary = water.get_stats()
	var bsplash := int(phys.get_body_stats().get("splashes_total", 0))
	note("splash: %d from bodies, %d drawn, %d in the water (%d units moved)" % [bsplash, ws.splashes, ws.splashes_sim, ws.units_splashed])
	check("the rock splashes as it goes in: drawn, and water pushed out from under it (volume kept)",
			bsplash >= 1 and int(ws.splashes) >= 1 and int(ws.splashes_sim) >= 1 and int(ws.units_splashed) > 0 and _volume_ok(),
			"%d body splashes, %d drawn, %d moved water (%d units), volume error %d" % [bsplash, ws.splashes, ws.splashes_sim, ws.units_splashed, _volume_off()])
	r = await _drop_arm(phys, rock, q, fy, 0.4, 500.0)
	tr = r.track
	phys.set_body_density(0.0)
	if tr.size() < 120:
		check("a light arm (500 kg/m^3) floats", false, "%d frames tracked" % tr.size())
		return
	last = tr[-1]
	var early: Array = tr[tr.size() - 61]
	note("light arm: rests %.2f..%.2f m (surface %.2f), a second before %.2f..%.2f" % [last[1], last[2], surface, early[1], early[2]])
	check("a light arm (500 kg/m^3) floats: the surface between its bottom and top, at rest",
			last[1] < surface and last[2] > surface and last[1] > fy + 0.3 and absf(last[1] - early[1]) < 0.05,
			"bottom %.2f, top %.2f, surface %.2f; moved %.3f m in the last second" % [last[1], last[2], surface, absf(last[1] - early[1])])
	# Section 20: by material (the default): an arm of snow (450 kg/m^3) floats.
	var snow := VoxelRings.make_value(Color(0.94, 0.95, 0.97), 8)
	r = await _drop_arm(phys, rock, q, fy, 2.4, 0.0, snow)
	tr = r.track
	if tr.size() < 120:
		check("an arm of snow floats (density by material)", false, "%d frames tracked" % tr.size())
		return
	last = tr[-1]
	note("snow arm: rests %.2f..%.2f m (surface %.2f)" % [last[1], last[2], surface])
	check("an arm of snow floats (density by material, 450 kg/m^3): the surface between its bottom and top",
			last[1] < surface and last[2] > surface and last[1] > fy + 0.3,
			"bottom %.2f, top %.2f, surface %.2f" % [last[1], last[2], surface])


## Section 16: a current carries what floats. A spring at the head of a rock channel 1.6 m long runs
## to a drop at its end, a pit it takes longer than this to fill; a light plank (500 kg/m^3)
## cut loose over it falls in and drifts down the stream.
func _current(phys: VoxelPhysics, rock: int) -> void:
	var s := Vector3(25.6, 0.0, 25.6)
	var h := rings.terrain_height(s.x + 0.8, s.z + 0.4)
	var fy := floorf((h - 1.0) / 0.05) * 0.05
	var top := maxf(h, fy + 1.0) + 4.0
	rings.edit_box(Vector3(s.x - 0.5, fy - 3.5, s.z - 0.5), Vector3(s.x + 4.5, fy + 1.0, s.z + 1.3), 1, rock)
	rings.edit_box(Vector3(s.x, fy, s.z), Vector3(s.x + 1.6, top, s.z + 0.8), 0, 0)
	rings.edit_box(Vector3(s.x + 1.6, fy - 3.0, s.z), Vector3(s.x + 4.0, top, s.z + 0.8), 0, 0)
	# The plank, against the channel's -z wall, 0.5 m over its floor.
	rings.edit_box(Vector3(s.x + 0.3, fy + 0.5, s.z), Vector3(s.x + 0.8, fy + 0.6, s.z + 0.3), 1, rock)
	var focus := Vector3(s.x + 0.8, fy + 0.5, s.z + 0.4)
	for i in 40:
		await _bframe(phys, focus)
	while not water.poll():
		OS.delay_usec(100)
	# A spring at the head of each of the channel's first three columns (fed water runs straight to the
	# drop; the fourth column holds a voxel of the wall as the edit rounds it).
	var ok := true
	for k in 3:
		ok = water.add_source(roundi((s.x + 0.1) / 0.05), roundi((s.z + 0.1 + 0.2 * k) / 0.05), roundi(fy / 0.05) + 4) and ok
	water_every = 6
	for i in 300:  # 5 s: the stream runs to the drop
		await _bframe(phys, focus)
	while not water.poll():
		OS.delay_usec(100)
	var mo := water.debug_motion(Vector2i(floori((s.x + 0.9) / 0.2), floori((s.z + 0.4) / 0.2)))
	var vx := (((mo >> 20) & 63) - (64 if ((mo >> 25) & 1) == 1 else 0)) * 0.25
	note("stream: spring %s; surface velocity x at its middle %.2f m/s" % [ok, vx])
	phys.set_body_density(500.0)
	var before := phys.get_bodies().size()
	rings.edit_box(Vector3(s.x + 0.25, fy + 0.45, s.z - 0.05), Vector3(s.x + 0.85, fy + 0.65, s.z + 0.05), 0, 0)
	var id := -1
	var x0 := INF
	var x1 := INF
	var wet := 0
	for f in 480:  # 8 s
		await _bframe(phys, focus)
		wet = maxi(wet, int(phys.get_body_stats().get("in_water", 0)))
		var bs: Array = phys.get_bodies()
		if id < 0 and bs.size() > before:
			for b in bs:
				id = maxi(id, int(b.id))
		for b in bs:
			if b.id == id:
				var c: Vector3 = b.position + b.rotation * (Vector3(b.size) * 0.025)
				if x0 == INF:
					x0 = c.x
				x1 = c.x
	phys.set_body_density(0.0)
	water_every = 1
	note("plank: centre x %.2f -> %.2f m (%.2f m down the stream), in water %d" % [x0, x1, x1 - x0, wet])
	check("a current carries a floating plank down the stream (over 0.5 m)",
			ok and wet >= 1 and x0 != INF and x1 - x0 > 0.5,
			"moved %.2f m, in water %d" % [x1 - x0, wet])


func _pframe(phys: VoxelPhysics) -> void:
	rings.update(cam, 8.0, 64 << 20)
	phys.update(phys.get_player_position(), true, 2.0)
	frame_ms.append(water.frame(cam, 256 << 10))
	await process_frame


func _run() -> void:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.sim_sectors = SIM
	rings.create(RINGS, SEED, 0)
	cam = Vector3(20.0, 0.0, 15.0)
	cam.y = rings.terrain_height(cam.x, cam.z) + 2.0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 180000:
		rings.update(cam, 8.0, 64 << 20)
		if rings.is_settled() and bool(rings.get_sim_stats().ready):
			break
		await process_frame
	if not check("the rings and the region build", bool(rings.get_sim_stats().ready)):
		return
	water = VoxelWater.new()
	water.attach_rings(rings)
	water.set_tick_interval_ms(0.0)  # a tick every frame: the probe runs faster than real time

	# A pit 3.2 x 3.2 m, 1.5 m deep, on a solid slab (no cave under it), 6 m from the camera.
	var rock := VoxelRings.make_value(Color(0.5, 0.48, 0.45), 3)
	var p := Vector3(25.6, 0.0, 19.2)  # sector-aligned corner (64 voxels = 3.2 m)
	var h := rings.terrain_height(p.x + 1.6, p.z + 1.6)
	var floor_y := floorf((h - 1.5) / 0.05) * 0.05
	# Its walls rock too, 1.5 m high: the ground slopes, and on its low side the pit was only 25 cm
	# deep (the pour's slosh left a puddle over the rim or not, by the last bits of the floats).
	rings.edit_box(Vector3(p.x - 0.5, floor_y - 1.0, p.z - 0.5), Vector3(p.x + 3.7, floor_y + 1.5, p.z + 3.7), 1, rock)
	rings.edit_box(Vector3(p.x, floor_y, p.z), Vector3(p.x + 3.2, h + 4.0, p.z + 3.2), 0, 0)
	await _frames(30)
	note("pit at %s, floor %.2f m (voxel %d), surface %.2f m" % [p, floor_y, roundi(floor_y / 0.05), h])

	# 1 m^3 poured 0.5 m above the pit's middle.
	while not water.poll():  # (a pour during a tick is only queued: it says -1)
		OS.delay_usec(100)
	var added := water.pour_box(Vector3(p.x + 1.1, h + 0.5, p.z + 1.1), Vector3(p.x + 2.1, h + 1.5, p.z + 2.1))
	var vol_ok := true
	var calm := await _frames(3000, func() -> bool:
		vol_ok = vol_ok and _volume_ok()
		var s: Dictionary = water.get_stats()
		return not s.busy and int(s.ticks) > 20 and int(s.active) == 0)
	var sp := _spans(p - Vector3(1, 0, 1), p + Vector3(4.2, 0, 4.2))
	var fv := roundi(floor_y / 0.05)
	var on_floor := sp.size() > 0
	var tmin := 1 << 30
	var tmax := -(1 << 30)
	for s in sp:
		on_floor = on_floor and s.bottom == fv
		tmin = mini(tmin, s.bottom + s.depth)
		tmax = maxi(tmax, s.bottom + s.depth)
	var st: Dictionary = water.get_stats()
	note("%d units (%.2f m^3) poured; calm after %d frames; %d columns, top %d..%d; %d ops woken" % [
			added, added * water.get_unit_m3(), calm, sp.size(), tmin, tmax, st.ops_woken])
	check("water poured over a pit falls in and fills it level on the carved floor",
			added > 0 and calm > 0 and on_floor and tmax - tmin <= 1 and sp.size() == 256,
			"%d columns, all on voxel %d: %s, top %d..%d" % [sp.size(), fv, on_floor, tmin, tmax])
	check("volume conserved to the unit every frame", vol_ok and _volume_ok())

	# Uploads: the pit's tile is packed; once calm nothing more is.
	# (The tick that calmed it is packed in the frames after: those are let through first.)
	await _frames(5)
	var up: Dictionary = water.debug_take_uploads()
	await _frames(20)
	var up2: Dictionary = water.debug_take_uploads()
	check("the tiles with water are packed for the renderer; a calm pit uploads nothing more",
			int(up.slots_with_water) >= 1 and int(up2.bytes) == 0,
			"%d slots with water; then %d bytes in 20 frames" % [up.slots_with_water, up2.bytes])

	# Far water (WaterPlan section 13): seen from 150 m away (the water's camera only: the rings stay),
	# the pit's tile leaves the near table for a far summary; back, it is near again; calm, no bytes.
	var away := cam + Vector3(150.0, 0.0, 0.0)
	for i in 3:
		rings.update(cam, 8.0, 64 << 20)
		water.frame(away, 256 << 10)
		await process_frame
	var far_up: Dictionary = water.debug_take_uploads()
	for i in 3:
		rings.update(cam, 8.0, 64 << 20)
		water.frame(away, 256 << 10)
		await process_frame
	var far_calm: Dictionary = water.debug_take_uploads()
	await _frames(3)
	var back: Dictionary = water.debug_take_uploads()
	check("from 150 m the pit is drawn far (a summary), then near again; calm, nothing more is sent",
			int(far_up.far_tiles) >= 1 and int(far_up.slots_with_water) == 0 and int(far_up.far_bytes) > 0
			and int(far_calm.far_bytes) == 0 and int(back.far_tiles) == 0 and int(back.slots_with_water) >= 1,
			"far: %d tiles, %d near, %d bytes; then %d bytes; back: %d far, %d near" % [far_up.far_tiles, far_up.slots_with_water,
			far_up.far_bytes, far_calm.far_bytes, back.far_tiles, back.slots_with_water])
	# Distant water (section 19): from 600 m, past the far table, the pit's tile is a cell of a distant
	# entry; back, near again.
	var distant := cam + Vector3(600.0, 0.0, 0.0)
	for i in 3:
		rings.update(cam, 8.0, 64 << 20)
		water.frame(distant, 256 << 10)
		await process_frame
	var dist_up: Dictionary = water.debug_take_uploads()
	await _frames(3)
	var dist_back: Dictionary = water.debug_take_uploads()
	check("from 600 m the pit is drawn distant (a span for its tile), then near again",
			int(dist_up.dist_entries) >= 1 and int(dist_up.far_tiles) == 0 and int(dist_up.slots_with_water) == 0 and int(dist_up.far_bytes) > 0
			and int(dist_back.dist_entries) == 0 and int(dist_back.slots_with_water) >= 1,
			"distant: %d entries, %d far, %d near, %d bytes; back: %d distant, %d near" % [dist_up.dist_entries, dist_up.far_tiles,
			dist_up.slots_with_water, dist_up.far_bytes, dist_back.dist_entries, dist_back.slots_with_water])

	# Fill ground into the water: a block on the pit floor, 1.6 x 0.5 x 1.6 m (32 x 10 x 32 voxels).
	# (Its voxel edges depend on how the op rounds metres; the columns well inside it are checked, and
	# the count by the volume: held + dried + displaced must still equal what was poured.)
	var d0 := int(water.get_stats().units_displaced)
	var w0 := int(water.get_stats().ops_woken)
	rings.edit_box(Vector3(p.x, floor_y, p.z), Vector3(p.x + 1.6, floor_y + 0.5, p.z + 1.6), 1, rock)
	await _frames(3000, func() -> bool:
		var s: Dictionary = water.get_stats()
		return not s.busy and int(s.units_displaced) > d0 and int(s.active) == 0)
	var disp := int(water.get_stats().units_displaced) - d0
	var inside := 0
	for s in _spans(p + Vector3(0.25, 0, 0.25), p + Vector3(1.35, 0, 1.35)):
		inside += maxi(0, mini(s.bottom + s.depth, fv + 10) - maxi(s.bottom, fv))
	check("an edit filling ground into the water deletes it, counted (the op wakes the water)",
			disp > 0 and inside == 0 and int(water.get_stats().ops_woken) > w0 and _volume_ok(),
			"displaced %d, %d units left inside the block" % [disp, inside])

	# Carve a hole 1 m deep under the water's far corner: the water drains into it.
	var low0 := 1 << 30
	for s in _spans(p, p + Vector3(3.2, 0, 3.2)):
		low0 = mini(low0, s.bottom)
	rings.edit_box(Vector3(p.x + 2.4, floor_y - 1.0, p.z + 2.4), Vector3(p.x + 3.2, floor_y, p.z + 3.2), 0, 0)
	var drained := await _frames(3000, func() -> bool:
		var s: Dictionary = water.get_stats()
		if s.busy:
			return false
		for x in _spans(p + Vector3(2.4, 0, 2.4), p + Vector3(3.2, 0, 3.2)):
			if x.bottom < fv - 10:
				return true
		return false)
	check("an edit carving under the water lets it drain into the hole", drained > 0 and _volume_ok(), "%d frames" % drained)

	await _swim(rock)

	var sorted := frame_ms.duplicate()
	sorted.sort()
	var mean := 0.0
	for v in frame_ms:
		mean += v
	mean /= maxi(frame_ms.size(), 1)
	note("frame(): mean %.3f ms, p99 %.3f, max %.3f over %d frames" % [mean, sorted[int(sorted.size() * 0.99)], sorted[-1], sorted.size()])
	check("the main thread's part is small (frame() mean under 0.3 ms)", mean < 0.3, "%.3f ms" % mean)
