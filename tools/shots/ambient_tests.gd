extends RefCounted

## Ambient light (Docs/Handoff-Lighting.md), checked and timed in both worlds: parts of `--shadow`
## (shadow_pass.gd and planet_shadow_pass.gd, whose places, suns and exact view it uses).
##   --part=ambient-same [--write] [--places=a,b]: the picture at every place, shadows Off and Hard, with a loose piece in it, no
##     jitter and the sea's clock held, against the ones `--write` left in shots/ (another build, say): to the byte.
##   --part=ambient-apart: the ambient pass knows the ambient part. With all of it left the picture is the one
##     without the pass; with none left it is the one of a world whose ambient light is black. Off, Hard and Soft.
##   --part=ambient-corners: corner shade (debug view "Ambient") at hundreds of ring 0 points against the same shade worked
##     out here from the CPU's voxels around each; a lump looks the same in the world and as a loose piece.
##     From a place with no voxel near, the picture is the one without it, to the byte.
##   --part=ambient-steady: as the game draws (FSR2), with corner shade and without: how much a still picture moves, how far
##     the picture seen walking is from the one it settles to there, and what still shows of the ground in a new hole's first frame.
##   --part=ambient-ghost: what FSR2 still shows of ground dug away, and what telling it of new surfaces costs elsewhere.
##   --part=ambient-hole: the last of these alone.
##   --part=ambient-shots: open ground, a dug pit, an overhang and a cave as the game draws them: shots/ambient_<world>_<what>_
##     <corner_dark>.png (0: off).
##   --part=ambient-time: GPU ms of the march, the ambient pass and the sun pass, with corner shade and without (medians).

var p: Node  ## the pass
var _height := 800  ## of the picture


func _init(pass_node: Node) -> void:
	p = pass_node


func run(part: String) -> void:
	match part:
		"ambient-same":
			await _same()
		"ambient-apart":
			await _apart_part()
		"ambient-corners":
			await _corners()
		"ambient-steady":
			await _steady()
		"ambient-shots":
			await _shots()
		"ambient-ghost":
			await _ghosts()
		"ambient-hole":
			await _holes()
		"ambient-time":
			await _time()


## The places asked for (--places=a,b), near ones first: after the 1.2 km jump back from the valley the GPU's brick
## pages can run out (magenta ground), not the same ground each time.
func _places() -> Array:
	var near := ["spawn", "over", "steep", "cave"]
	var all: Array = near.filter(func(q: String) -> bool: return p._places.has(q)) + p._places.keys().filter(func(q: String) -> bool: return not q in near)
	return all.filter(func(q: String) -> bool: return p._only == "" or q in p._only.split(","))


## Every renderer of the scene (the planet keeps a second one for the next area's rings).
func _each(what: Callable) -> void:
	for r: VoxelRenderer in (p.scene.renderers if "renderers" in p.scene else [p.scene.renderer]):
		what.call(r)


func _shadows(mode: int) -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_sun_shadows(mode))


## At a place with everything held still, and a lump of its ground, turned, loose in the air over it.
func _hold(place: String) -> void:
	_shade(0)  # on by default
	p._sun(45.0)
	await p._look(p._places[place])
	p._sun(45.0)  # over this place's horizon, on the planet
	var at: Vector3 = p._places[place][1]
	var w: VoxelRings = p.scene.world
	var c := Vector3i((w.world_to_grid(at) if w.has_method(&"world_to_grid") else at / 0.05).floor())
	p.scene.physics.debug_show_piece(c - Vector3i(16, 16, 16), c + Vector3i(16, 12, 16), Vector3(0, 2.2, 0), Vector3(1.0, 0.4, 0.2), 33.0)
	await p._frames(20)
	VoxelWater.hold_clock(100.0)
	p.scene.set_process(false)
	p._exact(true)
	p._view(false)
	# Some of the ground can still be on its way after a jump, the scene settled or not: until three pictures are the same.
	var was: PackedByteArray = await _picture()
	var same := 0
	for i in 60:
		await p._frames(10)
		var now: PackedByteArray = p._image().get_data()
		same = same + 1 if now == was else 0
		was = now
		if same == 3:
			return
	print("[ambient] %s: the picture never stood still" % place)


