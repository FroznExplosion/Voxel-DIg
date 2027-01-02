class_name Space
extends Node
## The solar system round the planet the player is at (Docs/Space.md). The planet keeps still and everything else turns about it:
## its voxels, what is built, water and falling pieces never move, and where a player is stays metres on that planet. So the
## sun rises, moons pass, a planet before the sun darkens the ground; and seen from space the planet has moved and turned. The
## player's place in space is the planet's place and the player's own on it (place_in_space).
##
## Near the ground the view turns with the planet; further out less and less (TURNS_*), and in space it keeps still among the stars.
## Once another body is nearer than the one the player is at, the player is at that one from then on: its ground was made
## ready on other threads on the way there (_prepare), and the ball seen until then (space_bodies.gdshaderinc) gives way to it.
##
## Tests and runs with flags have a sun that stands still and nothing else in the sky, but with `--space`.

const BALL_EDGE := 256
const RATES := [0.0, 0.5, 1.0, 4.0]
const RATE_NAMES := ["Stands still", "Slow", "Normal: a day is 30 to 45 minutes", "Fast"]
const FILE := "user://universe.cfg"
const NEARER := 0.6  ## so much nearer another body's ground must be before the player is at it
const WITHIN := 5.0  ## and no further off than so many of its radii (and WITHIN_M): flown past, a pebble stays a ball
const WITHIN_M := 500.0
const CLOUDS_S := 3.0  ## the clouds of the planet come to fill in (a ball has none)
const SHADE_EDGE := 1.9  ## space_shade.gdshaderinc
const SHINE := 0.22  ## of the sun's light: the most a moon or planet throws on another's night
const MARGIN_M := 250.0  ## over the ground of a body that is not ready the camera stops

static var number := 1
static var time := 0.0
static var rate := 2  ## of RATES
static var _read := false
static var _new := false  ## no clock was kept: it starts by day where the player is
static var eclipse_next := false  ## the scene starts at the next eclipse (gone to another planet for it)
static var balls := {}  ## PlanetBodies' code -> [six Images of colour, six of shape, highest over radius]: kept while the game runs

var scene: PlanetScene
var on := false
var system: SolarSystem
var here := -1  ## the body the player is at
var sun_seen_here := 1.0  ## of its disc
var shade_here := Vector4.ZERO  ## shader_of
var show_clock := 0.0  ## s this run: auroras and meteors go by it, not by the system's clock
var aurora := 0.0  ## how strong they are now
var aurora_set := -1.0  ## tests
var meteors: Array = []  ## {from, way, age, lasts, bright}
var _next_meteor := 12.0
var glow_here := Vector3.ZERO  ## of the night sky's moons, over the night's own light
var light_here := 1.0  ## of its light: an eclipse's shadow has a wide edge (light_left)
var arrivals := 0
var held_back := 0  ## frames the camera was stopped before a body not ready yet
var ready_ms := 0.0  ## what making the last one ready took
var arrive_ms := 0.0  ## and the frame the player came over to it

var _colour: CubemapArray
var _shape: CubemapArray
var _tops: PackedFloat32Array = []
var _ball_task := -1
var _ball_at := -1
var _ball_order: Array = []
var _ball_done: Array = []
var _next := {}  ## the body being made ready: index, task, planet, renderers, since
var belt: RockBelt
var walker: SpaceWalker  ## afloat, or on a rock
var _belt_label: Label
var _clouds_left := 0.0
var _labels: Array[Label] = []
var _layer: CanvasLayer


static func read(players_own: bool) -> void:
	if _read or not players_own:
		return
	_read = true
	var c := ConfigFile.new()
	if c.load(FILE) == OK:
		number = maxi(1, int(c.get_value("universe", "number", 1)))
		time = float(c.get_value("universe", "time", 0.0))
		rate = clampi(int(c.get_value("universe", "rate", 2)), 0, RATES.size() - 1)
	else:
		_new = true


