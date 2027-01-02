extends "res://tools/probes/probe.gd"
## Two planets at once in one program (core/planet_body.h PlanetState). Headless. Their rings are built side by side, a frame
## of one, then of the other, with their workers at it all the while; the ground of each is its own, and what is dug on
## one is not on the other.
##     godot --headless --path . --script res://tools/probes/two_planets_probe.gd

const SEED := 7
const BODIES := [[1, 400.0], [6, 75.0], [0, 2000.0]]


func _run() -> void:
	var planets: Array[VoxelPlanet] = []
	var rings: Array[VoxelRings] = []
	var stands: Array[Vector3] = []
	var d := Vector3(0.4, 0.8, 0.45).normalized()
	for b: Array in BODIES:
		VoxelPlanet.set_body(b[0], b[1])
		var p := VoxelPlanet.new()
		p.create(SEED, 256)
		planets.append(p)
		stands.append(d * (p.surface_radius(d) + 2.0))
	var t0 := Time.get_ticks_msec()
	for k in planets.size():
		planets[k].make_current()
		var r := VoxelRings.new()
		r.set_planet_chart(planets[k].chart_centred(d, Vector3.RIGHT))
		r.create(2, SEED, 4)
		rings.append(r)
	var ready := 0
	while ready < rings.size() and Time.get_ticks_msec() - t0 < 60000:
		ready = 0
		for k in rings.size():
			planets[k].make_current()
			rings[k].update(stands[k], 4.0, 16 << 20)
			ready += 1 if rings[k].is_settled() else 0
		await process_frame
	check("all are built", ready == rings.size(), "%d ms" % (Time.get_ticks_msec() - t0))
	for k in planets.size():
		planets[k].make_current()
		check("%s: it is the size it was made" % [BODIES[k]], is_equal_approx(planets[k].get_radius(), BODIES[k][1]))
		var met := 0
		var worst := 0.0
		for n in 120:
			var side := d.cross(Vector3.UP).normalized().rotated(d, n * 2.39996)
			var q := (d * stands[k].length() + side * (0.1 * n)).normalized()
			var hit: Dictionary = rings[k].raycast(q * (planets[k].surface_radius(q) + 3.0), -q, 6.0)
			if not hit.is_empty():
				met += 1
				worst = maxf(worst, absf(hit.position.length() - planets[k].surface_radius(q)))
		check("%s: its voxels are its own ground" % [BODIES[k]], met > 90 and worst < 0.35, "%d points, at most %.2f m off" % [met, worst])
	# A hole in the first.
	planets[0].make_current()
	rings[0].edit_sphere(d * planets[0].surface_radius(d), 2.0, 0, 0)
	for n in 30:
		for k in rings.size():
			planets[k].make_current()
			rings[k].update(stands[k], 4.0, 16 << 20)
		await process_frame
	var deep := []
	for k in rings.size():
		planets[k].make_current()
		var hit: Dictionary = rings[k].raycast(stands[k], -d, 8.0)
		deep.append(stands[k].distance_to(hit.position) if not hit.is_empty() else -1.0)
	check("a hole dug in one is in that one alone", deep[0] > 3.7 and absf(deep[1] - 2.0) < 0.3 and absf(deep[2] - 2.0) < 0.3, str(deep))
	for k in rings.size():
		planets[k].make_current()
		rings[k] = null
	VoxelPlanet.set_body(0, 2000.0)
