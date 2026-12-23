class_name PlayerController
extends Node

## The player (Handoff-Phase2.md priority 1): walks on the voxel terrain through our own Jolt world
## (VoxelPhysics: a CharacterVirtual capsule on per-sector box compounds built from ring 0's 5 cm
## voxels), or flies through everything with no-clip. V toggles. The camera is the player's eyes.
##
## Walking: WASD (camera-relative), Shift run, Space jump. Steps up to 35 cm are walked up (the eye
## follows smoothly), slopes up to 50 degrees; steeper ground slides.
## No-clip: the FreeFlyCamera's own controls. Leaving no-clip inside terrain puts the player on top.
## While the collision around the player is not built yet (spawn, leaving no-clip far away) the
## player waits where it is instead of falling.

signal mode_changed(walking: bool)

const WALK_SPEED := 4.5        ## m/s
const RUN_SPEED := 10.0
const STEP := 1.0 / 60.0       ## the character is stepped at most this long at a time
const COLLISION_BUDGET_MS := 1.0  ## main-thread occupancy snapshots per frame (D6)

var camera: FreeFlyCamera
var physics: VoxelPhysics
var walking := true
## A pass drives the player: these replace the keyboard (and the camera does not look around).
var driven := false
var drive_wish := Vector3.ZERO
var drive_jump := false
var _eye := 1.65
var _eye_y := 0.0              ## the camera's smoothed height (stairs lift it gently)
var _need_unstick := false
var _waiting := false          ## collision around the player not built yet


func setup(cam: FreeFlyCamera, phys: VoxelPhysics) -> void:
	camera = cam
	physics = phys
	_eye = physics.get_player_eye_height()


## Put the player's feet at `feet` (walking) and the eyes above them.
func spawn(feet: Vector3) -> void:
	physics.player_set_position(feet)
	_need_unstick = true
	_eye_y = feet.y + _eye
	walking = true
	camera.move_enabled = false
	camera.global_position = feet + Vector3(0, _eye, 0)


func is_waiting() -> bool:
	return walking and (_waiting or _need_unstick)


func set_walking(on: bool) -> void:
	if on == walking:
		return
	if on:
		spawn(camera.global_position - Vector3(0, _eye, 0))
	else:
		walking = false
		camera.move_enabled = true
	mode_changed.emit(walking)


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo or camera == null or camera.scripted:
		return
	if k.keycode == KEY_V:
		set_walking(not walking)


## Once a frame, before the rings update (they follow the camera this moves).
func tick(delta: float) -> void:
	if camera == null or camera.scripted:
		return
	if not walking:
		# No collision is built while flying: nothing would use it.
		physics.update(camera.global_position, false, COLLISION_BUDGET_MS)
		return
	var feet := physics.get_player_position()
	physics.update(feet, true, COLLISION_BUDGET_MS)
	_waiting = not physics.is_ready_at(feet)
	if _waiting:
		return
	if _need_unstick:
		# Leaving no-clip inside a hill (or spawning in one): up to the first free spot.
		physics.player_unstick(60.0)
		_need_unstick = false
		feet = physics.get_player_position()
		_eye_y = feet.y + _eye
	var wish := drive_wish if driven else _wish_velocity()
	var jump := drive_jump if driven else Input.is_key_pressed(KEY_SPACE)
	var left := minf(delta, 4.0 * STEP)  # a long hitch is not caught up past 4 steps
	while left > 1e-5:
		var dt := minf(left, STEP)
		physics.player_step(dt, wish, jump)
		left -= dt
	feet = physics.get_player_position()
	# The eye follows the feet, except a step up is eased over ~0.1 s instead of popping.
	var target := feet.y + _eye
	if target > _eye_y and target - _eye_y < 0.6 and physics.is_player_on_ground():
		_eye_y = move_toward(_eye_y, target, maxf(3.0, (target - _eye_y) * 15.0) * delta)
	else:
		_eye_y = target
	camera.global_position = Vector3(feet.x, _eye_y, feet.z)


func _wish_velocity() -> Vector3:
	var fwd := -camera.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length_squared() > 1e-6 else Vector3.FORWARD
	var right := Vector3(-fwd.z, 0.0, fwd.x)
	var d := Vector3.ZERO
	if Input.is_key_pressed(KEY_W):
		d += fwd
	if Input.is_key_pressed(KEY_S):
		d -= fwd
	if Input.is_key_pressed(KEY_D):
		d += right
	if Input.is_key_pressed(KEY_A):
		d -= right
	if d == Vector3.ZERO:
		return d
	return d.normalized() * (RUN_SPEED if Input.is_key_pressed(KEY_SHIFT) else WALK_SPEED)
