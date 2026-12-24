extends Node

## Sun shadows in the flat world (Docs/Handoff-SunShadows.md), checked, pictured and timed.
##   check: at 45 and 16 degrees, on the ground, on slabs and in a cave: the shadow the GPU found (debug
##     view "Shadow", read back: fine in a shot pass, never in play) against the CPU's exact ray through
##     the level-0 voxels (VoxelRings.raycast: ring 0, then the generator and the edit log) at hundreds of
##     ring 0 points: the same for 99%. A tower's shadow on a slab lies where geometry says. A pit is dark in
##     the first frame it shows. The same ground points keep their shadow while the rings move.
##   still: the picture with shadows is the one without, but darker where the view says shadow.
##   pieces: loose pieces, held turned in the air: their shadows on a slab, on each other and a tower's on
##     them, pixel by pixel, lie where geometry says. A block looks the same as a piece and in the world. A
##     pillar cut at its foot has a shadow in every frame, and it falls with it.
##   shots: Off and Hard at both suns: shots/shadow_<place>_<sun>_<off|hard>.png and the debug view.
##   time: GPU ms of the march and the sun pass at each place and sun (medians).
##     godot --path . res://scenes/rings.tscn -- --shadow --no-vsync [--part=check|still|specks|soft|pieces|shots|time]
##   ambient-...: ambient_tests.gd; lamp-...: lamp_tests.gd.
## Settings defaults, never saved. (worktree with override.cfg)

const SUNS := [45.0, 16.0]
const RED := Color(0.85, 0.1, 0.08)
const STONE := Color(0.55, 0.55, 0.52)

var scene: Node  ## the RingScene (planet_shadow_pass.gd: the PlanetScene)
var _checks := 0
var _failed := 0
var _places := {}
var _still_places := ["spawn", "steep"]
var _tag := "shadow"  ## of the pictures
var _only := ""  ## --places=a,b: time only these
var _tonemap := 0
var _edge := 0.0  ## metres: how well a point's place is known, 0: well enough
var _off_face := 0.0005  ## metres: where the exact rays start in front of a face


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
	var h: Vector3 = (scene.sun.global_basis.z * Vector3(1, 0, 1)).normalized()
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
	var w: VoxelRings = scene.world
	var o := cam.project_ray_origin(Vector2(px) + Vector2(0.5, 0.5))
	var d := cam.project_ray_normal(Vector2(px) + Vector2(0.5, 0.5))
	var r: Dictionary = w.raycast(o, d, reach)
	if r.is_empty() or r.far or r.sim:
		return []
	var g := Vector3(r.before - r.hit)
	if absf(g.x) + absf(g.y) + absf(g.z) != 1.0:
		return []
	# The face's plane, by its middle and its axes in the world (on the planet they are not the grid's).
	var mid := Vector3(r.hit) + Vector3(0.5, 0.5, 0.5) + g * 0.5
	var u := Vector3(g.y, g.z, g.x)
	var v := Vector3(g.z, g.x, g.y)
	var face := w.grid_to_world(mid)
	var n := (w.grid_to_world(mid + u * 20.0) - w.grid_to_world(mid - u * 20.0)).cross(w.grid_to_world(mid + v * 20.0) - w.grid_to_world(mid - v * 20.0)).normalized()
	n *= signf(n.dot(w.grid_to_world(mid + g * 20.0) - face))
	return [o + d * ((face - o).dot(n) / d.dot(n)), n]


## Where the exact ray from a met point starts: on the ray itself, _off_face over the face but at most 2 mm on
## (a sun along the face: further on is past the voxel beside the point). Lifted straight off the face
## instead, it cleared the top edges of voxels the ray from the point meets.
func _off(m: Array, sun: Vector3) -> Vector3:
	return m[0] + sun * (minf(_off_face / maxf((m[1] as Vector3).dot(sun), 0.01), 0.002))


