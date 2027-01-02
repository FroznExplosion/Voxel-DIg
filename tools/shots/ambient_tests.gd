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
##     Under 0.5 of 255 a frame, or no more for the detail it has than without: FSR2 moves edges, and shade gives them contrast
##     (steep ground moves 0.53 without any; averages all but frozen move as much, so it is not the rays).
##   --part=ambient-walk: the first two of these alone.
##   --part=ambient-ghost: what FSR2 still shows of ground dug away, and what telling it of new surfaces costs elsewhere.
##   --part=ambient-hole: the last of these alone.
##   --part=ambient-shots: open ground, a dug pit, an overhang and a cave as the game draws them, without and with corner
##     shade, and with the sky's at several VoxelRenderer.sky_floor: shots/ambient_<world>_<what>_<look>.png.
##   --part=ambient-sky: the open sky each face sees (debug view "Ambient") at hundreds of points against many exact CPU
##     rays from each; a sealed room is dark, flat ground in the open keeps its light, a hole in the roof lets it in.
##   --part=ambient-pieces: a loose block over a slab keeps the sky from it as exact rays through its box say; the passes' GPU
##     time with 0 to 32 blocks about.
##   --part=ambient-bounce (the planet): the light sunlit ground throws back (debug view "Bounce light") at points in dug
##     views against exact CPU rays, each looked at from where it lands to the sun; the sky pass's GPU time with it and without.
##   --part=ambient-bounce-shots: those views as the game draws them, without and with: shots/bounce_<what>_<off|on>.png.
##   --part=ambient-time: GPU ms of the march, the ambient pass and the sun pass, with corner shade and without (medians), and how
##     the frames spread. Whole passes slower by the same 0.24 ms, some and not others: another program is using the card
##     (nvidia-smi's utilization.gpu is 0% before a run on a quiet desktop).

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
		"ambient-walk":
			await _steady(false)
		"ambient-shots":
			await _shots()
		"ambient-ghost":
			await _ghosts()
		"ambient-hole":
			await _holes()
		"ambient-sky":
			await _sky()
		"ambient-pieces":
			await _pieces()
		"ambient-bounce":
			await _bounce()
		"ambient-bounce-shots":
			await _bounce_shots()
		"ambient-room":
			await _room()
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
	# Some of the ground can still be on its way after a jump, the scene settled or not.
	await _rest(place)


## Until three pictures, ten frames apart, are the same.
func _rest(place: String) -> void:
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
		await _rest(place)  # (a pixel on a voxel's edge went over to the next voxel some frames after, with the pass or without)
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
			# With shadows Off the sun's part goes through a second image: rounded once more. (Else a few pixels, by one step: as many
			# differ between two pictures without the pass, now and then.)
			p._check("%s: with all the ambient light left nothing changes" % name, d[1] <= 1 and (mode == 0 or d[0] <= 50), "%d of %d pixels apart, by %d of 255 at most; two pictures without the pass: %d, by %d" % [d[0], d[2], d[1], again[0], again[1]])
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
			var mode := turn % 3
			_shade(mode)
			await p._frames(8)
			for i in 20:
				await p.get_tree().process_frame
				var r: Dictionary = p.scene.renderer.get_stats()
				for k in ["march", "ambient", "shadow", "sky"]:
					ms.get_or_add("%s %d" % [k, mode], []).append(r[k + "_gpu_ms"])
		_shade(0)
		var out := []
		OS.execute("nvidia-smi", ["--query-gpu=clocks.gr,clocks.mem,pstate,temperature.gpu", "--format=csv,noheader"], out)
		var spread := ""
		for k: String in ["march 0", "shadow 0", "shadow 1", "shadow 2", "sky 2"]:
			var a: Array = ms[k].duplicate()
			a.sort()
			spread += "  %s: %.2f %.2f %.2f %.2f %.2f" % [k, a[a.size() / 20], a[a.size() / 4], a[a.size() / 2], a[a.size() * 3 / 4], a[a.size() * 19 / 20]]
		print("[ambient]    gpu %s  5/25/50/75/95%%%s" % [str(out[0]).strip_edges(), spread])
		print("[ambient] time %-9s march %.3f sun %.3f | with corners: march %.3f ambient pass %.3f sun %.3f | with sky: sky pass %.3f ambient pass %.3f" % [place, p._median(ms["march 0"]), p._median(ms["shadow 0"]), p._median(ms["march 1"]), p._median(ms["ambient 1"]), p._median(ms["shadow 1"]), p._median(ms["sky 2"]), p._median(ms["ambient 2"])])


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


