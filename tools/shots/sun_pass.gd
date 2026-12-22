extends Node

## The sun's part apart (Docs/Handoff-SunShadows.md), in the flat world and on the planet. The scene is
## held still (its _process off: no physics, no water tick, no ring move) and drawn with
## VoxelRenderer.sun_shadows 0, 1, and 0 again (the control: what the picture changes by itself).
##   - Pictures with the bilinear upscaler (no jitter) and the sea's clock held: two pictures of the same
##     thing are the same to the byte. The split one is compared pixel by pixel.
##   - The same with FSR2, compared as march_sweep.gd does (its noise alone is 0.5-1.8%).
##   - GPU ms of the march, the objects and the sun pass, the two modes in turn (medians).
## A piece cut loose is held in mid air for one of the views, so the objects pass is compared too.
## Settings defaults, never saved. Pictures in shots/sun_<world>_<view>_<mode>.png.
##     godot --path . res://scenes/rings.tscn -- --sun --no-vsync     (or res://scenes/planet.tscn)
## `--no-timing`: the pictures only. `--view=<name>`: one view. (worktree with override.cfg)

const BLOCKS := 6    ## of each mode, in turn
const FRAMES := 50   ## a block
const SKIP := 8      ## frames before a block counts (timestamps are a few frames old)

var scene: Node
var _flat := false
var _can_split := false
var _checks := 0
var _failed := 0
var _only := ""  ## --view=


func _ready() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _check(what: String, ok: bool, detail: String) -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[sun] %2d %s  %s  (%s)" % [_checks, "ok  " if ok else "FAIL", what, detail])


func _mode(m: int) -> void:
	if _can_split:
		scene.renderer.set_sun_shadows(m)


func _settle() -> void:
	await _frames(5)
	var t0 := Time.get_ticks_msec()
	while not (scene.world.is_settled() if _flat else scene.is_settled()) and Time.get_ticks_msec() - t0 < 30000:
		await get_tree().process_frame
	await _frames(20)


func _picture(m: int, frames: int) -> Image:
	_mode(m)
	await _frames(frames)
	var img := get_viewport().get_texture().get_image()
	img.convert(Image.FORMAT_RGB8)
	return img


## Pixels that moved by themselves (`a` against `a2`), and, among the rest, those where `b` is apart from
## `a` and the most a channel is apart there (of 255).
func _apart(a: Image, b: Image, a2: Image) -> Array:
	var x := a.get_data()
	var y := b.get_data()
	var z := a2.get_data()
	var moved := 0
	var n := 0
	var most := 0
	for i in range(0, x.size(), 3):
		if x[i] != z[i] or x[i + 1] != z[i + 1] or x[i + 2] != z[i + 2]:
			moved += 1
			continue
		var d := maxi(absi(x[i] - y[i]), maxi(absi(x[i + 1] - y[i + 1]), absi(x[i + 2] - y[i + 2])))
		if d > 0:
			n += 1
			most = maxi(most, d)
	return [moved, n, most]


## march_sweep.gd's: mean absolute difference, %, on a 160 x 100 copy.
func _diff(a: Image, b: Image) -> float:
	var p := a.duplicate() as Image
	var q := b.duplicate() as Image
	p.resize(160, 100, Image.INTERPOLATE_BILINEAR)
	q.resize(160, 100, Image.INTERPOLATE_BILINEAR)
	var x := p.get_data()
	var y := q.get_data()
	var s := 0
	for i in x.size():
		s += absi(x[i] - y[i])
	return 100.0 * s / 255.0 / x.size()


func _median(a: Array) -> float:
	if a.is_empty():
		return 0.0
	a.sort()
	return a[a.size() / 2]