## The GPU's shadow against the exact ray's, over a grid of pixels.
func _against_cpu(name: String, sun: Vector3, reach := 18.0) -> void:
	await _frames(4)
	var img := _image()
	var n := 0
	var same := 0
	var dark := 0
	var leaks := 0  # lit on the GPU, shadowed by the exact ray
	var extra := 0  # the other way
	var edges := 0  # mismatches left out: within _edge of a shadow's edge
	for y in range(9, 800, 23):
		for x in range(7, 1280, 29):
			var s := _state(img.get_pixel(x, y))
			if s < 0:
				continue
			var m := _meet(Vector2i(x, y), reach)
			if m.is_empty() or (m[1] as Vector3).dot(sun) <= 0.0:
				continue  # (turned away from the sun: the picture has the face beside it there)
			var hit: Dictionary = scene.world.raycast(_off(m, sun), sun, 6000.0)
			var truth := 1 if hit.is_empty() else 0
			if s != truth and _edge > 0.0:
				# Is the point on a shadow's edge, nearer than its position is known?
				var w: VoxelRings = scene.world
				var a: Vector3 = (m[1] as Vector3).cross(sun).normalized() * _edge
				var b: Vector3 = (m[1] as Vector3).cross(a)
				var other := false
				for q: Vector3 in [a, -a, b, -b]:
					other = other or (1 if scene.world.raycast(_off(m, sun) + q, sun, 6000.0).is_empty() else 0) != truth
				print("[shadow]    pixel (%d, %d), %.1f m away: view %d, exact ray %d%s; hit %s from %s, its face %s" % [x, y, scene.camera.global_position.distance_to(m[0]), s, truth, ", on an edge" if other else "", hit.get("hit", "-"), w.world_to_grid(m[0]), (w.world_to_grid(m[0] + m[1] * 0.05) - w.world_to_grid(m[0])).snapped(Vector3.ONE * 0.1)])
				if not other:
					for q: Vector3 in [a, -a, b, -b]:
						other = other or (1 if scene.world.raycast(_off(m, sun) + q * (0.05 / _edge), sun, 6000.0).is_empty() else 0) != truth
					print("[shadow]       %s" % ("5 cm beside it the exact ray is the other way: far ground is coarser in the picture" if other else "nor within 5 cm of one"))
					other = false
				if other:
					edges += 1
					continue
			n += 1
			dark += 1 - truth
			same += 1 if s == truth else 0
			leaks += 1 if s == 1 and truth == 0 else 0
			extra += 1 if s == 0 and truth == 1 else 0
	_check("%s: the shadow is the exact ray's" % name, n >= 200 and same >= 0.99 * n,
			"%d of %d ring 0 points the same (%.2f%%), %d of them dark; %d lit that should not be, %d dark that should not be%s" % [same, n, 100.0 * same / maxi(1, n), dark, leaks, extra, "; %d more within %.1f mm of a shadow's edge" % [edges, _edge * 1000.0] if _edge > 0.0 else ""])


## Lone pixels: dark with light all round, or lit with shadow all round. Too few for _against_cpu's grid to
## meet, and seen as specks. Each is a sliver of shadow the exact ray also finds, or a wrong pixel.
func _specks(name: String, sun: Vector3, reach := 18.0) -> void:
	await _frames(4)
	var img := _image()
	var w := img.get_width()
	var states := PackedInt32Array()
	states.resize(w * img.get_height())
	for y in img.get_height():
		for x in w:
			states[y * w + x] = _state(img.get_pixel(x, y))
	var n := [0, 0]  # met: dark ones, lit ones
	var right := [0, 0]
	var edges := [0, 0]
	var shown := 0
	for y in range(1, img.get_height() - 1):
		for x in range(1, w - 1):
			var s := states[y * w + x]
			if s < 0:
				continue
			var lone := true
			for q in [-w - 1, -w, -w + 1, -1, 1, w - 1, w, w + 1]:
				if states[y * w + x + q] != 1 - s:
					lone = false
					break
			if not lone:
				continue
			var m := _meet(Vector2i(x, y), reach)
			if m.is_empty() or (m[1] as Vector3).dot(sun) <= 0.0:
				continue
			n[s] += 1
			if (1 if scene.world.raycast(_off(m, sun), sun, 6000.0).is_empty() else 0) == s:
				right[s] += 1
				continue
			var a: Vector3 = (m[1] as Vector3).cross(sun).normalized() * maxf(_edge, 0.0001)
			var b: Vector3 = (m[1] as Vector3).cross(a)
			var near := false
			for q: Vector3 in [a, -a, b, -b]:
				near = near or (1 if scene.world.raycast(_off(m, sun) + q, sun, 6000.0).is_empty() else 0) == s
			if near:
				edges[s] += 1
			elif shown < 12:
				shown += 1
				var g: Vector3 = scene.world.world_to_grid(m[0]) if scene.world.has_method(&"world_to_grid") else m[0] / 0.05
				print("[shadow]    speck (%d, %d), %.1f m away: view %d, exact ray %d; at %s, N.L %.3f" % [x, y, scene.camera.global_position.distance_to(m[0]), s, 1 - s, g, (m[1] as Vector3).dot(sun)])
	var wrong := [n[0] - right[0] - edges[0], n[1] - right[1] - edges[1]]
	_check("%s: lone dark and lone lit pixels are the exact ray's too" % name, wrong[0] + wrong[1] <= 0.02 * (n[0] + n[1]) + 1,
			"dark in light: %d, exact ray agrees on %d, %d more on an edge, %d wrong; lit in shadow: %d, %d, %d, %d wrong" % [n[0], right[0], edges[0], wrong[0], n[1], right[1], edges[1], wrong[1]])