func _steady(dig := true) -> void:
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
		var side := _free_way(eye, to, up)
		var moves := []
		var details := []
		var walks := []
		var plain := []
		for mode in 3:
			var off := 0.0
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
			details.append(_detail(a))
			# 1.5 cm a frame, sideways where there is room (walking, at 100 frames a second): where it is after 60 against what it settles to.
			sum = 0.0
			for turn in 3:
				for i in 60:
					p.scene.camera.look_from(eye + side * 0.015 * (60 * turn + i + 1), to + side * 0.015 * (60 * turn + i + 1))
					await p._frames(1)
				a = p._image().get_data()
				await p._frames(60)
				var there: PackedByteArray = p._image().get_data()
				sum += _far_apart(a, there) / 3.0 / _detail(there)
				off += _on_faces(a, there, p._image().get_width()) / 3.0
			walks.append(sum)
			plain.append(off)
		for mode in [1, 2]:
			var name := "%s, %s" % [place, ["", "corners", "corners and sky"][mode]]
			p._check("%s: a still picture stays still" % name, moves[mode] < 0.5 or moves[mode] / details[mode] < 1.05 * moves[0] / details[0],
					"frame to frame, of 255: without %.3f, with %.3f; as a share of the picture's detail %.4f, %.4f" % [moves[0], moves[mode], moves[0] / details[0], moves[mode] / details[mode]])
			p._check("%s: nothing crawls while walking" % name, plain[mode] < plain[0] + 0.5, "walking against standing there, on the faces of voxels, of 255: without %.2f, with %.2f; everywhere, edges and all, as a share of the picture's detail: %.3f, %.3f" % [plain[0], plain[mode], walks[0], walks[mode]])
		if dig:
			await _hole(place, eye, to)
		_shade(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


## A way to walk 3 m from `eye` without going into the ground (in the cave sideways is through its wall, and from inside
## the rock one sees other caves): right, left, back or ahead, the first with room, else the one with the most.
func _free_way(eye: Vector3, to: Vector3, up: Vector3) -> Vector3:
	var right := (to - eye).cross(up).normalized()
	var ahead := up.cross(right)
	var best := right
	var most := 0.0
	for way: Vector3 in [right, -right, -ahead, ahead]:
		var room := 0.0
		while room < 3.0 and p.scene.world.raycast(eye, way, room + 0.25).is_empty():
			room += 0.25
		if room > most:
			most = room
			best = way
	if most < 3.0:
		print("[ambient] only %.2f m of room to walk 2.7 m" % most)
	return best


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
## `air`: a ball there instead, with nothing but sky behind it.
func _hole(place: String, eye: Vector3, to: Vector3, air := Vector3.INF) -> void:
	var w: VoxelRings = p.scene.world
	var d := (to - eye).normalized()
	var hit: Dictionary = w.raycast(eye, d, 40.0)
	if hit.is_empty() and air == Vector3.INF:
		print("[ambient] %s: no ground near to dig in" % place)
		return
	var c := air
	if air == Vector3.INF:
		var g := Vector3(hit.hit) + Vector3.ONE * 0.5
		c = g * 0.05 if p.scene is RingScene else w.grid_to_world(g)
	p.scene.camera.look_from(c - d * minf(4.0, 0.9 * eye.distance_to(c)), c)
	_edit(c, 1)
	await p._settle()
	var left := [[0.0, 0.0, 0.0, 0.0], [0.0, 0.0, 0.0, 0.0]]  # without and with: after 1, 5, 10 and 20 frames
	var whole := 0
	for k in 10:
		var exact := k >= 8
		p._exact(exact)
		p._view(false)
		_shade(2 * (k % 2), 1.0 if exact else 0.5)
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
				print("[ambient]    %s, no FSR2, of the old picture after 1, 5, 10, 20 frames: %.1f %.1f %.1f %.1f%%" % ([place] + on.map(func(q: PackedByteArray) -> float: return 100.0 * _ghost(before, q, last))))
				print("[ambient]    %s, corner shade %d: first frame and last %d pixels apart, by %d" % [place, k % 2, e[0], e[1]])
		else:
			for t in 4:
				left[k % 2][t] += 25.0 * _ghost(before, on[t], last)
		_edit(c, 1)
		await p._settle()
	p._exact(false)
	p._check("%s: a hole is there as soon with corner and sky shade" % place, left[1][0] <= left[0][0] + 15.0 and left[1][3] <= left[0][3] + 3.0 and whole >= 1,
			"FSR2 still shows of the old picture after 1, 5, 10, 20 frames: without %.0f %.0f %.0f %.0f%%, with %.0f %.0f %.0f %.0f%%; without FSR2 the first frame is the last, without and with: %d of 2" % (left[0] + left[1] + [whole]))


func _holes() -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	for place: String in _places():
		if not place in ["over", "far", "mountain"]:
			await p._look(p._places[place])
			p._sun(45.0)
			await _hole(place, p._places[place][0], p._places[place][1])
			_shade(0)
	var name: String = _places()[0]
	await p._look(p._places[name])
	p._sun(45.0)
	var eye: Vector3 = p._places[name][0]
	var up: Vector3 = p._up if "_up" in p else Vector3.UP
	var ahead: Vector3 = (p._places[name][1] - eye).normalized()
	ahead = (ahead - up * ahead.dot(up)).normalized() + up * 1.2
	await _hole("the sky behind it", eye, eye + ahead, eye + up * 3.0 + ahead.normalized() * 4.0)
	_shade(0)
	p.scene.world.islands_enabled = true
	VoxelWater.hold_clock(-1.0)


func _dig(c: Vector3, r: float) -> void:
	(p.scene.world if p.scene is RingScene else p.scene).edit_sphere(c, r, 0, 0)


func _ground(q: Vector3) -> Vector3:
	if p.scene is RingScene:
		return Vector3(q.x, p.scene.world.terrain_height(q.x, q.z), q.z)
	return q.normalized() * p.scene.planet.surface_radius(q.normalized())


## Open ground, a dug pit, an overhang and a cave near the start (lamp_tests.gd's too): name -> [eye, target]. The caller
## has loose pieces off.
func dig_views() -> Dictionary:
	var flat: bool = p.scene is RingScene
	var start: Vector3 = p._places["spawn" if flat else "ground"][0]
	await p._look(p._places["spawn" if flat else "ground"])
	var up: Vector3 = Vector3.UP if flat else start.normalized()
	p._sun(45.0)
	# Towards the highest ground 25 m off: what is dug that way stays under it.
	var ahead := up.cross(p._sun(45.0)).normalized()
	var best := -INF
	for i in 24:
		var way := up.cross(p._sun(45.0)).normalized().rotated(up, TAU * i / 24.0)
		var h := (_ground(start + way * 25.0) - start).dot(up)
		if h > best:
			best = h
			ahead = way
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
	return views


func _shots() -> void:
	VoxelWater.hold_clock(100.0)
	p.scene.world.islands_enabled = false
	var flat: bool = p.scene is RingScene
	var views := await dig_views()
	for v: String in views:
		p.scene.camera.look_from(views[v][0], views[v][1])
		await p._settle()
		for look: Array in [["off", 0, 0.0], ["corners", 1, 0.0], ["sky_30", 2, 0.3], ["sky_15", 2, 0.15], ["sky_5", 2, 0.05], ["sky_0", 2, 0.0]]:
			_shade(look[1])
			_each(func(r: VoxelRenderer) -> void: r.set_sky_floor(look[2]))
			await p._frames(150)
			p._image().save_png("res://shots/ambient_%s_%s_%s.png" % ["flat" if flat else "planet", v, look[0]])
			if look[0] == "sky_0":
				var img: Image = p._image()
				var sum := 0.0
				for y in range(0, img.get_height(), 8):
					for x in range(0, img.get_width(), 8):
						sum += img.get_pixel(x, y).get_luminance()
				print("[ambient] %s at 0: the picture's mean brightness %.3f" % [v, sum / (img.get_height() / 8 * (img.get_width() / 8))])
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


## Cosine-weighted directions over the half dome of n.
func _dome(n: Vector3, count: int) -> Array[Vector3]:
	var a := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
	var b := n.cross(a)
	var out: Array[Vector3] = []
	for i in count:
		var r := sqrt((i + 0.5) / count)
		var t := i * 2.399963
		out.append((a * r * cos(t) + b * r * sin(t) + n * sqrt(1.0 - r * r)).normalized())
	return out


## VoxelRenderer.sky_floor as the setting has it.
func cave_light() -> float:
	return Settings.CAVE_LIGHT[int(Settings.get_value(&"cave_dark"))]


func _sky_view(on: bool, corner_dark := 0.0) -> void:
	_shade(2 if on else 0, corner_dark if on else 0.5)
	_each(func(r: VoxelRenderer) -> void: r.set_sky_floor(0.0 if on else cave_light()); r.set_debug_view(8 if on else 0))


func _share_at(img: Image, px: Vector2i) -> float:
	return img.get_pixelv(px).srgb_to_linear().g


## Points all over the picture in a shuffled order: 20 s of them are a fair sample (from the top down, as it was, a slow
## moment left out the ground near by). The gate, 0.05, is for all the places together; one alone may have 0.065 (the
## flat world's steep slope, 8-18 m off, where a voxel is 2-3 pixels and a ray serves four: 0.046-0.06).
func _sky() -> void:
	var points: Array[Vector2i] = []
	for y in range(13, p._image().get_height(), 41):
		for x in range(11, p._image().get_width(), 53):
			points.append(Vector2i(x, y))
	seed(5)
	points.shuffle()
	var all := 0.0
	var places := 0
	for place: String in _places():
		if place in ["over", "far"]:
			continue
		await _hold(place)
		p.scene.physics.debug_show_none()
		_sky_view(true)
		p.scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		await p._frames(300)
		var img: Image = p._image()
		img.save_png("res://shots/sky_%s_%s_view.png" % [p._tag, place])
		var n := 0
		var sum := 0.0
		var bias := 0.0
		var bad := 0
		var by_dist := [[0.0, 0], [0.0, 0], [0.0, 0], [0.0, 0]]
		var truth := 0.0
		var t0 := Time.get_ticks_msec()
		for px in points:
			if Time.get_ticks_msec() - t0 > 20000:
				break
			var m: Array = p._meet(px, 18.0)
			if m.is_empty():
				continue
			var open := 0
			var dirs := _dome(m[1], 256)
			for d in dirs:
				open += 1 if p.scene.world.raycast(p._off(m, d), d, 3000.0).is_empty() else 0
			var want := open / float(dirs.size())
			var off := _share_at(img, px) - want
			n += 1
			truth += want
			sum += absf(off)
			bias += off
			bad += 1 if absf(off) > 0.15 else 0
			var bin := mini(3, int(p.scene.camera.global_position.distance_to(m[0]) / 4.0))
			by_dist[bin][0] += absf(off)
			by_dist[bin][1] += 1
		p._check("%s: the open sky is what exact rays see" % place, n >= 80 and sum / n < 0.065, "%d points: off by %.3f on average, %+.3f all told, %.1f%% by over 0.15; they see %.2f of the sky; to 4, 8, 12, 18 m: %s" % [n, sum / maxi(1, n), bias / maxi(1, n), 100.0 * bad / maxi(1, n), truth / maxi(1, n), " ".join(by_dist.map(func(b: Array) -> String: return "%.3f (%d)" % [b[0] / maxi(1, b[1]), b[1]]))])
		all += sum / maxi(1, n)
		places += 1
		_let_go()
	if places > 2:
		p._check("the open sky is what exact rays see, all places", all / places < 0.05, "off by %.3f on average" % (all / places))
	await _room()


## A sealed room of stone in the air, seen from inside; a hole in its roof; the open slab beside it.
func _room() -> void:
	p.scene.world.islands_enabled = false
	var w: VoxelRings = p.scene.world
	if not p.scene is RingScene:
		await _hollow()
		p.scene.world.islands_enabled = true
		return
	p._exact(true)
	var c: Vector3 = p._build_tower()[0]
	var stone := VoxelRings.make_value(p.STONE, 3)
	var at := c + Vector3(0, 30, 0)  # clear of the hills
	w.edit_box(at + Vector3(-14, -1, -6), at + Vector3(14, 0, 6), 1, stone)
	w.edit_box(at + Vector3(-4, 0, -4), at + Vector3(4, 4, 4), 1, stone)
	w.edit_box(at + Vector3(-3.5, 0, -3.5), at + Vector3(3.5, 3.5, 3.5), 0, 0)
	_sky_view(true)
	p.scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	p.scene.camera.look_from(at + Vector3(-3, 1.7, -3), at + Vector3(1.5, 0.3, 1.5))
	await p._settle()
	await p._frames(200)
	var img: Image = p._image()
	var most := 0.0
	var sum := 0.0
	for y in range(5, img.get_height(), 10):
		for x in range(5, img.get_width(), 10):
			most = maxf(most, _share_at(img, Vector2i(x, y)))
			sum += _share_at(img, Vector2i(x, y))
	p._check("a sealed room sees no sky", most < 0.02, "%.4f on average, %.4f at most" % [sum / ((img.get_height() / 10) * (img.get_width() / 10)), most])
	# The hole: light on the floor under it, frame by frame.
	w.edit_box(at + Vector3(0.5, 3.0, 0.5), at + Vector3(2.5, 4.5, 2.5), 0, 0)
	var spot := Vector2i(p.scene.camera.unproject_position(at + Vector3(1.5, 0.0, 1.5)))
	var rise := []
	for i in 40:
		await p._frames(1)
		rise.append(_around(p._image(), spot))
	await p._frames(300)
	var last := _around(p._image(), spot)
	var half := rise.size()
	for i in rise.size():
		if rise[i] > 0.5 * last:
			half = i
			break
	var shown := []
	for i in [0, 1, 2, 3, 4, 5, 7, 9, 14, 19, 29, 39]:
		shown.append("%.2f" % rise[i])
	p._check("a hole in the roof lets light in within a few frames", half <= 6 and last > 0.03, "half of its last %.3f after %d frames (one or two before it shows); frame by frame %s" % [last, half + 1, " ".join(shown)])
	p.scene.camera.look_from(at + Vector3(10, 1.7, 0), at + Vector3(12.5, 0.0, 0))
	await p._settle()
	await p._frames(200)
	last = _around(p._image(), Vector2i(640, 400))
	var open := 0
	for d in _dome(Vector3.UP, 1000):
		open += 1 if w.raycast(at + Vector3(12.5, 0.0005, 0) + d * 0.001, d, 3000.0).is_empty() else 0
	p._check("flat ground in the open keeps its light", last > 0.97 or absf(last - open / 1000.0) < 0.02, "%.3f of it; exact rays %.3f (the room stands 8.5 m off)" % [last, open / 1000.0])
	_sky_view(false)
	p._exact(false)
	p.scene.world.islands_enabled = true


func _around(img: Image, px: Vector2i) -> float:
	var sum := 0.0
	for j in range(-10, 11, 4):
		for i in range(-10, 11, 4):
			sum += _share_at(img, px + Vector2i(i, j)) / 36.0
	return sum

## What two pictures differ by, of 255, away from edges in the second (they sharpen when the camera stops, the more the
## more the faces beside them differ) and from the sides of the picture (ground just come into view).
func _on_faces(a: PackedByteArray, b: PackedByteArray, w: int) -> float:
	var h := b.size() / 3 / w
	var sum := 0
	var n := 0
	for y in range(h / 10, h - h / 10, 2):
		for x in range(w / 8, w - w / 8, 2):
			var i := (y * w + x) * 3 + 1
			if absi(b[i] - b[i - 9]) < 8 and absi(b[i] - b[i + 9]) < 8 and absi(b[i] - b[i - 9 * w]) < 8 and absi(b[i] - b[i + 9 * w]) < 8:
				sum += absi(a[i] - b[i])
				n += 1
	return float(sum) / maxi(1, n)


func _pieces() -> void:
	p.scene.world.islands_enabled = false
	var w: VoxelRings = p.scene.world
	var c: Vector3 = p._build_tower()[0]
	p._exact(true)
	_sky_view(true)
	p.scene.get_node(^"WorldEnvironment").environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	p._sun(45.0)
	var g := Vector3i((c / 0.05).round())
	var lo := g + Vector3i(60, -18, 60)
	var hi := lo + Vector3i(60, 10, 60)
	var over := c + Vector3(4.5, 1.2, 0.0)
	p.scene.camera.look_from(c + Vector3(3.5, 2.6, 6.0), c + Vector3(4.5, 0.0, 0.0))
	await p._settle()
	var box: Array = p._shown_box(lo, hi, over, Vector3(0.3, 1.0, 0.2), 25.0)
	await p._frames(300)
	var img: Image = p._image()
	img.save_png("res://shots/sky_piece_view.png")
	var n := 0
	var sum := 0.0
	var bias := 0.0
	var least := 1.0
	for y in range(6, img.get_height(), 29):
		for x in range(6, img.get_width(), 37):
			var m: Array = p._meet(Vector2i(x, y), 12.0)
			if m.is_empty() or (m[1] as Vector3).y < 0.9 or absf(m[0].y - c.y) > 0.02:
				continue
			if not p._ray_box(box, p.scene.camera.global_position, (m[0] - p.scene.camera.global_position).normalized()).is_empty():
				continue
			var open := 0
			for d in _dome(Vector3.UP, 200):
				var o: Vector3 = m[0] + Vector3(0, 0.0005, 0)
				open += 1 if p._ray_box(box, o, d).is_empty() and w.raycast(o, d, 300.0).is_empty() else 0
			var off := _share_at(img, Vector2i(x, y)) - open / 200.0
			least = minf(least, open / 200.0)
			n += 1
			sum += absf(off)
			bias += off
	p._check("a loose block keeps the sky from the ground under it", n > 100 and sum / n < 0.05 and least < 0.5, "%d points: off by %.3f on average, %+.3f all told; the darkest sees %.2f" % [n, sum / maxi(1, n), bias / maxi(1, n), least])
	_sky_view(false)
	p._exact(false)
	p.scene.camera.look_from(c + Vector3(3.0, 9.0, 11.0), c + Vector3(0, 0.6, 0))
	await p._settle()
	_shade(2)
	for count in [0, 1, 8, 32]:
		p.scene.physics.debug_show_none()
		for i in count:
			p._shown_box(lo, lo + Vector3i(20, 10, 14), c + Vector3(-5.0 + 1.5 * (i % 8), 1.5 + 0.2 * (i % 3), -4.0 + 2.2 * (i / 8)), Vector3(1.0, 0.4, 0.2), 20.0 * i)
		await p._frames(60)
		var sky := []
		var amb := []
		for i in 100:
			await p._frames(1)
			var r: Dictionary = p.scene.renderer.get_stats()
			sky.append(r.sky_gpu_ms)
			amb.append(r.ambient_gpu_ms)
		print("[ambient] %2d loose pieces (%d drawn): sky pass %.3f ms, ambient pass %.3f ms" % [count, p.scene.renderer.get_stats().objects_drawn, p._median(sky), p._median(amb)])
	p.scene.physics.debug_show_none()
	_shade(0)
	p.scene.world.islands_enabled = true


## Every pixel of the view "Ambient": [mean, most, pixels over 0.02].
func _leaks(img: Image) -> Array:
	var sum := 0.0
	var most := 0.0
	var n := 0
	for y in img.get_height():
		for x in img.get_width():
			var v := _share_at(img, Vector2i(x, y))
			sum += v
			most = maxf(most, v)
			n += 1 if v > 0.02 else 0
	return [sum / (img.get_width() * img.get_height()), most, n]


## A hollow 5 m across and 12 m down with no way out, on the planet: at two areas' border and on a cube edge.
func _hollow() -> void:
	p._exact(true)
	for place in ["ground", "border", "edge"]:
		await p._look(p._places[place])
		var up: Vector3 = p._up
		var c: Vector3 = _ground(p._places[place][0]) - up * 12.0
		p.scene.edit_sphere(c, 2.5, 0, 0)
		var side := up.cross(Vector3.RIGHT).normalized()
		p.scene.camera.look_from(c + side * 1.6, c - side - up * 0.6)
		await p._settle()
		_sky_view(true)
		p.scene.get_node(^"WorldEnvironment" if p.scene.has_node(^"WorldEnvironment") else p.scene.environment.get_path()).environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		await p._frames(250)
		var img: Image = p._image()
		img.save_png("res://shots/sky_hollow_%s.png" % place)
		var l := _leaks(img)
		p._check("%s: a hollow deep in the ground sees no sky" % place, l[0] < 0.005 and l[2] == 0, "%.5f on average (the haze in front of it), %.3f at most, %d pixels over 0.02" % l)
		_sky_view(false)
	p._exact(false)


func _bounced(on: bool) -> void:
	_each(func(r: VoxelRenderer) -> void: r.set_bounce_light(on))


func _bounce_shots() -> void:
	p.scene.world.islands_enabled = false
	var views := await dig_views()
	_shade(2)
	_each(func(r: VoxelRenderer) -> void: r.set_sky_floor(0.0))
	_each(func(r: VoxelRenderer) -> void: r.set_sun_shadows(1))
	for v: String in views:
		p.scene.camera.look_from(views[v][0], views[v][1])
		await p._settle()
		for on: bool in [false, true]:
			_bounced(on)
			await p._frames(150)
			p._image().save_png("res://shots/bounce_%s_%s.png" % [v, "on" if on else "off"])
	_bounced(false)
	_shade(0)
	p.scene.world.islands_enabled = true


## What a point's rays bring back by the CPU: rays into its half dome, each that meets ground looked at from there to the
## sun; the ground's own colour, over the ambient light the point's face has in the open.
func _bounce_truth(m: Array, sun: Vector3) -> Color:
	var w: VoxelRings = p.scene.world
	var dirs := _dome(m[1], 256)
	var sum := Color(0, 0, 0)
	for d in dirs:
		var from: Vector3 = p._off(m, d)
		var h: Dictionary = w.raycast(from, d, 3000.0)
		if h.is_empty():
			continue
		var a: Vector3 = w.grid_to_world(Vector3(h.before) + Vector3.ONE * 0.5)
		var b: Vector3 = w.grid_to_world(Vector3(h.hit) + Vector3.ONE * 0.5)
		var n := (a - b).normalized()
		var lit := n.dot(sun)
		# On the face itself (h.position is somewhere in the voxel's skin).
		var on := from + d * ((a + b) * 0.5 - from).dot(n) / d.dot(n)
		if not (lit > 0.0 and w.raycast(on + n * 0.001 + sun * 0.001, sun, 3000.0).is_empty()):
			lit = 0.0
		# The sky over that place, and what comes of it again and again (voxel_sky.glsl: 1.35).
		var open := 0
		var half := _dome(n, 12)
		for s in half:
			open += 1 if w.raycast(on + n * 0.001 + s * 0.001, s, 3000.0).is_empty() else 0
		var there: Color = p.scene.GROUND_COLOR.lerp(p.scene.SKY_COLOR, n.dot(on.normalized()) * 0.5 + 0.5) * (1.35 * open / half.size())
		var v := w.expected_voxel(0, h.hit)
		var c := Color(((v >> 11) & 31) / 31.0, ((v >> 5) & 63) / 63.0, (v & 31) / 31.0).srgb_to_linear()
		sum += c * (p.scene.SUN_COLOR * lit + there)
	sum = sum / float(dirs.size())
	var up: Vector3 = (m[0] as Vector3).normalized()
	var amb: Color = p.scene.GROUND_COLOR.lerp(p.scene.SKY_COLOR, m[1].dot(up) * 0.5 + 0.5)
	return Color(sum.r / amb.r, sum.g / amb.g, sum.b / amb.b)


func _bounce() -> void:
	p.scene.world.islands_enabled = false
	var views := await dig_views()
	var sun: Vector3 = p._sun(45.0)
	_shade(2, 0.0)
	_bounced(true)
	var points: Array[Vector2i] = []
	for y in range(13, p._image().get_height(), 41):
		for x in range(11, p._image().get_width(), 53):
			points.append(Vector2i(x, y))
	seed(5)
	points.shuffle()
	var env: Environment = p.scene.environment.environment
	for v: String in ["ground", "pit", "overhang"]:
		p.scene.camera.look_from(views[v][0], views[v][1])
		await p._settle()
		var ms := {}
		for turn in 8:
			_bounced(turn % 2 == 1)
			await p._frames(12)
			for i in 20:
				await p.get_tree().process_frame
				ms.get_or_add(turn % 2, []).append(p.scene.renderer.get_stats().sky_gpu_ms)
		p._exact(true)
		_each(func(r: VoxelRenderer) -> void: r.set_debug_view(9))
		var tone := env.tonemap_mode
		env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		await p._frames(300)
		var img: Image = p._image()
		img.save_png("res://shots/bounce_%s_view.png" % v)
		var n := 0
		var off := 0.0
		var bias := 0.0
		var truth := 0.0
		for px in points:
			if n >= 100:
				break
			var m: Array = p._meet(px, 18.0)
			if m.is_empty():
				continue
			var want := _bounce_truth(m, sun)
			var got := img.get_pixelv(px).srgb_to_linear()
			if maxf(want.r, maxf(want.g, want.b)) > 0.95:
				continue  # over what the picture can show
			n += 1
			var e := (got.r - want.r + got.g - want.g + got.b - want.b) / 3.0
			off += absf(e)
			bias += e
			truth += (want.r + want.g + want.b) / 3.0
		p._check("%s: the light thrown back is what exact rays bring" % v, n >= 60 and off / n < 0.05 and absf(bias / n) < 0.035,  # (the sun's map does not know the shade of single 5 cm steps: up to 0.03 too light)
				"%d points: off by %.3f on average, %+.3f all told, of %.3f of the ambient light; sky pass %.3f ms without, %.3f with" % [n, off / maxi(1, n), bias / maxi(1, n), truth / maxi(1, n), p._median(ms[0]), p._median(ms[1])])
		env.tonemap_mode = tone
		_each(func(r: VoxelRenderer) -> void: r.set_debug_view(0))
		p._exact(false)
	_bounced(false)
	_shade(0)
	p.scene.world.islands_enabled = true
