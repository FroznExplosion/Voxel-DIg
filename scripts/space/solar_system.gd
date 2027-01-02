class_name SolarSystem
extends RefCounted
## A sun and what goes round it (Docs/Space.md): which planets, moons and rocks there are, where each is and how it is turned at a
## time. After zylanntest's SolarSystemData and SolarSystemResolver: a number makes the same system every time, orbits
## never cross, a moon is a planet like any other. Number 1 was put together by hand, so that the planets there were before space are in it.

const SUN_RADIUS := 500.0
const MOST := 15  ## bodies: the sky's (space_bodies.gdshaderinc SPACE_MOST), with one for a place that is not of the system

# Real systems' rules, pressed together (Docs/Space.md): the further out the slower round, by Kepler's third law (_year, _month); great planets turn fast,
# small ones slowly, those near their sun are held back by its tides; a moon always turns the same side to its planet; small rocks turn fastest. Planets
# lie further apart the further out, and what goes round one keeps clear of the next.
const HOME_ORBIT := 15600.0
const HOME_YEAR_S := 12.0 * 32.0 * 60.0  ## twelve of its days
const DAY_MIN := 38.0  ## of a planet of 800 m, far enough out

var number := 1
## Each: name, kind (PlanetBodies.KINDS), radius, recipe ({}: the kind's own), parent (its index, -1: the sun), orbit (m), phase (rad),
## period (s), lean (rad: its orbit's), day (s), axis (a unit vector, in space).
var bodies: Array[Dictionary] = []


static func make(n: int) -> SolarSystem:
	var s := SolarSystem.new()
	s.number = n
	if n == 1:
		s._by_hand()
	else:
		s._by_number()
	return s


func _by_hand() -> void:
	_planet("Cinder", &"ash", 400, 5500.0, 150.0, 0.0, 1.0)
	_planet("Dune", &"desert", 800, 9000.0, 116.0, 0.5, 12.0)
	var home := _planet("Home", &"home", 2000, HOME_ORBIT, 95.0, 0.0, 9.0)
	_moon("Pale", &"moon", 400, home, 4300.0, 20.0, 1.0)
	# Two rocks that share a planet's way, a sixth of a round before and behind it, as Jupiter's Trojans do.
	_rock("Long Rock", 150, HOME_ORBIT, 95.0 + 60.0, 1.0, 17.0, 30.0)
	_rock("Far Rock", 40, 24000.0, 78.0 - 60.0, -1.0, 11.0, 50.0)
	var green := _planet("Meadow", &"green", 800, 24000.0, 78.0, 0.4, 16.0)
	_moon("Little Moon", &"moon", 200, green, 2500.0, 140.0, 0.6)
	_moon("Pebble", &"asteroid", 75, green, 3300.0, 300.0, -3.0)
	var ice := _planet("Frost", &"ice", 800, 30800.0, 77.0, 0.3, 22.0)
	_moon("Shard", &"asteroid", 18, ice, 2150.0, 80.0, 4.0)
	_moon("Shade", &"moon", 400, ice, 3300.0, 250.0, 0.8)
	bodies[ice].ring = 0.95


## How far out a planet's rocks float (RockBelt).
static func belt(radius: float) -> float:
	return 1.6 * radius + 300.0


## Where a planet's ring of ice and dust begins and ends, if it has one (`ring`: how thick it is): its rocks float in it, its moons go round outside.
static func ring_span(radius: float) -> Vector2:
	return Vector2(1.32 * radius, belt(radius) + 110.0)


## How long a planet at `orbit` takes round the sun, s.
static func _year(orbit: float) -> float:
	return HOME_YEAR_S * pow(orbit / HOME_ORBIT, 1.5)


## ... and a moon round a planet.
static func _month(radius: float, orbit: float) -> float:
	return 10.0 * 60.0 * pow(orbit / radius, 1.5)


## From one noon to the next, s: 32 minutes on Home.
static func _noon_to_noon(radius: float, orbit: float) -> float:
	return DAY_MIN * 60.0 * pow(radius / 800.0, -0.19) * (1.0 + pow(5600.0 / orbit, 3.0))


func _planet(nm: String, kind: StringName, radius: int, orbit: float, phase_deg: float, lean_deg: float, tilt_deg: float, noon := 1.0) -> int:
	var i := _add(nm, kind, radius, -1, orbit, phase_deg, _year(orbit) / 60.0, lean_deg, 1.0, tilt_deg)
	# It goes round the sun while it turns: against the stars it turns a little faster.
	bodies[i].day = 1.0 / (1.0 / (_noon_to_noon(radius, orbit) * noon) + 1.0 / bodies[i].period)
	return i