func _specks_part() -> void:
	_exact(true)
	for p: String in _places:
		await _look(_places[p])
		for deg: float in SUNS:
			await _specks("%s %s, sun at %.0f" % [_tag, p, deg], _sun(deg))
	_exact(false)


func _look(place: Array) -> void:
	scene.camera.look_from(place[0], place[1])
	await _settle()


## A stone slab in the air (nothing around shades it), a tower on it: [top centre of the slab, tower half
## width, tower height].
func _build_tower() -> Array:
	var w: VoxelRings = scene.world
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
		var w: VoxelRings = scene.world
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


## Boxes standing for what is drawn: [corner, its axes (a Basis), size], metres.
func _ray_box(b: Array, o: Vector3, d: Vector3) -> Array:
	var bs: Basis = b[1]
	var lo: Vector3 = (o - b[0]) * bs
	var ld: Vector3 = d * bs
	var a := -lo / ld
	var c: Vector3 = (b[2] - lo) / ld
	var mn := a.min(c)
	var mx := a.max(c)
	var tn := maxf(maxf(mn.x, mn.y), mn.z)
	if minf(minf(mx.x, mx.y), mx.z) <= maxf(tn, 0.0):
		return []
	var ax := mn.max_axis_index()
	var n := Vector3.ZERO
	n[ax] = -signf(ld[ax])
	return [tn, bs * n]


## First of the boxes along a pixel's ray: [index, point, normal] or [].
func _first_box(boxes: Array, px: Vector2i) -> Array:
	var cam: Camera3D = scene.camera
	var o := cam.project_ray_origin(Vector2(px) + Vector2(0.5, 0.5))
	var d := cam.project_ray_normal(Vector2(px) + Vector2(0.5, 0.5))
	var best := []
	var t := INF
	for i in boxes.size():
		var h := _ray_box(boxes[i], o, d)
		if not h.is_empty() and h[0] > 0.0 and h[0] < t:
			t = h[0]
			best = [i, o + d * t, h[1]]
	return best


func _hidden(boxes: Array, p: Vector3, sun: Vector3) -> bool:
	for b in boxes:
		if not _ray_box(b, p, sun).is_empty():
			return true
	return false


