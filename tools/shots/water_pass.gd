extends Node

## Water, seen (Docs/WaterPlan.md step 2). After the rings are built: a pond 6 x 6 m and 1.5 m deep is
## dug 14 m in front of the camera (on a slab, so no cave drains it) and filled 1 m deep; a cubic metre
## is spilled on the ground beside it; a spring is put 4 m up the slope. The water runs on its worker
## at 10 Hz as in play. Pictures (shots/water_<view>_<cm>cm.png) from above, at a grazing angle, with
## the normals view, and looking away; GPU ms of the march and of the water pass, uncapped with
## --no-vsync. Checks (pictures are a read-back: fine in a shot pass, never in play):
##   - the water pass runs and the pond's tile is uploaded;
##   - the pixel at the pond's middle is water: bluer than the ground there was;
##   - the water pass costs under 0.5 ms with the pond in view (WaterPlan risk 2), and the rest of the
##     frame is not slowed: looking away it costs next to nothing.
## Step 4: the pond seen from 65 m is still water (the tile table reaches 100 m). Section 13: from
## 230 m (past the table and the simulation region) it is still water, from its tile's far summary,
## under 0.5 ms. The generated sea (terrain_gen.h SEA_LEVEL): from the spawn's mountain (the sea far below),
## then at the nearest coast (a teleport; the rings and the simulation region are waited for):
##   - looking out to sea, the middle of the picture is water, and it costs under 0.5 ms;
##   - with the camera under the sea level over the sea bed, the picture is tinted (blue-green);
##   - a trench dug from the shore below the sea level fills with sea water up to the level;
##   - T (RingScene.go_to_sea) from the mountain puts the player on the nearest beach, the sea ahead;
##     the position readout's text shows the position and the sea level (`--hud` shows it in the
##     pictures too).
## Settings defaults, never saved.
##     godot --path . res://scenes/rings.tscn -- --water [--no-vsync] [--water-cols=8]
## (worktree with override.cfg).

var scene: RingScene
var _checks := 0
var _failed := 0
var _cm := 20


