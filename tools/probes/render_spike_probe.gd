extends "res://tools/probes/probe.gd"
## Not headless (needs the RenderingDevice). Handoff-Phase0.md section 5, spikes 1-3:
## the C++ VoxelRenderer (a CompositorEffect) marches a small voxel world and composites it into
## Godot's colour, velocity and depth at POST_OPAQUE. Two Godot cubes test depth both ways:
##   red cube   partly BEHIND a voxel wall: its part behind the wall must be hidden (voxels occlude
##              meshes);
##   blue cube  in FRONT of the wall: it must cover the wall (meshes occlude voxels).
## Sky pixels must stay Godot's background. Pictures go to shots/ for a look by eye, including
## Godot's motion-vector debug view while the camera pans (spike 2).
##     godot --path . --script res://tools/probes/render_spike_probe.gd   (from a worktree with override.cfg)

const SKY := Color(0.2, 0.3, 0.8)

var cam: Camera3D
var renderer: VoxelRenderer
var world: VoxelWorld


func _run() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = SKY
	e.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.environment = e
	holder.add_child(env)

	world = VoxelWorld.new()
	world.create(Vector3i(4, 2, 4))  # 12.8 x 6.4 x 12.8 m
	world.set_origin(Vector3(-6.4, -1.0, -6.4))
	var grey := VoxelWorld.make_value(Color(0.6, 0.6, 0.6), 4)
	var green := VoxelWorld.make_value(Color(0.3, 0.6, 0.2), 1)
	# Ground 1 m thick (y -1..0 m), a wall x -2..2 m, y 0..3 m, z -0.25..0.25 m.
	world.fill_box(Vector3i(0, 0, 0), Vector3i(256, 20, 256), green)
	world.fill_box(_v(Vector3(-2, 0, -0.25)), _v(Vector3(2, 3, 0.25)), grey)
	world.auto_gpu_capacity(2.0)
	while world.get_dirty_sector_count() > 0:
		world.pack_uploads(64 << 20)

	renderer = VoxelRenderer.new()
	renderer.set_world(world)
	renderer.set_gather_stats(true)
	renderer.set_lighting(Vector3(0.3, 0.9, 0.4), Color(1, 1, 1), Color(0.3, 0.3, 0.35), Color(0.2, 0.2, 0.2))
	var comp := Compositor.new()
	comp.compositor_effects = [renderer]
	cam = Camera3D.new()
	cam.compositor = comp
	cam.position = Vector3(0, 1.5, 6)
	cam.fov = 60
	holder.add_child(cam)
	cam.make_current()

	var red := _cube(Vector3(2.0, 1.5, -1.0), Color(1, 0, 0))
	var blue := _cube(Vector3(-1.0, 1.5, 1.0), Color(0, 0, 1))
	holder.add_child(red)
	holder.add_child(blue)

	for i in 30:
		await process_frame
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://shots/spike_occlusion.png")
	var st: Dictionary = renderer.get_stats()
	note("renderer %s  internal %s  march %.3f ms  composite %.3f ms  callback cpu %.3f ms  steps avg %.1f max %d" % [
			st.status, st.internal_size, st.march_gpu_ms, st.composite_gpu_ms, st.callback_cpu_ms, st.steps_avg, st.steps_max])

	check("renderer ran (C++ CompositorEffect, pipelines from SPIR-V compiled at runtime)", String(st.status).begins_with("ok"), st.status)
	check("velocity buffer present (needs_motion_vectors)", st.status == "ok", st.status)
	check("GPU march timed", st.march_gpu_ms > 0.0, "%.3f ms" % st.march_gpu_ms)
	# Behind the wall: the red cube's left half (x < 2) at its front face z = -0.5.
	var behind := _px(img, Vector3(1.5, 1.5, -0.5))
	check("voxels occlude a mesh behind them (no red where the wall is in front)", behind.r < 0.8 or behind.g > 0.3, str(behind))
	var red_visible := _px(img, Vector3(2.45, 1.5, -0.5))
	check("the mesh beside the wall is drawn (red)", red_visible.r > 0.8 and red_visible.g < 0.2, str(red_visible))
	var blue_px := _px(img, Vector3(-1.0, 1.5, 1.5))
	check("a mesh in front of voxels covers them (blue)", blue_px.b > 0.8 and blue_px.r < 0.2, str(blue_px))
	var wall := _px(img, Vector3(0.5, 2.5, 0.25))
	check("the voxel wall is drawn (grey, not sky)", absf(wall.r - wall.b) < 0.15 and wall.r > 0.15 and not _near(wall, SKY), str(wall))
	var sky := _px(img, Vector3(0, 5.5, -3))
	check("sky stays Godot's background", _near(sky, SKY), str(sky))

	# Debug views and motion vectors, for the eye.
	for v in [1, 2, 3]:
		renderer.set_debug_view(v)
		for i in 4:
			await process_frame
		root.get_viewport().get_texture().get_image().save_png("res://shots/spike_view%d.png" % v)
	renderer.set_debug_view(0)
	# Spike 2: voxel motion vectors. Pan and turn the camera at a steady rate; the mean length of
	# the voxels' motion vectors (internal pixels) must match what the camera motion moves the
	# wall by, measured here from the camera itself.
	root.get_viewport().debug_draw = Viewport.DEBUG_DRAW_MOTION_VECTORS
	var expected := 0.0
	var got := 0.0
	var samples := [Vector3(0, 1.5, 0.25), Vector3(-1.5, 2.5, 0.25), Vector3(1.5, 0.5, 0.25), Vector3(0, 0, 3)]
	for i in 30:
		var before := []
		for p in samples:
			before.append(cam.unproject_position(p))
		cam.position.x += 0.05
		cam.rotate_y(0.01)
		await process_frame
		if i >= 20:
			got += renderer.get_stats().motion_px_avg / 10.0  # stats lag a frame or two: read while still moving
		if i == 20:
			renderer.set_debug_view(5)
		if i == 29:
			root.get_viewport().get_texture().get_image().save_png("res://shots/spike_motion_view.png")
			renderer.set_debug_view(0)
			var vp := Vector2(root.get_viewport().get_visible_rect().size)
			var internal := Vector2(renderer.get_stats().internal_size)
			for k in samples.size():
				expected += ((cam.unproject_position(samples[k]) - before[k]) / vp * internal).length() / samples.size()
	root.get_viewport().get_texture().get_image().save_png("res://shots/spike_motion.png")
	note("voxel motion: mean %.2f internal px a frame; camera moved the samples %.2f px" % [got, expected])
	check("voxel motion vectors match the camera motion (ratio 0.6..1.8; the mean over all voxel pixels includes nearer ground)", got > expected * 0.6 and got < expected * 1.8, "%.2f vs %.2f" % [got, expected])
	root.get_viewport().debug_draw = Viewport.DEBUG_DRAW_DISABLED
	note("pictures in shots/spike_*.png")


func _v(p: Vector3) -> Vector3i:
	return Vector3i(((p - world.get_origin()) / world.get_voxel_size()).round())


func _cube(p: Vector3, c: Color) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	m.mesh = BoxMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = c
	m.material_override = mat
	m.position = p
	return m


func _px(img: Image, p: Vector3) -> Color:
	var s := cam.unproject_position(p)
	var vp := Vector2(root.get_viewport().get_visible_rect().size)
	var q := Vector2i((s / vp * Vector2(img.get_size())).round())
	q = q.clamp(Vector2i.ZERO, img.get_size() - Vector2i.ONE)
	return img.get_pixelv(q)


func _near(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) < 0.08 and absf(a.g - b.g) < 0.08 and absf(a.b - b.b) < 0.08