## Each pixel of the picture on one of the boxes, against geometry; not those within `edge` metres of a
## shadow's or a face's edge.
func _against_boxes(what: String, boxes: Array, sun: Vector3, edge: float, least: float, img: Image) -> void:
	var on := []  # per box: right, seen, dark
	for b in boxes:
		on.append([0, 0, 0])
	for y in range(3, 797, 6):
		for x in range(3, 1277, 6):
			var h := _first_box(boxes, Vector2i(x, y))
			if h.is_empty():
				continue
			var n: Vector3 = h[2]
			var want := -1
			if n.dot(sun) > 0.02:
				want = 0 if _hidden(boxes, h[1] + n * 0.0005, sun) else 1
			elif n.dot(sun) > 0.0:
				continue
			var near := false
			for q in [Vector2i(2, 0), Vector2i(-2, 0), Vector2i(0, 2), Vector2i(0, -2)]:
				var h2 := _first_box(boxes, Vector2i(x, y) + q)
				near = near or h2.is_empty() or h2[0] != h[0] or (h2[2] as Vector3).dot(n) < 0.99
			if near:
				continue
			if want >= 0:
				var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized() * edge
				var v := n.cross(u)
				for q in [u, -u, v, -v]:
					near = near or (0 if _hidden(boxes, h[1] + n * 0.0005 + q, sun) else 1) != want
				if near:
					continue
			var row: Array = on[h[0]]
			row[0] += 1 if _state(img.get_pixel(x, y)) == want else 0
			row[1] += 1
			row[2] += 1 if want == 0 else 0
	var right := 0
	var seen := 0
	var dark := 0
	for r in on:
		right += r[0]
		seen += r[1]
		dark += r[2]
	_check(what, seen > 3000 and dark > 50 and right >= least * seen, "%d of %d pixels; right, seen, dark on each: %s" % [right, seen, on])


func _shown_box(lo: Vector3i, hi: Vector3i, at: Vector3, axis: Vector3, deg: float) -> Array:
	scene.physics.debug_show_piece(lo, hi, at - (Vector3(lo) + Vector3(hi - lo) * 0.5) * 0.05, axis, deg)
	var b := Basis(axis.normalized(), deg_to_rad(deg))
	var s := Vector3(hi - lo) * 0.05
	return [at - b * (s * 0.5), b, s]


## How far apart two pictures of the view are: pixels, of those lit or dark in the first.
func _states_apart(a: Image, b: Image) -> Array:
	var x := a.get_data()
	var y := b.get_data()
	var n := 0
	var apart := 0
	for i in range(0, x.size(), 3):
		n += 1
		apart += 1 if absi(x[i] - y[i]) + absi(x[i + 1] - y[i + 1]) + absi(x[i + 2] - y[i + 2]) > 60 else 0
	return [apart, n]


## The same lump, in the world and then as a piece in its place: the view must not change.
func _loose_or_not(what: String, at: Vector3, r: float, look: Array, sphere: Callable) -> void:
	VoxelWater.hold_clock(100.0)  # the sea is in the picture
	var w: VoxelRings = scene.world
	sphere.call(at, r, 1)
	scene.camera.look_from(look[0], look[1])
	await _settle()
	await _frames(20)
	var was := _image()
	var again := _image()
	var c := Vector3i((w.world_to_grid(at) if w.has_method(&"world_to_grid") else at / 0.05).floor())
	var k := int(r / 0.05) + 3
	scene.physics.debug_show_piece(c - Vector3i(k, k, k), c + Vector3i(k, k, k), Vector3.ZERO, Vector3.UP, 0.0)
	sphere.call(at, r + 0.1, 0)
	await _settle()
	await _frames(20)
	var now := _image()
	now.save_png("res://shots/shadow_%s_piece.png" % what.get_slice(" ", 0))
	was.save_png("res://shots/shadow_%s_world.png" % what.get_slice(" ", 0))
	var drawn := int(scene.renderer.get_stats().objects_drawn)
	scene.physics.debug_show_none()
	await _frames(20)
	var bare := _states_apart(was, _image())
	VoxelWater.hold_clock(-1.0)
	var d := _states_apart(was, now)
	_check("%s: a lump's light and shadow are the same in the world and as a piece" % what, drawn == 1 and d[0] < 0.002 * d[1] and bare[0] > 10 * maxi(1, d[0]) and _states_apart(was, again)[0] == 0,
			"%d of %d pixels apart (%d when it is taken away); %d drawn" % [d[0], d[1], bare[0], drawn])


