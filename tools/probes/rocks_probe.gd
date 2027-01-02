extends "res://tools/probes/probe.gd"
## The floating rocks (Docs/Space.md, VoxelRocks). Headless. One that turns is cut in two: every part is where it was, turned as it was.
##     godot --headless --path . --script res://tools/probes/rocks_probe.gd


func _step(r: VoxelRocks, n: int, dt := 1.0 / 60.0) -> void:
	for k in n:
		r.update(dt)
		OS.delay_msec(4)


func _later(r: VoxelRocks) -> Basis:
	_step(r, 6)
	return r.get_rocks()[0].turn


## In the frames after a break each part goes on turning as it did.
func _kicked(r: VoxelRocks, spin: float) -> void:
	var was := {}
	_step(r, 4)  # (their shapes are made)
	for k in 5:
		for p: Dictionary in r.get_rocks():
			if was.has(p.id):
				kick = maxf(kick, absf(Quaternion(((was[p.id] as Basis).inverse() * (p.turn as Basis)).orthonormalized()).get_angle() - spin) / maxf(spin, 1e-4))
			was[p.id] = p.turn
		_step(r, 6)


var kick := 0.0


func _run() -> void:
	var r := VoxelRocks.new()
	r.set_frame(Basis(Vector3(0.2, 1.0, 0.1).normalized(), 0.7))
	var at := Vector3(900, 200, -400)
	r.add_rock(1, 77, 3.5, at, Vector3.ZERO, Vector3(0.9, 0.5, -0.7))
	_step(r, 200)
	var spin: float = Quaternion(((r.get_rocks()[0].turn as Basis).inverse() * _later(r)).orthonormalized()).get_angle()
	check("a rock is there and turns", r.get_rocks().size() == 1, "")
	var mid: Vector3 = r.get_rocks()[0].position
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var n := 0
	# A cut through it, a slice at a time; before each dig and after it the same points are asked, those well outside the dig.
	var worst := 0.0
	var parts := 1
	for i in range(-5, 6):
		for j in range(-5, 6):
			var c := mid + Vector3(0, i * 0.8, j * 0.8)
			var pts := []
			for k in 400:
				pts.append(mid + Vector3(rng.randf_range(-3.5, 3.5), rng.randf_range(-3.5, 3.5), rng.randf_range(-3.5, 3.5)))
			var was := pts.map(func(p: Vector3) -> bool: return r.solid_at(p))
			if not r.dig(c, 0.7):
				continue
			while int(r.get_stats().digging) > 0:
				r.update(0.0)
				OS.delay_msec(1)
			var off := 0
			var of := 0
			for k in pts.size():
				if (pts[k] as Vector3).distance_to(c) > 0.85 and was[k]:
					of += 1
					off += 0 if r.solid_at(pts[k]) else 1
			if of > 60:
				worst = maxf(worst, float(off) / of)
			if r.get_rocks().size() != parts:
				parts = r.get_rocks().size()
				_kicked(r, spin)
				print("  %d parts; %.3f of the points are not in rock any more" % [parts, float(off) / maxi(of, 1)])
			if parts > 1:
				_step(r, 2)  # (until then the clock stands, or the cut would go astray)
			n += 1
	# A lump cut out of a hollow: what is left lies round it, and a hull round that would hold the lump too.
	var q := VoxelRocks.new()
	q.add_rock(2, 5, 6.0, Vector3(50, 0, 0), Vector3.ZERO, Vector3(0.3, 0.5, -0.2))
	_step(q, 200)
	var one: Dictionary = q.get_rocks()[0]
	var away := (one.turn as Basis) * Vector3(0.3, 0.9, 0.2).normalized()  # (always the same place on it)
	var top: Dictionary = q.raycast(one.position + away * 12.0, -away, 14.0)
	for k in 150:  # a shell round it (the clock stands: nothing moves)
		var y := 1.0 - (k + 0.5) / 75.0
		q.dig((top.position as Vector3) + Vector3(cos(k * 2.39996) * sqrt(1.0 - y * y), y, sin(k * 2.39996) * sqrt(1.0 - y * y)) * 1.4, 0.6)
		while int(q.get_stats().digging) > 0:
			q.update(0.0)
			OS.delay_msec(1)
	var freed := q.get_rocks().size()
	var was := {}
	var fastest := 0.0
	for k in 12:
		for o: Dictionary in q.get_rocks():
			if was.has(o.id) and k > 1:
				fastest = maxf(fastest, Quaternion(((was[o.id] as Basis).inverse() * (o.turn as Basis)).orthonormalized()).get_angle() * 10.0)
			was[o.id] = o.turn
		_step(q, 6)
	print("  a lump in a hollow: %d parts, the fastest turns %.2f rad/s, the rock did %.2f" % [freed, fastest, Vector3(0.3, 0.5, -0.2).length()])
	check("a lump cut out of a hollow is not thrown about", freed >= 2 and fastest < 0.9, "%.2f rad/s" % fastest)
	check("broken off, a part turns on as it did", parts >= 2 and kick < 0.35, "at most %.0f%% off the rock's own turning" % (100.0 * kick))
	check("what is left stays where it was at each dig, turned as it was", worst < 0.06, "%d digs, %d parts; at the worst %.3f of the points are off" % [n, parts, worst])
	# Dug into all the time, a big rock turns on as before: not held still while its shape is made anew.
	var b := VoxelRocks.new()
	b.add_rock(3, 9, 8.0, Vector3(0, 0, 90), Vector3.ZERO, Vector3(0.0, 0.3, 0.0))
	_step(b, 300)
	var from: Basis = b.get_rocks()[0].turn
	var t := 0.0
	var dt := 1.0 / 60.0
	while t < 2.0:
		var hit: Dictionary = b.raycast(Vector3(0, 0, 70), Vector3(0, 0, 1), 40.0)
		if not hit.is_empty() and int(b.get_stats().digging) == 0:
			b.dig(hit.position, 0.3)
		b.update(dt)
		t += dt
		OS.delay_msec(16)
	var big: Dictionary = b.get_rocks()[0]
	for o: Dictionary in b.get_rocks():
		big = o if o.voxels > big.voxels else big
	var turned := Quaternion((from.inverse() * (big.turn as Basis)).orthonormalized()).get_angle()
	check("dug into, a big rock goes on turning", absf(turned - 0.6) < 0.06, "%.2f rad in 2 s, %.2f if left alone; its shape takes %.0f ms" % [turned, 0.6, b.get_stats().shape_ms])
	# Gravity by size: a big one pulls, towards its middle, less further off; a small one does not; cut smaller, one pulls less.
	var h := VoxelRocks.new()
	h.add_rock(4, 11, 7.0, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	h.add_rock(5, 12, 1.3, Vector3(200, 0, 0), Vector3.ZERO, Vector3.ZERO)
	_step(h, 300)
	var up := Vector3(0.2, 1.0, -0.3).normalized()
	var ground: Vector3 = (h.raycast(up * 20.0, -up, 30.0) as Dictionary).position
	var pull := h.gravity_at(ground)
	var far := h.gravity_at(ground + up * 8.0)
	check("a big rock pulls, a small one does not", pull.length() > 0.8 and pull.length() < 2.5 and pull.normalized().dot(-up) > 0.9 and far.length() < pull.length() * 0.6
			and h.gravity_at(Vector3(200, 2, 0)).length() == 0.0 and h.gravity_at(up * 60.0).length() == 0.0, "%.2f m/s2 on it, %.2f 8 m over it" % [pull.length(), far.length()])
	# A body let fall on it comes to rest on its voxels, neither in them nor over them.
	var ball := ground + up * 2.0
	var speed := Vector3.ZERO
	var touched := 0
	for k in 600:
		speed += h.gravity_at(ball) / 60.0
		ball += speed / 60.0
		var hit: Dictionary = h.collide(ball, 0.3)
		if not hit.is_empty():
			ball += hit.push
			var n2: Vector3 = (hit.push as Vector3).normalized()
			speed -= n2 * speed.dot(n2)
			speed *= 0.9
			touched += 1
	var gap := INF
	for k in 400:
		var y := 1.0 - (k + 0.5) / 200.0
		for d: float in [0.28, 0.30, 0.33, 0.36]:
			if h.solid_at(ball + Vector3(cos(k * 2.4) * sqrt(1.0 - y * y), y, sin(k * 2.4) * sqrt(1.0 - y * y)) * d):
				gap = minf(gap, d)
	check("what falls on it lies on it", touched > 100 and speed.length() < 0.2 and gap >= 0.28 and gap < 0.4, "%d touches, %.2f m/s, rock %.2f m from its middle (its radius 0.30)" % [touched, speed.length(), gap])
	# Built on: the ball is there, also where it goes out of the rock's own box; and counted.
	var had := 0
	for o: Dictionary in h.get_rocks():
		had = o.voxels if o.key == 4 else had
	var on: Dictionary = h.raycast(up * 20.0, -up, 30.0)
	var value := VoxelRings.make_value(Color(0.5, 0.3, 0.2), 2)
	for k in 5:
		h.fill(on.position + up * (0.8 * k), 0.7, value)
		while int(h.get_stats().digging) > 0:
			h.update(0.0)
			OS.delay_msec(1)
	var made: Dictionary = h.take_filled()
	var now: int = 0
	for o: Dictionary in h.get_rocks():
		if o.key == 4:
			now = o.voxels
	check("built on, it has a pillar", h.solid_at(on.position + up * 3.5) and not h.solid_at(on.position + up * 4.6) and now - had == int(made.made[2]), "%d voxels more, %d counted" % [now - had, made.made[2]])
	# A thing on the pillar's top goes with it: through a dig elsewhere, a save, and the pillar cut off.
	var top2: Dictionary = h.raycast(up * 24.0, -up, 30.0)
	var stand := Transform3D(Basis(Quaternion(Vector3.UP, up)), top2.position)
	check("a thing is put on it", h.hold(77, top2.id, stand) and (h.held_at(77) as Transform3D).origin.distance_to(stand.origin) < 0.01, "")
	h.dig(-up * 6.0, 1.0)
	while int(h.get_stats().digging) > 0:
		h.update(0.0)
		OS.delay_msec(1)
	var still: bool = h.held_at(77) != null and (h.held_at(77) as Transform3D).origin.distance_to(stand.origin) < 0.02
	var copy := VoxelRocks.new()
	var read := copy.from_bytes(h.to_bytes())
	copy.add_rock(4, 11, 7.0, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	copy.update(0.0)
	var kept: bool = read and copy.held_at(77) != null and (copy.held_at(77) as Transform3D).origin.distance_to(stand.origin) < 0.02
	for k in 9:
		h.dig(on.position + up * 1.6 + up.cross(Vector3.RIGHT).normalized().rotated(up, k * 0.7) * (0.0 if k == 0 else 0.5), 0.6)
		while int(h.get_stats().digging) > 0:
			h.update(0.0)
			OS.delay_msec(1)
	var split := h.get_rocks().filter(func(o: Dictionary) -> bool: return o.key == 4).size()
	var carried: bool = split >= 2 and h.held_at(77) != null
	h.dig(top2.position, 0.6)
	while int(h.get_stats().digging) > 0:
		h.update(0.0)
		OS.delay_msec(1)
	check("it stays there through digs, a save, and the pillar cut off; its ground dug away it is loose", still and kept and carried and not h.is_held(77), "%s %s %s (%d parts)" % [still, kept, carried, split])
