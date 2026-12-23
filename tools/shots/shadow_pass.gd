extends Node

## Sun shadows in the flat world (Docs/Handoff-SunShadows.md), checked, pictured and timed.
##   check: at 45 and 16 degrees, on the ground, on slabs and in a cave: the shadow the GPU found (debug
##     view "Shadow", read back: fine in a shot pass, never in play) against the CPU's exact ray through
##     the level-0 voxels (VoxelRings.raycast: ring 0, then the generator and the edit log) at hundreds of
##     ring 0 points: the same for 99%. A tower's shadow on a slab lies where geometry says. A pit is dark in
##     the first frame it shows. The same ground points keep their shadow while the rings move.
##   still: the picture with shadows is the one without, but darker where the view says shadow.
##   shots: Off and Hard at both suns: shots/shadow_<place>_<sun>_<off|hard>.png and the debug view.
##   time: GPU ms of the march and the sun pass at each place and sun (medians).
##     godot --path . res://scenes/rings.tscn -- --shadow --no-vsync [--part=check|still|shots|time]
## Settings defaults, never saved. (worktree with override.cfg)

const SUNS := [45.0, 16.0]
const RED := Color(0.85, 0.1, 0.08)
const STONE := Color(0.55, 0.55, 0.52)

var scene: RingScene
var _checks := 0
var _failed := 0
var _places := {}
var _tonemap := 0


func _ready() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _check(what: String, ok: bool, detail: String) -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[shadow] %2d %s  %s  (%s)" % [_checks, "ok  " if ok else "FAIL", what, detail])


func _settle() -> void:
	await _frames(5)
	var t0 := Time.get_ticks_msec()
	while not scene.world.is_settled() and Time.get_ticks_msec() - t0 < 30000:
		await get_tree().process_frame
	await _frames(12)


## The scene's own azimuth, `deg` over the horizon.
func _sun(deg: float) -> Vector3:
	var h := (scene.sun.global_basis.z * Vector3(1, 0, 1)).normalized()
	var d := h * cos(deg_to_rad(deg)) + Vector3.UP * sin(deg_to_rad(deg))
	scene.sun.look_at_from_position(Vector3(0, 30, 0), Vector3(0, 30, 0) - d)
	return d


## One screen pixel to one ray, no jitter, and the view's colours as they are (the scene's tonemapping makes
## white a grey): what the checks read.
func _exact(on: bool) -> void:
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR if on else Viewport.SCALING_3D_MODE_FSR2
	get_viewport().scaling_3d_scale = 1.0 if on else 0.67
	_view(on)


func _view(on: bool) -> void:
	scene.renderer.set_debug_view(7 if on else 0)
	scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR if on else _tonemap


func _image() -> Image:
	var img := get_viewport().get_texture().get_image()
	img.convert(Image.FORMAT_RGB8)
	return img


## 1 in the sun, 0 in a shadow, -1 anything else (facing away, sky, a piece).
func _state(c: Color) -> int:
	if c.r > 0.9 and c.g > 0.9 and c.b > 0.9:
		return 1
	return 0 if c.r > 0.9 and c.g < 0.1 and c.b < 0.1 else -1


## The point where the pixel's ray meets level 0 voxels within `reach` metres: [point, normal] or [].
func _meet(px: Vector2i, reach: float) -> Array:
	var cam: Camera3D = scene.camera
	var o := cam.project_ray_origin(Vector2(px) + Vector2(0.5, 0.5))
	var d := cam.project_ray_normal(Vector2(px) + Vector2(0.5, 0.5))
	var r: Dictionary = scene.world.raycast(o, d, reach)
	if r.is_empty() or r.far or r.sim:
		return []
	var n := Vector3(r.before - r.hit)
	if absf(n.x) + absf(n.y) + absf(n.z) != 1.0:
		return []
	var face: Vector3 = (Vector3(r.hit) + Vector3(0.5, 0.5, 0.5) + n * 0.5) * 0.05
	var t := (face - o).dot(n) / d.dot(n)
	return [o + d * t, n]