func _pieces_part() -> void:
	_exact(true)
	var w: VoxelRings = scene.world
	w.islands_enabled = false
	var tw := _build_tower()
	var c: Vector3 = tw[0]
	await _look([c + Vector3(3.0, 9.0, 11.0), c + Vector3(0, 0.6, 0)])
	var slab := [c - Vector3(9, 1, 9), Basis.IDENTITY, Vector3(18, 1, 18)]
	var tower := [c - Vector3(0.5, 0, 0.5), Basis.IDENTITY, Vector3(1, 3, 1)]
	# Blocks of the slab's stone, 2 x 0.8 x 1.4 m, turned.
	var g := Vector3i((c / 0.05).round())
	var lo := g + Vector3i(60, -18, 60)
	var hi := lo + Vector3i(40, 16, 28)
	for deg: float in SUNS:
		var sun := _sun(deg)
		scene.physics.debug_show_none()
		var a := _shown_box(lo, hi, c + Vector3(3.2, 1.6, 1.5), Vector3(1.0, 0.4, 0.2), 33.0)
		# One between the first and the sun, and one in the tower's shadow.
		var b := _shown_box(lo, hi, c + Vector3(3.2, 1.6, 1.5) + sun * 2.2, Vector3(0.1, 1.0, 0.3), 20.0)
		var e := _shown_box(lo, hi, c + Vector3(0, 1.0 if deg < 30.0 else 0.9, 0) - (sun * Vector3(1, 0, 1)).normalized() * (3.0 if deg < 30.0 else 1.9), Vector3(0.2, 1.0, 0.1), 50.0)
		await _frames(30)
		var img := _image()
		img.save_png("res://shots/shadow_pieces_%.0f_view.png" % deg)
		_against_boxes("three turned pieces, a tower and a slab: every shadow where geometry says, sun at %.0f" % deg, [slab, tower, a, b, e], sun, 0.06, 0.998, img)
	scene.physics.debug_show_none()
	_sun(45.0)
	await _loose_or_not("flat 45", c + Vector3(-4.0, 1.0, 3.0), 1.1, [c + Vector3(0.0, 5.0, 9.0), c + Vector3(-4.0, 0.5, 3.0)],
			func(p: Vector3, r: float, mode: int) -> void: w.edit_sphere(p, r, mode, VoxelRings.make_value(RED, 3)))
	await _falling(c)
	_exact(false)
	w.islands_enabled = true


## A pillar on the slab, cut at its foot: the ground in the shadow of its middle is dark in every frame until
## it has moved, and then its shadow is where it is.
func _falling(c: Vector3) -> void:
	var w: VoxelRings = scene.world
	var sun := _sun(45.0)
	var p := c + Vector3(-5.0, 0.0, -3.0)
	w.edit_box(p, p + Vector3(0.5, 6.0, 0.5), 1, VoxelRings.make_value(RED, 3))
	# The slab stands on the ground: loose in the air it would fall too (pieces up to 51 m do).
	w.edit_box(Vector3(c.x - 1.0, w.terrain_height(c.x, c.z) - 3.0, c.z - 1.0), c + Vector3(1.0, -0.5, 1.0), 1, VoxelRings.make_value(RED, 3))
	var mid := p + Vector3(0.25, 3.5, 0.25)
	var spot := mid - sun * (3.5 / sun.y)
	scene.camera.look_from(spot + Vector3(1.0, 7.0, 6.0), spot + Vector3(-0.5, 0, 0))
	await _settle()
	await _frames(10)
	var px := Vector2i(scene.camera.unproject_position(spot))
	var before := _state(_image().get_pixelv(px))
	w.islands_enabled = true
	w.edit_box(p - Vector3(0.1, -0.5, 0.1), p + Vector3(0.6, 1.5, 0.6), 0, 0)
	var light := 0
	var frames := 0
	var after := 0
	var slab := [c - Vector3(9, 1, 9), Basis.IDENTITY, Vector3(18, 1, 18)]
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 15000 and after < 6:
		scene.physics.update(scene.camera.global_position, false, 4.0)
		await get_tree().process_frame
		frames += 1
		light += 1 if _state(_image().get_pixelv(px)) != 0 else 0
		after += 1 if not scene.physics.get_bodies().is_empty() else 0
	_check("a cut pillar's shadow is there in every frame as it comes loose", before == 0 and light == 0 and after == 6, "%d frames, %d with a body; light in %d" % [frames, after, light])
	# Some way down, held there: what physics says is what is drawn.
	var body: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 400:
		scene.physics.update(scene.camera.global_position, false, 4.0)
		await get_tree().process_frame
	scene.set_process(false)
	scene.set_physics_process(false)
	await _frames(12)
	if not scene.physics.get_bodies().is_empty():
		body = scene.physics.get_bodies()[0]
		var img := _image()
		img.save_png("res://shots/shadow_falling_view.png")
		var stump := [p, Basis.IDENTITY, Vector3(0.5, 0.5, 0.5)]
		var tower := [c - Vector3(0.5, 0, 0.5), Basis.IDENTITY, Vector3(1, 3, 1)]
		_against_boxes("its shadow falls with it (%.2f m down)" % (p.y + 1.5 - body.position.y), [slab, stump, tower, [body.position, Basis(body.rotation), Vector3(body.size) * 0.05]], sun, 0.06, 0.998, img)
	else:
		_check("its shadow falls with it", false, "no body")
	scene.set_process(true)
	scene.set_physics_process(true)


