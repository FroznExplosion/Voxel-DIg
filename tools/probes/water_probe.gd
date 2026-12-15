extends "res://tools/probes/probe.gd"
## Water columns on the CPU (Docs/WaterPlan.md step 1, core/water). Headless, on a box ground, at each
## column size of the A/B (10, 20, 40 cm). Every check runs at every size: the rules must hold at all
## of them before the bench decides between them.
##   - a bucket dropped from 1 m falls, lands, thins to a 5 cm film and dries;
##   - a pit fills level (the body's top within one voxel) and nothing is left outside it;
##   - volume is conserved to the unit, every tick, in every scenario (held + dried + displaced);
##   - ground filled into water deletes that water and counts it (displaced);
##   - a calm world does nothing: no active columns, the same state, a tick that costs nothing;
##   - a stream from a source runs down a staircase, is calm while fed, and dries back when cut off;
##   - ticks on the worker: start_tick returns at once, commands given meanwhile are queued, and the
##     result is the same water as ticking here.
##     godot --headless --path . --script res://tools/probes/water_probe.gd

const SIZES := [2, 4, 8]

var w: VoxelWater
var vol_err := 0  # worst |held + dried + displaced + absorbed - added| seen on any tick


func _volume_error() -> int:
	var s: Dictionary = w.get_stats()
	var held := w.count_finite()
	var e := absi(held + int(s.units_dried) + int(s.units_displaced) + int(s.units_absorbed) - int(s.units_added))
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
	# A staircase down +x: 10 steps of 1.6 m, 20 cm high, 3.2 m wide (z in [0, 64)), then the floor.
	w.ground_reset(0)
	for k in 10:
		w.ground_box(Vector3i(32 * k, 0, 0), Vector3i(32 * k + 32, 4 * (10 - k), 64), true)
	w.create(c, 20000)
	vol_err = 0
	var ok_src := w.add_source(8, 32, 44)
	var t := _settle(3000)
	var st: Dictionary = w.get_stats()
	var reached := _spans(300, 0, 320, 64).size()
	var cm := c * 5
	note("%d cm: stream: calm after %d ticks, %d fed columns, %d at the last step" % [cm, t, st.fed_columns, reached])
	check("%d cm: a stream runs down the steps and is calm while fed" % cm, ok_src and t > 0 and reached > 0,
			"calm tick %d, %d columns at the last step" % [t, reached])
	w.remove_source(8, 32)
	var back := _settle(3000)
	st = w.get_stats()
	check("%d cm: cut off, the stream dries back" % cm, back > 0 and int(st.fed_columns) == 0 and int(st.wet_columns) == 0,
			"%d ticks, %d fed columns left" % [back, st.fed_columns])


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


func _run() -> void:
	w = VoxelWater.new()
	for c in SIZES:
		_bucket(c)
		_pit(c)
		_stream(c)
		_worker(c)
	var st: Dictionary = w.get_stats()
	note("columns refused for want of a third span (last run): %d" % st.overflow_refused)
