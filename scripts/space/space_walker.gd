class_name SpaceWalker
extends Node
## The player out of fly mode in space (V; Docs/Space.md): afloat with the speed one has. Big floating rocks pull (VoxelRocks.gravity_at: the bigger the
## more, the small ones not at all), and the planet does from near by; on a rock one walks all round it, turned with it, and bumps into every one.
## The suit's small jets push while nothing is under the feet. Close over the planet the PlanetWalker takes over, with the speed one came down with.
## The body is two balls, at the feet and at the head. Places are metres on the planet here, as the camera's.

const EYE := 1.62
const FOOT_R := 0.3
const HEAD_R := 0.22
const WALK := 2.2
const RUN := 3.6
const JUMP := 1.5
const ACCEL := 10.0
const JET := 4.0  ## m/s2
const FASTEST := 14.0  ## by the jets; Shift: JET_FAST
const JET_FAST := 40.0
const FALL_MOST := 60.0
const LAND_M := 400.0  ## over the planet's ground

var scene: PlanetScene
var active := false
var velocity := Vector3.ZERO
var grounded := false
var up := Vector3.UP  ## of the body
var pull := Vector3.ZERO
var rock := -1  ## whose pull is the strongest here
var wish := Vector3.ZERO  ## tests: a direction to walk or push in, while the camera is scripted
var hop := false  ## tests: jump
var touched := 0
var _off := 0.0  ## s since the feet last were on something


func start(v := Vector3.ZERO) -> void:
	active = true
	velocity = v.limit_length(JET_FAST)
	grounded = false
	_off = 1.0
	up = scene.camera.global_basis.y
	var belt := scene.space.belt
	rock = belt.rocks.strongest_at(scene.camera.global_position) if belt != null and belt.rocks != null else -1
	scene.camera.move_enabled = false
	scene.camera.space = true


func stop() -> void:
	active = false
	grounded = false
	scene.camera.move_enabled = true


## The planet's pull at p: whole near it, none where its rocks float.
func planet_pull(p: Vector3) -> Vector3:
	var r := scene.planet.get_radius()
	return -p.normalized() * scene.gravity * (1.0 - smoothstep(0.25 * r + 100.0, 0.45 * r + 200.0, p.length() - r))


## After the rocks have moved (Space.frame).
func frame(delta: float) -> void:
	if not active:
		return
	var cam := scene.camera
	var rocks: VoxelRocks = scene.space.belt.rocks if scene.space.belt != null else null
	var p := cam.global_position
	var look := cam.global_basis
	pull = planet_pull(p)
	rock = -1
	if rocks != null:
		rock = rocks.strongest_at(p)
		if rock >= 0:
			# With it as it turns and drifts.
			var m := rocks.moved(rock)
			p = m * p
			look = m.basis * look
			velocity = m.basis * velocity
			up = m.basis * up
			pull += rocks.gravity_at(p)
	var heavy := pull.length() > 0.08
	up = up.slerp(-pull.normalized(), 1.0 - exp(-5.0 * delta)).normalized() if heavy and up.dot(pull) < 0.999 * pull.length() else look.y
	if heavy:
		# The view rights itself, and looks where it looked.
		var fwd := -look.z
		var right := fwd.cross(up)
		if right.length() > 0.15:
			right = right.normalized()
			look = Basis(Quaternion(look.orthonormalized()).slerp(Quaternion(Basis(right, right.cross(fwd), -fwd).orthonormalized()), 1.0 - exp(-4.0 * delta)))
	_off += delta
	var go := _wish(look)
	var fast: bool = not cam.scripted and Input.is_key_pressed(KEY_SHIFT)
	if grounded:
		var level := go - up * go.dot(up)
		level = level.normalized() * (RUN if fast else WALK) if level.length() > 0.1 else Vector3.ZERO
		var v_up := velocity.dot(up)
		velocity = (velocity - up * v_up).move_toward(level, ACCEL * delta) + up * minf(v_up, 0.0)
		if hop or (not cam.scripted and Input.is_key_pressed(KEY_SPACE)):
			velocity += up * JUMP
			grounded = false
			_off = 1.0
			hop = false
	else:
		if go != Vector3.ZERO:
			velocity += go * JET * (2.5 if fast else 1.0) * delta
			velocity = velocity.limit_length(maxf(JET_FAST if fast else FASTEST, velocity.length() - 6.0 * delta))
		elif not heavy:
			velocity *= exp(-0.25 * delta)  # (the suit brings one to rest among the rocks)
	velocity += pull * delta
	velocity = velocity.limit_length(FALL_MOST)
	var was_on := grounded
	grounded = false
	if rocks != null:
		var steps := clampi(ceili(velocity.length() * delta / 0.1), 1, 12)
		for k in steps:
			p += velocity * delta / steps
			for head: bool in [false, true]:
				var hit: Dictionary = rocks.collide(p if head else p - up * (EYE - FOOT_R), HEAD_R if head else FOOT_R)
				if hit.is_empty():
					continue
				touched += 1
				var n: Vector3 = hit.push
				p += n
				if n.length() < 1e-6:
					continue
				n = n.normalized()
				if not head and n.dot(up) > 0.45:
					# (Ground: it holds one up, and no more. Its 5 cm steps each took some of the speed: half a metre a second was left of two.)
					velocity -= up * minf(velocity.dot(up), 0.0)
					grounded = true
				else:
					velocity -= n * minf(velocity.dot(n), 0.0)
		if was_on and not grounded and _off < 0.3 and heavy:
			# Over the round of the rock: down to it again, not off it.
			var hit: Dictionary = rocks.collide(p - up * (EYE - FOOT_R + 0.25), FOOT_R)
			if not hit.is_empty() and (hit.push as Vector3).dot(up) > 0.0:
				p += (hit.push as Vector3) - up * 0.25
				velocity -= up * velocity.dot(up)
				grounded = true
	else:
		p += velocity * delta
	if grounded:
		_off = 0.0
	elif was_on and _off < 0.12:
		grounded = true
	cam.global_position = p
	cam.global_basis = look.orthonormalized()
	# Close over the planet: its own walker, with this speed.
	var d := p.normalized()
	if p.length() - maxf(scene.planet.surface_radius(d), scene.planet.get_radius()) < LAND_M and rock < 0 and p.length() - scene.planet.get_radius() < scene.planet.get_radius() * 0.3 + 100.0:
		var v := velocity
		active = false
		cam._land()
		scene.fall_from_here(v)


func _wish(look: Basis) -> Vector3:
	if scene.camera.scripted:
		return wish.normalized()
	var go := Vector3.ZERO
	for k: Array in [[KEY_W, -look.z], [KEY_S, look.z], [KEY_D, look.x], [KEY_A, -look.x], [KEY_SPACE, look.y if not grounded else Vector3.ZERO], [KEY_C, -look.y]]:
		if Input.is_key_pressed(k[0]):
			go += k[1]
	return go.normalized()


func text() -> String:
	if grounded:
		return "on a rock, %.2f m/s2 of gravity" % pull.length()
	return "afloat, %.1f m/s%s" % [velocity.length(), ", %.2f m/s2 of gravity" % pull.length() if pull.length() > 0.02 else ""]