func _let_go() -> void:
	p.scene.set_process(true)
	p.scene.physics.debug_show_none()
	VoxelWater.hold_clock(-1.0)
	p._exact(false)
	_shadows(1)
	_shade(0)


## How far apart two pictures are: [pixels apart, the most of 255 a colour is off, pixels].
func _apart(a: PackedByteArray, b: PackedByteArray) -> Array:
	var n := 0
	var most := 0
	for i in range(0, a.size(), 3):
		var d := maxi(absi(a[i] - b[i]), maxi(absi(a[i + 1] - b[i + 1]), absi(a[i + 2] - b[i + 2])))
		n += 1 if d > 0 else 0
		most = maxi(most, d)
	return [n, most, a.size() / 3]


func _same() -> void:
	var write := "--write" in OS.get_cmdline_user_args()
	for place: String in _places():
		await _hold(place)
		for mode in 2:
			_shadows(mode)
			await p._frames(6)
			var img: Image = p._image()
			var path := "res://shots/same_%s_%s_%s.png" % [p._tag, place, ["off", "hard"][mode]]
			if write:
				img.save_png(path)
				continue
			var was := Image.load_from_file(path)
			was.convert(Image.FORMAT_RGB8)
			var d := _apart(was.get_data(), img.get_data())
			if d[0] > 0:
				img.save_png(path.replace("same_", "same_now_"))
			p._check("%s, shadows %s: the same picture as before" % [place, ["Off", "Hard"][mode]], d[0] == 0 and int(p.scene.renderer.get_stats().objects_drawn) == 1,
					"%d of %d pixels apart, by %d of 255 at most; %d piece in it" % [d[0], d[2], d[1], p.scene.renderer.get_stats().objects_drawn])
		_let_go()


func _share(v: float) -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_ambient_share(v))


## The light at a place, its ambient part in full or black.
func _light(ambient: bool) -> void:
	var flat: bool = p.scene is RingScene
	var dir: Vector3 = p._sun(45.0)
	var sun: Color = p.scene.sun.light_color * p.scene.sun.light_energy if flat else p.scene.SUN_COLOR
	var sky: Color = Color(0.36, 0.44, 0.58) if flat else p.scene.SKY_COLOR
	var ground: Color = Color(0.2, 0.18, 0.16) if flat else p.scene.GROUND_COLOR
	_each(func(r: VoxelRenderer) -> void: r.set_lighting(dir, sun, sky if ambient else Color.BLACK, ground if ambient else Color.BLACK))


func _picture() -> PackedByteArray:
	await p._frames(6)
	return p._image().get_data()


func _apart_part() -> void:
	for place: String in _places():
		await _hold(place)
		# The water and the planet pass light what they draw with the sky's colour too: the voxels alone.
		var water: VoxelWater = p.scene.renderer.get_water()
		var planet: VoxelPlanet = p.scene.renderer.get_planet()
		_each(func(r: VoxelRenderer) -> void: r.set_water(null); r.set_planet(null))
		for mode in 3:
			var name := "%s, shadows %s" % [place, ["Off", "Hard", "Soft"][mode]]
			_shadows(mode)
			_light(true)
			_share(-1.0)
			var plain := await _picture()
			var again := _apart(plain, await _picture())  # the picture against itself: what the pass has no part in
			_share(1.0)
			var whole := await _picture()
			_share(0.0)
			var none := await _picture()
			_light(false)
			_share(-1.0)
			var black := await _picture()
			_light(true)
			var d := _apart(plain, whole)
			# With shadows Off the sun's part goes through a second image: rounded once more.
			p._check("%s: with all the ambient light left nothing changes" % name, d[1] <= (1 if mode == 0 else 0), "%d of %d pixels apart, by %d of 255 at most; two pictures without the pass: %d, by %d" % [d[0], d[2], d[1], again[0], again[1]])
			var e := _apart(none, black)
			var far := _apart(none, plain)
			p._check("%s: with none left it is the picture of a black sky" % name, e[1] <= 1 and far[0] > 20000, "%d pixels apart, by %d of 255 at most (from the full picture %d, by %d)" % [e[0], e[1], far[0], far[1]])
		_each(func(r: VoxelRenderer) -> void: r.set_water(water); r.set_planet(planet))
		_let_go()


