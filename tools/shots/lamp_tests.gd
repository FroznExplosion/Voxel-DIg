extends RefCounted

## The lantern (Docs/Lamp.md), checked and timed in both worlds: parts of `--shadow` (shadow_pass.gd and
## planet_shadow_pass.gd), in a cave dug near the start.
##   --part=lamp-check: its light and shadows at hundreds of ring 0 points against the CPU's: how bright the formula makes
##     the point's own colour, and whether an exact ray to the flame meets a voxel. (Flat world) a loose block's shadow against
##     exact rays through its box. The flame held against a wall is drawn in and still lights it. The key L.
##   --part=lamp-steady: as the game draws (FSR2), lit and not: how much a still picture moves, how far the picture seen
##     walking is from the one it settles to.
##   --part=lamp-time: GPU ms of the lamp pass by itself (both its dispatches), light alone and with shadows, and of the other passes
##     beside it; 0 while it is out.
##   --part=lamp-dark: a hollow deep in the ground with a pond in it and the bucket in the hand, pitch black: nothing in the picture
##     shines, water and haze included; it does by lamplight. Outside hardly anything gets darker (gaps between voxels). What finding the sky at the camera takes.
##   --part=lamp-shots: the cave, a pit, an overhang and open ground, without and with it: shots/lamp_<world>_<view>_<look>.png.

const FILL := 0.05  ## voxel_lamp.glsl
const HALF_AT_M := 1.6

var p: Node  ## the pass
var _a: RefCounted  ## ambient_tests.gd, for its helpers
var _flat := true
var _views := {}


func _init(pass_node: Node) -> void:
	p = pass_node
	_a = load("res://tools/shots/ambient_tests.gd").new(p)
	_flat = p.scene is RingScene