static func write() -> void:
	var c := ConfigFile.new()
	c.set_value("universe", "number", number)
	c.set_value("universe", "time", time)
	c.set_value("universe", "rate", rate)
	c.save(FILE)


## Before the planet's scene is lit.
func begin() -> void:
	on = PlanetSaver.players_own() or "--space" in OS.get_cmdline_user_args()
	read(PlanetSaver.players_own())
	system = SolarSystem.make(number)
	here = system.seat(PlanetBodies.theme, PlanetBodies.radius, PlanetBodies.recipe)
	if not on:
		return
	var empty: Array[Image] = []
	for k in 6 * SolarSystem.MOST + 6:
		var img := Image.create_empty(BALL_EDGE, BALL_EDGE, true, Image.FORMAT_RGBA8)
		img.fill(Color(0.5, 0.5, 0.5, 0.3))
		img.generate_mipmaps()
		empty.append(img)
	_colour = CubemapArray.new()
	_colour.create_from_images(empty)
	_shape = CubemapArray.new()
	_shape.create_from_images(empty)
	_tops.resize(system.bodies.size())
	_tops.fill(1.0)
	_ball_order = range(system.bodies.size())
	_ball_order.sort_custom(func(a: int, b: int) -> bool: return system.between(here, a, time).length() < system.between(here, b, time).length())
	_layer = CanvasLayer.new()
	_layer.layer = 89
	add_child(_layer)
	for b in system.bodies:
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 13)
		l.add_theme_color_override("font_color", Color(0.85, 0.92, 1.0, 0.8))
		l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.7))
		l.add_theme_constant_override("outline_size", 4)
		l.visible = false
		_layer.add_child(l)
		_labels.append(l)
	_belt_label = _labels[0].duplicate()
	_layer.add_child(_belt_label)
	belt = RockBelt.new()
	belt.name = "Belt"
	belt.space = self
	add_child(belt)
	walker = SpaceWalker.new()
	walker.name = "SpaceWalker"
	walker.scene = scene
	add_child(walker)


func _exit_tree() -> void:
	if _ball_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_ball_task)
		_ball_task = -1
	_forget_next()
	if belt != null:
		belt.let_go()
	if PlanetSaver.players_own():
		write()


## The first time: the clock put to the forenoon at the place the player is over.
func first_morning(p: Vector3) -> void:
	if not on or not _new:
		return
	_new = false
	var up := p.normalized()
	var day: float = system.bodies[here].day
	var best := -2.0
	var t := 0.0
	while t < day:
		var high := up.dot(seen_at(-1, t).normalized())
		if high > best and high < 0.75 and up.dot(seen_at(-1, t + 5.0).normalized()) > high:
			best = high
			time = t
		t += day / 200.0


static func seed_of(b: Dictionary) -> int:
	return int(b.recipe.seed) if b.recipe else PlanetBodies.HOME_SEED


static func make_body(b: Dictionary, map_size: int) -> VoxelPlanet:  # on any thread: that thread works on it from then on
	if b.recipe:
		VoxelPlanet.set_recipe(b.recipe, b.radius)
	else:
		VoxelPlanet.set_body(PlanetBodies.index_of(b.kind), b.radius)
	var p := VoxelPlanet.new()
	p.create(seed_of(b), map_size)
	return p


# ---------------------------------------------------------------------------
# The balls

func _code(i: int) -> String:
	var b := system.bodies[i]
	return "%s %s %s" % [b.kind, b.radius, b.recipe]


func _bake_ball(i: int) -> void:
	var p := make_body(system.bodies[i], 64)
	var raw := p.bake_ball(BALL_EDGE)
	var out := [[], [], p.highest() / float(system.bodies[i].radius)]
	for k in 12:
		var img := Image.create_from_data(BALL_EDGE, BALL_EDGE, false, Image.FORMAT_RGBA8, raw[k])
		img.generate_mipmaps()
		out[k / 6].append(img)
	_ball_done = out