## Turned by its planet's tides: the same side to it always. (Its axis is then its way's own.)
func _moon(nm: String, kind: StringName, radius: int, parent: int, orbit: float, phase_deg: float, lean_deg: float) -> int:
	var month := _month(bodies[parent].radius, orbit) / 60.0
	return _add(nm, kind, radius, parent, orbit, phase_deg, month, lean_deg, month, 0.0)


func _rock(nm: String, radius: int, orbit: float, phase_deg: float, lean_deg: float, day_min: float, tilt_deg: float) -> int:
	return _add(nm, &"asteroid", radius, -1, orbit, phase_deg, _year(orbit) / 60.0, lean_deg, day_min, tilt_deg)


## Orbits with room between them, planets at random but each kind once before any comes twice; moons and rocks.
func _by_number() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = number * 7919
	var kinds := [&"green", &"ice", &"desert", &"ash"]
	for k in range(kinds.size() - 1, 0, -1):
		var j := rng.randi_range(0, k)
		var t: StringName = kinds[k]
		kinds[k] = kinds[j]
		kinds[j] = t
	var count := rng.randi_range(3, 5)
	var at := rng.randf_range(4600.0, 5600.0)  # where what belongs to the last planet ends
	var turn := rng.randf() * 360.0
	for k in count:
		var own := {}
		var kind: StringName = kinds[k % kinds.size()]
		var r: int = [400, 400, 800, 800, 2000][rng.randi_range(0, 4)]
		if rng.randf() < 0.6:  # of a mix of its own
			for p: Dictionary in PlanetBodies.PARTS:
				own[p.id] = int(p.from) + rng.randi_range(0, p.options.size() - 1)
			own.shape = PlanetBodies.index_of(kind)
			own["seed"] = rng.randi_range(1, 999999)
			if own.air == 0:
				own.sea = 0
			own = PlanetBodies.whole(own)
		# What goes round it first: that says how much room it needs.
		var moons := []
		var out := belt(r) + 130.0
		for m in (rng.randi_range(1 if k == count - 1 else 0, 2) if bodies.size() + 3 < MOST - 1 else 0):
			var big := r >= 800 and rng.randf() < 0.7
			var mine: int = (200 if r < 2000 else 400) if big else [18, 40, 75][rng.randi_range(0, 2)]
			out += 200.0 + 1.7 * mine + rng.randf_range(100.0, 500.0)
			moons.append([big, mine, out])
			out += 1.7 * mine
		at += out + (rng.randf_range(300.0, 1500.0) if k > 0 else 0.0)
		var me := _planet(PlanetBodies.name_of(own) if own else String(PlanetBodies.KINDS[PlanetBodies.index_of(kind)].name), kind, r, at, turn, rng.randf_range(-0.8, 0.8), rng.randf_range(0.0, 28.0), rng.randf_range(0.9, 1.15))
		bodies[me].recipe = own
		var chance := RandomNumberGenerator.new()  # (a throw of its own: the systems there were stay as they are)
		chance.seed = hash([number, k, "ring"])
		if r >= 800 and chance.randf() < 0.35:
			bodies[me].ring = chance.randf_range(0.5, 1.0)
		for m: Array in moons:
			_moon("%s %s" % [bodies[me].name, "I" if m == moons[0] else "II"], &"moon" if m[0] else &"asteroid", m[1], me, m[2], rng.randf() * 360.0, rng.randf_range(-2.0, 2.0))
		if bodies.size() < MOST - 1 and rng.randf() < 0.35:
			_rock("Rock %d" % bodies.size(), [40, 75, 150][rng.randi_range(0, 2)], at, turn + (60.0 if rng.randf() < 0.5 else -60.0), rng.randf_range(-2.0, 2.0), rng.randf_range(9.0, 19.0), 40.0)
		turn += rng.randf_range(-42.0, -14.0)
		at += out


func _add(nm: String, kind: StringName, radius: int, parent: int, orbit: float, phase_deg: float, period_min: float, lean_deg: float, day_min: float, tilt_deg: float) -> int:
	var tilt := deg_to_rad(tilt_deg)
	var way := phase_deg * 0.7
	bodies.append({"name": nm, "kind": kind, "radius": float(radius), "recipe": {}, "ring": 0.0, "parent": parent, "orbit": orbit, "phase": deg_to_rad(phase_deg), "period": period_min * 60.0,
			"lean": deg_to_rad(lean_deg), "day": day_min * 60.0, "axis": Vector3(sin(tilt) * cos(way), cos(tilt), sin(tilt) * sin(way))})
	return bodies.size() - 1


