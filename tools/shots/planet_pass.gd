extends Node

## The planet seen (Docs/PlanetPlan.md): pictures from orbit down to the ground, each with the planet
## pass's GPU time (mean of 60 frames) and the frame time. shots/planet_<name>.png.
##     godot --path . res://scenes/planet.tscn -- --planet-shots --no-vsync   (worktree with override.cfg)

var scene: PlanetScene


func _ready() -> void:
	_run.call_deferred()


## A direction whose ground is over the sea by `lo`..`hi` metres (searched on a spiral).
func _find(lo: float, hi: float) -> Vector3:
	var r := scene.planet.get_radius()
	for i in 4000:
		var y := 1.0 - (float(i) + 0.5) / 2000.0
		if y < -1.0:
			break
		var rr := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := float(i) * 2.39996323
		var d := Vector3(cos(phi) * rr, y, sin(phi) * rr)
		var h := scene.planet.surface_radius(d) - r
		if h >= lo and h <= hi and d.dot(scene.SUN_DIR.normalized()) > 0.35:
			return d
	return Vector3.UP


func _shot(name: String, pos: Vector3, target: Vector3) -> void:
	scene.camera.scripted = true
	scene.camera.look_from(pos, target)
	var t_wait := Time.get_ticks_msec()
	for i in 5:
		await get_tree().process_frame
	while not scene.is_settled() and Time.get_ticks_msec() - t_wait < 30000:
		await get_tree().process_frame
	var settle_ms := Time.get_ticks_msec() - t_wait
	for i in 30:
		await get_tree().process_frame
	var gpu := 0.0
	var march := 0.0
	var t0 := Time.get_ticks_usec()
	for i in 60:
		await get_tree().process_frame
		var st: Dictionary = scene.renderer.get_stats()
		gpu += float(st.get("planet_gpu_ms", 0.0))
		march += float(st.get("march_gpu_ms", 0.0))
	var frame_ms := float(Time.get_ticks_usec() - t0) / 60000.0
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	get_viewport().get_texture().get_image().save_png("res://shots/planet_%s.png" % name)
	print("[planet] %-10s %6.0f m over the ground: march %.3f ms, planet pass %.3f ms GPU, frame %.2f ms; rings on face %d settled in %d ms  (shots/planet_%s.png)" % [
			name, scene.camera.altitude, march / 60.0, gpu / 60.0, frame_ms, scene.home_face, settle_ms, name])


func _run() -> void:
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var r := scene.planet.get_radius()
	var sun := scene.SUN_DIR.normalized()
	var land := _find(40.0, 120.0)
	var coast := _find(1.0, 6.0)
	var up_land := land
	var east := up_land.cross(Vector3.UP if absf(up_land.y) < 0.9 else Vector3.RIGHT).normalized()
	var ground := scene.planet.surface_radius(land)
	print("[planet] land at %.0f m over the sea, coast at %.1f m" % [ground - r, scene.planet.surface_radius(coast) - r])
	await _shot("orbit", (sun + Vector3(-0.9, 0.3, 0.2)).normalized() * 7000.0, Vector3.ZERO)
	await _shot("terminator", sun.cross(Vector3.UP).normalized().rotated(Vector3.UP, 0.3) * 6000.0, Vector3.ZERO)
	await _shot("high", land * (ground + 1500.0), land * ground + east * 2500.0)
	await _shot("low", land * (ground + 150.0), land * (ground - 40.0) + east * 1500.0)
	await _shot("ground", land * (ground + 2.0), land * (ground + 1.0) + east * 400.0)
	var cg := maxf(scene.planet.surface_radius(coast), r)
	var ce := coast.cross(Vector3.UP if absf(coast.y) < 0.9 else Vector3.RIGHT).normalized()
	await _shot("coast", coast * (cg + 30.0), coast * (r - 30.0) + ce * 400.0)
	get_tree().quit(0)
