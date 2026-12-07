extends Node

## The Phase 0 measurement pass (Handoff-Phase0.md section 6): fixed camera shots of the test world,
## each held for a warm-up and then measured over FRAMES frames:
##   primary-march GPU ms (RenderingDevice timestamps), GPU frame ms (viewport measurement),
##   fps, average and max steps per ray, plus voxel memory and the peak upload.
## Runs on the settings defaults (Low: 1280 x 800 window, scale 0.67, FSR2) and never saves them.
## Trust the numbers only with the Godot editor closed, nothing else running, and the machine warm
## (CLAUDE.md, "Measuring performance"); then report heat with brickcity's heat_sum.py over the
## printed start and end times. Writes a table and pictures to shots/.
##     godot --path . res://scenes/main.tscn -- --bench [--no-vsync]   (worktree with override.cfg)
## Pass costs (march ms against its budget) need --no-vsync: capped at 60 fps the iGPU lowers its
## clock and every timestamp roughly doubles.

const WARM := 60
const FRAMES := 180

var scene: VoxelScene
var _rows := []


func _ready() -> void:
	_run.call_deferred()


func _shots() -> Array:
	var vs := scene.world.get_voxel_size()
	var i := scene.info
	var size := Vector3(scene.world.get_size_voxels()) * vs
	var b_lo: Vector3 = Vector3(i.building_lo) * vs
	var b_hi: Vector3 = Vector3(i.building_hi) * vs
	var b_mid := (b_lo + b_hi) * 0.5
	var q_lo: Vector3 = Vector3(i.quarry_lo) * vs
	var q_hi: Vector3 = Vector3(i.quarry_hi) * vs
	var q_mid := (q_lo + q_hi) * 0.5
	var spawn: Vector3 = Vector3(i.spawn) * vs
	var g: float = i.ground_at_spawn * vs
	return [
		["spawn", spawn, Vector3(b_mid.x, spawn.y - 2.0, b_mid.z)],
		["building", Vector3(b_lo.x - 12.0, b_lo.y + 3.0, b_lo.z - 10.0), Vector3(b_mid.x, b_lo.y + 5.0, b_mid.z)],
		["quarry", Vector3(q_mid.x, q_hi.y + 6.0, q_lo.z - 6.0), Vector3(q_mid.x, q_lo.y, q_mid.z)],
		["grazing", Vector3(8.0, g + 1.7, 8.0), Vector3(size.x - 8.0, g + 1.0, size.z - 8.0)],
		["overview", Vector3(size.x * 0.5, 45.0, -10.0), Vector3(size.x * 0.5, 10.0, size.z * 0.6)],
	]


func _run() -> void:
	scene.measuring = true
	# --no-vsync: uncapped, so the GPU stays at full clock and pass times are costs, not clock-limited
	# (Docs/MarchExperiments.md, round 4).
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	scene.renderer.set_gather_stats(true)
	scene.camera.scripted = true
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	while scene.loading:
		await get_tree().process_frame
	var t_start := Time.get_time_string_from_system()
	print("[bench] start %s  (load %.0f ms)" % [t_start, scene.load_ms])
	var vp := get_viewport().get_viewport_rid()
	for shot in _shots():
		scene.camera.look_from(shot[1], shot[2])
		for f in WARM:
			await get_tree().process_frame
		var march := []
		var gpu := []
		var dt := []
		var steps_avg := 0.0
		var steps_max := 0
		var t_prev := Time.get_ticks_usec()
		for f in FRAMES:
			await get_tree().process_frame
			var now := Time.get_ticks_usec()
			dt.append((now - t_prev) / 1000.0)
			t_prev = now
			var r: Dictionary = scene.renderer.get_stats()
			march.append(r.march_gpu_ms)
			gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(vp))
			steps_avg += r.steps_avg / FRAMES
			steps_max = maxi(steps_max, r.steps_max)
		var r2: Dictionary = scene.renderer.get_stats()
		get_viewport().get_texture().get_image().save_png("res://shots/bench_%s.png" % shot[0])
		var row := {
			"shot": shot[0], "march_mean": _mean(march), "march_max": march.max(), "gpu_mean": _mean(gpu), "gpu_max": gpu.max(),
			"frame_mean": _mean(dt), "frame_max": dt.max(), "steps_avg": steps_avg, "steps_max": steps_max,
			"hit_pct": 100.0 * r2.hits / maxf(1, r2.rays), "internal": r2.internal_size,
		}
		_rows.append(row)
		print("[bench] %-9s march %.2f ms (max %.2f)  gpu frame %.2f ms (max %.2f)  frame %.2f ms (max %.2f)  steps avg %.1f max %d  hits %.0f%%  internal %s" % [
				row.shot, row.march_mean, row.march_max, row.gpu_mean, row.gpu_max, row.frame_mean, row.frame_max, row.steps_avg, row.steps_max, row.hit_pct, row.internal])
	var t_end := Time.get_time_string_from_system()
	var w: Dictionary = scene.world.get_stats()
	var mem := "voxel memory: GPU data %.1f MB, GPU pools %.1f MB, CPU heap %.1f MB, %.1f B/surface leaf, %d surface leaves" % [
			w.packed_bytes / 1e6, w.gpu_pool_bytes / 1e6, w.heap_bytes / 1e6, w.bytes_per_surface_leaf, w.leaves_surface]
	print("[bench] " + mem)
	print("[bench] end %s  (heat: python tools/heat_sum.py %s %s in brickcity)" % [t_end, t_start.substr(0, 5), t_end.substr(0, 5)])
	var f := FileAccess.open("res://shots/bench_%s.txt" % Time.get_datetime_string_from_system().replace(":", "-"), FileAccess.WRITE)
	if f:
		f.store_line("bench %s..%s, step cap %d, scale %.2f, upscaler %d" % [t_start, t_end, Settings.get_value(&"step_cap"), Settings.get_value(&"render_scale"), Settings.get_value(&"upscaler")])
		for row in _rows:
			f.store_line(JSON.stringify(row))
		f.store_line(mem)
	get_tree().quit(0)


func _mean(a: Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / maxf(1, a.size())
