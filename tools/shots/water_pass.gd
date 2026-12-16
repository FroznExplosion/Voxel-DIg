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
## Settings defaults, never saved.
##     godot --path . res://scenes/rings.tscn -- --water [--no-vsync] [--water-cols=8]
## (worktree with override.cfg).

var scene: RingScene
var _checks := 0
var _failed := 0
var _cm := 20


func _ready() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[water] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])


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
	# Step 3: under the pond's surface, and the spring's stream (it runs toward the nearest drop).
	scene.camera.look_from(Vector3(t.x - 2.0, floor_y + 0.5, t.z), Vector3(t.x + 3.0, floor_y + 0.4, t.z))
	for i in 10:
		await _frame()
	_shot("under")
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
	print("[water] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)
