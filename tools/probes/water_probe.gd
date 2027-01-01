extends "res://tools/probes/probe.gd"
## Water columns on the CPU (Docs/WaterPlan.md step 1, core/water). Headless, on a box ground, at each
## column size of the A/B (10, 20, 40 cm). Every check runs at every size: the rules must hold at all
## of them before the bench decides between them.
##   - a bucket dropped from 1 m falls, lands, thins to a 5 cm film and dries;
##   - a pit fills level (the body's top within one voxel) and nothing is left outside it;
##   - volume is conserved to the unit, every tick, in every scenario (held + dried + displaced);
##   - ground filled into water deletes that water and counts it (displaced);
##   - a calm world does nothing: no active columns, the same state, a tick that costs nothing;
##   - a stream from a source runs down a staircase, and once cut off all of it dries (section 24: it is
##     finite water the source gives, so it is never calm while the source runs);
##   - water on the level flows only toward the nearest drop within reach (all round when there is none); a pond beside a lower stream drains into it (absorbed, counted); a bucket
##     scoops exactly what it asks from a pond, whose level drops evenly, and a spring never runs dry;
##     the CPU water raycast finds the pond's surface;
##   - step 4, the generated sea (a box ground with a sea basin, VoxelWater.ground_sea): nothing is
##     made until something wakes it; a channel dug from the shore below the level fills to the level
##     (sea sources) and only the sea next to it is made, not the whole sea; water poured into the sea
##     is absorbed (counted); a dug sea bed fills down to its new floor; ground built up out of the sea
##     holds no water; the raycast, a bucket and swimming find the sea where it was never simulated;
##   - section 11, waterfalls and foam (the motion words the renderer draws from): finite water
##     pouring off a 2 m ledge marks the column below as falling in over that edge, as high as the
##     drop, with foam, and the water below runs away from the ledge; a stream from a spring on the
##     ledge does the same; calm water has no motion word;
##   - section 23, the banks: in a pit whose sides slant across the columns in steps of a voxel, every open
##     voxel touching drawn water at its surface is drawn too; none is behind a wall one voxel thick;
##   - ticks on the worker: start_tick returns at once, commands given meanwhile are queued, and the
##     result is the same water as ticking here.
##     godot --headless --path . --script res://tools/probes/water_probe.gd

const SIZES := [2, 4, 8]

var w: VoxelWater
var vol_err := 0  # worst |held + dried + displaced + absorbed + scooped - added| seen on any tick


func _volume_error() -> int:
	var s: Dictionary = w.get_stats()
	var held := w.count_finite()
	var e := absi(held + int(s.units_dried) + int(s.units_displaced) + int(s.units_absorbed) + int(s.units_scooped) - int(s.units_added) - int(s.get("units_cut_off", 0)) - int(s.units_sprung))
	# units_finite is kept as things change: it must equal the count too.
	e = maxi(e, absi(int(s.units_finite) - held))
	return e


func _tick_checked() -> void:
	w.tick()
	vol_err = maxi(vol_err, _volume_error())


## Ticks until no column is active (or `limit`). Returns the ticks taken, -1 at the limit.
func _settle(limit: int) -> int:
	for i in limit:
		_tick_checked()
		if int(w.get_stats().active) == 0:
			return i + 1
	return -1


## Spans in a footprint as dictionaries.
func _spans(x0: int, z0: int, x1: int, z1: int) -> Array:
	var a := w.spans_in(x0, z0, x1, z1)
	var out := []
	for k in range(0, a.size(), 6):
		out.append({cx = a[k], cz = a[k + 1], bottom = a[k + 2], depth = a[k + 3], kind = a[k + 4]})
	return out


func _bucket(c: int) -> void:
	# 0.8 x 0.8 m, 25 cm deep (0.16 m^3), its bottom 1 m over a flat floor at y = 0.
	w.ground_reset(0)
	w.create(c, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(0, 20, 0), Vector3i(16, 5, 16))
	var landed := -1
	var thin := -1
	var dry := -1
	var max_wet := 0
	for i in 2000:
		_tick_checked()
		var sp := _spans(-400, -400, 400, 400)
		max_wet = maxi(max_wet, sp.size())
		if landed < 0 and sp.size() > 0:
			var all_down := true
			for s in sp:
				all_down = all_down and s.bottom == 0
			if all_down:
				landed = i + 1
		if thin < 0 and landed >= 0 and sp.size() > 0:
			var all_thin := true
			for s in sp:
				all_thin = all_thin and s.depth == 1
			if all_thin:
				thin = i + 1
		if sp.is_empty() and int(w.get_stats().active) == 0:
			dry = i + 1
			break
	var cm := c * 5
	note("%d cm: bucket %d units (%.3f m^3): landed tick %d, all 5 cm tick %d, dry tick %d, widest %d columns (%.1f m^2)" % [
			cm, added, added * w.get_unit_m3(), landed, thin, dry, max_wet, max_wet * c * c * 0.0025])
	# Falls 1 m at one column a tick: 20 / c ticks, and a few more for the first spread.
	check("%d cm: a bucket dropped 1 m lands on the floor" % cm, landed > 0 and landed <= 20 / c + 3, "tick %d" % landed)
	check("%d cm: the spill thins to a 5 cm film" % cm, thin > 0, "tick %d" % thin)
	# Films dry after 15-45 s (150-450 ticks); a film made late can add one more round.
	check("%d cm: the film dries (nothing left, nothing active)" % cm, dry > 0 and dry < 1200, "tick %d" % dry)
	check("%d cm: bucket volume conserved to the unit every tick" % cm, vol_err == 0, "worst error %d units" % vol_err)


