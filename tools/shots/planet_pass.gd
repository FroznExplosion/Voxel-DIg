extends Node

## The planet seen (Docs/PlanetPlan.md): pictures from orbit down to the ground, each with the planet
## pass's GPU time (mean of 60 frames) and the frame time. shots/planet_<name>.png. Then walking and
## digging (step 4), checked: the walker stands on the ground, walks 5 s over it without falling in or
## floating, and a dig in front of it lowers the ground there. Then the seams (section 8): flown and
## walked over an edge, the next face's rings swap in with no frame lacking them; T reaches all 20.
##     godot --path . res://scenes/planet.tscn -- --planet-shots --no-vsync   (worktree with override.cfg)
## Not of them, for it takes two runs with one file, one after the other (section 20): `--part=save --save=FILE` changes
## the planet and ends (`--die`: killed instead, after a save; `--waiting`: with a piece cut loose that the renderer has no
## room for yet), `--part=load --save=FILE` finds it all there.
## `--no-ring1-caves`: `cross` without ring 1's caves (what they cost).
## `--part=shots|walk|cross|seams|build|far|map|caves|fall|bodies|big|water|spring|flow|edge|turning|lights|maps|crowd|cavern|ore|air|glass|items` runs one part (they do not depend on each other: several can
## run at once; the pictures' timings then mean nothing).

var scene: PlanetScene


func _ready() -> void:
	_run.call_deferred()


## A direction whose ground is over the sea by `lo`..`hi` metres (searched on a spiral), and, with
## `flat`, no more than 1.5 m higher or lower 10 m away in any of eight directions.
func _find(lo: float, hi: float, flat := false) -> Vector3:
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
			if flat:
				var t1 := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
				var t2 := d.cross(t1)
				var ok := true
				for k in 8:
					var a := float(k) * TAU / 8.0
					var e := (d * r + (t1 * cos(a) + t2 * sin(a)) * 10.0).normalized()
					if absf(scene.planet.surface_radius(e) - r - h) > 1.5:
						ok = false
						break
				if not ok:
					continue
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
	# Steps per ray, after the timing (gathering them costs a little).
	scene.renderer.set_gather_stats(true)
	await _frames(6)
	var ss: Dictionary = scene.renderer.get_stats()
	scene.renderer.set_gather_stats(false)
	print("[planet] %-10s steps a ray %.1f (max %d, slowest ray of a group %.1f), hits %.0f%%" % [name, float(ss.steps_avg), int(ss.steps_max),
			float(ss.group_max_avg), 100.0 * float(ss.hits) / maxf(1.0, float(ss.rays))])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	get_viewport().get_texture().get_image().save_png("res://shots/planet_%s.png" % name)
	print("[planet] %-10s %6.0f m over the ground: march %.3f ms, planet pass %.3f ms GPU, frame %.2f ms; grid centre %.0f m away, rings settled in %d ms  (shots/planet_%s.png)" % [
			name, scene.camera.altitude, march / 60.0, gpu / 60.0, frame_ms, scene._arc_m(scene.camera.global_position.normalized(), scene.chart_centre), settle_ms, name])


func _run() -> void:
	if "--no-vsync" in OS.get_cmdline_user_args():
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	_air(0.0, 0.0)  # clouds drift: two pictures of one view would differ
	var part := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--part="):
			part = a.trim_prefix("--part=")
	if part == "" or part == "shots":
		await _pictures()
	if "--shots-only" in OS.get_cmdline_user_args():
		get_tree().quit(0)
		return
	if part == "" or part == "walk":
		var flat := Vector3.ZERO
		for lo: float in [15.0, 22.0, 30.0, 40.0, 50.0]:  # no cave's mouth on the way
			flat = _find(lo, 120.0, true)
			if await _whole(flat, flat.cross(Vector3.UP if absf(flat.y) < 0.9 else Vector3.RIGHT).normalized()):
				break
		await _walk(flat, flat.cross(Vector3.UP if absf(flat.y) < 0.9 else Vector3.RIGHT).normalized())
		scene.set_walking(false)
	if "--no-ring1-caves" in OS.get_cmdline_user_args():
		scene.ring1_caves = false
	if part == "" or part == "cross":
		await _cross()
		await _walk_across()
	if part == "" or part == "seams":
		await _seam_jump()
	if part == "" or part == "build":
		await _exact_build()
	if part == "" or part == "keep":
		await _kept()
	if part == "" or part == "far":
		await _far_edits()
	if part == "" or part == "map":
		await _map_edits()
	if part == "" or part == "caves":
		await _caves()
	if part == "" or part == "fall":
		await _fall()
	if part == "" or part == "bodies":
		await _bodies()
	if part == "" or part == "big":
		await _big()
	if part == "" or part == "water":
		await _water()
	if part == "" or part == "spring":
		await _spring()
	if part == "" or part == "flow":
		await _flow_look()
	if part == "" or part == "turning":
		await _turning()
	if part == "" or part == "lights":
		await _lights()
	if part == "" or part == "maps":
		await _light_maps()
	if part == "" or part == "crowd":
		await _light_crowd()
	if part == "" or part == "cavern":
		await _cavern()
	if part == "" or part == "edge":
		await _edge()
	if part == "" or part == "air":
		await _air_look()
	if part == "" or part == "glass":
		await _glass()
	if part == "" or part == "shafts":
		await _shafts()
	if part == "" or part == "loose":
		await _loose_glass()
	if part == "" or part == "ore":
		await _ore()
	if part == "" or part == "items":
		await _items()
	if part == "body":
		await _body()
	if part.begins_with("seen_") or part.begins_with("space"):
		await call("_" + part)
	if part in ["rock_cut", "cave_light", "cave_grain", "lamp_back", "lamp_stale", "shaft_still", "low_end", "eclipse_go"]:
		await call("_" + part)
	if part == "travel":
		if await _travel():
			return  # the scene starts again
	if part == "save":
		await _save_part()
	if part == "load":
		await _load_part()
		if not get_tree().root.has_meta(&"new_planet"):
			return  # the scene starts again
	print("[planet] %d checks, %d failed" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _air(clouds: float, fog: float, turn := -1.0, shafts := false) -> void:
	for r in scene.renderers:
		r.set_clouds(clouds)
		r.set_ground_fog(fog)
		r.set_cloud_turn(turn)
		r.set_light_shafts(shafts)


func _pictures() -> void:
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


var _checks := 0
var _failed := 0
var _missed := 0  ## bricks that did not fit their GPU pool, seen in _caves


func check(what: String, ok: bool, detail: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
	print("[planet] %2d %s  %s  (%s)" % [_checks, "ok  " if ok else "FAIL", what, detail])


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


## No cave opens in the 30 m from `land` on.
func _whole(land: Vector3, east: Vector3) -> bool:
	scene.camera.scripted = true
	scene.camera.look_from(land * (scene.planet.surface_radius(land) + 1.6), land * scene.planet.surface_radius(land) + east * 20.0)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	for m in 32:
		var q := (land * scene.planet.surface_radius(land) + east * (m - 1.0)).normalized()
		var h: Dictionary = scene.world.raycast(q * (scene.planet.surface_radius(q) + 3.0), -q, 6.0)
		if h.is_empty() or absf(h.position.length() - scene.planet.surface_radius(q)) > 0.5:
			return false
	return true


func _walk(land: Vector3, east: Vector3) -> void:
	var cam := scene.camera
	var ground := scene.planet.surface_radius(land)
	cam.scripted = true
	cam.look_from(land * (ground + 1.6), land * ground + east * 20.0)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	scene.set_walking(true)
	await get_tree().create_timer(1.5).timeout
	var w := scene.walker
	var surf := scene.planet.surface_radius(w.feet.normalized())
	var stand := w.feet.length() - surf
	check("the walker stands on the ground", not w.waiting and w.grounded and absf(stand) < 0.2,
			"feet %.3f m over the generated ground, grounded %s, waiting %s" % [stand, w.grounded, w.waiting])
	var start := w.feet
	w.scripted_wish = east
	var worst := 0.0
	var t_end := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		var s := scene.planet.surface_radius(w.feet.normalized())
		worst = maxf(worst, absf(w.feet.length() - s))
	w.scripted_wish = Vector3.ZERO
	var walked := start.distance_to(w.feet)
	await _shot_here("walk")
	check("it walks over the ground (5 s) without falling in or floating", walked > 12.0 and worst < 0.7,
			"%.1f m walked, worst %.2f m off the generated ground; frames waiting %d, blocked %d, climbed %d" % [walked, worst, w.frames_waiting, w.frames_blocked, w.frames_stepped])
	# Dig in front: the ground there goes down.
	var up := w.feet.normalized()
	var ahead := w.feet + (east - up * east.dot(up)).normalized() * 2.5 - up * 0.5
	cam.look_from(cam.global_position, ahead)
	await _frames(3)
	var before: Dictionary = scene.world.raycast(cam.global_position, -cam.global_transform.basis.z, 10.0)
	for i in 4:
		scene.tool.use(true)
		await _frames(4)
	await _frames(10)
	var after: Dictionary = scene.world.raycast(cam.global_position, -cam.global_transform.basis.z, 10.0)
	var d0 := cam.global_position.distance_to(before.position) if not before.is_empty() else -1.0
	var d1 := cam.global_position.distance_to(after.position) if not after.is_empty() else -1.0
	await _shot_here("dug")
	check("a dig in front lowers the ground there", d0 > 0.0 and d1 > d0 + 0.3,
			"the view met the ground %.2f m away, after digging %.2f m" % [d0, d1])
	# The rings built anew (as after a jump or on a new home face): the hole is still there.
	scene._build_rings(scene.camera.global_position + Vector3(3, 0, 0))  # another chart: re-voxelised
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	await _frames(10)
	var again: Dictionary = scene.world.raycast(cam.global_position, -cam.global_transform.basis.z, 10.0)
	var d2 := cam.global_position.distance_to(again.position) if not again.is_empty() else -1.0
	check("the hole survives the rings being built anew", absf(d2 - d1) < (0.1 if PlanetBodies.theme == PlanetBodies.HOME else 0.2),
			"%.2f m before, %.2f m after (%d edits played in)" % [d1, d2, scene.edits.get_count()])


## Low over the ground (3 m) at 60 m/s for 900 m: into the next area (its rings built out of sight and
## swapped in), every frame drawing complete rings.
func _cross() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.go_to_seam(0)
	var start := cam.global_position
	var across: Vector3 = scene.seams[0][1]
	var fwd := (across - start.normalized() * across.dot(start.normalized())).normalized()
	await _frames(5)
	var t_wait := Time.get_ticks_msec()
	while not scene.is_settled() and Time.get_ticks_msec() - t_wait < 20000:
		await get_tree().process_frame
	var switches := scene.recentres
	var rebuilds := scene.recentre_rebuilds
	var gap := 0  # frames a ring is not drawn around the camera (a full ring left behind it is no use)
	var lack := {}  # ... of them, by ring
	var lack_at := []
	var partial := 0  # frames a ring is not full: catching up by several layers
	var frames := 0
	var worst_ms := 0.0
	var slow := 0
	var speed := 60.0
	var travelled := 0.0
	var last := Time.get_ticks_usec()
	while travelled < 900.0:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var dt := float(now - last) / 1e6
		last = now
		frames += 1
		if frames > 3:
			worst_ms = maxf(worst_ms, dt * 1000.0)
			slow += 1 if dt > 0.025 else 0
			if dt > 0.015:
				var st: Dictionary = scene.renderer.get_stats()
				print("[planet]    %.1f ms at %.0f m: next area %s, %d switches; march %.1f, planet pass %.1f, generation %.1f ms GPU, render callback %.1f ms, rings update %s" % [
						dt * 1000.0, travelled, "building" if scene.pending != null else "-", scene.recentres - switches, float(st.get("march_gpu_ms", 0.0)),
						float(st.get("planet_gpu_ms", 0.0)), float(st.get("gen_gpu_ms", 0.0)), float(st.get("callback_cpu_ms", 0.0)), scene.world.get_frame_stats().get("update_ms", "?")])
		travelled += speed * dt
		var p := cam.global_position
		var up := p.normalized()
		fwd = (fwd - up * fwd.dot(up)).normalized()
		var q := (p + fwd * speed * dt).normalized()
		var at := q * (maxf(scene.planet.surface_radius(q), scene.planet.get_radius()) + 3.0)
		cam.look_from(at, at + fwd * 20.0 - q * 2.0)
		var rs: Dictionary = scene.world.get_frame_stats()
		gap += 1 if int(rs.rings_near) < scene.rings_count else 0
		for ring in scene.rings_count:
			if not (int(rs.near_mask) >> ring) & 1:
				lack[ring] = lack.get(ring, 0) + 1
				if lack_at.size() < 24:
					lack_at.append("%d@%.0f" % [ring, travelled])
		partial += 1 if int(rs.rings_ready) < scene.rings_count else 0
	print("[planet]    frames lacking, by ring: %s; ring@metres %s" % [lack, lack_at])
	await _shot_here("crossed")
	check("flying 900 m into the next area, its rings built out of sight, no frame lacking rings around the camera",
			scene.recentres >= switches + 1 and scene.recentre_rebuilds == rebuilds and gap == 0,
			"%d re-centre(s), %d rebuilt not ready; %d of %d frames lacking, %d catching up; worst frame %.1f ms, %d over 25 ms" % [
				scene.recentres - switches, scene.recentre_rebuilds - rebuilds, gap, frames, partial, worst_ms, slow])


## Walking into the next area (over the gentlest of T's cube edges, which are area boundaries; the sea
## floor will do, not swimming; switch_margin_m 0 for it): the walker keeps its ground through the swap.
func _walk_across() -> void:
	var r := scene.planet.get_radius()
	var pick := -1
	var best := INF
	for i in 12:
		var a: Vector3 = scene.seams[i][0]
		var b: Vector3 = scene.seams[i][1]
		var prev := scene.planet.surface_radius(a)
		var worst := 0.0
		for k in range(1, 11):
			var h := scene.planet.surface_radius(a.slerp(b, float(k) / 3.0))  # b is 30 m on: 10 m a step
			worst = maxf(worst, absf(h - prev))
			prev = h
		if worst < best:
			best = worst
			pick = i
	var cam := scene.camera
	cam.scripted = true
	scene.go_to_seam(pick)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	scene.walker.swims = false
	scene.set_walking(true)
	await get_tree().create_timer(1.0).timeout
	var w := scene.walker
	scene.switch_margin_m = 0.0
	var switches := scene.recentres
	var rebuilds := scene.recentre_rebuilds
	var waited := w.frames_waiting
	var target: Vector3 = (scene.seams[pick][0] as Vector3).slerp(scene.seams[pick][1], 5.0)
	var worst := 0.0
	var t_end := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < t_end and scene.recentres == switches:
		w.scripted_wish = target * r - w.feet
		await get_tree().process_frame
		worst = maxf(worst, absf(w.feet.length() - scene.planet.surface_radius(w.feet.normalized())))
	for i in 30:  # on past the swap
		w.scripted_wish = target * r - w.feet
		await get_tree().process_frame
		worst = maxf(worst, absf(w.feet.length() - scene.planet.surface_radius(w.feet.normalized())))
	w.scripted_wish = Vector3.ZERO
	await _shot_here("walked_across")
	scene.set_walking(false)
	w.swims = true
	scene.switch_margin_m = 40.0
	check("walking into the next area: its rings swap in under the walker, which keeps its ground",
			scene.recentres >= switches + 1 and scene.recentre_rebuilds == rebuilds and w.frames_waiting == waited and worst < 0.7,
			"%s: %d re-centre(s), %d rebuilt not ready, %d frames waiting for ground, worst %.2f m off the generated ground" % [
				scene.seams[pick][2], scene.recentres - switches, scene.recentre_rebuilds - rebuilds, w.frames_waiting - waited, worst])


## T: every seam in turn (12 edges, 8 corners): the camera lands over the ground there and the rings
## there settle; at a corner, the ground under the camera is met by a ray.
func _seam_jump() -> void:
	var cam := scene.camera
	var worst := 0
	var missed := 0
	var skew := 0.0
	var sizes := Vector2(INF, 0.0)
	for i in scene.seams.size():
		scene.go_to_seam(i)
		await _frames(3)
		var t0 := Time.get_ticks_msec()
		while not scene.is_settled() and Time.get_ticks_msec() - t0 < 20000:
			await get_tree().process_frame
		worst = maxi(worst, Time.get_ticks_msec() - t0)
		var down: Dictionary = scene.world.raycast(cam.global_position, -cam.global_position.normalized(), 200.0)
		if down.is_empty() and scene.planet.surface_radius(cam.global_position.normalized()) > scene.planet.get_radius():
			missed += 1  # land under the camera, but the voxels do not have it
		# The cells under the camera: square (the grid is centred here since the jump rebuilt it).
		var g: Vector3 = scene.world.world_to_grid(cam.global_position)
		var p0: Vector3 = scene.world.grid_to_world(Vector3(floorf(g.x), floorf(g.y), floorf(g.z)))
		var ea: Vector3 = scene.world.grid_to_world(Vector3(floorf(g.x) + 1.0, floorf(g.y), floorf(g.z))) - p0
		var eb: Vector3 = scene.world.grid_to_world(Vector3(floorf(g.x), floorf(g.y), floorf(g.z) + 1.0)) - p0
		skew = maxf(skew, absf(90.0 - rad_to_deg(ea.angle_to(eb))))
		sizes = Vector2(minf(sizes.x, minf(ea.length(), eb.length())), maxf(sizes.y, maxf(ea.length(), eb.length())))
		if i == 12:
			await _shot_here("corner")
	check("T jumps to every seam, the rings settle there and hold the ground under the camera", missed == 0 and worst < 5000,
			"%d seams, slowest settled in %d ms, %d over land without ground under them" % [scene.seams.size(), worst, missed])
	# On the cube's faces these spots had cells up to 30 degrees off square (60 at the corners); in an
	# area at most ~450 m from its centre (~1.5 degrees).
	check("at the cube's edges and corners the cells under the camera are square", skew < 2.0,
			"worst %.2f degrees off square, cell sides %.1f..%.1f cm" % [skew, sizes.x * 100.0, sizes.y * 100.0])


## The view as the mean of 32 frames (each is jittered, the voxels' grain with it) in blocks of 16 x 16
## pixels: [r, g, b, ...] of 255.
func _picture(eye: Vector3, at: Vector3) -> PackedFloat32Array:
	scene.camera.look_from(eye, at)
	await _frames(5)
	await _wait_settled()
	await _frames(20)
	var sum := PackedFloat32Array()
	for k in 32:
		await get_tree().process_frame
		var img := get_viewport().get_texture().get_image()
		img.convert(Image.FORMAT_RGB8)
		for i in 4:
			img.shrink_x2()
		var px := img.get_data()
		sum.resize(px.size())
		for i in px.size():
			sum[i] += px[i] / 32.0
	return sum


## Share of the blocks that differ by more than 6 of 255 in a channel.
func _blocks_apart(x: PackedFloat32Array, y: PackedFloat32Array) -> float:
	var n := 0
	for i in range(0, x.size(), 3):
		if absf(x[i] - y[i]) > 6.0 or absf(x[i + 1] - y[i + 1]) > 6.0 or absf(x[i + 2] - y[i + 2]) > 6.0:
			n += 1
	return float(n) / (x.size() / 3.0)


## Edits kept per area (section 19): digs and fills 60-150 m off, drawn from the GPU's rings. The area is
## left with its log as it is, then with it compacted (its next rings start with a Delta): the picture on
## coming back is the one before. Controls: the picture without the edits, and again without leaving.
func _kept() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(40.0, 120.0, true)
	var ground := scene.planet.surface_radius(land)
	var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	var eye := land * (ground + 60.0)
	var at := (land * 2000.0 + east * 90.0).normalized()
	at *= scene.planet.surface_radius(at)
	var bare: PackedFloat32Array = await _picture(eye, at)
	var dirt: int = VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)
	for k in 8:
		var d := (land * 2000.0 + east * (50.0 + 12.0 * k) + land.cross(east) * (14.0 * (k % 3 - 1))).normalized()
		scene.edit_sphere(d * scene.planet.surface_radius(d), 7.0, k % 2, dirt)
	var before: PackedFloat32Array = await _picture(eye, at)
	await _shot_here("kept_0")
	var again: PackedFloat32Array = await _picture(eye, at)
	var still := _blocks_apart(before, again)
	var seen := _blocks_apart(before, bare)
	var area0 := scene.area
	var far := (land + east * 0.75).normalized()
	for compacted in [false, true]:
		if compacted:
			scene.world.compact_now()
			await _wait(func(): return int(scene.world.get_compaction_stats().get("done", 0)) > 0, 40000)
			await _shot_here("kept_before")
			var alone := _blocks_apart(before, await _picture(eye, at))
			check("compacting the log does not change the picture", alone <= seen / 20.0, "%.3f%% of it differs" % (alone * 100.0))
		var done := int(scene.world.get_compaction_stats().get("done", 0))
		cam.look_from(far * (scene.planet.surface_radius(far) + 40.0), far * 2000.0 + east * 50.0)
		await _frames(5)
		await _wait_settled()
		var away := scene.area
		var back: PackedFloat32Array = await _picture(eye, at)
		var off := _blocks_apart(before, back)
		await _shot_here("kept_%d" % (2 if compacted else 1))
		check("left%s and come back to, the edits are drawn as before" % (" with the log compacted" if compacted else ""),
				away != area0 and scene.area == area0 and (done > 0) == compacted and seen > 0.02 and off <= seen / 20.0 and still <= seen / 20.0,
				"%.3f%% of the picture differs (%.3f%% without leaving, %.1f%% without the edits); %s" % [off * 100.0, still * 100.0, seen * 100.0, scene.world.get_start_stats()])
	await _shot_here("kept")


## Built, left, back (section 13): fills and a dig near the camera; the rings built in another area
## 1.5 km off; then back at the same place: every one of 225 rays meets the ground at the same point as
## before, to the bit (the same area, the same grid, the same edits mapped the same way).
func _exact_build() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(15.0, 120.0, true)
	var ground := scene.planet.surface_radius(land)
	var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	var eye := land * (ground + 1.6)
	var ahead := land * ground + east * 3.0
	cam.look_from(eye, ahead)
	scene._build_rings(eye)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	var dirt: int = VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)
	var up := land
	var side := up.cross(east).normalized()
	for k in 5:
		var at := land * (ground + 0.2) + east * (2.0 + 0.4 * k) + side * (0.3 * (k - 2))
		scene.edit_sphere(at, 0.15 + 0.07 * k, 1, dirt)
	scene.edit_sphere(land * ground + east * 4.0 - side * 1.0, 0.6, 0, 0)
	await _frames(10)
	while not scene.is_settled():
		await get_tree().process_frame
	var area0: int = scene.area
	var before := _fan(eye, ahead)
	# Away into another area 1.5 km off (a jump: built anew there), then back to the same place.
	var far := (land + east * 0.75).normalized()
	cam.look_from(far * (scene.planet.surface_radius(far) + 2.0), far * 2000.0 + east * 50.0)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	var area_away: int = scene.area
	cam.look_from(eye, ahead)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	await _frames(5)
	var after := _fan(eye, ahead)
	var same := 0
	var hits := 0
	for i in before.size():
		hits += 1 if before[i] != Vector3.INF else 0
		same += 1 if before[i] == after[i] else 0
	await _shot_here("built")
	# The control: the same place on the next-nearest area's grid (as the old re-centred grid would
	# have been on a return from elsewhere): the build mapped onto another lattice.
	var d0: Vector3 = eye.normalized()
	var other := -1
	var other_dot := -2.0
	for k in scene.areas.size():
		var c: Vector3 = scene.areas[k][0]
		if k != area0 and c.dot(d0) > other_dot:
			other_dot = c.dot(d0)
			other = k
	scene.world = scene._new_rings(other)
	scene.renderer.set_rings(scene.world)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	var on_other := _fan(eye, ahead)
	var same_other := 0
	for i in before.size():
		same_other += 1 if before[i] == on_other[i] else 0
	scene._build_rings(eye)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	check("a build comes back voxel for voxel after leaving its area and returning", area_away != area0 and scene.area == area0 and same == before.size() and hits > 150 and same_other < before.size() / 2,
			"area %s, away in %s; %d of %d rays met the ground at the same point (%d hit it); on the neighbouring area %s's grid %d would have" % [
				scene.areas[area0][2], scene.areas[area_away][2], same, before.size(), hits, scene.areas[other][2], same_other])


## Far editing (section 14): from 250 m up, the tool digs a 20 m hole 200 m and 1 km away along the
## ground; the ground there goes down, and is as low when flown to (another area's rings, the edits
## played in). Then a 20 m ball put in the 1 km hole, from the same place.
func _far_edits() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(40.0, 120.0)
	var axis := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	var eye := land * (scene.planet.surface_radius(land) + 250.0)
	scene.tool.size_index = PlanetTool.SIZES.size() - 1
	for arc in [200.0, 1000.0]:
		# The way round where the spot is seen from the eye (the ray to it ends there), with ground
		# behind it: on a crest the view would go through the hole into the sky.
		var spot := Vector3.ZERO
		for k in 72:
			var d := land.rotated(axis.rotated(land, k * TAU / 72.0), arc / 2000.0)
			var to := d * scene.planet.surface_radius(d)
			cam.look_from(eye, to)
			var see: Dictionary = scene.world.raycast(eye, (to - eye).normalized(), 2000.0)
			var past := to + (to - eye).normalized() * 45.0
			var backed := scene.planet.surface_radius(past.normalized()) > past.length() + 3.0
			if backed and to.length() > 2005.0 and not see.is_empty() and (see.position as Vector3).distance_to(to) < 8.0:
				spot = see.position
				break
		if spot == Vector3.ZERO:
			check("a spot %.0f m away is in view" % arc, false, "none of 72 ways round")
			continue
		cam.look_from(eye, spot)
		await _frames(5)
		while not scene.is_settled():
			await get_tree().process_frame
		await _shot_here("far_%.0f_before" % arc)
		var n := spot.normalized()
		var before := _ground_at(n)
		var area0 := scene.area
		var done := scene.tool.use(true)
		var away := scene.tool.last_distance
		await _frames(10)
		while not scene.is_settled():
			await get_tree().process_frame
		await _shot_here("far_%.0f_dug" % arc)
		var after := _ground_at(n)
		# Flown to: ring 0 there, on that area's grid.
		var side := n.cross(axis).normalized()
		var stand := (n * before + side * 32.0).normalized()
		cam.look_from(stand * (scene.planet.surface_radius(stand) + 12.0), n * (before - 12.0))
		await _frames(5)
		while not scene.is_settled():
			await get_tree().process_frame
		await _shot_here("far_%.0f_there" % arc)
		var there := _ground_at(n)
		check("a 20 m dig %.0f m away lowers the ground there, seen from afar and flown to" % arc,
				done and before - after > 17.0 and before - after < 23.0 and absf(there - after) < 1.0,
				"%.0f m away; %.2f m lower from afar, %.2f m there (area %s -> %s)" % [away, before - after, before - there,
					scene.areas[area0][2], scene.areas[scene.area][2]])
		cam.look_from(eye, spot)
		await _frames(5)
		while not scene.is_settled():
			await get_tree().process_frame
		if arc > 500.0:
			# Along the view: into the hole before, the ball's near side (20 m nearer) after.
			var dir := (spot - eye).normalized()
			var h0: Dictionary = scene.world.raycast(eye, dir, 2000.0)
			var built := scene.tool.use(false)
			await _frames(10)
			while not scene.is_settled():
				await get_tree().process_frame
			await _shot_here("far_%.0f_built" % arc)
			var h1: Dictionary = scene.world.raycast(eye, dir, 2000.0)
			var d0 := eye.distance_to(h0.position) if not h0.is_empty() else -1.0
			var d1 := eye.distance_to(h1.position) if not h1.is_empty() else -1.0
			# (The map drawn that far off has a height every 3 m.)
			check("a 20 m fill %.0f m away stands in the view" % arc, built and d1 > 0.0 and absf(d0 - d1 - 20.0) < 4.0,
					"the view met the ground %.1f m away, the fill %.1f m" % [d0, d1])


## Caves (section 16): the walker put in one (V) stands on its floor; V over a fill and over a hole; what is
## dug under the sea's level inland is dry, the sea is not; frame costs with and without ring 1's caves.
func _caves() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var land := _find(15.0, 60.0, true)
	var at := land * (scene.planet.surface_radius(land) + 2.0)
	cam.look_from(at, at + land.cross(Vector3.RIGHT) * 10.0)
	await _settled()
	# A roomy spot under the sea's level (the ground over it is well over it) and one over it.
	for low in [true, false]:
		var best := Vector3.ZERO
		var room := 1.2
		var rng := RandomNumberGenerator.new()
		rng.seed = 11
		var t_end := Time.get_ticks_msec() + 12000
		while Time.get_ticks_msec() < t_end and room < 3.0:
			var t1 := land.cross(Vector3.RIGHT).normalized()
			var d := (land + (t1 * rng.randf_range(-1, 1) + land.cross(t1) * rng.randf_range(-1, 1)) * 0.1).normalized()
			var ground := scene.planet.surface_radius(d)
			var depth := rng.randf_range(ground - r + 1.5, 38.0) if low else rng.randf_range(4.0, minf(38.0, ground - r - 1.0))
			if ground < r + 6.0 or depth > 38.0 or depth < 4.0:
				continue
			var p := d * (ground - depth)
			if not _open(p):
				continue
			var free := INF
			for k in 6:
				var dir: Vector3 = [t1, -t1, d.cross(t1), -d.cross(t1), d, -d][k]
				var h: Dictionary = scene.world.raycast(p, dir, 6.0)
				free = minf(free, 6.0 if h.is_empty() else p.distance_to(h.position))
			if free > room:
				room = free
				best = p
		var where := "under the sea's level" if low else "over it"
		if best == Vector3.ZERO:
			check("a cave %s inland" % where, false, "none found")
			continue
		var up := best.normalized()
		# Look the longest way.
		var look := Vector3.ZERO
		var longest := 0.0
		for k in 16:
			var dir := up.cross(Vector3.RIGHT).normalized().rotated(up, k * TAU / 16.0)
			var h: Dictionary = scene.world.raycast(best, dir, 60.0)
			var l := 60.0 if h.is_empty() else best.distance_to(h.position)
			if l > longest:
				longest = l
				look = dir
		cam.look_from(best, best + look * 10.0 - up)
		await _settled()
		await _shot_here("cave_%s" % ("low" if low else "high"))
		_missed += await _pools("cave")
		var floor_r := scene.ground_under(best)
		scene.set_walking(true)
		await get_tree().create_timer(1.5).timeout
		var w := scene.walker
		var stood := w.feet.length() - floor_r
		var under := scene.planet.surface_radius(up) - w.feet.length()
		scene.set_walking(false)
		check("V in a cave %s inland stands on its floor" % where, w.grounded and absf(stood) < 0.6 and under > 3.0,
				"%.1f m under the ground, %.1f m over the sea's level, %.1f m of room, %.0f m long; feet %.2f m off its floor" % [
					under, w.feet.length() - r, room, longest, stood])
	# V over a fill, then over a hole.
	var ground := scene.planet.surface_radius(land)
	for dig in [false, true]:
		scene.edit_sphere(land * ground, 12.0, 0 if dig else 1, VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2))
		cam.look_from(land * (ground + 40.0), land * ground + land.cross(Vector3.RIGHT))
		await _settled()
		scene.set_walking(true)
		await _wait(func() -> bool: return scene.walker.grounded, 8000)  # (since 2027-01-02 one falls from where one is)
		await get_tree().create_timer(0.3).timeout
		var off := scene.walker.feet.length() - ground
		var state := "grounded %s, waiting %s" % [scene.walker.grounded, scene.walker.waiting]
		scene.set_walking(false)
		check("V over a 12 m %s stands %s it" % ["hole" if dig else "fill", "in" if dig else "on"], scene.walker.grounded and absf(off - (-12.0 if dig else 12.0)) < 0.7,
				"%.2f m over the old ground, %s" % [off, state])
	# A pit under the sea's level inland, and the sea.
	var low_land := _find(4.0, 7.0)
	var lg := scene.planet.surface_radius(low_land)
	# From beside it, slantwise: the pit's floor in the middle, its rim and the land around in view.
	var beside := low_land.cross(Vector3.RIGHT).normalized()
	cam.look_from(low_land * (lg + 22.0) + beside * 9.0, low_land * (lg - 9.0))
	await _settled()
	scene.edit_sphere(low_land * lg, 10.0, 0, 0)
	await _settled()
	await _shot_here("pit")
	var pit := _middle_color()
	var sea := _find(-60.0, -20.0)
	cam.look_from(sea * (r + 22.0) + sea.cross(Vector3.RIGHT).normalized() * 9.0, sea * (r - 9.0))
	await _settled()
	await _shot_here("sea_down")
	var wet := _middle_color()
	check("a pit %.0f m under the sea's level inland is dry, the sea is not" % (r - lg + 10.0), lg > r + 3.5 and pit.r > pit.b * 0.95 and wet.b > wet.r * 1.3,
			"looking down: the pit %s, the sea %s" % [pit, wet])
	# Costs: the same views, rings built with and without ring 1's caves, twice each.
	for on in [true, false, true, false]:
		scene.ring1_caves = on
		cam.look_from(at, at + land.cross(Vector3.RIGHT) * 10.0)
		var t0 := Time.get_ticks_usec()
		scene._build_rings(at)
		await _settled()
		var settle := float(Time.get_ticks_usec() - t0) / 1000.0
		await _frames(30)
		var march := 0.0
		for i in 60:
			await get_tree().process_frame
			march += float(scene.renderer.get_stats().get("march_gpu_ms", 0.0)) / 60.0
		print("[planet]    ring 1 caves %s: rings built in %.0f ms, march %.3f ms on the ground" % ["on " if on else "off", settle, march])
	scene.ring1_caves = true
	var missed: int = await _pools("here")
	check("no brick missed its GPU pool", missed == 0 and _missed == 0, "%d now, %d in the caves" % [missed, _missed])