func _view(name: String, timing: bool) -> void:
	scene.set_process(false)
	VoxelWater.hold_clock(100.0)
	var tag := "%s_%s" % ["flat" if _flat else "planet", name]
	var vp := get_viewport()
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	await _frames(10)
	var off := await _picture(0, 6)
	var split := await _picture(1, 6)
	var again := await _picture(0, 6)
	off.save_png("res://shots/sun_%s_off.png" % tag)
	split.save_png("res://shots/sun_%s_split.png" % tag)
	again.save_png("res://shots/sun_%s_again.png" % tag)
	var c := _apart(off, split, again)
	var total := off.get_width() * off.get_height()
	print("[sun] %-14s bilinear: %.2f%% of the pixels move by themselves; of the rest %.3f%% are apart, at most %d of 255" % [tag, 100.0 * c[0] / total, 100.0 * c[1] / total, c[2]])
	if _can_split:
		# 16-bit floats, rounded twice instead of once: a channel may land one step of 255 the other way.
		_check("%s: the sun added back is the picture without the split" % tag, c[2] <= 1 and c[0] == 0, "at most %d of 255 apart; %d pixels moved by themselves" % [c[2], c[0]])
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	var f0 := await _picture(0, 40)
	var f1 := await _picture(0, 40)
	var f2 := await _picture(1, 40)
	print("[sun] %-14s FSR2: off/off %.3f%%, off/split %.3f%%" % [tag, _diff(f0, f1), _diff(f0, f2)])
	if timing:
		var march := [[], []]
		var objects := [[], []]
		var sun := [[], []]
		for b in BLOCKS * 2:
			var m := b % 2
			_mode(m)
			await _frames(SKIP)
			for i in FRAMES:
				await get_tree().process_frame
				var r: Dictionary = scene.renderer.get_stats()
				march[m].append(r.march_gpu_ms)
				objects[m].append(r.objects_gpu_ms)
				sun[m].append(r.get("shadow_gpu_ms", 0.0))
		print("[sun] %-14s GPU ms, medians: march off %.3f split %.3f; objects off %.3f split %.3f; sun pass %.3f" % [tag,
				_median(march[0]), _median(march[1]), _median(objects[0]), _median(objects[1]), _median(sun[1])])
	_mode(0)
	VoxelWater.hold_clock(-1.0)
	scene.set_process(true)


func _run() -> void:
	_flat = scene is RingScene
	_can_split = scene.renderer.has_method(&"set_sun_shadows")
	scene.camera.scripted = true
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var timing := not ("--no-timing" in OS.get_cmdline_user_args())
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--view="):
			_only = a.trim_prefix("--view=")
	print("[sun] %s, split %s" % ["flat world" if _flat else "planet", "available" if _can_split else "not in this build"])
	if _flat:
		scene.measuring = true
		while scene.loading:
			await get_tree().process_frame
		await _flat_views(timing)
	else:
		await _planet_views(timing)
	print("[sun] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _look(pos: Vector3, at: Vector3) -> void:
	scene.camera.look_from(pos, at)
	await _settle()


func _wanted(name: String) -> bool:
	return _only == "" or _only == name


func _flat_views(timing: bool) -> void:
	var w: VoxelRings = scene.world
	var g := w.terrain_height(0.0, 0.0)
	if _wanted("spawn"):
		await _look(Vector3(0, g + 1.65, 0), Vector3(200, g, 300))
		await _view("spawn", timing)
	if _wanted("near"):
		await _look(Vector3(0, g + 25.0, 0), Vector3(200, g, 300))
		await _view("near", timing)
	if _wanted("horizon"):
		await _look(Vector3(0, g + 60.0, 0), Vector3(3000, g + 40.0, 0))
		await _view("horizon", timing)
	if not _wanted("piece"):
		return
	# A piece in mid air, as fall_pass.gd cuts it, seen from its sunny side, stepped by hand so that it
	# hangs in the same place in every run: 1 m down.
	var t := Vector3(14.0, w.terrain_height(14.0, 0.0), 0.0)
	var to_sun: Vector3 = (scene.sun.global_basis.z * Vector3(1, 0, 1)).normalized()
	var eye := t + to_sun * 14.0 + to_sun.cross(Vector3.UP) * 4.0
	eye.y = maxf(t.y + 5.0, w.terrain_height(eye.x, eye.z) + 3.0)
	await _look(eye, t + Vector3(0, 4.0, 0))
	w.islands_enabled = true
	w.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, VoxelRings.make_value(Color(0.85, 0.1, 0.08), 3))
	w.edit_box(t + Vector3(-1.0, 0.3, -1.0), t + Vector3(1.0, 3.0, 1.0), 0, 0)
	scene.set_process(false)
	var y0 := INF
	for i in 1200:
		w.update(scene.camera.global_position, 4.0, 1 << 20)
		scene.physics.update(scene.camera.global_position, false, 4.0)
		var bodies: Array = scene.physics.get_bodies()
		if bodies.size() > 0:
			if y0 == INF:
				y0 = bodies[0].position.y
			if y0 - bodies[0].position.y > 1.0:
				break
		scene.physics.step_bodies(1.0 / 60.0)
		await get_tree().process_frame
	await _frames(6)
	_check("flat: a loose piece is drawn", int(scene.renderer.get_stats().objects_drawn) == 1, "%d" % scene.renderer.get_stats().objects_drawn)
	await _view("piece", timing)