func balls_ready() -> bool:
	return _ball_order.is_empty() and _ball_task < 0


func _balls() -> void:
	if _ball_task >= 0:
		if not WorkerThreadPool.is_task_completed(_ball_task):
			return
		WorkerThreadPool.wait_for_task_completion(_ball_task)
		_ball_task = -1
		balls[_code(_ball_at)] = _ball_done
		_give_ball(_ball_at)
	while not _ball_order.is_empty() and balls.has(_code(_ball_order[0])):
		_give_ball(_ball_order.pop_front())
	if not _ball_order.is_empty():
		_ball_at = _ball_order.pop_front()
		_ball_task = WorkerThreadPool.add_task(_bake_ball.bind(_ball_at), false, "a planet seen from afar")


func _give_ball(i: int) -> void:
	var b: Array = balls[_code(i)]
	for f in 6:
		_colour.update_layer(b[0][f], i * 6 + f)
		_shape.update_layer(b[1][f], i * 6 + f)
	_tops[i] = clampf(float(b[2]) + 0.01, 1.0, 1.7)


# ---------------------------------------------------------------------------
# Where things are

## From the planet here's own axes to space.
func turn() -> Basis:
	return system.turned(here, time)


## Where body `i` (-1: the sun) is, metres from the middle of the planet here, along its axes.
func seen_at(i: int, t := time) -> Vector3:
	return system.turned(here, t).inverse() * system.between(here, i, t)


## Where a place on the planet here is in space, from the sun. (A float's millimetres at a system's width: for a map or a message, not for
## drawing. To others a place is told as the body and metres from it: WorldLink.)
func place_in_space(p: Vector3) -> Vector3:
	return system.at(here, time) + turn() * p


## The share of the sun that is seen from p, past the other bodies (space_bodies.gdshaderinc space_sun_seen).
func sun_seen(p: Vector3, t := time) -> float:
	var to_sun := seen_at(-1, t) - p
	var far := to_sun.length()
	var s := to_sun / far
	var wide := SolarSystem.SUN_RADIUS / far
	var seen := 1.0
	for i in system.bodies.size():
		if i == here:
			continue
		var r: float = system.bodies[i].radius
		var to := seen_at(i, t) - p
		var along := to.dot(s)
		if along <= 0.0 or along >= far:
			continue
		var off := (to - s * along).length()
		var sun_r := along * wide
		if off < r + sun_r:
			seen *= maxf(smoothstep(r - sun_r, r + sun_r, off), 1.0 - minf(r * r / (sun_r * sun_r), 1.0))
	return seen


## The share of the sun's light at p that `shade` (shader_of) leaves: space_shade.gdshaderinc space_shadow.
func light_left(p: Vector3, shade: Vector4) -> float:
	if shade.w <= 0.0:
		return 1.0
	var to_sun := seen_at(-1) - p
	var far := to_sun.length()
	var s := to_sun / far
	var to := Vector3(shade.x, shade.y, shade.z) - p
	var along := to.dot(s)
	if along <= 0.0 or along >= far:
		return 1.0
	var sun_r := along * SolarSystem.SUN_RADIUS / far
	return maxf(smoothstep(shade.w - sun_r, shade.w + sun_r + SHADE_EDGE * shade.w, (to - s * along).length()), 1.0 - minf(shade.w * shade.w / (sun_r * sun_r), 1.0))


