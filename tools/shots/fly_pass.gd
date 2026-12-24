extends Node

## The Phase 1 flight (Docs/Phase1Plan.md; SystemDesign.md 12 gate: 60 fps on Low with a 3 km view
## while flying at 50 m/s). After the rings are built: pictures from a few views (shaded and by
## ring), then a straight flight at 50 m/s, 30 m above the ground, for FLIGHT_S seconds, recording
## frame time, primary-march GPU ms, the rings' main-thread update ms and how far behind the rings
## fall (jobs pending). Settings defaults, never saved. Timing: editor closed, nothing else running,
## heat after (CLAUDE.md). `--no-vsync` for pass costs (MarchExperiments.md round 4).
##     godot --path . res://scenes/rings.tscn -- --fly [--no-vsync] [--cpu-gen | --gpu-gen] [--gen-sectors | --gen-bricks] [--mountains]
## (worktree with override.cfg). Terrain generation follows the setting (GPU by default);
## `--cpu-gen` / `--gpu-gen` choose it for the run (Docs/GpuGenPlan.md). With GPU generation the pass
## also reports the generation passes' GPU ms, sectors per frame and the most pages in use (for
## sizing the GPU part of the pools). Both ways report CPU worker ms of generation.
## `--gen-sectors` / `--gen-bricks`: the GPU sector pass for the run, one workgroup per sector (the
## default) or per brick (VoxelRenderer.gen_bricks; A/B).
## `--no-shadows`, `--soft-shadows`: the sun_shadows setting Off or Soft for the run (A/B).
## `--no-ambient`, `--corners`: the ambient_shade setting Off, or Corners alone, for the run (A/B).
## `--mountains`: start over the highest ground found within 40 km and fly 60 s (3 km) instead.

const SPEED := 50.0
const FLIGHT_S := 20.0
const FLIGHT_S_MOUNTAINS := 60.0

var scene: RingScene


func _ready() -> void:
	_run.call_deferred()