func _pit(c: int) -> void:
	# A pit 3.2 x 3.2 m, 2 m deep, at x, z in [0, 64); water poured on the floor beside it.
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -40, 0), Vector3i(64, 0, 64), false)
	w.create(c, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(64, 0, 16), Vector3i(32, 20, 32))
	var t := _settle(3000)
	var sp := _spans(-400, -400, 400, 400)
	var outside := 0
	var tmin := 1 << 30
	var tmax := -(1 << 30)
	for s in sp:
		var x: int = s.cx * c
		var z: int = s.cz * c
		if x < 0 or x >= 64 or z < 0 or z >= 64:
			outside += 1
		else:
			tmin = mini(tmin, s.bottom + s.depth)
			tmax = maxi(tmax, s.bottom + s.depth)
	var st: Dictionary = w.get_stats()
	var cm := c * 5
	note("%d cm: pit: %d units poured, calm after %d ticks; %d columns in the pit, top %d..%d (voxels), %d dried, %d bodies levelled" % [
			cm, added, t, sp.size() - outside, tmin, tmax, st.units_dried, st.levelled_bodies])
	check("%d cm: the pit fills level (top within one voxel) and nothing is left outside" % cm,
			t > 0 and outside == 0 and sp.size() > 0 and tmax - tmin <= 1,
			"calm tick %d, %d outside, top %d..%d" % [t, outside, tmin, tmax])
	check("%d cm: pit volume conserved to the unit every tick" % cm, vol_err == 0, "worst error %d units" % vol_err)

	# A calm world does nothing.
	var h0 := w.state_hash()
	var ms := 0.0
	var active := 0
	for i in 100:
		ms += w.tick()
		active = maxi(active, int(w.get_stats().active))
	check("%d cm: a calm world does nothing (same water, no active column, under 0.02 ms a tick)" % cm,
			w.state_hash() == h0 and active == 0 and ms / 100.0 < 0.02, "%d active, %.4f ms a tick" % [active, ms / 100.0])

	# Fill ground into the water: that water is deleted and counted.
	var d0 := int(w.get_stats().units_displaced)
	# The block: 16 x 10 x 16 voxels on the pit floor. The water inside it is what must go.
	var expect := 0
	for s in _spans(0, 0, 16, 16):
		expect += maxi(0, mini(s.bottom + s.depth, -30) - maxi(s.bottom, -40))
	w.ground_box(Vector3i(0, -40, 0), Vector3i(16, -30, 16), true)
	t = _settle(3000)
	var disp := int(w.get_stats().units_displaced) - d0
	check("%d cm: ground filled into water deletes it (counted) and the rest stays conserved" % cm,
			disp == expect and vol_err == 0 and t > 0, "displaced %d of %d, error %d" % [disp, expect, vol_err])


func _stream(c: int) -> void:
	# A staircase down +x: 10 steps of 1.6 m, 20 cm high, 3.2 m wide (z in [0, 64)), then the floor;
	# walled at the back and the sides, or fed water would run off the nearest edge (step 3: toward the
	# nearest drop), not down the steps.
	w.ground_reset(0)
	for k in 10:
		w.ground_box(Vector3i(32 * k, 0, 0), Vector3i(32 * k + 32, 4 * (10 - k), 64), true)
	w.ground_box(Vector3i(-8, 0, -8), Vector3i(0, 60, 72), true)
	w.ground_box(Vector3i(0, 0, -8), Vector3i(320, 60, 0), true)
	w.ground_box(Vector3i(0, 0, 64), Vector3i(320, 60, 72), true)
	w.create(c, 20000)
	vol_err = 0
	var ok_src := w.add_source(8, 32, 44)
	var reached := 0
	var t := -1
	for i in 300:
		_tick_checked()
		reached = _spans(300, 0, 320, 64).size()
		if t < 0 and reached > 0:
			t = i + 1
	var cm := c * 5
	var wet := int(w.get_stats().wet_columns)
	note("%d cm: stream: at the last step after %d ticks; %d wet columns" % [cm, t, wet])
	check("%d cm: a stream runs down the steps (16 m) in 20 s" % cm, ok_src and t > 0 and t < 200 and reached > 0,
			"tick %d, %d columns at the last step" % [t, reached])
	w.remove_source(8, 32)
	var back := _settle(2000)
	check("%d cm: cut off, the stream dries" % cm, back > 0 and int(w.get_stats().wet_columns) == 0 and vol_err == 0,
			"%d ticks, %d columns left, volume error %d" % [back, w.get_stats().wet_columns, vol_err])