## The GPU's shadow against the exact ray's, over a grid of pixels.
func _against_cpu(name: String, sun: Vector3, reach := 18.0) -> void:
	await _frames(4)
	var img := _image()
	var n := 0
	var same := 0
	var dark := 0
	var leaks := 0  # lit on the GPU, shadowed by the exact ray
	var extra := 0  # the other way
	for y in range(9, 800, 23):
		for x in range(7, 1280, 29):
			var s := _state(img.get_pixel(x, y))
			if s < 0:
				continue
			var m := _meet(Vector2i(x, y), reach)
			if m.is_empty():
				continue
			var hit: Dictionary = scene.world.raycast(m[0] + m[1] * 0.0005, sun, 6000.0)
			var truth := 1 if hit.is_empty() else 0
			n += 1
			dark += 1 - truth
			same += 1 if s == truth else 0
			leaks += 1 if s == 1 and truth == 0 else 0
			extra += 1 if s == 0 and truth == 1 else 0
	_check("%s: the shadow is the exact ray's" % name, n >= 200 and same >= 0.99 * n,
			"%d of %d ring 0 points the same (%.2f%%), %d of them dark; %d lit that should not be, %d dark that should not be" % [same, n, 100.0 * same / maxi(1, n), dark, leaks, extra])


func _look(place: Array) -> void:
	scene.camera.look_from(place[0], place[1])
	await _settle()


## A stone slab in the air (nothing around shades it), a tower on it: [top centre of the slab, tower half
## width, tower height].
func _build_tower() -> Array:
	var w := scene.world
	var c := Vector3(30.0, 0.0, 30.0)
	var top := -INF
	for i in 81:
		top = maxf(top, w.terrain_height(c.x - 12.0 + 3.0 * (i % 9), c.z - 12.0 + 3.0 * (i / 9)))
	c.y = snappedf(top + 6.0, 0.05)
	w.edit_box(c - Vector3(9, 1, 9), c + Vector3(9, 0, 9), 1, VoxelRings.make_value(STONE, 3))
	w.edit_box(c + Vector3(-0.5, 0, -0.5), c + Vector3(0.5, 3.0, 0.5), 1, VoxelRings.make_value(RED, 3))
	return [c, 0.5, 3.0]


func _in_box(o: Vector3, d: Vector3, lo: Vector3, hi: Vector3) -> bool:
	var a := (lo - o) / d
	var b := (hi - o) / d
	var tn := maxf(maxf(minf(a.x, b.x), minf(a.y, b.y)), minf(a.z, b.z))
	var tf := minf(minf(maxf(a.x, b.x), maxf(a.y, b.y)), maxf(a.z, b.z))
	return tf > maxf(tn, 0.0)