## As the game draws (FSR2, its render scale), 24 turns of 20 frames each: the machine's ups and downs fall on all alike.
func _time() -> void:
	for place: String in _places():
		await p._look(p._places[place])
		p._sun(45.0)
		var ms := {}
		for turn in 24:
			var mode := turn % 2
			_shade(mode)
			await p._frames(8)
			for i in 20:
				await p.get_tree().process_frame
				var r: Dictionary = p.scene.renderer.get_stats()
				for k in ["march", "ambient", "shadow"]:
					ms.get_or_add("%s %d" % [k, mode], []).append(r[k + "_gpu_ms"])
		_shade(0)
		print("[ambient] time %-9s march %.3f sun %.3f | with corners: march %.3f ambient pass %.3f sun %.3f" % [place, p._median(ms["march 0"]), p._median(ms["shadow 0"]), p._median(ms["march 1"]), p._median(ms["ambient 1"]), p._median(ms["shadow 1"])])


func _shade(mode: int, corner_dark := 0.5) -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_ambient_shade(mode); r.set_corner_dark(corner_dark))


## The share of the ambient light corner shade leaves (the darkest corner black) where a pixel's ray meets level 0
## voxels: [share, distance], or [].
func _corner_truth(px: Vector2i, reach: float) -> Array:
	var cam: Camera3D = p.scene.camera
	var w: VoxelRings = p.scene.world
	var m: Array = p._meet(px, reach)
	if m.is_empty():
		return []
	var r: Dictionary = w.raycast(cam.project_ray_origin(Vector2(px) + Vector2(0.5, 0.5)), cam.project_ray_normal(Vector2(px) + Vector2(0.5, 0.5)), reach)
	var out: Vector3i = r.before - r.hit
	var u := Vector3i(absi(out.y), absi(out.z), absi(out.x))
	var v := Vector3i(absi(out.z), absi(out.x), absi(out.y))
	var g: Vector3 = w.world_to_grid(m[0]) if w.has_method(&"world_to_grid") else m[0] / 0.05
	var at := g - Vector3(r.before)
	var a := clampf(at.dot(Vector3(u)), 0.0, 1.0)
	var b := clampf(at.dot(Vector3(v)), 0.0, 1.0)
	var dark := 0.0
	for i in 2:
		for j in 2:
			var si := u * (2 * i - 1)
			var sj := v * (2 * j - 1)
			var e1 := w.debug_voxel(0, r.before + si) != 0
			var e2 := w.debug_voxel(0, r.before + sj) != 0
			var e3 := w.debug_voxel(0, r.before + si + sj) != 0
			var n := 3 if e1 and e2 else int(e1) + int(e2) + int(e3)
			dark += n / 3.0 * (a if i == 1 else 1.0 - a) * (b if j == 1 else 1.0 - b)
	var dist := cam.global_position.distance_to(m[0])
	var wide := 0.05 / tan(deg_to_rad(cam.fov) * 0.5) * 0.5 * _height / dist
	return [1.0 - smoothstep(1.5, 4.0, wide) * dark, dist]