func _ready() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool, detail: String = "") -> bool:
	_checks += 1
	_failed += 0 if ok else 1
	print("[water] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])
	return ok


func _frame() -> void:
	scene.physics.update(scene.camera.global_position, false, 4.0)
	await get_tree().process_frame


func _shot(name: String) -> Image:
	var img := get_viewport().get_texture().get_image()
	img.save_png("res://shots/water_%s_%dcm.png" % [name, _cm])
	return img


## Mean GPU ms of the march and the water pass over `n` frames.
func _measure(n: int) -> Vector2:
	var m := 0.0
	var wv := 0.0
	for i in n:
		await _frame()
		var r: Dictionary = scene.renderer.get_stats()
		m += float(r.march_gpu_ms)
		wv += float(r.get("water_gpu_ms", 0.0))
	return Vector2(m / n, wv / n)


func _centre(img: Image) -> Color:
	var c := Color(0, 0, 0)
	var w := img.get_width()
	var h := img.get_height()
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			c += img.get_pixel(w / 2 + dx, h / 2 + dy)
	return c / 49.0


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


func _sea() -> void:
	var water := scene.water
	var sea_m: float = water.get_sea_level()
	print("[water] sea level %.2f m" % sea_m)
	var coast := scene.find_coast(Vector3.ZERO)
	if not _check("a coast is found near the spawn", coast.size() == 2):
		return
	var land: Vector3 = coast[0]
	var out: Vector3 = coast[1]
	# From over the spawn's mountain: the sea far below, toward that coast.
	var spawn := Vector3(0.0, scene.world.terrain_height(0.0, 0.0) + 40.0, 0.0)
	scene.camera.look_from(spawn, out)
	for i in 30:
		await _frame()
	_shot("sea_far")
	var gpu_far := await _measure(120)
	var eye := Vector3(land.x, maxf(land.y, sea_m) + 3.0, land.z)
	scene.camera.look_from(eye, Vector3(out.x, sea_m, out.z))
	var waited := await _settle_world(60.0)
	print("[water] coast at %s (sea %s): the world caught up in %.1f s" % [land, out, waited])
	for i in 30:
		await _frame()
	var img := _shot("coast")
	var mid := _centre(img)
	var gpu_coast := await _measure(120)
	# Under the sea: 1 m under the level over the sea bed, looking along it.
	var deep := out
	deep.y = sea_m - 1.0
	var dir := (out - land).normalized()
	scene.camera.look_from(deep, deep + dir * 10.0 + Vector3(0.0, -0.5, 0.0))
	for i in 30:
		await _frame()
	var under := _centre(_shot("sea_under"))
	var swim: float = water.surface_at(deep - Vector3(0.0, 0.8, 0.0), 1.8)
	var swim_want: float = water.get_sea_surface(deep.x, deep.z)
	# Section 18: the waves, seen from 2.5 m over the sea; the surface over one point for 2 s.
	scene.camera.look_from(Vector3(deep.x, sea_m + 2.5, deep.z), Vector3(deep.x, sea_m, deep.z) + dir * 25.0)
	var wave_lo := INF
	var wave_hi := -INF
	var tw := Time.get_ticks_msec()
	while Time.get_ticks_msec() - tw < 2000:
		await _frame()
		var hs: float = water.get_sea_surface(deep.x, deep.z) - sea_m
		wave_lo = minf(wave_lo, hs)
		wave_hi = maxf(wave_hi, hs)
	_shot("sea_waves")
	var gpu_waves := await _measure(120)
	# The shore on the line out to sea: the first generated column under the level.
	var shore := land
	for k in 400:
		shore = land + dir * (0.25 * k)
		if VoxCore.gen_height(scene.SEED, floori(shore.x / 0.05), floori(shore.z / 0.05), 0) < roundi(sea_m / 0.05):
			break
	# Section 21: the waves run up the beach. Looking down at the shore line from 3 m, two pictures
	# 1.5 s apart: the water's edge moves over the sand (the swell's crests and troughs).
	var side := Vector3(-dir.z, 0.0, dir.x)
	scene.camera.look_from(Vector3(shore.x, sea_m + 3.0, shore.z) - dir * 3.0 + side * 2.0, Vector3(shore.x, sea_m, shore.z) + dir * 1.0)
	for i in 30:
		await _frame()
	var beach_a := _shot("beach_a")
	var tb := Time.get_ticks_msec()
	while Time.get_ticks_msec() - tb < 1500:
		await _frame()
	var beach_b := _shot("beach_b")
	var swash := 0.0
	for y in range(beach_a.get_height() / 4, beach_a.get_height() * 3 / 4, 8):
		for x in range(beach_a.get_width() / 4, beach_a.get_width() * 3 / 4, 8):
			var ca := beach_a.get_pixel(x, y)
			var cb := beach_b.get_pixel(x, y)
			swash += absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)
	swash /= float((beach_a.get_height() / 2 / 8) * (beach_a.get_width() / 2 / 8))
	# A trench along that line, 1.5 m wide, its floor 1 m under the sea level: boxes stepping 1 m from
	# 6 m inland to 2 m out.
	for k in range(-6, 3):
		var c := shore + dir * float(k)
		scene.world.edit_box(Vector3(c.x - 0.75, sea_m - 1.0, c.z - 0.75), Vector3(c.x + 0.75, sea_m + 8.0, c.z + 0.75), 0, 0)
	var inland := shore - dir * 4.0
	scene.camera.look_from(inland + Vector3(-dir.z * 5.0, 5.0, dir.x * 5.0), shore)
	var t_wait := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_wait < 8000:
		await _frame()
	_shot("sea_trench")
	var vx := floori(inland.x / 0.05)
	var vz := floori(inland.z / 0.05)
	var spans := water.spans_in(vx - 10, vz - 10, vx + 10, vz + 10)
	var sea_vox := roundi(sea_m / 0.05)
	var full := 0
	var n := 0
	for k in range(0, spans.size(), 6):
		n += 1
		full += 1 if spans[k + 4] == 2 and spans[k + 2] + spans[k + 3] == sea_vox else 0
	print("[water] sea stats %s" % water.get_stats())
	print("[water] GPU ms (march, water): sea far %.2f, %.3f; coast %.2f, %.3f" % [gpu_far.x, gpu_far.y, gpu_coast.x, gpu_coast.y])
	_check("looking out to sea, the middle is water (blue over red)", mid.b > mid.r + 0.03, "%s" % mid)
	_check("the sea costs under 0.5 ms (from the mountain, at the coast)", gpu_far.y < 0.5 and gpu_coast.y < 0.5,
			"%.3f far, %.3f coast" % [gpu_far.y, gpu_coast.y])
	_check("under the sea the picture is tinted (blue-green over red)", under.g > under.r and under.b > under.r, "%s" % under)
	_check("swimming finds the sea's surface there (never simulated): the level and the waves", absf(swim - swim_want) < 0.01 and absf(swim - sea_m) <= water.sea_waves + 0.001,
			"%.3f m (the sea there %.3f, level %.1f)" % [swim, swim_want, sea_m])
	_check("the sea has waves: the surface over a point moves (over 10 cm in 2 s, within the %.1f m set)" % water.sea_waves,
			wave_hi - wave_lo > 0.1 and wave_hi <= water.sea_waves + 0.001 and wave_lo >= -water.sea_waves - 0.001,
			"%.2f..%.2f m" % [wave_lo, wave_hi])
	_check("the sea with waves close by costs under 0.5 ms", gpu_waves.y < 0.5, "%.3f ms" % gpu_waves.y)
	_check("the waves run up the beach: the shore moves between two pictures 1.5 s apart", swash > 0.04, "mean change %.3f" % swash)
	_check("a trench dug from the shore fills with sea up to the level", n > 0 and full == n, "%d of %d spans 4 m inland" % [full, n])
	# T: back on the mountain, then to the nearest beach: standing on land, the sea just ahead.
	scene.camera.look_from(spawn, spawn + Vector3(10.0, 0.0, 10.0))
	var went: bool = scene.go_to_sea()
	await _settle_world(60.0)
	for i in 60:
		await _frame()
	var feet: Vector3 = scene.physics.get_player_position()
	var ahead: Vector3 = feet - scene.camera.global_basis.z.slide(Vector3.UP).normalized() * 6.0
	var sea_v := roundi(sea_m / 0.05)
	var on_land: bool = VoxCore.gen_height(scene.SEED, floori(feet.x / 0.05), floori(feet.z / 0.05), 0) >= sea_v
	var sea_ahead: bool = VoxCore.gen_height(scene.SEED, floori(ahead.x / 0.05), floori(ahead.z / 0.05), 0) < sea_v
	_shot("t_beach")
	_check("T takes the player to the nearest beach, the sea just ahead", went and scene.player.walking and on_land and sea_ahead and feet.y > sea_m - 0.5,
			"feet %s, on land %s, sea 6 m ahead %s" % [feet, on_land, sea_ahead])
	var hud: String = scene.hud_text()
	_check("the position readout shows where you are and the sea level", hud.contains("x %.1f" % scene.camera.global_position.x) and hud.contains("sea level 180 m") and hud.contains("went to the sea"), hud.replace("\n", " | "))
	while not water.poll():
		await _frame()
	var ov: String = scene.overlay.text()
	_check("the F1 overlay's water line shows the sea", ov.contains("sea level 180 m"), ov.substr(ov.find("water:"), 140))


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	scene.renderer.set_gather_stats(true)
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var cols := 4
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--water-cols="):
			cols = clampi(int(a.substr(13)), 2, 8)
	_cm = cols * 5
	while scene.loading:
		await get_tree().process_frame
	var w := scene.world
	var water := scene.water
	water.create(cols, 20000)
	var t := Vector3(14.0, 0.0, 0.0)
	t.y = w.terrain_height(t.x, t.z)
	var above := t + Vector3(-7.0, 9.0, -7.0)
	scene.camera.look_from(above, t)
	for i in 60:
		await _frame()
	var before := _centre(_shot("ground"))

	# The pond: a slab, then the pit, then 1 m of water in it.
	var rock := VoxelRings.make_value(Color(0.5, 0.47, 0.42), 3)
	var floor_y := t.y - 1.5
	w.edit_box(t + Vector3(-3.5, -2.5, -3.5), Vector3(t.x + 3.5, floor_y, t.z + 3.5), 1, rock)
	w.edit_box(Vector3(t.x - 3.0, floor_y, t.z - 3.0), Vector3(t.x + 3.0, t.y + 3.0, t.z + 3.0), 0, 0)
	for i in 30:
		await _frame()
	# Pour when the worker is idle (ticks only start from the main thread's frame), so the count returns.
	while not water.poll():
		await _frame()
	var units := water.pour_box(Vector3(t.x - 3.0, floor_y, t.z - 3.0), Vector3(t.x + 3.0, floor_y + 1.0, t.z + 3.0))
	# A spill beside it and a spring up the slope.
	var s := t + Vector3(0.0, 0.0, 6.0)
	s.y = w.terrain_height(s.x, s.z)
	water.pour_box(s + Vector3(-0.5, 0.5, -0.5), s + Vector3(0.5, 1.5, 0.5))
	var g := t + Vector3(-4.0, 0.0, 7.0)
	g.y = w.terrain_height(g.x, g.z)
	water.add_source(floori(g.x / 0.05), floori(g.z / 0.05), floori(g.y / 0.05) + 4)
	var t_wait := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_wait < 5000:  # 5 s: ~50 water ticks at 10 Hz
		await _frame()
	var st: Dictionary = water.get_stats()
	var r: Dictionary = scene.renderer.get_stats()
	print("[water] %d cm columns: pond %d units; water %s" % [_cm, units, st])
	var img := _shot("above")
	var after := _centre(img)
	var gpu_above := await _measure(120)
	scene.camera.look_from(t + Vector3(-9.0, 1.6, -2.0), t + Vector3(2.0, 0.6, 1.0))
	for i in 20:
		await _frame()
	_shot("grazing")
	var gpu_grazing := await _measure(120)
	# Section 16: a splash in the pond's middle (as a body or the player falling in makes it): a crown of
	# spray, a jet, rings running out; the water under it pushed out to a ring.
	scene.camera.look_from(t + Vector3(-5.0, 1.6, -2.0), t + Vector3(0.0, -0.4, 0.0))
	for i in 20:
		await _frame()
	var calm := _centre(_shot("splash_before"))
	water.splash(Vector3(t.x, floor_y + 1.0, t.z), 0.4, 7.0, 0.1)
	var ts := Time.get_ticks_msec()
	while Time.get_ticks_msec() - ts < 300:
		await _frame()
	var spl := _centre(_shot("splash"))
	var gpu_splash := await _measure(60)
	while Time.get_ticks_msec() - ts < 700:
		await _frame()
	_shot("splash_ring")
	while Time.get_ticks_msec() - ts < 1300:
		await _frame()
	_shot("splash_rings")
	# Section 17: the bucket drawn, full, then pouring (its view is forced on: the camera is scripted).
	var bv: BucketView = scene.edit_tool.bucket_view
	var no_bucket := _shot("bucket_none")
	scene.edit_tool.bucket_units = water.get_bucket_units()
	bv.force_visible = true
	for i in 10:
		await _frame()
	var with_bucket := _shot("bucket")
	bv.pour()
	var tp := Time.get_ticks_msec()
	while Time.get_ticks_msec() - tp < 450:
		await _frame()
	_shot("bucket_pour")
	bv.force_visible = false
	scene.edit_tool.bucket_units = 0
	var bpx := Vector2i(int(no_bucket.get_width() * 0.72), int(no_bucket.get_height() * 0.82))
	var bdiff := 0.0
	for dy in range(-20, 21, 4):
		for dx in range(-20, 21, 4):
			var c0 := no_bucket.get_pixel(bpx.x + dx, bpx.y + dy)
			var c1 := with_bucket.get_pixel(bpx.x + dx, bpx.y + dy)
			bdiff += absf(c0.r - c1.r) + absf(c0.g - c1.g) + absf(c0.b - c1.b)
	bdiff /= 121.0
	# Step 3: under the pond's surface, and the spring's stream (it runs toward the nearest drop).
	scene.camera.look_from(Vector3(t.x - 2.0, floor_y + 0.5, t.z), Vector3(t.x + 3.0, floor_y + 0.4, t.z))
	for i in 10:
		await _frame()
	_shot("under")
	# Section 14: looking up from the pond's floor (the surface from below: the sky in Snell's window).
	scene.camera.look_from(Vector3(t.x - 2.5, floor_y + 0.3, t.z - 1.0), Vector3(t.x + 0.5, floor_y + 3.5, t.z + 0.5))
	for i in 10:
		await _frame()
	_shot("under_up")
	scene.camera.look_from(g + Vector3(-3.0, 4.0, -3.0), g + Vector3(1.0, -1.0, 1.0))
	for i in 10:
		await _frame()
	_shot("spring")
	scene.renderer.set_debug_view(2)
	for i in 4:
		await _frame()
	_shot("normals")
	scene.renderer.set_debug_view(0)
	scene.camera.look_from(t + Vector3(-7.0, 3.0, -7.0), t + Vector3(-60.0, 0.0, -40.0))
	for i in 20:
		await _frame()
	_shot("away")
	var gpu_away := await _measure(120)
	# Step 4: the pond from 65 m (past the old 16 x 16 tile window, ~25 m: now the 205 m table).
	scene.camera.look_from(t + Vector3(-45.0, 30.0, -35.0), t)
	for i in 20:
		await _frame()
	var far := _centre(_shot("pond_far"))
	r = scene.renderer.get_stats()
	print("[water] GPU ms (march, water): above %.2f, %.3f; grazing %.2f, %.3f; away %.2f, %.3f; internal %s" % [
			gpu_above.x, gpu_above.y, gpu_grazing.x, gpu_grazing.y, gpu_away.x, gpu_away.y, r.internal_size])
	_check("the water pass runs and the pond's tile is uploaded", bool(r.get("water_pipeline", false)) and int(r.get("water_slots", 0)) >= 1,
			"%d tiles with water" % int(r.get("water_slots", 0)))
	_check("the pond's middle is drawn as water (bluer than the ground was)",
			after.b > after.r and after.b - after.r > before.b - before.r + 0.05,
			"before %s, after %s" % [before, after])
	_check("the water pass costs under 0.5 ms with the pond in view", gpu_above.y < 0.5 and gpu_grazing.y < 0.5,
			"%.3f above, %.3f grazing" % [gpu_above.y, gpu_grazing.y])
	_check("looking away it costs next to nothing (under 0.1 ms)", gpu_away.y < 0.1, "%.3f ms" % gpu_away.y)
	_check("a splash is drawn: spray whitens the view of its middle", spl.r + spl.g + spl.b > calm.r + calm.g + calm.b + 0.15,
			"%s before, %s at 0.3 s" % [calm, spl])
	_check("the water pass with a splash costs under 0.5 ms", gpu_splash.y < 0.5, "%.3f ms" % gpu_splash.y)
	_check("the bucket is drawn in view, bottom right", bdiff > 0.15, "mean change %.3f around %s" % [bdiff, bpx])
	_check("the pond is drawn from 65 m (simulated water past the old 25 m window)", far.b > far.r + 0.03, "%s" % far)
	# Section 13: from 230 m the pond is past the table (its window ~100 m) and the simulation region:
	# frozen water, drawn from its tile's summary.
	scene.camera.look_from(t + Vector3(-125.0, 170.0, -100.0), t)
	var t_far := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_far < 3000:
		await _frame()
	var far2 := _centre(_shot("pond_230m"))
	var gpu_far2 := await _measure(120)
	r = scene.renderer.get_stats()
	print("[water] from 230 m: %d far tiles, %d near tiles; GPU ms march %.2f, water %.3f" % [
			int(r.get("water_far_tiles", 0)), int(r.get("water_slots", 0)), gpu_far2.x, gpu_far2.y])
	_check("the pond is drawn from 230 m, past the table (its tile's far summary)", int(r.get("water_far_tiles", 0)) >= 1 and far2.b > far2.r + 0.03,
			"%d far tiles, %s" % [int(r.get("water_far_tiles", 0)), far2])
	_check("far water costs under 0.5 ms", gpu_far2.y < 0.5, "%.3f ms" % gpu_far2.y)
	# Section 19: from ~700 m, past the far table (410 m): its tiles' distant spans. A close crop of
	# the middle is saved too (the pond is a few pixels across). Without haze: from there it takes some of
	# the difference. And without the sky's shade: the dry hollow is darker by it, nearer to the water's colour.
	Settings.set_value(&"fog", 0)
	Settings.set_value(&"ambient_shade", 1)
	scene.camera.look_from(t + Vector3(-420.0, 330.0, -420.0), t)
	t_far = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_far < 4000:
		await _frame()
	var img3 := _shot("pond_700m")
	var crop := img3.get_region(Rect2i(img3.get_width() / 2 - 40, img3.get_height() / 2 - 25, 80, 50))
	crop.resize(640, 400, Image.INTERPOLATE_NEAREST)
	crop.save_png("res://shots/water_pond_700m_crop_%dcm.png" % _cm)
	var gpu_far3 := await _measure(120)
	r = scene.renderer.get_stats()
	# The same view without the water pass: the ground the pond lies in.
	scene.renderer.set_water(null)
	for i in 60:  # (FSR2 keeps what was there for some 20 frames)
		await _frame()
	var dry_img := _shot("pond_700m_dry")
	# The pond is some 25 by 5 pixels, more or less clear along it: all of it, not its middle pixel.
	var wet := 0
	for y in range(-12, 13):
		for x in range(-30, 31):
			var q := Vector2i(img3.get_width() / 2 + x, img3.get_height() / 2 + y)
			var a := img3.get_pixelv(q)
			var b := dry_img.get_pixelv(q)
			wet += 1 if (a.b - a.r) - (b.b - b.r) > 0.05 else 0
	Settings.set_value(&"fog", 2)
	Settings.set_value(&"ambient_shade", Settings.default_of(&"ambient_shade"))
	scene.renderer.set_water(water)
	for i in 5:
		await _frame()
	print("[water] from 700 m: %d distant entries, %d far tiles, %d near tiles; GPU ms march %.2f, water %.3f" % [
			int(r.get("water_dist_entries", 0)), int(r.get("water_far_tiles", 0)), int(r.get("water_slots", 0)), gpu_far3.x, gpu_far3.y])
	_check("the pond is drawn from 700 m, past the far table (its tiles' distant spans)", int(r.get("water_dist_entries", 0)) >= 1 and wet >= 25,
			"%d distant entries, %d pixels bluer than without water" % [int(r.get("water_dist_entries", 0)), wet])
	_check("distant water costs under 0.5 ms", gpu_far3.y < 0.5, "%.3f ms" % gpu_far3.y)
	await _sea()
	print("[water] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)
