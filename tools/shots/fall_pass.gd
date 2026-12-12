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
## (worktree with override.cfg).

const REST_TIMEOUT_S := 20.0

var scene: RingScene
var _checks := 0
var _failed := 0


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
	var red := VoxelRings.make_value(Color(0.85, 0.1, 0.08), 3)
	w.edit_box(t + Vector3(-0.75, -2.0, -0.75), t + Vector3(0.75, 9.0, 0.75), 1, red)
	# Most of the stump goes (x from -0.25 m): the top lands on a 0.5 m ledge and topples.
	w.edit_box(t + Vector3(-0.25, 0.3, -1.0), t + Vector3(1.0, 3.0, 1.0), 0, 0)
	for i in 30:
		await _frame()
	_shot("tower")
	w.edit_box(t + Vector3(-1.0, 3.0, -1.0), t + Vector3(1.0, 3.5, 1.0), 0, 0)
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
