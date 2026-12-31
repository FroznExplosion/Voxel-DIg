extends Node

## The flat world's air (Docs/PlanetPlan.md section 26): clouds, their shadows, fog, light shafts, glass, loose glass. Pictures
## (shots/flat_*.png), checks and GPU times:
##     godot --path . res://scenes/rings.tscn -- --air --no-vsync

var scene: RingScene
var _checks := 0
var _failed := 0


func _ready() -> void:
	_run()


func _check(what: String, ok: bool, detail: String) -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[air] %2d %s  %s  (%s)" % [_checks, "ok   " if ok else "FAIL", what, detail])


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _settled() -> void:
	await _frames(5)
	var t := Time.get_ticks_msec()
	while not scene.world.is_settled() and Time.get_ticks_msec() - t < 15000:
		await get_tree().process_frame


func _air(clouds: float, fog: float, shafts := false) -> void:
	scene.renderer.set_clouds(clouds)
	scene.renderer.set_ground_fog(fog)
	scene.renderer.set_cloud_turn(0.7)
	scene.renderer.set_light_shafts(shafts)


func _grab(name := "") -> Image:
	var img := get_viewport().get_texture().get_image()
	img.convert(Image.FORMAT_RGB8)
	if name != "":
		img.save_png("res://shots/flat_%s.png" % name)
	return img


func _ms(key: String) -> float:
	var a := []
	for i in 40:
		await get_tree().process_frame
		a.append(float(scene.renderer.get_stats().get(key, 0.0)))
	a.sort()
	return a[20]


## The share of the picture that differs by more than `least`.
func _apart(a: Image, b: Image, least: float) -> float:
	var n := 0
	var all := 0
	for y in range(0, a.get_height(), 4):
		for x in range(0, a.get_width(), 4):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			all += 1
			n += 1 if maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b))) > least else 0
	return float(n) / all


func _tone(img: Image, p: Vector3, half := 5) -> Color:
	var at := Vector2i(scene.camera.unproject_position(p) * Vector2(img.get_size()) / get_viewport().get_visible_rect().size)
	var c := Color(0, 0, 0)
	for y in range(-half, half):
		for x in range(-half, half):
			c += img.get_pixel(clampi(at.x + x, 0, img.get_width() - 1), clampi(at.y + y, 0, img.get_height() - 1))
	return c / float(4 * half * half)


