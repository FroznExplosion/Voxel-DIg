extends "res://tools/shots/shadow_pass.gd"

## shadow_pass.gd on the planet: the same checks where the grid is curved and stretched, with the sun put at
## 45 and 16 degrees over each place's own horizon.
##   check: against the exact ray, on open land, on a steep slope, where two areas' grids meet, on a cube
##     edge and on lumps built over the sea at a cube corner.
##   still: Hard against Off.  pieces: a lump in the world and as a piece.  shots, time: as there.
##     godot --path . res://scenes/planet.tscn -- --shadow --no-vsync [--part=check|still|specks|soft|pieces|shots|time]
## Settings defaults, never saved; the planet is not saved in a test window.

var _up := Vector3.UP
var _built := false


func _settle() -> void:
	await _frames(5)
	var t0 := Time.get_ticks_msec()
	while not scene.is_settled() and Time.get_ticks_msec() - t0 < 30000:
		await get_tree().process_frame
	await _frames(12)


func _look(place: Array) -> void:
	_up = (place[0] as Vector3).normalized()
	scene.camera.look_from(place[0], place[1])
	await _settle()
	if place.size() > 2 and not _built:
		_built = true
		for l: Array in place[2]:
			scene.edit_sphere(l[0], l[1], 1, VoxelRings.make_value(STONE, 3))
		await _settle()


func _sun(deg: float) -> Vector3:
	var s: Vector3 = scene.SUN_DIR.normalized()
	var h := (s - _up * s.dot(_up)).normalized()
	var d := h * cos(deg_to_rad(deg)) + _up * sin(deg_to_rad(deg))
	for r: VoxelRenderer in scene.renderers:
		r.set_lighting(d, scene.SUN_COLOR, scene.SKY_COLOR, scene.GROUND_COLOR)
	(scene.environment.environment.sky.sky_material as ShaderMaterial).set_shader_parameter("sun_dir", d)
	return d


## Standing `high` metres over the ground at `d`, looking `ahead` metres on, towards `way`.
func _stand(d: Vector3, way: Vector3, high: float, ahead: float) -> Array:
	var g: float = scene.planet.surface_radius(d)
	var t := (d * g + (way - d * way.dot(d)).normalized() * ahead).normalized()
	return [d * (g + high), t * scene.planet.surface_radius(t)]


func _find_places() -> void:
	var helper: Node = load("res://tools/shots/planet_pass.gd").new()
	helper.scene = scene
	var land: Vector3 = helper._find(40.0, 120.0)
	var border: Vector3 = helper._site(true)[0]
	helper.free()
	var r: float = scene.planet.get_radius()
	var s: Vector3 = scene.SUN_DIR.normalized()
	_places["ground"] = _stand(land, s.cross(land), 3.0, 7.0)
	_places["far"] = _stand(land, s.cross(land), 30.0, 700.0)
	_places["border"] = _stand(border, s.cross(border), 4.0, 8.0)
	# The steepest ground within 100 m of the land's.
	var e := land.cross(Vector3.UP).normalized()
	var f := land.cross(e)
	var rough := 0.0
	for i in range(-25, 26):
		for j in range(-25, 26):
			var a := (land * r + e * (i * 4.0) + f * (j * 4.0)).normalized()
			var b := (a * r + e * 4.0).normalized()
			var c := (a * r + f * 4.0).normalized()
			var h: float = scene.planet.surface_radius(a)
			var q: float = absf(scene.planet.surface_radius(b) - h) + absf(scene.planet.surface_radius(c) - h)
			if q > rough and h > r + 3.0:
				rough = q
				_places["steep"] = _stand(a, e, 6.0, 5.0)
	# Land on a cube edge.
	for k in 4000:
		var t := -0.95 + 1.9 * (k % 400) / 400.0
		var n: Array = [[Vector3.RIGHT, Vector3.UP, Vector3.BACK], [Vector3.RIGHT, Vector3.BACK, Vector3.UP], [Vector3.UP, Vector3.BACK, Vector3.RIGHT], [Vector3.RIGHT, Vector3.DOWN, Vector3.BACK],
				[Vector3.LEFT, Vector3.UP, Vector3.BACK], [Vector3.LEFT, Vector3.BACK, Vector3.UP], [Vector3.RIGHT, Vector3.FORWARD, Vector3.UP], [Vector3.UP, Vector3.FORWARD, Vector3.RIGHT],
				[Vector3.DOWN, Vector3.BACK, Vector3.RIGHT], [Vector3.LEFT, Vector3.FORWARD, Vector3.UP]][k / 400]
		var d: Vector3 = (n[0] + n[1] + n[2] * t).normalized()
		if scene.planet.surface_radius(d) > r + 6.0:
			_places["edge"] = _stand(d, n[1] - n[0], 3.0, 7.0)
			break
	# Every cube corner is under the sea: lumps built over it.
	var k := Vector3.ONE.normalized()
	var u := k.cross(Vector3.UP).normalized()
	var v := k.cross(u)
	var top := k * (r + 8.0)
	_places["corner"] = [top + k * 7.0 + u * 9.0 + v * 3.0, top, [[top - k * 7.0, 8.0], [top + u * 3.0 + v * 2.0 + k * 1.5, 2.0], [top - u * 4.0 + v * 1.0, 2.5], [top - v * 5.0 + k * 1.0, 1.6], [top + v * 5.0 - u * 1.0 + k * 0.5, 1.2]]]
	for p: String in _places:
		print("[shadow] place %-7s %.0f m over the sea" % [p, (_places[p][0] as Vector3).length() - r])