func _settled() -> void:
	await _frames(5)
	var t0 := Time.get_ticks_msec()
	while not scene.is_settled() and Time.get_ticks_msec() - t0 < 20000:
		await get_tree().process_frame


func _open(p: Vector3) -> bool:
	var g: Vector3 = scene.world.world_to_grid(p)
	return scene.world.expected_voxel(0, Vector3i(floori(g.x), floori(g.y), floori(g.z))) == 0


## The mean colour of the picture's middle.
func _middle_color() -> Color:
	var im := get_viewport().get_texture().get_image()
	var c := Color(0, 0, 0)
	for y in 40:
		for x in 40:
			c += im.get_pixel(im.get_width() / 2 - 20 + x, im.get_height() / 2 - 20 + y) / 1600.0
	return c


## Edits on the far map (section 15): a 30 m crater and a 30 m ball beside it, seen from 4 km up, where
## only the map is drawn, before and after: the middle of the picture changes, the rest does not.
func _map_edits() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(60.0, 120.0)
	var side := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	var ground := scene.planet.surface_radius(land)
	var fov := cam.fov
	cam.fov = 6.0  # from orbit, through a long lens: ~420 m across the picture's height
	cam.look_from(land * (ground + 4000.0) + side * 1500.0, land * ground)
	await _frames(5)
	while not scene.is_settled():
		await get_tree().process_frame
	# The other renderer draws once now (its copy of the map is made before the edits), then hides.
	await _show_other()
	await _show_other()
	await _shot_here("map_before")
	var a := get_viewport().get_texture().get_image()
	await _frames(20)
	var still := get_viewport().get_texture().get_image()  # what changes by itself
	var h0 := scene.planet.map_height(land)
	var drawn: Dictionary = scene.renderer.get_stats()
	var ball := land.rotated(side, 80.0 / 2000.0)
	var b0 := scene.planet.map_height(ball)
	var t0 := Time.get_ticks_usec()
	scene.edit_sphere(land * ground, 30.0, 0, 0)
	scene.edit_sphere(ball * scene.planet.surface_radius(ball), 30.0, 1, VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2))
	var ms := float(Time.get_ticks_usec() - t0) / 1000.0
	await _shot_here("map_after")
	var b := get_viewport().get_texture().get_image()
	await _show_other()
	await _frames(20)
	var other := get_viewport().get_texture().get_image()
	await _show_other()
	cam.fov = fov
	var dug := float(h0 - scene.planet.map_height(land)) * 0.05
	var up := float(scene.planet.map_height(ball) - b0) * 0.05
	check("a 30 m crater and a 30 m ball are in the far map", absf(dug - 30.0) < 2.5 and absf(up - 30.0) < 2.5,
			"%.1f m lower, %.1f m higher; %.2f ms for both edits (rings and map)" % [dug, up, ms])
	# Averaged over 8 x 8 pixels: the grass's speckle flickers from frame to frame.
	for im: Image in [a, still, b, other]:
		for k in 3:
			im.shrink_x2()
	var sz := a.get_size()
	var mid := Rect2i(sz.x / 2 - sz.y / 5, sz.y / 2 - sz.y / 5, sz.y * 2 / 5, sz.y * 2 / 5)
	var corner := Rect2i(0, 0, sz.y / 4, sz.y / 4)
	var in_mid := _differing(a, b, mid)
	var noise := _differing(a, still, mid)
	var in_corner := _differing(a, b, corner)
	check("they are seen from orbit", in_mid > 0.05 and noise < 0.01 and in_corner < 0.01,
			"%.1f%% of the picture's middle changed (%.1f%% by itself), %.1f%% of a corner; voxel march %.2f ms" % [
				in_mid * 100.0, noise * 100.0, in_corner * 100.0, float(drawn.get("march_gpu_ms", 0.0))])
	var apart := _differing(b, other, mid)
	check("the other renderer's copy of the map catches up", apart < 0.01, "%.1f%% of the middle differs between the two" % (apart * 100.0))


## Hides the renderer that draws and shows the other (only the map is in view: rings do not matter).
func _show_other() -> void:
	for k in 2:
		scene.renderers[k].set_hidden(not scene.renderers[k].get_hidden())
	await _frames(5)


## The part of `r`'s pixels that differ between two pictures by more than 0.04 in a channel.
func _differing(a: Image, b: Image, r: Rect2i) -> float:
	var n := 0
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			if maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b))) > 0.04:
				n += 1
	return float(n) / float(r.get_area())


## Metres from the centre to the ground under direction `n` (voxels and edits, from 200 m over it).
func _ground_at(n: Vector3) -> float:
	var h: Dictionary = scene.world.raycast(n * (scene.planet.surface_radius(n) + 200.0), -n, 400.0)
	return -1.0 if h.is_empty() else (h.position as Vector3).length()


## Where 15 x 15 rays from `eye` around the direction to `at` meet the voxels (Vector3.INF: no hit).
func _fan(eye: Vector3, at: Vector3) -> Array:
	var out := []
	var fwd := (at - eye).normalized()
	var right := fwd.cross(eye.normalized()).normalized()
	var upv := right.cross(fwd)
	for j in 15:
		for i in 15:
			var d := (fwd + right * (float(i) - 7.0) * 0.05 + upv * (float(j) - 7.0) * 0.04).normalized()
			var h: Dictionary = scene.world.raycast(eye, d, 10.0)
			out.append(h.position if not h.is_empty() else Vector3.INF)
	return out


func _shot_here(name: String) -> void:
	await _frames(20)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	get_viewport().get_texture().get_image().save_png("res://shots/planet_%s.png" % name)
	print("[planet] shots/planet_%s.png" % name)


func _banks(name: String) -> void:
	for on: bool in [false, true]:
		scene.water.set_banks(on)
		await get_tree().create_timer(0.5).timeout
		await _shot_here(name + ("" if on else "_off"))


func _wait_settled() -> void:
	await _frames(5)
	var t0 := Time.get_ticks_msec()
	while not scene.is_settled() and Time.get_ticks_msec() - t0 < 30000:
		await get_tree().process_frame


func _wait(cond: Callable, ms: int) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < ms:
		if cond.call():
			return true
		await get_tree().process_frame
	return false


## The voxels' height over the sea's radius under `d`, from 30 m over the generated ground.
func _voxel_top(d: Vector3) -> float:
	var h: Dictionary = scene.world.raycast(d * (scene.planet.surface_radius(d) + 30.0), -d, 100.0)
	return h.position.length() - scene.planet.get_radius() if not h.is_empty() else -INF


## A place on flat dry land and the way to look along it, 60 m from the boundary with another area when
## `border` (its rings are not asked for yet: the camera moves on across it).
func _site(border: bool) -> Array:
	var best := Vector3.ZERO
	var best_rough := INF
	for i in 4000:
		var y := 1.0 - (float(i) + 0.5) / 2000.0
		var rr := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := float(i) * 2.39996323
		var d := Vector3(cos(phi) * rr, y, sin(phi) * rr)
		if d.dot(scene.SUN_DIR.normalized()) < 0.5:
			continue
		var r := scene.planet.get_radius()
		var h := scene.planet.surface_radius(d) - r
		if h < 12.0 or h > 100.0:
			continue
		if border:
			var ds: Array = scene.areas.map(func(a): return d.angle_to(a[0]) * r)
			ds.sort()
			if ds[1] - ds[0] < 5.0 or ds[1] - ds[0] > 35.0:
				continue
		var e1 := d.cross(Vector3.UP).normalized()
		var e2 := d.cross(e1)
		var rough := 0.0
		for k in 12:
			var a := float(k) * TAU / 12.0
			var q := (d * r + (e1 * cos(a) + e2 * sin(a)) * (4.0 if k % 2 == 0 else 9.0)).normalized()
			rough = maxf(rough, absf(scene.planet.surface_radius(q) - r - h))
		if rough < best_rough:
			best_rough = rough
			best = d
	return [best, best.cross(Vector3.UP).normalized()]


## Dug through at its foot, a pillar with a ball on it falls (toward the planet's centre), rests and is
## voxels again; the area's rings built anew and the next area's have it lying there, not standing.
func _fall() -> void:
	var cam := scene.camera
	var site := _site(true)
	var d: Vector3 = _texel_middle(site[0])  # where the far map looks
	var east := d.cross(Vector3.UP).normalized()
	var g := scene.planet.surface_radius(d)
	var map := func(): return 1820.0 + scene.planet.map_height(d) * 0.05 - scene.planet.get_radius()
	cam.scripted = true
	cam.look_from(d * (g + 4.0) - east * 11.0, d * (g + 2.5))
	await _wait_settled()
	var dirt := VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)
	for k in 10:
		scene.edit_sphere(d * (g + 0.4 * k), 0.45, 1, dirt)
	scene.edit_sphere(d * (g + 4.6) + d.cross(east) * 0.8, 1.2, 1, dirt)  # to one side: it topples, or jams upright on the stump (two ragged rims on one grid)
	await _frames(20)
	await _shot_here("pillar")
	var top0 := _voxel_top(d)
	var map0: float = map.call()
	scene.edit_sphere(d * (g + 0.9), 0.75, 0, 0)
	var fell: bool = await _wait(func(): return int(scene.physics.get_body_stats().bodies) > 0, 5000)
	var c0 := Vector3.ZERO
	var c1 := Vector3.ZERO
	if fell:
		c0 = scene.physics.get_bodies()[0].centre
		await get_tree().create_timer(0.45).timeout
		await _shot_here("falling")
		if not scene.physics.get_bodies().is_empty():
			c1 = scene.physics.get_bodies()[0].centre
	check("a pillar dug through comes loose and falls toward the planet's centre", fell and c0.distance_to(d * c0.length()) < 1.2 and c1.length() < c0.length() - 0.2,
			"its middle %.2f m from the pillar's line, then %.2f m lower" % [c0.distance_to(d * c0.length()), c0.length() - c1.length()])
	var rested: bool = await _wait(func(): return int(scene.physics.get_body_stats().bodies) == 0, 30000)
	await _frames(20)
	await _shot_here("fallen")
	var top1 := _voxel_top(d)
	var masks := scene.edits.get_mask_count()
	check("it comes to rest and is voxels again", rested and top1 < top0 - 1.0 and masks >= 2,
			"the highest voxel on the pillar's line %.2f m lower; %d entries of the pieces' edits kept" % [top0 - top1, masks])
	var map1: float = map.call()
	check("the far map has the pillar standing, then no more", absf(map0 - top0) < 0.3 and absf(map1 - top1) < 0.3,
			"the map %.2f and %.2f m over the sea, the voxels %.2f and %.2f" % [map0, map1, top0, top1])
	# Rebuilt on the same grid, and on the next area's.
	var fan0 := _fan(cam.global_position, d * g)
	scene._build_rings(cam.global_position)
	await _wait_settled()
	await _frames(20)
	var same := _apart(fan0, _fan(cam.global_position, d * g))
	var area0 := scene.area
	# Another, cut as the next area's rings are ready: it falls through the switch.
	var d2 := (d * g + east * 4.0).normalized()
	var g2 := scene.planet.surface_radius(d2)
	for k in 14:
		scene.edit_sphere(d2 * (g2 + 0.4 * k), 0.4, 1, dirt)
	await _frames(20)
	var next: Vector3 = _next_area(d)
	scene.switch_margin_m = 0.0
	var away := d.slerp(next, 45.0 / (d.angle_to(next) * scene.planet.get_radius()))
	cam.look_from(away * (maxf(scene.planet.surface_radius(away), scene.planet.surface_radius(d)) + 8.0), d * g)
	await _wait(func(): return scene.pending != null and scene._pending_settled > 0, 30000)
	scene.edit_sphere(d2 * (g2 + 2.0), 0.9, 0, 0)
	var switched: bool = await _wait(func(): return scene.area != area0 and scene.pending == null, 30000)
	scene.switch_margin_m = 500.0  # stay on the next area's rings
	var carried: Array = scene.physics.get_bodies()
	var off := INF
	var up0 := 0.0
	if not carried.is_empty():
		var at: Vector3 = carried[0].centre
		off = at.distance_to(d2 * at.length())
		up0 = at.length()
	var masks1 := scene.edits.get_mask_count()
	var landed: bool = await _wait(func(): return int(scene.physics.get_body_stats().bodies) == 0, 25000)
	await _frames(3)
	check("a piece falling through an area switch goes on falling in the next area's grid", carried.size() == 1 and off < 0.3 and landed and scene.edits.get_mask_count() > masks1,
			"%d piece(s) carried, %.2f m off its line, %.1f m up; back in the ground: %s" % [carried.size(), off, up0 - g2, landed])
	await _wait_settled()
	cam.look_from(d * (g + 4.0) - east * 11.0, d * (g + 2.5))
	await _wait_settled()
	await _frames(20)
	await _shot_here("fallen_next_area")
	var top2 := _voxel_top(d)
	scene.switch_margin_m = 40.0
	check("it lies there after the rings are built anew, and in the next area's rings", same < 0.02 and switched and absf(top2 - top1) < 0.25,
			"%.3f m apart on the same grid; highest voxel %.2f m from where it was on the next area's" % [same, absf(top2 - top1)])


## The middle of the far map's texel under `d`.
func _texel_middle(d: Vector3) -> Vector3:
	var f := scene.planet.face_of(d)
	var s := float(scene.planet.get_map_size())
	var g := scene.planet.to_grid(f, d * 2000.0)
	var mid := func(v: float) -> float: return ((floorf((v / 32768.0 * 0.5 + 0.5) * s) + 0.5) / s * 2.0 - 1.0) * 32768.0
	return scene.planet.to_world(f, Vector3(mid.call(g.x), 3600.0, mid.call(g.z))).normalized()


## The centre of the area nearest `d` after the one it is in.
func _next_area(d: Vector3) -> Vector3:
	var own := scene.nearest_area(d)
	var best := Vector3.UP
	for k in scene.areas.size():
		if k != own and d.angle_to(scene.areas[k][0]) < d.angle_to(best):
			best = scene.areas[k][0]
	return best


## The mean distance between two fans' points.
func _apart(a: Array, b: Array) -> float:
	var sum := 0.0
	var n := 0
	for i in a.size():
		if a[i] is Vector3 and b[i] is Vector3 and a[i] != Vector3.INF and b[i] != Vector3.INF:
			sum += (a[i] as Vector3).distance_to(b[i])
			n += 1
		elif (a[i] == Vector3.INF) != (b[i] == Vector3.INF):
			sum += 10.0  # the ray meets something in one of them only
			n += 1
	return sum / maxf(1.0, n)


## The mean colour of a part of a picture.
func _mean_tone(img: Image, part: Rect2i) -> Color:
	var sum := Color(0, 0, 0)
	var n := 0
	for y in range(part.position.y, part.end.y, 4):
		for x in range(part.position.x, part.end.x, 4):
			sum += img.get_pixel(x, y)
			n += 1
	return sum / float(n)


## Points down the walker's middle (0.1 m apart, clear of its feet and head) that are in a loose piece.
func _in_pieces(w: PlanetWalker) -> int:
	var n := 0
	for k in range(2, 17):
		n += 1 if scene.physics.is_piece_at(w.feet + w.feet.normalized() * 0.1 * k) else 0
	return n


## The walker among loose pieces: a heavy one stops it, it stands on one and rides one down, one lands on its
## head, it pushes a light one; what rested on it settles once it has gone.
func _bodies() -> void:
	var cam := scene.camera
	var site := _site(true)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	cam.scripted = true
	cam.look_from(d * (scene.planet.surface_radius(d) + 4.0) - east * 11.0, d * scene.planet.surface_radius(d))
	await _wait_settled()
	var dirt := VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)
	var w := scene.walker
	scene.physics.write_back = false  # they stay bodies
	var loose := func() -> int: return int(scene.physics.get_body_stats().live)
	# A block of balls (it cannot roll), 2.4 m wide, on a stalk, cut: some 7 t.
	var g := scene.planet.surface_radius(d)
	for i in 9:
		scene.edit_sphere(d * (g + 1.3) + east * (0.6 * (i % 3 - 1)) + d.cross(east) * (0.6 * (i / 3 - 1)), 0.6, 1, dirt)
	scene.edit_sphere(d * (g + 0.4), 0.4, 1, dirt)
	await _frames(20)
	scene.edit_sphere(d * (g + 0.3), 0.55, 0, 0)
	await _wait(func(): return loose.call() == 1, 8000)
	await _wait(func(): return int(scene.physics.get_body_stats().awake) == 0, 15000)
	var ball: Vector3 = scene.physics.get_bodies()[0].centre
	var up := ball.normalized()
	var from := ball - east * 4.0
	scene.set_walking(true)
	w.place(from.normalized() * (scene.planet.surface_radius(from.normalized()) + 0.6))
	await get_tree().create_timer(0.7).timeout
	w.scripted_wish = east
	var near := INF
	var into := 0
	var blocked := w.frames_blocked
	var t_end := Time.get_ticks_msec() + 4000
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		near = minf(near, (ball - w.feet).dot(east))
		into += _in_pieces(w)
	w.scripted_wish = Vector3.ZERO
	await _shot_here("walker_stopped")
	var moved: float = (scene.physics.get_bodies()[0].centre as Vector3).distance_to(ball)
	# (It may climb the block's steps or slide round it; never be in it, nor send 7 t off.)
	check("a heavy piece stops the walker", into == 0 and w.frames_blocked > blocked and near < 2.0 and moved < 0.15,
			"%d points of it in the piece on the way; %d steps blocked; the piece moved %.2f m" % [into, w.frames_blocked - blocked, moved])
	# On top of it.
	w.place(ball + up * 2.2)
	await get_tree().create_timer(2.0).timeout
	var over := (w.feet - (scene.physics.get_bodies()[0].centre as Vector3)).dot(up)
	check("it stands on the piece", w.grounded and over > 0.4 and over < 0.9, "feet %.2f m over its middle" % over)
	# Riding one down: a wide head on a tall stalk.
	var d2 := (d * g + d.cross(east) * 6.0).normalized()
	var g2 := scene.planet.surface_radius(d2)
	for k in 10:
		scene.edit_sphere(d2 * (g2 + 0.4 * k), 0.4, 1, dirt)
	scene.edit_sphere(d2 * (g2 + 4.6), 1.2, 1, dirt)
	await _frames(20)
	w.place(d2 * (g2 + 6.0))
	await get_tree().create_timer(1.0).timeout
	var high := w.feet.length()
	var inside := w.frames_inside
	scene.edit_sphere(d2 * (g2 + 0.9), 0.75, 0, 0)
	await _wait(func(): return loose.call() == 2, 8000)
	var away := 0.0
	into = 0
	t_end = Time.get_ticks_msec() + 700
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		into += _in_pieces(w)
		away = maxf(away, w.feet.distance_to(scene.physics.get_bodies()[1].centre))
	await _shot_here("riding")
	var sank := high - w.feet.length()
	await get_tree().create_timer(6.0).timeout
	check("it goes down with a piece cut loose under it", sank > 0.5 and away < 3.5 and into == 0 and w.frames_inside == inside,
			"%.2f m down with it, %.2f m from its middle at most; %d frames shut in it" % [sank, away, w.frames_inside - inside])
	# One on its head.
	var d3 := (d * g - d.cross(east) * 6.0).normalized()
	var g3 := scene.planet.surface_radius(d3)
	var stalk := (d3 * g3 + east * 1.5).normalized()
	for k in 9:
		scene.edit_sphere(stalk * (scene.planet.surface_radius(stalk) + 0.4 * k), 0.3, 1, dirt)
	for k in 5:
		scene.edit_sphere(d3 * (g3 + 3.6) + east * (1.5 - 0.4 * k), 0.4, 1, dirt)
	await _frames(20)
	w.place(d3 * (g3 + 0.4))
	await get_tree().create_timer(1.0).timeout
	inside = w.frames_inside
	var stood := w.feet
	scene.edit_sphere(stalk * (scene.planet.surface_radius(stalk) + 1.0), 0.6, 0, 0)
	await _wait(func(): return loose.call() == 3, 8000)
	into = 0
	var over_head := INF  # the piece's middle over its head, at the least
	t_end = Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		into += _in_pieces(w)
		var c: Vector3 = scene.physics.get_bodies()[2].centre
		if (c - w.feet).slide(d3).length() < 1.2:
			over_head = minf(over_head, (c - w.feet).dot(d3) - PlanetWalker.HEIGHT)
	scene.set_walking(false)  # a look at it from the side
	cam.look_from(stood + d3 * 2.0 - east * 6.0, stood + d3 * 1.2)
	await _shot_here("on_its_head")
	scene.set_walking(true)
	w.place(stood)
	var ground := w.feet.length() - scene.planet.surface_radius(w.feet.normalized())
	check("a piece that falls on it does not go through it", into == 0 and w.frames_inside == inside and ground > -0.3 and w.feet.distance_to(stood) < 3.0,
			"its middle came to %.2f m over the head; %d frames shut in it; pushed %.2f m, feet %.2f m over the ground" % [over_head, w.frames_inside - inside, w.feet.distance_to(stood), ground])
	# A light one (a ball of 100 kg) rolls before it.
	var d4 := (d * g - east * 5.0 - d.cross(east) * 3.0).normalized()
	var g4 := scene.planet.surface_radius(d4)
	scene.edit_sphere(d4 * (g4 + 1.0), 0.23, 1, dirt)
	for k in 4:
		scene.edit_sphere(d4 * (g4 + 0.2 * k), 0.12, 1, dirt)
	await _frames(20)
	for k in 3:  # the whole stalk, not the ground: in a pit it would not budge
		scene.edit_sphere(d4 * (g4 + 0.2 + 0.2 * k), 0.17, 0, 0)
	await _wait(func(): return loose.call() == 4, 8000)
	await get_tree().create_timer(1.5).timeout
	var light: Vector3 = scene.physics.get_bodies()[-1].centre
	var before := (light - east * 1.6).normalized()
	w.place(before * (scene.planet.surface_radius(before) + 0.5))
	await get_tree().create_timer(0.7).timeout
	t_end = Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < t_end:
		w.scripted_wish = east
		await get_tree().process_frame
	w.scripted_wish = Vector3.ZERO
	var pushed: float = (scene.physics.get_bodies()[-1].centre as Vector3).distance_to(light)
	check("it pushes a light piece along", pushed > 0.5, "%d voxels, %.2f m" % [scene.physics.get_bodies()[-1].voxels, pushed])
	# Away: they all settle.
	w.place((d * g - east * 9.0).normalized() * (scene.planet.surface_radius((d * g - east * 9.0).normalized()) + 0.5))
	scene.physics.write_back = true
	var settled: bool = await _wait(func(): return int(scene.physics.get_body_stats().bodies) == 0, 15000)
	check("they are ground again once it has gone", settled, "%d left" % int(scene.physics.get_body_stats().bodies))
	scene.set_walking(false)


## The water's depth over `bed`, the mean of 4 s and of five points 0.8 m apart: a pond sloshes for a long while.
func _mean_depth(bed: Vector3) -> float:
	var up := bed.normalized()
	var a := up.cross(Vector3.RIGHT if absf(up.x) < 0.7 else Vector3.UP).normalized() * 0.8
	var b := up.cross(a)
	var sum := 0.0
	for i in 40:
		await get_tree().create_timer(0.1).timeout
		for at: Vector3 in [bed, bed + a, bed - a, bed + b, bed - b]:
			var d: float = scene.water.water_over(at, 2.0)
			sum += 0.0 if is_nan(d) else d
	return sum / 200.0


func _finite_m3() -> float:
	return float(scene.water.get_stats().get("units_finite", 0)) * scene.water.get_unit_m3()


