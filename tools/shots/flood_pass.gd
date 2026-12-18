extends Node

## The P5 gate (Docs/WaterPlan.md step 5): a dam breach floods a valley with no frame over 20 ms.
## After the rings are built: the flattest 24 x 24 m within 60 m of the spawn that has lower ground
## beside it is found; a rock platform is laid there with walls 5 m high, and 22 x 22 x 4 m of water
## (about 1,900 m^3, finite: the pipes, WaterPlan section 10) is poured into it. When it is calm, the
## middle 10 m of the downhill wall (the dam) is cut away, and the flood runs down the slope for 40 s
## with the water on its worker at 10 Hz, as in play, the camera beside the dam. Uncapped with
## --no-vsync. Frame times, GPU ms of the march and the water pass, the water's uploads, its ticks.
## Checks:
##   - a site is found, and the reservoir holds (calm, no water outside its walls);
##   - the flood runs: its front is 15 m past the dam at 10 s;
##   - no frame over 20 ms in the 40 s after the breach (the gate; the frames after a picture, a read
##     of the water's spans for the front or of its stats once a second, a shot pass's own read-backs,
##     are counted apart);
##   - the water's busiest tick fits its 10 Hz worker (under 100 ms);
##   - the flood is drawn (the picture at 10 s is water where it runs);
##   - the breach pours over the platform's edge: at 2 s columns at its foot have water falling in
##     (motion words, WaterPlan section 11: drawn as falling sheets with foam);
##   - the volume is conserved (added = finite + dried + displaced + absorbed).
## Pictures: shots/flood_<when>.png; after the timed part, close-ups shots/flood_falls.png, flood_falls_up.png. Settings defaults, never saved.
##     godot --path . res://scenes/rings.tscn -- --flood --no-vsync
## (worktree with override.cfg).

const FLOOD_S := 40.0
const HALF := 12.0      # the platform's half width (m)
const WALL_H := 5.0
const WATER_H := 4.0

var scene: RingScene
var _checks := 0
var _failed := 0