## Which body a place of PlanetBodies is; -1: none.
func find(kind: int, radius: float, recipe: Dictionary) -> int:
	for i in bodies.size():
		var b := bodies[i]
		if b.recipe == recipe and is_equal_approx(b.radius, radius) and (not recipe.is_empty() or PlanetBodies.index_of(b.kind) == kind):
			return i
	return -1


## A place that is not of this system (the player came by the menu) is given an orbit outside the others.
func seat(kind: int, radius: float, recipe: Dictionary) -> int:
	var i := find(kind, radius, recipe)
	if i >= 0:
		return i
	var free := 0.0
	var turn := 0.0
	for b in bodies:
		if b.parent < 0 and b.orbit >= free:
			free = b.orbit
			turn = rad_to_deg(b.phase)
	i = _planet(PlanetBodies.name_of(recipe) if recipe else String(PlanetBodies.KINDS[kind].name), PlanetBodies.KINDS[kind].id, int(radius), free + belt(radius) + 5000.0, turn - 9.0, 0.5, 10.0)
	bodies[i].recipe = recipe
	return i


## Where body `i` is from what it goes round, in space.
func _off(i: int, t: float) -> Vector3:
	var b := bodies[i]
	var a: float = b.phase + TAU * fposmod(t / b.period, 1.0)
	return Vector3(cos(a) * b.orbit, sin(a + b.phase * 3.0) * b.orbit * sin(b.lean), -sin(a) * b.orbit)  # (round the way they turn)


## ... from the sun.
func at(i: int, t: float) -> Vector3:
	var p := Vector3.ZERO
	while i >= 0:
		p += _off(i, t)
		i = bodies[i].parent
	return p


## From body `a` to body `b` (-1: the sun). What both go round is left out: a moon's way is not worked out by the sun's distance.
func between(a: int, b: int, t: float) -> Vector3:
	var over := []
	var i := a
	while i >= 0:
		over.append(i)
		i = bodies[i].parent
	var to := Vector3.ZERO
	i = b
	while i >= 0 and not i in over:
		to += _off(i, t)
		i = bodies[i].parent
	var from := Vector3.ZERO
	var j := a
	while j >= 0 and j != i:
		from += _off(j, t)
		j = bodies[j].parent
	return to - from


## How body `i` is turned: from its own axes (the ones its voxels are on) to space.
func turned(i: int, t: float) -> Basis:
	var b := bodies[i]
	return Basis(b.axis, TAU * fposmod(t / b.day, 1.0))


## The next time a body's shadow falls on body `me` after `from`: {time, by, way (where on it is darkest, its own axes)}; {}: none in
## `within` seconds. Its moons, its planet and that one's other moons are looked at: a planet before the sun is but a dot.
func next_eclipse(me: int, from: float, within := 10.0 * 3600.0) -> Dictionary:
	var by: Array[int] = []
	for i in bodies.size():
		if i != me and bodies[i].radius >= 100.0 and (int(bodies[i].parent) == me or i == int(bodies[me].parent)
				or (int(bodies[me].parent) >= 0 and bodies[i].parent == bodies[me].parent)):
			by.append(i)
	var r: float = bodies[me].radius
	var t := from + 40.0
	while t < from + within and not by.is_empty():
		for i in by:
			if _shade_off(me, i, t) < _shade_wide(me, i):
				# To the middle of it.
				var best := t
				var step := 8.0
				while _shade_off(me, i, best + step) < _shade_off(me, i, best):
					best += step
				for k in range(-8, 9):
					if _shade_off(me, i, best + k) < _shade_off(me, i, best):
						best += k
				var back := turned(me, best).inverse()
				var m := back * between(me, i, best)
				var s := (m - back * between(me, -1, best)).normalized()
				var off := m - s * m.dot(s)
				if off.length() > r * 0.85:  # a shadow wider than all of it
					off = off.normalized() * r * 0.5
				return {"time": best, "by": i, "off": off.length(), "way": (off - s * sqrt(r * r - off.length_squared())).normalized()}
		t += 15.0
	return {}


## How far the middle of body i's shadow goes past body `me`'s, m; INF: it is behind it.
func _shade_off(me: int, i: int, t: float) -> float:
	var m := between(me, i, t)
	var s := (m - between(me, -1, t)).normalized()
	return (m - s * m.dot(s)).length() if m.dot(s) < 0.0 else INF


func _shade_wide(me: int, i: int) -> float:
	return maxf(bodies[me].radius * 0.85, bodies[i].radius * 0.6)
