class_name PlanetCamera
extends Camera3D

## A free-fly camera around the planet (Docs/PlanetPlan.md): "up" is always away from the planet's
## centre, so the horizon stays level wherever you are, from the ground to orbit. Speed scales with
## the height over the ground (a walk near it, kilometres a second far out).
## Look: right mouse button held, or click to capture the mouse (Esc frees it). WASD: move, Space / E:
## up, C / Q: down, Shift: x5, Alt: x0.2, mouse wheel (captured: with Shift): speed scale.
## Flying has no collision: it passes through the ground (underground the speed goes by the depth).
## Never captures the mouse in a test window (TestWindow.hands_off) or while a pass drives it.

@export var mouse_sensitivity := 0.0025
@export var speed_per_metre := 0.6  ## m/s per metre over the ground
@export var min_speed := 4.0
@export var max_speed := 4000.0

var planet: VoxelPlanet
var scripted := false  ## a pass moves the camera; input is ignored
var move_enabled := true  ## false: something else (the walker) moves it; look stays
var speed_scale := 1.0
var _heading := Vector3.FORWARD  ## level, in the tangent plane at the camera
var _pitch := 0.0
var _looking := false
var _captured := false
var altitude := 0.0  ## metres over the ground under the camera
var speed := 0.0     ## m/s, the last frame's


## Put the camera at `pos` looking at `target`.
func look_from(pos: Vector3, target: Vector3) -> void:
	global_position = pos
	var up := pos.normalized()
	var to := (target - pos).normalized()
	_heading = (to - up * to.dot(up))
	if _heading.length() < 1e-4:
		_heading = up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD)
	_heading = _heading.normalized()
	_pitch = clampf(asin(clampf(to.dot(up), -1.0, 1.0)), -1.5695, 1.5695)  # (straight up or down there is no right and left)
	_apply()


## A view kept (PlanetSaver) and put back.
func get_heading() -> Vector3:
	return _heading


func get_pitch() -> float:
	return _pitch


func set_view(pos: Vector3, heading: Vector3, pitch: float) -> void:
	global_position = pos
	_heading = heading
	_pitch = pitch
	_apply()


func is_captured() -> bool:
	return _captured


func set_captured(on: bool) -> void:
	_looking = false
	_captured = on and not TestWindow.hands_off
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _captured else Input.MOUSE_MODE_VISIBLE


func _unhandled_input(event: InputEvent) -> void:
	if scripted:
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT and not _captured:
			_looking = event.pressed and not TestWindow.hands_off
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed and not _captured:
			set_captured(true)
		elif _captured and not event.shift_pressed:
			pass  # the wheel is the hotbar's (PlayerItems), with Ctrl the dig size's
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			speed_scale = minf(speed_scale * 1.25, 20.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			speed_scale = maxf(speed_scale / 1.25, 0.05)
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE and _captured:
		set_captured(false)
	elif event is InputEventMouseMotion and (_looking or _captured):
		var up := global_position.normalized()
		_heading = _heading.rotated(up, -event.relative.x * mouse_sensitivity).normalized()
		_pitch = clampf(_pitch - event.relative.y * mouse_sensitivity, -1.55, 1.55)
		_apply()


func _process(delta: float) -> void:
	if planet == null:
		return
	var up := global_position.normalized()
	var ground := planet.surface_radius(up)
	altitude = global_position.length() - maxf(ground, planet.get_radius())
	if scripted or not move_enabled:
		speed = 0.0
		_apply()
		return
	var fwd := -global_transform.basis.z
	var right := global_transform.basis.x
	var move := Vector3.ZERO
	if Input.is_key_pressed(KEY_W):
		move += fwd
	if Input.is_key_pressed(KEY_S):
		move -= fwd
	if Input.is_key_pressed(KEY_D):
		move += right
	if Input.is_key_pressed(KEY_A):
		move -= right
	if Input.is_key_pressed(KEY_SPACE) or Input.is_key_pressed(KEY_E):
		move += up
	if Input.is_key_pressed(KEY_C) or Input.is_key_pressed(KEY_Q):
		move -= up
	var v := clampf(absf(altitude) * speed_per_metre, min_speed, max_speed) * speed_scale
	if Input.is_key_pressed(KEY_SHIFT):
		v *= 5.0
	if Input.is_key_pressed(KEY_ALT):
		v *= 0.2
	speed = v if move != Vector3.ZERO else 0.0
	if move != Vector3.ZERO:
		# No collision: flying passes through the ground and the sea (V walks).
		global_position += move.normalized() * v * delta
	_apply()


## The basis from the heading and pitch, with up away from the planet's centre. The heading is kept in
## the tangent plane as the camera moves (it turns with the planet under it).
func _apply() -> void:
	var up := global_position.normalized()
	# Only when it is off: worked out anew every frame, its last digits wandered, and a camera that stood still turned by a
	# hair (pixels on a voxel's edge went from one voxel to the next).
	if absf(_heading.dot(up)) > 1e-6 or absf(_heading.length_squared() - 1.0) > 1e-5:
		_heading = (_heading - up * _heading.dot(up))
		if _heading.length() < 1e-5:
			_heading = up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD)
		_heading = _heading.normalized()
	var fwd := (_heading * cos(_pitch) + up * sin(_pitch)).normalized()
	var right := fwd.cross(up).normalized()
	var cam_up := right.cross(fwd)
	global_transform.basis = Basis(right, cam_up, -fwd)
