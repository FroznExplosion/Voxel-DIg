extends Node

## Voxel bodies, seen (Docs/IslandPlan.md steps 3-4). After the rings are built, with islands on: a
## red tower is filled up from the ground 14 m in front of the camera, most of its stump is dug away,
## then it is cut through 3 m up. The top becomes a body (core/bodies), lands on the narrow stump and
## topples; the objects pass (shaders/voxel_objects.glsl) draws it. Checks, from pictures (a read-back,
## fine in a shot pass, never in play):
##   - the cut leaves one body and the renderer draws it (objects_drawn);
##   - at rest, the pixel at the body's centre is the tower's red (the body is drawn where physics
##     has it, in front of the terrain);
##   - the body moved (it fell and toppled);
##   - asleep for a moment, it is written back into the world (IslandPlan step 5): no body is left and
##     the same pixel is still red, now drawn by the ring march.
## Prints the objects pass GPU ms. Pictures in shots/fall_*.png. Settings defaults, never saved.
##     godot --path . res://scenes/rings.tscn -- --fall [--no-vsync] [--gen-bricks] [--no-write-back]
## (worktree with override.cfg). `--pieces` instead: big pieces as the objects pass draws them (_pieces). `--big`:
## big pieces falling, every frame timed (_big; [--only=N]).

const REST_TIMEOUT_S := 20.0

var scene: RingScene
var _checks := 0
var _failed := 0
var _wait_for_room := false


func _ready() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[fall] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])


func _frame() -> void:
	# The camera is scripted, so the player does not update physics: take detached pieces and keep the
	# collision around bodies here.
	scene.physics.update(scene.camera.global_position, false, 4.0)
	await get_tree().process_frame


func _shot(name: String) -> Image:
	var img := get_viewport().get_texture().get_image()
	img.save_png("res://shots/fall_%s.png" % name)
	return img


func _red(col: Color) -> bool:
	return col.r > 2.0 * col.g and col.r > 2.0 * col.b and col.r > 0.15


## Red there or within 2 pixels: a thin piece's edge is mixed with what is behind it.
func _red_near(img: Image, p: Vector2i) -> bool:
	for y in range(maxi(p.y - 2, 0), mini(p.y + 3, img.get_height())):
		for x in range(maxi(p.x - 2, 0), mini(p.x + 3, img.get_width())):
			if _red(img.get_pixel(x, y)):
				return true
	return false


