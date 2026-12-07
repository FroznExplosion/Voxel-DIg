extends Node

## The primary-march experiment sweep (Docs/MarchExperiments.md): every listed combination of
## VoxelRenderer.march_flags, over the bench shots plus a "buried" shot with the camera 2 m inside
## the ground. Per config and shot: primary-march GPU ms, steps per ray, hit share, and how far the
## picture is from the baseline's (mean absolute difference, %, on a 160 x 100 copy; FSR2/TAA noise
## alone gives a little). Settings defaults, never saved. Timing: editor closed, nothing else running,
## heat checked after (CLAUDE.md).
##     godot --path . res://scenes/main.tscn -- --sweep [--configs=0,1,2,3]   (worktree with override.cfg)

const WARM := 30
const FRAMES := 90
const DEFAULT_CONFIGS := [64, 113, 115, 119]  # S, default without C, default (E+C+64+K+S), + far LOD
const NAMES := {1: "E", 2: "C", 4: "L", 8: "R", 16: "64", 32: "K", 64: "S"}

var scene: VoxelScene
var _baseline := {}  # shot -> Image


func _ready() -> void:
	_run.call_deferred()


func _configs() -> Array:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--configs="):
			var out := []
			for c in a.substr(10).split(","):
				out.append(int(c))
			return out
	return DEFAULT_CONFIGS


static func config_name(f: int) -> String:
	if f == 0:
		return "base"
	var parts := []
	for bit in NAMES:
		if f & bit:
			parts.append(NAMES[bit])
	return "+".join(parts)


func _run() -> void:
	scene.measuring = true
	# --no-vsync: frames uncapped, so the GPU stays at full clock. Capped at 60 fps the iGPU idles
	# part of each frame and the driver lowers its clock, which roughly doubles every pass's time
	# (MarchExperiments.md, round 4).
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	scene.renderer.set_gather_stats(true)
	scene.camera.scripted = true
	while scene.loading:
		await get_tree().process_frame
	var bench: Node = load("res://tools/shots/bench_pass.gd").new()
	bench.scene = scene
	var shots: Array = bench._shots()
	bench.free()
	var vs := scene.world.get_voxel_size()
	var spawn: Vector3 = Vector3(scene.info.spawn) * vs
	var g: float = scene.info.ground_at_spawn * vs
	shots.append(["buried", Vector3(spawn.x, g - 2.0, spawn.z), Vector3(spawn.x + 50.0, g - 2.0, spawn.z + 10.0)])
	var t_start := Time.get_time_string_from_system()
	print("[sweep] start %s  lod %.0f m  int64 %s  vsync %s" % [t_start, scene.renderer.get_lod_distance(), scene.renderer.get_stats().int64_available, DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED])
	var lines := ["config,shot,march_ms,march_max,steps_avg,group_max_avg,steps_max,hit_pct,diff_pct"]
	var summary := {}
	for f in _configs():
		scene.renderer.set_march_flags(f)
		var total := 0.0
		for shot in shots:
			scene.camera.look_from(shot[1], shot[2])
			for i in WARM:
				await get_tree().process_frame
			var march := []
			var steps := 0.0
			var gmax := 0.0
			var smax := 0
			for i in FRAMES:
				await get_tree().process_frame
				var r: Dictionary = scene.renderer.get_stats()
				march.append(r.march_gpu_ms)
				steps += r.steps_avg / FRAMES
				gmax += r.group_max_avg / FRAMES
				smax = maxi(smax, r.steps_max)
			var r2: Dictionary = scene.renderer.get_stats()
			var img := get_viewport().get_texture().get_image()
			img.resize(160, 100, Image.INTERPOLATE_BILINEAR)
			var diff := 0.0
			if f == 0:
				_baseline[shot[0]] = img
				get_viewport().get_texture().get_image().save_png("res://shots/sweep_base_%s.png" % shot[0])
			elif _baseline.has(shot[0]):
				diff = _diff(img, _baseline[shot[0]])
			if shot[0] == "buried" or (f & 4):
				get_viewport().get_texture().get_image().save_png("res://shots/sweep_%s_%s.png" % [config_name(f), shot[0]])
			if "--steps-pictures" in OS.get_cmdline_user_args():
				scene.renderer.set_debug_view(1)
				for i in 6:
					await get_tree().process_frame
				get_viewport().get_texture().get_image().save_png("res://shots/sweep_steps_%s_%s.png" % [config_name(f), shot[0]])
				scene.renderer.set_debug_view(0)
			var m: float = _mean(march)
			if shot[0] != "buried":
				total += m
			var hit: float = 100.0 * r2.hits / maxf(1, r2.rays)
			lines.append("%s,%s,%.3f,%.3f,%.1f,%.1f,%d,%.0f,%.2f" % [config_name(f), shot[0], m, march.max(), steps, gmax, smax, hit, diff])
			print("[sweep] %-10s %-9s march %.2f ms (max %.2f)  steps avg %.1f  tile-max avg %.1f  max %d  hits %.0f%%  diff %.2f%%" % [config_name(f), shot[0], m, march.max(), steps, gmax, smax, hit, diff])
		summary[config_name(f)] = total / (shots.size() - 1)
	var t_end := Time.get_time_string_from_system()
	print("[sweep] mean march over the five bench shots:")
	for k in summary:
		print("[sweep]   %-10s %.2f ms" % [k, summary[k]])
	print("[sweep] end %s  (heat: python tools/heat_sum.py %s %s in brickcity)" % [t_end, t_start.substr(0, 5), t_end.substr(0, 5)])
	var file := FileAccess.open("res://shots/sweep_%s.csv" % Time.get_datetime_string_from_system().replace(":", "-"), FileAccess.WRITE)
	if file:
		for l in lines:
			file.store_line(l)
	get_tree().quit(0)


func _diff(a: Image, b: Image) -> float:
	var s := 0.0
	for y in a.get_height():
		for x in a.get_width():
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			s += (absf(p.r - q.r) + absf(p.g - q.g) + absf(p.b - q.b)) / 3.0
	return 100.0 * s / (a.get_width() * a.get_height())


func _mean(a: Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / maxf(1, a.size())
