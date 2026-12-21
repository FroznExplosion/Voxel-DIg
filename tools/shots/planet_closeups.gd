extends Node

## Close-ups low over the ground (Docs/PlanetPlan.md section 9): at seams (T's spots) and on a face's
## middle, 0.4 m over the ground, four headings each. shots/close_<seam>_<k>.png. Looking for leaks
## along cell edges and lines through the view.
##     godot --path . res://scenes/planet.tscn -- --planet-closeups --no-vsync

var scene: PlanetScene


func _ready() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _run() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var cam := scene.camera
	cam.scripted = true
	var only := -1
	var nudge := 0.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seam="):
			only = int(a.substr(7))
		if a.begins_with("--debug="):
			scene.renderer.set_debug_view(int(a.substr(8)))
		if a.begins_with("--nudge="):
			nudge = float(a.substr(8))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	var tag := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--debug="):
			tag = "_d" + a.substr(8)
	for i in [0, 12, 3]:
		if only >= 0 and i != only:
			continue
		var s: Array = scene.seams[i]
		var d: Vector3 = s[0]
		var at := d * (maxf(scene.planet.surface_radius(d), scene.planet.get_radius()) + 0.4)
		var t1 := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
		var t2 := d.cross(t1)
		at += (t1 + t2) * nudge  # metres off the spot (off the grid plane T's spots are on)
		for k in (1 if only >= 0 else 4):
			var a := float(k) * TAU / 4.0 + 0.3
			var dir := t1 * cos(a) + t2 * sin(a)
			cam.look_from(at, at + dir * 4.0 - d * 1.2)
			await _frames(5)
			while not scene.is_settled():
				await get_tree().process_frame
			await _frames(20)
			get_viewport().get_texture().get_image().save_png("res://shots/close_%d_%d%s.png" % [i, k, tag])
			print("[closeups] shots/close_%d_%d.png" % [i, k])
	if "--passview" in OS.get_cmdline_user_args():
		# planet_pass.gd's "low" and "high" views.
		var pp: Node = load("res://tools/shots/planet_pass.gd").new()
		pp.set("scene", scene)
		var land: Vector3 = pp.call("_find", 40.0, 120.0)
		pp.free()
		var ground := scene.planet.surface_radius(land)
		var east := land.cross(Vector3.UP if absf(land.y) < 0.9 else Vector3.RIGHT).normalized()
		var views := {"low": [land * (ground + 150.0), land * (ground - 40.0) + east * 1500.0], "high": [land * (ground + 1500.0), land * ground + east * 2500.0]}
		for nm in views:
			cam.look_from(views[nm][0], views[nm][1])
			await _frames(5)
			while not scene.is_settled():
				await get_tree().process_frame
			await _frames(20)
			get_viewport().get_texture().get_image().save_png("res://shots/view_%s%s.png" % [nm, tag])
	if "--beacons" in OS.get_cmdline_user_args():
		# M's corner beacons: from orbit over a corner, and from the ground 300 m from one.
		scene.toggle_corner_beacons()
		var k := Vector3(1, 1, 1).normalized()
		var side := k.cross(Vector3.UP).normalized()
		var nd := (k + side * 0.15).normalized()
		var views := {"orbit": [k.rotated(side, 0.5) * 4500.0, k * 2000.0], "near": [nd * (maxf(scene.planet.surface_radius(nd), scene.planet.get_radius()) + 10.0), k * 2050.0]}
		for nm in views:
			cam.look_from(views[nm][0], views[nm][1])
			await _frames(5)
			while not scene.is_settled():
				await get_tree().process_frame
			await _frames(20)
			get_viewport().get_texture().get_image().save_png("res://shots/beacons_%s.png" % nm)
	if "--topdown" in OS.get_cmdline_user_args():
		# Straight down from 6 m and 40 m: at seam 0 (an edge) and a face's middle.
		var spots := {"edge": scene.seams[0][0]}
		# Land within 300 m of a corner (the grid there is skewed 60-70 degrees): the first two found.
		for ci in range(12, 20):
			var k: Vector3 = (scene.seams[ci][1] as Vector3)
			var e1 := k.cross(Vector3.UP).normalized()
			var e2 := k.cross(e1)
			var found := false
			for ring in [40.0, 80.0, 150.0, 250.0]:
				for j in 24:
					var a := float(j) * TAU / 24.0
					var cd: Vector3 = (k + (e1 * cos(a) + e2 * sin(a)) * float(ring) / 2000.0).normalized()
					if not found and spots.size() < 3 and scene.planet.surface_radius(cd) > scene.planet.get_radius() + 2.0:
						spots["corner%d_%dm" % [ci, int(ring)]] = cd
						found = true
		var r := scene.planet.get_radius()
		var found := 0
		for i in 4000:
			var y := 1.0 - (float(i) + 0.5) / 2000.0
			var rr := sqrt(maxf(0.0, 1.0 - y * y))
			var dd := Vector3(cos(float(i) * 2.39996323) * rr, y, sin(float(i) * 2.39996323) * rr)
			var hh := scene.planet.surface_radius(dd) - r
			if hh > 10.0 and hh < 60.0 and i % 37 == 0:
				var f := scene.planet.face_of(dd)
				var g := scene.planet.to_grid(f, dd * r)
				var nm := "land%d_f%d_t%.2f_%.2f" % [found, f, g.x / 32768.0, g.z / 32768.0]
				spots[nm] = dd
				found += 1
				if found >= 4:
					break
		for nm in spots:
			var d: Vector3 = spots[nm]
			var g := maxf(scene.planet.surface_radius(d), scene.planet.get_radius())
			var t1 := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
			for h in [6.0, 30.0]:
				cam.look_from(d * (g + h), d * g + t1 * 0.01 * h)
				await _frames(5)
				while not scene.is_settled():
					await get_tree().process_frame
				await _frames(20)
				get_viewport().get_texture().get_image().save_png("res://shots/top_%s_%d%s.png" % [nm, int(h), tag])
	get_tree().quit()
