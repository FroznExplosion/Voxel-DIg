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
## (worktree with override.cfg). `--pieces` instead: big pieces as the objects pass draws them (_pieces).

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