func _drops(c: int) -> void:
	# Flat floor at 0; a ditch one column wide (10 voxels deep, 80 columns long) three columns east of a
	# source in column (0, 0); a second source 40 columns west, out of reach of any drop.
	var cm := c * 5
	w.ground_reset(0)
	w.ground_box(Vector3i(3 * c, -10, -40 * c), Vector3i(4 * c, 0, 40 * c), false)
	w.create(c, 20000)
	vol_err = 0
	var ok := w.add_source(1, 1, 4) and w.add_source(-40 * c + 1, 1, 4)
	var t := 30
	for i in t:  # before the ditch is full
		_tick_checked()
	var west := _spans(-c, 0, 0, 1).size()           # column (-1, 0)
	var side := _spans(0, c, 1, c + 1).size()         # column (0, 1)
	var east := _spans(c, 0, c + 1, 1).size()         # column (1, 0)
	var ditch := _spans(3 * c, 0, 3 * c + 1, 1)
	var far_w := _spans(-41 * c, 0, -41 * c + 1, 1).size()
	var far_s := _spans(-40 * c, c, -40 * c + 1, c + 1).size()
	note("%d cm: drops: %d ticks; by the ditch west %d, side %d, east %d, ditch %s; far source west %d, side %d; %d searches last tick" % [
			cm, t, west, side, east, ditch, far_w, far_s, w.get_stats().drop_searches_last])
	check("%d cm: water on the level flows only toward the nearest drop" % cm,
			ok and west == 0 and side == 0 and east > 0 and ditch.size() > 0 and ditch[0].bottom == -10,
			"west %d, side %d, east %d, ditch %d" % [west, side, east, ditch.size()])
	check("%d cm: with no drop within reach it spreads all round" % cm, far_w > 0 and far_s > 0, "west %d, side %d" % [far_w, far_s])
	w.remove_source(1, 1)
	w.remove_source(-40 * c + 1, 1)
	var back := _settle(3000)
	var out := _spans(-400, -400, 400, 400).filter(func(s: Dictionary) -> bool: return s.bottom == 0).size()
	check("%d cm: cut off, what is on the flat dries; the ditch keeps its water" % cm, back > 0 and out == 0 and vol_err == 0,
			"%d ticks, %d columns left on the flat, volume error %d" % [back, out, vol_err])


func _mix(c: int) -> void:
	# A channel one column wide, floor -10, with a source in it; east of it on floor 0 a pond 8 deep,
	# walled on its other sides. The pond runs into the stream and is absorbed, counted.
	var cm := c * 5
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -10, -16 * c), Vector3i(c, 0, 16 * c), false)
	w.ground_box(Vector3i(6 * c, 0, -3 * c), Vector3i(7 * c, 20, 4 * c), true)
	w.ground_box(Vector3i(c, 0, -3 * c), Vector3i(6 * c, 20, -2 * c), true)
	w.ground_box(Vector3i(c, 0, 3 * c), Vector3i(6 * c, 20, 4 * c), true)
	w.create(c, 20000)
	vol_err = 0
	w.add_source(0, 0, -6)
	for i in 60:
		_tick_checked()
	var added := w.add_finite(Vector3i(c, 0, -2 * c), Vector3i(5 * c, 8, 5 * c))
	for i in 900:
		_tick_checked()
	var pond := 0
	for s in _spans(c, -2 * c, 6 * c, 3 * c):
		pond += s.depth
	var st: Dictionary = w.get_stats()
	note("%d cm: pond of %d units beside a stream: %d left, %d absorbed, %d dried" % [cm, added, pond, st.units_absorbed, st.units_dried])
	check("%d cm: a pond beside a lower stream drains into it (absorbed, counted)" % cm,
			added > 0 and int(st.units_absorbed) > 0 and pond < added / 10 and vol_err == 0,
			"%d absorbed, %d of %d left, volume error %d" % [st.units_absorbed, pond, added, vol_err])