func _check_part() -> void:
	_exact(true)
	for deg: float in SUNS:
		var sun := _sun(deg)
		for p in ["spawn", "steep", "cave"]:
			if not _places.has(p):
				_check("a place: %s" % p, false, "not found")
				continue
			await _look(_places[p])
			# In a cave hardly any face sees the sun: every one that is turned to it counts.
			await _against_cpu("%s, sun at %.0f" % [p, deg], sun)
	scene.world.islands_enabled = false
	var tw := _build_tower()
	var c: Vector3 = tw[0]
	for deg: float in SUNS:
		var sun := _sun(deg)
		await _look([c + Vector3(1.0, 11.0, 7.0), c])
		await _against_cpu("slab and tower, sun at %.0f" % deg, sun)
		# Where geometry puts the tower's shadow, on a 0.2 m grid, but for points within 6 cm of its edge.
		var img := _image()
		var n := 0
		var right := 0
		var dark := 0
		for i in range(-42, 43):
			for j in range(-42, 43):
				var at := c + Vector3(i * 0.2 + 0.013, 0.0, j * 0.2 + 0.013)
				var want := -1
				var edge := false
				for k in 5:
					var q := at + [Vector3.ZERO, Vector3(0.06, 0, 0), Vector3(-0.06, 0, 0), Vector3(0, 0, 0.06), Vector3(0, 0, -0.06)][k] as Vector3
					var s := 0 if _in_box(q, sun, c + Vector3(-0.5, 0, -0.5), c + Vector3(0.5, 3.0, 0.5)) else 1
					edge = edge or (want >= 0 and s != want)
					want = s
				if edge or scene.camera.is_position_behind(at):
					continue
				var px := Vector2i(scene.camera.unproject_position(at))
				if px.x < 0 or px.y < 0 or px.x >= 1280 or px.y >= 800:
					continue
				var m := _meet(px, 30.0)
				if m.is_empty() or m[1] != Vector3.UP or (m[0] as Vector3).distance_to(at) > 0.05:
					continue  # the tower is in front of it
				n += 1
				right += 1 if _state(img.get_pixelv(px)) == want else 0
				dark += 1 - want
		_check("the tower's shadow lies where geometry says, sun at %.0f" % deg, n > 500 and dark > 20 and right == n, "%d of %d points, %d in the shadow" % [right, n, dark])
	# A pit: the first frame that shows it has its bottom dark already, and nothing changes after.
	_sun(45.0)
	var pit := c + Vector3(-4.0, 0.0, 3.0)
	scene.camera.look_from(pit + Vector3(0.3, 7.0, 0.3), pit)
	await _settle()
	var before := _image()
	scene.world.edit_box(pit + Vector3(-0.3, -0.8, -0.3), pit + Vector3(0.3, 0.1, 0.3), 0, 0)
	var first: Image = null
	for i in 60:
		await get_tree().process_frame
		var img := _image()
		if first == null and img.get_data() != before.get_data():
			first = img
			break
	await _frames(30)
	var last := _image()
	var bottom := Vector2i(scene.camera.unproject_position(pit + Vector3(0, -0.8, 0)))
	_check("a pit is dark in the first frame it shows", first != null and _state(before.get_pixelv(bottom)) == 1 and _state(first.get_pixelv(bottom)) == 0 and first.get_data() == last.get_data(),
			"its bottom: before %d, first frame %d, later %d; the first frame is the last to the byte: %s" % [_state(before.get_pixelv(bottom)), _state(first.get_pixelv(bottom)) if first != null else -9,
			_state(last.get_pixelv(bottom)), first != null and first.get_data() == last.get_data()])
	await _moving()
	_exact(false)
	scene.world.islands_enabled = true


## The camera goes 40 m in steps of 1.7 m (several ring moves): ground points near it, seen from each place,
## keep their shadow.
func _moving() -> void:
	for deg: float in SUNS:
		_sun(deg)
		var w := scene.world
		var known := {}  # voxel face -> [point, state]
		var looks := 0
		var changed := 0
		for step in 24:
			var x := -20.0 + step * 1.7
			var eye := Vector3(x, w.terrain_height(x, 0.0) + 5.0, 0.0)
			scene.camera.look_from(eye, eye + Vector3(6.0, -5.0, 3.0))
			await _settle()
			var img := _image()
			for k: Vector4i in known:
				var pt: Vector3 = known[k][0]
				if scene.camera.is_position_behind(pt) or pt.distance_to(eye) > 16.0:
					continue
				var px := Vector2i(scene.camera.unproject_position(pt))
				if px.x < 0 or px.y < 0 or px.x >= 1280 or px.y >= 800:
					continue
				var m := _meet(px, 18.0)
				if m.is_empty() or (m[0] as Vector3).distance_to(pt) > 0.012 or m[1] != known[k][2]:
					continue
				looks += 1
				changed += 1 if _state(img.get_pixelv(px)) != known[k][1] else 0
			for y in range(40, 800, 80):
				for px_x in range(40, 1280, 80):
					var m := _meet(Vector2i(px_x, y), 16.0)
					var s := _state(img.get_pixel(px_x, y))
					if m.is_empty() or s < 0:
						continue
					var q := Vector3i(((m[0] - m[1] * 0.01) as Vector3 / 0.05).floor())
					known[Vector4i(q.x, q.y, q.z, 0)] = [m[0], s, m[1]]
		_check("the ground's shadows hold still while the rings move, sun at %.0f" % deg, looks > 300 and changed <= 0.02 * looks,
				"%d of %d looks at known points changed (a point is met again within 12 mm: at a shadow's edge that can change it)" % [changed, looks])