## The sun's light that its moons, or its planet and that one's other moons, throw on the side of body `i` they stand over, direction times strength: more by
## far than it would be, or nights with a moon were as dark as those without. The direction is the strongest one's. (One strength for the whole body, as
## seen from afar and as stood on: it grew lighter as one came.) `places`: where each body is (_places).
func _shine(i: int, places: PackedVector3Array) -> Vector3:
	var sun := places[-1]
	var p := places[i]
	var own := int(system.bodies[i].parent)
	var best := Vector3.ZERO
	var most := 0.0
	var all := 0.0
	for j in system.bodies.size():
		var b := system.bodies[j]
		if j == i or not (int(b.parent) == i or j == own or (own >= 0 and int(b.parent) == own)):
			continue
		var m := places[j]
		var to := m - p
		var way := to.normalized()
		var d := to.length() - float(system.bodies[i].radius)
		var r: float = b.radius
		if d < r or d > r * 60.0:
			continue
		var full := 0.5 + 0.5 * (sun - m).normalized().dot(-way)  # its phase
		var x := r * r / (d * d) * (0.25 if b.kind in [&"moon", &"asteroid", &"ash"] else 0.4) * full * full
		all += x
		if x > most:
			most = x
			best = way
	return best * SHINE * all / (all + 0.006)


## Where every body is now, from the middle of the planet here along its axes; the sun last.
func _places() -> PackedVector3Array:
	var out := PackedVector3Array()
	var inv := turn().inverse()
	for i in system.bodies.size():
		out.append(Vector3.ZERO if i == here else inv * system.between(here, i, time))
	out.append(inv * system.between(here, -1, time))
	return out


func next_eclipse() -> Dictionary:
	return system.next_eclipse(here, time)


## The body where an eclipse comes soonest, but this one: {body, time}; {}: none.
func eclipse_elsewhere() -> Dictionary:
	var best := {}
	for i in system.bodies.size():
		if i == here or system.bodies[i].radius < 400.0 or int(system.bodies[i].parent) >= 0:
			continue
		var e := system.next_eclipse(i, time)
		if not e.is_empty() and (best.is_empty() or e.time < best.time):
			best = {"body": i, "time": e.time}
	return best


# ---------------------------------------------------------------------------
# Every frame

func frame(delta: float) -> void:
	if not on:
		return
	_balls()
	var before := system.turned(here, time)
	time += delta * RATES[rate]
	var cam := scene.camera
	var r: float = system.bodies[here].radius
	if not scene.walker.active and not (walker.active and walker.rock >= 0):  # (on a rock: that one carries the player)
		# Out in space the view keeps still among the stars, not over the ground.
		var high := cam.global_position.length() - r
		var loose := smoothstep(0.3 * r + 100.0, 0.55 * r + 200.0, high)
		if loose > 0.0 and RATES[rate] > 0.0:
			var q := Quaternion((system.turned(here, time).inverse() * before).orthonormalized())
			cam.carry(Basis(Quaternion.IDENTITY.slerp(q, loose)))
	_travel()
	if _clouds_left > 0.0:
		_clouds_left = maxf(0.0, _clouds_left - delta)
		for id: StringName in [&"clouds", &"ground_fog"]:
			scene._on_setting(id, Settings.get_value(id))
	_meteors(delta)
	_light()
	belt.frame(delta)
	walker.frame(delta)
	if belt.rocks != null:
		cam.clear = minf(cam.clear, maxf(belt.rocks.clear_of(cam.global_position), 0.0) + 2.0)


## The body whose shadow falls on the planet here or near it: its middle and radius, for the shaders; radius 0: none.
func shader_of(_p: Vector3) -> Vector4:
	var sun := seen_at(-1)
	var s := sun.normalized()
	var best := Vector4.ZERO
	var wide := 0.0
	for i in system.bodies.size():
		if i == here:
			continue
		var m := seen_at(i)
		var along := m.dot(s)
		var r: float = system.bodies[i].radius
		if along <= 0.0 or along >= sun.length():
			continue
		if (m - s * along).length() < system.bodies[here].radius * 1.6 + r and r / along > wide:
			wide = r / along
			best = Vector4(m.x, m.y, m.z, r)
	return best