func _run() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.player.walking = false
	scene.measuring = true
	while scene.loading:
		await get_tree().process_frame
	var eye := cam.global_position + Vector3(0, 1, 0)
	cam.look_from(eye, eye + Vector3(200, 45, 300))
	await _settled()
	await _frames(60)
	var bare := _grab("sky")
	_air(0.0001, 0.0)
	await _frames(20)
	var t := Time.get_ticks_msec()
	while float(scene.renderer.get_stats().get("air_gpu_ms", 0.0)) <= 0.0 and Time.get_ticks_msec() - t < 15000:
		await get_tree().process_frame
	await _frames(60)
	var least := _apart(bare, _grab(), 0.02)
	_air(0.4, 0.0)
	await _frames(90)
	var clouds := _grab("clouds")
	_check("clouds in the flat world's sky, and at almost none the sky it had", _apart(bare, clouds, 0.03) > 0.1 and least < 0.12, "%.0f%% of the picture changed; at almost none %.1f%%" % [100.0 * _apart(bare, clouds, 0.03), 100.0 * least])
	print("[air]    clouds from the ground: %.3f ms GPU" % await _ms("air_gpu_ms"))
	# From over the highest ground, down: shadows and fog in the valleys.
	cam.look_from(eye + Vector3(0, 120, 0), eye + Vector3(250, -120, 350))
	_air(0.0, 0.0)
	await _settled()
	await _frames(60)
	var lit := _grab("down")
	_air(0.45, 0.0)
	await _frames(60)
	var shaded := _grab("shadows")
	var darker := 0
	var all := 0
	for y in range(lit.get_height() / 2, lit.get_height(), 6):
		for x in range(0, lit.get_width(), 6):
			all += 1
			darker += 1 if shaded.get_pixel(x, y).get_luminance() < 0.85 * lit.get_pixel(x, y).get_luminance() else 0
	_check("clouds throw shadows on it", darker > all / 50, "%.0f%% of the ground is darker" % [100.0 * darker / all])
	# Fog by the sea.
	var coast := scene.find_coast(eye)
	if not coast.is_empty():
		var land: Vector3 = coast[0]
		cam.look_from(land + Vector3(0, 9, 0), Vector3(coast[1]) + Vector3(0, 3, 0))
		_air(0.0, 0.0)
		await _settled()
		await _frames(60)
		var clear := _grab()
		_air(0.34, 1.3, true)
		await _frames(90)
		var foggy := _grab("fog")
		_check("banks of fog by the sea", _apart(clear, foggy, 0.03) > 0.1, "%.0f%% of the picture changed" % [100.0 * _apart(clear, foggy, 0.03)])
		print("[air]    clouds, thick fog and shafts at the coast: %.3f ms GPU, sun pass %.3f" % [await _ms("air_gpu_ms"), await _ms("shadow_gpu_ms")])
	# A dark room: the beam through its hole, then through red glass, then a ball of blue glass in the world and loose.
	var sun := scene.sun.global_basis.z.normalized()
	var side := Vector3.UP.cross(sun).normalized()
	var c := Vector3(eye.x + 12.0, scene.world.terrain_height(eye.x + 12.0, eye.z) + 2.5, eye.z)
	cam.look_from(c - side * 3.6 - sun * 0.8, c + sun * 0.8 + side * 0.4)
	_air(0.0, 0.0)
	await _settled()
	scene.world.edit_sphere(c, 5.0, 1, VoxelRings.make_value(Color(0.6, 0.6, 0.6), 3))
	scene.world.edit_sphere(c, 4.4, 0, 0)
	scene.world.edit_sphere(c + sun * 4.7, 0.6, 0, 0)
	await _settled()
	await _frames(90)
	var dark := _grab("room")
	_air(0.0, 0.0, true)
	await _frames(90)
	var shaft := _grab("shaft")
	var beam := c + sun * 1.6
	var beside := beam + sun.cross(side).normalized() * 1.5
	var gain := _tone(shaft, beam).get_luminance() - _tone(dark, beam).get_luminance()
	var stray := absf(_tone(shaft, beside).get_luminance() - _tone(dark, beside).get_luminance())
	_check("a shaft of light in a dark room, nothing beside it", gain > 0.04 and stray < 0.012, "the beam %.3f brighter, 1.5 m beside it %.3f" % [gain, stray])
	scene.renderer.set_glass(true)
	scene.world.edit_sphere(c + sun * 4.7, 0.62, 1, VoxelRings.make_value(EditTool.MATERIALS[5][1], 13))
	await _settled()
	t = Time.get_ticks_msec()
	while float(scene.renderer.get_stats().get("glass_compile_ms", -1.0)) < 0.0 and Time.get_ticks_msec() - t < 20000:
		await get_tree().process_frame
	await _frames(90)
	var red := _tone(_grab("red"), beam)
	_check("red through red glass", red.r > 0.03 and red.r > 1.8 * maxf(red.g, red.b), "%.3f %.3f %.3f" % [red.r, red.g, red.b])
	_air(0.0, 0.0)
	var b := Vector3(eye.x - 8.0, scene.world.terrain_height(eye.x - 8.0, eye.z) + 2.0, eye.z)
	cam.look_from(b + side * 5.0 + Vector3(0, 1.5, 0), b - Vector3(0, 0.8, 0))
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR  # a pixel is one ray: FSR2 leaves every edge a little otherwise
	get_viewport().scaling_3d_scale = 1.0
	await _settled()
	await _frames(60)
	var none := _grab()
	scene.world.edit_sphere(b, 0.9, 1, VoxelRings.make_value(EditTool.MATERIALS[7][1], 13))
	await _settled()
	await _frames(60)
	var again := _grab()
	await _frames(60)
	var whole := _grab("ball")
	var at := Vector3i((b / 0.05).floor())
	scene.physics.debug_show_piece(at - Vector3i(20, 20, 20), at + Vector3i(20, 20, 20), Vector3.ZERO, Vector3.UP, 0.0)
	await _frames(20)
	scene.world.edit_sphere(b, 1.0, 0, 0)
	await _settled()
	await _frames(90)
	var loose := _grab("ball_loose")
	_check("a ball of glass looks the same loose as in the world", int(scene.renderer.get_stats().objects_drawn) == 1 and _apart(whole, loose, 0.04) < 0.004 + 1.5 * _apart(whole, again, 0.04) and _apart(none, whole, 0.04) > 0.02,
			"%.2f%% of the picture differs, %.2f%% between two of the same (%.1f%% between glass and none)" % [100.0 * _apart(whole, loose, 0.04), 100.0 * _apart(whole, again, 0.04), 100.0 * _apart(none, whole, 0.04)])
	print("[air] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)