func run(part: String) -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	_a._shade(2)
	await _dig_views()
	match part:
		"lamp-check":
			await _check()
			if _flat:
				await _piece()
			await _wall()
			await _key()
		"lamp-steady":
			await _steady()
		"lamp-time":
			await _time()
		"lamp-dark":
			await _dark()
		"lamp-shots":
			await _shots()
	await _lamp(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


## Out, light, or light and shadows, and burning so (it takes 0.12 s, any number of frames). In memory, never saved.
func _lamp(mode: int) -> void:
	Settings.set_value(&"lamp", maxi(mode, 1))
	p.scene.lantern.lit = mode > 0
	while p.scene.lantern.burn != (1.0 if mode > 0 else 0.0):
		await p._frames(1)


func _dig_views() -> void:
	_views = await _a.dig_views()


func _linear() -> void:
	p.scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR


## The sky's light alone, the same everywhere: nothing the lamp's own light could be mistaken for.
func _dim(on: bool) -> void:
	p.scene.set_process(not on)
	p._exact(on)
	if on:
		p._view(false)
		_linear()
		_a._shade(0)
		var dir: Vector3 = p._sun(45.0)
		_a._each(func(r: VoxelRenderer) -> void: r.set_lighting(dir, Color.BLACK, _sky(), _ground()); r.set_sun_shadows(0))
	else:
		_a._each(func(r: VoxelRenderer) -> void: r.set_sun_shadows(1))
		p._sun(45.0)
		_a._shade(2)


func _sky() -> Color:
	return Color(0.36, 0.44, 0.58) if _flat else p.scene.SKY_COLOR


func _ground() -> Color:
	return Color(0.2, 0.18, 0.16) if _flat else p.scene.GROUND_COLOR


func _pictures() -> Array:
	var out := []
	for mode in 3:
		await _lamp(mode)
		await p._frames(60)
		out.append(p._image())
	return out


## Off, light, light and shadows at a pixel: is it in the lamp's light (1), in a shadow of it (0), or too dark to say (-1)?
func _state(img: Array, x: int, y: int) -> int:
	var off: Color = img[0].get_pixel(x, y).srgb_to_linear()
	var light: float = img[1].get_pixel(x, y).srgb_to_linear().r - off.r
	var shade: float = img[2].get_pixel(x, y).srgb_to_linear().r - off.r
	if light < 0.02:
		return -1
	return 1 if shade > 0.5 * light else 0


func _check() -> void:
	for v in ["cave", "pit", "overhang"]:
		p.scene.camera.look_from(_views[v][0], _views[v][1])
		await p._settle()
		_dim(true)
		var img := await _pictures()
		img[2].save_png("res://shots/lamp_check_%s_%s.png" % ["flat" if _flat else "planet", v])
		var flame: Vector3 = p.scene.lantern.global_position
		var n := 0
		var same := 0
		var dark := 0
		var edges := 0
		var bright := []
		for y in range(5, 800, 17):
			for x in range(7, 1280, 23):
				var s := _state(img, x, y)
				if s < 0:
					continue
				var m: Array = p._meet(Vector2i(x, y), 15.0)
				if m.is_empty():
					continue
				var to: Vector3 = flame - m[0]
				var way := to.normalized()
				var slope := way.dot(m[1])
				if slope < 0.05:
					continue  # (hardly any light but the fill: no shadow to tell)
				var truth := _open(m, way, to.length())
				if s != truth:
					# On a shadow's edge, nearer than a pixel is wide?
					var wide := 1.5 * (m[0] as Vector3).distance_to(p.scene.camera.global_position) / 570.0
					var a := way.cross(m[1]).normalized() * wide
					var b := (m[1] as Vector3).cross(a)
					var other := false
					for q: Vector3 in [a, -a, b, -b]:
						other = other or _open([m[0] + q, m[1]], way, to.length()) != truth
					if other:
						edges += 1
						continue
				n += 1
				same += 1 if s == truth else 0
				dark += 1 - truth
				# How bright: against the ambient light on the same colour, which is known.
				var off: Color = img[0].get_pixel(x, y).srgb_to_linear()
				var on: Color = img[1].get_pixel(x, y).srgb_to_linear()
				if off.g > 0.02 and on.r < 0.95:
					var up: Vector3 = Vector3.UP if _flat else m[0].normalized()
					var amb := _ground().lerp(_sky(), (m[1] as Vector3).dot(up) * 0.5 + 0.5)
					var far := to.length() / Lantern.REACH
					var falls := Lantern.STRENGTH * pow(1.0 - pow(far, 4.0), 2.0) / (1.0 + to.length_squared() / (HALF_AT_M * HALF_AT_M)) * lerpf(slope, slope * 0.5 + 0.5, FILL)
					bright.append(absf((on.g - off.g) / off.g / (Lantern.TINT.g * falls / amb.g) - 1.0))
		_dim(false)
		p._check("%s: the lamp's shadows are the exact rays'" % v, n >= 200 and same >= 0.99 * n, "%d of %d points the same, %d of them dark; %d more on a shadow's edge" % [same, n, dark, edges])
		p._check("%s: as bright as it should be" % v, bright.size() >= 100 and p._median(bright) < 0.04, "off by %.1f%% (median), at %d points" % [100.0 * p._median(bright), bright.size()])
	await _lamp(0)


func _open(m: Array, way: Vector3, dist: float) -> int:
	return 1 if p.scene.world.raycast(p._off(m, way), way, dist - 0.02).is_empty() else 0


## A turned block loose in the air: its shadow on the ground under it.
func _piece() -> void:
	var c: Vector3 = p._build_tower()[0]
	var g := Vector3i((c / 0.05).round())
	var lo := g + Vector3i(60, -18, 60)
	p.scene.camera.look_from(c + Vector3(3.5, 2.6, 4.2), c + Vector3(4.2, 0.0, 1.0))
	await p._settle()
	var box: Array = p._shown_box(lo, lo + Vector3i(12, 8, 12), c + Vector3(3.9, 1.1, 2.3), Vector3(0.3, 1.0, 0.2), 25.0)
	await p._frames(10)
	_dim(true)
	var img := await _pictures()
	img[2].save_png("res://shots/lamp_check_piece.png")
	var flame: Vector3 = p.scene.lantern.global_position
	var eye: Vector3 = p.scene.camera.global_position
	var n := 0
	var same := 0
	var dark := 0
	for y in range(6, 800, 11):
		for x in range(6, 1280, 13):
			var s := _state(img, x, y)
			var m: Array = p._meet(Vector2i(x, y), 12.0) if s >= 0 else []
			if m.is_empty() or (m[1] as Vector3).y < 0.9 or not p._ray_box(box, eye, (m[0] - eye).normalized()).is_empty():
				continue
			var to: Vector3 = flame - m[0]
			var hid: bool = not p._ray_box(box, m[0], to.normalized()).is_empty() or _open(m, to.normalized(), to.length()) == 0
			n += 1
			dark += 1 if hid else 0
			same += 1 if (s == 0) == hid else 0
	p.scene.physics.debug_show_none()
	_dim(false)
	await _lamp(0)
	p._check("a loose block casts the lamp's shadow", n >= 300 and dark >= 20 and same >= 0.98 * n, "%d of %d points as exact rays say, %d of them dark" % [same, n, dark])


## Up against the cave's wall: the flame stays on this side of it, and lights it.
func _wall() -> void:
	var cam: Node3D = p.scene.camera
	cam.look_from(_views["cave"][0], _views["cave"][1])
	await p._settle()
	var way: Vector3 = (cam.global_basis * Lantern.REST).normalized()
	var hit: Dictionary = p.scene.world.raycast(cam.global_position, way, 20.0)
	var eye: Vector3 = hit.position - way * 0.35
	cam.look_from(eye, eye - cam.global_basis.z)
	await _lamp(2)
	await p._frames(60)
	var l: Lantern = p.scene.lantern
	var in_air: bool = p.scene.world.raycast(eye, (l.global_position - eye).normalized(), l.position.length() + 0.05).is_empty()
	var img: Image = p._image()
	var sum := 0.0
	for y in range(0, 800, 20):
		for x in range(0, 1280, 20):
			sum += img.get_pixel(x, y).get_luminance() / 2560.0
	await _lamp(0)
	await p._frames(60)
	var img0: Image = p._image()
	var was := 0.0
	for y in range(0, 800, 20):
		for x in range(0, 1280, 20):
			was += img0.get_pixel(x, y).get_luminance() / 2560.0
	p._check("against a wall the flame stays out of it, and lights it", in_air and l.position.length() < 0.4 and sum > was + 0.1, "held %.2f m out; brightness %.2f, %.2f without" % [l.position.length(), sum, was])


## L, as a player presses it; not while a menu or a pass has the camera, and not with the setting off.
func _key() -> void:
	var l: Lantern = p.scene.lantern
	var seen := []
	for press: Array in [[true, 2], [false, 2], [false, 2], [false, 0]]:  # [the camera is held, the setting]
		p.scene.camera.scripted = press[0]
		Settings.set_value(&"lamp", press[1])
		var k := InputEventKey.new()
		k.keycode = KEY_L
		k.pressed = true
		p.get_viewport().push_input(k)
		p.scene.camera.scripted = true
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 300:
			await p._frames(1)
		seen.append(p.scene.renderer.get_lamp_mode())
	l.lit = false
	Settings.set_value(&"lamp", 2)
	p._check("L lights it and puts it out", seen == [0, 2, 0, 0], "held, lit, out, setting Off: %s" % [seen])


func _steady() -> void:
	_floor(0.0)  # pitch black: the lamp's light alone
	for v in ["cave", "overhang"]:
		var eye: Vector3 = _views[v][0]
		var to: Vector3 = _views[v][1]
		var up: Vector3 = Vector3.UP if _flat else eye.normalized()
		var side := (to - eye).cross(up).normalized()
		var moves := []
		var walks := []
		for mode in [0, 2]:
			await _lamp(mode)
			p.scene.camera.look_from(eye, to)
			await p._settle()
			await p._frames(200)
			var a: PackedByteArray = p._image().get_data()
			var sum := 0.0
			for i in 6:
				await p._frames(1)
				var b: PackedByteArray = p._image().get_data()
				sum += _a._far_apart(a, b) / 6.0
				a = b
			moves.append(sum)
			sum = 0.0
			for turn in 2:
				for i in 30:
					var k := side * 0.015 * (30 * turn + i + 1)
					p.scene.camera.look_from(eye + k, to + k)
					await p._frames(1)
				a = p._image().get_data()
				await p._frames(90)
				sum += _a._on_faces(a, p._image().get_data(), 1280) / 2.0
			walks.append(sum)
		p._check("%s: a still picture stays still by lamplight" % v, moves[1] < 0.5, "it moves %.2f of 255 a frame, %.2f without the lamp" % [moves[1], moves[0]])
		p._check("%s: walking with it leaves no trail" % v, walks[1] < maxf(1.5, 1.5 * walks[0]), "on faces %.2f of 255 from the picture it settles to, %.2f without" % [walks[1], walks[0]])
	_floor(_a.cave_light())
	await _lamp(0)


func _time() -> void:
	for v: String in _views:
		p.scene.camera.look_from(_views[v][0], _views[v][1])
		await p._settle()
		var ms := {}
		for turn in 18:
			var mode := turn % 3
			await _lamp(mode)
			await p._frames(12)
			for i in 20:
				await p.get_tree().process_frame
				var r: Dictionary = p.scene.renderer.get_stats()
				for k in ["march", "sky", "ambient", "shadow", "lamp"]:
					ms.get_or_add("%s %d" % [k, mode], []).append(r[k + "_gpu_ms"])
		await _lamp(0)
		var rest := func(mode: int) -> String:
			return "march %.2f sky %.2f ambient %.2f sun %.2f" % [p._median(ms["march %d" % mode]), p._median(ms["sky %d" % mode]), p._median(ms["ambient %d" % mode]), p._median(ms["shadow %d" % mode])]
		var most: Array = ms["lamp 2"].duplicate()
		most.sort()
		print("[lamp] time %-12s lamp pass: out %.3f, light %.3f, with shadows %.3f (95%% under %.3f) | the others, out: %s, lit: %s" % [v, p._median(ms["lamp 0"]), p._median(ms["lamp 1"]), p._median(ms["lamp 2"]), most[most.size() * 19 / 20], rest.call(0), rest.call(2)])


func _floor(v: float) -> void:
	_a._each(func(r: VoxelRenderer) -> void: r.set_sky_floor(v))


## [the brightest channel of any pixel, the mean], 0..255.
func _bright(img: Image) -> Array:
	var d := img.get_data()
	var most := 0
	var sum := 0
	for b in d:
		most = maxi(most, b)
		sum += b
	return [most, sum / float(d.size())]


func _dark() -> void:
	p._check("caves are pitch black unless somebody chose otherwise", p.scene.renderer.get_sky_floor() == 0.0, "%.2f of the sky's light is left where no sky is seen" % p.scene.renderer.get_sky_floor())
	var tag := "flat" if _flat else "planet"
	var start: Vector3 = _views["ground"][0]
	var up: Vector3 = Vector3.UP if _flat else start.normalized()
	var c := start - up * 14.0
	# In rock all round: a cave there may have a way out to the day.
	(p.scene.world if _flat else p.scene).edit_sphere(c, 6.0, 1, VoxelRings.make_value(Color(0.6, 0.5, 0.42), 3))
	_a._dig(c, 2.5)
	var side := up.cross(Vector3.RIGHT).normalized()
	p.scene.camera.look_from(c + side * 1.7 + up * 0.3, c - side * 1.2 - up * 1.9)
	await p._settle()
	var water: VoxelWater = p.scene.water
	var poured := 0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000:
		if poured < 5 and water.pour_units(c - up * 1.0, water.get_bucket_units()) > 0:
			poured += 1
		await p._frames(1)
	var bucket: BucketView = (p.scene.edit_tool if _flat else p.scene.tool).bucket_view
	bucket.force_visible = true
	bucket.fill = 0.8
	var got := {}
	for look: Array in [["dim", 0, 0.15], ["black", 0, 0.0], ["lamp", 2, 0.0]]:
		await _lamp(look[1])
		p.scene.lantern.force_visible = true
		_floor(look[2])
		await p._frames(250)
		var img: Image = p._image()
		img.save_png("res://shots/dark_%s_%s.png" % [tag, look[0]])
		got[look[0]] = _bright(img)
	await _lamp(0)
	bucket.force_visible = false
	p._check("a hollow deep in the ground is pitch black, its pond and the bucket too", poured == 5 and got["black"][0] <= 3 and got["dim"][0] > 30 and got["lamp"][1] > 25.0,
			"brightest of 255 / mean: dim %d / %.1f, pitch black %d / %.2f, by lamplight %d / %.1f; %d m^3 of water" % (got["dim"] + got["black"] + got["lamp"] + [poured]))
	for v in ["ground", "sea"]:
		if v == "sea":
			if not _flat or not p.scene.go_to_sea():
				continue
		else:
			p.scene.camera.look_from(_views[v][0], _views[v][1])
		await p._settle()
		var pics := []
		for least in [0.15, 0.15, 0.0]:  # (the first two: what moves by itself)
			_floor(least)
			await p._frames(200)
			pics.append(p._image().get_data())
			if pics.size() > 1:
				p._image().save_png("res://shots/dark_%s_%s_%s.png" % [tag, v, "dim" if least > 0.0 else "black"])
		var still: float = _a._far_apart(pics[0], pics[1])
		var apart: float = _a._far_apart(pics[1], pics[2])
		p._check("%s: out in the open it hardly changes" % v, apart < still + 3.0, "%.2f of 255 apart on average, %.2f with nothing changed" % [apart, still])
	await _specks()
	var eye: EyeLight = p.scene.get_children().filter(func(n: Node) -> bool: return n is EyeLight)[0]
	var ms := []
	for i in 200:
		await p._frames(1)
		ms.append(eye.ms)
	ms.sort()
	p._check("the sky at the camera costs next to nothing", ms[100] < 0.05, "%.4f ms a frame, %.4f at most" % [ms[100], ms[199]])
	_floor(_a.cave_light())


## The open sea has no dark specks where a notch in the ground under it sees no sky: its pixels (blue without the sky's rays)
## that the rays make much darker. (In clear shallows the notches themselves show, rightly: some 150 in the flat world.)
func _specks() -> void:
	if _flat:
		if not p.scene.go_to_sea():
			return
	else:
		p.scene.camera.look_from(p._places["corner"][0], p._places["corner"][1])
	VoxelWater.hold_clock(100.0)
	await p._settle()
	var pics := []
	for mode in [1, 2]:
		_a._shade(mode)
		_floor(0.0)
		await p._frames(200)
		pics.append(p._image().get_data())
	p._image().save_png("res://shots/dark_%s_specks.png" % ("flat" if _flat else "planet"))
	var sea := 0
	var dark := 0
	for i in range(0, pics[0].size(), 3):
		if pics[0][i + 2] > 60 and pics[0][i + 2] > pics[0][i] * 1.6:
			sea += 1
			dark += 1 if pics[0][i + 2] - pics[1][i + 2] > 15 else 0
	VoxelWater.hold_clock(-1.0)
	p._check("no dark specks on the open sea", sea > 50000 and dark < 400, "%d of the sea's %d pixels more than 15 of 255 darker with the sky's rays" % [dark, sea])


func _shots() -> void:
	for v: String in _views:
		p.scene.camera.look_from(_views[v][0], _views[v][1])
		await p._settle()
		for look: Array in [["dim", 0, 0.15], ["dim_lamp", 2, 0.15], ["black", 0, 0.0], ["black_lamp", 2, 0.0], ["black_light", 1, 0.0]]:
			await _lamp(look[1])
			p.scene.lantern.force_visible = true
			_floor(look[2])
			await p._frames(150)
			p._image().save_png("res://shots/lamp_%s_%s_%s.png" % ["flat" if _flat else "planet", v, look[0]])
	_floor(_a.cave_light())
	p.scene.lantern.force_visible = false