func _body_centre(b: Dictionary, vs: float) -> Vector3:
	var q: Quaternion = b.rotation
	return b.position + q * (Vector3(b.size) * vs * 0.5)


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	scene.renderer.set_gather_stats(true)
	if "--no-write-back" in OS.get_cmdline_user_args():
		scene.physics.write_back = false
	if "--gen-bricks" in OS.get_cmdline_user_args():
		scene.renderer.gen_bricks = true
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	while scene.loading:
		await get_tree().process_frame
	var w := scene.world
	w.islands_enabled = true
	var vs := w.get_voxel_size()
	var t := Vector3(14.0, 0.0, 0.0)
	t.y = w.terrain_height(t.x, t.z)
	var eye := Vector3(0.0, t.y + 5.0, -6.0)
	scene.camera.look_from(eye, t + Vector3(0, 3.0, 0))
	for i in 30:
		await _frame()
	if "--pieces" in OS.get_cmdline_user_args():
		await _pieces(t)
		return
	if "--big" in OS.get_cmdline_user_args():
		await _big(t)
		return
	if "--break-looks" in OS.get_cmdline_user_args():
		await _break_looks(t)
		return
	var red := VoxelRings.make_value(Color(0.85, 0.1, 0.08), 3)
	w.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, red)
	# Most of the stump goes (x from -0.25 m): the top lands on a 0.5 m ledge and topples.
	w.edit_box(t + Vector3(-0.25, 0.3, -1.0), t + Vector3(1.0, 3.0, 1.0), 0, 0)
	for i in 30:
		await _frame()
	_shot("tower")
	# First with no room for it on the GPU: it waits in the world, and the picture does not change.
	scene.renderer.set_object_pool_room(0)
	_wait_for_room = true
	# Its grid goes to the GPU 20 kB a frame: the top stays in the world, solid and seen, until all of it is there.
	scene.renderer.set_object_bytes_per_frame(20000)
	var seen_at := Vector2i(scene.camera.get_viewport().get_camera_3d().unproject_position(t + Vector3(0, 6.5, 0)) * float(get_viewport().get_texture().get_width()) / get_viewport().get_visible_rect().size.x)
	w.edit_box(t + Vector3(-1.0, 3.0, -1.0), t + Vector3(1.0, 3.5, 1.0), 0, 0)
	var gone := 0
	var waited := 0  # frames
	var offered := 0
	var looked := 0
	while looked < 400 and scene.physics.get_bodies().is_empty():
		await _frame()
		if _wait_for_room:
			waited += 1 if int(w.get_island_stats().refused_pool_waiting) == 1 else 0
			if waited >= 60:
				scene.renderer.set_object_pool_room(1 << 30)
				_wait_for_room = false
		looked += 1
		offered += 1 if scene.physics.get_offered_count() > 0 else 0
		gone += 0 if _red(get_viewport().get_texture().get_image().get_pixelv(seen_at)) else 1
	for i in 6:
		await _frame()
		gone += 0 if _red(get_viewport().get_texture().get_image().get_pixelv(seen_at)) else 1
	_check("the top is in the picture in every frame, while its grid is sent and as it comes loose", gone == 0 and offered >= 3,
			"%d frames to come loose, %d of them waiting for the GPU; not seen in %d" % [looked, offered, gone])
	_check("with no room in the GPU's pool it waited, and fell when there was some", waited >= 60 and not scene.physics.get_bodies().is_empty(), "%d frames without room" % waited)
	scene.renderer.set_object_bytes_per_frame(4 << 20)
	var start := Vector3.INF
	var drawn_max := 0
	var obj_ms := []
	var t0 := Time.get_ticks_msec()
	var shot_mid := false
	var bodies: Array = []
	while Time.get_ticks_msec() - t0 < REST_TIMEOUT_S * 1000.0:
		await _frame()
		var r: Dictionary = scene.renderer.get_stats()
		drawn_max = maxi(drawn_max, int(r.get("objects_drawn", 0)))
		if r.get("objects_gpu_ms", 0.0) > 0.0:
			obj_ms.append(r.objects_gpu_ms)
		bodies = scene.physics.get_bodies()
		if bodies.size() == 1 and start == Vector3.INF:
			start = _body_centre(bodies[0], vs)
		var st: Dictionary = scene.physics.get_body_stats()
		if not shot_mid and Time.get_ticks_msec() - t0 > 600:
			shot_mid = true
			_shot("falling")
		if st.live > 0 and st.awake == 0 and Time.get_ticks_msec() - t0 > 1000:
			break
	for i in 10:
		await _frame()
	var img := _shot("rest")
	scene.renderer.set_debug_view(2)
	for i in 4:
		await _frame()
	_shot("rest_normals")
	scene.renderer.set_debug_view(0)
	print("[fall] body stats %s" % scene.physics.get_body_stats())
	_check("the cut leaves one body", bodies.size() == 1, "%d bodies" % bodies.size())
	_check("the renderer draws it", drawn_max >= 1, "objects_drawn max %d" % drawn_max)
	if bodies.size() == 1:
		var c := _body_centre(bodies[0], vs)
		var moved := c.distance_to(start)
		_check("the body fell and toppled", moved > 0.5 and (bodies[0].rotation as Quaternion).get_angle() > 0.3,
				"centre moved %.2f m, turned %.0f deg" % [moved, rad_to_deg((bodies[0].rotation as Quaternion).get_angle())])
		var cam := scene.camera.get_viewport().get_camera_3d()
		var px := cam.unproject_position(c)
		var sx := float(img.get_width()) / get_viewport().get_visible_rect().size.x
		var p := Vector2i(px * sx)
		var col := img.get_pixelv(p.clamp(Vector2i.ZERO, Vector2i(img.get_width() - 1, img.get_height() - 1)))
		_check("the body is drawn where physics has it (red at its centre)", _red(col), "pixel %s = %s" % [p, col])
		var t1 := Time.get_ticks_msec()
		while scene.physics.get_body_stats().settled_total == 0 and Time.get_ticks_msec() - t1 < 5000:
			await _frame()
		for i in 10:
			await _frame()
		var st: Dictionary = scene.physics.get_body_stats()
		img = _shot("settled")
		col = img.get_pixelv(p.clamp(Vector2i.ZERO, Vector2i(img.get_width() - 1, img.get_height() - 1)))
		_check("written back into the world: no body left, still red there", st.settled_total == 1 and scene.physics.get_bodies().is_empty()
				and int(scene.renderer.get_stats().get("objects_drawn", 0)) == 0 and _red(col),
				"settled %d (%d voxels, %.2f ms on a worker), pixel %s" % [st.settled_total, st.settled_voxels_last, st.settle_ms_last, col])
	obj_ms.sort()
	if obj_ms.size() > 0:
		print("[fall] objects pass GPU: median %.3f ms, max %.3f ms over %d frames" % [obj_ms[obj_ms.size() / 2], obj_ms[-1], obj_ms.size()])
	print("[fall] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)


## Pixels of `a` and `b` farther apart than `by` in a channel, of all, in %.
func _apart(a: Image, b: Image, by: float) -> float:
	var n := 0
	var all := 0
	for y in range(0, a.get_height(), 2):
		for x in range(0, a.get_width(), 2):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			all += 1
			n += 1 if maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b))) > by else 0
	return 100.0 * n / all