## Off against Hard, pixel by pixel, no jitter: the same where the view says sun, never brighter elsewhere.
func _still_part() -> void:
	for p in ["spawn", "steep"]:
		_sun(45.0)
		await _look(_places[p])
		scene.set_process(false)
		VoxelWater.hold_clock(100.0)
		_exact(true)
		await _frames(6)
		var view := _image().get_data()
		_view(false)
		await _frames(6)
		var hard := _image().get_data()
		scene.renderer.set_sun_shadows(0)
		await _frames(6)
		var off := _image().get_data()
		scene.renderer.set_sun_shadows(1)
		var apart := 0
		var brighter := 0
		var lit := 0
		for i in range(0, view.size(), 3):
			for k in 3:
				brighter += 1 if hard[i + k] > off[i + k] + 1 else 0
			if view[i] > 230 and view[i + 1] > 230:
				lit += 1
				apart += 1 if maxi(absi(hard[i] - off[i]), maxi(absi(hard[i + 1] - off[i + 1]), absi(hard[i + 2] - off[i + 2]))) > 1 else 0
		_check("%s: sunlit ground looks as without shadows, nothing is brighter" % p, apart == 0 and brighter == 0 and lit > 20000, "%d sunlit pixels, %d apart; %d brighter anywhere" % [lit, apart, brighter])
		VoxelWater.hold_clock(-1.0)
		scene.set_process(true)
		_exact(false)


## Something built, near enough to see its shadows well: a wall with a doorway, a pillar, a gate.
func _build_yard() -> void:
	scene.world.islands_enabled = false
	var c: Vector3 = _build_tower()[0]
	var w := scene.world
	var stone := VoxelRings.make_value(Color(0.62, 0.6, 0.55), 3)
	w.edit_box(c + Vector3(-6, 0, -4), c + Vector3(-2, 3, -3.6), 1, stone)
	w.edit_box(c + Vector3(-4.6, 0, -4), c + Vector3(-3.6, 2.1, -3.6), 0, 0)
	w.edit_box(c + Vector3(3, 0, -3), c + Vector3(3.5, 4, -2.5), 1, stone)
	w.edit_box(c + Vector3(3, 0, 1), c + Vector3(3.5, 4, 1.5), 1, stone)
	w.edit_box(c + Vector3(3, 3.6, -3), c + Vector3(3.5, 4, 1.5), 1, stone)
	_places["built"] = [c + Vector3(-1.0, 6.0, 10.0), c + Vector3(-0.5, 0.5, -1.0)]


func _shots_part() -> void:
	_build_yard()
	for p: String in _places:
		await _look(_places[p])
		for deg: float in SUNS:
			_sun(deg)
			for m in 2:
				Settings.set_value(&"sun_shadows", m)
				await _frames(40)
				_image().save_png("res://shots/shadow_%s_%.0f_%s.png" % [p, deg, ["off", "hard"][m]])
			scene.renderer.set_debug_view(7)
			await _frames(6)
			_image().save_png("res://shots/shadow_%s_%.0f_view.png" % [p, deg])
			scene.renderer.set_debug_view(0)


func _median(a: Array) -> float:
	a.sort()
	return a[a.size() / 2]


func _time_part() -> void:
	for p: String in _places:
		await _look(_places[p])
		for deg: float in SUNS:
			_sun(deg)
			var march := [[], []]
			var sun := [[], []]
			for b in 8:
				Settings.set_value(&"sun_shadows", b % 2)
				await _frames(8)
				for i in 40:
					await get_tree().process_frame
					var r: Dictionary = scene.renderer.get_stats()
					march[b % 2].append(r.march_gpu_ms)
					sun[b % 2].append(r.shadow_gpu_ms)
			print("[shadow] %-9s sun %.0f: march off %.3f hard %.3f ms; sun pass %.3f ms" % [p, deg, _median(march[0]), _median(march[1]), _median(sun[1])])