func _light() -> void:
	var p := scene.camera.global_position
	var n := system.bodies.size()
	var sun := seen_at(-1)
	sun_seen_here = sun_seen(p)
	var shade := shader_of(p)
	shade_here = shade
	light_here = light_left(p, shade)
	scene.set_sun(sun.normalized(), light_here)
	var places := _places()
	var at := PackedVector4Array()
	var turned := PackedVector4Array()
	var air := PackedVector4Array()
	var more := PackedVector4Array()
	var glow := PackedVector4Array()
	var clear := INF
	for i in n:
		if i == here:
			continue
		var b := system.bodies[i]
		var m := places[i]
		clear = minf(clear, m.distance_to(p) - float(b.radius))
		var q := Quaternion((system.turned(i, time).inverse() * turn()).orthonormalized())
		var k := int(b.recipe.air) if b.recipe else PlanetBodies.index_of(b.kind)
		var has: bool = k >= 1 and k <= 4 or b.kind == &"home"
		var c: Color = [Color(0.35, 0.58, 1.0), Color(0.35, 0.58, 1.0), Color(0.5, 0.68, 1.0), Color(0.95, 0.72, 0.46), Color(0.75, 0.55, 0.42)][clampi(k, 0, 4)]
		at.append(Vector4(m.x, m.y, m.z, b.radius))
		var g := _shine(i, places)
		glow.append(Vector4(g.x, g.y, g.z, 0.0))
		turned.append(Vector4(q.x, q.y, q.z, q.w))
		air.append(Vector4(c.r, c.g, c.b, 1.0 if has else 0.0))
		more.append(Vector4(_tops[i], i, 0.07 * pow(2000.0 / float(b.radius), 0.4) if has else 0.0, 1.0 - smoothstep(3.9, 5.5, m.distance_to(p) / float(b.radius))))
	scene.camera.clear = minf(clear, sun.distance_to(p) - SolarSystem.SUN_RADIUS * 1.5)
	var count := at.size()
	at.resize(16)
	turned.resize(16)
	air.resize(16)
	more.resize(16)
	var size_ := get_viewport().get_visible_rect().size
	var misc := Vector4(count, 1.0, deg_to_rad(scene.camera.fov) / maxf(size_.y * 0.67, 1.0), scene.planet.get_radius())
	var sun4 := Vector4(sun.x, sun.y, sun.z, SolarSystem.SUN_RADIUS)
	var m2 := scene.sky_mat
	m2.set_shader_parameter("space_at", at)
	m2.set_shader_parameter("space_turn", turned)
	m2.set_shader_parameter("space_air", air)
	m2.set_shader_parameter("space_more", more)
	m2.set_shader_parameter("space_sun", sun4)
	m2.set_shader_parameter("space_misc", misc)
	m2.set_shader_parameter("space_colour", _colour)
	m2.set_shader_parameter("space_shape", _shape)
	var all := PackedVector4Array()
	all.append_array(at)
	all.append_array(turned)
	all.append_array(air)
	all.append_array(more)
	all.append(sun4)
	all.append(misc)
	var q := Quaternion(turn().orthonormalized())
	all.append(Vector4(q.x, q.y, q.z, q.w))
	m2.set_shader_parameter("space_stars", Vector4(q.x, q.y, q.z, q.w))
	all.append(shade)
	all.append(Vector4(light_here, 0.07 + 0.93 * light_here, 0.0, 0.0))  # (space_shade.gdshaderinc space_soft)
	glow.resize(17)
	var mine := _shine(here, places)
	var night: float = 0.15 * 0.5 * (scene.light_now[1].get_luminance() + scene.light_now[2].get_luminance())
	mine *= (1.0 if scene.body.air else 1.5) / maxf(night, 0.001)  # over the night's own light here
	glow_here = mine
	glow[16] = Vector4(mine.x, mine.y, mine.z, 0.0)
	all.append_array(glow)
	m2.set_shader_parameter("space_glow", glow)
	_show(places, all, m2)
	m2.set_shader_parameter("space_shade", shade)
	for v in scene.renderers:
		v.set_space(all, _colour, _shape)
	_name_them()


