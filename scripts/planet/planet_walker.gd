class_name PlanetWalker
extends Node

## Walking on the planet (Docs/PlanetPlan.md step 4). Gravity pulls toward the centre; the body is a box
## 0.6 m wide and 1.8 m tall moved through ring 0's voxels in the rings' grid (VoxelRings.move_box),
## where "down" is simply -y: each frame's move is worked out in metres in the world, turned into grid
## units through the face's grid (so its cells' 3.6..5.4 cm widths are accounted for), and the box is
## stopped by solid voxels and climbs ledges up to STEP. Where ring 0 is not built yet the same voxels are
## worked out by themselves, so it walks on the true ground while coarser rings are still drawn there. The camera (PlanetCamera, look only) sits at
## eye height. WASD: walk, Shift: run, Space: jump. In water it wades, floats and swims (Space: up, C:
## down), carried by the current and the waves.

const EYE := 1.62
const HALF_WIDTH := 0.3
const HEIGHT := 1.8
const WALK := 4.5
const RUN := 10.0
const JUMP := 5.2
const GRAVITY := 9.8
const STEP := 0.55  ## metres climbed without a jump (5 cm voxel slopes are stairs)
const ACCEL := 14.0  ## m/s^2 toward the wanted speed on the ground
const AIR_ACCEL := 3.0
const BUOYANCY := 1.2  ## of the body's weight when all under: it floats with its eyes over the water
const WATER_DRAG := 3.0  ## 1/s, up and down
const SWIM := 3.0
const SWIM_UP := 2.5

var scene: PlanetScene
var feet := Vector3.ZERO  ## the bottom centre of the body (world metres)
var velocity := Vector3.ZERO  ## world m/s
var grounded := false
var waiting := false  ## the ground here is not known yet (a few frames after a jump): the body waits
var active := false
var swims := true  ## off: water is not there for it (a pass walks the sea floor)
var in_water := 0.0  ## the share of the body under water
## Frames counted (for passes): waiting for the ground, stopped sideways, climbed a ledge.
var frames_waiting := 0
var frames_far := 0  ## walked on ground ring 0 does not hold yet
var frames_blocked := 0
var frames_stepped := 0
var frames_inside := 0  ## in a loose piece with no way out
var scripted_wish := Vector3.ZERO  ## a pass walks: a world direction (made tangent), used while the camera is scripted


func place(at: Vector3) -> void:
	feet = at
	velocity = Vector3.ZERO
	grounded = false
	active = true
	_put_camera()


func _put_camera() -> void:
	scene.camera.global_position = feet + feet.normalized() * EYE


func _physics_process(delta: float) -> void:
	if not active or scene.world == null:
		return
	var cam := scene.camera
	var up := feet.normalized()
	var fwd := -cam.global_transform.basis.z
	fwd = (fwd - up * fwd.dot(up)).normalized()
	var right := fwd.cross(up).normalized()
	var wish := Vector3.ZERO
	if cam.scripted and scripted_wish != Vector3.ZERO:
		wish = (scripted_wish - up * scripted_wish.dot(up)).normalized()
	if not cam.scripted:
		if Input.is_key_pressed(KEY_W):
			wish += fwd
		if Input.is_key_pressed(KEY_S):
			wish -= fwd
		if Input.is_key_pressed(KEY_D):
			wish += right
		if Input.is_key_pressed(KEY_A):
			wish -= right
	var speed := RUN if Input.is_key_pressed(KEY_SHIFT) else WALK
	# Water: the surface over the feet, and which way it runs.
	var over: float = scene.water.water_over(feet, HEIGHT) if swims else NAN
	in_water = 0.0 if is_nan(over) else clampf(over / HEIGHT, 0.0, 1.0)
	speed = lerpf(speed, SWIM, in_water)
	wish = wish.normalized() * speed if wish != Vector3.ZERO else Vector3.ZERO
	if in_water > 0.0:
		wish += scene.water.current_at(feet, HEIGHT) * in_water
	var v_up := velocity.dot(up)
	var v_tan := velocity - up * v_up
	v_tan = v_tan.move_toward(wish, maxf(ACCEL if grounded else AIR_ACCEL, ACCEL * 0.5 * in_water) * delta)
	if grounded and Input.is_key_pressed(KEY_SPACE) and not cam.scripted:
		v_up = JUMP
		grounded = false
	v_up -= GRAVITY * (1.0 - BUOYANCY * in_water) * delta
	if in_water > 0.0:
		v_up *= exp(-WATER_DRAG * in_water * delta)
		if in_water > 0.5 and not cam.scripted:
			if Input.is_key_pressed(KEY_SPACE):
				v_up = maxf(v_up, SWIM_UP)
			elif Input.is_key_pressed(KEY_C):
				v_up = minf(v_up, -SWIM_UP)
	velocity = v_tan + up * v_up
	var held: Array = scene.items.placed.hold(feet, velocity * delta)  # chests and the like
	var move: Vector3 = held[0]

	# The move in the rings' grid: the body's centre and where the move would take it.
	var world := scene.world
	var centre := feet + up * (HEIGHT * 0.5)
	var g0 := world.world_to_grid(centre)
	var g1 := world.world_to_grid(centre + move)
	var w0 := world.grid_to_world(g0)
	var m_a := (world.grid_to_world(g0 + Vector3(1, 0, 0)) - w0).length()
	var m_b := (world.grid_to_world(g0 + Vector3(0, 0, 1)) - w0).length()
	var vs := 0.05
	var half := Vector3(HALF_WIDTH / m_a, HEIGHT * 0.5 / vs, HALF_WIDTH / m_b)
	var r: Dictionary = scene.physics.walk_box(g0, half, g1 - g0, STEP / vs, delta)  # the ground and the loose pieces
	if r.is_empty() or bool(r.unknown):
		# The ground here is not known yet (just arrived; worked out on a worker): hold still.
		waiting = true
		frames_waiting += 1
		velocity = Vector3.ZERO
		_put_camera()
		return
	waiting = false
	frames_far += 1 if r.far else 0
	frames_inside += 1 if r.has("inside") else 0
	var c := world.grid_to_world(r.position)
	var new_up := c.normalized()
	feet = c - new_up * (HEIGHT * 0.5)
	var hit: Vector3i = r.hit
	grounded = bool(r.grounded) or held[1]
	if held[1]:
		velocity -= new_up * velocity.dot(new_up)
	if float(r.stepped) > 0.0:
		frames_stepped += 1
	if hit.y == 1:
		var vu := velocity.dot(new_up)
		velocity -= new_up * vu  # landed, or bumped a ceiling
	if hit.x == 1 or hit.z == 1:
		frames_blocked += 1
		# Stopped sideways: keep only what the box actually did.
		var own := c - world.grid_to_world(r.base)  # not what a piece carried or pushed it
		var done := own - new_up * own.dot(new_up)
		var tangent := velocity - new_up * velocity.dot(new_up)
		if delta > 0.0 and tangent.length() > 0.0:
			velocity = new_up * velocity.dot(new_up) + done / delta
	_put_camera()