func _check_part() -> void:
	_exact(true)
	for p in ["ground", "steep", "border", "edge", "corner"]:
		if not _places.has(p):
			_check("a place: %s" % p, false, "not found")
			continue
		await _look(_places[p])
		for deg: float in SUNS:
			var sun := _sun(deg)
			var t0 := Time.get_ticks_msec()
			await _against_cpu("planet %s, sun at %.0f" % [p, deg], sun)
			_image().save_png("res://shots/planet_shadow_check_%s_%.0f.png" % [p, deg])
			print("[shadow]    %d ms" % (Time.get_ticks_msec() - t0))
	_exact(false)


func _pieces_part() -> void:
	_exact(true)
	for p in ["border", "corner"]:
		await _look(_places[p])
		scene.world.islands_enabled = false
		_sun(45.0)
		var at: Vector3 = _places[p][1] + _up * 3.5  # clear of the ground
		await _loose_or_not("planet_%s 45" % p, at, 1.1, [at + (_places[p][0] - at) * 0.9 + _up * 2.0, at - _up * 2.0],
				func(q: Vector3, r: float, mode: int) -> void: scene.edit_sphere(q, r, mode, VoxelRings.make_value(RED, 3)))
		scene.world.islands_enabled = true
	_exact(false)


func _run() -> void:
	var part := _start()
	_tag = "planet_shadow"
	for r: VoxelRenderer in scene.renderers:  # still air: clouds drift
		r.set_clouds(0.0)
		r.set_ground_fog(0.0)
	_off_face = 0.001  # a float32 position is good to 0.1 mm here, and the camera's and the ray's add theirs
	_edge = 0.0005
	_still_places = ["ground", "border"]
	await _settle()
	_find_places()
	if part.begins_with("lamp"):
		await load("res://tools/shots/lamp_tests.gd").new(self).run(part)
	if part.begins_with("ambient"):
		await load("res://tools/shots/ambient_tests.gd").new(self).run(part)
	if part in ["", "check"]:
		await _check_part()
	if part in ["", "still"]:
		await _still_part()
	if part in ["", "specks"]:
		await _specks_part()
	if part in ["", "soft"]:
		await _soft_part()
	if part in ["", "pieces"]:
		await _pieces_part()
	if part in ["", "shots"]:
		await _shots_part()
	if part in ["", "time"]:
		await _time_part()
	print("[shadow] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)