## The sea moves and carries a swimmer; water poured in a pit stays, level, through an area switch; a
## channel dug in from the sea fills.
func _water() -> void:
	var cam := scene.camera
	var r := scene.planet.get_radius()
	cam.scripted = true
	# The sea: from 3 m over it, a second apart.
	var shore := _shore()
	var s: Vector3 = shore[0]
	var out: Vector3 = shore[1]
	cam.look_from(s * (r + 3.0) - out * 4.0, s * r + out * 14.0)
	await _wait_settled()
	await _frames(30)
	await _shot_here("sea_0")
	var a := get_viewport().get_texture().get_image()
	await get_tree().create_timer(1.0).timeout
	await _shot_here("sea_1")
	var b := get_viewport().get_texture().get_image()
	var size := a.get_size()
	var moved := _differing(a, b, Rect2i(0, size.y / 2, size.x, size.y / 2))
	check("the sea moves", moved > 0.15, "%.0f%% of the lower half of the view changed in a second" % (moved * 100.0))
	# A swimmer in water deeper than it is tall.
	var deep := s
	for k in 200:
		deep = (s * r + out * float(k)).normalized()
		if scene.planet.surface_radius(deep) < r - 4.0:
			break
	cam.look_from(deep * (r + 2.0), deep * r + out * 20.0)
	await _wait_settled()
	scene.walker.place(deep * (r - 1.0))
	cam.move_enabled = false
	await get_tree().create_timer(4.0).timeout
	var lo := INF
	var hi := -INF
	var t_end := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		var eye := cam.global_position.length() - r
		lo = minf(lo, eye)
		hi = maxf(hi, eye)
	await _shot_here("swimming")
	# Eyes a hand over a nearly flat sea, then 2 cm: nearer than the camera's near plane, it is still water.
	scene.set_walking(false)
	cam.scripted = true
	var waves: float = scene.water.get_sea_waves()
	scene.water.set_sea_waves(0.004)
	var tones: Array[Color] = []
	for h: float in [0.2, 0.02]:
		cam.look_from(deep * (r + h), deep * (r + h) + out * 20.0)
		await _frames(20)
		await _shot_here("eyes_%d_cm" % roundi(h * 100.0))
		tones.append(_mean_tone(get_viewport().get_texture().get_image(), Rect2i(0, size.y * 4 / 5, size.x, size.y / 5)))
	scene.water.set_sea_waves(waves)
	var apart := maxf(absf(tones[0].r - tones[1].r), maxf(absf(tones[0].g - tones[1].g), absf(tones[0].b - tones[1].b)))
	check("with the eyes just over the sea the water in front of them is drawn", apart < 0.08,
			"the foot of the view %s from 20 cm, %s from 2 cm" % [tones[0], tones[1]])
	check("in deep water the walker floats, rising and falling with the waves", lo > -0.6 and hi < 1.2 and hi - lo > 0.03,
			"its eyes %.2f to %.2f m over the sea's level" % [lo, hi])
	scene.set_walking(false)
	cam.look_from(deep * (r - 2.0), deep * (r - 2.2) + out * 10.0)
	await _frames(20)
	await _shot_here("under_sea")
	check("under the surface the view is the sea's", scene.water.camera_in_sea(), "2 m down")
	# A channel in from the sea, 1 m under its level.
	var inland := (s * r - out * 7.0).normalized()
	cam.look_from(s * (r + 5.0) + out * 6.0, inland * r)
	await _wait_settled()
	for k in 18:
		var q := (s * r + out * (3.0 - 0.6 * k)).normalized()
		for j in 8:
			scene.edit_sphere(q * (r - 0.6 + 0.7 * j), 1.0, 0, 0)
	var full := func(): return absf(scene.water.water_over(inland * (r - 0.9), 1.5) - 0.9) < 0.6
	var filled: bool = await _wait(full, 20000)
	await _frames(20)
	await _shot_here("channel")
	# Its banks from close by (WaterPlan section 23), without and with the voxels beside the columns drawn wet.
	var side := out.cross(s).normalized()
	for k in 2:
		var at := (s * r - out * (1.0 - 5.0 * k) + side * 0.9).normalized() * r
		cam.look_from(at + s * 1.3 - out * 1.0 - side * 0.6, at)
		await _banks("channel_bank_%d" % k)
	check("a channel dug in from the sea fills to its level", filled, "%.2f m of water at its end, dug 1.6 m under the level" % scene.water.water_over(inland * (r - 0.9), 1.5))
	# A pit with water, near a boundary; a switch.
	var site := _site(true)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	var g := scene.planet.surface_radius(d)
	cam.look_from(d * (g + 4.0) - east * 7.0, d * g)
	await _wait_settled()
	scene.edit_sphere(d * g, 2.5, 0, 0)
	await get_tree().create_timer(1.0).timeout
	var poured := 0
	for i in 10:
		await _wait(scene.tool.water_ready, 3000)
		poured += maxi(0, scene.water.pour_units(d * (g - 0.8), scene.water.get_bucket_units()))
		await get_tree().create_timer(0.25).timeout
	var bed := d * (g - 2.3)
	for i in 8:
		await get_tree().create_timer(1.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var m3 := _finite_m3()
	var deep0: float = await _mean_depth(bed)
	await _shot_here("pond")
	cam.look_from(bed + d * (deep0 + 1.2) + east * 0.2, bed + d * deep0 + east * 1.4)
	await _banks("pond_bank")
	var want := poured * scene.water.get_unit_m3()
	check("water poured into a pit lies in it", want > 9.0 and absf(m3 - want) < 0.05 * want and deep0 > 0.4,
			"%.2f m3 poured, %.2f there, %.2f m deep" % [want, m3, deep0])
	var area0 := scene.area
	scene.switch_margin_m = 0.0
	var next := _next_area(d)
	var away := d.slerp(next, 40.0 / (d.angle_to(next) * r))
	cam.look_from(away * (maxf(scene.planet.surface_radius(away), g) + 8.0), d * g)
	var switched: bool = await _wait(func(): return scene.area != area0 and scene.pending == null, 30000)
	scene.switch_margin_m = 500.0  # stay on the next area's rings
	cam.look_from(d * (g + 4.0) - east * 7.0, d * g)
	await _wait_settled()
	for i in 8:
		await get_tree().create_timer(1.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var deep1: float = await _mean_depth(bed)
	await _shot_here("pond_next_area")
	check("it is there after an area switch, as much and as deep", switched and absf(_finite_m3() - want) < 0.12 * want and absf(deep1 - deep0) < 0.12,
			"%.2f m3 (cells differ in size), %.2f m deep" % [_finite_m3(), deep1])
	scene._build_rings(cam.global_position)
	await _wait_settled()
	await get_tree().create_timer(8.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	scene.switch_margin_m = 40.0
	var deep2: float = await _mean_depth(bed)
	check("and after the rings are built anew at once", absf(deep2 - deep1) < 0.2, "%.2f m deep" % deep2)


## A spring on a slope runs down it.
func _spring() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var hill := _hill()
	var h0: Vector3 = hill[0]
	var down: Vector3 = hill[1]
	var hg := scene.planet.surface_radius(h0)
	cam.look_from(h0 * (hg + 5.0) + down * 12.0 + h0.cross(down) * 5.0, h0 * (hg - 1.0) + down * 3.0)
	await _wait_settled()
	await get_tree().create_timer(1.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var hit: Dictionary = scene.world.raycast(h0 * (hg + 5.0), -h0, 20.0)
	var c: Vector3i = hit.before
	# (Refused while the ground there is still being worked out.)
	var placed: bool = await _wait(func(): return scene.tool.water_ready() and scene.tool.place_spring(c), 10000)
	await get_tree().create_timer(12.0).timeout
	var wrong := 0
	for sy in range((c.y >> 6) - 2, (c.y >> 6) + 3):
		wrong += absi(scene.world.debug_sim_mismatch(Vector3i(c.x >> 6, sy, c.z >> 6)))
	check("the ground the water and the pieces meet is the planet's", wrong == 0, "%d voxels differ in five sectors" % wrong)
	var reach := 0.0
	for k in range(1, 40):
		for j in range(-32, 33):  # the way down bends
			var q := (h0 * hg + down * 0.5 * k + h0.cross(down) * 0.25 * j).normalized()
			var ground := _voxel_top(q) + r
			if not is_nan(scene.water.water_over(q * (ground + 0.02), 0.6)):
				reach = 0.5 * k
	await _shot_here("spring")
	check("a spring runs down the hill", placed and reach > 3.0, "water %.1f m down the slope after 12 s" % reach)
	# F: a ball of water of the dig size, in a pit on flat ground.
	var site := _site(true)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	var g := scene.planet.surface_radius(d)
	cam.look_from(d * (g + 4.0) - east * 5.0, d * g)
	await _wait_settled()
	scene.edit_sphere(d * g, 2.5, 0, 0)
	await get_tree().create_timer(1.5).timeout
	cam.look_from(d * (g + 4.0) - east * 1.0, d * (g - 2.4))
	await _frames(5)
	await _wait(scene.tool.water_ready, 3000)
	var before := _finite_m3()
	scene.tool.size_index = PlanetTool.SIZES.find(1.2)
	scene.tool._water_key = KEY_F
	await _wait(func(): return scene.tool._water_key == 0, 3000)
	await get_tree().create_timer(6.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var made := _finite_m3() - before
	var depth: float = await _mean_depth(d * (g - 2.3))
	await _shot_here("water_ball")
	var want := 4.0 / 3.0 * PI * pow(1.2, 3.0)
	check("F puts a ball of water of the dig size in a pit", absf(made - want) < 0.2 * want and depth > 0.5,
			"%.2f m3 of %.2f, %.2f m deep; %s" % [made, want, depth, scene.tool.last_action])


## How moving water looks (WaterPlan section 24): a spring and a bucket on flat ground beside a pit, the pit
## filling, the pit's water seen level from the side through a cut wall, and a sea channel's end while it fills.
func _flow_look() -> void:
	var cam := scene.camera
	cam.scripted = true
	var site := _site(false)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	var north := d.cross(east).normalized()
	var g := scene.planet.surface_radius(d)
	cam.look_from(d * (g + 3.0) - east * 5.0 - north * 2.0, d * g)
	await _wait_settled()
	scene.edit_sphere(d * (g + 0.2), 1.6, 0, 0)
	await get_tree().create_timer(1.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var at := (d * g - east * 3.0).normalized()
	var hit: Dictionary = scene.world.raycast(at * (g + 6.0), -at, 20.0)
	var before := _finite_m3()
	var placed: bool = await _wait(func(): return scene.tool.water_ready() and scene.tool.place_spring(hit.before), 5000)
	for k in 3:
		await get_tree().create_timer(4.0).timeout
		await _shot_here("flow_spring_%d" % k)
		await _wait(scene.tool.water_ready, 3000)
		var ws: Dictionary = scene.water.get_stats()
		var tk := maxf(1.0, float(ws.get("ticks", 0)))
		print("[planet] water: %s ticks, %.2f ms mean, %.1f worst; active %s, finite %s, decide %.2f banks %.2f pipes %.2f ms" % [ws.get("ticks"), float(ws.get("tick_ms_total", 0.0)) / tk,
				float(ws.get("tick_ms_max", 0.0)), ws.get("active"), ws.get("units_finite"), float(ws.get("decide_ms_total", 0.0)) / tk, float(ws.get("bank_ms_total", 0.0)) / tk, float(ws.get("flow_ms_total", 0.0)) / tk])
	cam.look_from(at * (g + 0.9) - east * 0.4 - north * 1.2, at * g + east * 1.2)
	await _shot_here("flow_close_a")
	var gpu := 0.0
	for k in 60:
		await get_tree().process_frame
		gpu += float(scene.renderer.get_stats().get("water_gpu_ms", 0.0)) / 60.0
	print("[planet] the water pass, looking along running water from close by: %.3f ms" % gpu)
	var a := get_viewport().get_texture().get_image()
	await get_tree().create_timer(0.4).timeout
	await _shot_here("flow_close_b")
	var moved := _differing(a, get_viewport().get_texture().get_image(), Rect2i(a.get_width() / 4, a.get_height() / 4, a.get_width() / 2, a.get_height() / 2))
	await _wait(scene.tool.water_ready, 3000)
	scene.water.pour_ball(Vector3i(scene.world.raycast(d * (g + 6.0), -d, 20.0).before), 1.2)
	await get_tree().create_timer(5.0).timeout
	cam.look_from(d * (g + 1.6) - east * 2.4, d * (g - 0.6))
	await _shot_here("flow_pit")
	check("a spring's water moves on screen", placed and moved > 0.05, "%.0f%% of the middle changed; %.1f m3 before" % [moved * 100.0, before])
	# The water let out through a trench: its front and its sides, from low down.
	for k in 10:
		scene.edit_sphere((d * g + east * (1.4 + 0.45 * k)).normalized() * (g - 0.35 - 0.05 * k), 0.5, 0, 0)
	cam.look_from((d * g + east * 4.6 - north * 1.6).normalized() * (g + 0.9), (d * g + east * 2.6).normalized() * (g - 0.3))
	for k in 4:
		await get_tree().create_timer(0.35).timeout
		get_viewport().get_texture().get_image().save_png("res://shots/planet_flow_trench_%d.png" % k)
	# The sea let into a trench: its front while it comes in.
	var r := scene.planet.get_radius()
	var shore := _shore()
	var s: Vector3 = shore[0]
	var out: Vector3 = shore[1]
	cam.look_from((s * r - out * 9.5).normalized() * (maxf(scene.planet.surface_radius((s * r - out * 9.5).normalized()), r) + 1.2), (s * r - out * 3.0).normalized() * (r - 0.4))
	await _wait_settled()
	for k in 14:
		var q := (s * r + out * (1.0 - 0.6 * k)).normalized()
		for j in 6:
			scene.edit_sphere(q * (r - 0.6 + 0.7 * j), 0.9, 0, 0)
	for k in 12:
		await get_tree().create_timer(0.12).timeout
		get_viewport().get_texture().get_image().save_png("res://shots/planet_flow_sea_%d.png" % k)


## Water poured on top of a cliff dug by hand in the planet's stony ground (WaterPlan section 25): it runs over
## the edge, and none is left standing three voxels tall at the brink. Its tops as drawn move by less than a voxel a tick.
func _edge() -> void:
	var cam := scene.camera
	cam.scripted = true
	var site := _site(false)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	var north := d.cross(east).normalized()
	var g := scene.planet.surface_radius(d)
	cam.look_from(d * (g + 2.5) + east * 8.0 - north * 2.0, d * (g - 1.0))
	await _wait_settled()
	var rng := RandomNumberGenerator.new()
	rng.seed = 4
	for k in 40:
		var at := d * g + east * rng.randf_range(1.4, 5.0) + north * rng.randf_range(-3.5, 3.5)
		scene.edit_sphere(at.normalized() * (g - rng.randf_range(0.0, 2.6)), 1.2, 0, 0)
	await get_tree().create_timer(1.0).timeout
	await _wait(scene.tool.water_ready, 3000)
	var top := (d * g - east * 1.2).normalized()
	var hit: Dictionary = scene.world.raycast(top * (g + 6.0), -top, 20.0)
	var got: int = scene.water.pour_ball(Vector3i(hit.before), 1.2)
	for k in 4:
		await get_tree().create_timer([0.5, 1.0, 2.0, 10.0][k]).timeout
		get_viewport().get_texture().get_image().save_png("res://shots/planet_edge_%d.png" % k)
	await _wait(scene.tool.water_ready, 3000)
	var left := scene.water.debug_perched(3)
	var calm := 0
	for k in range(5, left.size(), 6):
		calm += left[k]
	check("water poured on a cliff's edge runs off it", got > 0 and calm == 0, "%d units poured; after 14 s %d columns stand at a brink, %d of them still" % [got, left.size() / 6, calm])


## A ball 12 m across on a stem (7 M voxels, Docs/Handoff-BigPieces.md), cut through as the next area's rings are
## ready: it falls through the switch, whole or already broken (core/bodies BREAK_AT), and is ground again there.
func _big() -> void:
	var cam := scene.camera
	var site := _site(true)
	var d: Vector3 = _texel_middle(site[0])
	var east := d.cross(Vector3.UP).normalized()
	var g := scene.planet.surface_radius(d)
	cam.scripted = true
	cam.look_from(d * (g + 12.0) - east * 24.0, d * (g + 7.0))
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.5, 0.45), 3)
	for k in 12:
		scene.edit_sphere(d * (g + 0.4 * k), 0.8, 1, rock)
	scene.edit_sphere(d * (g + 9.0), 6.0, 1, VoxelRings.make_value(Color(0.75, 0.15, 0.1), 3))
	await _wait_settled()
	await _frames(20)
	await _shot_here("big_ball")
	var area0 := scene.area
	var next: Vector3 = _next_area(d)
	scene.switch_margin_m = 0.0
	var away := d.slerp(next, 45.0 / (d.angle_to(next) * scene.planet.get_radius()))
	cam.look_from(away * (maxf(scene.planet.surface_radius(away), scene.planet.surface_radius(d)) + 12.0), d * (g + 6.0))
	await _wait(func(): return scene.pending != null and scene._pending_settled > 0, 30000)
	var refused0 := int(scene.world.get_island_stats().refused_size)
	scene.edit_sphere(d * (g + 1.5), 1.4, 0, 0)
	var ms := []
	var t := Time.get_ticks_usec()
	var t0 := t
	var switched_at := -1.0
	var carried := 0
	var carried_voxels := 0
	var voxels := 0
	var lost := 0
	var seen := false
	while Time.get_ticks_usec() - t0 < 60000000:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		ms.append((now - t) / 1000.0)
		t = now
		var bodies: Array = scene.physics.get_bodies()
		if not bodies.is_empty():
			seen = true
			voxels = maxi(voxels, bodies.reduce(func(n, b): return n + int(b.voxels), 0))
		if switched_at < 0.0 and scene.area != area0 and scene.pending == null:
			switched_at = (now - t0) / 1000.0
			scene.switch_margin_m = 500.0
			carried = bodies.size()
			carried_voxels = bodies.reduce(func(n, b): return n + int(b.voxels), 0)
			await _shot_here("big_carried")
			t = Time.get_ticks_usec()
		lost = int(scene.physics.get_body_stats().lost_total)
		if seen and switched_at >= 0.0 and bodies.is_empty():
			break
	var home: bool = scene.physics.get_bodies().is_empty()
	await _wait_settled()
	await _shot_here("big_landed")
	scene.switch_margin_m = 40.0
	var worst: float = ms.max()
	ms.sort()
	check("a ball of 12 m falls through an area switch, every voxel, and is ground again", seen and home and carried >= 1 and carried_voxels == voxels and voxels > 6000000 and lost == 0 and int(scene.world.get_island_stats().refused_size) == refused0,
			"%.2f M voxels; in %d carried at %.0f ms, %d lost, home: %s; %d frames, 99%% under %.1f ms, the slowest (the switch in it) %.1f" % [voxels / 1e6, carried, switched_at, lost, home, ms.size(), ms[int(ms.size() * 0.99)], worst])


func _facts_path() -> String:
	return scene.saver.path + ".facts"


## A pond, a spring, a pillar cut through that is still falling, the player walking beside them: saved.
func _save_part() -> void:
	var cam := scene.camera
	cam.scripted = true
	var site := _site(true)
	var d: Vector3 = site[0]
	var east: Vector3 = site[1]
	var g := scene.planet.surface_radius(d)
	cam.look_from(d * (g + 4.0) - east * 7.0, d * g)
	await _wait_settled()
	scene.edit_sphere(d * g, 2.5, 0, 0)
	await get_tree().create_timer(1.0).timeout
	for i in 10:
		await _wait(scene.tool.water_ready, 3000)
		scene.water.pour_units(d * (g - 0.8), scene.water.get_bucket_units())
		await get_tree().create_timer(0.25).timeout
	# Until it is steady.
	var poured_m3 := 0.0
	var m3 := INF
	for i in 12:
		await get_tree().create_timer(2.0).timeout
		await _wait(scene.tool.water_ready, 3000)
		var now := _finite_m3()
		poured_m3 = maxf(poured_m3, now)
		if m3 - now < 0.01:
			break
		m3 = now
	print("[planet] the pond: %.2f m3 at most, %.2f once it is still" % [poured_m3, _finite_m3()])
	var depth: float = await _mean_depth(d * (g - 2.3))
	# A spring, 25 m off.
	var s := (d * g - east * 25.0).normalized()
	var hit: Dictionary = scene.world.raycast(s * (scene.planet.surface_radius(s) + 5.0), -s, 20.0)
	var spring: Vector3i = hit.before
	var placed: bool = await _wait(func(): return scene.tool.water_ready() and scene.tool.place_spring(spring), 10000)
	# The pillar, 14 m the other way, tall: it falls for a while.
	var p := (d * g + east * 14.0).normalized()
	var pg := scene.planet.surface_radius(p)
	var dirt := VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)
	for k in 16:
		scene.edit_sphere(p * (pg + 0.4 * k), 0.45, 1, dirt)
	scene.walker.place((d * g - east * 5.0).normalized() * (g + 1.5))
	cam.move_enabled = false
	await get_tree().create_timer(1.5).timeout
	scene.tool.size_index = 5
	scene.tool.bucket_units = 777
	var alone: bool = await _wait(func(): return scene.saver.saves > 0, 30000)
	check("a while after a change it is saved by itself", alone, "%d save(s) nobody asked for" % scene.saver.saves)
	# Saved while playing: what it costs the frames.
	var before := scene.saver.saves
	scene.saver.save_soon()
	var worst := 0.0
	var t := Time.get_ticks_usec()
	while scene.saver.is_saving():
		await get_tree().process_frame
		worst = maxf(worst, (Time.get_ticks_usec() - t) / 1000.0)
		t = Time.get_ticks_usec()
	check("it is saved while playing", scene.saver.saves == before + 1 and placed and depth > 0.4,
			"%d edits, %.1f kB; capture %.2f ms, written in %.1f ms on a thread; slowest frame meanwhile %.1f ms" % [
			scene.saver.last.edits, scene.saver.last.file_bytes / 1024.0, scene.saver.last.capture_ms, scene.saver.last.write_ms, worst])
	var die := "--die" in OS.get_cmdline_user_args()
	var waiting := "--waiting" in OS.get_cmdline_user_args()
	var fell := true
	if not die:
		if waiting:
			scene.renderer.set_object_pool_room(0)
		scene.edit_sphere(p * (pg + 0.9), 0.75, 0, 0)
		fell = await _wait(func(): return int(scene.physics.get_body_stats().live) > 0 or int(scene.world.get_island_stats().refused_pool_waiting) > 0, 5000)
		await get_tree().create_timer(0.15).timeout
	var bodies: Array = scene.physics.get_bodies()
	check("a pillar is falling as the scene ends (--waiting: cut through, and waiting to)", die or (fell and bodies.size() == (0 if waiting else 1)), "%d piece(s)" % bodies.size())
	await _wait(scene.tool.water_ready, 3000)
	var f := FileAccess.open(_facts_path(), FileAccess.WRITE)
	# Pieces that wait (the pillar's top and crumbs of its rim) are saved as cut out and falling: an edit more each.
	var still: int = scene.physics.get_offered_count() if waiting else 0
	f.store_var({ "pieces": still if waiting else 1, "edits": scene.edits.get_count() + still, "area": scene.area, "texels": scene.planet.get_edited_texels(), "feet": scene.walker.feet,
			"heading": cam.get_heading(), "pitch": cam.get_pitch(), "m3": _finite_m3(), "depth": depth, "spring": spring, "d": d, "g": g, "p": p,
			"fan": _fan(d * (g + 4.0) - east * 7.0, d * g), "eye": d * (g + 4.0) - east * 7.0, "die": die,
			"body": bodies[0].centre if bodies.size() == 1 else (p * (pg + 4.05) if waiting else Vector3.ZERO) })
	f.close()
	if die:
		print("[planet] killed here")
		OS.kill(OS.get_process_id())


func _load_part() -> void:
	var root := get_tree().root
	if root.has_meta(&"new_planet"):
		check("a new planet is as it was made, and the old one's file is kept", scene.edits.get_count() == 0 and scene.planet.get_edited_texels() == 0
				and FileAccess.file_exists(str(root.get_meta(&"new_planet"))), str(root.get_meta(&"new_planet")).get_file())
		return
	var cam := scene.camera
	cam.scripted = true
	var f := FileAccess.open(_facts_path(), FileAccess.READ)
	var w: Dictionary = f.get_var()
	f.close()
	await _frames(3)  # (they are listed from the first step on)
	await _wait(scene.tool.water_ready, 3000)
	var m3 := _finite_m3()
	var bodies: Array = scene.physics.get_bodies()
	check("every edit is there, on the ground and on the far map, in the same area", scene.edits.get_count() == w.edits and scene.area == w.area
			and scene.planet.get_edited_texels() == w.texels, "%d edits of %d, %d texels of %d" % [scene.edits.get_count(), w.edits, scene.planet.get_edited_texels(), w.texels])
	if not w.die:
		bodies.sort_custom(func(a, b): return a.voxels > b.voxels)
		var c: Vector3 = bodies[0].centre if not bodies.is_empty() else Vector3.ZERO
		check("the piece that was falling is where it was", bodies.size() == w.pieces and w.pieces > 0 and c.distance_to(w.body) < 0.6, "%d piece(s), %.2f m off" % [bodies.size(), c.distance_to(w.body)])
	await _wait_settled()
	await get_tree().create_timer(1.0).timeout
	var feet := scene.walker.feet
	check("the player stands where it stood, looking the same way, the same things in hand", scene.walker.active and feet.distance_to(w.feet) < 0.1
			and cam.get_heading().dot(w.heading) > 0.9999 and absf(cam.get_pitch() - float(w.pitch)) < 0.001 and scene.tool.size_index == 5 and scene.tool.bucket_units == 777,
			"%.3f m off" % feet.distance_to(w.feet))
	if not w.die:
		var landed: bool = await _wait(func(): return int(scene.physics.get_body_stats().bodies) == 0, 30000)
		check("the piece falls on, rests and is ground again", landed and scene.edits.get_count() > w.edits, "%d edits now" % scene.edits.get_count())
	var apart := _apart(w.fan, _fan(w.eye, w.d * w.g))
	check("the pit is the same", apart < 0.001, "%.4f m apart" % apart)
	var depth: float = await _mean_depth(w.d * (w.g - 2.3))
	check("the pond is as full and as deep", absf(m3 - w.m3) < 0.02 and absf(depth - w.depth) < 0.1, "%.2f m3 of %.2f, %.2f m deep (%.2f)" % [m3, w.m3, depth, w.depth])
	await _wait(scene.tool.water_ready, 3000)
	check("the spring is there", scene.water.remove_source(w.spring.x, w.spring.z) > 0, str(w.spring))
	await _shot_here("loaded")
	var dir := scene.saver.path.get_base_dir()
	var had := DirAccess.get_files_at(dir)
	var stem := scene.saver.path.get_file().get_basename() + "_"
	scene.saver.new_planet()
	for n in DirAccess.get_files_at(dir):
		if n.begins_with(stem) and n.ends_with(".save") and not had.has(n):
			root.set_meta(&"new_planet", dir.path_join(n))
	if not root.has_meta(&"new_planet"):
		check("the old planet's file is set aside", false, dir)
		root.set_meta(&"new_planet", "")


## A shore: a direction on the sea's edge and the level way out to sea, with land behind it.
func _shore() -> Array:
	var r := scene.planet.get_radius()
	for i in 4000:
		var y := 1.0 - (float(i) + 0.5) / 2000.0
		var rr := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := float(i) * 2.39996323
		var d := Vector3(cos(phi) * rr, y, sin(phi) * rr)
		var h := scene.planet.surface_radius(d) - r
		if absf(h) > 3.0 or d.dot(scene.SUN_DIR.normalized()) < 0.5:
			continue
		var e1 := d.cross(Vector3.UP).normalized()
		var e2 := d.cross(e1)
		for k in 16:
			var a := float(k) * TAU / 16.0
			var out := e1 * cos(a) + e2 * sin(a)
			var prev := scene.planet.surface_radius((d * r - out * 40.0).normalized()) - r
			for m in range(-39, 40):
				var q := (d * r + out * float(m)).normalized()
				var hq := scene.planet.surface_radius(q) - r
				if prev >= 0.0 and hq < 0.0:
					var sea := scene.planet.surface_radius((q * r + out * 25.0).normalized()) - r
					var land := scene.planet.surface_radius((q * r - out * 7.0).normalized()) - r
					if sea < -4.0 and land > 0.6 and land < 3.0:
						return [q, (out - q * out.dot(q)).normalized()]
				prev = hq
	return [Vector3.UP, Vector3.RIGHT]


## A steady slope on dry land, and the way down it.
func _hill() -> Array:
	var r := scene.planet.get_radius()
	for i in 4000:
		var y := 1.0 - (float(i) + 0.5) / 2000.0
		var rr := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := float(i) * 2.39996323
		var d := Vector3(cos(phi) * rr, y, sin(phi) * rr)
		var h := scene.planet.surface_radius(d) - r
		if h < 25.0 or h > 90.0 or d.dot(scene.SUN_DIR.normalized()) < 0.5:
			continue
		var e1 := d.cross(Vector3.UP).normalized()
		var e2 := d.cross(e1)
		for k in 8:
			var a := float(k) * TAU / 8.0
			var down := e1 * cos(a) + e2 * sin(a)
			var ok := true
			var prev := h
			for m in range(1, 11):
				var hq := scene.planet.surface_radius((d * r + down * 2.0 * m).normalized()) - r
				ok = ok and prev - hq > 0.5 and prev - hq < 1.6
				prev = hq
			if ok:
				return [d, down]
	return [Vector3.UP, Vector3.RIGHT]


## Ore (section 24): the nearest deposits to a spot on land found by asking the voxels, dug open and looked at from near and from
## further than ring 0 reaches; what those digs took in the scene's count, on the screen and, saved and read back, in a save.
func _ore() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(15.0, 60.0, true)
	var ground := scene.planet.surface_radius(land)
	var side := land.cross(Vector3.RIGHT).normalized()
	cam.look_from(land * (ground + 2.0), land * ground + side * 10.0)
	await _settled()
	# Ring 0's rock under the spot, every 40 cm down to 12 m: the middle of the shallowest lump of each kind.
	var g: Vector3 = scene.world.world_to_grid(land * ground)
	var best := {}
	for y in range(20, 240, 8):
		for z in range(-440, 440, 8):
			for x in range(-440, 440, 8):
				var c := Vector3i(int(g.x) + x, int(g.y) - y, int(g.z) + z)
				var m: int = (scene.world.debug_voxel(0, c) >> 16) & 255
				if m in PlanetTool.ORES and not best.has(m):
					best[m] = c
	check("ore within 22 m of a spot, in the top 12 m", best.size() >= 1, "%s" % [best.keys().map(VoxelRings.material_name)])
	var had := scene.mined.duplicate()
	var n := 0
	for m: int in best:
		var p: Vector3 = scene.world.grid_to_world(Vector3(best[m]))
		var up := p.normalized()
		var top := scene.planet.surface_radius(up)
		for h in range(0, int(top - p.length()) + 1, 1):
			scene.edit_sphere(up * (top - h), 1.6 if h < 2 else 1.3, 0, 0)
			await _frames(3)
		await _settled()
		var way := up.cross(Vector3.RIGHT).normalized()
		cam.look_from(up * (top + 1.7) + way * 1.2, p)
		await _settled()
		tool_shown(true)
		await _shot_here("ore_%s" % VoxelRings.material_name(m).replace(" ", "_"))
		tool_shown(false)
		n += 1
		if n == 1:
			cam.look_from(up * (top + 45.0) + way * 20.0, p)
			await _settled()
			await _shot_here("ore_from_50_m")
	await _wait(func() -> bool: return not scene.world.is_counting_digs(), 5000)
	await _frames(3)
	var ores := 0
	for m: int in best:
		ores += 1 if int(scene.mined.get(m, 0)) > int(had.get(m, 0)) else 0
	check("what was dug is counted, ore by ore", ores == best.size() and int(scene.mined.get(3, 0)) > 0, ", ".join(PlanetTool.volumes(scene.mined)))
	# Just after a dig the rings are thrown away: its count still comes.
	var before := int(scene.mined.get(2, 0)) + int(scene.mined.get(3, 0))
	var away := (land + side * 0.02).normalized()
	scene.edit_sphere(away * scene.planet.surface_radius(away), 6.0, 0, 0)
	scene._build_rings(cam.global_position)
	await _wait(func() -> bool: return int(scene.mined.get(2, 0)) + int(scene.mined.get(3, 0)) > before, 8000)
	await _frames(90)  # (several workers count it)
	var got := (int(scene.mined.get(2, 0)) + int(scene.mined.get(3, 0)) - before) * PlanetTool.VOXEL_M3
	check("a dig just before the rings are left is counted", got > 200.0, "%.0f m³ of a half ball of 452" % got)
	var state: Dictionary = bytes_to_var(scene.saver._state())
	check("the save keeps it", state.get("mined", {}) == scene.mined, "%d materials" % scene.mined.size())
	await _settled()


func _key(code: Key, ctrl := false) -> void:
	for down: bool in [true, false]:
		var k := InputEventKey.new()
		k.keycode = code
		k.pressed = down
		k.ctrl_pressed = ctrl
		get_viewport().push_input(k)


## A mouse button as it comes from outside: down and up, or down (`hold` > 0) or up (< 0) alone.
func _mouse(button: MouseButton, hold := 0.0) -> void:
	for down: bool in ([true, false] if hold == 0.0 else [hold > 0.0]):
		var b := InputEventMouseButton.new()
		b.button_index = button
		b.pressed = down
		b.position = Vector2(640, 400)
		Input.parse_input_event(b)
		Input.flush_buffered_events()


func _click(at: Vector2, button := MOUSE_BUTTON_LEFT, shift := false) -> void:
	var m := InputEventMouseMotion.new()
	m.position = at
	get_viewport().push_input(m)
	for down: bool in [true, false]:
		var b := InputEventMouseButton.new()
		b.position = at
		b.button_index = button
		b.pressed = down
		b.shift_pressed = shift
		get_viewport().push_input(b)
	await _frames(2)


func _slot_at(area: StringName, i: int) -> Vector2:
	for s: InvSlot in scene.items.screen._slots:
		if not s.addr.is_empty() and s.addr.area == area and int(s.addr.index) == i:
			return s.get_global_rect().get_center()
	return Vector2(-1, -1)


## The inventory on the planet (section 27): survival from the landing kit to a smelted ingot, with real clicks in the
## screen; the scanner; chests that stand, hold, fall and stop the walker; dropped things; what is saved.
func _items() -> void:
	var cam := scene.camera
	var it := scene.items
	var inv := it.inv
	var flat := _find(15.0, 120.0, true)
	var side := flat.cross(Vector3.RIGHT).normalized()
	var g := scene.planet.surface_radius(flat)
	scene.walker.place(flat * (g + 0.1))
	cam.move_enabled = false
	await _settled()
	await get_tree().create_timer(0.5).timeout
	await _wait(func() -> bool: return ItemIcons.ready, 5000)
	check("creative: the kit, and every item has its icon", inv.creative and inv.main_hand().id == &"creative_digger" and inv.offhand().id == &"dirt" and ItemIcons.ready,
			"%d items; models %.0f ms, read back %.0f ms" % [ItemCatalog.ids().size(), ItemIcons.made_ms, ItemIcons.read_ms])
	it.shown = true
	it.held.force_visible = true
	cam.look_from(cam.global_position, scene.walker.feet + side * 4.0)
	await _frames(20)
	await _shot_here("items_creative")
	it.open()
	await _frames(20)
	await _shot_here("items_creative_screen")
	it.close()
	it.set_creative(false)
	check("survival starts with a drill, a scanner and nothing to build with", inv.main_hand().id == &"hand_drill" and inv.offhand() == null and not scene.tool.use(false), "")

	# Dig: what is taken comes in, to the litre; what is built with goes out, no more than was open.
	cam.scripted = true
	cam.look_from(cam.global_position, scene.walker.feet + side * 2.5)
	var had := scene.mined.duplicate()
	for i in 4:
		scene.tool.size_index = 12
		scene.tool.use(true)
		await _frames(4)
	await _wait(func() -> bool: return not scene.world.is_counting_digs(), 5000)
	await _frames(3)
	var dug := 0
	for m: int in scene.mined:
		dug += int(scene.mined[m]) - int(had.get(m, 0))
	var carried := inv.count_of({"id": &"dirt", "tag": ""}) + inv.count_of({"id": &"rock", "tag": ""})
	check("four digs of the hand drill's 0.5 m are carried", dug > 8000 and absi(dug / 8 - carried) <= 3, "%d voxels, %d L" % [dug, carried])
	inv.set_slot(Inventory.addr(&"offhand", 0), ItemStack.make(&"sand", 2000))
	inv.changed.emit()
	var ground := inv.count_of({"id": &"dirt", "tag": ""}) + inv.count_of({"id": &"rock", "tag": ""})
	scene.tool.use(false)
	await _wait(func() -> bool: return not scene.world.is_counting_digs(), 5000)
	await _frames(3)
	var used := 2000 - inv.count_of({"id": &"sand", "tag": ""})
	var given := inv.count_of({"id": &"dirt", "tag": ""}) + inv.count_of({"id": &"rock", "tag": ""}) - ground
	var again := scene.mined.duplicate()
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_basis.z, 8.0)
	scene.edit_sphere(hit.position, 2.0, 0, 0)
	await _wait(func() -> bool: return not scene.world.is_counting_digs(), 5000)
	await _frames(3)
	var back := (int(scene.mined.get(7, 0)) - int(again.get(7, 0))) / 8.0
	check("a build uses up what it makes, and gives back the ground it took", absf(used - back) <= 2.0 and given > 20 and given < used, "%d L used, %.1f L of sand dug out again; %d L of ground given" % [used, back, given])

	# Crafting, by clicks: a workbench from rock.
	inv.set_slot(Inventory.addr(&"offhand", 0), null)
	for a: StringName in [&"hotbar_0", &"hotbar_1", &"main"]:
		for i in inv.area_size(a):
			inv.set_slot(Inventory.addr(a, i), null)
	inv.add_item(ItemStack.make(&"hand_drill"))
	inv.add_item(ItemStack.make(&"rock", 3000))
	it.open()
	await _frames(3)
	var cell := it.screen.recipe_cell("Workbench")
	await _click(cell.get_global_rect().get_center())
	await _click(it.screen.result_slot().get_global_rect().get_center())
	await _shot_here("items_craft")
	var made := inv.cursor != null and inv.cursor.id == &"workbench"
	await _click(_slot_at(&"hotbar_0", 4))
	check("a workbench made by clicks in the screen", made and inv.cursor == null and inv.get_slot(Inventory.addr(&"hotbar_0", 4)) != null
			and inv.count_of({"id": &"rock", "tag": ""}) == 2600, "%d L of rock left of 3000" % inv.count_of({"id": &"rock", "tag": ""}))
	_key(KEY_TAB)
	await _frames(2)
	check("Tab closes it", it.screen == null, "")

	# Put down, opened, used.
	var spot := (flat * g - side * 3.0).normalized()
	var at := spot * scene.planet.surface_radius(spot)
	cam.scripted = true
	cam.look_from(cam.global_position, at)
	await _frames(3)
	inv.select_slot(4)
	var down := it.put_down(inv.main_addr(), scene.world.raycast(cam.global_position, -cam.global_basis.z, 8.0))
	await _frames(40)
	var bench: String = it.placed.things.keys()[0] if down else ""
	check("the workbench stands, out of the hand, and can be crafted at", down and inv.main_hand() == null and it.placed.things[bench].rest and it.stations_near() == [&"workbench"]
			and it.thing_looked_at(INF) == bench, it._message)
	inv.add_item(ItemStack.make(&"iron_ore", 250))
	inv.add_item(ItemStack.make(&"coal", 60))
	it.open_thing(bench)
	await _frames(3)
	cell = it.screen.recipe_cell("Furnace")
	await _click(cell.get_global_rect().get_center())
	await _shot_here("items_workbench")
	await _click(it.screen.result_slot().get_global_rect().get_center(), MOUSE_BUTTON_LEFT, true)
	it.close()
	check("a furnace made at it, and what was in the grid given back", inv.count_of({"id": &"furnace", "tag": ""}) >= 1, "%d furnaces, %d L of rock" % [inv.count_of({"id": &"furnace", "tag": ""}), inv.count_of({"id": &"rock", "tag": ""})])
	inv.select_item(&"furnace")
	cam.scripted = true
	var spot2 := (at - flat.cross(side) * 1.6).normalized()
	cam.look_from(cam.global_position, spot2 * scene.planet.surface_radius(spot2))
	await _frames(3)
	var two := it.put_down(inv.main_addr(), scene.world.raycast(cam.global_position, -cam.global_basis.z, 8.0))
	var oven: String = it.placed.things.keys().back()
	it.open_thing(oven)
	await _frames(3)
	for id: StringName in [&"iron_ore", &"coal"]:
		for a: Dictionary in inv.all_addrs():
			if a.area != &"chest" and inv.get_slot(a) != null and inv.get_slot(a).id == id:
				await _click(_slot_at(a.area, a.index), MOUSE_BUTTON_LEFT, true)
	it.clock += 7.0
	it.placed.settle_furnaces()
	await _frames(3)
	await _shot_here("items_furnace")
	it.close()
	it.clock += 30.0
	it.placed.settle_furnaces()
	var out: ItemStack = it.placed.slots_of(oven)[Smelting.OUTPUT]
	var ore: ItemStack = it.placed.slots_of(oven)[Smelting.INPUT]
	check("the furnace smelts, and on with the screen shut", two and out != null and out.id == &"iron_ingot" and out.count == 2 and ore != null and ore.count == 50, "%s ingots, %s L of ore left" % [out.count if out != null else 0, ore.count if ore != null else 0])
	cam.scripted = true
	cam.look_from(cam.global_position, (at + spot2 * at.length()) * 0.5)
	await _frames(60)
	await _shot_here("items_placed")

	# The walker walks into the bench and is stopped; on it, it stands.
	var t: Dictionary = it.placed.things[bench]
	var to: Vector3 = (t.pos - scene.walker.feet).normalized()
	scene.walker.scripted_wish = to
	await get_tree().create_timer(1.5).timeout
	var apart := scene.walker.feet.distance_to(t.pos)
	scene.walker.scripted_wish = Vector3.ZERO
	scene.walker.place(t.pos + t.pos.normalized() * 1.5)
	await get_tree().create_timer(1.2).timeout
	var over: float = scene.walker.feet.length() - t.pos.length()
	check("the walker is stopped by a thing, and stands on it", apart > 0.5 and apart < 1.2 and absf(over - t.half.y * 2.0) < 0.03 and scene.walker.grounded, "%.2f m from its middle; %.2f m over its foot, it is %.2f high" % [apart, over, t.half.y * 2.0])
	scene.walker.place(flat * (g + 1.0) + side * 1.0)

	# Its ground dug away it falls; broken, what it held falls out and is picked up.
	var foot: float = t.pos.length()
	scene.edit_sphere(t.pos - t.pos.normalized() * 0.8, 1.2, 0, 0)
	await get_tree().create_timer(1.5).timeout
	check("its ground dug away, it falls and stands again", foot - t.pos.length() > 0.6 and t.rest, "%.2f m down" % (foot - t.pos.length()))
	it.placed.break_thing(oven)
	await get_tree().create_timer(1.3).timeout
	var lying := it.drops.drops.size()
	var still: bool = it.drops.drops.all(func(d: Dictionary) -> bool: return d.rest)
	await _shot_here("items_dropped")
	var box: PackedByteArray = scene.saver._state()
	scene.walker.place((it.drops.drops[0].pos as Vector3) * 1.0001)
	cam.scripted = false
	await get_tree().create_timer(1.0).timeout
	cam.scripted = true
	check("broken, what it held lies there, and is picked up by going near", lying >= 3 and still and inv.count_of({"id": &"iron_ingot", "tag": ""}) == 2, "%d things lay there, %d are left" % [lying, it.drops.drops.size()])

	# The scanner: what it finds is there, and is the ore a walk over the voxels finds.
	inv.add_item(ItemStack.make(&"deep_scanner"))
	cam.look_from(flat * (g + 1.7), flat * (g - 6.0) + side * 12.0)
	await _frames(70)
	var t0 := Time.get_ticks_usec()
	var asked := it.scan()
	var main_ms := (Time.get_ticks_usec() - t0) / 1000.0
	await _wait(func() -> bool: return not it.scanner.is_busy(), 10000)
	var took := (Time.get_ticks_usec() - t0) / 1000.0
	await _frames(20)
	var found := it.scanner.found
	await _shot_here("items_scan")
	var near: Dictionary = found[0] if not found.is_empty() else {}
	var counted := {}
	if not near.is_empty():
		var was := scene.mined.duplicate()
		scene.edit_sphere(near.position, near.radius + 0.1, 0, 0)
		await _wait(func() -> bool: return not scene.world.is_counting_digs(), 8000)
		await _frames(3)
		for m: int in scene.mined:
			counted[m] = int(scene.mined[m]) - int(was.get(m, 0))
	var m0 := int(ItemCatalog.get_def(near.item).material) if not near.is_empty() else 0
	check("the scanner finds ore, as much as digging it out gives", asked and found.size() >= 3 and absf(counted.get(m0, 0) / 8.0 - near.litres) < 1.0,
			"%d lumps within 60 m; the nearest %s: said %.0f L, dug %.0f L; asking %.2f ms, all counted after %.0f ms" % [found.size(), near.get("item", ""), near.get("litres", 0.0), counted.get(m0, 0) / 8.0, main_ms, took])
	var first: Vector3 = near.get("position", Vector3.ZERO)
	await get_tree().create_timer(1.1).timeout
	it.scan()
	await _wait(func() -> bool: return not it.scanner.is_busy(), 10000)
	await _frames(3)
	check("dug out, it is not found again", it.scanner.pulses == 2 and it.scanner.found.all(func(f: Dictionary) -> bool: return f.position != first), "%d lumps now" % it.scanner.found.size())

	# The keys and the mouse, as they come in play.
	it.scanner.clear()
	var fresh := (flat * g - side * 9.0).normalized()  # no holes here
	scene.walker.place(fresh * (scene.planet.surface_radius(fresh) + 0.1))
	cam.look_from(cam.global_position, scene.walker.feet - side * 2.5)
	await get_tree().create_timer(1.0).timeout
	inv.set_slot(Inventory.addr(&"hotbar_0", 0), ItemStack.make(&"hand_drill"))
	inv.set_slot(Inventory.addr(&"hotbar_0", 3), ItemStack.make(&"chest", 2))
	inv.select_slot(1)
	cam.scripted = false
	cam._captured = true
	_key(KEY_4)
	var keys := inv.active_slot == 3
	_mouse(MOUSE_BUTTON_WHEEL_DOWN)
	keys = keys and inv.active_slot == 4
	_mouse(MOUSE_BUTTON_WHEEL_UP)
	_key(KEY_Z)
	keys = keys and not inv.offhand_up
	_key(KEY_Z)
	_key(KEY_X)
	keys = keys and inv.active_hotbar == 1
	_key(KEY_X)
	await _frames(3)
	var stood := it.placed.things.size()
	_mouse(MOUSE_BUTTON_RIGHT)
	await _frames(30)
	var put := it.placed.things.size() == stood + 1
	_mouse(MOUSE_BUTTON_RIGHT)
	await _frames(3)
	var opened := it.screen != null and inv.chest_title == "Chest"
	_key(KEY_E)
	await _frames(3)
	cam._captured = true  # (a test window never captures it)
	var shut := it.screen == null and not cam.scripted
	_mouse(MOUSE_BUTTON_LEFT)
	await _frames(3)
	var broke := it.placed.things.size() == stood
	_key(KEY_1)
	var edits := scene.edits.get_count()
	_mouse(MOUSE_BUTTON_LEFT, 0.6)
	await get_tree().create_timer(0.6).timeout
	_mouse(MOUSE_BUTTON_LEFT, -1.0)
	var digs := scene.edits.get_count() - edits
	cam._captured = false
	cam.scripted = true
	check("keys and mouse in play: slots, put down, open, shut, break, dig", keys and put and opened and shut and broke and digs >= 2, "slots %s, put %s, opened %s, shut %s, broke %s, %d edits (digs, and what fell of them) in 0.6 s; %s" % [keys, put, opened, shut, broke, digs, it._message])

	# What many of them cost a frame.
	for i in 30:
		var p := (flat * g + side.rotated(flat, i * 0.21) * (5.0 + i % 3)).normalized()
		it.placed.place(&"chest", p * (scene.planet.surface_radius(p) + 0.1), side, [], true)
		it.drops.spawn(ItemStack.make(&"rock", 5), p * (scene.planet.surface_radius(p) + 0.6))
		it.drops.spawn(ItemStack.make(&"coal", 5), p * (scene.planet.surface_radius(p) + 0.9))
	await get_tree().create_timer(2.0).timeout
	var ms := []
	for i in 120:
		var t1 := Time.get_ticks_usec()
		it.placed._physics_process(0.016)
		it.drops._physics_process(0.016)
		it.placed.hold(scene.walker.feet, side * 0.05)
		it._process(0.0)
		ms.append((Time.get_ticks_usec() - t1) / 1000.0)
	ms.sort()
	check("30 chests and 60 things lying about cost little", ms[60] < 0.6, "%.3f ms a frame, at most %.3f" % [ms[60], ms[119]])

	# Saved and back; the other mode's things are its own.
	var state: Dictionary = bytes_to_var(box)
	it.set_creative(true)
	check("creative has its own things", inv.main_hand().id == &"creative_digger" and inv.count_of({"id": &"iron_ore", "tag": ""}) == 0, "")
	it.restore(state.items)
	check("the save keeps what is carried, put down and lying about", not inv.creative and it.placed.things.size() == 1 and it.drops.drops.size() == lying and inv.count_of({"id": &"rock", "tag": ""}) > 0, "%d put down, %d lying" % [it.placed.things.size(), it.drops.drops.size()])
	it.placed.clear()
	it.drops.clear()
	it.scanner.clear()
	it.set_creative(true)
	it.shown = false
	it.held.force_visible = false
	scene.set_walking(false)
	await _settled()


## The label of what a dig took, in a picture without the mouse captured.
func tool_shown(on: bool) -> void:
	scene.tool.shown = on


func _median_of(key: String, frames: int) -> float:
	var all := []
	for i in frames:
		await get_tree().process_frame
		all.append(float(scene.renderer.get_stats().get(key, 0.0)))
	all.sort()
	return all[all.size() / 2]


## Mean brightness of a part of a picture, and how much of it is at least `least` from another picture.
func _changed_share(a: Image, b: Image, least := 0.03) -> float:
	var n := 0
	var all := 0
	for y in range(0, a.get_height(), 6):
		for x in range(0, a.get_width(), 6):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			all += 1
			n += 1 if maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b))) >= least else 0
	return float(n) / all