## The views: standing at the spawn, over it, from the highest ground near, in a valley, on a steep slope,
## in a cave's mouth.
func _find_places() -> void:
	var w := scene.world
	var g := w.terrain_height(0, 0)
	_places["spawn"] = [Vector3(0, g + 1.65, 0), Vector3(20, w.terrain_height(20, 30), 30)]
	_places["over"] = [Vector3(0, g + 60.0, 0), Vector3(1500, g - 40.0, 900)]
	var sea: float = scene.water.get_sea_level()
	var best := -INF
	var top := Vector3.ZERO
	var deep := -INF
	var valley := Vector3.ZERO
	for i in range(-40, 41):
		for j in range(-40, 41):
			var x := i * 50.0
			var z := j * 50.0
			var h := w.terrain_height(x, z)
			if h > best:
				best = h
				top = Vector3(x, h, z)
			if h > sea + 2.0:
				var least := INF  # the least of what stands over it to either side
				for k in 4:
					var a := k * TAU / 8.0
					var e := Vector2(cos(a), sin(a)) * 120.0
					least = minf(w.terrain_height(x + e.x, z + e.y), w.terrain_height(x - e.x, z - e.y))
					if least - h > deep:
						deep = least - h
						valley = Vector3(x, h, z)
	_places["mountain"] = [top + Vector3(0, 3.0, 0), Vector3(top.x + 1200.0, top.y - 250.0, top.z - 900.0)]
	_places["valley"] = [valley + Vector3(0, 2.0, 0), valley + Vector3(60, 14.0, 80)]
	# The steepest ground within 60 m.
	var rough := 0.0
	for i in range(-20, 21):
		for j in range(-20, 21):
			var x := i * 3.0
			var z := j * 3.0
			var h := w.terrain_height(x, z)
			var s := absf(w.terrain_height(x + 3.0, z) - h) + absf(w.terrain_height(x, z + 3.0) - h)
			if s > rough:
				rough = s
				_places["steep"] = [Vector3(x - 4.0, maxf(h, w.terrain_height(x - 4.0, z - 5.0)) + 5.0, z - 5.0), Vector3(x + 1.5, h, z + 1.5)]
	# A cave's mouth: a column open from the sky down to a cave floor at least 2.2 m high inside.
	var found := false
	for r in range(1, 400):
		for k in 24:
			var a := k * TAU / 24.0
			var x := int(cos(a) * r * 12.0)
			var z := int(sin(a) * r * 12.0)
			var h := VoxCore.gen_height(scene.SEED, x, z, 0)
			if h * 0.05 < sea + 3.0 or VoxCore.gen_voxel(scene.SEED, 0, x, h - 8, z) != 0 or VoxCore.gen_voxel(scene.SEED, 0, x, h - 1, z) != 0:
				continue
			var y := h - 1
			while y > h - 200 and VoxCore.gen_voxel(scene.SEED, 0, x, y, z) == 0:
				y -= 1
			if h - y < 50 or h - y >= 200:
				continue
			# The longest way out along the floor.
			var far := Vector3.ZERO
			var o := Vector3(x + 0.5, y + 34, z + 0.5) * 0.05
			for q in 16:
				var d := Vector3(cos(q * TAU / 16.0), 0.0, sin(q * TAU / 16.0))
				var t := 0
				while t < 200 and VoxCore.gen_voxel(scene.SEED, 0, x + int(d.x * t), y + 34, z + int(d.z * t)) == 0:
					t += 2
				if t * 0.05 > far.length():
					far = d * t * 0.05
			if far.length() < 3.0:
				continue
			_places["cave"] = [o + far * 0.85, o - Vector3(0, 0.6, 0)]
			found = true
			break
		if found:
			break
	for p: String in _places:
		print("[shadow] place %-9s eye %s at %s" % [p, _places[p][0].snapped(Vector3(0.1, 0.1, 0.1)), _places[p][1].snapped(Vector3(0.1, 0.1, 0.1))])


func _run() -> void:
	scene.measuring = true
	_tonemap = scene.get_node(^"WorldEnvironment").environment.tonemap_mode
	scene.camera.scripted = true
	var part := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--part="):
			part = a.trim_prefix("--part=")
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	while scene.loading:
		await get_tree().process_frame
	_find_places()
	if part in ["", "still"]:
		await _still_part()
	if part in ["", "check"]:
		await _check_part()
	if part in ["", "shots"]:
		await _shots_part()
	if part in ["", "time"]:
		await _time_part()
	print("[shadow] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)