## The sky's show (space_sky.gdshaderinc): rings, auroras, meteors. Into the shaders' block after the rest.
func _show(places: PackedVector3Array, all: PackedVector4Array, sky: ShaderMaterial) -> void:
	var rings := PackedVector4Array()
	var back := turn().inverse()
	for i in system.bodies.size():
		var b := system.bodies[i]
		if b.ring > 0.0 and rings.size() < 12:
			var span := SolarSystem.ring_span(b.radius)
			var n: Vector3 = back * (b.axis as Vector3)
			rings.append(Vector4(places[i].x, places[i].y, places[i].z, span.x))
			rings.append(Vector4(n.x, n.y, n.z, span.y))
			rings.append(Vector4(b.radius, float(i) * 7.3 + number, b.ring, 0.0))
	rings.resize(12)
	var me := system.bodies[here]
	var r: float = me.radius
	var axis: Vector3 = (back * (me.axis as Vector3)).normalized()
	var air: bool = scene.body.air
	# A little every night, and now and then a storm from the sun.
	aurora = (0.30 + 0.70 * smoothstep(0.45, 0.9, 0.5 + 0.5 * sin(show_clock * TAU / 420.0 + number))) if air else 0.0
	var pole := Vector4(axis.x, axis.y, axis.z, aurora if aurora_set < 0.0 else aurora_set)
	var curtain := Vector4(0.075 * r + 10.0, 0.21 * r + 30.0, fposmod(show_clock, 3600.0), 0.0)
	var burning := PackedVector4Array()
	for m: Dictionary in meteors:
		var t: float = m.age / m.lasts
		var head: Vector3 = m.from + m.way * m.age
		var tail: Vector3 = head - m.way * minf(m.age, 0.5)
		burning.append(Vector4(head.x, head.y, head.z, m.bright * smoothstep(0.0, 0.15, t) * (1.0 - smoothstep(0.7, 1.0, t))))
		burning.append(Vector4(tail.x, tail.y, tail.z, 0.0))
	burning.resize(8)
	all.append_array(rings)
	all.append(pole)
	all.append(curtain)
	all.append_array(burning)
	sky.set_shader_parameter("space_ring", rings)
	sky.set_shader_parameter("space_pole", pole)
	sky.set_shader_parameter("space_curtain", curtain)
	sky.set_shader_parameter("space_meteor", burning)


## Meteors, over the player: one every half minute or so, and every 20 minutes a shower for two.
func _meteors(delta: float) -> void:
	show_clock += delta
	for m: Dictionary in meteors:
		m.age += delta
	meteors = meteors.filter(func(m: Dictionary) -> bool: return m.age < m.lasts)
	_next_meteor -= delta
	if _next_meteor > 0.0 or not scene.body.air:
		return
	var shower := fposmod(show_clock, 1200.0) > 1080.0
	_next_meteor = randf_range(0.6, 3.0) if shower else randf_range(14.0, 50.0)
	if meteors.size() < 4:
		add_meteor()


func add_meteor() -> void:
	var r: float = system.bodies[here].radius
	var up := scene.camera.global_position.normalized()
	var side := up.cross(Vector3(randf() - 0.5, randf() - 0.5, randf() - 0.5)).normalized()
	var at := (up + side * randf_range(0.05, 0.35)).normalized() * r * randf_range(1.13, 1.2) + up * 20.0
	var way := (up.cross(side) * randf_range(-1.0, 1.0) - side * randf_range(0.1, 1.0) - up * randf_range(0.1, 0.5)).normalized()
	meteors.append({"from": at, "way": way * r * randf_range(0.28, 0.5), "age": 0.0, "lasts": randf_range(0.5, 1.3), "bright": randf_range(0.5, 1.6) * (3.0 if randf() < 0.08 else 1.0)})