func _grab() -> Image:
	var im := get_viewport().get_texture().get_image()
	im.convert(Image.FORMAT_RGB8)
	return im


## Clouds and ground fog (section 25): pictures from the ground, over the clouds and from space, with their GPU time; that the sky
## drawn under a thin cloud is Godot's own; that a still view is still; none in a cave; the clouds' shadows on the ground.
func _air_look() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var land := _find(3.0, 25.0)
	var g := scene.planet.surface_radius(land)
	var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
	var sun := scene.SUN_DIR.normalized()
	var views := {
		"ground": [land * (g + 2.0), land * (g + 45.0) + east * 200.0],
		"fog": [land * (g + 16.0), land * (g - 8.0) + east * 160.0],
		"above": [land * (r + 620.0), land * (r + 250.0) + east * 900.0],
		"orbit": [(sun + Vector3(-0.9, 0.3, 0.2)).normalized() * 5200.0, Vector3(60.0, 0.0, 90.0)],
	}
	for v: String in views:
		cam.look_from(views[v][0], views[v][1])
		await _settled()
		for amount: Array in [[0.0, 0.0, "off"], [0.34, 0.6, "few"], [0.55, 1.3, "many"], [0.85, 1.3, "overcast"]]:
			if amount[2] == "overcast" and v != "ground":
				continue
			_air(amount[0], amount[1], 0.7)
			await _frames(90)
			var ms: float = await _median_of("air_gpu_ms", 40)
			await _shot_here("air_%s_%s" % [v, amount[2]])
			print("[planet]    %s, %s: air pass %.3f, sun pass %.3f, planet pass %.3f ms GPU" % [v, amount[2], ms, await _median_of("shadow_gpu_ms", 30), await _median_of("planet_gpu_ms", 30)])
	# Clouds far to the side: the sky they leave alone must look as it did; where a faint one lies the sky under it is ours.
	cam.look_from(land * (g + 2.0), land * (g + 80.0) + east * 100.0)
	await _settled()
	_air(0.0, 0.0)
	await _frames(60)
	var bare := _grab()
	_air(0.0001, 0.0, 0.7)
	await _frames(60)
	var least := _changed_share(bare, _grab(), 0.02)
	_air(0.45, 0.0, 0.7)
	await _frames(90)
	var one := _grab()
	await _frames(30)
	var moved := 0.0
	var two := _grab()
	for y in range(0, one.get_height(), 5):
		for x in range(0, one.get_width(), 5):
			moved += absf(one.get_pixel(x, y).get_luminance() - two.get_pixel(x, y).get_luminance())
	moved *= 255.0 / ((one.get_height() / 5) * (one.get_width() / 5))
	var most := _changed_share(bare, two, 0.03)
	check("clouds fill a part of the sky, and hardly any at almost none", most > 0.1 and least < 0.12, "%.0f%% of the picture changed; at almost none %.1f%%" % [most * 100.0, least * 100.0])
	check("held clouds stand still", moved < 0.7, "%.2f of 255 on average between two pictures 30 frames apart" % moved)
	# In a hollow under the ground there is neither, whatever lies over it.
	scene.edit_sphere(land * (g - 9.0), 4.0, 0, 0)
	cam.look_from(land * (g - 9.0), land * (g - 9.5) + east * 3.0)
	var shade: int = scene.renderer.get_ambient_shade()
	for r2 in scene.renderers:
		r2.set_ambient_shade(0)
	await _settled()
	_air(0.0, 0.0)
	await _frames(60)
	var dry := _grab()
	_air(0.85, 1.3, 0.7)
	await _frames(60)
	var under := _changed_share(dry, _grab(), 0.02)
	check("no fog and no cloud under the ground", under < 0.005 and dry.get_pixel(200, 200).get_luminance() > 0.05, "%.2f%% of the picture differs" % (under * 100.0))
	for r2 in scene.renderers:
		r2.set_ambient_shade(shade)
	# Shadows: looking down from over the clouds' heads there are dark and light patches; without clouds the ground is as bright all over.
	_air(0.0, 0.0)
	var up := sun
	for k in 60:
		var d := (sun + Vector3(rng_at(k), rng_at(k + 100), rng_at(k + 200)) * 0.25).normalized()
		if scene.planet.surface_radius(d) - r > 20.0:
			up = d
			break
	cam.look_from(up * (r + 270.0), up * r + up.cross(Vector3.RIGHT).normalized() * 40.0)
	await _settled()
	await _frames(40)
	var lit := _grab()
	_air(0.45, 0.0, 0.7)
	await _frames(60)
	var shaded := _grab()
	var darker := 0
	var alike := 0
	var all := 0
	for y in range(0, lit.get_height(), 8):
		for x in range(0, lit.get_width(), 8):
			var a := lit.get_pixel(x, y).get_luminance()
			var b := shaded.get_pixel(x, y).get_luminance()
			all += 1
			darker += 1 if b < a * 0.85 else 0
			alike += 1 if absf(a - b) < 0.05 * a + 0.01 else 0
	await _shot_here("air_shadows")
	check("clouds throw shadows on the ground", darker > all / 50, "%.0f%% of the ground under them is darker, %.0f%% as it was" % [100.0 * darker / all, 100.0 * alike / all])
	_air(0.0, 0.0)


func rng_at(k: int) -> float:
	return sin(k * 12.9898) * 43758.5453 - floorf(sin(k * 12.9898) * 43758.5453) - 0.5


## Glass (section 25): a white hut on open ground with four coloured panes in its sunny side, from inside and out; the colour the
## sun throws on its floor through each; what glass costs where there is some, and where there is none.
func _glass() -> void:
	var cam := scene.camera
	cam.scripted = true
	var land := _find(25.0, 120.0, true)
	var g := scene.planet.surface_radius(land)
	var sun := scene.SUN_DIR.normalized()
	var toward := (sun - land * sun.dot(land)).normalized()
	var side := land.cross(toward).normalized()
	cam.look_from(land * (g + 3.0) - toward * 6.0, land * (g + 1.0) + toward * 4.0)
	await _settled()
	await _frames(60)
	var before: float = await _median_of("march_gpu_ms", 60)
	var white := VoxelRings.make_value(Color(0.85, 0.85, 0.85), 3)
	var c := land * (g + 1.5)
	# A ball of stone hollowed out, a slice open to the sky side: panes are balls of glass set in its sunny wall.
	scene.edit_sphere(c, 5.0, 1, white)
	scene.edit_sphere(c, 4.4, 0, 0)
	await _settled()
	var colours := [&"red_glass", &"green_glass", &"blue_glass", &"amber_glass"]
	var panes := []
	for k in 4:
		var way := (sun + side * (0.42 * k - 0.63)).normalized()
		var at := c + way * 4.7
		scene.edit_sphere(at, 0.62, 0, 0)
		panes.append([at, way])
	await _settled()
	await _frames(40)
	cam.look_from(c + sun * 3.2 - land * 0.6, c - sun * 4.0)
	await _settled()
	await _frames(90)
	await _shot_here("glass_holes")
	for k in 4:
		scene.edit_sphere(panes[k][0], 0.68, 1, ItemCatalog.value_of(colours[k]))
	await _settled()
	await _wait(func() -> bool: return float(scene.renderer.get_stats().get("glass_compile_ms", -1.0)) >= 0.0, 20000)
	await _frames(90)
	print("[planet]    the passes for glass were made in %.0f ms" % float(scene.renderer.get_stats().get("glass_compile_ms", 0.0)))
	await _shot_here("glass_floor")
	# Where the sun through each pane's middle meets the hut, seen by the camera.
	var img := _grab()
	var right := 0
	var told := PackedStringArray()
	for k in 4:
		var hit: Dictionary = scene.world.raycast(panes[k][0] - sun * 1.0, -sun, 12.0)
		if hit.is_empty():
			continue
		var p: Vector3 = hit.position
		if cam.is_position_behind(p):
			told.append("%s: out of the picture" % colours[k])
			continue
		var px := Vector2i(cam.unproject_position(p) * Vector2(img.get_size()) / get_viewport().get_visible_rect().size)
		if not Rect2i(Vector2i(8, 8), img.get_size() - Vector2i(16, 16)).has_point(px):
			told.append("%s: out of the picture" % colours[k])
			continue
		var seen := _mean_tone(img, Rect2i(px - Vector2i(6, 6), Vector2i(12, 12)))
		var want: Color = ItemCatalog.get_def(colours[k]).colour
		var big := maxf(want.r, maxf(want.g, want.b))
		var ok := true
		for ch in 3:
			if want[ch] == big:
				ok = ok and seen[ch] >= maxf(seen.r, maxf(seen.g, seen.b)) - 0.02
			elif want[ch] < big * 0.45:
				ok = ok and seen[ch] < maxf(seen.r, maxf(seen.g, seen.b)) * 0.8
		right += 1 if ok else 0
		told.append("%s: %.2f %.2f %.2f" % [colours[k], seen.r, seen.g, seen.b])
	check("the sun throws each pane's colour on the floor", right >= 3, "%d of 4: %s" % [right, ", ".join(told)])
	cam.look_from(c + sun * 9.0 + side * 1.0, c + sun * 4.0)
	await _settled()
	await _frames(90)
	await _shot_here("glass_outside")
	# A clear and a blue ball side by side on open ground: the sky and land behind them seen through them.
	var by := land * (g + 1.2) - toward * 14.0
	scene.edit_sphere(by + side * 1.6, 1.4, 1, ItemCatalog.value_of(&"glass"))
	scene.edit_sphere(by - side * 1.6, 1.4, 1, ItemCatalog.value_of(&"blue_glass"))
	var eye_d := (by - toward * 6.0).normalized()
	cam.look_from(eye_d * (maxf(scene.planet.surface_radius(eye_d), by.length()) + 1.6), by + land * 0.4)
	await _settled()
	await _frames(90)
	await _shot_here("glass_balls")
	var top: Dictionary = scene.world.raycast(by - side * 1.6 + land * 4.0, -land, 8.0)
	check("glass is solid to stand on", not top.is_empty() and absf(top.position.length() - (by - side * 1.6).length() - 1.4) < 0.15, "its top %.2f m over its middle" % ((top.position.length() - (by - side * 1.6).length()) if not top.is_empty() else -1.0))
	# Kept: a store read back from the bytes of this one knows there is glass in it, and has the same edits.
	var again := VoxelPlanetEdits.new()
	for k in scene.areas.size():
		again.add_area(scene.areas[k][0], scene.areas[k][1])
	for e: Variant in VoxelPlanetEdits.unpack(scene.edits.pack(0, 1 << 28)):
		if e is VoxelMaskEdits:
			again.add_masks(e)
		else:
			again.add_sphere(e[0], e[1], e[2], e[3])
	check("glass is known again from the bytes of the edits", again.has_material(13) and not VoxelPlanetEdits.new().has_material(13) and again.fingerprint(1 << 20) == scene.edits.fingerprint(1 << 20), "%d edits" % again.get_count())
	cam.look_from(land * (g + 3.0) - toward * 6.0, land * (g + 1.0) + toward * 4.0)
	await _settled()
	for turn in 2:
		var ms := []
		for on: bool in [true, false]:
			for r in scene.renderers:
				r.set_glass(on)
			await _frames(20)
			ms.append("march %.3f, sun %.3f, sky %.3f" % [await _median_of("march_gpu_ms", 40), await _median_of("shadow_gpu_ms", 40), await _median_of("sky_gpu_ms", 40)])
		print("[planet]    the hut from outside: with glass seen through %s; as stone %s ms (march there before it was built %.3f)" % [ms[0], ms[1], before])
	for r in scene.renderers:
		r.set_glass(true)


## A hollow ball of stone on open ground, a hole in its sunny side: [its middle, the way to the sun, across it].
func _hut(material: Variant = null) -> Array:
	var land := _find(25.0, 120.0, true)
	var g := scene.planet.surface_radius(land)
	var sun := scene.SUN_DIR.normalized()
	var side := land.cross(sun).normalized()
	var c := land * (g + 2.5)
	scene.camera.scripted = true
	scene.camera.look_from(c, c + side)
	await _settled()
	scene.edit_sphere(c, 5.0, 1, VoxelRings.make_value(Color(0.6, 0.6, 0.6), 3))
	scene.edit_sphere(c, 4.4, 0, 0)
	scene.edit_sphere(c + sun * 4.7, 0.6, 0, 0)
	if material != null:
		scene.edit_sphere(c + sun * 4.7, 0.62, 1, material)
	await _settled()
	return [c, sun, side]


## Mean brightness and colour around where a place of the world is in the picture.
func _tone_at(img: Image, p: Vector3, half := 5) -> Color:
	var px := Vector2i(scene.camera.unproject_position(p) * Vector2(img.get_size()) / get_viewport().get_visible_rect().size)
	return _mean_tone(img, Rect2i(px - Vector2i(half, half), Vector2i(2 * half, 2 * half)))


## Shafts of light (section 26): in the dark hut the beam through the hole is seen from the side and nothing else changes; through a
## red pane it is red; hills' shadows in the fog; what it costs.
func _shafts() -> void:
	var h: Array = await _hut()
	var c: Vector3 = h[0]
	var sun: Vector3 = h[1]
	var side: Vector3 = h[2]
	var eye := c - side * 3.6 - sun * 0.8
	scene.camera.look_from(eye, c + sun * 0.8 + side * 0.4)
	await _settled()
	var pics := []
	var turn := 0
	for on: bool in [false, true]:
		_air(0.0, 0.0, 0.7, on)
		await _wait(func() -> bool: return not on or float(scene.renderer.get_stats().get("air_gpu_ms", 0.0)) > 0.0, 15000)
		await _frames(90)
		pics.append(_grab())
		await _shot_here("shafts_%s" % ["off", "on"][turn])
		turn += 1
	var beam := c + sun * 1.6
	var beside := beam + sun.cross(side).normalized() * 1.5
	var gain := _tone_at(pics[1], beam).get_luminance() - _tone_at(pics[0], beam).get_luminance()
	var stray := absf(_tone_at(pics[1], beside).get_luminance() - _tone_at(pics[0], beside).get_luminance())
	check("the sun through a hole is seen in the air of a dark room, beside it there is nothing", gain > 0.04 and stray < 0.012, "the beam %.3f brighter, 1.5 m beside it %.3f" % [gain, stray])
	var a := _grab()
	await _frames(20)
	var b := _grab()
	var moved := 0.0
	for y in range(0, a.get_height(), 5):
		for x in range(0, a.get_width(), 5):
			moved += absf(a.get_pixel(x, y).get_luminance() - b.get_pixel(x, y).get_luminance())
	moved *= 255.0 / ((a.get_height() / 5) * (a.get_width() / 5))
	check("the beam stands still", moved < 0.7, "%.2f of 255 on average between two pictures 20 frames apart" % moved)
	print("[planet]    the hut from inside: air pass %.3f ms GPU" % await _median_of("air_gpu_ms", 60))
	scene.edit_sphere(c + sun * 4.7, 0.62, 1, ItemCatalog.value_of(&"red_glass"))
	await _settled()
	await _wait(func() -> bool: return float(scene.renderer.get_stats().get("glass_compile_ms", -1.0)) >= 0.0, 20000)
	await _frames(90)
	await _shot_here("shafts_red")
	var red := _tone_at(_grab(), beam)
	check("through red glass the beam is red", red.r > 0.03 and red.r > 1.8 * maxf(red.g, red.b), "%.3f %.3f %.3f" % [red.r, red.g, red.b])
	# Outside, fog on the ground and a low sun would be best; as it is, the hut's own shadow in thick fog, and the cost of it.
	var land := c.normalized()
	scene.camera.look_from(c + side * 14.0 + land * 1.0, c - sun * 3.0)
	for on: bool in [false, true]:
		_air(0.34, 1.3, 0.7, on)
		await _settled()
		await _frames(60)
		await _shot_here("shafts_fog_%s" % ["off", "on"][int(on)])
		print("[planet]    outside in fog under clouds, shafts %s: air pass %.3f ms GPU" % [on, await _median_of("air_gpu_ms", 60)])
	_air(0.0, 0.0)


## Glass broken off (section 26): the same ball of glass in the world and as a loose piece look alike, and it colours the sun's light
## on the ground as the ball in the world does.
func _loose_glass() -> void:
	var land := _find(25.0, 120.0, true)
	var g := scene.planet.surface_radius(land)
	var sun := scene.SUN_DIR.normalized()
	var toward := (sun - land * sun.dot(land)).normalized()
	var side := land.cross(toward).normalized()
	var c := land * (g + 2.0)
	scene.camera.scripted = true
	scene.camera.look_from(c + side * 5.0 + land * 1.5, c - land * 0.8)
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR  # a pixel is one ray: FSR2 leaves every edge a little otherwise
	get_viewport().scaling_3d_scale = 1.0
	await _settled()
	_air(0.0, 0.0)
	await _frames(60)
	var bare := _grab()
	scene.edit_sphere(c, 0.9, 1, ItemCatalog.value_of(&"blue_glass"))
	await _settled()
	await _wait(func() -> bool: return float(scene.renderer.get_stats().get("glass_compile_ms", -1.0)) >= 0.0, 20000)
	await _frames(60)
	var again := _grab()
	await _frames(60)
	var whole := _grab()
	await _shot_here("loose_world")
	# The ball as a piece, not moved, and the world's own dug away.
	var at := Vector3i(scene.world.world_to_grid(c).floor())
	scene.physics.debug_show_piece(at - Vector3i(20, 20, 20), at + Vector3i(20, 20, 20), Vector3.ZERO, Vector3.UP, 0.0)
	await _frames(20)
	scene.edit_sphere(c, 1.0, 0, 0)
	await _settled()
	await _frames(90)
	var loose := _grab()
	await _shot_here("loose_piece")
	check("a ball of glass looks the same loose as in the world", int(scene.renderer.get_stats().objects_drawn) == 1 and _changed_share(whole, loose, 0.04) < 0.004 + 1.5 * _changed_share(whole, again, 0.04) and _changed_share(bare, whole, 0.04) > 0.02,
			"%.2f%% of the picture differs, %.2f%% between two of the same (%.1f%% between glass and none)" % [100.0 * _changed_share(whole, loose, 0.04), 100.0 * _changed_share(whole, again, 0.04), 100.0 * _changed_share(bare, whole, 0.04)])
	var hit: Dictionary = scene.world.raycast(c, -sun, 12.0)
	var lit := _tone_at(loose, hit.position, 4)
	var was := _tone_at(bare, hit.position, 4)
	check("the sun through it is blue on the ground", lit.b / maxf(lit.r, 0.001) > 1.5 * was.b / maxf(was.r, 0.001), "%.2f %.2f %.2f, without it %.2f %.2f %.2f" % [lit.r, lit.g, lit.b, was.r, was.g, was.b])
	print("[planet]    a loose ball of glass in view: march %.3f, pieces %.3f, sun %.3f ms GPU" % [await _median_of("march_gpu_ms", 40), await _median_of("objects_gpu_ms", 40), await _median_of("shadow_gpu_ms", 40)])
	scene.physics.debug_show_none()
	get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	get_viewport().scaling_3d_scale = 0.67