func _scoop(c: int) -> void:
	# A pit 16 x 16 columns, 20 deep, half full; then a source 40 columns away.
	var cm := c * 5
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -20, 0), Vector3i(16 * c, 0, 16 * c), false)
	w.create(c, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(0, -20, 0), Vector3i(16 * c, 10, 16 * c))
	_settle(3000)
	var before := w.count_finite()
	var took := w.scoop(Vector2i(3, 3), -20, 300)
	var tmin := 1 << 30
	var tmax := -(1 << 30)
	for s in _spans(0, 0, 16 * c, 16 * c):
		tmin = mini(tmin, s.bottom + s.depth)
		tmax = maxi(tmax, s.bottom + s.depth)
	vol_err = maxi(vol_err, _volume_error())
	check("%d cm: a bucket takes exactly what it asks; the pond's level drops evenly" % cm,
			took == 300 and w.count_finite() == before - 300 and tmax - tmin <= 1 and vol_err == 0,
			"took %d, %d -> %d, top %d..%d" % [took, before, w.count_finite(), tmin, tmax])
	w.add_source(40 * c + 1, 40 * c + 1, 4)
	var h0 := w.state_hash()
	var from_spring := w.scoop(Vector2i(40, 40), 0, 500)
	check("%d cm: a spring fills the bucket and never runs dry" % cm, from_spring == 500 and w.state_hash() == h0, "%d" % from_spring)
	var r: Dictionary = w.raycast(Vector3(8 * c * 0.05, 2.0, 8 * c * 0.05), Vector3(0.05, -1.0, 0.03), 10.0)
	var ok_ray: bool = not r.is_empty() and int(r.kind) == 1 and int(r.bottom) == -20 and absf(r.position.y - tmax * 0.05) <= 0.051
	check("%d cm: the water raycast finds the pond's surface" % cm, ok_ray, "%s, top %.2f m" % [r, tmax * 0.05])
	w.remove_source(40 * c + 1, 40 * c + 1)
	_settle(3000)
	check("%d cm: scooping keeps the count (and the pond settles calm)" % cm, vol_err == 0 and added > 0, "volume error %d" % vol_err)


