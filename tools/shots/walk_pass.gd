extends Node

## The player walking (Handoff-Phase2.md priority 1), with what it costs. After the rings are built:
## the player runs at 9 m/s for WALK_S seconds, turning 90 degrees every 5 s and jumping every 2 s,
## while the terrain collision follows it. Records frame time, the player's step ms, the collision
## upkeep on the main thread (snapshots, body adds), builds on workers, and whether the player ever
## waited for collision or went under the ground. Settings defaults, never saved. Timing: editor
## closed, nothing else running, heat after (CLAUDE.md).
##     godot --path . res://scenes/rings.tscn -- --walk [--no-vsync]   (worktree with override.cfg)

const WALK_S := 20.0
const SPEED := 9.0

var scene: RingScene


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	scene.measuring = true
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var pl := scene.player
	var ph := scene.physics
	pl.driven = true
	while scene.loading or pl.is_waiting():
		await get_tree().process_frame
	print("[walk] rings ready after %.0f ms; player at %s" % [scene.load_ms, ph.get_player_position()])
	for i in 30:
		await get_tree().process_frame
	var t_start := Time.get_time_string_from_system()
	var dt := []
	var step_ms := []
	var upd_ms := []
	var rings_ms := []
	var waits := 0
	var worst_under := INF
	var start := ph.get_player_position()
	var path := 0.0
	var last := start
	var built0: int = ph.get_frame_stats().built_total
	var build_ms0: float = ph.get_frame_stats().build_ms_total
	var prev := Time.get_ticks_usec()
	var elapsed := 0.0
	var dirs := [Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(0, 0, -1)]
	while elapsed < WALK_S:
		var d: Vector3 = dirs[int(elapsed / 5.0) % 4]
		pl.drive_wish = d * SPEED
		pl.drive_jump = fmod(elapsed, 2.0) < 0.1
		scene.camera.look_at(scene.camera.global_position + d * 10.0 + Vector3(0, -2, 0), Vector3.UP)
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var f := (now - prev) / 1e6
		prev = now
		elapsed += f
		dt.append(f * 1000.0)
		var s: Dictionary = ph.get_frame_stats()
		step_ms.append(s.player_step_ms)
		upd_ms.append(s.update_ms_last)
		rings_ms.append(scene.world.get_frame_stats().last_update_ms)
		if pl.is_waiting():
			waits += 1
		var p := ph.get_player_position()
		path += Vector2(p.x - last.x, p.z - last.z).length()
		last = p
		worst_under = minf(worst_under, p.y - scene.world.terrain_height(p.x, p.z))
	var t_end := Time.get_time_string_from_system()
	get_viewport().get_texture().get_image().save_png("res://shots/walk_end.png")
	var s: Dictionary = ph.get_frame_stats()
	var builds: int = s.built_total - built0
	var over := [0, 0]
	for v in dt:
		over[0] += 1 if v > 17.5 else 0
		over[1] += 1 if v > 20.0 else 0
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		var vblanks := roundi(elapsed * 60.0)
		print("[walk] vsync: %d frames in %d vblanks: %d dropped" % [dt.size(), vblanks, maxi(0, vblanks - dt.size())])
	print("[walk] %.1f s, %d frames: frame mean %.2f ms, max %.2f, p99 %.2f; over 17.5 ms %d, over 20 ms %d" % [
			elapsed, dt.size(), _mean(dt), dt.max(), _pct(dt, 0.99), over[0], over[1]])
	print("[walk] path %.0f m (%.1f m/s); frames waiting for collision %d; lowest feet - ground under the centre %.2f m" % [
			path, path / elapsed, waits, worst_under])
	print("[walk] player step mean %.3f ms max %.3f; collision upkeep (main) mean %.3f ms max %.3f; rings update mean %.2f ms max %.2f" % [
			_mean(step_ms), step_ms.max(), _mean(upd_ms), upd_ms.max(), _mean(rings_ms), rings_ms.max()])
	print("[walk] collision builds %d (%.2f ms each on a worker, %.0f boxes mean); now %d sectors, %d bodies, %d boxes" % [
			builds, (s.build_ms_total - build_ms0) / maxi(1, builds), float(s.boxes_total) / maxi(1, s.built_total), s.sectors, s.bodies, s.boxes_live])
	print("[walk] start %s end %s (heat: python tools/heat_sum.py %s %s in brickcity)" % [t_start, t_end, t_start.substr(0, 5), t_end.substr(0, 5)])
	get_tree().quit(0)


func _mean(a: Array) -> float:
	var t := 0.0
	for v in a:
		t += v
	return t / maxf(1, a.size())


func _pct(a: Array, p: float) -> float:
	var b := a.duplicate()
	b.sort()
	return b[mini(b.size() - 1, int(p * b.size()))]