func _shot(name: String, pos: Vector3, target: Vector3, view: int = 0) -> void:
	scene.camera.look_from(pos, target)
	scene.renderer.set_debug_view(view)
	# Let the rings follow the camera before the picture.
	var t0 := Time.get_ticks_msec()
	while not scene.world.is_settled() and Time.get_ticks_msec() - t0 < 20000:
		await get_tree().process_frame
	for i in 20:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png("res://shots/fly_%s.png" % name)
	var r: Dictionary = scene.renderer.get_stats()
	print("[fly] shot %-10s march %.2f ms  sun shadows %.3f ms  steps avg %.1f max %d  hits %.0f%%" % [name, r.march_gpu_ms, r.shadow_gpu_ms, r.steps_avg, r.steps_max, 100.0 * r.hits / maxf(1, r.rays)])


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	scene.renderer.set_gather_stats(true)
	if "--gen-sectors" in OS.get_cmdline_user_args():
		scene.renderer.gen_bricks = false
	elif "--gen-bricks" in OS.get_cmdline_user_args():
		scene.renderer.gen_bricks = true
	print("[fly] GPU sector pass: %s" % ("gen_bricks" if scene.renderer.gen_bricks else "gen_sectors"))
	if "--no-shadows" in OS.get_cmdline_user_args():
		Settings.set_value(&"sun_shadows", 0)
	elif "--soft-shadows" in OS.get_cmdline_user_args():
		Settings.set_value(&"sun_shadows", 2)
	if "--no-ambient" in OS.get_cmdline_user_args():
		Settings.set_value(&"ambient_shade", 0)
	elif "--corners" in OS.get_cmdline_user_args():
		Settings.set_value(&"ambient_shade", 1)
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	while scene.loading:
		await get_tree().process_frame
	print("[fly] rings ready after %.0f ms" % scene.load_ms)
	var w := scene.world
	var flight_s := FLIGHT_S
	var origin := Vector3.ZERO
	if "--mountains" in OS.get_cmdline_user_args():
		# The highest ground on a 500 m grid within 40 km, then the flight from 1 km before it.
		var best := -INF
		for gz in range(-80, 81):
			for gx in range(-80, 81):
				var h := w.terrain_height(gx * 500.0, gz * 500.0)
				if h > best:
					best = h
					origin = Vector3(gx * 500.0 - 1000.0, 0.0, gz * 500.0)
		flight_s = FLIGHT_S_MOUNTAINS
		print("[fly] mountains: highest ground %.0f m at (%.0f, %.0f); flight from x = %.0f" % [best, origin.x + 1000.0, origin.z, origin.x])
		scene.camera.look_from(origin + Vector3(0, w.terrain_height(origin.x, origin.z) + 30.0, 0), origin + Vector3(100, 0, 0))
		while not w.is_settled():
			await get_tree().process_frame
	var g := w.terrain_height(origin.x, origin.z)
	await _shot("near", origin + Vector3(0, g + 25.0, 0), origin + Vector3(200, g, 300))
	await _shot("near_rings", origin + Vector3(0, g + 25.0, 0), origin + Vector3(200, g, 300), 6)
	await _shot("horizon", origin + Vector3(0, g + 60.0, 0), origin + Vector3(3000, g + 40.0, 0))
	await _shot("horizon_rings", origin + Vector3(0, g + 60.0, 0), origin + Vector3(3000, g + 40.0, 0), 6)
	await _shot("high", origin + Vector3(0, g + 400.0, 0), origin + Vector3(2000, g, 2000))
	scene.renderer.set_debug_view(0)

	# The flight: straight along +x, the camera held 30 m above the generator's ground.
	var t_start := Time.get_time_string_from_system()
	var vp := get_viewport().get_viewport_rid()
	var pos := origin + Vector3(0, g + 30.0, 0)
	scene.camera.look_from(pos, pos + Vector3(100, -15, 20))
	var dt := []
	var march := []
	var shadow := []
	var ambient := []
	var sky := []
	var gpu := []
	var upd := []
	var up_bytes := []
	var pack_ms := []
	var gen_gpu := []
	var gen_secs := []
	var worker_ms0: float = w.get_stats().gen_ms_total
	var jobs := 0
	var pages_min := [1 << 30, 1 << 30, 1 << 30]  # least pages free seen: brick, leaf, payload
	var pass_sum := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]  # heights, free, measure, settle, pyramid, upload, alloc, write
	var pass_frames := 0
	var budget_min := 1 << 30
	var budget_max := 0
	var prev := Time.get_ticks_usec()
	var elapsed := 0.0
	while elapsed < flight_s:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var d := (now - prev) / 1e6
		prev = now
		elapsed += d
		pos.x += SPEED * d
		# 30 m above the highest ground under and ahead of the camera (never inside a hill: a buried
		# camera is a different, expensive case).
		var ground := -INF
		for ahead in [0.0, 20.0, 40.0, 60.0, 90.0]:
			ground = maxf(ground, w.terrain_height(pos.x + ahead, pos.z))
		pos.y = maxf(ground + 12.0, lerpf(pos.y, ground + 30.0, minf(1.0, d * 2.0)))
		scene.camera.look_from(pos, pos + Vector3(100, -15, 20))
		dt.append(d * 1000.0)
		var r: Dictionary = scene.renderer.get_stats()
		march.append(r.march_gpu_ms)
		shadow.append(r.shadow_gpu_ms)
		ambient.append(r.ambient_gpu_ms)
		sky.append(r.sky_gpu_ms)
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(vp))
		var s: Dictionary = w.get_frame_stats()
		upd.append(s.last_update_ms)
		pack_ms.append(s.last_pack_ms)
		up_bytes.append(r.upload_bytes)
		gen_gpu.append(r.gen_gpu_ms)
		gen_secs.append(r.gen_sectors)
		jobs = maxi(jobs, s.jobs_pending)
		if w.gpu_from_ring > 0:
			if r.gen_brick_pages_free > 0:  # 0 until the first async read of the counters
				pages_min[0] = mini(pages_min[0], r.gen_brick_pages_free)
				pages_min[1] = mini(pages_min[1], r.gen_leaf_pages_free)
				pages_min[2] = mini(pages_min[2], r.gen_payload_pages_free)
			if r.gen_sectors > 0:
				pass_frames += 1
				var pm: PackedFloat64Array = r.gen_pass_ms
				for k in mini(pm.size(), pass_sum.size()):
					pass_sum[k] += pm[k]
			if s.last_gpu_sectors > 0:
				budget_min = mini(budget_min, s.gpu_sector_budget)
				budget_max = maxi(budget_max, s.gpu_sector_budget)
	var t_end := Time.get_time_string_from_system()
	get_viewport().get_texture().get_image().save_png("res://shots/fly_end.png")
	var over := [0, 0, 0]
	for v in dt:
		over[0] += 1 if v > 17.5 else 0
		over[1] += 1 if v > 20.0 else 0
		over[2] += 1 if v > 33.4 else 0
	# The worst frames, with what else happened in them (the GPU and upload numbers lag a frame or two).
	var order := range(dt.size())
	order.sort_custom(func(a, b): return dt[a] > dt[b])
	for k in mini(6, order.size()):
		var i: int = order[k]
		var near_up := 0
		for j in range(maxi(0, i - 2), mini(dt.size(), i + 3)):
			near_up = maxi(near_up, up_bytes[j])
		print("[fly] worst #%d frame %d: %.1f ms  march %.2f  gpu %.2f  rings update %.2f ms (pack %.2f)  upload (+-2 frames) %.0f KB" % [
				k + 1, i, dt[i], march[i], gpu[i], upd[i], pack_ms[i], near_up / 1024.0])
	var total_up := 0
	for b in up_bytes:
		total_up += b
	print("[fly] uploads: %.1f MB over the flight, %.0f KB per frame mean, max %.0f KB" % [total_up / 1e6, total_up / 1024.0 / maxf(1, up_bytes.size()), up_bytes.max() / 1024.0])
	var st: Dictionary = w.get_stats()
	# With vsync the measured frame times jitter around the vblank; what counts is frames presented
	# against vblanks elapsed (60 Hz panel at 1280 x 800 on the Legion Go's Low preset).
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		var vblanks := roundi(elapsed * 60.0)
		print("[fly] vsync: %d frames in %d vblanks: %d dropped (%.1f fps)" % [dt.size(), vblanks, maxi(0, vblanks - dt.size()), dt.size() / elapsed])
	print("[fly] flight %.0f m in %.1f s, %d frames: frame mean %.2f ms, max %.2f, p99 %.2f; over 17.5 ms %d, over 20 ms %d, over 33 ms %d" % [
			SPEED * flight_s, elapsed, dt.size(), _mean(dt), dt.max(), _pct(dt, 0.99), over[0], over[1], over[2]])
	print("[fly] march mean %.3f ms max %.2f; sun shadows mean %.3f ms p99 %.3f max %.3f; GPU frame mean %.2f ms max %.2f; rings update mean %.2f ms max %.2f; most jobs pending %d; ring moves %d" % [
			_mean(march), march.max(), _mean(shadow), _pct(shadow, 0.99), shadow.max(), _mean(gpu), gpu.max(), _mean(upd), upd.max(), jobs, st.moves])
	print("[fly] ambient shade mean %.3f ms p99 %.3f max %.3f; sky rays mean %.3f ms p99 %.3f max %.3f" % [_mean(ambient), _pct(ambient, 0.99), ambient.max(), _mean(sky), _pct(sky, 0.99), sky.max()])
	var gen_frames := 0
	var gen_sum := 0.0
	var secs := 0
	for i in gen_gpu.size():
		if gen_secs[i] > 0:
			gen_frames += 1
			gen_sum += gen_gpu[i]
			secs += gen_secs[i]
	print("[fly] generation: %s; CPU worker %.0f ms over the flight; GPU passes in %d frames, %.2f ms mean, %.2f max, %d sectors (%.0f per busy frame)" % [
			"rings 1+ on the GPU" if w.gpu_from_ring > 0 else "all rings on the CPU", st.gen_ms_total - worker_ms0,
			gen_frames, gen_sum / maxf(1, gen_frames), gen_gpu.max(), secs, secs / maxf(1, gen_frames)])
	if w.gpu_from_ring > 0:
		var r: Dictionary = scene.renderer.get_stats()
		var gen_sorted := gen_gpu.filter(func(v): return v > 0.0)
		gen_sorted.sort()
		print("[fly] GPU generation p99 %.2f ms; sectors budget %d-%d a frame (last measured %.2f ms); most pages in use: brick %d / %d, leaf %d / %d, payload %d / %d; overflows %d" % [
				gen_sorted[int(0.99 * (gen_sorted.size() - 1))] if gen_sorted.size() > 0 else 0.0, budget_min if budget_max > 0 else 0, budget_max,
				w.get_frame_stats().gpu_last_gen_ms,
				r.gen_brick_pages - pages_min[0], r.gen_brick_pages, r.gen_leaf_pages - pages_min[1], r.gen_leaf_pages,
				r.gen_payload_pages - pages_min[2], r.gen_payload_pages, r.gen_overflow_bricks + r.gen_overflow_sectors])
	if pass_frames > 0:
		print("[fly] GPU generation by pass (mean of generating frames, ms): heights %.3f, free %.3f, measure %.3f, alloc %.3f, write %.3f, settle %.3f, pyramid %.3f, upload %.3f" % [
				pass_sum[0] / pass_frames, pass_sum[1] / pass_frames, pass_sum[2] / pass_frames, pass_sum[6] / pass_frames,
				pass_sum[7] / pass_frames, pass_sum[3] / pass_frames, pass_sum[4] / pass_frames, pass_sum[5] / pass_frames])
	print("[fly] voxel data %.1f MB, GPU pools %.0f MB (live %.1f MB), overflows %d" % [st.packed_bytes / 1e6, st.gpu_pool_bytes / 1e6, st.gpu_bytes_reserved / 1e6, st.gpu_overflows])
	print("[fly] start %s end %s (heat: python tools/heat_sum.py %s %s in brickcity)" % [t_start, t_end, t_start.substr(0, 5), t_end.substr(0, 5)])
	get_tree().quit(0)


func _mean(a: Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / maxf(1, a.size())


func _pct(a: Array, p: float) -> float:
	var b := a.duplicate()
	b.sort()
	return b[mini(b.size() - 1, int(p * b.size()))]