func _ready() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool, detail: String = "") -> bool:
	_checks += 1
	_failed += 0 if ok else 1
	print("[flood] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])
	return ok


func _frame() -> void:
	scene.physics.update(scene.camera.global_position, false, 4.0)
	await get_tree().process_frame


func _shot(name: String) -> Image:
	var img := get_viewport().get_texture().get_image()
	img.save_png("res://shots/flood_%s.png" % name)
	return img


func _region(img: Image, fx: float, fy: float) -> Color:
	var c := Color(0, 0, 0)
	var x0 := int(img.get_width() * fx)
	var y0 := int(img.get_height() * fy)
	for dy in range(-4, 5):
		for dx in range(-4, 5):
			c += img.get_pixel(clampi(x0 + dx, 0, img.get_width() - 1), clampi(y0 + dy, 0, img.get_height() - 1))
	return c / 81.0


## Frames until the rings and the simulation region have caught up (or `max_s`).
func _settle_world(max_s: float) -> float:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < max_s * 1000.0:
		await _frame()
		var rs: Dictionary = scene.world.get_stats()
		var ss: Dictionary = scene.world.get_sim_stats()
		if int(rs.rings_ready) == int(rs.rings) and int(rs.jobs_pending) == 0 and bool(ss.get("ready", true)) and int(ss.get("building", 0)) == 0:
			break
	return (Time.get_ticks_msec() - t0) / 1000.0


## The water's stats once its worker is idle (frames go on meanwhile).
func _water_stats() -> Dictionary:
	while true:
		var st: Dictionary = scene.water.get_stats()
		if not bool(st.get("busy", false)):
			return st
		await _frame()
	return {}


## The flattest footprint near the spawn with ground at least 3 m lower 20-40 m off one side, above the
## sea. Returns [centre (x, z), downhill direction (unit x or z), min ground, max ground] or [].
func _find_site() -> Array:
	var w := scene.world
	var sea: float = scene.water.get_sea_level()
	var best := []
	var best_range := INF
	for gz in range(-8, 9):
		for gx in range(-8, 9):
			var c := Vector2(gx * 8.0, gz * 8.0)
			if c.length() > 64.0:
				continue
			var lo := INF
			var hi := -INF
			for sz in 7:
				for sx in 7:
					var h: float = w.terrain_height(c.x - HALF + sx * 4.0, c.y - HALF + sz * 4.0)
					lo = minf(lo, h)
					hi = maxf(hi, h)
			if lo < sea + 3.0 or hi - lo >= best_range:
				continue
			for d in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
				var side := Vector2(d.y, d.x)
				var drop := INF
				for k in [-6.0, 0.0, 6.0]:
					var p: Vector2 = c + d * 30.0 + side * k
					drop = minf(drop, lo - w.terrain_height(p.x, p.y))
				if drop >= 3.0:
					best = [c, d, lo, hi]
					best_range = hi - lo
					break
	return best


## Metres the flood got past the dam line, along `d`, within 15 m of the breach's axis (a read-back of
## the water's spans: fine in a shot pass, never in play).
func _front(c: Vector2, d: Vector2, cols: int) -> float:
	var dam := c + d * HALF
	var far := dam + d * 100.0
	var side := Vector2(d.y, d.x) * 15.0
	var a := dam - side
	var b := far + side
	var lo := Vector2(minf(a.x, b.x), minf(a.y, b.y)) / 0.05
	var hi := Vector2(maxf(a.x, b.x), maxf(a.y, b.y)) / 0.05
	var s: PackedInt32Array = scene.water.spans_in(floori(lo.x), floori(lo.y), ceili(hi.x), ceili(hi.y))
	var best := 0.0
	for k in range(0, s.size(), 6):
		var p := (Vector2(s[k], s[k + 1]) + Vector2(0.5, 0.5)) * float(cols) * 0.05
		best = maxf(best, (p - dam).dot(d))
	return best


## Columns within 8 m past the dam line (12 m either side of the breach's axis) with water falling in
## over an edge, and the highest fall (m) (motion words; worker idle).
func _falls(c: Vector2, d: Vector2, cols: int) -> Array:
	var dam := c + d * HALF
	var side := Vector2(d.y, d.x) * 12.0
	var a := dam - side - d * 1.0
	var b := dam + d * 8.0 + side
	var lo := Vector2(minf(a.x, b.x), minf(a.y, b.y)) / 0.05
	var hi := Vector2(maxf(a.x, b.x), maxf(a.y, b.y)) / 0.05
	var s: PackedInt32Array = scene.water.spans_in(floori(lo.x), floori(lo.y), ceili(hi.x), ceili(hi.y))
	var n := 0
	var h := 0
	var seen := {}
	for k in range(0, s.size(), 6):
		var key := Vector2i(s[k], s[k + 1])
		if seen.has(key):
			continue
		seen[key] = true
		var m: int = scene.water.debug_motion(key)
		if m > 0 and (m & 15) != 0:
			n += 1
			h = maxi(h, (m >> 4) & 255)
	return [n, h * 0.05]


func _pct(a: Array, q: float) -> float:
	if a.is_empty():
		return 0.0
	var s := a.duplicate()
	s.sort()
	return s[mini(s.size() - 1, int(s.size() * q))]


func _mean(a: Array) -> float:
	var t := 0.0
	for v in a:
		t += v
	return t / maxf(1.0, a.size())


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	scene.renderer.set_gather_stats(true)
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	while scene.loading:
		await get_tree().process_frame
	var w := scene.world
	var water := scene.water
	var st0: Dictionary = await _water_stats()
	var cols: int = st0.column_vox
	print("[flood] %d cm columns, GPU %s" % [cols * 5, RenderingServer.get_video_adapter_name()])

	var site := _find_site()
	if not _check("a site: a flat 24 x 24 m with ground 3 m lower beside it, within 64 m of the spawn", site.size() == 4):
		print("[flood] %d checks, %d failed: FAIL" % [_checks, _failed])
		get_tree().quit(1)
		return
	var c: Vector2 = site[0]
	var d: Vector2 = site[1]
	var gmin: float = site[2]
	var gmax: float = site[3]
	# The platform's top: over every ground point in it (sampled every metre).
	var top := gmax
	for sz in 25:
		for sx in 25:
			top = maxf(top, w.terrain_height(c.x - HALF + sx, c.y - HALF + sz))
	top = snappedf(top + 0.25, 0.05)
	print("[flood] site %s, downhill %s, ground %.1f..%.1f m, platform top %.2f m" % [c, d, gmin, gmax, top])
	var rock := VoxelRings.make_value(Color(0.5, 0.47, 0.42), 3)
	var lo3 := Vector3(c.x - HALF, gmin - 1.0, c.y - HALF)
	w.edit_box(lo3, Vector3(c.x + HALF, top, c.y + HALF), 1, rock)
	# The walls, 1 m thick; the clear space over the platform above them.
	w.edit_box(Vector3(c.x - HALF, top, c.y - HALF), Vector3(c.x + HALF, top + WALL_H, c.y + HALF), 1, rock)
	w.edit_box(Vector3(c.x - HALF + 1.0, top, c.y - HALF + 1.0), Vector3(c.x + HALF - 1.0, top + WALL_H + 10.0, c.y + HALF - 1.0), 0, 0)
	var dam := c + d * (HALF - 0.5)  # the middle of the dam wall
	var side := Vector2(d.y, d.x)
	var eye2 := dam + side * 26.0 + d * 4.0
	var eye := Vector3(eye2.x, top + 14.0, eye2.y)
	var look2 := dam + d * 16.0
	scene.camera.look_from(eye, Vector3(look2.x, top - 3.0, look2.y))
	var waited := await _settle_world(60.0)
	print("[flood] the world caught up with the platform in %.1f s" % waited)
	while not water.poll():
		await _frame()
	var units := water.pour_box(Vector3(c.x - HALF + 1.0, top, c.y - HALF + 1.0), Vector3(c.x + HALF - 1.0, top + WATER_H, c.y + HALF - 1.0))
	print("[flood] poured %d units (%.0f m^3)" % [units, units * cols * cols * 0.05 * 0.05 * 0.05])
	# Calm: no active column (it was poured as it rests).
	var t0 := Time.get_ticks_msec()
	var calm := false
	while Time.get_ticks_msec() - t0 < 30000:
		var st: Dictionary = await _water_stats()
		if int(st.ticks) > int(st0.ticks) + 5 and int(st.active) == 0:
			calm = true
			break
		for i in 10:
			await _frame()
	var outside := 0
	var ring := scene.water.spans_in(floori((c.x - HALF - 20.0) / 0.05), floori((c.y - HALF - 20.0) / 0.05), ceili((c.x + HALF + 20.0) / 0.05), ceili((c.y + HALF + 20.0) / 0.05))
	for k in range(0, ring.size(), 6):
		var p := (Vector2(ring[k], ring[k + 1]) + Vector2(0.5, 0.5)) * float(cols) * 0.05
		if absf(p.x - c.x) > HALF - 1.0 or absf(p.y - c.y) > HALF - 1.0:
			outside += 1
	for i in 20:
		await _frame()
	_shot("full")
	_check("the reservoir holds: calm, no water outside its walls", calm and outside == 0 and units > 0,
			"calm %s after %.1f s, %d columns outside" % [calm, (Time.get_ticks_msec() - t0) / 1000.0, outside])

	# The breach: the dam's middle 10 m, down to the platform.
	var st_b: Dictionary = await _water_stats()
	var a2 := dam - side * 5.0 - d * 0.6
	var b2 := dam + side * 5.0 + d * 0.6
	var dt := []
	var march := []
	var wgpu := []
	var ups := []
	var slots_max := 0
	var far_max := 0
	var apart := []  # frames with a picture or a read-back (a shot pass's own)
	var samples := []  # [s, active, processed, flow nodes, substeps, tick ms]
	var front := {}
	var falls := {}
	var shots := {2.0: "2s", 10.0: "10s", 20.0: "20s", 40.0: "40s"}
	var mid10 := Color()
	var next_sample := 1.0
	var readback := false
	w.edit_box(Vector3(minf(a2.x, b2.x), top, minf(a2.y, b2.y)), Vector3(maxf(a2.x, b2.x), top + WALL_H + 1.0, maxf(a2.y, b2.y)), 0, 0)
	var prev := Time.get_ticks_usec()
	var elapsed := 0.0
	while elapsed < FLOOD_S:
		await _frame()
		var now := Time.get_ticks_usec()
		var f := (now - prev) / 1000.0
		prev = now
		elapsed += f / 1000.0
		if readback:
			apart.append(f)
			readback = false
		else:
			dt.append(f)
		var r: Dictionary = scene.renderer.get_stats()
		march.append(r.march_gpu_ms)
		wgpu.append(r.get("water_gpu_ms", 0.0))
		ups.append(r.get("water_upload_bytes", 0))
		slots_max = maxi(slots_max, int(r.get("water_slots", 0)))
		far_max = maxi(far_max, int(r.get("water_far_tiles", 0)))
		if elapsed >= next_sample:
			# Once a second, when the worker is idle (its stats are read on this thread and count every
			# wet column: a frame with it is counted apart).
			var st: Dictionary = water.get_stats()
			if not bool(st.get("busy", false)):
				samples.append([elapsed, st.active, st.processed_last, st.flow_nodes_last, st.flow_moving_last, st.films_waiting_last, st.flow_substeps_last, st.tick_ms_last])
				next_sample += 1.0
				readback = true
		for at in shots.keys():
			if elapsed >= at and not front.has(at):
				var img := _shot(shots[at])
				if at == 10.0:
					mid10 = _region(img, 0.5, 0.62)
				# The spans are read with the worker idle: the frames waited are ordinary ones, but the first
				# carries the picture.
				var first := true
				while not water.poll():
					await _frame()
					var n2 := Time.get_ticks_usec()
					var f2 := (n2 - prev) / 1000.0
					prev = n2
					elapsed += f2 / 1000.0
					if first:
						apart.append(f2)
					else:
						dt.append(f2)
					first = false
				front[at] = _front(c, d, cols)
				falls[at] = _falls(c, d, cols)
				readback = true
	var st1: Dictionary = await _water_stats()
	# Close-ups of the breach after the timed 40 s (the camera moves: not part of the gate): from the
	# foot of the dam beside the outflow, and from downstream looking back up at it.
	var foot := dam + d * 7.0 + side * 9.0
	scene.camera.look_from(Vector3(foot.x, top + 1.5, foot.y), Vector3(dam.x, top - 0.5, dam.y))
	for i in 30:
		await _frame()
	_shot("falls")
	var below := dam + d * 14.0 + side * 2.0
	scene.camera.look_from(Vector3(below.x, top + 2.0, below.y), Vector3(dam.x, top, dam.y))
	for i in 30:
		await _frame()
	_shot("falls_up")
	var over := [0, 0, 0]
	for v in dt:
		over[0] += 1 if v > 16.7 else 0
		over[1] += 1 if v > 20.0 else 0
		over[2] += 1 if v > 33.4 else 0
	print("[flood] %.0f s after the breach, %d frames (+%d apart): frame mean %.2f ms, p99 %.2f, max %.2f; over 16.7 ms %d, over 20 ms %d, over 33 ms %d; apart: max %.1f ms" % [
			FLOOD_S, dt.size(), apart.size(), _mean(dt), _pct(dt, 0.99), dt.max() if dt.size() > 0 else 0.0, over[0], over[1], over[2], apart.max() if apart.size() > 0 else 0.0])
	print("[flood] GPU ms: march mean %.2f, max %.2f; water pass mean %.3f, max %.3f; water uploads %.1f MB, max %.0f KB a frame; up to %d tiles drawn (%d far)" % [
			_mean(march), march.max(), _mean(wgpu), wgpu.max(), _sum(ups) / 1e6, ups.max() / 1024.0, slots_max, far_max])
	var ticks := int(st1.ticks) - int(st_b.ticks)
	var tick_mean := (float(st1.tick_ms_total) - float(st_b.tick_ms_total)) / maxf(1.0, ticks)
	print("[flood] water: %d ticks, %.2f ms mean, busiest %.2f ms (since create); pipes %.2f ms a tick" % [
			ticks, tick_mean, float(st1.tick_ms_max), (float(st1.flow_ms_total) - float(st_b.flow_ms_total)) / maxf(1.0, ticks)])
	print("[flood] the tick's split (ms a tick): decide %.2f, dry %.2f, level %.2f; pipes: build %.2f, substeps %.2f, fixes %.2f, write %.2f" % [
			(float(st1.decide_ms_total) - float(st_b.decide_ms_total)) / maxf(1.0, ticks), (float(st1.dry_ms_total) - float(st_b.dry_ms_total)) / maxf(1.0, ticks),
			(float(st1.level_ms_total) - float(st_b.level_ms_total)) / maxf(1.0, ticks), (float(st1.flow_build_ms_total) - float(st_b.flow_build_ms_total)) / maxf(1.0, ticks),
			(float(st1.flow_sub_ms_total) - float(st_b.flow_sub_ms_total)) / maxf(1.0, ticks), (float(st1.flow_fix_ms_total) - float(st_b.flow_fix_ms_total)) / maxf(1.0, ticks),
			(float(st1.flow_write_ms_total) - float(st_b.flow_write_ms_total)) / maxf(1.0, ticks)])
	for s in samples:
		if int(s[0]) % 5 == 0 or s == samples[0]:
			print("[flood]   t %4.1f s: %d active, %d processed, %d pipe nodes (%d moving), %d films waiting to dry, %d substeps, tick %.2f ms" % s)
	var fronts := []
	for at in [2.0, 10.0, 20.0, 40.0]:
		fronts.append("%.0f s %.1f m" % [at, front.get(at, -1.0)])
	print("[flood] front past the dam: %s" % ", ".join(fronts))
	for at in [2.0, 10.0, 20.0, 40.0]:
		var fa: Array = falls.get(at, [0, 0.0])
		print("[flood]   falls at the dam's foot at %.0f s: %d columns, highest %.2f m" % [at, fa[0], fa[1]])
	var sum := int(st1.units_finite) + int(st1.units_dried) + int(st1.units_displaced) + int(st1.units_absorbed)
	print("[flood] water at the end: %s" % st1)
	_check("the flood runs: its front is 15 m past the dam at 10 s", float(front.get(10.0, 0.0)) >= 15.0, "%.1f m" % front.get(10.0, 0.0))
	_check("no frame over 20 ms in the %.0f s after the breach (the gate)" % FLOOD_S, over[1] == 0 and dt.size() > 0,
			"%d of %d frames, max %.2f ms, p99 %.2f" % [over[1], dt.size(), dt.max() if dt.size() > 0 else 0.0, _pct(dt, 0.99)])
	_check("the water's busiest tick fits its 10 Hz worker (under 100 ms)", float(st1.tick_ms_max) < 100.0, "%.1f ms" % st1.tick_ms_max)
	_check("the flood is drawn: water where it runs at 10 s (blue over red), %d tiles" % slots_max,
			mid10.b > mid10.r + 0.03 and slots_max > 0, "%s" % mid10)
	var f2: Array = falls.get(2.0, [0, 0.0])
	_check("the breach pours over the platform's edge: water falling in at its foot at 2 s", f2[0] > 0 and f2[1] >= 0.25,
			"%d columns, highest %.2f m" % [f2[0], f2[1]])
	_check("the volume is conserved", sum == int(st1.units_added), "%d of %d" % [sum, st1.units_added])
	print("[flood] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)


func _sum(a: Array) -> float:
	var t := 0.0
	for v in a:
		t += v
	return t
