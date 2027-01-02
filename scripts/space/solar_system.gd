class_name SolarSystem
extends RefCounted
## A sun and what goes round it (Docs/Space.md): which planets, moons and rocks there are, where each is and how it is turned at a
## time. After zylanntest's SolarSystemData and SolarSystemResolver: a number makes the same system every time, orbits
## never cross, a moon is a planet like any other. Number 1 was put together by hand, so that the planets there were before space are in it.

const SUN_RADIUS := 1600.0
const MOST := 15  ## bodies: the sky's (space_bodies.gdshaderinc SPACE_MOST), with one for a place that is not of the system
const DAY_S := 1200.0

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
	var cinder := _add("Cinder", &"ash", 400, -1, 24000.0, 200.0, 360.0, 0.0, 14.0, 4.0)
	var dune := _add("Dune", &"desert", 800, -1, 40000.0, 150.0, 420.0, 0.5, 24.0, 12.0)
	var home := _add("Home", &"home", 2000, -1, 58000.0, 95.0, 480.0, 0.0, 20.0, 9.0)
	_add("Pale", &"moon", 400, home, 9000.0, 20.0, 30.0, 1.0, 30.0, 3.0)
	_add("Long Rock", &"asteroid", 150, -1, 69000.0, 79.0, 510.0, 1.0, 9.0, 30.0)
	_add("Far Rock", &"asteroid", 40, -1, 70500.0, 76.5, 516.0, -1.0, 6.0, 50.0)
	var green := _add("Meadow", &"green", 800, -1, 82000.0, 60.0, 540.0, 0.4, 18.0, 16.0)
	_add("Little Moon", &"moon", 200, green, 3700.0, 140.0, 16.0, 0.6, 22.0, 2.0)
	_add("Pebble", &"asteroid", 75, green, 5600.0, 300.0, 25.0, -3.0, 7.0, 40.0)
	var ice := _add("Frost", &"ice", 800, -1, 104000.0, 38.0, 620.0, 0.3, 26.0, 22.0)
	_add("Shard", &"asteroid", 18, ice, 2300.0, 80.0, 12.0, 4.0, 5.0, 60.0)
	_add("Shade", &"moon", 400, ice, 4600.0, 250.0, 21.0, 0.8, 28.0, 5.0)
	assert(cinder + dune < home)


## Orbits evenly apart, planets at random but each kind once before any comes twice; moons and rocks.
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
	var at := rng.randf_range(20000.0, 26000.0)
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
		var me := _add(PlanetBodies.name_of(own) if own else String(PlanetBodies.KINDS[PlanetBodies.index_of(kind)].name), kind, r, -1, at, turn, 320.0 + 70.0 * k, rng.randf_range(-0.8, 0.8), rng.randf_range(12.0, 30.0), rng.randf_range(0.0, 28.0))
		bodies[me].recipe = own
		var out := r * 3.0 + 900.0  # (outside its belt of rocks: RockBelt)
		var before := 0.0
		for m in rng.randi_range(0, 2):
			if bodies.size() >= MOST - 2:
				break
			var big := r >= 800 and rng.randf() < 0.7
			var mine: int = (200 if r < 2000 else 400) if big else [18, 40, 75][rng.randi_range(0, 2)]
			out += rng.randf_range(700.0, 1700.0) + 1.7 * (before + mine)
			before = mine
			_add("%s %s" % [bodies[me].name, "I" if m == 0 else "II"], &"moon" if big else &"asteroid", mine, me, out, rng.randf() * 360.0,
					rng.randf_range(12.0, 28.0), rng.randf_range(-2.0, 2.0), rng.randf_range(6.0, 30.0), rng.randf_range(0.0, 40.0))
		turn += rng.randf_range(-42.0, -24.0)
		at += rng.randf_range(17000.0, 24000.0)
	while bodies.size() < MOST - 1 and rng.randf() < 0.7:
		_add("Rock %d" % bodies.size(), &"asteroid", [40, 75, 150][rng.randi_range(0, 2)], -1, at + 2000.0 + rng.randf_range(0.0, 9000.0), turn + rng.randf_range(0.0, 90.0), 700.0, rng.randf_range(-2.0, 2.0), 8.0, 40.0)


func _add(nm: String, kind: StringName, radius: int, parent: int, orbit: float, phase_deg: float, period_min: float, lean_deg: float, day_min: float, tilt_deg: float) -> int:
	var tilt := deg_to_rad(tilt_deg)
	var way := phase_deg * 0.7
	bodies.append({"name": nm, "kind": kind, "radius": float(radius), "recipe": {}, "parent": parent, "orbit": orbit, "phase": deg_to_rad(phase_deg), "period": period_min * 60.0,
			"lean": deg_to_rad(lean_deg), "day": day_min * 60.0, "axis": Vector3(sin(tilt) * cos(way), cos(tilt), sin(tilt) * sin(way))})
	return bodies.size() - 1


## Which body a place of PlanetBodies is; -1: none.
func find(kind: int, radius: float, recipe: Dictionary) -> int:
	for i in bodies.size():
		var b := bodies[i]
		if b.recipe == recipe and is_equal_approx(b.radius, radius) and (not recipe.is_empty() or PlanetBodies.index_of(b.kind) == kind):
			return i
	return -1


## A place that is not of this system (the player came by the menu) is given an orbit in it, between the third planet and the fourth.
func seat(kind: int, radius: float, recipe: Dictionary) -> int:
	var i := find(kind, radius, recipe)
	if i >= 0:
		return i
	var free := 0.0
	for b in bodies:
		if b.parent < 0:
			free = maxf(free, b.orbit)
	i = _add(PlanetBodies.name_of(recipe) if recipe else String(PlanetBodies.KINDS[kind].name), PlanetBodies.KINDS[kind].id, int(radius), -1, free + 24000.0, 62.0, 660.0, 0.5, 20.0, 10.0)
	bodies[i].recipe = recipe
	return i


## Where body `i` is from what it goes round, in space.
func _off(i: int, t: float) -> Vector3:
	var b := bodies[i]
	var a: float = b.phase + TAU * fposmod(t / b.period, 1.0)
	return Vector3(cos(a) * b.orbit, sin(a + b.phase * 3.0) * b.orbit * sin(b.lean), sin(a) * b.orbit)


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