## Their names, from space.
func _name_them() -> void:
	var cam := scene.camera
	var show := cam.space and not TestWindow.hands_off and not scene.options.visible
	_name_belt(show)
	for i in _labels.size():
		var l := _labels[i]
		l.visible = false
		if not show or i == here:
			continue
		var m := seen_at(i)
		var far := m.distance_to(cam.global_position)
		if far > 90000.0 or cam.is_position_behind(m) or _hidden_by_here(m):
			continue
		if int(system.bodies[i].parent) >= 0 and far > 12000.0:
			continue  # moons: from near by
		var at := cam.unproject_position(m)
		l.visible = true
		l.text = "%s, %.1f km" % [system.bodies[i].name, far / 1000.0]
		l.position = at + Vector2(10.0 + float(system.bodies[i].radius) / far * 500.0, -9.0)


## The nearest place of the belt of rocks, told from space until the player is in it.
func _name_belt(show: bool) -> void:
	_belt_label.visible = false
	if not show or belt.out == 0.0:
		return
	var m := belt.nearest(scene.camera.global_position)
	var far := m.distance_to(scene.camera.global_position)
	if far < RockBelt.WIDE_M * 2.0 or far > 15000.0 or scene.camera.is_position_behind(m) or _hidden_by_here(m):
		return
	_belt_label.visible = true
	_belt_label.text = "Rock belt, %.1f km" % (far / 1000.0)
	_belt_label.position = scene.camera.unproject_position(m) + Vector2(8.0, -9.0)


func _hidden_by_here(m: Vector3) -> bool:
	var p := scene.camera.global_position
	var d := (m - p).normalized()
	var along := -p.dot(d)
	return along > 0.0 and (p + d * along).length() < scene.planet.get_radius()


## How much of their clouds the planet here has: all, but just after the player has come.
func clouds() -> float:
	return 1.0 - _clouds_left / CLOUDS_S


## What is near, for the scene's text.
func text() -> String:
	if not on:
		return ""
	var near := range(system.bodies.size()).filter(func(i: int) -> bool: return i != here)
	var p := scene.camera.global_position
	var far := {}
	for i: int in near:
		far[i] = seen_at(i).distance_to(p)
	near.sort_custom(func(a: int, b: int) -> bool: return far[a] < far[b])
	var out := PackedStringArray()
	for i: int in near.slice(0, 3):
		out.append("%s %.1f km" % [system.bodies[i].name, far[i] / 1000.0])
	return "\n%s, number %d; near: %s%s" % [system.bodies[here].name, number, ", ".join(out), "" if sun_seen_here > 0.97 else "; the sun is %d%% covered" % roundi(100.0 * (1.0 - sun_seen_here))]


# ---------------------------------------------------------------------------
# From one to another

func _travel() -> void:
	var p := scene.camera.global_position
	var mine := p.length() - float(system.bodies[here].radius)
	var best := -1
	var clear := INF
	for i in system.bodies.size():
		if i == here:
			continue
		var c := seen_at(i).distance_to(p) - float(system.bodies[i].radius)
		if c < clear and c < WITHIN * 2.5 * float(system.bodies[i].radius) + WITHIN_M * 2.5:
			clear = c
			best = i
	if scene.walker.active or best < 0:
		if not _next.is_empty() and (best < 0 or scene.walker.active):
			_poll_next()
			if int(_next.get("task", -1)) < 0:
				_forget_next()
		return
	if clear < mine * 2.5 and mine > 0.5 * float(system.bodies[here].radius) + 100.0:
		_prepare(best)
	elif not _next.is_empty() and clear > mine * 4.0:
		_forget_next()
	_poll_next()
	if clear < mine * NEARER and clear < WITHIN * float(system.bodies[best].radius) + WITHIN_M:
		if int(_next.get("index", -1)) == best and _next.get("ready", false):
			_arrive()
		else:
			# Not ready: no nearer than this.
			var r: float = system.bodies[best].radius
			var m := seen_at(best)
			var least := r * maxf(_tops[best], 1.0) + MARGIN_M + 0.5 * r
			if p.distance_to(m) < least:
				held_back += 1
				scene.camera.global_position = m + (p - m).normalized() * least


