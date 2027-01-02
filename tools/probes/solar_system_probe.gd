extends "res://tools/probes/probe.gd"
## The solar systems (Docs/Space.md), by their numbers. Headless. The same number makes the same system; what is in them can be gone to;
## nothing goes through anything else; places add up; the eclipse's shade is the sum the shader does.
##     godot --headless --path . --script res://tools/probes/solar_system_probe.gd


func _run() -> void:
	var same := true
	var sizes := true
	var least := 99
	var most := 0
	var close := INF
	var close_at := ""
	for n in range(1, 301):
		var s := SolarSystem.make(n)
		same = same and str(s.bodies) == str(SolarSystem.make(n).bodies)
		least = mini(least, s.bodies.size())
		most = maxi(most, s.bodies.size())
		for b in s.bodies:
			var can: Array = PlanetBodies.MADE_SIZES if b.recipe else PlanetBodies.KINDS[PlanetBodies.index_of(b.kind)].sizes
			sizes = sizes and int(b.radius) in can and (b.recipe.is_empty() or b.recipe == PlanetBodies.whole(b.recipe))
		if n > 40:
			continue
		for k in 40:
			var t := k * 1777.0
			for i in s.bodies.size():
				for j in range(i + 1, s.bodies.size()):
					# Room between two: over both highest grounds, and a moon is not in its planet's belt of rocks.
					var gap := s.between(i, j, t).length() - 1.7 * float(s.bodies[i].radius) - 1.7 * float(s.bodies[j].radius)
					if gap < close:
						close = gap
						close_at = "system %d: %s and %s" % [n, s.bodies[i].name, s.bodies[j].name]
	check("the same number, the same system", same)
	check("everything in them is a planet there can be", sizes)
	check("as many as the sky can show", least >= 4 and most <= SolarSystem.MOST, "%d to %d bodies" % [least, most])
	check("nothing meets anything else", close > 100.0, "at the least %.0f m apart (%s)" % [close, close_at])
	var s := SolarSystem.make(1)
	var worst := 0.0
	for k in 200:
		var t := k * 311.0
		for i in s.bodies.size():
			for j in s.bodies.size():
				worst = maxf(worst, (s.between(i, j, t) - (s.at(j, t) - s.at(i, t))).length())
	check("places add up", worst < 0.1, "%.3f m at most" % worst)
	# As the user asked on 2027-01-02: 5 to 30 km between planets, days of about half an hour, and real systems' rules.
	var near := INF
	var far := 0.0
	var noons := {}
	for p in s.bodies.size():
		var b := s.bodies[p]
		if b.parent >= 0 or b.radius < 400.0:
			continue
		noons[b.name] = 1.0 / (1.0 / b.day - 1.0 / b.period) / 60.0
		for q in s.bodies.size():
			if q != p and s.bodies[q].parent < 0 and s.bodies[q].radius >= 400.0:
				near = minf(near, s.between(p, q, 0.0).length())
				far = maxf(far, s.between(p, q, 0.0).length())
	check("the planets start 5 to 30 km from one another", near > 4900.0 and far < 30000.0, "%.1f to %.1f km" % [near / 1000.0, far / 1000.0])
	check("a day on Home is 30 to 35 minutes, longer near the sun", noons.Home > 30.0 and noons.Home < 35.0 and noons.Cinder > noons.Dune and noons.Dune > noons.Meadow and noons.Meadow < 45.0, str(noons))
	var kepler := true
	for p in s.bodies.size():
		for q in s.bodies.size():
			var a := s.bodies[p]
			var b := s.bodies[q]
			if a.parent == b.parent:
				kepler = kepler and absf(pow(a.period / b.period, 2.0) / pow(a.orbit / b.orbit, 3.0) - 1.0) < 0.001
	check("years and months by Kepler's third law", kepler)
	var locked := 0.0
	for p in s.bodies.size():
		if s.bodies[p].parent >= 0:
			var face := func(t: float) -> Vector3: return (s.turned(p, t).inverse() * s.between(p, s.bodies[p].parent, t)).normalized()
			for k in 20:
				locked = maxf(locked, rad_to_deg((face.call(0.0) as Vector3).angle_to(face.call(k * 977.0))))
	check("moons turn one side to their planet", locked < 10.0, "%.1f degrees off at most" % locked)
	var soon := {}
	for p in s.bodies.size():
		if s.bodies[p].parent < 0 and s.bodies[p].radius >= 400.0:
			var t0 := Time.get_ticks_msec()
			var e := s.next_eclipse(p, 0.0)
			soon[s.bodies[p].name] = "none" if e.is_empty() else "%.0f min by %s (%d ms)" % [e.time / 60.0, s.bodies[e.by].name, Time.get_ticks_msec() - t0]
	check("planets with a moon have an eclipse soon", soon.Home != "none" and soon.Meadow != "none" and soon.Frost != "none" and soon.Dune == "none", str(soon))
	var i := s.seat(3, 200.0, {})
	check("a place that is not of the system is given an orbit in it", i == s.bodies.size() - 1 and s.seat(3, 200.0, {}) == i and s.find(0, 2000.0, {}) == 2, "")