func _corners() -> void:
	for place: String in _places():
		await _hold(place)
		p.scene.physics.debug_show_none()
		_shade(1, 1.0)
		_each(func(r: VoxelRenderer) -> void: r.set_debug_view(8))
		p.scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		await p._frames(10)
		if place in ["over", "far"]:  # nothing within 18 m
			_each(func(r: VoxelRenderer) -> void: r.set_debug_view(0))
			var on := await _picture()
			_shade(0)
			var d := _apart(on, await _picture())
			p._check("%s: far voxels have no corner shade" % place, d[0] == 0, "%d of %d pixels apart, by %d at most" % [d[0], d[2], d[1]])
			_let_go()
			continue
		var img: Image = p._image()
		img.save_png("res://shots/corners_%s_%s_view.png" % [p._tag, place])
		_height = img.get_height()
		var n := 0
		var right := 0
		var shaded := 0
		var worst := 0.0
		var shown := 0
		for y in range(9, img.get_height(), 23):
			for x in range(7, img.get_width(), 29):
				var t := _corner_truth(Vector2i(x, y), 18.0)
				if t.is_empty():
					continue
				var c := img.get_pixel(x, y).srgb_to_linear()
				var off := absf(c.g - t[0])
				n += 1
				shaded += 1 if t[0] < 0.95 else 0
				right += 1 if off < 0.03 else 0
				if off >= 0.03 and shown < 6:
					shown += 1
					print("[ambient]    (%d, %d), %.1f m away: picture %.3f, voxels say %.3f" % [x, y, t[1], c.g, t[0]])
				worst = maxf(worst, off)
		p._check("%s: corner shade is what the voxels around say" % place, n >= 200 and shaded >= 30 and right >= 0.99 * n, "%d of %d ring 0 points within 0.03, %d of them shaded; the worst %.3f off" % [right, n, shaded, worst])
		_let_go()
	# A lump, in the world and as a piece.
	p._exact(true)
	var flat: bool = p.scene is RingScene
	p.scene.world.islands_enabled = false
	var red := VoxelRings.make_value(p.RED, 3)
	_shade(1, 1.0)
	if flat:
		var c: Vector3 = p._build_tower()[0]
		p._sun(45.0)
		_view_ambient()
		await p._loose_or_not("ambient_flat", c + Vector3(-4.0, 1.4, 3.0), 1.1, [c + Vector3(-2.0, 3.0, 5.6), c + Vector3(-4.0, 1.2, 3.0)],
				func(q: Vector3, r: float, mode: int) -> void: p.scene.world.edit_sphere(q, r, mode, red))
	else:
		await p._look(p._places["border"])
		p._sun(45.0)
		_view_ambient()
		var at: Vector3 = p._places["border"][1] + p._up * 3.5
		await p._loose_or_not("ambient_planet", at, 1.1, [at + (p._places["border"][0] - at).normalized() * 3.0 + p._up, at],
				func(q: Vector3, r: float, mode: int) -> void: p.scene.edit_sphere(q, r, mode, red))
	p.scene.world.islands_enabled = true
	p._exact(false)
	_shade(0)


func _view_ambient() -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_debug_view(8))


## The mean of what two pictures differ by, of 255 (green).
func _far_apart(a: PackedByteArray, b: PackedByteArray) -> float:
	var sum := 0
	for i in range(1, a.size(), 3):
		sum += absi(a[i] - b[i])
	return sum / (a.size() / 3.0)