func _prepare(i: int) -> void:
	if int(_next.get("index", -1)) == i:
		return
	_forget_next()
	_next = {"index": i, "since": Time.get_ticks_msec(), "got": []}
	var got: Array = _next.got
	var file := _rocks_file(i)
	_next.task = WorkerThreadPool.add_task(func() -> void:
		got.append(make_body(system.bodies[i], PlanetScene.MAP_SIZE))
		belt.read_ahead(file), false, "a planet made ready")


## Where body i's dug rocks are kept.
func _rocks_file(i: int) -> String:
	if scene.saver.path == "" or int(system.bodies[i].parent) >= 0:
		return ""
	var b := system.bodies[i]
	var was := [PlanetBodies.theme, PlanetBodies.radius, PlanetBodies.recipe, PlanetBodies.seed_]
	PlanetBodies.theme = PlanetBodies.index_of(b.kind)
	PlanetBodies.radius = b.radius
	PlanetBodies.recipe = b.recipe
	PlanetBodies.seed_ = seed_of(b)
	var at := PlanetSaver._file_of(PlanetSaver.runs_own(), PlanetSaver.players_own())
	PlanetBodies.theme = was[0]
	PlanetBodies.radius = was[1]
	PlanetBodies.recipe = was[2]
	PlanetBodies.seed_ = was[3]
	return at.get_basename() + "_rocks.dat" if at != "" else ""


func _poll_next() -> void:
	if _next.is_empty() or _next.get("ready", false):
		return
	if int(_next.task) >= 0:
		if not WorkerThreadPool.is_task_completed(_next.task):
			return
		WorkerThreadPool.wait_for_task_completion(_next.task)
		_next.task = -1
		_next.planet = _next.got[0]
		_next.renderers = scene.make_renderers(_next.planet)
		for r: VoxelRenderer in _next.renderers:
			r.prepare()
		return
	if _next.renderers.all(func(r: VoxelRenderer) -> bool: return r.is_prepared()):
		if not _next.has("warmed"):
			# What they keep on the graphics card is made while flying, one a frame, not as the player comes.
			_next.warmed = 0
			scene.also_draw(_next.renderers)
		_next.warmed += 1
		if int(_next.warmed) < 6:
			return
		_next.ready = true
		ready_ms = Time.get_ticks_msec() - float(_next.since)


func _forget_next() -> void:
	if _next.is_empty():
		return
	if int(_next.get("task", -1)) >= 0:
		WorkerThreadPool.wait_for_task_completion(_next.task)
	if _next.has("warmed"):
		scene.also_draw([])
		scene.let_go(_next.renderers, _next.planet)
	_next = {}


## The player is at the next body from here on. Nothing in the view moves: the place and the way it looks are told anew from there.
func _arrive() -> void:
	var t0 := Time.get_ticks_usec()
	var i: int = _next.index
	var cam := scene.camera
	var to := system.turned(i, time).inverse() * turn()
	var p := to * (cam.global_position - seen_at(i))
	var look := (to * cam.global_basis).orthonormalized()
	var left := system.bodies[here]
	here = i
	arrivals += 1
	var n := _next
	_next = {}
	walker.velocity = to * walker.velocity
	walker.up = to * walker.up
	_clouds_left = CLOUDS_S
	scene.arrive(system.bodies[i], n.planet, n.renderers, p, look)
	arrive_ms = (Time.get_ticks_usec() - t0) / 1000.0
	print("[space] %s -> %s: made ready in %.0f ms, came over in %.1f ms %s" % [left.name, system.bodies[i].name, ready_ms, arrive_ms, scene.arrive_steps])