func _sea(c: int) -> void:
	# Land at y = 40 (2 m); a sea basin x in [-256, 0), z in [-128, 128) with its bed at 0 and the sea
	# level at 30 (1.5 m: half a metre under the land).
	var cm := c * 5
	w.ground_reset(40)
	w.ground_box(Vector3i(-256, 0, -128), Vector3i(0, 40, 128), false)
	w.ground_sea(30, 0, Vector2i(-256, -128), Vector2i(0, 128))
	w.create(c, 20000)
	vol_err = 0
	for i in 20:
		_tick_checked()
	var st: Dictionary = w.get_stats()
	check("%d cm: sea: nothing is made until something wakes it" % cm, int(st.wet_columns) == 0 and int(st.sea_filled) == 0 and int(st.tiles) == 0,
			"%d wet, %d filled, %d tiles" % [st.wet_columns, st.sea_filled, st.tiles])

	# A channel 3.2 m long and two columns wide dug from the shore, its floor at 10 (under the level).
	w.ground_box(Vector3i(0, 10, 0), Vector3i(64, 40, 2 * c), false)
	var t := _settle(3000)
	var chan := 0
	var full := 0
	for sp in _spans(0, 0, 64, 2 * c):
		chan += 1
		full += 1 if sp.kind == 2 and sp.bottom == 10 and sp.bottom + sp.depth == 30 else 0
	var cols := (64 / c) * 2
	st = w.get_stats()
	note("%d cm: sea: channel of %d columns: %d full to the level after %d ticks; %d columns wet in all (%d made sea)" % [
			cm, cols, full, t, st.wet_columns, st.sea_filled])
	check("%d cm: sea: a channel dug from the shore fills to the sea level, and calms" % cm, t > 0 and full == cols and chan == cols,
			"%d of %d full, calm tick %d" % [full, cols, t])
	check("%d cm: sea: only the sea next to it is made (not the whole sea)" % cm, int(st.wet_columns) <= cols + 12,
			"%d wet columns" % st.wet_columns)

	# Fill the channel's mouth back in (its first column): the rest is cut off from the sea, a pond at the
	# level (finite water, section 22). Then a pit dug at its far end drains it (a source would not), and
	# the mouth dug open again makes it sea again.
	w.ground_box(Vector3i(0, 10, 0), Vector3i(c, 40, 2 * c), true)
	t = _settle(3000)
	var pond := 0
	var n_pond := 0
	for sp in _spans(c, 0, 64, 2 * c):
		n_pond += 1
		pond += 1 if sp.kind == 1 and sp.bottom == 10 and sp.bottom + sp.depth == 30 else 0
	var mouth := _spans(0, 0, c, 2 * c).size()
	st = w.get_stats()
	check("%d cm: sea: a channel whose mouth is filled in is a pond at the level (finite water)" % cm,
			t > 0 and n_pond == cols - 2 and pond == n_pond and mouth == 0 and int(st.units_cut_off) == (cols - 2) * 20 and vol_err == 0,
			"%d of %d columns finite at the level, %d spans in the mouth, %d units cut off, %d checks over %d columns, volume error %d" % [
				pond, n_pond, mouth, st.units_cut_off, st.sea_cut_checks, st.sea_cut_visited, vol_err])
	w.ground_box(Vector3i(64, -10, 0), Vector3i(64 + 4 * c, 40, 2 * c), false)
	t = _settle(3000)
	var tmax := -(1 << 30)
	for sp in _spans(c, 0, 64 + 4 * c, 2 * c):
		tmax = maxi(tmax, sp.bottom + sp.depth)
	check("%d cm: sea: the cut-off pond drains into a pit dug at its end (it is no source)" % cm,
			t > 0 and tmax < 30 and vol_err == 0, "highest top %d (the level 30), calm tick %d, volume error %d" % [tmax, t, vol_err])
	w.ground_box(Vector3i(0, 10, 0), Vector3i(c, 40, 2 * c), false)
	t = _settle(3000)
	var again := 0
	var n_again := 0
	for sp in _spans(0, 0, 64 + 4 * c, 2 * c):
		n_again += 1
		again += 1 if sp.kind == 2 and sp.bottom + sp.depth == 30 else 0
	check("%d cm: sea: the mouth dug open again, the channel and its pit join the sea" % cm,
			t > 0 and n_again == cols + 8 and again == n_again and w.count_finite() == 0 and vol_err == 0,
			"%d of %d sea spans at the level, %d finite left, volume error %d" % [again, n_again, w.count_finite(), vol_err])

	# A bucket's worth poured over the sea falls in and is absorbed, counted.
	var added := w.add_finite(Vector3i(-64, 60, -64), Vector3i(32, 10, 32))
	_settle(3000)
	st = w.get_stats()
	check("%d cm: sea: water poured into the sea is absorbed (counted)" % cm, added > 0 and w.count_finite() == 0 and vol_err == 0,
			"%d poured, %d left, %d absorbed, volume error %d" % [added, w.count_finite(), st.units_absorbed, vol_err])

	# Dig the sea bed down 1 m: the sea fills it to its new floor. Build ground up out of the sea:
	# no water there.
	w.ground_box(Vector3i(-128, -20, -64), Vector3i(-112, 0, -48), false)
	w.ground_box(Vector3i(-32, 0, 64), Vector3i(-16, 50, 80), true)
	_settle(3000)
	var deep := 0
	var n_deep := 0
	for sp in _spans(-128, -64, -112, -48):
		n_deep += 1
		deep += 1 if sp.kind == 2 and sp.bottom == -20 and sp.bottom + sp.depth == 30 else 0
	var built := _spans(-32, 64, -16, 80).size()
	check("%d cm: sea: a dug sea bed fills to its new floor; ground built out of the sea holds no water" % cm,
			n_deep > 0 and deep == n_deep and built == 0, "%d of %d dug columns full, %d spans in the built block" % [deep, n_deep, built])

	# Never simulated there: the raycast, a bucket and swimming find the sea anyway.
	var h0 := w.state_hash()
	var r: Dictionary = w.raycast(Vector3(-8.0, 4.0, 3.0), Vector3(0.1, -1.0, 0.05), 10.0)
	var ok_ray: bool = not r.is_empty() and r.get("sea", false) and absf(r.position.y - 1.5) < 0.01
	var took := -1
	if ok_ray:
		took = w.scoop(r.column, r.bottom, 500)
	var swim := w.surface_at(Vector3(-8.0, 0.4, 3.0), 1.8)
	var land := w.surface_at(Vector3(2.0, 2.0, -3.0), 1.8)
	check("%d cm: sea: the raycast, a bucket and swimming find the sea where it was never simulated" % cm,
			ok_ray and took == 500 and w.state_hash() == h0 and absf(swim - w.get_sea_surface(-8.0, 3.0)) < 0.01 and absf(swim - 1.5) <= w.sea_waves + 0.001 and is_nan(land),
			"ray %s, scooped %d, surface %.2f in the sea, %.2f on land" % [r, took, swim, land])
	w.ground_sea(0, 0, Vector2i.ZERO, Vector2i.ZERO)


## The motion word of column (cx, cz): {mask, h, quarters, land, foam, vx, vz}.
func _motion(cx: int, cz: int) -> Dictionary:
	var m := w.debug_motion(Vector2i(cx, cz))
	var sx := (m >> 20) & 63
	var sz := (m >> 26) & 63
	return {mask = m & 15, h = (m >> 4) & 255, quarters = ((m >> 12) & 3) + 1, land = (m >> 14) & 1,
			foam = (m >> 16) & 15, vx = (sx - 64 if sx >= 32 else sx) * 0.25, vz = (sz - 64 if sz >= 32 else sz) * 0.25, raw = m}


func _ledge() -> void:
	# A rock ledge 2 m high (x in [-64, 0), z in [0, 64)), walled behind and at its sides; the floor
	# at 0 below it, open toward +x.
	w.ground_reset(0)
	w.ground_box(Vector3i(-64, 0, 0), Vector3i(0, 40, 64), true)
	w.ground_box(Vector3i(-72, 0, -8), Vector3i(0, 80, 0), true)
	w.ground_box(Vector3i(-72, 0, 64), Vector3i(0, 80, 72), true)
	w.ground_box(Vector3i(-72, 0, -8), Vector3i(-64, 80, 72), true)