## Off against Hard, pixel by pixel, no jitter: the same where the view says sun, never brighter elsewhere.
func _still_part() -> void:
	for p: String in _still_places:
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


## Soft (2). Without FSR2 it is Hard to the byte. (A Hard picture that moves too means FSR2 averages nothing: 6-9 of
## 255 with Godot's scene data misread or an alpha of 1, scene_data_probe.gd and voxel_composite.glsl.) With it: how much two frames of a picture that stands still differ
## (Hard's own beside it), and in the flat world the light at a shadow's edge against the share of the sun's
## disc seen from there.
func _soft_part() -> void:
	VoxelWater.hold_clock(100.0)
	for p: String in _still_places:
		await _look(_places[p])
		_sun(16.0)
		_exact(true)
		await _frames(6)
		var hard := _image().get_data()
		scene.renderer.set_sun_shadows(2)
		await _frames(6)
		_check("%s: soft without FSR2 is hard" % p, _image().get_data() == hard, "to the byte")
		_exact(false)
		var moved := []
		for m in [1, 2]:
			scene.renderer.set_sun_shadows(m)
			await _frames(90)
			var a := _image().get_data()
			var sum := 0
			var big := 0
			for f in 4:
				await _frames(1)
				var b := _image().get_data()
				for i in range(1, a.size(), 3):
					var d := absi(a[i] - b[i])
					sum += d
					big += 1 if d > 12 else 0
				a = b
			moved.append([sum / (4.0 * a.size() / 3.0), 400.0 * big / (4.0 * 4.0 * a.size() / 3.0)])
		scene.renderer.set_sun_shadows(1)
		_check("%s: a still picture stays still, with hard and with soft shadows" % p, moved[0][0] < 1.5 and moved[1][0] < moved[0][0] + 0.2 and moved[1][1] < moved[0][1] + 0.2,
				"frame to frame, of 255: hard %.3f, soft %.3f; pixels over 12: hard %.3f%%, soft %.3f%%" % [moved[0][0], moved[1][0], moved[0][1], moved[1][1]])
	if scene is RingScene:
		await _soft_edge()
	VoxelWater.hold_clock(-1.0)