func _views(name: String) -> Array:
	var out := []
	for v in [2, 3, 4]:  # normals, depth, albedo
		scene.renderer.set_debug_view(v)
		for i in 12:
			await _frame()
		out.append(_shot("%s_%d" % [name, v]))
	scene.renderer.set_debug_view(0)
	return out


## Pieces of the handoff's sizes: a block of natural ground drawn as a loose piece where it was looks as it did
## in the world; then each piece turned, near and filling the view: the objects pass's GPU ms.
func _pieces(t: Vector3) -> void:
	var w := scene.world
	w.islands_enabled = false
	# No jitter: the far hills would differ from frame to frame.
	get_viewport().use_taa = false
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	var c := Vector3i((t / 0.05).floor())
	for size in [Vector3i(60, 60, 60), Vector3i(200, 200, 200)]:
		var lo := Vector3i(c.x - 60, c.y - size.y, c.z - size.z / 2)
		var hi := Vector3i(lo.x + size.x, c.y + 40, lo.z + size.z)
		var at := func(v: Vector3i) -> Vector3: return (Vector3(v) + Vector3.ONE * 0.25) * 0.05
		# A trench on the camera's side and beside it, so its faces are seen.
		w.edit_box(at.call(lo - Vector3i(60, 0, 60)), at.call(Vector3i(lo.x, hi.y, hi.z + 60)), 0, 0)
		w.edit_box(at.call(lo - Vector3i(60, 0, 60)), at.call(Vector3i(hi.x, hi.y, lo.z)), 0, 0)
		scene.camera.look_from(at.call(Vector3i(lo.x - 50, c.y + 50, lo.z - 50)), at.call(Vector3i(lo.x + size.x / 3, c.y - size.y / 3, lo.z + size.z / 3)))
		var t0 := Time.get_ticks_msec()
		for i in 30:
			await _frame()
		while not w.is_settled() and Time.get_ticks_msec() - t0 < 15000:
			await _frame()
		var was: Array = await _views("block%d_world" % size.x)
		var again: Array = await _views("block%d_again" % size.x)
		var noise := maxf(_apart(was[0], again[0], 0.02), maxf(_apart(was[1], again[1], 0.02), _apart(was[2], again[2], 0.1)))
		var uints: int = scene.physics.debug_show_piece(lo, hi, Vector3.ZERO, Vector3.UP, 0.0)
		w.edit_box(at.call(lo), at.call(hi), 0, 0)
		t0 = Time.get_ticks_msec()
		for i in 30:
			await _frame()
		while not w.is_settled() and Time.get_ticks_msec() - t0 < 15000:
			await _frame()
		var now: Array = await _views("block%d_piece" % size.x)
		scene.physics.debug_show_none()
		for i in 12:
			await _frame()
		var bare: Array = await _views("block%d_bare" % size.x)
		var off := [_apart(was[0], now[0], 0.02), _apart(was[1], now[1], 0.02), _apart(was[2], now[2], 0.1)]
		var hole := _apart(was[0], bare[0], 0.02)
		_check("a block %.0f m wide as a piece looks as it did in the world" % (size.x * 0.05), off.max() < 0.5 and hole > 5.0,
				"normals %.2f%%, depth %.2f%%, albedo %.2f%% of the pixels differ (%.2f%% between two pictures of the world); %.0f%% without it; %.2f MB" % [off[0], off[1], off[2], noise, hole, uints * 4 / 1e6])
	# GPU time: natural blocks from deep enough to be whole, held up in the air, turned.
	for p in [["1 x 2 x 1 m", Vector3i(20, 40, 20)], ["5 m cube", Vector3i(100, 100, 100)], ["10 m cube", Vector3i(200, 200, 200)], ["6 x 30 x 6 m", Vector3i(120, 600, 120)], ["6 x 45 x 6 m", Vector3i(120, 900, 120)]]:
		var s: Vector3i = p[1]
		var lo := Vector3i(c.x + 300, c.y - 300 - s.y, c.z + 300)
		var mid := t + Vector3(0, 30, 0)
		var uints: int = scene.physics.debug_show_piece(lo, lo + s, mid - (Vector3(lo) + Vector3(s) * 0.5) * 0.05, Vector3(1.0, 0.3, 0.2), 35.0)
		for far in [1.0, 3.0]:
			scene.camera.look_from(mid + Vector3(-0.7, 0.3, -0.7).normalized() * (Vector3(s).length() * 0.05 * 0.55 * far + 0.5), mid)
			for i in 20:
				await _frame()
			var ms := []
			var worst := 0.0
			for i in 150:
				var f0 := Time.get_ticks_usec()
				await _frame()
				worst = maxf(worst, (Time.get_ticks_usec() - f0) / 1000.0)
				ms.append(scene.renderer.get_stats().objects_gpu_ms)
			ms.sort()
			print("[fall]    %s (%.2f MB on the GPU) %s: objects pass %.3f ms median, %.3f max; worst frame %.1f ms" % [
					p[0], uints * 4 / 1e6, "near" if far == 1.0 else "3 times as far", ms[75], ms[-1], worst])
			if far == 1.0:
				_shot("piece_%dx%d" % [s.x, s.y])
		scene.physics.debug_show_none()
	print("[fall] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)


## Pictures (Docs/BreakPlan.md): a 10 m cube of natural ground dropped from 2, 5 and 15 m, tilted and square, breaking by the game's
## own rule; 0.15 s, 0.7 s and 2 s after the hit, and at rest. [--only=N]
func _break_looks(t: Vector3) -> void:
	var w := scene.world
	w.islands_enabled = false
	var s := Vector3i(200, 200, 200)
	var n := 0
	for c in [[2.0, 12.0], [5.0, 12.0], [15.0, 25.0], [5.0, 0.0], [15.0, 0.0]]:
		n += 1
		if "--only=%d" % (n - 1) not in OS.get_cmdline_user_args() and "--only=" in " ".join(OS.get_cmdline_user_args()):
			continue
		var at := _flat(t, n)
		var lo := Vector3i((at / 0.05).floor()) - Vector3i(100, 320, 100)
		if c[1] == 0.0:
			# Square on a level floor: what would only crack and stand there.
			w.edit_box(at + Vector3(-15, -3, -15), at + Vector3(15, 0, 15), 1, VoxelRings.make_value(Color(0.45, 0.45, 0.47), 3))
			w.edit_box(at + Vector3(-15, 0, -15), at + Vector3(15, 12, 15), 0, 0)
		scene.camera.look_from(at + Vector3(-19, 15, -19), at + Vector3(0, 3, 0))
		for i in 60:
			await _frame()
		await _settle()
		var name := "%d_%s" % [int(c[0]), "square" if c[1] == 0.0 else "tilted"]
		var bs0: Dictionary = scene.physics.get_body_stats()
		var low := 5.0 * (cos(deg_to_rad(c[1])) + 1.2 * sin(deg_to_rad(c[1])))
		scene.physics.debug_drop_piece(lo, lo + s, at + Vector3(0, c[0] + low, 0) - (Vector3(lo) + Vector3(s) * 0.5) * 0.05, Vector3(0.2, 0, 1), c[1])
		var broke := -1
		var shots := 0
		var most := 0
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 16000:
			await _frame()
			var bs: Dictionary = scene.physics.get_body_stats()
			most = maxi(most, int(bs.bodies))
			if broke < 0 and int(bs.broken_total) > int(bs0.broken_total):
				broke = Time.get_ticks_msec()
			if broke > 0 and shots < 3 and Time.get_ticks_msec() - broke > [150, 700, 2000][shots]:
				_shot("break_%s_%d" % [name, shots])
				shots += 1
			if shots == 3 and int(bs.bodies) == 0:
				break
		for i in 20:
			await _frame()
		_shot("break_%s_3" % name)
		var bs: Dictionary = scene.physics.get_body_stats()
		print("[fall]    %s: %d bodies at most, %d broken (%d late, %d not ready), made in %.0f ms, swapped in %.2f ms" % [name, most,
				int(bs.broken_total) - int(bs0.broken_total), int(bs.broken_late) - int(bs0.broken_late), int(bs.unbroken_unready) - int(bs0.unbroken_unready), bs.break_ms_last, bs.swap_ms_last])
	get_tree().quit(0)


## Big pieces falling, from the cut to the write-back (the gate of Docs/Handoff-BigPieces.md): a 10 m cube of natural ground
## cut free in its pit (it lands at 4.4 m/s: whole), and towers of 6 x 30 x 6 and 6 x 45 x 6 m that topple and break
## (core/bodies BREAK_AT). Each twice: timed, with nothing read back
## (no frame over 20 ms, the 45 m tower 33 ms and 60 fps in the mean); then, the towers, looked at: red where the tower, then
## each of its fragments, is in every frame, from the cut until all are ground again.
func _big(t: Vector3) -> void:
	var only := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = int(a.trim_prefix("--only="))
	var n := 0
	for what in [["10 m cube", 0, 20.0], ["6 x 30 x 6 m tower", 30, 20.0], ["6 x 45 x 6 m tower", 45, 33.0]]:
		for look in ([false, true] if what[1] > 0 else [false]):
			if only < 0 or only == n:
				# Each at a place of its own: a tower built against one that lies there would be held by it.
				var at := _flat(t, n)
				await _one_big(what[0], at, what[1], what[2], look)
			n += 1
	print("[fall] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)


## The flattest 100 m of dry ground (nothing falls behind a hill, or into the sea) in the n-th strip of 200 m along z.
func _flat(t: Vector3, n: int) -> Vector3:
	var best := INF
	var at := t
	var sea := scene.water.get_sea_level()
	for i in 61:
		for k in 5:
			var c := t + Vector3(i * 40.0 - 1200.0, 0.0, n * 200.0 - 400.0 + k * 20.0 - 40.0)
			var lo := INF
			var hi := -INF
			for j in 81:
				var h := scene.world.terrain_height(c.x + (j % 9 - 4) * 12.5, c.z + (j / 9 - 4) * 12.5)
				lo = minf(lo, h)
				hi = maxf(hi, h)
			if hi - lo < best and (is_nan(sea) or lo > sea + 2.0):
				best = hi - lo
				at = c
	at.y = scene.world.terrain_height(at.x, at.z)
	for j in 49:
		at.y = maxf(at.y, scene.world.terrain_height(at.x + (j % 7 - 3) * 1.2, at.z + (j / 7 - 3) * 1.2))
	print("[fall]    at %s, the ground differs by %.1f m over 100 m" % [at, best])
	return at


func _settle() -> void:
	var t0 := Time.get_ticks_msec()
	for i in 30:
		await _frame()
	while (not scene.world.is_settled() or not scene.world.are_islands_idle() or int(scene.world.get_frame_stats().edits_queued) > 0) and Time.get_ticks_msec() - t0 < 20000:
		await _frame()


func _one_big(what: String, at: Vector3, height: float, limit: float, look: bool) -> void:
	var w := scene.world
	var vs := w.get_voxel_size()
	w.islands_enabled = false
	var cut: Array  # the box whose removal sets it loose
	var mid: Vector3
	if height == 0.0:
		mid = at + Vector3(0, -5.0, 0)
		for side in [[Vector3(-6, -11, -6), Vector3(-5, 12, 6)], [Vector3(5, -11, -6), Vector3(6, 12, 6)], [Vector3(-5, -11, -6), Vector3(5, 12, -5)], [Vector3(-5, -11, 5), Vector3(5, 12, 6)]]:
			w.edit_box(at + side[0], at + side[1], 0, 0)
			await _settle()
		cut = [at + Vector3(-5, -11, -5), at + Vector3(5, -10, 5)]
		scene.camera.look_from(at + Vector3(-14, 14, -14), at)
	else:
		mid = at + Vector3(0, 3.0 + height * 0.5, 0)
		# Reds of one metre each, so it is not one uniform block.
		for i in int(height) + 3:
			var red := VoxelRings.make_value(Color(0.7 + 0.02 * (i % 10), 0.06 + 0.01 * (i % 4), 0.05), 3)
			w.edit_box(at + Vector3(-3, i - (6 if i == 0 else 0), -3), at + Vector3(3, i + 1, 3), 1, red)
		await _settle()
		w.edit_box(at + Vector3(-1.0, 0.5, -3.5), at + Vector3(3.5, 3.0, 3.5), 0, 0)  # a ledge 2 m wide is left: it topples
		cut = [at + Vector3(-3.5, 2.5, -3.5), at + Vector3(3.5, 3.0, 3.5)]
		var eye := at + Vector3(-10.0, height * 1.1, -height * 1.1 - 8.0)
		eye.y = maxf(eye.y, w.terrain_height(eye.x, eye.z) + height * 0.6)
		scene.camera.look_from(eye, at + Vector3(height * 0.4, height * 0.3, 0))
	for i in 60:
		await _frame()  # the rings follow the camera
	await _settle()
	w.islands_enabled = true
	for i in 60:
		await _frame()
	var cam := scene.camera.get_viewport().get_camera_3d()
	var scale := float(get_viewport().get_texture().get_width()) / get_viewport().get_visible_rect().size.x
	var tag := "%d" % int(height)
	if look:
		_shot("big%s_before" % tag)
	var bs: Dictionary = scene.physics.get_body_stats()
	var settled0 := int(bs.settled_total)
	var lost0 := int(bs.lost_total)
	var ms := []
	var slow := []
	var missing := 0
	var seen := 0
	var looked := 0
	var centre := mid
	var spots := {}  # by body, its middle; one that is ground again stays where it was
	var broken0 := int(bs.broken_total)
	var fragments0 := int(bs.fragments_total)
	var broken := broken0
	var most := 0
	var swap := 0.0
	var start := Vector3.INF
	var loose_ms := -1.0
	var steps := []
	var t0 := Time.get_ticks_usec()
	w.edit_box(cut[0], cut[1], 0, 0)
	var last := t0
	var shots := 0
	var after := 0
	while after < 30 and Time.get_ticks_usec() - t0 < 45000000:
		await _frame()
		var now := Time.get_ticks_usec()
		var f := (now - last) / 1000.0
		last = now
		ms.append(f)
		bs = scene.physics.get_body_stats()
		if int(bs.awake) > 0:
			steps.append(float(bs.step_ms_last))
		var bodies: Array = scene.physics.get_bodies()
		if not bodies.is_empty():
			if start == Vector3.INF:
				start = _body_centre(bodies[0], vs)
				loose_ms = (now - t0) / 1000.0
			centre = _body_centre(bodies[0], vs)
		most = maxi(most, bodies.size())
		var there := {}
		for b in bodies:
			there[b.id] = b.get("mass_middle", _body_centre(b, vs))
		if int(bs.broken_total) > broken:
			broken = int(bs.broken_total)
			swap = maxf(swap, bs.swap_ms_last)
			for id in spots.keys():
				if not there.has(id) and not bool(spots[id][1]):
					spots.erase(id)  # it broke: its fragments are looked for now
		for id in spots:
			if not there.has(id):
				spots[id][1] = true
		for id in there:
			spots[id] = [there[id], false]
		if f > 10.0 and not look:
			var fs: Dictionary = w.get_frame_stats()
			var rs: Dictionary = scene.renderer.get_stats()
			slow.append("%.1f ms at %.0f ms (rings %.1f, edits %.1f, step %.1f, bodies' collision %.1f, drawing %.1f)" % [
					f, (now - t0) / 1000.0, fs.last_update_ms, fs.edit_apply_ms, bs.step_ms_last, scene.physics.get_frame_stats().update_ms_last, rs.get("render_cpu_ms", 0.0)])
		if look:
			var img := get_viewport().get_texture().get_image()
			for q in ([mid] if spots.is_empty() else spots.values().map(func(x): return x[0])):
				var p := Vector2i(cam.unproject_position(q) * scale)
				looked += 1
				if not cam.is_position_behind(q) and Rect2i(Vector2i.ZERO, img.get_size()).has_point(p):
					seen += 1
					if not _red_near(img, p):
						missing += 1
						if missing < 6:
							print("[fall]       not seen %.0f ms after the cut: %s at %s, %d bodies, %d settled" % [(now - t0) / 1000.0, img.get_pixelv(p), p, bodies.size(), int(bs.settled_total) - settled0])
							_shot("big%s_missing%d" % [tag, missing])
			if shots < 3 and start != Vector3.INF and (now - t0) / 1e6 > [0.5, 3.0, 5.5][shots]:
				_shot("big%s_%d" % [tag, shots])
				shots += 1
			last = Time.get_ticks_usec()
		after += 1 if int(bs.settled_total) > settled0 and bodies.is_empty() and int(w.get_frame_stats().edits_queued) == 0 else 0
	# One piece, and those it broke into (a big one of them may break again).
	var n_broken := int(bs.broken_total) - broken0
	var home: bool = scene.physics.get_bodies().is_empty() and int(bs.lost_total) == lost0 and int(bs.settled_total) - settled0 == 1 + int(bs.fragments_total) - fragments0 - n_broken
	home = home and (n_broken >= 1 if height > 0.0 else n_broken == 0)
	if look:
		_shot("big%s_after" % tag)
		_check("%s: in the picture in every frame, from the cut until it is ground again" % what, home and missing == 0 and seen > looked * 0.8, "%d broken, %d bodies at most; %d frames, %d looks at their middles, %d in view, not seen %d" % [n_broken, most, ms.size(), looked, seen, missing])
		return
	var mean := 0.0
	for f in ms:
		mean += f / ms.size()
	var worst: float = ms.max()
	ms.sort()
	steps.sort()
	print("[fall]    %s: loose after %.0f ms, its middle moved %.1f m; %d frames: mean %.2f ms, 99%% under %.2f, worst %.2f; physics step 99%% under %.2f, worst %.2f; write-back %.0f ms on a worker" % [
			what, loose_ms, centre.distance_to(start), ms.size(), mean, ms[int(ms.size() * 0.99)], worst, steps[int(steps.size() * 0.99)] if not steps.is_empty() else 0.0, steps[-1] if not steps.is_empty() else 0.0, bs.settle_ms_last])
	print("[fall]       %d broken into %d (%d late, %d not ready, %d of them without room on the GPU), %d bodies at most, fragments made in %.0f ms on a worker, put in place in %.2f ms at most" % [n_broken, int(bs.fragments_total) - fragments0, bs.broken_late, bs.unbroken_unready, bs.unbroken_pool, most, bs.break_ms_last, swap])
	for l in slow:
		print("[fall]       ", l)
	_check("%s: falls and is ground again, no frame over %.0f ms" % [what, limit], home and worst < limit and mean < 1000.0 / 60.0, "worst %.1f ms, mean %.2f" % [worst, mean])