## The sky while the view turns (clouds, stars): a picture taken in the turn against one of the same view held still. What
## the picture smoothing (FSR2) is not told of the sky's way across the screen is smeared along it.
func _turning() -> void:
	var cam := scene.camera
	cam.scripted = true
	_air(0.4, 0.8, 0.3, true)
	var sun := scene.SUN_DIR.normalized()
	var line := PackedStringArray()
	var worst := 0.0
	var day := _find(40.0, 120.0)
	var night := Vector3.ZERO
	for k in 4000:
		var d := Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9 + 1.0)).normalized()
		if d.dot(sun) < -0.12 and d.dot(sun) > -0.3 and scene.planet.surface_radius(d) > scene.planet.get_radius() + 15.0:
			night = d
			break
	for part: Array in [[day, 1.0, 0.0, "day"], [night, 1.0, 0.0, "night"], [night, 4.0, 0.0, "night_fast"], [night, 1.0, 0.1, "night_walking"], [day, 0.5, 0.4, "day_flying"]]:
		var land: Vector3 = part[0]
		var turn: float = part[1]  # degrees a frame
		var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
		var at := land * (scene.planet.surface_radius(land) + 6.0)
		var end := (east + land * 0.6).normalized()
		cam.look_from(at, at + end * 10.0)
		await _wait_settled()
		for k in range(50, -1, -1):
			var way := end.rotated(land, deg_to_rad(turn * k))
			var from := at - east * float(part[2]) * k
			cam.look_from(from, from + way * 10.0)
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var pics: Array[Image] = [get_viewport().get_texture().get_image()]
		for wait in [60, 10]:
			await _frames(wait)
			await RenderingServer.frame_post_draw
			pics.append(get_viewport().get_texture().get_image())
		var size := pics[0].get_size()
		var d := [0.0, 0.0]
		var mean := 0.0
		var n := 0
		for y in range(4, size.y / 3, 2):
			for x in range(4, size.x - 4, 2):
				var s := pics[1].get_pixel(x, y).get_luminance()
				mean += s
				d[0] += absf(pics[0].get_pixel(x, y).get_luminance() - s)
				d[1] += absf(pics[2].get_pixel(x, y).get_luminance() - s)
				n += 1
		line.append("%s %.1f%% (held still %.1f%%)" % [part[3], 100.0 * d[0] / mean, 100.0 * d[1] / mean])
		worst = maxf(worst, (d[0] - d[1]) / mean)
		pics[0].save_png("res://shots/planet_turning_%s.png" % part[3])
		pics[1].save_png("res://shots/planet_turned_%s.png" % part[3])
	_air(0.0, 0.0)
	check("turning the view does not smear the clouds and the stars", worst < 0.1, "(of them only stars smaller than a pixel flicker) of the sky's light: " + "; ".join(line))


## Torches and flashlights at night (Docs/Lamp.md): in the hand, on the ground, on a wall; out again; kept in a save's shape;
## what a few and the most of them cost.
func _lights() -> void:
	var cam := scene.camera
	var it := scene.items
	cam.scripted = true
	var sun := scene.SUN_DIR.normalized()
	var d := Vector3.ZERO
	for k in 8000:
		var q := Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9 + 1.0)).normalized()
		if q.dot(sun) < -0.3 and scene.planet.surface_radius(q) > scene.planet.get_radius() + 15.0:
			d = q
			break
	var east := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
	var g := scene.planet.surface_radius(d)
	var eye := d * (g + 1.8)
	cam.look_from(eye, d * (g + 0.6) + east * 4.0)
	await _wait_settled()
	it.held.force_visible = true
	# A wall to hang one on, 4 m off.
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	for k in 7:
		for j in 4:
			scene.edit_sphere(d * (g + 0.4 + 0.7 * j) + east * 4.5 + d.cross(east) * (k - 3) * 0.7, 0.7, 1, rock)
	await get_tree().create_timer(1.0).timeout
	var hands := [Inventory.addr(&"hotbar_0", 0), Inventory.addr(&"offhand", 0)]
	it.inv.active_hotbar = 0
	it.inv.active_slot = 0
	var see := func(name: String) -> float:
		await _frames(50)
		await _shot_here("lights_" + name)
		var size := get_viewport().get_visible_rect().size
		return _mean_tone(get_viewport().get_texture().get_image(), Rect2i(size.x / 4, size.y / 4, size.x / 2, size.y / 2)).get_luminance()
	it.inv.set_slot(hands[0], null)
	it.inv.set_slot(hands[1], null)
	var dark: float = await see.call("none")
	it.inv.set_slot(hands[1], ItemStack.make(&"torch", 64))
	var torch: float = await see.call("torch_in_hand")
	it.inv.set_slot(hands[1], ItemStack.make(&"flashlight"))
	var beam: float = await see.call("flashlight_in_hand")
	check("a torch and a flashlight in the hand light the night", torch > dark + 0.02 and beam > dark + 0.02, "the middle of the view: %.3f without, %.3f torch, %.3f flashlight" % [dark, torch, beam])
	# Put down: on the wall looked at, on the ground before it.
	it.inv.set_slot(hands[1], ItemStack.make(&"torch", 64))
	var aim := func() -> Dictionary: return scene.world.raycast(cam.global_position, -cam.global_basis.z, 8.0)
	var on_wall: bool = it.put_down(hands[1], aim.call())
	var kept := it.placed.things.keys()
	var hung: bool = on_wall and it.placed.things[kept[-1]].wall != Vector3.ZERO
	var spot := func(q: Vector3) -> Vector3: return q.normalized() * scene.world.raycast(q.normalized() * (g + 3.0), -q.normalized(), 20.0).position.length()
	cam.look_from(eye, spot.call(d * g + east * 1.6 + d.cross(east) * 0.9))
	await _frames(3)
	var on_ground := it.put_down(hands[1], aim.call())
	it.inv.set_slot(hands[1], ItemStack.make(&"flashlight"))
	cam.look_from(eye, spot.call(d * g + east * 1.6 - d.cross(east) * 1.0))
	await _frames(3)
	var lies := it.put_down(hands[1], aim.call())
	it.inv.set_slot(hands[1], null)
	cam.look_from(eye - east * 1.5, d * (g + 0.9) + east * 4.0)
	var put: float = await see.call("put_down")
	await get_tree().create_timer(0.5).timeout
	var all := it.placed.things.values().all(func(t: Dictionary) -> bool: return t.rest)
	check("put down they shine on, on a wall and on the ground", hung and on_ground and lies and put > dark + 0.02 and all, "%.3f, %d of them (wall %s, ground %s, flashlight %s), all at rest: %s" % [put, it.placed.things.size(), hung, on_ground, lies, all])
	var saved := it.placed.to_save()
	for key: String in it.placed.things.keys():
		it.placed.switch_light(key)
	var out: float = await see.call("switched_off")
	it.placed.restore(saved)
	var back: float = await see.call("restored")
	check("switched off they are dark, and a save brings them back", absf(out - dark) < 0.02 and absf(back - put) < 0.02, "%.3f off, %.3f back" % [out, back])
	# The wall dug away: its torch falls.
	scene.edit_sphere(d * (g + 1.2) + east * 4.5, 3.0, 0, 0)
	await get_tree().create_timer(2.5).timeout
	check("its wall dug away, a torch falls to the ground", it.placed.things.values().filter(func(t: Dictionary) -> bool: return t.wall != Vector3.ZERO).is_empty() and it.placed.things.size() == 3, "")
	# The cost: 3, then 23.
	var few: float = await _median_of("lamp_gpu_ms", 40)
	for k in 20:
		var q := d * (g + 1.0) + east * (1.0 + k % 5 * 1.6) + d.cross(east) * ((k / 5) - 1.5) * 1.8
		var hit: Dictionary = scene.world.raycast(q + q.normalized() * 2.0, -q.normalized(), 10.0)
		it.placed.place(&"torch", hit.position, east, [], true)
	await _frames(30)
	await _shot_here("lights_many")
	var many: float = await _median_of("lamp_gpu_ms", 40)
	check("23 of them close together, all in view, cost little more than 3", many < few * 1.8 + 0.1, "lamp pass %.3f ms with 3, %.3f with 23" % [few, many])
	it.placed.clear()
	it.held.force_visible = false


## Somewhere on the night side: [direction, ground's radius, a way along the ground].
func _night_place(over := 15.0) -> Array:
	var sun := scene.SUN_DIR.normalized()
	for k in 8000:
		var q := Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9 + 1.0)).normalized()
		if q.dot(sun) < -0.3 and scene.planet.surface_radius(q) > scene.planet.get_radius() + over:
			return [q, scene.planet.surface_radius(q), q.cross(Vector3.UP if absf(q.y) < 0.9 else Vector3.RIGHT).normalized()]
	return []


func _bounce(on: bool) -> void:
	for r in scene.renderers:
		r.set_bounce_light(on)


## Shadow maps (Docs/Lamp.md) in a room dug out of the rock: the picture by maps alone against the one by rays (by
## blocks of 16 pixels: a map does not know the shade each 5 cm step throws on the next); light thrown
## back round a corner; a pane's colour; water's.
func _light_maps() -> void:
	var cam := scene.camera
	cam.scripted = true
	var n := _night_place(30.0)
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	var north := d.cross(east)
	var mid := d * (float(n[1]) - 14.0)
	var placed := scene.items.placed
	cam.look_from(mid, mid + east)
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	scene.edit_sphere(mid, 9.0, 1, rock)
	scene.edit_sphere(mid, 5.0, 0, 0)
	scene.edit_sphere(mid + east * 1.5 - d * 2.0, 0.9, 1, rock)  # something to throw a shadow
	scene.edit_sphere(mid + east * 1.5 - d * 3.2, 1.1, 1, rock)
	await _wait_settled()
	cam.look_from(mid - east * 3.5 + d * 0.8, mid + east * 3.0 - d * 1.2)
	var floor_at := func(q: Vector3) -> Vector3: return scene.world.raycast(q, -q.normalized(), 12.0).position
	placed.place(&"torch", floor_at.call(mid - north * 2.5), east, [], true)
	placed.place(&"torch", floor_at.call(mid + north * 2.5 + east), east, [], true)
	var rays := func(k: int) -> void:
		for r in scene.renderers:
			r.set_light_rays(k)
	_bounce(false)
	var pics := []
	for k: int in [3, 0]:
		rays.call(k)
		await _frames(120)
		var img := _grab()
		img.resize(img.get_width() / 16, img.get_height() / 16, Image.INTERPOLATE_TRILINEAR)
		pics.append(img)
		await _shot_here("maps_" + ("rays" if k == 3 else "maps"))
	rays.call(3)
	var off := _changed_share(pics[0], pics[1], 0.2)
	check("shadow maps give the shadows the rays give", off < 0.08, "%.1f%% of it differs by over a fifth" % (100.0 * off))
	var open_room := []
	for on: bool in [false, true]:
		_bounce(on)
		await _frames(200)
		var img := _grab()
		open_room.append(_mean_tone(img, Rect2i(Vector2i.ZERO, img.get_size())).get_luminance())
	await _shot_here("maps_room_bounce")
	# Behind a wall from the light: only what is thrown back comes there.
	placed.clear()
	for k in 5:
		for j in 4:
			scene.edit_sphere(mid + east * 0.5 + north * (k * 0.9 - 3.6) + d * (j * 1.0 - 3.4), 0.7, 1, rock)
	await _wait_settled()
	placed.place(&"torch", floor_at.call(mid - north * 2.0 - east * 2.0), east, [], true)
	cam.look_from(mid - north * 1.0 + east * 2.0 + d * 0.5, mid - north * 2.5 + east * 4.0)
	var lit := []
	for on: bool in [false, true]:
		_bounce(on)
		await _frames(200)
		var img := _grab()
		lit.append(_mean_tone(img, Rect2i(Vector2i.ZERO, img.get_size())).get_luminance())
		await _shot_here("maps_bounce_" + ("on" if on else "off"))
	# Steady: two pictures a little apart.
	var a := _grab()
	await _frames(30)
	var noise := _changed_share(a, _grab(), 0.04)
	check("a torch's light is thrown back round a corner, and keeps still", lit[1] > lit[0] * 2.0 and open_room[1] > open_room[0] * 1.15 and noise < 0.01, "behind a wall %.4f without, %.4f with; the room %.3f, %.3f; %.2f%% of it flickers" % [lit[0], lit[1], open_room[0], open_room[1], 100.0 * noise])
	# A moving view at the corner: what the room costs with and without.
	for on: bool in [false, true]:
		_bounce(on)
		await _frames(20)
		print("[planet]    bounce %s: sky pass %.3f ms, lamp pass %.3f" % ["on " if on else "off", await _median_of("sky_gpu_ms", 60), await _median_of("lamp_gpu_ms", 60)])
	# The flashlight in the hand swung round: its light on the walls, and what they throw back, must not drag behind.
	placed.clear()
	scene.items.held.force_visible = true
	var hand := Inventory.addr(&"offhand", 0)
	scene.items.inv.set_slot(hand, ItemStack.make(&"flashlight"))
	var late := []
	for on: bool in [false, true]:
		_bounce(on)
		var look := func(a: float) -> void: cam.look_from(mid + d * 0.5 - north * 1.5, mid + d * 0.3 - north * 1.5 + (east * cos(a) + north * sin(a)) * 4.0)
		look.call(-1.2)
		await _frames(120)
		for k in 20:
			look.call(-1.2 + 1.6 * (k + 1) / 20.0)
			await _frames(1)
		await _frames(3)
		var pair := []
		for k in 2:
			var img := _grab()
			if k == 0 and on:
				await _shot_here("maps_swung")
			img.resize(img.get_width() / 16, img.get_height() / 16, Image.INTERPOLATE_TRILINEAR)
			pair.append(img)
			await _frames(200)
		var ghost := 0
		for y in pair[0].get_height():
			for x in pair[0].get_width():
				ghost += 1 if pair[0].get_pixel(x, y).get_luminance() > pair[1].get_pixel(x, y).get_luminance() + 0.04 else 0
		late.append([100.0 * ghost / (pair[0].get_width() * pair[0].get_height()), 100.0 * _changed_share(pair[0], pair[1], 0.05)])
	var held := _grab()
	await _frames(7)
	var held2 := _grab()
	var grain := 100.0 * _changed_share(held, held2, 0.04)
	_sheet("maps_held", [held, held2], 2, 900)
	scene.items.inv.set_slot(hand, null)
	scene.items.held.force_visible = false
	check("a flashlight swung round drags no light behind it", late[1][0] < late[0][0] + 6.0 and late[1][1] < late[0][1] + 10.0 and grain < 1.0,
			"3 frames after, %.2f%% of the view is still brighter than what it settles to (%.2f%% without light thrown back); %.1f%% is not settled yet; held still %.2f%% flickers" % [late[1][0], late[0][0], late[1][1], grain])
	# A red pane round the torch: what comes through is red, by rays and by maps.
	placed.clear()
	scene.edit_sphere(mid, 5.0, 0, 0)
	await _wait_settled()
	var foot: Vector3 = floor_at.call(mid)
	placed.place(&"torch", foot, east, [], true)
	scene.edit_sphere(foot + d * 0.4 + east * 1.3, 0.75, 1, ItemCatalog.value_of(&"red_glass"))
	await _wait_settled()
	await _wait(func() -> bool: return float(scene.renderer.get_stats().get("glass_compile_ms", -1.0)) >= 0.0, 30000)
	cam.look_from(mid + d * 2.0 + north * 2.5, mid + east * 4.5 - d * 1.0)
	var behind: Dictionary = scene.world.raycast(foot + d * 0.5 + east * 2.3, (east + d * 0.02).normalized(), 8.0)
	var beside: Dictionary = scene.world.raycast(foot + d * 0.5, (east * 0.5 - north).normalized(), 8.0)
	_bounce(false)
	var reds := []
	for k: int in [3, 0]:
		rays.call(k)
		await _frames(120)
		var c := _tone_at(_grab(), behind.position, 8)
		reds.append(c.r / maxf(c.g, 0.001))
		await _shot_here("maps_glass_" + ("rays" if k == 3 else "maps"))
	rays.call(3)
	check("a torch behind red glass shines red", reds[0] > 4.0 and reds[1] > 4.0 and not beside.is_empty(), "red to green on the wall behind it: %.1f by rays, %.1f by maps" % reds)
	# Under water: the same floor, dry and under 2 m of water, lit from over it.
	placed.clear()
	scene.edit_sphere(foot + d * 0.4 + east * 1.3, 1.2, 0, 0)
	await _wait_settled()
	placed.place(&"torch", mid + east * 4.6 + d * 0.2, -east, [], true, -east)
	cam.look_from(mid + d * 1.8, mid - d * 5.0 + east * 1.2)
	await _frames(120)
	var deep: Vector3 = floor_at.call(mid + east * 0.8)
	var dry := _tone_at(_grab(), deep, 10)
	print("[planet]    %d units of water" % int(scene.water.pour_ball(Vector3i(scene.world.world_to_grid(mid - d * 1.0)), 3.0)))
	await get_tree().create_timer(5.0).timeout
	var wet := _tone_at(_grab(), deep, 10)
	await _shot_here("maps_water")
	check("light that comes through water is bluer", wet.b / maxf(wet.r, 0.001) > 1.5 * dry.b / maxf(dry.r, 0.001), "blue to red %.2f dry, %.2f under water" % [dry.b / maxf(dry.r, 0.001), wet.b / maxf(wet.r, 0.001)])
	_bounce(true)
	placed.clear()


## A crowd of torches: 240 of them, all on the ground in view; then seen from far off.
func _light_crowd() -> void:
	var cam := scene.camera
	cam.scripted = true
	var n := _night_place()
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	var north := d.cross(east)
	var eye := d * (float(n[1]) + 3.0)
	cam.look_from(eye, d * float(n[1]) + east * 8.0)
	await _wait_settled()
	_bounce(true)
	await _frames(30)
	var ms := []
	var steady := []
	var placed := scene.items.placed
	for many: int in [3, 24, 240]:
		placed.clear()
		for k in many:
			var wide := 1.4 if many == 240 else 1.8
			var across := 16 if many == 240 else 6
			var q := d * (float(n[1]) + 2.0) + east * (2.0 + (k / across) * wide) + north * ((k % across) - across * 0.5 + 0.5) * wide
			var hit: Dictionary = scene.world.raycast(q + d * 4.0, -d, 20.0)
			if not hit.is_empty():
				placed.place(&"torch", hit.position, east, [], true)
		await _frames(150)
		ms.append([await _median_of("lamp_gpu_ms", 60), await _median_of("sky_gpu_ms", 60)])
		await _shot_here("crowd_%d" % many)
		var a := _grab()
		await _frames(7)
		steady.append(100.0 * _changed_share(a, _grab(), 0.04))
	check("240 torches close together cost little more than 3", ms[2][0] < ms[0][0] * 1.7 + 0.1, "lamp pass %.2f ms with 3, %.2f with 24, %.2f with 240; sky pass %.2f, %.2f, %.2f" % [ms[0][0], ms[1][0], ms[2][0], ms[0][1], ms[1][1], ms[2][1]])
	check("they keep still", steady[2] < 1.0, "%.2f%%, %.2f%%, %.2f%% of the picture flickers" % steady)
	# From far off: a camp of them is a few points of light.
	for away: float in [150.0, 600.0]:
		var at := (d * 2000.0 - north * away).normalized()
		var from := at * (maxf(scene.planet.surface_radius(at), float(n[1])) + away * 0.45 + 20.0)
		cam.look_from(from, d * float(n[1]) + east * 8.0)
		await _wait_settled()
		await _frames(60)
		var with := _tone_at(_grab(), d * float(n[1]) + east * 8.0, 12)
		await _shot_here("crowd_from_%d" % int(away))
		var all: Array = placed.to_save()
		for key: String in placed.things.keys():
			placed.switch_light(key)
		await _frames(60)
		var without := _tone_at(_grab(), d * float(n[1]) + east * 8.0, 12)
		for key: String in placed.things.keys():
			placed.switch_light(key)
		check("they are seen from %d m" % int(away), with.get_luminance() > without.get_luminance() + 0.03 and not all.is_empty(), "%.3f with, %.3f out" % [with.get_luminance(), without.get_luminance()])
	placed.clear()


## A cavern of the generator's (Docs/CavePlan.md) by torchlight; its far side is there.
func _cavern() -> void:
	var cam := scene.camera
	cam.scripted = true
	var rng := RandomNumberGenerator.new()
	rng.seed = 21
	var best := Vector3.ZERO
	var size := 0.0
	var t_end := Time.get_ticks_msec() + 15000
	var n := _night_place(40.0)
	var d: Vector3 = n[0]
	cam.look_from(d * (float(n[1]) + 2.0), d * float(n[1]) + Vector3(n[2]) * 8.0)
	await _wait_settled()
	while Time.get_ticks_msec() < t_end and size < 30.0:
		var q := (d + Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.06).normalized()
		var p := q * (scene.planet.surface_radius(q) - rng.randf_range(8.0, 34.0))
		if not _open(p):
			continue
		var t := q.cross(Vector3.UP if absf(q.y) < 0.9 else Vector3.RIGHT).normalized()
		var wide := 0.0
		for k in 4:
			var w := 0.0
			for sgn: float in [1.0, -1.0]:
				var far := 0.0
				while far < 40.0 and _open(p + t.rotated(q, k * PI / 4.0) * sgn * (far + 0.5)):
					far += 0.5
				w += far
			wide = w if k == 0 else minf(wide, w)
		var high := 0.0
		while high < 20.0 and _open(p + q * (high + 0.5)):
			high += 0.5
		if minf(wide, high * 3.0) > size:
			size = minf(wide, high * 3.0)
			best = p
	if best == Vector3.ZERO:
		check("a cavern is found", false, "")
		return
	var up := best.normalized()
	cam.look_from(best, best + up.cross(Vector3.RIGHT))
	await _wait_settled()
	var foot: Vector3 = scene.world.raycast(best, -up, 30.0).position
	var look := up.cross(Vector3.RIGHT).normalized()
	var longest := 0.0
	for k in 24:
		var w := look.rotated(up, k * TAU / 24.0)
		var h: Dictionary = scene.world.raycast(foot + up * 2.0, w, 80.0)
		var l := 80.0 if h.is_empty() else (foot + up * 2.0).distance_to(h.position)
		if l > longest:
			longest = l
			look = w
			if l >= 79.0:
				break
	for k in 9:
		var at := foot + up * 2.0 + look * (3.0 + (k / 3) * 9.0) + up.cross(look) * ((k % 3) - 1) * 7.0
		if _open(at):
			var h: Dictionary = scene.world.raycast(at, -up, 20.0)
			if not h.is_empty():
				scene.items.placed.place(&"torch", h.position, look, [], true)
	cam.look_from(foot + up * 2.2, foot + up * 3.4 + look * 12.0)
	await _wait_settled()
	_bounce(true)
	await _frames(200)
	await _shot_here("cavern")
	print("[planet]    in the cavern: march %.3f ms, sky %.3f, lamp %.3f" % [await _median_of("march_gpu_ms", 40), await _median_of("sky_gpu_ms", 40), await _median_of("lamp_gpu_ms", 40)])
	check("a cavern is found", size > 20.0, "%.0f m wide at its narrowest or a third as high, %.0f m the longest way, %.0f m under the ground" % [size, longest, scene.planet.surface_radius(up) - best.length()])
	var missed: int = await _pools("here")
	check("no brick missed its GPU pool", missed == 0, "%d" % missed)
	# Seen from ring 0's middle, rock past it is the same as from there: ring 1 has the cavern too.
	scene.items.placed.clear()


## A planet or an asteroid of another kind and size (Docs/PlanetBodies.md; run with `--body=KIND:RADIUS`): pictures from space to
## the ground, of each kind of country and the landmark; its voxels and the map past them are one ground; walking, digging
## to the core, and what it costs.
func _body() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var nm := "%s_%d" % [PlanetBodies.KINDS[PlanetBodies.theme].id, int(r)]
	var sun := scene.SUN_DIR.normalized()
	for s in scene.renderers:
		if scene.body.air:
			s.set_clouds(0.4)
	var side := sun.cross(Vector3.UP).normalized()
	cam.look_from((sun + side * 0.7).normalized() * r * 3.4, Vector3.ZERO)
	await _wait_settled()
	await _frames(90)
	await _shot_here("body_%s_orbit" % nm)
	var mark: Vector3 = scene.body.landmark
	var mr := float(scene.body.landmark_radius)
	var back := (mark * r + mark.cross(side).normalized() * mr * 2.6).normalized()
	cam.look_from(back * (maxf(scene.planet.surface_radius(back), r) + mr * 1.3 + 2.0), mark * scene.planet.surface_radius(mark))
	await _wait_settled()
	await _frames(90)
	await _shot_here("body_%s_landmark" % nm)
	# Level ground by day, a few places.
	var seen := 0
	var misses := 0
	var walk_at := Vector3.ZERO
	for k in 3000:
		var y := 1.0 - (float(k) + 0.5) / 1500.0
		var d := Vector3(cos(k * 2.39996) * sqrt(1.0 - y * y), y, sin(k * 2.39996) * sqrt(1.0 - y * y))
		var g := scene.planet.surface_radius(d)
		var level := 0.0
		for a in 6:
			level = maxf(level, absf(scene.planet.surface_radius(d + d.cross(Vector3.UP).normalized().rotated(d, a * TAU / 6.0) * 6.0 / r) - g))
		if seen >= 2 and level <= 1.2:  # the last one is walked from: no step to fall off on the way
			var last := g
			for m in 30:
				var h := scene.planet.surface_radius(d + d.cross(sun).normalized() * (m + 1.0) / r)
				level = maxf(level, absf(h - last) * 2.5)
				last = h
		if level > 1.2 or d.dot(sun) < 0.3 + 0.12 * mini(seen, 2) or d.angle_to(mark) * r < mr * 2.0 or scene.planet.surface_radius(d) < r + 2.0:
			continue
		var e := d.cross(sun).normalized()
		var at := d * (scene.planet.surface_radius(d) + 2.0 + r * 0.004)
		cam.look_from(at, at + e * 10.0 - d * 1.6)
		await _wait_settled()
		await _frames(60)
		await _shot_here("body_%s_ground%d" % [nm, seen])
		print("[planet]    ground %d: march %.3f ms, sky %.3f, planet pass %.3f" % [seen, await _median_of("march_gpu_ms", 30), await _median_of("sky_gpu_ms", 30), await _median_of("planet_gpu_ms", 30)])
		misses += await _pools("ground %d" % seen)
		# (For the walk below: no cave's mouth on the way.)
		var whole := true
		for m in 26:
			var q := (at + e * (m - 1.0)).normalized()
			var top_hit: Dictionary = scene.world.raycast(q * (scene.planet.surface_radius(q) + 3.0), -q, 6.0)
			whole = whole and not top_hit.is_empty() and absf(top_hit.position.length() - scene.planet.surface_radius(q)) < 0.5
		if whole and seen >= 2:
			walk_at = d
		seen += 1
		if seen == 8 or (seen >= 3 and walk_at != Vector3.ZERO):
			break
	# The ground a ray of the voxels meets, and the generator's under it.
	var d := cam.global_position.normalized()
	var worst := 0.0
	var met := 0
	for k in 60:
		var a := k * 2.39996
		var way := (-d * (0.25 + 0.01 * k + (0.9 if r < 15.0 else 0.0)) + d.cross(sun).normalized().rotated(d, a)).normalized()
		var hit: Dictionary = scene.world.raycast(cam.global_position, way, clampf(r * 0.5, 8.0, 300.0))
		if hit.is_empty():
			continue
		met += 1
		var off: float = hit.position.length() - scene.planet.surface_radius(hit.position)
		worst = maxf(worst, off)
	check("the voxels lie where the generator has the ground", met > 20 and worst < 1.2, "%d rays, at most %.2f m over it" % [met, worst])
	if walk_at != Vector3.ZERO and r >= 15.0:  # (on a smaller one who walks leaves the ground: it falls away under them faster than they do)
		await _walk(walk_at, walk_at.cross(sun).normalized())
		scene.set_walking(false)
	# Down to the core and no further.
	d = cam.global_position.normalized()
	var core := float(scene.body.core_radius)
	var top := scene.planet.surface_radius(d)
	if top - core < 120.0:
		var at := top
		while at > core - 6.0:
			scene.edit_sphere(d * at, 3.0, 0, 0)
			at -= 2.0
		cam.look_from(d * (core + 4.0), d * core + d.cross(sun) * 2.0)
		await _wait_settled()
		var down: Dictionary = scene.world.raycast(d * (core + 4.0), -d, 20.0)
		check("its core cannot be dug", not down.is_empty() and absf(down.position.length() - core) < 0.5, "%.1f m down; the core's radius %.0f m, the shaft's floor at %.1f" % [top - core, core, down.position.length() if not down.is_empty() else -1.0])
		await _shot_here("body_%s_core" % nm)
	# Round it at 20 m, all the way (a small one) or a good part of it: no gap and no stall.
	var east := d.cross(sun).normalized()
	var long := minf(TAU * r, 900.0)
	var gap := 0
	var slow := 0
	var n := 0
	var was := Time.get_ticks_usec()
	var gone := 0.0
	cam.look_from(d * (scene.planet.surface_radius(d) + 20.0), d * r + east * 60.0)
	await _wait_settled()
	while gone < long:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var dt := minf((now - was) / 1e6, 0.05)
		was = now
		gone += dt * clampf(r * 0.1, 20.0, 40.0)
		if gone > 20.0:
			n += 1
			slow += 1 if dt > 0.025 else 0
			gap += 1 if int(scene.world.get_frame_stats().get("rings_near", 0)) < scene.rings_count else 0
		var q := d.rotated(d.cross(east).normalized(), -gone / r)
		var on := d.rotated(d.cross(east).normalized(), -(gone + r * 0.2) / r)
		cam.look_from(q * (maxf(scene.planet.surface_radius(q), r) + 20.0), on * r)
	check("flying round it lacks no ground", gap <= n / (100 if r >= 15.0 else 20) and slow <= n / 50, "%.0f m, %d areas crossed; %d of %d frames lacking rings, %d over 25 ms" % [gone, scene.recentres, gap, n, slow])
	var missed: int = await _pools("after the flight")
	check("no brick missed its GPU pool", missed + misses == 0, "%d, %d at the places" % [missed, misses])


## To four others (one put together in the menu) and back, by the menu's own buttons (run with `--save=FILE`): each is what it says, what was dug on the first
## is still dug.
func _travel() -> bool:
	var root := get_tree().root
	var stops := [["asteroid", 75], ["ice", 400], ["made", 200], ["home", 2000]]
	var mix := {"shape": 3, "look": 2, "mark": 1, "caves": 3, "air": 1, "sea": 1, "ore": 2, "seed": 77}
	var leg := int(root.get_meta(&"leg", 0))
	_checks = int(root.get_meta(&"checks", 0))
	_failed = int(root.get_meta(&"failed", 0))
	var dig := Vector3(0.3, 0.8, 0.5).normalized()
	scene.camera.scripted = true
	if leg == 0:
		scene.edit_sphere(dig * scene.planet.surface_radius(dig), 3.0, 0, 0)
		await _frames(30)
		root.set_meta(&"edits", scene.edits.get_count())
		root.set_meta(&"path", scene.saver.path)
	else:
		var want: Array = stops[leg - 1]
		await _wait_settled()
		await _frames(30)
		await _shot_here("travel_%s" % want[0])
		if want[0] == "made":
			var land := _find(3.0, 60.0)
			scene.camera.look_from(land * (scene.planet.surface_radius(land) + 12.0), land * scene.planet.surface_radius(land) + land.cross(Vector3.UP).normalized() * 40.0)
			await _wait_settled()
			await _frames(60)
			await _shot_here("travel_made_ground")
			print("[planet]    readout:\n" + scene.stats.readout(0.016, 0.02))
		var is_it: bool = PlanetBodies.recipe == mix if want[0] == "made" else PlanetBodies.recipe.is_empty() and String(PlanetBodies.KINDS[PlanetBodies.theme].id) == want[0]
		var there: bool = is_it and is_equal_approx(scene.planet.get_radius(), want[1])
		var kept: bool = leg < stops.size() or scene.edits.get_count() == int(root.get_meta(&"edits"))
		check("on %s" % PlanetBodies.title(), there and scene.is_settled() and kept and scene.saver.path != "",
				"save %s, %d edits" % [scene.saver.path.get_file(), scene.edits.get_count()])
	if leg == stops.size():
		return false
	root.set_meta(&"leg", leg + 1)
	root.set_meta(&"checks", _checks)
	root.set_meta(&"failed", _failed)
	scene.options.open_planets()
	await _frames(5)
	await _shot_here("travel_menu")
	var b := scene.options.find_child("Go_%s_%d" % stops[leg], true, false) as Button
	if stops[leg][0] == "made":
		scene.options._tabs.current_tab += 1
		for p: Dictionary in PlanetBodies.PARTS:
			(scene.options.find_child("Make_%s" % p.id, true, false) as OptionButton).selected = int(mix[p.id]) - int(p.from)
		(scene.options.find_child("Make_seed", true, false) as SpinBox).value = mix.seed
		(scene.options.find_child("Make_size", true, false) as OptionButton).selected = PlanetBodies.MADE_SIZES.find(200)
		await _frames(5)
		await _shot_here("travel_maker")
		b = scene.options.find_child("Make_go", true, false) as Button
	b.pressed.emit()
	return true