func _falls(c: int) -> void:
	var cm := c * 5
	var mid := 32 / c
	_ledge()
	w.create(c, 20000)
	vol_err = 0
	w.add_finite(Vector3i(-64, 40, 0), Vector3i(64, 20, 64))  # 1 m of water on the ledge
	var fell := 0
	var h_max := 0
	var foam_max := 0
	var vx_max := 0.0
	var wrong := 0  # a fall marked on a column not at the foot of the ledge
	for i in 60:
		_tick_checked()
		var m := _motion(0, mid)
		if (m.mask & 2) != 0:  # falling in over its -x edge, from the ledge
			fell += 1
			h_max = maxi(h_max, m.h)
			foam_max = maxi(foam_max, m.foam)
		for cx in range(1, 12):
			var d := _motion(cx, mid)
			vx_max = maxf(vx_max, d.vx)
			wrong += 1 if d.mask != 0 else 0
	note("%d cm: falls: the foot of the ledge falling in %d of 60 ticks, highest %d voxels, foam %d; water below up to %.2f m/s away; %d marks elsewhere" % [
			cm, fell, h_max, foam_max, vx_max, wrong])
	# The ledge is 40 voxels over the floor: the sheet reaches from the water below to the water above.
	check("%d cm: water pouring off a ledge falls into the column below it, as high as the drop, with foam" % cm,
			fell > 0 and h_max >= 38 and foam_max > 0 and wrong == 0, "%d ticks, %d voxels, foam %d, %d marks elsewhere" % [fell, h_max, foam_max, wrong])
	check("%d cm: the water below runs away from the ledge" % cm, vx_max >= 0.5, "%.2f m/s" % vx_max)
	_settle(3000)
	var moving := 0
	for s in _spans(-64, -64, 640, 128):
		moving += 1 if _motion(s.cx, s.cz).raw != 0 else 0
	check("%d cm: calm water has no motion word" % cm, moving == 0 and vol_err == 0, "%d columns moving, volume error %d" % [moving, vol_err])
	# A spring on the ledge: its stream pours over the edge to the floor.
	_ledge()
	w.create(c, 20000)
	w.add_source(-8, 32, 44)
	var seen := 0
	var high := 0
	var away := 0.0
	for i in 60:
		_tick_checked()
		for cz in range(0, 64 / c):
			var m := _motion(0, cz)
			if i >= 40 and (m.mask & 2) != 0:
				high = maxi(high, m.h)
				if cz == mid:
					seen += 1
			away = maxf(away, _motion(2, cz).vx)
	note("%d cm: a stream off the ledge: falling at its foot in %d of 20 ticks, %d voxels high; %.2f m/s beyond" % [cm, seen, high, away])
	check("%d cm: a stream off a ledge is drawn falling into the column below it" % cm,
			seen >= 18 and high >= 38, "%d of 20 ticks, %d voxels" % [seen, high])
	w.remove_source(-8, 32)
	_settle(3000)


func _worker(c: int) -> void:
	# The same spill ticked here and on the worker (with a command given while a tick runs) must end equal.
	var hashes := []
	var starts := 0.0
	var queued_ok := true
	for mode in 2:
		w.ground_reset(0)
		w.create(c, 20000)
		w.add_finite(Vector3i(0, 0, 0), Vector3i(32, 10, 32))
		for i in 60:
			if mode == 0:
				w.tick()
				if i == 10:
					w.add_finite(Vector3i(-64, 0, -64), Vector3i(8, 4, 8))
			else:
				var u0 := Time.get_ticks_usec()
				w.start_tick()
				starts = maxf(starts, (Time.get_ticks_usec() - u0) / 1000.0)
				if i == 10:
					queued_ok = queued_ok and w.add_finite(Vector3i(-64, 0, -64), Vector3i(8, 4, 8)) == -1
				while not w.poll():
					OS.delay_usec(50)  # a probe may wait; play polls once a frame
		hashes.append(w.state_hash())
	check("%d cm: worker ticks: start_tick returns at once, commands queue, same water as ticking here" % (c * 5),
			hashes[0] == hashes[1] and queued_ok and starts < 1.0, "max start %.3f ms, queued %s" % [starts, queued_ok])


