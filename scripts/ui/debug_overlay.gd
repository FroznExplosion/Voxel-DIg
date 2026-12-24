class_name DebugOverlay
extends CanvasLayer

## The F1 overlay (Handoff-Phase0.md 4.5): fps, GPU frame ms, primary-march ms, average and max
## steps per ray, voxel memory. While it is shown the renderer gathers step statistics (a small
## async copy, never a wait). F2 cycles the debug view, F3 the upscaler, F4 the step cap, F5 the far
## LOD, F6 the fog, F7 terrain generation (CPU / GPU; the ring scene rebuilds its rings), F10 ring-1
## caves (off / near the surface; rebuilds): in memory only, never saved.

var scene: Node  ## the VoxelScene
var _label: Label
var _accum := 0.0


func _ready() -> void:
	layer = 100
	_label = Label.new()
	_label.position = Vector2(8, 8)
	_label.add_theme_font_size_override("font_size", 14)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 4)
	add_child(_label)
	visible = false
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_F1:
			visible = not visible
			scene.renderer.set_gather_stats(visible or scene.measuring)
		KEY_F2:
			_cycle(&"debug_view")
		KEY_F3:
			_cycle(&"upscaler")
		KEY_F5:
			_cycle(&"far_lod")
		KEY_F6:
			_cycle(&"fog")
		KEY_F7:
			_cycle(&"terrain_gen")
		KEY_F10:
			_cycle(&"ring1_caves")
		KEY_F4:
			var caps := [64, 128, 256, 512, 1024]
			var i := caps.find(Settings.get_value(&"step_cap"))
			Settings.set_value(&"step_cap", caps[(i + 1) % caps.size()])


func _cycle(id: StringName) -> void:
	for def in Settings.all_defs():
		if def["id"] == id:
			Settings.set_value(id, (int(Settings.get_value(id)) + 1) % (def["options"] as Array).size())


func _process(delta: float) -> void:
	if not visible:
		return
	_accum += delta
	if _accum < 0.25:
		return
	_accum = 0.0
	_label.text = text()


## What went wrong with loose pieces since the world was made ("" when nothing did): each is counted once.
## Too big or cut past the count: they hang in the air. No room in the edit log: they wait for a
## compaction. Unseen: solid, but the objects pass has no room for them. Landed whole: no room for their fragments
## (Docs/BreakPlan.md). Lost: their voxels are gone.
static func piece_trouble(world: VoxelRings, physics: VoxelPhysics, renderer: VoxelRenderer) -> String:
	var i: Dictionary = world.get_island_stats()
	var b: Dictionary = physics.get_body_stats()
	var r: Dictionary = renderer.get_stats()
	var out := PackedStringArray()
	if int(i.get("refused_size", 0)) > 0:
		out.append("%d too big to fall (largest %.2f M voxels, limit %.2f M)" % [i.refused_size, int(i.refused_size_voxels_max) / 1e6, int(i.max_voxels) / 1e6])
	if int(i.get("refused_count", 0)) > 0:
		out.append("%d cuts into more than %d pieces" % [i.refused_count, i.max_islands])
	if int(i.get("refused_room", 0)) > 0:
		out.append("%d with no room in the edit log (%d waiting, %d never fit)" % [i.refused_room, i.refused_room_waiting, i.refused_room_never])
	if int(i.get("refused_pool", 0)) > 0:
		out.append("%d with no room to be drawn (%d waiting, %d never fit)" % [i.refused_pool, i.refused_pool_waiting, i.refused_pool_never])
	if int(b.get("refused_write", 0)) > 0:
		out.append("%d could not settle at once (%d waiting)" % [b.refused_write, b.refused_write_waiting])
	if int(r.get("objects_unseen_total", 0)) > 0:
		out.append("%d not drawn (%d now)" % [r.objects_unseen_total, r.objects_unseen])
	if int(b.get("full_steps", 0)) > 0:
		out.append("%d physics steps with no room for all contacts" % b.full_steps)
	var unbroken := int(b.get("unbroken_room", 0)) + int(b.get("unbroken_pool", 0))
	if unbroken > 0:
		out.append("%d landed hard but whole (%d past the bodies there may be, %d with no room to be drawn)" % [unbroken, b.unbroken_room, b.unbroken_pool])
	if int(b.get("lost_total", 0)) > 0:
		out.append("%d LOST (%d voxels)" % [b.lost_total, b.lost_voxels])
	return "" if out.is_empty() else "PIECES REFUSED: " + ", ".join(out)