## The bricks that found no room in the GPU's pools so far (drawn magenta); prints how full they are. (The generator's counts
## come back only while stats are gathered.)
func _pools(where: String) -> int:
	for r in scene.renderers:
		r.set_gather_stats(true)
	await _frames(12)
	var st: Dictionary = scene.renderer.get_stats()
	for r in scene.renderers:
		r.set_gather_stats(false)
	var used := []
	for k: String in ["brick", "leaf", "payload"]:
		var all := maxf(1.0, float(st.get("gen_%s_pages" % k, 1)))
		used.append("%s %.0f%%" % [k, 100.0 * (1.0 - float(st.get("gen_%s_pages_free" % k, 0)) / all)])
	var missed := int(scene.world.get_stats().get("gpu_overflows", 0)) + int(st.get("gen_overflow_bricks", 0))
	print("[planet]    pools, %s: %s full; %d bricks missed" % [where, ", ".join(used), missed])
	return missed


## What the user saw on 2027-01-01, looked at again (`--part=seen_line|seen_beam|seen_hole|seen_grain`).
## Open air over deep water is no cave: no shaft of light stands in it.
func _seen_beam() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var worst := 0.0
	var n := 0
	for k in 4000:
		var y := 1.0 - (k + 0.5) / 2000.0
		var d := Vector3(cos(k * 2.39996) * sqrt(1.0 - y * y), y, sin(k * 2.39996) * sqrt(1.0 - y * y))
		if scene.planet.surface_radius(d) > r - 9.0 or d.dot(scene.SUN_DIR.normalized()) < 0.4:
			continue
		var e := d.cross(Vector3.UP).normalized()
		cam.look_from(d * (r + 19.0), d * (r + 17.0) + e * 30.0)
		await _wait_settled()
		var pics := []
		for on: bool in [false, true]:
			_air(0.0, 0.0, -1.0, on)
			await _frames(60)
			var img := _grab()
			pics.append(img.get_region(Rect2i(0, 0, img.get_width(), img.get_height() * 2 / 5)))  # (the sky: the sea moves)
		worst = maxf(worst, _changed_share(pics[0], pics[1], 0.02))
		await _shot_here("seen_beam%d" % n)
		n += 1
		if n == 3:
			break
	_air(0.0, 0.0)
	check("no shaft of light stands in the open air", n == 3 and worst < 0.002, "%d places over deep water, %.2f%% of the view differs with shafts on" % [n, 100.0 * worst])


## Flown round fast: nowhere a hole down to the middle while the next area is on its way.
func _seen_hole() -> void:
	var cam := scene.camera
	cam.scripted = true
	var r := scene.planet.get_radius()
	var d: Vector3 = scene.areas[0][0]
	var east := d.cross(scene.SUN_DIR.normalized()).normalized()
	var turn := d.cross(east).normalized()
	var high := r * 1.25 + minf(40.0, r)
	cam.look_from(d * high, Vector3.ZERO)
	await _wait_settled()
	await _frames(30)
	var worst := 0.0
	for k in 7:
		# Aslant over the edge of the area's grid as it comes, and the same view once the next one's is there.
		var at := d.rotated(turn, -0.15 * (k + 1))
		cam.look_from(at * high, at.rotated(turn, -0.5) * r * 0.9)
		await _frames(4)
		var pics := [_grab()]
		await _shot_here("seen_hole%d" % k)
		await _frames(5)
		await _wait_settled()
		await _frames(40)
		pics.append(_grab())
		for img: Image in pics:
			img.resize(img.get_width() / 16, img.get_height() / 16, Image.INTERPOLATE_TRILINEAR)
		worst = maxf(worst, _changed_share(pics[0], pics[1], 0.12))
	check("no hole while the next area is on its way", worst < 0.1, "at most %.1f%% of a view is another picture once it is there" % (100.0 * worst))


## Light thrown back while the player walks with a flashlight and a torch: no grain. The picture on the way against the same
## view held still.
func _seen_grain() -> void:
	var cam := scene.camera
	cam.scripted = true
	var n := _night_place(30.0)
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	var north := d.cross(east)
	var mid := d * (float(n[1]) - 14.0)
	cam.look_from(mid, mid + east)
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	scene.edit_sphere(mid, 9.0, 1, rock)
	for k in 14:  # a cave with uneven walls
		var a := k * 2.39996
		scene.edit_sphere(mid + (east * cos(a) + north * sin(a)) * 2.6 + d * sin(k * 1.7), 2.6 + 0.5 * sin(k * 2.9), 0, 0)
	await _wait_settled()
	scene.items.held.force_visible = true
	var hand := Inventory.addr(&"offhand", 0)
	for id: StringName in [&"flashlight", &"torch"]:
		scene.items.inv.set_slot(hand, ItemStack.make(id))
		for on: bool in [false, true]:
			_bounce(on)
			var at := func(x: float) -> void:
				cam.look_from(mid - north * 1.5 + east * x + d * 0.2, mid + east * (4.0 + x) + north * (1.0 + 2.0 * x) + d * 0.1)
			at.call(-2.0)
			await _frames(90)
			for k in 60:
				at.call(-2.0 + 0.025 * k)
				await _frames(1)
			await _frames(3)  # (or it is the view before: every edge of a voxel a few points off)
			var moving := _grab()
			if on:
				await _shot_here("seen_grain_%s" % id)
			await _frames(240)
			var still := _grab()
			if on:
				await _shot_here("seen_grain_%s_still" % id)
			var sum := 0.0
			var hp := 0.0
			var c := 0
			for y in range(40, still.get_height() - 120, 3):
				for x in range(40, still.get_width() - 40, 3):
					var diff := 0.0
					var tone := 0.0
					var mean := 0.0
					for q: Vector2i in [Vector2i(0, 0), Vector2i(-3, 0), Vector2i(3, 0), Vector2i(0, -3), Vector2i(0, 3)]:
						var e := moving.get_pixel(x + q.x, y + q.y).get_luminance() - still.get_pixel(x + q.x, y + q.y).get_luminance()
						if q == Vector2i.ZERO:
							diff = e
						else:
							mean += e * 0.25
					tone = still.get_pixel(x, y).get_luminance()
					if tone > 0.002 and tone < 0.1:  # what no lamp shines on itself
						sum += absf(diff)
						hp += absf(diff - mean)
						c += 1
			print("[planet]    %s, light thrown back %s: moving against still %.4f, its fine grain %.4f (%d points); sky pass %.3f ms" % [id, on, sum / maxi(c, 1), hp / maxi(c, 1), c, await _median_of("sky_gpu_ms", 30)])
			if on and id == &"flashlight":
				check("light thrown back does not swim as the player walks", c > 4000 and hp / maxi(c, 1) < 0.011, "%.4f" % (hp / maxi(c, 1)))
	scene.items.inv.set_slot(hand, null)
	scene.items.held.force_visible = false


## Ground far off, at the height of the eye: its voxels stand there as anywhere, not drawn out upwards in a band.
func _seen_line() -> void:
	var cam := scene.camera
	cam.scripted = true
	var mark: Vector3 = scene.body.landmark
	var side := mark.cross(scene.SUN_DIR.normalized()).normalized()
	var d := mark.rotated(side, 0.42)
	var eye := d * (maxf(scene.planet.surface_radius(d), scene.planet.get_radius()) + 12.0)
	var on := mark * eye.length()
	cam.look_from(eye, eye + (on - eye).slide(d).normalized() * 50.0 - d * 6.5)
	cam.fov = 8.0
	await _wait_settled()
	for s in scene.renderers:
		s.set_debug_view(4)
	var worst := 0.0
	for m: float in [0.0, 1.0, 2.0]:
		cam.look_from(eye + d * m, eye + d * m + (on - eye).slide(d).normalized() * 50.0 - d * 6.5)
		await _wait_settled()
		await _frames(60)
		var img := _grab()
		await _shot_here("seen_line%d" % int(m))
		# Columns of the picture with one colour over a tenth of its height, in the middle of the hill.
		var long := 0
		var n := 0
		for x in range(20, img.get_width() * 3 / 5, 7):
			var run := 0
			var most := 0
			var last := Color.BLACK
			for y in range(img.get_height() * 3 / 10, img.get_height() * 8 / 10, 2):
				var c := img.get_pixel(x, y)
				run = run + 1 if absf(c.r - last.r) + absf(c.g - last.g) + absf(c.b - last.b) < 0.03 else 0
				last = c
				most = maxi(most, run)
			long += 1 if most * 2 > img.get_height() / 12 else 0
			n += 1
		worst = maxf(worst, float(long) / n)
	for s in scene.renderers:
		s.set_debug_view(0)
	cam.fov = 75.0
	check("no band at the height of the eye", worst < 0.35, "%.0f%% of the columns are of one colour a long way" % (100.0 * worst))


## The light a wall throws back does not fade as the flashlight comes nearer to it (`seen_near`): in a room, beside the spot.
func _seen_near() -> void:
	var cam := scene.camera
	cam.scripted = true
	var n := _night_place(30.0)
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	var mid := d * (float(n[1]) - 14.0)
	cam.look_from(mid, mid + east)
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	scene.edit_sphere(mid, 10.0, 1, rock)
	scene.edit_sphere(mid, 6.0, 0, 0)
	await _wait_settled()
	scene.items.held.force_visible = true
	var hand := Inventory.addr(&"offhand", 0)
	scene.items.inv.set_slot(hand, ItemStack.make(&"flashlight"))
	cam.fov = 130.0  # (the sides of the view look at the room's sides)
	var got := []
	for far: float in [0.8, 1.2, 2.0, 5.0]:
		var tone := []
		for on: bool in [false, true]:
			_bounce(on)
			cam.look_from(mid + east * (6.0 - far), mid + east * 6.0)
			await _frames(150)
			# The room behind, lit by what is thrown back: the lamp stays, the view turns.
			var img := _grab()
			if on:
				await _shot_here("seen_near%d" % roundi(far * 10.0))
			var sum := 0.0
			var c := 0
			for q: Vector2 in [Vector2(0.06, 0.1), Vector2(0.94, 0.1), Vector2(0.06, 0.5), Vector2(0.94, 0.4)]:
				var at := Vector2i(Vector2(img.get_size()) * q)
				for y in range(-12, 13, 4):
					for x in range(-12, 13, 4):
						sum += img.get_pixel(at.x + x, at.y + y).srgb_to_linear().get_luminance()
						c += 1
			tone.append(sum / c)
		got.append(tone[1] - tone[0])
	cam.fov = 75.0
	scene.items.inv.set_slot(hand, null)
	scene.items.held.force_visible = false
	check("light thrown back does not fade near a wall", got[0] > got[2] and got[1] > got[2] * 0.9 and got[3] > 0.0, "beside the spot, from 0.8, 1.2, 2 and 5 m: %.4f %.4f %.4f %.4f" % got)


## In a cave under a whole roof no sun is seen in the air.
func _seen_roof() -> void:
	var cam := scene.camera
	cam.scripted = true
	var sun := scene.SUN_DIR.normalized()
	var r := scene.planet.get_radius()
	var n := 0
	var worst := 0.0
	for k in 900:
		var y := 1.0 - (k + 0.5) / 450.0
		var d := Vector3(cos(k * 2.39996) * sqrt(1.0 - y * y), y, sin(k * 2.39996) * sqrt(1.0 - y * y))
		if d.dot(sun) < 0.4 or scene.planet.surface_radius(d) < r + 12.0:
			continue
		cam.look_from(d * (scene.planet.surface_radius(d) - 16.0), Vector3.ZERO)
		await _frames(3)
		await _wait_settled()
		var at := Vector3.ZERO
		for m in 14:
			var q := d * (scene.planet.surface_radius(d) - 9.0 - m)
			if _open(q) and _open(q - d * 2.0) and _open(q + d * 2.0):
				at = q
				break
		if at == Vector3.ZERO:
			continue
		# No sun anywhere in the air in view, by the voxels themselves.
		var e := d.cross(sun).normalized()
		cam.look_from(at, at + e * 10.0)
		await _wait_settled()
		var open := 0
		for s in 3000:
			var way := cam.project_ray_normal(Vector2(get_viewport().get_visible_rect().size) * Vector2(randf(), randf()))
			var wall: Dictionary = scene.world.raycast(at, way, 24.0)
			var p := at + way * randf() * (at.distance_to(wall.position) if not wall.is_empty() else 24.0) * 0.98
			if scene.world.raycast(p, sun, 60.0).is_empty():
				open += 1
		if open > 0:
			continue
		var pics := []
		await _shot_here("seen_roof%d" % n)
		_bounce(false)  # (its rays go on averaging from one picture to the next: this looks at the air alone)
		_air(0.0, 0.0, -1.0, false)
		await _frames(150)
		for on: bool in [false, false, true]:
			_air(0.0, 0.0, -1.0, on)
			await _frames(50)
			pics.append(_grab())
		_bounce(true)
		# (The sky's light comes by rays that vary a little: as much as two pictures without the shafts differ is not theirs.)
		var still: float = _changed_share(pics.pop_front(), pics[0], 0.012)
		var diff: float = _changed_share(pics[0], pics[1], 0.012)
		print("[planet]    cave %d: %.2f%%, without shafts %.2f%%" % [n, 100.0 * diff, 100.0 * still])
		diff = maxf(0.0, diff - still)
		if diff > 0.002:
			var show: Image = pics[1].duplicate()
			for yy in show.get_height():
				for xx in show.get_width():
					var c: Color = (pics[1].get_pixel(xx, yy) - pics[0].get_pixel(xx, yy)) * 12.0
					show.set_pixel(xx, yy, Color(absf(c.r), absf(c.g), absf(c.b)))
			show.save_png("res://shots/planet_seen_roof_diff%d.png" % n)
		worst = maxf(worst, diff)
		n += 1
		if n == 4:
			break
	_air(0.0, 0.0)
	check("no sun in the air under a whole roof", n >= 2 and worst < 0.02, "%d caves; %.2f%% of a view is brighter with the sun's shafts on" % [n, 100.0 * worst])


## A walk on a small rock: no wall where the area's grid ends.
func _seen_wall() -> void:
	var cam := scene.camera
	cam.scripted = true
	var d: Vector3 = scene.areas[0][0]
	cam.look_from(d * (scene.planet.surface_radius(d) + 1.7), d * scene.planet.surface_radius(d) + d.cross(Vector3(0.3, 0.8, 0.1)).normalized() * 6.0)
	await _wait_settled()
	scene.set_walking(true)
	var n := 0
	var t0 := Time.get_ticks_msec()
	while n < 24:
		var up := scene.walker.feet.normalized()
		var fwd := cam.get_heading()
		scene.walker.scripted_wish = fwd
		cam.set_view(cam.global_position, fwd, -0.05)
		await _frames(1)
		if Time.get_ticks_msec() - t0 > 600 * (n + 1):
			_grab().save_png("res://shots/planet_seen_wall%d.png" % n)
			print("%d: area %s, off %.1f m, %.1f m from the middle, %.1f over the ground" % [n, scene.areas[scene.area][2], scene._arc_m(up, scene.chart_centre), scene.walker.feet.length(), scene.walker.feet.length() - scene.planet.surface_radius(up)])
			n += 1
	scene.walker.scripted_wish = Vector3.ZERO
	scene.set_walking(false)


func _seen_here() -> void:  # a save's own view, all round
	var cam := scene.camera
	cam.scripted = true
	await _wait_settled()
	var at := cam.global_position
	var head := cam.get_heading()
	print("[planet]    at %.1f m, %.1f over the map's ground; edits %d" % [at.length(), at.length() - scene.planet.surface_radius(at.normalized()), scene.edits.get_count()])
	for k in 6:
		cam.set_view(at, head.rotated(at.normalized(), k * TAU / 6.0), -0.05)
		await _frames(50)
		await _shot_here("seen_here%d" % k)


## The solar system (Docs/Space.md; run with `--space`): the balls in the sky, the sun's way, an eclipse, and the flight from this planet to
## the next with nothing in the view jumping.
func _space() -> void:
	var cam := scene.camera
	cam.scripted = true
	var sp := scene.space
	check("there is a solar system", sp.on and sp.system.bodies.size() > 8, "%d bodies" % sp.system.bodies.size())
	Space.rate = 0
	var t0 := Time.get_ticks_msec()
	await _wait(func() -> bool: return sp.balls_ready(), 60000)
	print("[planet]    the balls were made in %d ms" % (Time.get_ticks_msec() - t0))
	var r := scene.planet.get_radius()
	var moon := 3
	for i in sp.system.bodies.size():
		if int(sp.system.bodies[i].parent) == sp.here:
			moon = i
			break
	var m := sp.seen_at(moon)
	# The moon from the ground under it, by day or night, and from space with the planet in the view.
	var d := m.normalized()
	cam.look_from(d * (maxf(scene.planet.surface_radius(d), r) + 3.0), m)
	await _wait_settled()
	cam.fov = 30.0
	await _frames(60)
	await _shot_here("space_moon")
	cam.fov = 75.0
	cam.look_from((d + d.cross(Vector3.UP) * 0.9).normalized() * r * 2.6, m * 0.4)
	await _frames(60)
	await _shot_here("space_both")
	print("[planet]    sky over the planet: %.2f ms a frame on the GPU" % RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid()))
	Space._new = true
	var spot := d.rotated(d.cross(Vector3.UP).normalized(), 1.0)
	sp.first_morning(spot * r)
	var high := rad_to_deg(asin(spot.dot(sp.seen_at(-1).normalized())))
	var highest := 0.0  # (that day: near a pole it never comes up far)
	for k in 200:
		highest = maxf(highest, rad_to_deg(asin(spot.dot(sp.seen_at(-1, Space.time + k * float(sp.system.bodies[sp.here].day) / 200.0).normalized()))))
	check("the first time it is day where the player is", high > minf(15.0, highest * 0.8), "the sun %.0f degrees up, %.0f at the most that day" % [high, highest])
	# The eclipse: the ground goes dark and light again as the clock runs.
	var why := scene.see_eclipse()
	check("an eclipse is found", why == "", why)
	if why == "":
		var t_mid: float = sp.next_eclipse().time
		var long := (t_mid - Space.time) / 4.0 + 2.0
		await _wait_settled()
		var tones := []
		for k in 9:
			Space.time = t_mid + (k - 4) * long
			await _frames(40)
			var img := _grab()
			tones.append(_mean_tone(img, Rect2i(0, img.get_height() * 3 / 4, img.get_width() / 3, img.get_height() / 4)).srgb_to_linear().get_luminance())  # (not where the Milky Way comes out)
			if k % 2 == 0:
				await _shot_here("space_eclipse%d" % k)
		# From over it: a round shadow on the planet, with ground in the sun round it, and it moves on.
		Space.time = t_mid
		await _frames(2)
		var e := sp.shader_of(Vector3.ZERO)
		var sun := sp.seen_at(-1)
		var s := (Vector3(e.x, e.y, e.z) - sun).normalized()
		var off := Vector3(e.x, e.y, e.z) - s * Vector3(e.x, e.y, e.z).dot(s)
		var foot := off - s * sqrt(maxf(r * r - off.length_squared(), 0.0))
		cam.look_from(foot.normalized() * r * 1.45 + foot.cross(Vector3.UP).normalized() * r * 1.0, foot)  # (not near the moon, or the player would be there)
		await _wait_settled()
		await _frames(60)
		await _shot_here("space_eclipse_over")
		var over := _grab()
		var tone := func(p: Vector3) -> float: return _tone_at(over, p).srgb_to_linear().get_luminance()
		var side := foot.cross(Vector3.UP).normalized()
		var in_it: float = tone.call(foot)
		var beside: float = maxf(tone.call((foot + side * e.w * 1.7).normalized() * r), tone.call((foot - side * e.w * 1.7).normalized() * r))
		check("seen from over it the shadow is round, and round it it is day", e.w > 0.0 and in_it < beside * 0.35, "%.4f in it, %.4f beside it" % [in_it, beside])
		var least: float = tones.min()
		check("and the ground goes dark in it, and light again", least < 0.25 * maxf(tones[0], tones[8]) and least < 0.6 * minf(tones[0], tones[8]) and tones.find(least) in [2, 3, 4, 5, 6], str(tones))


## Flown from here to the next planet and down to its ground: pictures before and after each change are alike, no frame is long, and the
## player's things and both planets' digs are where they should be.
func _space_flight() -> void:
	var cam := scene.camera
	var sp := scene.space
	cam.scripted = true
	Space.rate = 2
	await _wait(func() -> bool: return sp.balls_ready(), 60000)
	var from := sp.here
	var to := 6
	for i in sp.system.bodies.size():
		if int(sp.system.bodies[i].parent) < 0 and i != from and sp.system.bodies[i].radius >= 400.0 and (to == from or sp.seen_at(i).length() < sp.seen_at(to).length()):
			to = i
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--to="):
			to = int(a.trim_prefix("--to="))
	scene.items.inv.creative = false
	scene.items.inv.set_slot(Inventory.addr(&"offhand", 0), ItemStack.make(&"torch"))
	var start := sp.seen_at(to).normalized()
	var dig := start * scene.planet.surface_radius(start)
	scene.edit_sphere(dig, 3.0, 0, 0)
	cam.look_from(start * (maxf(scene.planet.surface_radius(start), scene.planet.get_radius()) + 30.0), sp.seen_at(to))
	await _wait_settled()
	await _frames(30)
	var was := Time.get_ticks_usec()
	var slow := []
	var t_start := Time.get_ticks_msec()
	var last_shot := 0.0
	var shots := 0
	var jump := 0.0
	var prev: Image = null
	var prev_at := 0
	var arrivals := sp.arrivals
	var place := Vector3.ZERO
	while Time.get_ticks_msec() - t_start < 70000:
		var goal := sp.seen_at(to) if sp.here != to else Vector3.ZERO
		var p := cam.global_position
		var clear := minf(p.length() - scene.planet.get_radius(), cam.clear)
		if sp.here == to and clear < 60.0:
			break
		var dt := clampf(get_process_delta_time(), 0.004, 0.05)
		if Time.get_ticks_msec() - t_start > 300 and Time.get_ticks_usec() - was > 22000:
			slow.append([snappedf((Time.get_ticks_msec() - t_start) / 1000.0, 0.1), (Time.get_ticks_usec() - was) / 1000, roundi(clear), "ready" if sp._next.get("ready", false) else "preparing" if not sp._next.is_empty() else "", sp.here])
		was = Time.get_ticks_usec()
		var way := (goal - p).normalized()
		var hold: bool = sp.here != to and int(sp._next.get("index", -1)) == to and not sp._next.get("ready", false) and cam.clear < (p.length() - scene.planet.get_radius()) * 0.75
		cam.global_position = p + way * clampf(clear * (0.02 if hold else 0.6), 10.0 if not hold else 1.0, 30000.0) * dt
		if sp.here != to or p.length() > scene.planet.get_radius() * 2.5:
			var z := -way
			var x := cam.global_basis.y.cross(z).normalized()
			cam.global_basis = Basis(x, z.cross(x), z)
			cam.space = true
		else:
			if cam.space:
				cam._land()
		var out := sp.place_in_space(cam.global_position)
		await get_tree().process_frame
		if sp.arrivals != arrivals:
			arrivals = sp.arrivals
			# The same place in space, and the same picture but for what moves.
			jump = maxf(jump, out.distance_to(sp.place_in_space(cam.global_position)))
			if prev != null and Engine.get_process_frames() - prev_at < 4:
				await get_tree().process_frame
				await get_tree().process_frame
				var now := _grab()
				prev.save_png("res://shots/planet_space_flight_before%d.png" % arrivals)
				now.save_png("res://shots/planet_space_flight_after%d.png" % arrivals)
				for img: Image in [prev, now]:
					img.resize(img.get_width() / 8, img.get_height() / 8, Image.INTERPOLATE_TRILINEAR)
				check("the picture is the same when the player comes over to %s" % sp.system.bodies[sp.here].name, _changed_share(prev, now, 0.12) < 0.2, "%.2f%% differs; the player moved %.1f m in space that frame" % [100.0 * _changed_share(prev, now, 0.12), jump])
				was = Time.get_ticks_usec()
			prev = null
		if sp.here != to and sp._next.get("ready", false) and cam.clear < (p.length() - scene.planet.get_radius()) * 0.8 and cam.clear < sp.WITHIN * 1.3 * sp.system.bodies[sp._next.index].radius + sp.WITHIN_M:
			prev = _grab()  # (the frame before, whichever it will be)
			prev_at = Engine.get_process_frames()
			was = Time.get_ticks_usec()
		if (Time.get_ticks_msec() - t_start) / 1000.0 > last_shot + 2.0:
			last_shot = (Time.get_ticks_msec() - t_start) / 1000.0
			_grab().save_png("res://shots/planet_space_flight%d.png" % shots)
			shots += 1
			was = Time.get_ticks_usec()
	print("[planet]    flown in %.1f s; made ready in %.0f ms, came over in %.1f ms; held back %d frames; frames over 22 ms: %s" % [(Time.get_ticks_msec() - t_start) / 1000.0, sp.ready_ms, sp.arrive_ms, sp.held_back, slow])
	check("the player is at the other planet", sp.here == to and is_equal_approx(scene.planet.get_radius(), sp.system.bodies[to].radius), PlanetBodies.title())
	check("no long stop on the way", slow.filter(func(a: Array) -> bool: return a[1] > 40).size() <= 6 and (slow.is_empty() or slow.map(func(a: Array) -> int: return a[1]).max() < 250), str(slow))
	check("what the player carries came along", not scene.items.inv.creative and scene.items.inv.get_slot(Inventory.addr(&"offhand", 0)) != null, "")
	var mem: Dictionary = VoxCore.memory(RenderingServer.get_video_adapter_name())
	print("[planet]    memory after it: %.2f GB, on the graphics card %.2f" % [float(mem.get("ram", 0)) / 1e9, float(mem.get("vram", 0)) / 1e9])
	cam._land()
	cam.look_from(cam.global_position, cam.global_position * 0.98 + cam.get_heading() * 30.0)
	await _wait_settled()
	await _frames(60)
	await _shot_here("space_landed")
	var d := cam.global_position.normalized()
	var hit: Dictionary = scene.world.raycast(d * (scene.planet.surface_radius(d) + 4.0), -d, 9.0)
	check("its ground is there to stand on", not hit.is_empty() and absf(hit.position.length() - scene.planet.surface_radius(d)) < 1.0, "")
	check("no digs of the other planet on it", scene.edits.get_count() == 0 or "--save=" in " ".join(OS.get_cmdline_user_args()), "%d edits" % scene.edits.get_count())


## The belt of floating rocks (`--space`): they are there, drawn, turning; one is dug into, cut in two, what was dug is carried; gone away
## from and come back to it is as it was left, and so it is after a save.
func _space_rocks() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	check("there is a belt", scene.see_rocks() == "", "")
	Space.rate = 0
	scene.items.set_creative(false)
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	await _frames(60)
	var st: Dictionary = belt.rocks.get_stats()
	check("rocks are there", int(st.rocks) >= 6 and int(st.live) == int(st.rocks), str(st))
	var best := {}
	for r: Dictionary in belt.rocks.get_rocks():
		if best.is_empty() or absf(r.radius - 3.5) < absf(best.radius - 3.5):
			best = r
	var find := func() -> Dictionary:
		var b := {}
		for r: Dictionary in belt.rocks.get_rocks():
			if r.key == best.key and (b.is_empty() or r.voxels > b.voxels):
				b = r
		return b
	var side := Vector3(0.3, 0.5, -0.8).normalized()
	var view := func(far: float) -> void:
		var r: Dictionary = find.call()
		cam.look_from(r.position + side * (r.radius * far + 2.0), r.position)
		cam.space = true
	cam.look_from(best.position + PlanetScene.sun_now * 90.0 + side * 40.0, best.position)
	cam.space = true
	await _frames(40)
	await _shot_here("space_rocks")
	side = (PlanetScene.sun_now + side * 0.8).normalized()
	view.call(2.0)
	await _frames(40)
	await _shot_here("space_rock")
	var a := _grab()
	for k in 60:
		await _frames(1)
	check("it turns", _changed_share(a, _grab(), 0.05) > 0.01, "")
	var before: Dictionary = find.call()
	# Cut through its middle.
	var n := 0
	var longest := 0
	var along := side.cross(Vector3.UP).normalized()
	var step_m := 0.9
	var half := ceili(float(before.radius) / step_m)
	var mid: Vector3 = find.call().position
	for i in range(-half, half + 1):
		for j in range(-half, half + 1):
			belt.rocks.dig(mid + along * i * step_m + side * j * step_m, 0.75)
			n += 1
			var t := Time.get_ticks_msec()
			await _wait(func() -> bool: return int(belt.rocks.get_stats().digging) == 0, 5000)
			longest = maxi(longest, Time.get_ticks_msec() - t)
	await _frames(30)
	var parts := belt.rocks.get_rocks().filter(func(r: Dictionary) -> bool: return r.key == best.key)
	var left := 0
	for r: Dictionary in parts:
		left += int(r.voxels)
	await _shot_here("space_rock_cut")
	check("dug through, it is in pieces that drift apart", parts.size() >= 2 and left < int(before.voxels), "%d pieces; %d voxels of %d; the longest dig %d ms (on a worker %.1f)" % [parts.size(), left, before.voxels, longest, belt.rocks.get_stats().dig_ms])
	var carried := 0
	for addr: Dictionary in scene.items.inv.all_addrs():
		var s := scene.items.inv.get_slot(addr)
		carried += s.count if s != null and s.id in [&"rock", &"coal", &"iron_ore", &"copper_ore", &"gold_ore"] else 0
	check("what was dug is carried", carried > 50, "%d" % carried)
	# Away and back.
	var home := cam.global_position
	cam.look_from(home * 1.4, Vector3.ZERO)
	cam.space = true
	await _frames(60)
	check("far from it there is none", int(belt.rocks.get_stats().rocks) == 0, str(belt.rocks.get_stats().rocks))
	var bytes := belt.rocks.to_bytes()
	var other := VoxelRocks.new()
	var read := other.from_bytes(bytes)
	other.add_rock(best.key, 1, 1.0, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	other.update(0.016)
	var again := 0
	for r: Dictionary in other.get_rocks():
		again += int(r.voxels)
	check("a save has it as it was left", read and again == left, "%d of %d voxels; %.1f kB" % [again, left, bytes.size() / 1024.0])
	cam.look_from(home, before.position)
	cam.space = true
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	var back := 0
	for r: Dictionary in belt.rocks.get_rocks():
		back += int(r.voxels) if r.key == best.key else 0
	check("come back to, it is as it was left", back == left, "%d of %d" % [back, left])
	await _frames(60)
	print("[planet]    in the belt: pieces %.3f ms, sun %.3f ms, sky %.3f ms GPU; physics %.2f ms; the last rock was made in %.0f ms" % [await _median_of("objects_gpu_ms", 40), await _median_of("shadow_gpu_ms", 40), await _median_of("sky_gpu_ms", 40), belt.rocks.get_stats().step_ms, belt.rocks.get_stats().make_ms])


## The menu's page of the solar system, and what the sky costs (`--space`).
func _space_menu() -> void:
	var cam := scene.camera
	await _wait(func() -> bool: return scene.space.balls_ready(), 60000)
	scene.options.open_planets()
	await _frames(10)
	await _shot_here("space_menu")
	var rows := 0
	for i in scene.space.system.bodies.size():
		rows += 1 if scene.options.find_child("Body_%d" % i, true, false) != null else 0
	check("the menu lists them all", rows == scene.space.system.bodies.size(), "%d" % rows)
	scene.options.close()
	cam.scripted = true
	var d := PlanetScene.sun_now
	var g := maxf(scene.planet.surface_radius(d), scene.planet.get_radius())
	cam.look_from(d * (g + 2.0), d * (g + 8.0) + d.cross(Vector3.UP) * 20.0)
	await _wait_settled()
	var ms := []
	for on: bool in [true, false, true]:
		scene.sky_mat.set_shader_parameter("space_sun", Vector4.ZERO)
		scene.space.on = on
		await _frames(30)
		var all := []
		for k in 60:
			await _frames(1)
			all.append(RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid()))
		all.sort()
		ms.append(all[30])
	scene.space.on = true
	print("[planet]    a frame on the ground looking at the sky: %.2f ms GPU with the solar system, %.2f without, %.2f with" % ms)
	# A clock that is not stopped: the sun goes its way.
	Space.rate = 3
	var was := PlanetScene.sun_now
	await get_tree().create_timer(2.0).timeout
	var turned := rad_to_deg(was.angle_to(PlanetScene.sun_now))
	check("the sun goes round with the clock", turned > 1.0 and turned < 6.0, "%.2f degrees in 2 s at 4 times" % turned)