## The banks (WaterPlan section 23): a pit turned 27 degrees whose floor rises outward a voxel at a time.
func _banks(c: int) -> void:
	const R := 60
	var cm := c * 5
	var dir := Vector2(cos(0.47), sin(0.47))
	# The ground's height at every column of voxels (the first open y); a wall of one voxel along x = 80,
	# a dry pit behind it.
	var floor_of := func(x: int, z: int) -> int:
		if x == 80:
			return 0
		if x > 80:
			return -30 if x < 100 and absi(z) < 20 else 0
		if x >= 70:
			return -30 if absi(z) < 20 else 0
		var p := Vector2(x + 0.5, z + 0.5)
		var d := maxf(absf(p.dot(dir)), absf(p.dot(dir.orthogonal())))
		return clampi(floori((d - 26.0) * 1.3) - 24, -24, 0) if d < 44.0 and x < 66 else 0
	w.ground_reset(0)
	for z in range(-R, R):
		var x := -R
		while x < 110:
			var f: int = floor_of.call(x, z)
			var x1 := x + 1
			while x1 < 110 and floor_of.call(x1, z) == f:
				x1 += 1
			if f < 0:
				w.ground_box(Vector3i(x, f, z), Vector3i(x1, 0, z + 1), false)
			x = x1
	# The same pour without and with them, tick by tick: they are only drawn.
	var hashes: Array[PackedInt64Array] = []
	var t := 0
	for on: bool in [false, true]:
		w.set_banks(on)
		w.create(c, 20000)
		vol_err = 0
		w.add_finite(Vector3i(-8, -10, -8), Vector3i(16, 100, 16))
		w.add_finite(Vector3i(72, -20, -16), Vector3i(8, 12, 32))
		var h := PackedInt64Array()
		for i in 60:
			_tick_checked()
			h.append(w.state_hash())
		t = _settle(4000)
		h.append(w.state_hash())
		hashes.append(h)
	check("%d cm: the banks: the water itself moves the same with and without them" % cm, hashes[0] == hashes[1], "60 ticks and calm at %d" % t)
	var beside := [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]
	var gaps := 0
	var dry := 0  # open voxels touching the simulation's own water at its surface: what was seen as gaps
	var through := 0
	for s in _spans(-R, -R, 110, R):
		var y: int = s.bottom + s.depth - 1
		for z in range(s.cz * c - c, s.cz * c + 2 * c):
			for x in range(s.cx * c - c, s.cx * c + 2 * c):
				var open: bool = y >= floor_of.call(x, z)
				if x > 80:
					through += 1 if w.debug_drawn(Vector3i(x, y, z)) else 0
				if not open or not _spans(x, z, x + 1, z + 1).is_empty():
					continue  # ground, or over water of its own (a calm pond is level within a voxel)
				if w.debug_drawn(Vector3i(x, y, z)):
					dry += 1
					continue
				# (Drawn up to one voxel lower: from water beside it whose top is that. A calm pond is level
				# within a voxel, not to the voxel.)
				if y - 1 >= floor_of.call(x, z) and w.debug_drawn(Vector3i(x, y - 1, z)):
					continue
				# (Nor a shore voxel, ground right under it, where a column beside it holds water one lower: its own
				# column is drawn by that one.)
				if y == floor_of.call(x, z) and _spans(x - c, z - c, x + c + 1, z + c + 1).any(func(r: Dictionary) -> bool: return r.bottom + r.depth == y):
					continue
				for o in beside:
					if w.debug_drawn(Vector3i(x, y, z) + o):
						gaps += 1
						break
	check("%d cm: the banks: every open voxel touching the water's surface is drawn wet" % cm, t > 0 and dry > 0 and gaps == 0,
			"calm tick %d; %d gaps, %d voxels filled in beside the columns" % [t, gaps, dry])
	check("%d cm: the banks: no water behind a wall one voxel thick, and the volume is kept" % cm, through == 0 and vol_err == 0,
			"%d voxels, error %d" % [through, vol_err])



## Slots one voxel wide down the wall beside a pool, far under its floor: one ends on the ground, one in the
## water of a cave under it (its column has water of its own). Both are drawn full, down to that.
func _slots(c: int) -> void:
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -8, 0), Vector3i(2 * c, 0, 4 * c), false)
	w.ground_box(Vector3i(2 * c, -25, c), Vector3i(2 * c + 1, 0, c + 1), false)
	w.ground_box(Vector3i(2 * c, -40, 2 * c), Vector3i(5 * c, -30, 4 * c), false)
	w.ground_box(Vector3i(2 * c, -40, 3 * c), Vector3i(2 * c + 1, 0, 3 * c + 1), false)
	var got: Array = []
	for on: bool in [false, true]:
		w.set_banks(on)
		w.create(c, 20000)
		vol_err = 0
		w.add_finite(Vector3i(2 * c, -40, 2 * c), Vector3i(3 * c, 4, 2 * c))
		w.add_finite(Vector3i(0, -8, 0), Vector3i(2 * c, 6, 4 * c))
		_settle(2000)
		var n := [0, 0, 0]
		for y in range(-40, 0):
			n[0] += 1 if w.debug_drawn(Vector3i(2 * c, y, c)) else 0
			n[1] += 1 if w.debug_drawn(Vector3i(2 * c, y, 3 * c)) else 0
			n[2] += 1 if w.debug_drawn(Vector3i(2 * c, y, 0)) else 0  # solid, no slot
		got.append(n)
	var cave := 0
	for s in _spans(2 * c, 3 * c, 2 * c + 1, 3 * c + 1):
		cave = s.depth
	check("%d cm: the banks: slots deep in a pool's wall are drawn full, to the ground and to the water under them" % (c * 5),
			got[0][0] == 0 and got[0][1] == cave and got[1][0] == 23 and got[1][1] == 38 and got[1][2] == 0 and vol_err == 0,
			"%s without, %s with; %d deep in the cave" % [got[0], got[1], cave])