func _steady() -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	for place: String in _places():
		if place in ["over", "far", "mountain"]:
			continue
		await p._look(p._places[place])
		p._sun(45.0)
		var eye: Vector3 = p._places[place][0]
		var to: Vector3 = p._places[place][1]
		var up: Vector3 = p._up if "_up" in p else Vector3.UP
		var side := (to - eye).cross(up).normalized()
		var moves := []
		var walks := []
		for mode in 2:
			_shade(mode)
			p.scene.camera.look_from(eye, to)
			await p._frames(90)
			var a: PackedByteArray = p._image().get_data()
			var sum := 0.0
			for i in 4:
				await p._frames(1)
				var b: PackedByteArray = p._image().get_data()
				sum += _far_apart(a, b) / 4.0
				a = b
			moves.append(sum)
			# 1.5 cm a frame sideways (walking, at 100 frames a second): where it is after 60 against what it settles to.
			sum = 0.0
			for turn in 3:
				for i in 60:
					p.scene.camera.look_from(eye + side * 0.015 * (60 * turn + i + 1), to + side * 0.015 * (60 * turn + i + 1))
					await p._frames(1)
				a = p._image().get_data()
				await p._frames(60)
				var there: PackedByteArray = p._image().get_data()
				sum += _far_apart(a, there) / 3.0 / _detail(there)
			walks.append(sum)
		p._check("%s: a still picture stays still" % place, moves[1] < maxf(0.5, moves[0] + 0.03), "frame to frame, of 255: without %.3f, with %.3f" % moves)
		p._check("%s: nothing crawls while walking" % place, walks[1] < walks[0] * 1.05, "walking against standing there, as a share of the picture's own detail: without %.3f, with %.3f" % walks)
		await _hole(place, eye, to)
		_shade(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


func _pixels_apart(a: PackedByteArray, b: PackedByteArray, by: int) -> int:
	var n := 0
	for i in range(1, a.size(), 3):
		n += 1 if absi(a[i] - b[i]) > by else 0
	return n


## How much neighbouring pixels differ, of 255: the picture's detail.
func _detail(a: PackedByteArray) -> float:
	var sum := 0
	for i in range(4, a.size(), 3):
		sum += absi(a[i] - a[i - 3])
	return sum / (a.size() / 3.0)


## Where a picture changed for good: how much of the old one still shows in a picture between, 0 to 1 (the share of it
## that fits best). Detail that is not sharp yet counts neither way.
func _ghost(before: PackedByteArray, first: PackedByteArray, last: PackedByteArray) -> float:
	var all := 0.0
	var old := 0.0
	for i in range(1, last.size(), 3):
		var d := before[i] - last[i]
		if absi(d) > 24:
			all += d * d
			old += d * (first[i] - last[i])
	return old / maxf(1.0, all)


func _edit(c: Vector3, mode: int) -> void:
	var to: Object = p.scene.world if p.scene is RingScene else p.scene
	to.edit_sphere(c, 0.5, mode, VoxelRings.make_value(p.STONE, 3))


## The same 1 m ball of stone where the camera looks, dug out again and again: with corner shade and without. As the game
## draws, how much of the ball still shows in the hole's first frame (FSR2 has frames of it); and one pixel
## one ray without FSR2, where the first frame must be the last.
func _hole(place: String, eye: Vector3, to: Vector3) -> void:
	var w: VoxelRings = p.scene.world
	var d := (to - eye).normalized()
	var hit: Dictionary = w.raycast(eye, d, 40.0)
	if hit.is_empty():
		print("[ambient] %s: no ground near to dig in" % place)
		return
	var g := Vector3(hit.hit) + Vector3.ONE * 0.5
	var c: Vector3 = g * 0.05 if p.scene is RingScene else w.grid_to_world(g)
	p.scene.camera.look_from(c - d * minf(4.0, 0.9 * eye.distance_to(c)), c)
	_edit(c, 1)
	await p._settle()
	var left := [[0.0, 0.0, 0.0, 0.0], [0.0, 0.0, 0.0, 0.0]]  # without and with: after 1, 5, 10 and 20 frames
	var whole := 0
	for k in 10:
		var exact := k >= 8
		p._exact(exact)
		p._view(false)
		_shade(k % 2, 1.0 if exact else 0.5)
		await p._frames(90)
		var before: PackedByteArray = p._image().get_data()
		_edit(c, 0)
		var first := PackedByteArray()
		for i in 120:
			await p._frames(1)
			var now: PackedByteArray = p._image().get_data()
			if _pixels_apart(before, now, 24) > 500:
				first = now
				break
		var on := [first]
		for more in [4, 5, 10]:
			await p._frames(more)
			on.append(p._image().get_data())
		await p._frames(70)
		var last: PackedByteArray = p._image().get_data()
		if first.is_empty():
			p._check("%s: a hole shows" % place, false, "not in 120 frames")
			break
		if exact:
			whole += 1 if first == last else 0
			if first != last:
				var e := _apart(first, last)
				print("[ambient]    %s, corner shade %d: first frame and last %d pixels apart, by %d" % [place, k % 2, e[0], e[1]])
		else:
			for t in 4:
				left[k % 2][t] += 25.0 * _ghost(before, on[t], last)
		_edit(c, 1)
		await p._settle()
	p._exact(false)
	p._check("%s: a hole is there as soon with corner shade, and whole in its first frame without FSR2" % place, left[1][0] <= left[0][0] + 5.0 and left[1][3] <= left[0][3] + 3.0 and whole == 2,
			"FSR2 still shows of the old picture after 1, 5, 10, 20 frames: without %.0f %.0f %.0f %.0f%%, with %.0f %.0f %.0f %.0f%%; without FSR2 the first frame is the last: %d of 2" % (left[0] + left[1] + [whole]))


func _holes() -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	for place: String in _places():
		if not place in ["over", "far", "mountain"]:
			await p._look(p._places[place])
			p._sun(45.0)
			await _hole(place, p._places[place][0], p._places[place][1])
			_shade(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


func _dig(c: Vector3, r: float) -> void:
	(p.scene.world if p.scene is RingScene else p.scene).edit_sphere(c, r, 0, 0)


func _ground(q: Vector3) -> Vector3:
	if p.scene is RingScene:
		return Vector3(q.x, p.scene.world.terrain_height(q.x, q.z), q.z)
	return q.normalized() * p.scene.planet.surface_radius(q.normalized())


func _shots() -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	var flat: bool = p.scene is RingScene
	var start: Vector3 = p._places["spawn" if flat else "ground"][0]
	await p._look(p._places["spawn" if flat else "ground"])
	var up: Vector3 = Vector3.UP if flat else start.normalized()
	p._sun(45.0)
	var ahead := up.cross(p._sun(45.0)).normalized()
	var right := ahead.cross(up).normalized()
	var spot := _ground(start + ahead * 4.0)
	var views := {"ground": [_ground(start) + up * 1.65, _ground(start + ahead * 3.5 + right * 0.5)]}
	# A pit 2.4 m wide and 4 m deep.
	var pit := spot + right * 3.0
	for i in 9:
		_dig(pit - up * 0.4 * i, 1.2)
	views["pit"] = [pit + up * 1.9 - ahead * 1.9, pit - up * 1.8]
	# An overhang: a hollow dug in under the ground from the side of a wide hole.
	var hole := _ground(spot - right * 6.0)
	for i in 3:
		_dig(hole + right * (1.2 * i - 1.2), 2.6)
	for i in 5:
		_dig(hole - up * 1.7 + ahead * (2.0 + 0.5 * i) + right * (i % 2), 0.9)
	views["overhang"] = [hole - up * 0.7 - ahead * 0.6, hole - up * 1.5 + ahead * 3.0]
	# A cave: a tunnel from the foot of a shaft, turning, with no way out but the shaft.
	var shaft := _ground(spot + ahead * 14.0)
	for i in 14:
		_dig(shaft - up * 0.5 * i, 0.9)
	for i in 24:
		_dig(shaft - up * 6.0 + ahead * 0.5 * i + right * 2.0 * sin(i * 0.25), 1.3 + 0.25 * sin(i * 1.7))
	views["cave"] = [shaft - up * 5.6 + ahead * 3.5 + right * 1.2, shaft - up * 6.3 + ahead * 10.0]
	if p._places.has("cave"):
		views["natural_cave"] = p._places["cave"]
	for v: String in views:
		p.scene.camera.look_from(views[v][0], views[v][1])
		await p._settle()
		for dark: float in [0.0, 0.35, 0.5, 0.75]:
			_shade(1 if dark > 0.0 else 0, dark)
			await p._frames(90)
			p._image().save_png("res://shots/ambient_%s_%s_%.0f.png" % ["flat" if flat else "planet", v, dark * 100.0])
	_shade(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


## Newly seen surfaces told to FSR2 (VoxelRenderer.new_reactive, voxel_composite.glsl), without and with: what still shows
## of a ball dug away; how much a still picture moves, and moving water; walking; the composite's GPU time.
func _ghosts() -> void:
	p.scene.world.islands_enabled = false
	var w: VoxelRings = p.scene.world
	for place: String in _places():
		if place in ["over", "far", "mountain", "corner"]:
			continue
		await p._look(p._places[place])
		p._sun(45.0)
		var eye: Vector3 = p._places[place][0]
		var to: Vector3 = p._places[place][1]
		var up: Vector3 = p._up if "_up" in p else Vector3.UP
		var side := (to - eye).cross(up).normalized()
		var still := [0.0, 0.0]
		var flows := [0.0, 0.0]
		var walks := [0.0, 0.0]
		var ms := [[], []]
		for k in 4:
			var on := k % 2
			_new_surfaces(on == 1)
			p.scene.camera.look_from(eye, to)
			for clock: float in [100.0, -1.0]:
				VoxelWater.hold_clock(clock)
				await p._frames(90)
				var a: PackedByteArray = p._image().get_data()
				for i in 4:
					await p._frames(1)
					var b: PackedByteArray = p._image().get_data()
					(still if clock > 0.0 else flows)[on] += _far_apart(a, b) / 8.0
					a = b
			VoxelWater.hold_clock(100.0)
			for i in 60:
				p.scene.camera.look_from(eye + side * 0.015 * (i + 1), to + side * 0.015 * (i + 1))
				await p._frames(1)
				ms[on].append(p.scene.renderer.get_stats().composite_gpu_ms)
			var seen: PackedByteArray = p._image().get_data()
			await p._frames(60)
			walks[on] += _far_apart(seen, p._image().get_data()) / 2.0
		var d := (to - eye).normalized()
		var hit: Dictionary = w.raycast(eye, d, 40.0)
		var old := [[0.0, 0.0, 0.0, 0.0], [0.0, 0.0, 0.0, 0.0]]
		var changed := 0
		if not hit.is_empty():
			var g := Vector3(hit.hit) + Vector3.ONE * 0.5
			var c: Vector3 = g * 0.05 if p.scene is RingScene else w.grid_to_world(g)
			p.scene.camera.look_from(c - d * minf(4.0, 0.9 * eye.distance_to(c)), c)
			for k in 4:
				var on := k % 2
				_new_surfaces(on == 1)
				_edit(c, 1)
				await p._settle()
				await p._frames(90)
				var before: PackedByteArray = p._image().get_data()
				_edit(c, 0)
				var seen := []
				for i in 120:
					await p._frames(1)
					var now: Image = p._image()
					if _pixels_apart(before, now.get_data(), 24) > 500:
						seen.append(now)
						break
				for more in [4, 5, 10]:
					await p._frames(more)
					seen.append(p._image())
				await p._frames(90)
				var last: Image = p._image()
				for t in 4:
					old[on][t] += _ghost(before, seen[t].get_data(), last.get_data()) * 50.0
				changed = _pixels_apart(before, last.get_data(), 24)
				if k < 2:
					var name := "res://shots/ghost_%s_%s_%s_" % [p._tag, place, ["without", "with"][on]]
					for t in 4:
						seen[t].save_png(name + "%d.png" % [1, 5, 10, 20][t])
					last.save_png(name + "last.png")
			if changed < 2000:
				print("[ambient] %s: the hole changes too little of the picture to judge (%d pixels)" % [place, changed])
			else:
				p._check("%s: a hole is soon rid of what was there" % place, old[1][1] <= maxf(5.0, 0.5 * old[0][1]) and old[1][0] < old[0][0],
						"of the old picture after 1, 5, 10, 20 frames: without %s, with %s; %d pixels changed" % [_pct(old[0]), _pct(old[1]), changed])
		p._check("%s: nothing else moves more" % place, still[1] <= still[0] + 0.02 and flows[1] <= flows[0] * 1.05 + 0.02 and walks[1] <= walks[0] * 1.05,
				"without and with, of 255: still %.3f %.3f; with the water running %.3f %.3f; walking against standing %.3f %.3f; composite %.4f %.4f ms" % (still + flows + walks + [p._median(ms[0]), p._median(ms[1])]))
	_new_surfaces(true)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


func _new_surfaces(on: bool) -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_new_reactive(0.9 if on else 0.0))


func _pct(a: Array) -> String:
	return "%.0f %.0f %.0f %.0f%%" % a