## Flown by the keys and the mouse (`--space`): up into space, the view turned about, and down again: it never jumps, it is faster the
## further out, and it is level over the ground.
func _space_fly() -> void:
	var cam := scene.camera
	var press := func(code: Key, on: bool) -> void:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = on
		Input.parse_input_event(e)
	var d := (Vector3(0.0, 1.0, 0.1) + PlanetScene.sun_now * 0.3).normalized()  # (out of the plane the others are in)
	var r := scene.planet.get_radius()
	cam.look_from(d * (maxf(scene.planet.surface_radius(d), r) + 10.0), d * r * 3.0 + d.cross(Vector3.UP) * 900.0)
	await _wait_settled()
	cam.scripted = false
	var got := {"most": 0.0, "fastest": 0.0, "was": cam.global_basis}  # (a lambda has copies of plain values)
	var modes := []
	var seen := func() -> void:
		got.most = maxf(got.most, rad_to_deg(Quaternion((got.was.inverse() * cam.global_basis).orthonormalized()).get_angle()))
		got.was = cam.global_basis
		got.fastest = maxf(got.fastest, cam.speed)
		if modes.is_empty() or modes.back() != cam.space:
			modes.append(cam.space)
	press.call(KEY_W, true)
	var t := Time.get_ticks_msec()
	while cam.global_position.length() < r * 5.0 and Time.get_ticks_msec() - t < 40000:
		await get_tree().process_frame
		seen.call()
	press.call(KEY_W, false)
	var up_s := (Time.get_ticks_msec() - t) / 1000.0
	var out := cam.global_position.length() / r
	# About, by the mouse, over and sideways, until the planet is before it.
	cam._captured = true
	for k in 400:
		var to := cam.global_basis.inverse() * (-cam.global_position).normalized()
		if to.z < -0.995:
			break
		var e := InputEventMouseMotion.new()
		e.relative = Vector2(signf(to.x if absf(to.x) > 0.02 else 1.0) * 8.0, -signf(to.y) * 5.0)
		cam._unhandled_input(e)
		await get_tree().process_frame
		seen.call()
	cam._captured = false
	press.call(KEY_W, true)
	t = Time.get_ticks_msec()
	while cam.altitude > 120.0 and Time.get_ticks_msec() - t < 40000:
		await get_tree().process_frame
		seen.call()
	press.call(KEY_W, false)
	for k in 240:
		await get_tree().process_frame
		seen.call()
	var tilt := rad_to_deg(asin(clampf(cam.global_basis.x.dot(cam.global_position.normalized()), -1.0, 1.0)))
	check("up into space by the keys, and faster the further out", out >= 4.9 and got.fastest > 900.0, "%.1f radii out in %.1f s, at most %.0f m/s" % [out, up_s, got.fastest])
	check("the view never jumps", got.most < 6.0 and got.most > 0.5, "at most %.2f degrees from one frame to the next" % got.most)
	check("down again it is level", modes == [false, true, false] and absf(tilt) < 1.0 and cam.altitude < 200.0, "%s, %.2f degrees of tilt, %.0f m up" % [modes, tilt, cam.altitude])
	cam.scripted = true


## Pictures side by side, so many a row, each `w` wide.
func _sheet(name: String, pics: Array, row := 3, w := 620) -> void:
	var h: int = w * pics[0].get_height() / pics[0].get_width()
	var out := Image.create_empty(w * mini(row, pics.size()), h * ceili(float(pics.size()) / row), false, Image.FORMAT_RGB8)
	for k in pics.size():
		var img: Image = pics[k].duplicate()
		img.convert(Image.FORMAT_RGB8)
		img.resize(w, h, Image.INTERPOLATE_BILINEAR)
		out.blit_rect(img, Rect2i(0, 0, w, h), Vector2i((k % row) * w, (k / row) * h))
	out.save_png("res://shots/%s.png" % name)


## A cave with a mouth near `mid` (a direction): [a place in it, the way out of it], the sun then put so that it shines in.
func _mouth(mid: Vector3, wide := 0.16, seed_ := 5) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_
	var best := []
	var most := 0.0
	var t_end := Time.get_ticks_msec() + 12000
	while Time.get_ticks_msec() < t_end and most < 0.9:
		var q := (mid + Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * wide).normalized()
		var p := q * (scene.planet.surface_radius(q) - rng.randf_range(3.0, 9.0))
		if p.length() < scene.planet.get_radius() + 3.0 or not _open(p) or not _open(p + q * 1.5) or not _open(p - q * 1.0):
			continue
		var out := Vector3.ZERO
		var n := 0
		var deep := 0.0
		for k in 48:
			var y := 1.0 - (k + 0.5) / 24.0
			var w := Vector3(cos(k * 2.39996) * sqrt(1.0 - y * y), y, sin(k * 2.39996) * sqrt(1.0 - y * y))
			var h: Dictionary = scene.world.raycast(p, w, 120.0)
			if h.is_empty():
				out += w
				n += 1
			else:
				deep = maxf(deep, p.distance_to(h.position) if absf(w.dot(q)) < 0.4 else 0.0)
		if n < 2 or n > 9:
			continue
		var way := out.normalized()
		var score: float = (0.5 if way.dot(q) < 0.75 and way.dot(q) > 0.1 else 0.1) + clampf(deep / 60.0, 0.0, 0.5)
		if score > most:
			most = score
			best = [p, way]
	return best


## How a cave's mouth and its depths are lit, from in front of it, in it looking out, and deeper in; with a flashlight and a torch; and
## what its light costs (`--part=cave_light`; for the eye, no checks).
func _cave_light() -> void:
	var cam := scene.camera
	cam.scripted = true
	var mid: Vector3 = scene.areas[0][0]
	for a: Array in scene.areas:
		if a[2] == "face 4 (2, 0)":
			mid = a[0]
	cam.look_from(mid * (scene.planet.surface_radius(mid) + 3.0), mid * 10000.0 + Vector3.ONE)
	await _wait_settled()
	var m := _mouth(mid)
	if m.is_empty():
		print("[planet]    no mouth found")
		return
	var p: Vector3 = m[0]
	var way: Vector3 = m[1]
	var up := p.normalized()
	cam.look_from(p, p + way)
	await _wait_settled()
	var inward := -(way - up * way.dot(up)).normalized()
	var at := [p]
	for k in 3:  # deeper in: always where it goes on furthest
		var far := 0.0
		var to := inward
		for j in 40:
			var w := inward.rotated(up, (j % 8 - 3.5) * 0.3) + up * ((j / 8) * 0.12 - 0.3)
			var h: Dictionary = scene.world.raycast(at.back(), w.normalized(), 60.0)
			var l := 60.0 if h.is_empty() else (at.back() as Vector3).distance_to(h.position)
			if l > far:
				far = l
				to = w.normalized()
		at.append(at.back() + to * minf(far * 0.6, 14.0))
		inward = (to - up * to.dot(up)).normalized()
	var sun := (way + up * 0.35).normalized()
	scene.set_sun(sun, 1.0)
	scene.items.held.force_visible = false
	var views := [[p + way * 9.0 + up * 1.0, p], [p, p + way * 4.0], [p, at[1]], [at[1], at[2]], [at[2], at[1]], [at[3], at[2]]]
	for q: Array in views:
		if not _open(q[0]) and q[0] != p:
			q[0] = scene.ground_under(q[0]) * (q[0] as Vector3).normalized() + up * 1.6
	print("[planet]    the mouth at %s, %.1f m from the middle, %.1f under the ground" % [p, p.length(), scene.planet.surface_radius(up) - p.length()])
	if "--bounce-view" in OS.get_cmdline_user_args():
		var thrown := []
		for q: Array in views:
			cam.look_from(q[0], q[1])
			await _wait_settled()
			for r in scene.renderers:
				r.set_debug_view(9)
			await _frames(90)
			thrown.append(_grab())
			for r in scene.renderers:
				r.set_debug_view(0)
		_sheet("cave_light_thrown", thrown)
		return
	var bare := []
	for shafts: bool in [false, true]:
		_air(0.34, 0.0, -1.0, shafts)
		for q: Array in views:
			cam.look_from(q[0], q[1])
			await _wait_settled()
			await _frames(90)
			bare.append(_grab())
			if not shafts and q == views[3]:
				print("[planet]    in the cave: sky and bounce %.3f ms" % await _median_of("sky_gpu_ms", 40))
				_bounce(false)
				await _frames(60)
				print("[planet]    ... no bounce %.3f ms" % await _median_of("sky_gpu_ms", 40))
				_bounce(true)
			if shafts:
				print("[planet]    air %.3f ms, sun map %.3f, sky and bounce %.3f" % [await _median_of("air_gpu_ms", 15), await _median_of("sun_map_gpu_ms", 15), await _median_of("sky_gpu_ms", 15)])
	_sheet("cave_light_bare", bare.slice(0, 6))
	_sheet("cave_light_shafts", bare.slice(6, 12))
	var lit := []
	var hand := Inventory.addr(&"offhand", 0)
	for id: StringName in [&"flashlight", &"torch"]:
		scene.items.held.force_visible = true
		scene.items.inv.set_slot(hand, ItemStack.make(id))
		for k: int in [3, 4, 5]:
			cam.look_from(views[k][0], views[k][1])
			await _wait_settled()
			await _frames(90)
			lit.append(_grab())
			print("[planet]    %s: lamp %.3f, sky and bounce %.3f ms" % [id, await _median_of("lamp_gpu_ms", 30), await _median_of("sky_gpu_ms", 30)])
	scene.items.inv.set_slot(hand, null)
	scene.items.held.force_visible = false
	_sheet("cave_light_lamps", lit)
	_air(0.0, 0.0)


## A rock that has turned a long while is cut in two (`--space`): from one frame to the next nothing in the picture jumps.
func _rock_cut() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	scene.see_rocks()
	Space.rate = 2
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	for k in 2400:
		belt.rocks.update(1.0 / 30.0)
	var best := {}
	for r: Dictionary in belt.rocks.get_rocks():
		if best.is_empty() or absf(r.radius - 3.5) < absf(best.radius - 3.5):
			best = r
	var find := func() -> Dictionary:
		var b := {}
		for r: Dictionary in belt.rocks.get_rocks():
			if r.key == best.key and (b.is_empty() or r.voxels > b.voxels):
				b = r
		return b
	var side := (PlanetScene.sun_now + PlanetScene.sun_now.cross(Vector3.UP) * 0.5).normalized()
	var r0: Dictionary = find.call()
	var mid: Vector3 = r0.position
	cam.look_from(mid + side * (r0.radius * 2.2), mid)
	cam.space = true
	await _frames(90)
	print("[planet]    it has turned %.0f degrees" % rad_to_deg(Quaternion((r0.turn as Basis).orthonormalized()).get_angle()))
	mid = (find.call() as Dictionary).position
	var along := side.cross(Vector3.UP).normalized()
	var up := along.cross(side)
	Engine.time_scale = 0.0  # (the clock stands, or the cut would go astray on the turning rock)
	var worst := 0.0
	var parts := 1
	for i in range(-5, 6):
		for j in range(-5, 6):
			if parts > 1:
				break
			var c := mid + up * (i * 0.8) + side * (j * 0.8)
			if not belt.rocks.dig(c, 0.7):
				continue
			var was := _grab()
			for k in 30:
				await _frames(1)
				var now := _grab()
				var n: int = belt.rocks.get_rocks().filter(func(r: Dictionary) -> bool: return r.key == best.key).size()
				if n != parts:
					_sheet("rock_cut_%d" % n, [was, now], 2, 900)
					print("[planet]    %d parts: %.2f%% of the picture changed that frame" % [n, 100.0 * _changed_share(was, now, 0.1)])
					worst = maxf(worst, _changed_share(was, now, 0.1))
					parts = n
				was = now
				if int(belt.rocks.get_stats().digging) == 0:
					break
	Engine.time_scale = 1.0
	await _frames(40)
	await _shot_here("rock_cut_after")
	check("a part that comes loose stays where it was", parts > 1 and worst < 0.06, "%.1f%%" % (100.0 * worst))


## Out of fly mode by a floating rock (`--space`): down on it, all round it on foot, built on, a torch put down; a small one bumped into.
func _space_walk() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	scene.see_rocks()
	scene.items.set_creative(true)
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	var best := {}
	for k in 12:  # along the belt to a big one
		for r: Dictionary in belt.rocks.get_rocks():
			if best.is_empty() or r.radius > best.radius:
				best = r
		if best.radius > 7.0:
			break
		var n: Vector3 = scene.space.turn().inverse() * scene.space.system.bodies[scene.space.here].axis
		cam.look_from(cam.global_position.rotated(n.normalized(), 300.0 / belt.out), Vector3.ZERO)
		cam.space = true
		await _frames(90)
	var now := func() -> Dictionary:
		for r: Dictionary in belt.rocks.get_rocks():
			if r.key == best.key:
				return r
		return {}
	var r0: Dictionary = now.call()
	var side := (PlanetScene.sun_now + PlanetScene.sun_now.cross(Vector3.UP) * 0.3).normalized()
	cam.look_from(r0.position + side * (r0.radius + 5.0), r0.position + side * 3.0 + side.cross(Vector3.UP) * 4.0)
	cam.space = true
	await _frames(20)
	var sw := scene.space.walker
	var from_it := func() -> float: return cam.global_position.distance_to((now.call() as Dictionary).position)
	var far: float = from_it.call()
	scene.set_walking(true)
	await _frames(3)
	check("out of fly mode the player stays where they are, afloat", sw.active and not scene.walker.active and absf(from_it.call() - far) < 0.3, "%.2f m nearer to the rock" % (far - from_it.call()))
	var at := Vector3.ZERO
	await _wait(func() -> bool: return sw.grounded, 15000)
	await _frames(60)
	r0 = now.call()
	check("the rock pulls them down on it", sw.grounded and sw.velocity.length() < 0.5, sw.text())
	await _shot_here("space_walk_on")
	# Round it: always ahead, until back where it began, by the rock's own axes.
	var place := func() -> Vector3: return ((now.call() as Dictionary).turn as Basis).inverse() * (cam.global_position - (now.call() as Dictionary).position).normalized()
	var was: Vector3 = place.call()
	var first := was
	var gone := 0.0
	var off := 0
	var n2 := 0
	var tilt := 0.0
	var ahead := cam.global_basis.z * -1.0
	var t := Time.get_ticks_msec()
	while gone < TAU and Time.get_ticks_msec() - t < 45000:
		ahead = (ahead - sw.up * ahead.dot(sw.up)).normalized()
		sw.wish = ahead
		cam.global_basis = Basis(ahead.cross(sw.up), sw.up, -ahead).orthonormalized()
		await get_tree().process_frame
		var p: Vector3 = place.call()
		gone += was.angle_to(p)
		was = p
		n2 += 1
		off += 0 if sw.grounded else 1
		tilt = maxf(tilt, rad_to_deg(sw.up.angle_to(-sw.pull)))
	sw.wish = Vector3.ZERO
	check("on foot all round it", gone >= TAU * 0.98 and float(off) / n2 < 0.15, "%.0f degrees in %.0f s, off the ground %.0f%% of the time, the body at most %.0f degrees off what is up" % [rad_to_deg(gone), (Time.get_ticks_msec() - t) / 1000.0, 100.0 * off / n2, tilt])
	await _wait(func() -> bool: return sw.grounded and sw.velocity.length() < 0.05, 3000)
	sw.hop = true
	await _frames(20)
	var high := not sw.grounded
	await _wait(func() -> bool: return sw.grounded, 8000)
	check("a jump, and down again", high and sw.grounded, "")
	# Built on, and a torch.
	await _frames(30)
	var fwd := (-cam.global_basis.z).slide(sw.up).normalized()  # (the view turned with the rock)
	cam.global_basis = Basis.looking_at((fwd * 1.6 - sw.up * 1.5).normalized(), sw.up)
	scene.items.inv.set_slot(scene.items.inv.main_addr(), ItemStack.make(&"dirt", 64))
	scene.items.inv.active_slot = 0
	scene.tool.size_index = 1
	var vox: int = (now.call() as Dictionary).voxels
	var aimed: Dictionary = scene.tool._aim(60.0)
	var built := scene.tool.use(false)
	await _wait(func() -> bool: return int(belt.rocks.get_stats().digging) == 0, 5000)
	await _frames(20)
	check("built on it", built and int((now.call() as Dictionary).voxels) > vox + 200, "%d voxels more; %s, aimed at %s" % [int((now.call() as Dictionary).voxels) - vox, built, aimed.get("rock", aimed)])
	scene.items.inv.set_slot(scene.items.inv.main_addr(), ItemStack.make(&"torch", 4))
	var hit: Dictionary = scene.tool._aim(8.0)
	var put: bool = scene.items.put_down(scene.items.inv.main_addr(), hit)
	await _frames(40)
	var key: String = scene.items.placed.things.keys().back() if put else ""
	var t0: Vector3 = ((now.call() as Dictionary).turn as Basis).inverse() * (scene.items.placed.things[key].pos - (now.call() as Dictionary).position) if put else Vector3.ZERO
	await _shot_here("space_walk_torch")
	await get_tree().create_timer(4.0).timeout
	var t1: Vector3 = ((now.call() as Dictionary).turn as Basis).inverse() * (scene.items.placed.things[key].pos - (now.call() as Dictionary).position) if put else Vector3.ONE
	check("a torch stands on it and turns with it", put and t0.distance_to(t1) < 0.02, "%.3f m off after 4 s" % t0.distance_to(t1))
	# A small one: no pull, but solid.
	var small := {}
	for r: Dictionary in belt.rocks.get_rocks():
		if r.radius < 2.6 and (small.is_empty() or r.position.distance_to(cam.global_position) < small.position.distance_to(cam.global_position)):
			small = r
	if not small.is_empty():
		cam.look_from(small.position + side * (small.radius + 4.0), small.position)
		sw.start(-side * 3.0)
		sw.touched = 0
		var least := INF
		for k in 200:
			await get_tree().process_frame
			for r: Dictionary in belt.rocks.get_rocks():
				if r.key == small.key:
					least = minf(least, r.position.distance_to(cam.global_position))
		check("a small rock is bumped into, not gone through", sw.touched > 0 and least > 0.5, "%d touches, %.2f m from its middle at the nearest" % [sw.touched, least])
	# Out of fly mode over the planet: no snap to the ground, a fall.
	scene.set_walking(false)
	var d := PlanetScene.sun_now.rotated(Vector3.UP, 0.4)
	cam.look_from(d * (maxf(scene.planet.surface_radius(d), scene.planet.get_radius()) + 60.0), d * 100.0 + d.cross(Vector3.UP) * 9000.0)
	await _wait_settled()
	at = cam.global_position
	scene.set_walking(true)
	await _frames(6)
	var fell := at.distance_to(cam.global_position)
	await _wait(func() -> bool: return scene.walker.grounded or scene.walker.in_water > 0.5, 15000)
	check("over the planet they fall, and land", fell < 3.0 and scene.walker.active and (scene.walker.grounded or scene.walker.in_water > 0.5), "%.2f m in the first 6 frames" % fell)
	scene.set_walking(false)


## The belt from afar (`--space`): its rocks are seen long before they are voxels, and nothing pops as one comes near.
func _space_belt() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	Space.rate = 0
	await _wait(func() -> bool: return belt._far != null, 30000)
	print("[planet]    %d rocks; their mesh took %.0f ms on a worker" % [belt.all.size(), belt.far_ms])
	scene.see_rocks()
	var mid := cam.global_position
	var n: Vector3 = scene.space.turn().inverse() * scene.space.system.bodies[scene.space.here].axis
	var out := mid.normalized()
	# The same rocks by the mesh alone and by their voxels.
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	await _frames(90)
	var big := {}
	for r: Dictionary in belt.rocks.get_rocks():
		if big.is_empty() or r.radius > big.radius:
			big = r
	var eye: Vector3 = big.position + (PlanetScene.sun_now + n * 0.3).normalized() * 60.0
	cam.look_from(eye, big.position)
	cam.space = true
	cam.fov = 25.0
	await _frames(90)
	var one: Dictionary = belt.all[big.key]
	var voxels := _grab()
	scene.renderer.set_rocks(null)
	for key: int in belt.all:
		belt.all[key].show = 1.0
		belt._put(belt.all[key])
	belt._tex.update(belt._img)
	await _frames(30)
	var mesh := _grab()
	_sheet("space_belt_same", [voxels, mesh], 2, 900)
	print("[planet]    the sun's light at that rock: %.2f; the ball before the sun %s; the rock %s, the sun %s" % [scene.space.light_left(big.position, scene.space.shader_of(big.position)), scene.space.shader_of(big.position), big.position, PlanetScene.sun_now])
	var a := _mean_tone(voxels, Rect2i(voxels.get_width() / 2 - 60, voxels.get_height() / 2 - 60, 120, 120)).get_luminance()
	var b := _mean_tone(mesh, Rect2i(voxels.get_width() / 2 - 60, voxels.get_height() / 2 - 60, 120, 120)).get_luminance()
	check("a rock afar looks as its voxels do", one.size > 2.0 and absf(a - b) < 0.06 and _changed_share(voxels, mesh, 0.25) < 0.05, "%.3f and %.3f bright; %.1f%% of the picture differs much" % [a, b, 100.0 * _changed_share(voxels, mesh, 0.25)])
	belt._drawn_by = null
	cam.fov = 75.0
	# Flown towards it from far off: what changes from one frame to the next.
	var far := mid + n * 1900.0 + out * 300.0
	cam.look_from(far, mid)
	cam.space = true
	await _frames(120)
	await _shot_here("space_belt_far")
	var dark := 0
	var img := _grab()
	for y in range(0, img.get_height(), 2):
		for x in range(0, img.get_width(), 2):
			dark += 1 if img.get_pixel(x, y).get_luminance() > 0.12 else 0
	var worst := 0.0
	var prev: Image = null
	var ms := []
	for k in 220:
		cam.look_from(far.lerp(mid + n * 60.0, k / 220.0), mid)
		cam.space = true
		await _frames(1)
		if k % 4 == 0:
			var pic := _grab()
			pic.resize(pic.get_width() / 2, pic.get_height() / 2, Image.INTERPOLATE_TRILINEAR)
			if prev != null and k > 8:
				worst = maxf(worst, _changed_share(prev, pic, 0.25))
			prev = pic
		if k % 55 == 0:
			_grab().save_png("res://shots/planet_space_belt_%d.png" % (k / 55))
	check("rocks are seen from 2 km off, and none pops as the player comes", dark > 40 and worst < 0.02, "%d bright points from afar; at most %.2f%% of the picture changed much in 4 frames" % [dark, 100.0 * worst])
	print("[planet]    belt: a frame %.2f ms GPU" % RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid()))


## Flying up (`--space`): looking over the horizon the player goes straight on out; looking level they keep to the ground.
func _space_up() -> void:
	var cam := scene.camera
	var d := (Vector3(0.0, 1.0, 0.1) + PlanetScene.sun_now * 0.3).normalized()
	var r := scene.planet.get_radius()
	var e := InputEventKey.new()
	e.keycode = KEY_W
	e.physical_keycode = KEY_W
	var got := []
	for deg: float in [0.0, 4.0, 15.0, 35.0]:
		cam.scripted = true
		var from := d * (maxf(scene.planet.surface_radius(d), r) + 40.0)
		var side := d.cross(Vector3.RIGHT).normalized()
		cam.look_from(from, from + (side * cos(deg_to_rad(deg)) + d * sin(deg_to_rad(deg))) * 100.0)
		await _wait_settled()
		cam.scripted = false
		var way := -cam.global_basis.z
		e.pressed = true
		Input.parse_input_event(e)
		var t := Time.get_ticks_msec()
		var turned := 0.0
		var most := 0.0
		var was := cam.global_basis
		while Time.get_ticks_msec() - t < 9000 and cam.global_position.distance_to(from) < r * 0.9:
			await get_tree().process_frame
			most = maxf(most, rad_to_deg(Quaternion((was.inverse() * cam.global_basis).orthonormalized()).get_angle()))
			was = cam.global_basis
		e.pressed = false
		Input.parse_input_event(e.duplicate())
		await get_tree().process_frame
		turned = rad_to_deg(way.angle_to(-cam.global_basis.z))
		got.append(turned)
		print("[planet]    looking %.0f degrees up: %.0f m flown, the way turned %.1f degrees, now %.0f m up; at most %.2f degrees in a frame" % [deg, cam.global_position.distance_to(from), turned, cam.altitude, most])
		cam.scripted = true
	check("level, the view keeps to the ground; over the horizon the way out is straight", got[0] > got[1] and got[1] > got[2] and got[0] > 0.5 and got[2] < 0.5 and got[3] < 0.5, str(got))


## From a planet without a moon the menu's button goes to where an eclipse comes soonest (`--space --body=desert:800`; the scene starts anew there).
func _eclipse_go() -> void:
	await _frames(30)
	if scene.space.system.bodies[scene.space.here].name == "Dune":
		print("[planet]    ", scene.see_eclipse())
		print("[planet]    ", scene.see_eclipse(true))
		await _frames(600)
		return
	scene.camera.scripted = true
	var e := scene.space.next_eclipse()
	print("[planet]    now %.0f, the next one %s" % [Space.time, e])
	for k in 12:
		print("[planet]       %.0f s on: %.2f of the sun" % [k * 20.0 - 40.0, scene.space.sun_seen(scene.camera.global_position, Space.time + k * 20.0 - 40.0)])
	await _wait_settled()
	var a := scene.space.sun_seen_here
	await get_tree().create_timer(12.0).timeout
	await _shot_here("eclipse_go")
	check("the player is where an eclipse begins", a > 0.5 and scene.space.sun_seen_here < a and scene.space.sun_seen_here < 0.97, "on %s, %.2f of the sun, then %.2f" % [scene.space.system.bodies[scene.space.here].name, a, scene.space.sun_seen_here])


## Rocks dug before (`--space --save=FILE`) are still there, and can be gone to.
func _space_kept() -> void:
	var belt: RockBelt = scene.space.belt
	await _wait(func() -> bool: return belt._far != null, 30000)
	var kept := belt.rocks.get_kept()
	scene.camera.scripted = true
	var found := 0
	var keys := {}
	for k: Dictionary in kept:
		keys[k.key] = k.at
	for key: int in keys:
		var p: Vector3 = scene.space.turn().inverse() * (keys[key] as Vector3)
		scene.camera.look_from(p * 1.02, p)
		scene.camera.space = true
		await _wait(func() -> bool: return belt.rocks.has(key), 4000)
		await _frames(30)
		found += 1 if belt.rocks.get_rocks().any(func(r: Dictionary) -> bool: return r.key == key) else 0
	await _shot_here("space_kept")
	check("every rock dug before is there", found == keys.size(), "%d of %d rocks (%d pieces)" % [found, keys.size(), kept.size()])


## The light in a cave by day, where the save left the player (`--part=cave_grain --save=FILE --body=...`): a picture taken as one walks is the
## picture one sees standing there, and a dig some metres off changes nothing but what it lets in.
func _cave_grain() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.items.held.force_visible = false
	_air(0.0, 0.0)
	var e: Variant = VoxelPlanetEdits.unpack(scene.edits.pack(0, 1 << 20))
	print("[planet]    edits: %d, %s" % [scene.edits.get_count(), str(e).left(300)])
	var m := _mouth(scene.areas.filter(func(a: Array) -> bool: return a[2] == "face 4 (0, 2)")[0][0])
	if m.is_empty():
		check("a cave's mouth", false, "")
		return
	var d: Vector3 = (m[0] as Vector3).normalized()
	scene.set_sun((m[1] * 0.6 + d).normalized(), 1.0)
	var inward: Vector3 = -(m[1] - d * d.dot(m[1])).normalized()
	cam.look_from(m[0] + d * 0.5, m[0] + d * 0.3 + inward * 10.0)
	var p := cam.global_position
	var b := cam.global_basis
	await _wait_settled()
	for on: bool in [false, true]:
		_bounce(on)
		var name := "on" if on else "off"
		cam.look_from(p, p - b.z)
		await _frames(240)
		var ref := _grab()
		print("[planet]    bounce %s: sky and bounce %.3f ms, ambient %.3f" % [name, await _median_of("sky_gpu_ms", 40), await _median_of("ambient_gpu_ms", 20)])
		for k in 30:
			var q := p + b.x * (1.5 * (1.0 - (k + 1) / 30.0))
			cam.look_from(q, q - b.z)
			await _frames(1)
		await _frames(1)
		var came := _grab()
		await _frames(240)
		var again := _grab()
		_sheet("cave_grain_%s" % name, [ref, came], 2, 900)
		for im: Image in [ref, came]:
			var light := im.duplicate() as Image
			light.adjust_bcs(4.0, 1.0, 1.0)
			_sheet("cave_grain_light_%s_%s" % [name, "stood" if im == ref else "came"], [light], 1, 1100)
		# A dig in the rock behind the player, that lets no light in.
		var hole := p + b.z * 5.0 - d * 5.0
		scene.edit_sphere(hole, 0.5, 0, 0)
		var dug := 0.0
		for k in 6:
			await _frames(4)
			dug = maxf(dug, _soft_off(again, _grab()))
		check("bounce %s: a cave's light keeps still as one walks, and as one digs out of sight" % name, _soft_off(ref, came) < 7.0 and dug < 5.0, "%.2f%% off walking, %.2f%% digging" % [_soft_off(ref, came), dug])
		print("[planet]    bounce %s: walking in %.2f%% off, standing twice %.2f%%; grain standing %.2f%%, walking %.2f%%" % [name, _soft_off(ref, came), _soft_off(ref, again), _grain(ref), _grain(came)])
	_bounce(false)


## How far apart two pictures are, as a share of their light, by 6 x 6 points: what the eye sees as blots that come and go.
func _soft_off(a: Image, b: Image) -> float:
	var x := a.duplicate() as Image
	var y := b.duplicate() as Image
	for im: Image in [x, y]:
		im.resize(im.get_width() / 6, im.get_height() / 6, Image.INTERPOLATE_TRILINEAR)
	var sum := 0.0
	var all := 0.0
	var other := 0.0
	for turn in 2:  # (all of it a little lighter is the eye, used to the dark by where it is: not counted)
		var by := all / maxf(other, 1e-6) if turn == 1 else 0.0
		all = 0.0
		for j in x.get_height():
			for i in x.get_width():
				var l := x.get_pixel(i, j).srgb_to_linear().get_luminance()
				if l > 0.1 or l < 0.003:
					continue  # the day outside; and what is so black that a picture has only a few steps for it
				var m := y.get_pixel(i, j).srgb_to_linear().get_luminance()
				sum += absf(l - m * by) if turn == 1 else 0.0
				other += m if turn == 0 else 0.0
				all += l
	return 100.0 * sum / maxf(all, 1e-6)