func _soft_edge() -> void:
	scene.world.islands_enabled = false
	var c: Vector3 = _build_tower()[0]
	var sun := _sun(25.0)
	var away := -(sun * Vector3(1, 0, 1)).normalized()
	var tip := c + away * (3.0 / tan(deg_to_rad(25.0)) - 0.4)
	await _look([tip + Vector3(0, 2.2, 0) + away * 0.8, tip])
	for m in [1, 2]:  # as the game draws it, for the eye
		scene.renderer.set_sun_shadows(m)
		await _frames(90)
		_image().save_png("res://shots/shadow_edge_close_%s.png" % ["", "hard", "soft"][m])
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	get_viewport().scaling_3d_scale = 1.0
	_view(true)
	var side := sun.cross(Vector3.UP).normalized()
	var up := sun.cross(side)
	var disc := []
	for i in 256:
		var r := tan(deg_to_rad(0.27)) * sqrt((i + 0.5) / 256.0)
		disc.append((sun + side * r * cos(i * 2.399963) + up * r * sin(i * 2.399963)).normalized())
	var light := []
	for m in [1, 2]:
		scene.renderer.set_sun_shadows(m)
		await _frames(90)
		var l := {}
		for f in 8:
			await _frames(1)
			var img := _image()
			for y in range(3, img.get_height(), 7):
				for x in range(3, img.get_width(), 7):
					l[Vector2i(x, y)] = l.get(Vector2i(x, y), 0.0) + img.get_pixel(x, y).srgb_to_linear().g / 8.0
		light.append(l)
	_image().save_png("res://shots/shadow_soft_edge_view.png")
	scene.renderer.set_sun_shadows(1)
	# The tower as its voxels are (a side can be a voxel off the box asked for: as much as the edge is wide).
	var w: VoxelRings = scene.world
	var lo := c
	var hi := c
	for q: Vector3 in [Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD, Vector3.UP]:
		var hit: Dictionary = w.raycast(c + Vector3(0.012, 1.512, 0.012) + q * 4.0, -q, 5.0)
		var side_at: Vector3 = Vector3(hit.before) * 0.05 + Vector3.ONE * 0.025 - q * 0.025
		var k := (q.abs()).max_axis_index()
		if q[k] > 0.0:
			hi[k] = side_at[k]
		else:
			lo[k] = side_at[k]
	print("[shadow]    the tower: %.3v to %.3v from the slab's middle" % [lo - c, hi - c])
	var cam: Camera3D = scene.camera
	var n := 0
	var err := [0.0, 0.0]
	var bias := 0.0
	var whole := 0
	var whole_off := 0
	for px: Vector2i in light[0]:
		var o := cam.project_ray_origin(Vector2(px) + Vector2(0.5, 0.5))
		var d := cam.project_ray_normal(Vector2(px) + Vector2(0.5, 0.5))
		if d.y >= -0.01:
			continue
		var p := o + d * ((c.y - o.y) / d.y)
		if absf(p.x - c.x) > 8.8 or absf(p.z - c.z) > 8.8 or (absf(p.x - c.x) < 0.7 and absf(p.z - c.z) < 0.7):
			continue
		var seen := 0
		for q: Vector3 in disc:
			seen += 0 if _in_box(p, q, lo, hi) else 1
		var share := seen / 256.0
		if seen in [0, 256]:
			whole += 1
			whole_off += 1 if absf(light[1][px] - share) > 0.1 else 0
			continue
		n += 1
		bias += light[1][px] - share
		for k in 2:
			err[k] += absf(light[k][px] - share)
	_exact(false)
	_check("a soft edge is as light as the share of the sun's disc seen from it", n > 100 and err[1] / n < 0.08 and absf(bias / n) < 0.03 and err[1] < 0.5 * err[0],
			"%d points on edges: off by %.3f on average (hard %.3f), %+.3f all told" % [n, err[1] / maxi(1, n), err[0] / maxi(1, n), bias / maxi(1, n)])
	_check("away from the edges soft is all light or all shadow", whole > 1000 and whole_off < 0.01 * whole, "%d of %d points not" % [whole_off, whole])


## Something built, near enough to see its shadows well: a wall with a doorway, a pillar, a gate.
func _build_yard() -> void:
	scene.world.islands_enabled = false
	var c: Vector3 = _build_tower()[0]
	var w: VoxelRings = scene.world
	var stone := VoxelRings.make_value(Color(0.62, 0.6, 0.55), 3)
	w.edit_box(c + Vector3(-6, 0, -4), c + Vector3(-2, 3, -3.6), 1, stone)
	w.edit_box(c + Vector3(-4.6, 0, -4), c + Vector3(-3.6, 2.1, -3.6), 0, 0)
	w.edit_box(c + Vector3(3, 0, -3), c + Vector3(3.5, 4, -2.5), 1, stone)
	w.edit_box(c + Vector3(3, 0, 1), c + Vector3(3.5, 4, 1.5), 1, stone)
	w.edit_box(c + Vector3(3, 3.6, -3), c + Vector3(3.5, 4, 1.5), 1, stone)
	_places["built"] = [c + Vector3(-1.0, 6.0, 10.0), c + Vector3(-0.5, 0.5, -1.0)]