## Where the sea's waves come (0.4 m over and under the level) from a dug channel: up a slope, under a ledge
## lower than the level, over a wall lower than the crests, but not into the dry hole behind it.
func _wave_reach(c: int) -> void:
	var e := 2 * c  # the channel's side
	w.ground_reset(40)
	w.ground_box(Vector3i(-256, 0, -128), Vector3i(0, 40, 128), false)
	w.ground_sea(30, 0, Vector2i(-256, -128), Vector2i(0, 128))
	w.set_banks(true)
	w.create(c, 20000)
	w.ground_box(Vector3i(0, 10, 0), Vector3i(64, 40, e), false)
	for i in 12:
		w.ground_box(Vector3i(8, 30 + i / 2, e + i), Vector3i(16, 40, e + i + 1), false)
	w.ground_box(Vector3i(24, 10, e), Vector3i(28, 26, e + 6), false)
	w.ground_box(Vector3i(40, 33, e), Vector3i(48, 40, e + 2), false)
	w.ground_box(Vector3i(40, 10, e + 2), Vector3i(48, 40, e + 8), false)
	var t := _settle(3000)
	var n := [0, 0, 0, 0]
	for i in 12:
		n[0] += 1 if w.debug_drawn(Vector3i(10, 29, e + i)) else 0
		n[1] += 1 if i < 6 and w.debug_drawn(Vector3i(25, 29, e + i)) else 0
		n[2] += 1 if i < 2 and w.debug_drawn(Vector3i(43, 29, e + i)) else 0
		n[3] += 1 if i >= 2 and w.debug_drawn(Vector3i(43, 29, e + i)) else 0
	check("%d cm: sea: its waves come up a slope, under a ledge and over a low wall, not into the dry hole behind" % (c * 5),
			t > 0 and n == [12, 6, 2, 0], "%s of [12, 6, 2, 0]" % [n])
	w.ground_sea(0, 0, Vector2i.ZERO, Vector2i.ZERO)


## A ball of water (F): its whole volume on open ground; none through a wall, or a roof lower than it.
func _ball(c: int) -> void:
	w.ground_reset(40)
	w.create(c, 20000)
	var r := 20
	var got: int = w.pour_ball(Vector3i(2, 40, 2), r * 0.05)
	var want := 4.0 / 3.0 * PI * r * r * r / float(c * c)
	check("%d cm: ball: all of it stands on open ground" % (c * 5), absf(got - want) < 0.12 * want, "%d units of %.0f" % [got, want])
	w.ground_reset(40)
	w.create(c, 20000)
	w.ground_box(Vector3i(-24, 10, -24), Vector3i(24, 40, 24), false)
	got = w.pour_ball(Vector3i(2, 10, 2), r * 0.05)
	var t := _settle(3000)
	var dried := int(w.get_stats().units_dried)
	check("%d cm: ball: in a pit it comes to rest and none is lost" % (c * 5), t > 0 and dried < got / 10 and w.count_finite() + dried == got,
			"%d held, %d dried" % [w.count_finite(), dried])
	# A room 16 voxels high under 14 of ground; another behind a wall two columns thick.
	w.ground_reset(40)
	w.create(c, 20000)
	w.ground_box(Vector3i(0, 10, 0), Vector3i(24, 26, 24), false)
	w.ground_box(Vector3i(24 + 2 * c, 10, 0), Vector3i(48 + 2 * c, 26, 24), false)
	got = w.pour_ball(Vector3i(12, 10, 12), 1.5)
	var inside := 0
	var out := 0
	for sp in _spans(-64, -64, 128, 128):
		if sp.cx >= 0 and sp.cx < 24 / c and sp.cz >= 0 and sp.cz < 24 / c and sp.bottom >= 10 and sp.bottom + sp.depth <= 26:
			inside += sp.depth
		else:
			out += sp.depth
	check("%d cm: ball: in a room it stays in the room" % (c * 5), got > 0 and inside == got and out == 0, "%d inside, %d outside" % [inside, out])


func _run() -> void:
	w = VoxelWater.new()
	# `--size=2|4|8`: one column size (they do not depend on each other: run the three at once).
	var sizes: Array = SIZES
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--size="):
			sizes = [int(a.trim_prefix("--size="))]
	for c in sizes:
		_bucket(c)
		_pit(c)
		_stream(c)
		_drops(c)
		_mix(c)
		_scoop(c)
		_sea(c)
		_falls(c)
		_worker(c)
		_banks(c)
		_slots(c)
		_wave_reach(c)
		_ball(c)
	var st: Dictionary = w.get_stats()
	note("columns refused for want of a third span (last run): %d" % st.overflow_refused)