## Blots in one picture: how far its points are from those around them (24 points wide), as a share of their light.
func _grain(a: Image) -> float:
	var x := a.duplicate() as Image
	x.resize(x.get_width() / 6, x.get_height() / 6, Image.INTERPOLATE_TRILINEAR)
	var sum := 0.0
	var all := 0.0
	for j in range(2, x.get_height() - 2):
		for i in range(2, x.get_width() - 2):
			var l := x.get_pixel(i, j).srgb_to_linear().get_luminance()
			if l > 0.06:
				continue
			var m := 0.0
			for o: Vector2i in [Vector2i(-2, 0), Vector2i(2, 0), Vector2i(0, -2), Vector2i(0, 2)]:
				m += 0.25 * x.get_pixel(i + o.x, j + o.y).srgb_to_linear().get_luminance()
			sum += absf(l - m)
			all += l
	return 100.0 * sum / maxf(all, 1e-6)


## Standing still on a turning rock (`--space`): the player keeps to one place on it, and the view keeps still; and the far shape of a rock one is at is gone.
func _space_stand() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	scene.see_rocks()
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	await _frames(120)
	var left := 0
	for r: Dictionary in belt.rocks.get_rocks():
		if belt.all.has(r.key) and r.position.distance_to(cam.global_position) < RockBelt.NEAR_M * 0.95 and belt.all[r.key].show > 0.0:
			left += 1
			print("[planet]    far shape still shown: %s drawn %s show %.2f want %s, %.0f m, radius %.1f" % [r.key, r.drawn, belt.all[r.key].show, belt.all[r.key].get("want"), r.position.distance_to(cam.global_position), r.radius])
	check("rocks near by are voxels alone", left == 0, "%d of %d still have their far shape; %s" % [left, belt.rocks.get_rocks().size(), str(scene.renderer.get_stats().get("objects_unseen"))])
	var big := belt.rocks.get_rocks().filter(func(r: Dictionary) -> bool: return r.radius > 3.5)
	big.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.radius > b.radius)
	var sw := scene.space.walker
	var worst := 0.0
	var worst_turn := 0.0
	var spots := 0
	for r1: Dictionary in big.slice(0, 3):
		for way: Vector3 in [Vector3(1, 0.2, 0.1), Vector3(-0.3, 1, 0.5), Vector3(0.2, -0.4, -1)]:
			var now := func() -> Dictionary:
				for r: Dictionary in belt.rocks.get_rocks():
					if r.key == r1.key:
						return r
				return {}
			var r0: Dictionary = now.call()
			if r0.is_empty():
				continue  # (left behind)
			var side := way.normalized()
			scene.set_walking(false)
			cam.look_from(r0.position + side * (r0.radius + 2.5), r0.position + side * 3.0 + side.cross(Vector3.UP) * 4.0)
			cam.space = true
			await _frames(3)
			sw.start()
			if not await _wait(func() -> bool: return sw.grounded, 9000):
				continue
			await get_tree().create_timer(1.5).timeout
			spots += 1
			var at := []
			var look := []
			var off := 0
			var steps := PackedFloat32Array()
			for k in 180:
				await get_tree().process_frame
				var r: Dictionary = now.call()
				var back := Transform3D(r.turn, r.corner).affine_inverse()
				at.append(back * cam.global_position)
				look.append(back.basis * -cam.global_basis.z)
				off += 0 if sw.grounded else 1
				if k > 0:
					steps.append(at[k].distance_to(at[k - 1]))
					worst_turn = maxf(worst_turn, rad_to_deg(look[k].angle_to(look[k - 1])))
			steps.sort()
			worst = maxf(worst, steps[-2])
			print("[planet]    on %.1f m at %s: a frame moves one %.2f mm in the middle, %.2f mm at most; %.1f mm from first to last; in the air %d of 180" % [r0.radius, way, steps[steps.size() / 2] * 1000.0, steps[-1] * 1000.0, at[0].distance_to(at[-1]) * 1000.0, off])
	# On foot: the view goes evenly over the 5 cm steps.
	sw.wish = (-cam.global_basis.z).slide(sw.up).normalized()
	var eye := []
	for k in 200:
		await get_tree().process_frame
		sw.wish = sw.wish.slide(sw.up).normalized()
		if sw.grounded:
			eye.append([sw.velocity.length(), sw._low, sw._low_speed, get_process_delta_time()])
	sw.wish = Vector3.ZERO
	var nod := 0.0
	for k in range(1, eye.size()):
		nod = maxf(nod, absf(eye[k][2] - eye[k - 1][2]))
	print("[planet]    walking: the eye's own speed up and down changes by %.3f m/s from one frame to the next at the most (%d frames)" % [nod, eye.size()])
	check("one stands still on a rock", spots >= 3 and worst < 0.001 and worst_turn < 0.05, "%d places; at most %.2f mm and %.3f degrees from one frame to the next" % [spots, worst * 1000.0, worst_turn])
	sw.stop()


## Night with a moon (`--space`): the ground under a full moon is lighter than under a new one; a full moon is over the night side; rocks are not seen from the ground.
func _space_night() -> void:
	var cam := scene.camera
	cam.scripted = true
	var sp := scene.space
	Space.rate = 0
	await _wait(func() -> bool: return sp.balls_ready(), 60000)
	var moon := -1
	for i in sp.system.bodies.size():
		if int(sp.system.bodies[i].parent) == sp.here and (moon < 0 or sp.system.bodies[i].radius > sp.system.bodies[moon].radius):
			moon = i
	var t0 := Space.time
	var month: float = sp.system.bodies[moon].period
	var tones := []
	var full := 0.0
	var new_ := 0.0
	for k in 400:  # the moon against the sun, and beside it
		var t := t0 + month * 1.3 * k / 400.0
		var a := sp.seen_at(moon, t).angle_to(sp.seen_at(-1, t))
		full = t if full == 0.0 or a > sp.seen_at(moon, full).angle_to(sp.seen_at(-1, full)) else full
		new_ = t if new_ == 0.0 or a < sp.seen_at(moon, new_).angle_to(sp.seen_at(-1, new_)) else new_
	print("[planet]    %s: %.0f degrees from the sun at full, %.0f at new; a month %.0f min, a day %.0f min" % [sp.system.bodies[moon].name, rad_to_deg(sp.seen_at(moon, full).angle_to(sp.seen_at(-1, full))), rad_to_deg(sp.seen_at(moon, new_).angle_to(sp.seen_at(-1, new_))), month / 60.0, sp.system.bodies[sp.here].day / 60.0])
	Space.time = full
	var d := -sp.seen_at(-1, full).normalized()
	for k in 200:  # land in the middle of the night
		var q := (d + Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9)) * 0.0025 * k).normalized()
		if scene.planet.surface_radius(q) > scene.planet.get_radius() + 4.0:
			d = q
			break
	# The same ground at its midnights: the one with the most of a moon's light, and the one with the least.
	var g := d
	var at := g * scene.planet.surface_radius(g)
	var most := [-INF, 0.0]
	var least := [INF, 0.0]
	for k in 4000:
		var t := full + k * 10.0
		if sp.seen_at(-1, t).angle_to(-g) < 0.35:
			Space.time = t
			var l := maxf(sp._shine(sp.here, sp._places()).dot(g), 0.0)
			most = [l, t] if l > most[0] else most
			least = [l, t] if l < least[0] else least
	for t: float in [most[1], least[1]]:
		Space.time = t
		cam.look_from(g * (scene.planet.surface_radius(g) + 8.0), g * scene.planet.surface_radius(g) + g.cross(Vector3(0.3, 1.0, 0.1)).normalized() * 25.0)
		await _wait_settled()
		await _frames(60)
		await _shot_here("space_night_%s" % ("full" if t == most[1] else "new"))
		var img := _grab()
		tones.append(_mean_tone(img, Rect2i(0, img.get_height() * 3 / 4, img.get_width(), img.get_height() / 4)).srgb_to_linear().get_luminance())
	check("a full moon lights the ground", tones[0] > tones[1] * 1.15, "%.4f under it, %.4f without" % [tones[0], tones[1]])
	Space.time = full
	var g2 := sp.seen_at(moon).normalized()
	cam.look_from(g2 * (maxf(scene.planet.surface_radius(g2), scene.planet.get_radius()) + 3.0), g2 * 100000.0 + Vector3.ONE)
	await _wait_settled()
	cam.fov = 30.0
	await _frames(60)
	await _shot_here("space_full_moon")
	var off := month * 0.07  # (out of the planet's shadow)
	Space.time = full + off
	cam.look_from(g2 * (maxf(scene.planet.surface_radius(g2), scene.planet.get_radius()) + 3.0), sp.seen_at(moon))
	await _frames(60)
	await _shot_here("space_bright_moon")
	var lit := _grab()
	var bright := _mean_tone(lit, Rect2i(lit.get_width() / 2 - 25, lit.get_height() / 2 - 25, 50, 50)).srgb_to_linear().get_luminance()
	check("a moon near full is bright in the night sky", bright > 0.25, "%.3f" % bright)
	cam.fov = 75.0
	if sp.belt._far != null:
		check("from the ground no rocks are seen", float(sp.belt._mat.get_shader_parameter("all_show")) == 0.0, str(sp.belt._mat.get_shader_parameter("all_show")))


## A flashlight lying on the ground at night lights what is before it and nothing behind it; what it lights throws light back, faintly (`--part=lamp_back`).
func _lamp_back() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.items.held.force_visible = false
	var n := _night_place()
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	cam.look_from(d * (n[1] + 3.5) + d.cross(east) * 3.0, d * n[1] + east * 0.5)
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	for k in range(-6, 9):  # an even floor
		scene.edit_sphere(d * (n[1] + 2.2) + east * k * 0.6, 1.6, 0, 0)
	for k in range(-10, 14):
		for j in range(-5, 6):
			scene.edit_sphere(d * (n[1] + 0.2) + east * k * 0.35 + d.cross(east) * j * 0.35, 0.5, 1, rock)
	await get_tree().create_timer(1.0).timeout
	var floor_ := func(x: float) -> Vector3:
		var q: Vector3 = (d * n[1] + east * x).normalized()
		return scene.world.raycast(q * (n[1] + 2.5), -q, 6.0).position
	var got := {}
	for on: bool in [false, true]:
		_bounce(on)
		for lit: bool in [false, true]:
			scene.items.placed.clear()
			if lit:
				scene.items.placed.place(&"flashlight", floor_.call(0.0), -east, [], true)  # (its front is towards who put it down)
			await _frames(90)
			var img := _grab()
			if lit:
				await _shot_here("lamp_back_%s" % ("on" if on else "off"))
			var row := []
			for x: float in [-2.0, -1.2, -0.6, 1.0, 2.0]:
				row.append(_tone_at(img, floor_.call(x)).srgb_to_linear().get_luminance())
			got["%s %s" % [on, lit]] = row
	for on: bool in [false, true]:
		var gives := range(5).map(func(k: int) -> float: return got["%s true" % on][k] - got["%s false" % on][k])
		print("[planet]    bounce %s: 2, 1.2, 0.6 m behind it: %.4f %.4f %.4f; 1 and 2 m before it: %.4f %.4f" % [on, gives[0], gives[1], gives[2], gives[3], gives[4]])
		check("bounce %s: a flashlight lights nothing behind it to speak of" % on, gives[1] < 0.02 * maxf(gives[3], gives[4]) and gives[2] < 0.03 * maxf(gives[3], gives[4]), "%.1f%% of what is before it" % (100.0 * gives[2] / maxf(gives[3], gives[4])))
	scene.items.placed.clear()
	_bounce(false)


## The mean light of a picture, linear, of its middle; the brighter half of it apart.
func _light_of(im: Image) -> float:
	var x := im.duplicate() as Image
	x.resize(64, 40, Image.INTERPOLATE_TRILINEAR)
	var sum := 0.0
	for j in range(4, 30):
		for i in range(8, 56):
			sum += x.get_pixel(i, j).srgb_to_linear().get_luminance()
	return sum / (26.0 * 48.0)


## What a flashlight lit goes dark with it, and where one looked with it, and behind one; and it does not come through the ground (`--part=lamp_stale`):
## two rooms deep in the rock with 3 m between them.
func _lamp_stale() -> void:
	var cam := scene.camera
	cam.scripted = true
	_bounce(true)
	var n := _night_place(40.0)
	var d: Vector3 = n[0]
	var east: Vector3 = n[2]
	var north := d.cross(east)
	var a := d * (float(n[1]) - 24.0)
	var b := a + east * 15.0
	cam.look_from(a, a + east)
	await _wait_settled()
	var rock := VoxelRings.make_value(Color(0.55, 0.52, 0.5), 3)
	scene.edit_sphere(a, 9.0, 1, rock)
	scene.edit_sphere(b, 9.0, 1, rock)
	scene.edit_sphere(a - d * 7.0, 9.0, 1, rock)
	await get_tree().create_timer(0.5).timeout
	for m: Vector3 in [a, b]:  # (between them 5 m of rock; and one under a, 2 m of rock between)
		for k in 9:
			var t := k * 2.39996
			scene.edit_sphere(m + (east * cos(t) + north * sin(t)) * 2.2, 2.8 + 0.4 * sin(k * 2.9), 0, 0)
	scene.edit_sphere(a - d * 8.0, 3.2, 0, 0)
	await _wait_settled()
	await _frames(30)
	var hand := Inventory.addr(&"offhand", 0)
	scene.items.held.force_visible = true
	var look := func(from: Vector3, turned: float) -> void: cam.look_from(from, from + (east * cos(turned) + north * sin(turned)) * 4.0 - d * 0.4)
	look.call(a, PI)
	await _frames(120)
	var black := _light_of(_grab())
	# Shone all round, then put out looking away from where it shone last.
	scene.items.inv.set_slot(hand, ItemStack.make(&"flashlight"))
	for k in 90:
		look.call(a, TAU * k / 90.0)
		await _frames(1)
	look.call(a, 0.0)
	await _frames(60)
	var lit := _light_of(_grab())
	# Turned round: what is seen then is what stays. The same without light thrown back: what the smoothing of the picture (FSR2) itself takes.
	var offs := {}
	var ends := {}
	for on: bool in [false, true]:
		_bounce(on)
		look.call(a, 0.0)
		await _frames(90)
		for k in 20:
			look.call(a, PI * (k + 1) / 20.0)
			await _frames(1)
		await _frames(4)
		var later := [_grab()]
		for k in 3:
			await _frames(10)
			later.append(_grab())
		await _frames(200)
		var stays := _grab()
		offs[on] = later.map(func(im: Image) -> float: return snappedf(_soft_off(stays, im), 0.1))
		ends[on] = _light_of(later[0]) / _light_of(stays)
		if on:
			_sheet("lamp_stale_turned", [later[0], stays], 2, 900)
	print("[planet]    4, 14, 24, 34 frames after the turn, %% off: with %s, without %s" % [offs[true], offs[false]])
	look.call(a, 0.0)
	await _frames(40)
	scene.items.inv.set_slot(hand, null)
	await _frames(4)
	var out := _light_of(_grab())
	look.call(a, PI)
	await _frames(3)
	var behind := _light_of(_grab())
	print("[planet]    never lit %.5f, lit %.5f; put out %.5f, and looked round then %.5f" % [black, lit, out, behind])
	check("a flashlight put out leaves no light anywhere", out < black + 0.02 * lit and behind < black + 0.02 * lit, "%.1f%% of it where it shone, %.1f%% behind one" % [100.0 * (out - black) / lit, 100.0 * (behind - black) / lit])
	check("turned round with it the light is there at once, and none that goes off slowly", absf(ends[true] - 1.0) < 0.04 and offs[true][0] < offs[false][0] + 4.0 and offs[true][2] < offs[false][2] + 2.5, "%.1f%% lighter; %s %% off, %s without light thrown back" % [100.0 * (ends[true] - 1.0), offs[true], offs[false]])
	# One in the first room shining at the wall to the second, and at the floor over the third.
	var leaks := []
	for way: Array in [[a + east * 2.0, east, b, 0.0], [a, -d, a - d * 8.0, 1.0]]:
		look.call(way[2], 2.0)
		await _frames(90)
		var before := _light_of(_grab())
		scene.items.held.force_visible = false
		scene.items.placed.place(&"flashlight", way[0], -way[1] if way[3] == 0.0 else -east, [], true)
		var got := 0.0
		for k in 4:
			look.call(way[2], 2.0 + k * 1.57)
			await _frames(60)
			got = maxf(got, _light_of(_grab()) - before)
		leaks.append(got)
		scene.items.placed.clear()
		await _frames(10)
	check("none of its light comes through the ground", leaks.max() < 0.01 * lit, "%.2f%% of what it lights on its own side through 5 m, %.2f%% through 2 m" % [100.0 * leaks[0] / lit, 100.0 * leaks[1] / lit])
	scene.items.held.force_visible = false
	_bounce(false)


## Down to a planet's night side under a full moon, from space (`--space --part=space_dusk`): the ground is as light from afar as from near by, with no step
## where the ball gives way to the ground or the ground to its voxels. And what the system costs the processor each frame.
func _space_dusk() -> void:
	var cam := scene.camera
	cam.scripted = true
	var sp := scene.space
	Space.rate = 0
	await _wait(func() -> bool: return sp.balls_ready(), 60000)
	var home := sp.here
	var to := 6 if home != 6 else 2
	var moon := 7 if to == 6 else 3
	# The clock to when that moon is full over the planet to go to.
	var best := [-1.0, 0.0]
	for k in 600:
		var t := Space.time + float(sp.system.bodies[moon].period) * 1.2 * k / 600.0
		var a := sp.system.between(to, moon, t).angle_to(sp.system.between(to, -1, t))
		if a > best[0]:
			best = [a, t]
	Space.time = best[1] + 30.0
	await _frames(3)
	var us := 0
	for k in 100:
		var t0 := Time.get_ticks_usec()
		sp._light()
		us += Time.get_ticks_usec() - t0
	print("[planet]    the sky's sums: %.2f ms a frame" % (us / 100000.0))
	# The same place on it the whole way: land under the moon.
	var turned := sp.system.turned(to, Space.time).inverse()
	var day := "--day" in OS.get_cmdline_user_args()  # (by day, to compare)
	var d := (turned * sp.system.between(to, -1 if day else moon, Space.time)).normalized()
	var p2 := Space.make_body(sp.system.bodies[to], 64)
	for k in 4000:
		var q := (d + Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9)) * 0.0002 * k).normalized()
		if p2.surface_radius(q) > p2.get_radius() + 6.0:
			d = q
			break
	var r: float = sp.system.bodies[to].radius
	VoxelPlanet.set_body(PlanetBodies.index_of(sp.system.bodies[home].kind), sp.system.bodies[home].radius)
	var at := func(high: float) -> Vector3:  # in the axes of where the player is
		var own: Vector3 = d * (r + high)
		if sp.here == to:
			return own
		return sp.turn().inverse() * (sp.system.turned(to, Space.time) * own) + sp.seen_at(to)
	var rows := []
	var pics := []
	for high: float in [r * 6.0, r * 4.0, r * 2.5, r * 1.6, r * 1.0, r * 0.6, r * 0.3, r * 0.1, 30.0]:
		for k in 400:
			var eye: Vector3 = at.call(high)
			var mid: Vector3 = at.call(0.0)
			var z := (eye - mid).normalized()
			var x := z.cross(Vector3.UP if absf(z.y) < 0.9 else Vector3.RIGHT).normalized()
			cam.global_position = eye
			cam.global_basis = Basis(x, z.cross(x), z)
			cam.space = true
			cam.fov = clampf(rad_to_deg(2.0 * atan(150.0 / high)), 8.0, 75.0)
			await get_tree().process_frame
			if k > 60 and (high > r * 2.5 or (sp.here == to and scene.is_settled())):
				break
		sp._clouds_left = 0.0
		_air(0.0, 0.0)  # (no cloud in the way of it)
		await _frames(40)
		var im := _grab()
		pics.append(im)
		var l := 0.0
		for j in 9:
			for i in 9:
				l += im.get_pixel(im.get_width() / 2 + (i - 4) * 12, im.get_height() / 2 + (j - 4) * 12).srgb_to_linear().get_luminance() / 81.0
		rows.append([roundi(high), sp.here == to, snappedf(l, 0.0001), sp._shine(to, sp._places()).length(), snappedf(sp.glow_here.length(), 0.01)])
	cam.fov = 75.0
	_sheet("space_dusk", pics, 3, 500)
	print("[planet]    ", rows)
	var worst := 1.0
	for k in range(1, rows.size()):
		worst = maxf(worst, maxf(rows[k][2], 0.0004) / maxf(rows[k - 1][2], 0.0004))
		worst = maxf(worst, maxf(rows[k - 1][2], 0.0004) / maxf(rows[k][2], 0.0004))
	check("the night side is as light from space as from the ground", worst < 1.6, "at most %.2f times from one to the next" % worst)


## The sky's show (`--space --part=space_show`): the Milky Way, a ring (on Frost: `--body=ice:800`), an aurora and a meteor, from the ground and from space, and what they cost.
func _space_show() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.items.held.force_visible = false
	var sp := scene.space
	Space.rate = 0
	await _wait(func() -> bool: return sp.balls_ready(), 60000)
	_air(0.0, 0.0)
	sp._clouds_left = 0.0
	var r := scene.planet.get_radius()
	var axis: Vector3 = sp.system.bodies[sp.here].axis
	var sun := sp.seen_at(-1).normalized()
	# Night, 53 degrees from the equator: under the auroras' oval.
	var away := (-sun - axis * axis.dot(-sun)).normalized()
	var d := Vector3.ZERO
	for k in 3000:
		var q := (axis * 0.80 + away.rotated(axis, sin(k * 0.37) * 0.5) * 0.6 + Vector3(sin(k * 1.7), cos(k * 2.3), sin(k * 0.9)) * 0.00002 * k).normalized()
		if scene.planet.surface_radius(q) > r + 3.0:
			d = q
			break
	var g := scene.planet.surface_radius(d)
	var north := (axis - d * d.dot(axis)).normalized()
	var ms := func() -> float:
		var sum := 0.0
		for k in 30:
			await _frames(1)
			sum += RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
		return sum / 30.0
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	sp.aurora_set = 0.0
	cam.look_from(d * (g + 4.0), d * (g + 4.0) + north * 10.0 + d * 6.0)
	await _wait_settled()
	await _frames(60)
	var bare: float = await ms.call()
	var dark := _grab()
	await _shot_here("show_stars")
	sp.aurora_set = 1.0
	await _frames(40)
	var with: float = await ms.call()
	var lit := _grab()
	await _shot_here("show_aurora")
	var green := 0
	var n_all := 0
	for y in range(0, lit.get_height(), 4):
		for x in range(0, lit.get_width(), 4):
			var a := lit.get_pixel(x, y)
			var b := dark.get_pixel(x, y)
			green += 1 if a.g > b.g + 0.06 and a.g > a.r * 1.15 else 0
			n_all += 1
	check("an aurora is in the sky by night, green at its foot", green > n_all * 0.02, "%.1f%% of the picture; %.2f ms a frame without, %.2f with" % [100.0 * green / n_all, bare, with])
	sp.aurora_set = 0.0
	# A meteor held still.
	sp.meteors.clear()
	var at := d * (r * 1.16) + north * r * 0.28
	sp.meteors.append({"from": at, "way": (d.cross(north) - d * 0.3).normalized() * r * 0.35, "age": 0.5, "lasts": 1000.0, "bright": 1.5})
	sp._next_meteor = 1e9
	scene.set_process(true)
	for k in 12:
		sp.meteors[0].age = 0.5
		sp.meteors[0].lasts = 1.2
		await _frames(1)
	var burn := _grab()
	sp.meteors[0].lasts = 0.01
	await _shot_here("show_meteor")
	var bright := 0
	for y in range(0, burn.get_height(), 2):
		for x in range(0, burn.get_width(), 2):
			bright += 1 if burn.get_pixel(x, y).get_luminance() > dark.get_pixel(x, y).get_luminance() + 0.15 else 0
	check("a meteor burns in the sky", bright > 12, "%d points brighter" % bright)
	burn.save_png("res://shots/planet_show_meteor.png")
	# The band of the galaxy.
	var over := Vector3(0.46, 0.55, -0.70).normalized()
	var core := over.cross(Vector3(0.2, 1.0, 0.35)).normalized()
	var stars := sp.turn().inverse()
	cam.global_position = -sun * r * 6.0
	var z := -(stars * core)
	var x := (stars * over).cross(z).normalized()
	cam.global_basis = Basis(x, z.cross(x), z).orthonormalized()
	cam.space = true
	cam.global_position = (stars * over) * r * 7.0
	await _frames(60)
	await _shot_here("show_milky_way")
	if sp.system.bodies[sp.here].ring > 0.0:
		var n := axis.normalized()
		var side := (sun - n * sun.dot(n)).normalized()
		cam.look_from((side.rotated(n, 0.9) * 3.6 + n * 1.1) * r, Vector3.ZERO)
		cam.space = true
		await _frames(60)
		await _shot_here("show_ring")
		var im := _grab()
		var p: Vector3 = side.rotated(n, 1.9) * r * 1.9
		var on := _tone_at(im, p).srgb_to_linear().get_luminance()
		check("the ring is seen from space", on > 0.02, "%.3f" % on)
		# From the ground by day, and by night.
		for k: int in [0, 1]:
			var q := Vector3.ZERO
			for j in 3000:
				q = (n * 0.55 + side.rotated(n, 0.3 if k == 0 else 2.9) * 0.83 + Vector3(sin(j * 1.7), cos(j * 2.3), sin(j * 0.9)) * 0.0001 * j).normalized()
				if scene.planet.surface_radius(q) > r + 6.0:
					break
			var south := -(n - q * q.dot(n)).normalized()
			cam.look_from(q * (scene.planet.surface_radius(q) + 4.0), q * (scene.planet.surface_radius(q) + 4.0) + south * 10.0 + q * 4.0)
			await _wait_settled()
			await _frames(60)
			await _shot_here("show_ring_ground%d" % k)
		sp.aurora_set = 1.0
		cam.look_from((-sun * 0.8 + n * 1.0).normalized() * r * 3.0, Vector3.ZERO)
		cam.space = true
		await _frames(60)
		await _shot_here("show_aurora_space")
	sp.aurora_set = -1.0


## Water let go out in space is ice (`--space --part=space_ice`): on a rock, and by itself, where it stays, is built on, pulls, and is there again after a save.
func _space_ice() -> void:
	var cam := scene.camera
	cam.scripted = true
	var belt: RockBelt = scene.space.belt
	scene.see_rocks()
	scene.items.set_creative(true)
	await _wait(func() -> bool: return int(belt.rocks.get_stats().rocks) >= 6 and int(belt.rocks.get_stats().making) == 0, 30000)
	var before := int(belt.rocks.get_stats().rocks)
	cam.look_from(cam.global_position, cam.global_position + cam.global_position.normalized() * 50.0)
	cam.space = true
	scene.tool.size_index = 2
	await _frames(4)
	var m3 := scene.tool.use_ball()
	await _frames(90)
	var free := belt.rocks.get_rocks().filter(func(r: Dictionary) -> bool: return int(r.key) / 16 % 100000 >= RockBelt.FREE)
	check("a ball of water let go in the open is a ball of ice", free.size() == 1 and m3 > 0.0 and int(belt.rocks.get_stats().rocks) == before + 1, "%.2f m3, %d voxels; %s" % [m3, int(free[0].voxels) if free else 0, scene.tool.last_action])
	if free.is_empty():
		return
	var at: Vector3 = free[0].position
	cam.look_from(at + PlanetScene.sun_now * 5.0 + PlanetScene.sun_now.cross(Vector3.UP) * 2.0, at)
	cam.space = true
	await _frames(40)
	await _shot_here("space_ice")
	var v0 := int(free[0].voxels)
	for k in 4:  # more water on it
		scene.tool.use_ball()
		await _wait(func() -> bool: return int(belt.rocks.get_stats().digging) == 0, 4000)
		await _frames(20)
	free = belt.rocks.get_rocks().filter(func(r: Dictionary) -> bool: return int(r.key) / 16 % 100000 >= RockBelt.FREE)
	check("more water freezes on to it", free.size() == 1 and int(free[0].voxels) > v0 * 1.3, "%d voxels of %d before" % [int(free[0].voxels), v0])
	await _shot_here("space_ice_more")
	var bytes := belt.rocks.to_bytes()
	var other := VoxelRocks.new()
	check("and it is kept", other.from_bytes(bytes) and other.get_kept().any(func(k: Dictionary) -> bool: return k.key == free[0].key), "")


## The sun goes its way at the game's own pace: a shaft of its light in a cave moves with it, and does not shake (`--part=shaft_still`).
func _shaft_still() -> void:
	var cam := scene.camera
	cam.scripted = true
	scene.items.held.force_visible = false
	var h: Array = await _hut()
	_air(0.0, 0.0, -1.0, true)
	var sun0 := PlanetScene.sun_now
	var axis := sun0.cross(Vector3(0.3, 1.0, 0.2)).normalized()
	await _frames(60)
	var rows := []
	for moving: bool in [false, true]:
		var prev: Image = null
		var before: Image = null
		var shake := 0.0
		var all := 0.0
		for k in 90:
			if moving:
				scene.set_sun(sun0.rotated(axis, TAU / 2000.0 / 60.0 * k), 1.0)  # (a day of 33 minutes, 60 frames a second)
			await _frames(1)
			var im := _grab()
			im.resize(im.get_width() / 6, im.get_height() / 6, Image.INTERPOLATE_TRILINEAR)
			if before != null and k > 20:
				# What goes one way goes on; what shakes comes back.
				for y in range(0, im.get_height(), 2):
					for x in range(0, im.get_width(), 2):
						var a := before.get_pixel(x, y).get_luminance()
						var b := prev.get_pixel(x, y).get_luminance()
						var c := im.get_pixel(x, y).get_luminance()
						shake += absf(b - (a + c) * 0.5)
						all += b
			before = prev
			prev = im
		rows.append(100.0 * shake / maxf(all, 1e-6))
	await _shot_here("shaft_still")
	print("[planet]    ", h.size(), " a shaft shakes by %.4f%% of its light from frame to frame with the sun still, %.4f%% as it goes" % rows)
	check("shafts of light keep still as the sun goes round", rows[1] < rows[0] + 0.12, "%.4f%% and %.4f%%" % rows)


## What a weak graphics card makes of it (`--part=low_end`; on this desktop the processor's own: `--gpu-index 1`): frames by setting, on the ground and in a cave. No checks.
func _low_end() -> void:
	var cam := scene.camera
	cam.scripted = true
	_air(0.0, 0.0)
	var land := _find(15.0, 120.0, true)
	var g := scene.planet.surface_radius(land)
	var east := land.cross(Vector3.UP).normalized()
	var vp := get_viewport()
	print("[low end] %s, window %s" % [RenderingServer.get_video_adapter_name(), vp.get_visible_rect().size])
	cam.look_from(land * (g + 1.7), land * (g + 1.2) + east * 10.0)
	await _wait_settled()
	for how: Array in [["as it is by default", 2, true, 1, 0.67], ["weak card's default", 1, false, 0, 0.67], ["... at half the points", 1, false, 0, 0.5], ["... at a third", 1, false, 0, 0.34]]:
		for r in scene.renderers:
			r.set_ambient_shade(how[1])
			r.set_bounce_light(how[2])
			r.set_sun_shadows(how[3])
		vp.scaling_3d_scale = how[4]
		await _frames(20)
		var t0 := Time.get_ticks_usec()
		var n := 0
		while Time.get_ticks_usec() - t0 < 4000000:
			await get_tree().process_frame
			n += 1
		var ms := (Time.get_ticks_usec() - t0) / 1000.0 / n
		print("[low end] %-26s %6.1f ms a frame, %5.1f a second; the voxels' passes %.1f ms" % [how[0], ms, 1000.0 / ms, RayWatch.voxel_ms(scene.renderer.get_stats())])