func _shots_part() -> void:
	if scene is RingScene:
		_build_yard()
	for p: String in _places:
		await _look(_places[p])
		for deg: float in SUNS:
			_sun(deg)
			for m in 3:
				Settings.set_value(&"sun_shadows", m)
				await _frames(40)
				_image().save_png("res://shots/%s_%s_%.0f_%s.png" % [_tag, p, deg, ["off", "hard", "soft"][m]])
			scene.renderer.set_debug_view(7)
			await _frames(6)
			_image().save_png("res://shots/%s_%s_%.0f_view.png" % [_tag, p, deg])
			scene.renderer.set_debug_view(0)


func _median(a: Array) -> float:
	a.sort()
	return a[a.size() / 2]


func _time_part() -> void:
	for p: String in _places:
		if _only != "" and not p in _only.split(","):
			continue
		await _look(_places[p])
		for deg: float in SUNS:
			_sun(deg)
			var march := [[], [], []]
			var sun := [[], [], []]
			for b in 12:
				Settings.set_value(&"sun_shadows", b % 3)
				await _frames(8)
				for i in 40:
					await get_tree().process_frame
					var r: Dictionary = scene.renderer.get_stats()
					march[b % 3].append(r.march_gpu_ms)
					sun[b % 3].append(r.shadow_gpu_ms)
			print("[shadow] %-9s sun %.0f: march off %.3f hard %.3f ms; sun pass %.3f ms, soft %.3f" % [p, deg, _median(march[0]), _median(march[1]), _median(sun[1]), _median(sun[2])])


## The sun pass with loose pieces about: 1 x 0.5 x 0.7 m blocks held over a slab, in the picture.
func _time_pieces() -> void:
	scene.world.islands_enabled = false
	var c: Vector3 = _build_tower()[0]
	await _look([c + Vector3(3.0, 9.0, 11.0), c + Vector3(0, 0.6, 0)])
	_sun(45.0)
	var g := Vector3i((c / 0.05).round())
	var lo := g + Vector3i(60, -18, 60)
	for n in [0, 1, 8, 32]:
		scene.physics.debug_show_none()
		for i in n:
			_shown_box(lo, lo + Vector3i(20, 10, 14), c + Vector3(-5.0 + 1.5 * (i % 8), 1.5 + 0.2 * (i % 3), -4.0 + 2.2 * (i / 8)), Vector3(1.0, 0.4, 0.2), 20.0 * i)
		await _frames(40)
		var sun := []
		var obj := []
		for i in 200:
			await get_tree().process_frame
			var r: Dictionary = scene.renderer.get_stats()
			sun.append(r.shadow_gpu_ms)
			obj.append(r.objects_gpu_ms)
		print("[shadow] %2d loose pieces (%d drawn): sun pass %.3f ms, objects pass %.3f ms" % [n, scene.renderer.get_stats().objects_drawn, _median(sun), _median(obj)])
	scene.physics.debug_show_none()


## The views: standing at the spawn, over it, from the highest ground near, in a valley, on a steep slope,
## in a cave's mouth.
func _find_places() -> void:
	var w: VoxelRings = scene.world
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


## The camera is ours, no vsync; the --part asked for.
func _start() -> String:
	scene.camera.scripted = true
	Settings.set_value(&"ambient_shade", 1)  # the sky's rays are never still to the byte, as these checks need
	_tonemap = scene.get_node(^"WorldEnvironment").environment.tonemap_mode
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var part := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--part="):
			part = a.trim_prefix("--part=")
		elif a.begins_with("--places="):
			_only = a.trim_prefix("--places=")
	return part


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	while scene.loading:
		await get_tree().process_frame
	var part := _start()
	_find_places()
	if part.begins_with("lamp"):
		await load("res://tools/shots/lamp_tests.gd").new(self).run(part)
	if part.begins_with("ambient"):
		await load("res://tools/shots/ambient_tests.gd").new(self).run(part)
	if part in ["", "still"]:
		await _still_part()
	if part in ["", "check"]:
		await _check_part()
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
		await _time_pieces()
	print("[shadow] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)
