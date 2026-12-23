extends RefCounted

## Ambient light (Docs/Handoff-Lighting.md), checked and timed in both worlds: parts of `--shadow`
## (shadow_pass.gd and planet_shadow_pass.gd, whose places, suns and exact view it uses).
##   --part=ambient-same [--write] [--places=a,b]: the picture at every place, shadows Off and Hard, with a loose piece in it, no
##     jitter and the sea's clock held, against the ones `--write` left in shots/ (another build, say): to the byte.
##   --part=ambient-apart: the ambient pass knows the ambient part. With all of it left the picture is the one
##     without the pass; with none left it is the one of a world whose ambient light is black. Off, Hard and Soft.
##   --part=ambient-time: GPU ms of the march, the ambient pass and the sun pass, with and without it (medians).

var p: Node  ## the pass


func _init(pass_node: Node) -> void:
	p = pass_node


func run(part: String) -> void:
	match part:
		"ambient-same":
			await _same()
		"ambient-apart":
			await _apart_part()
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
		var ways := [[0, -1.0], [0, 1.0], [1, -1.0], [1, 1.0]]
		for turn in 24:
			var way: Array = ways[turn % ways.size()]
			_shadows(way[0])
			_share(way[1])
			await p._frames(8)
			for i in 20:
				await p.get_tree().process_frame
				var r: Dictionary = p.scene.renderer.get_stats()
				for k in ["march", "ambient", "shadow"]:
					ms.get_or_add("%s %d %d" % [k, way[0], 1 if way[1] >= 0.0 else 0], []).append(r[k + "_gpu_ms"])
		_share(-1.0)
		_shadows(1)
		var t := "[ambient] time %-9s" % place
		for way: Array in ways:
			var on := 1 if way[1] >= 0.0 else 0
			t += "  | shadows %s, ambient pass %s: march %.3f ambient %.3f sun %.3f" % [["Off", "Hard"][way[0]], ["off", "on"][on], p._median(ms["march %d %d" % [way[0], on]]), p._median(ms["ambient %d %d" % [way[0], on]]), p._median(ms["shadow %d %d" % [way[0], on]])]
		print(t)