func _planet_views(timing: bool) -> void:
	var pass_node: Node = load("res://tools/shots/planet_pass.gd").new()
	pass_node.scene = scene
	var land: Vector3 = pass_node._find(40.0, 120.0)
	var coast: Vector3 = pass_node._find(1.0, 6.0)
	var site: Vector3 = pass_node._site(false)[0]
	pass_node.free()
	var ground: float = scene.planet.surface_radius(land)
	var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	if _wanted("ground"):
		await _look(land * (ground + 2.0), land * (ground + 1.0) + east * 400.0)
		await _view("ground", timing)
	if _wanted("low"):
		await _look(land * (ground + 150.0), land * (ground - 40.0) + east * 1500.0)
		await _view("low", timing)
	# Where the day fades: the sun's part goes to nothing smoothly.
	var s: Vector3 = scene.SUN_DIR.normalized()
	var dusk := s.cross(land).cross(s).normalized()
	var dg: float = scene.planet.surface_radius(dusk)
	if _wanted("dusk"):
		await _look(dusk * (maxf(dg, scene.planet.get_radius()) + 40.0), dusk * dg + s * 300.0)
		await _view("dusk", timing)
	var cg: float = maxf(scene.planet.surface_radius(coast), scene.planet.get_radius())
	var ce := coast.cross(Vector3.UP if absf(coast.y) < 0.9 else Vector3.RIGHT).normalized()
	if _wanted("coast"):
		await _look(coast * (cg + 30.0), coast * (scene.planet.get_radius() - 30.0) + ce * 400.0)
		await _view("coast", timing)
	if not _wanted("piece"):
		return
	# A piece in mid air on flat ground, from its sunny side: a pillar cut at its foot, held 0.3 s after it
	# comes loose (not at the same height in every run).
	var at: Vector3 = site
	var g: float = scene.planet.surface_radius(at)
	var to_sun := (s - at * s.dot(at)).normalized()
	await _look(at * (g + 4.0) + to_sun * 9.0 + at.cross(to_sun) * 3.0, at * (g + 2.5))
	for k in 10:
		scene.edit_sphere(at * (g + 0.4 * k), 0.45, 1, VoxelRings.make_value(Color(0.85, 0.1, 0.08), 3))
	await _frames(20)
	scene.edit_sphere(at * (g + 0.9), 0.75, 0, 0)
	var t0 := Time.get_ticks_msec()
	while int(scene.renderer.get_stats().objects_drawn) == 0 and Time.get_ticks_msec() - t0 < 8000:
		await get_tree().process_frame
	await get_tree().create_timer(0.3).timeout
	_check("planet: a loose piece is drawn", int(scene.renderer.get_stats().objects_drawn) >= 1, "%d" % scene.renderer.get_stats().objects_drawn)
	await _view("piece", timing)
