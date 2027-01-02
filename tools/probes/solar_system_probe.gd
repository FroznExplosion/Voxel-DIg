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
	check("nothing meets anything else", close > 150.0, "at the least %.0f m apart (%s)" % [close, close_at])
	var s := SolarSystem.make(1)
	var worst := 0.0
	for k in 200:
		var t := k * 311.0
		for i in s.bodies.size():
			for j in s.bodies.size():
				worst = maxf(worst, (s.between(i, j, t) - (s.at(j, t) - s.at(i, t))).length())
	check("places add up", worst < 0.1, "%.3f m at most" % worst)
	var near := PackedFloat32Array()
	for p in [1, 2, 6, 9]:
		var d := INF
		for q in [0, 1, 2, 6, 9]:
			if q != p:
				d = minf(d, s.between(p, q, 0.0).length())
		near.append(d / 1000.0)
	check("each planet of the first system has another 20 to 50 km away", Array(near).all(func(d: float) -> bool: return d > 20.0 and d < 50.0), str(near))
	var i := s.seat(3, 200.0, {})
	check("a place that is not of the system is given an orbit in it", i == s.bodies.size() - 1 and s.seat(3, 200.0, {}) == i and s.find(0, 2000.0, {}) == 2, "")