func text() -> String:
	var vp := get_viewport().get_viewport_rid()
	var r: Dictionary = scene.renderer.get_stats()
	var w: Dictionary = scene.world.get_stats()
	var view_names: Array = Settings.DEFS[5]["options"]
	var up_names: Array = Settings.DEFS[1]["options"]
	var lines := [
		"%d fps (vsync %s, limit %s)   frame cpu %.2f ms (render setup; workers not counted)   gpu %.2f ms" % [Engine.get_frames_per_second(),
				["on", "off", "adaptive"][int(Settings.get_value(&"vsync"))], Settings.DEFS.filter(func(d): return d["id"] == &"max_fps")[0]["options"][int(Settings.get_value(&"max_fps"))],
				RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu(),
				RenderingServer.viewport_get_measured_render_time_gpu(vp)],
		"primary march %.2f ms   sun shadows %.2f ms   sky rays %.2f ms   ambient shade %.2f ms   lamp %.2f ms   composite %.2f ms   callback cpu %.3f ms" % [r.march_gpu_ms, r.shadow_gpu_ms, r.sky_gpu_ms, r.ambient_gpu_ms, r.lamp_gpu_ms, r.composite_gpu_ms, r.callback_cpu_ms],
		"steps per ray: avg %.1f  max %d  (cap %d)   hits %.0f%%" % [r.steps_avg, r.steps_max, Settings.get_value(&"step_cap"),
				100.0 * r.hits / max(1, r.rays)],
		"voxel memory: GPU data %.0f MB (pools %.0f MB)   CPU %.0f MB   %.0f B/surface leaf" % [
				w.get("packed_bytes", 0) / 1e6, w.get("gpu_pool_bytes", 0) / 1e6, w.get("heap_bytes", 0) / 1e6, w.get("bytes_per_surface_leaf", 0.0)],
		"uploads: %d dirty sectors, %.1f KB last frame" % [w.get("dirty_sectors", 0), r.upload_bytes / 1024.0],
		"internal %s  scale %.2f  %s   view %s   far LOD %s   [F2 view  F3 upscaler  F4 step cap  F5 far LOD  F6 fog]" % [r.internal_size,
				Settings.get_value(&"render_scale"), up_names[Settings.get_value(&"upscaler")], view_names[Settings.get_value(&"debug_view")],
				"on" if Settings.get_value(&"far_lod") == 1 else "off"],
		"camera %s" % [scene.camera.global_position.snapped(Vector3(0.1, 0.1, 0.1))],
	]
	if w.has("rings"):
		var fs: Dictionary = scene.world.get_frame_stats()
		w.merge(fs, true)
		lines.append("rings: %d of %d ready, %d jobs, %d builds waiting, %d moves, update %.2f ms (commits %.2f ms, %d sectors)" % [
				w.rings_ready, w.rings, w.jobs_pending, w.builds_waiting, w.moves, w.last_update_ms, w.last_commit_ms, w.last_committed])
		if w.get("gpu_from_ring", 0) > 0:
			lines.append("terrain generation: GPU (rings %d+) %d sectors this frame (budget %d, last %.2f ms), %.2f ms GPU; pages free: brick %d, leaf %d, payload %d; overflows %d   [F7]" % [
					w.gpu_from_ring, r.gen_sectors, w.gpu_sector_budget, w.gpu_last_gen_ms, r.gen_gpu_ms, r.gen_brick_pages_free,
					r.gen_leaf_pages_free, r.gen_payload_pages_free, r.gen_overflow_bricks + r.gen_overflow_sectors])
		else:
			lines.append("terrain generation: CPU (all rings)   [F7]")
		lines.append("ring-1 caves: %s   [F10]" % ("near the surface" if scene.world.ring1_caves else "off"))
		var sim: Dictionary = scene.world.get_sim_stats()
		if not sim.is_empty():
			lines.append("simulation region: %.0f m, %d of %d sectors held, %d building, %.0f MB" % [sim.metres, sim.held,
					sim.sectors.x * sim.sectors.y * sim.sectors.z, sim.building, int(sim.heap_bytes) / 1e6])
		var cst: Dictionary = scene.world.get_compaction_stats()
		lines.append("edit log: %d live ops (of %d), %d compactions%s" % [cst.live_ops, cst.ops, cst.done,
				(", Delta %.1f MB" % (int(cst.delta_uints) * 4 / 1e6)) if int(cst.delta_uints) > 0 else ""])
		if "physics" in scene and scene.physics != null:
			var bs: Dictionary = scene.physics.get_body_stats()
			var trouble := piece_trouble(scene.world, scene.physics, scene.renderer)
			lines.append("loose pieces: %d (%d awake), step %.2f ms, %d settled%s" % [bs.get("bodies", 0), bs.get("awake", 0),
					bs.get("step_ms_last", 0.0), bs.get("settled_total", 0), "; none refused or lost" if trouble == "" else "; " + trouble])
	if "water" in scene and scene.water != null:
		var ws: Dictionary = scene.water.get_stats()
		if not ws.busy:
			var r2: Dictionary = scene.renderer.get_stats() if "renderer" in scene else {}
			lines.append("water: %d columns (%d fed; %d sea fills), %d active, tick %.2f ms, %.0f units held, %d dried; frame %.3f ms; GPU %.2f ms, %d tiles; sea level %.0f m; bucket %.2f m^3%s   [B bucket, N spring, F water]" % [
					ws.wet_columns, ws.fed_columns, ws.sea_filled, ws.active, ws.tick_ms_last, ws.units_finite, ws.units_dried,
					ws.frame_ms_last, r2.get("water_gpu_ms", 0.0), r2.get("water_slots", 0),
					scene.water.get_sea_level(),
					(scene.edit_tool.bucket_units * scene.water.get_unit_m3()) if "edit_tool" in scene and scene.edit_tool != null else 0.0,
					("; swimming (%.0f%% under)" % (scene.physics.get_player_submerged() * 100.0)) if "physics" in scene and scene.physics != null and scene.physics.get_player_submerged() > 0.05 else ""])
	if "edit_tool" in scene and scene.edit_tool != null:
		lines.append(scene.edit_tool.status())
	if "player" in scene and scene.player != null:
		var pl: PlayerController = scene.player
		var ps: Dictionary = scene.physics.get_frame_stats()
		var v: Vector3 = scene.physics.get_player_velocity()
		lines.append("player: %s%s  %.1f m/s  %s   step %.3f ms   collision %d sectors (%d bodies, %d boxes, %d building) %.2f ms   [V no-clip]" % [
				"walking" if pl.walking else "no-clip", "  (waiting for collision)" if pl.is_waiting() else "",
				Vector2(v.x, v.z).length(), "on ground" if scene.physics.is_player_on_ground() else "in air",
				ps.player_step_ms, ps.sectors, ps.bodies, ps.boxes_live, ps.building, ps.update_ms_last])
	return "\n".join(lines)
