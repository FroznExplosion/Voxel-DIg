extends Node

## The Phase 2 editing gate (SystemDesign.md 12): "100k voxels edited in one frame with no frame over
## 20 ms". After the rings are built the camera drifts 12 m above the ground at 5 m/s and every frame
## makes one op of ~100k voxels (a sphere of radius 1.45 m) at the ground ahead: digs, then places,
## alternating each second. Records frame time, the op's main-thread ms, the rings' update ms and
## the GPU generation ms (rings 1+ regenerate the sectors an op touches). Settings defaults, never
## saved; timing with the editor closed, heat after (CLAUDE.md).
##     godot --path . res://scenes/rings.tscn -- --edit [--no-vsync] [--cpu-gen]   (worktree with override.cfg)

const SPEED := 5.0
const PASS_S := 10.0
const RADIUS := 1.45  ## 29 voxels: 4/3 pi 29^3 = 102k voxels

var scene: RingScene


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	scene.renderer.set_gather_stats(true)
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	while scene.loading:
		await get_tree().process_frame
	var w := scene.world
	var pos := Vector3(0, w.terrain_height(0, 0) + 12.0, 0)
	scene.camera.look_from(pos, pos + Vector3(10, -12, 0))
	for i in 60:
		await get_tree().process_frame
	# The tool's own path once (aim through ring 0, dig, place, reload the log as F9 does).
	var tool: EditTool = scene.edit_tool
	var aim := tool.target()
	var dug := tool.act(0)
	var placed := tool.act(1)
	var n_before := w.get_edit_count()
	scene.load_edits(w.save_edits())
	w = scene.world
	while scene.loading:
		await get_tree().process_frame
	print("[edit] tool: target %s, dig %.2f ms, place %.2f ms; reload kept %d of %d ops" % [
			aim.get("position", "none"), dug, placed, w.get_edit_count(), n_before])
	pos = Vector3(0, w.terrain_height(0, 0) + 12.0, 0)
	scene.camera.look_from(pos, pos + Vector3(10, -12, 0))
	var t_start := Time.get_time_string_from_system()
	var dt := []
	var edit_ms := []
	var upd := []
	var gen := []
	var gpu := []
	var voxels := 0
	var ops0 := w.get_edit_count()
	var rock := VoxelRings.make_value(Color(0.52, 0.5, 0.47), 3)
	var prev := Time.get_ticks_usec()
	var elapsed := 0.0
	while elapsed < PASS_S:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var d := (now - prev) / 1e6
		prev = now
		elapsed += d
		pos.x += SPEED * d
		pos.y = w.terrain_height(pos.x, pos.z) + 12.0
		scene.camera.look_from(pos, pos + Vector3(10, -12, 0))
		dt.append(d * 1000.0)
		var target := Vector3(pos.x + 10.0, 0.0, pos.z)
		target.y = w.terrain_height(target.x, target.z) + (0.0 if int(elapsed) % 2 == 0 else 1.0)
		var mode := 0 if int(elapsed) % 2 == 0 else 1
		edit_ms.append(w.edit_sphere(target, RADIUS, mode, rock))
		voxels += 102000
		var s: Dictionary = w.get_frame_stats()
		upd.append(s.last_update_ms)
		var r: Dictionary = scene.renderer.get_stats()
		gen.append(r.gen_gpu_ms)
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(vp))
	var t_end := Time.get_time_string_from_system()
	get_viewport().get_texture().get_image().save_png("res://shots/edit_end.png")
	var over := [0, 0]
	for v in dt:
		over[0] += 1 if v > 20.0 else 0
		over[1] += 1 if v > 33.4 else 0
	var sorted_dt := dt.duplicate()
	sorted_dt.sort()
	print("[edit] %d frames, one ~100k-voxel op each (%d ops, %.1f M voxels): frame mean %.2f ms, p99 %.2f, max %.2f; over 20 ms %d, over 33 ms %d" % [
			dt.size(), w.get_edit_count() - ops0, voxels / 1e6, _mean(dt), sorted_dt[int(0.99 * (dt.size() - 1))], dt.max(), over[0], over[1]])
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		var vblanks := roundi(elapsed * 60.0)
		print("[edit] vsync: %d frames in %d vblanks: %d dropped (%.1f fps)" % [dt.size(), vblanks, maxi(0, vblanks - dt.size()), dt.size() / elapsed])
	print("[edit] op on the main thread %.2f ms mean, max %.2f; rings update %.2f ms mean, max %.2f; GPU generation %.2f ms mean, max %.2f; GPU frame %.2f ms mean, max %.2f" % [
			_mean(edit_ms), edit_ms.max(), _mean(upd), upd.max(), _mean(gen), gen.max(), _mean(gpu), gpu.max()])
	print("[edit] generation %s; start %s end %s (heat: python tools/heat_sum.py %s %s in brickcity)" % [
			"rings 1+ on the GPU" if w.gpu_from_ring > 0 else "all rings on the CPU", t_start, t_end, t_start.substr(0, 5), t_end.substr(0, 5)])
	get_tree().quit(0)


func _mean(a: Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / maxf(1, a.size())
