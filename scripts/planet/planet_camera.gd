class_name PlanetCamera
extends Camera3D

## A free-fly camera around the planet (Docs/PlanetPlan.md): "up" is always away from the planet's
## centre, so the horizon stays level wherever you are, from the ground to orbit. Speed scales with
## the height over the ground (a walk near it, kilometres a second far out).
## Look: right mouse button held, or click to capture the mouse (Esc frees it). WASD: move, Space / E:
## up, C / Q: down, Shift: x5, Alt: x0.2, mouse wheel (captured: with Shift): speed scale.
## Flying has no collision: it passes through the ground (underground the speed goes by the depth).
## In SPACE (well away from the planet, `space`) there is no level: the mouse turns the view about its own axes. Coming down it
## rights itself slowly (_roll), so nothing jumps. The speed goes by the nearest ground, whosever it is (`clear`, Space).
## Never captures the mouse in a test window (TestWindow.hands_off) or while a pass drives it.

@export var mouse_sensitivity := 0.0025
@export var speed_per_metre := 0.6  ## m/s per metre over the ground
@export var min_speed := 4.0
@export var max_speed := 30000.0

var planet: VoxelPlanet
var scripted := false  ## a pass moves the camera; input is ignored
var move_enabled := true  ## false: something else (the walker) moves it; look stays
var speed_scale := 1.0
var _heading := Vector3.FORWARD  ## level, in the tangent plane at the camera
var _pitch := 0.0
var _roll := 0.0  ## of the view about its own way, going back to none
var space := false
var clear := INF  ## metres to the nearest ground that is not this planet's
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
	_roll = 0.0
	space = false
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
	_roll = 0.0
	space = false
	_apply()


## A view as it is, tilted or not.
func set_free(pos: Vector3, basis_: Basis) -> void:
	global_position = pos
	global_transform.basis = basis_.orthonormalized()
	space = true
	if not _far():
		_land()


## The place and the view turned about the planet's middle (Space: it turns under a camera that does not).
func carry(by: Basis) -> void:
	global_position = by * global_position
	if space:
		global_transform.basis = (by * global_transform.basis).orthonormalized()
	else:
		_heading = by * _heading


func _far() -> bool:
	var r := planet.get_radius() if planet != null else 2000.0
	return global_position.length() - r > (0.42 if space else 0.55) * r + (100.0 if space else 160.0)


## From space's view to one that is level, but for a roll that goes back.
func _land() -> void:
	var b := global_transform.basis
	var up := global_position.normalized()
	space = false
	_pitch = clampf(asin(clampf((-b.z).dot(up), -1.0, 1.0)), -1.5, 1.5)
	_heading = -b.z - up * (-b.z).dot(up)
	if _heading.length() < 0.07:
		_heading = (b.y if _pitch < 0.0 else -b.y)
		_heading -= up * _heading.dot(up)
	_heading = _heading.normalized()
	_roll = 0.0
	_apply()
	var level := global_transform.basis
	_roll = atan2(b.y.dot(level.x), b.y.dot(level.y))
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
		if space:
			var b := global_transform.basis
			b = b.rotated(b.y, -event.relative.x * mouse_sensitivity)
			global_transform.basis = b.rotated(b.x, -event.relative.y * mouse_sensitivity).orthonormalized()
			return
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
	_roll = move_toward(_roll * exp(-1.3 * delta), 0.0, 0.05 * delta)
	if move_enabled and not scripted and _far() != space:
		if space:
			_land()
		else:
			space = true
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
		move += global_transform.basis.y if space else up
	if Input.is_key_pressed(KEY_C) or Input.is_key_pressed(KEY_Q):
		move -= global_transform.basis.y if space else up
	var v := clampf(minf(absf(altitude), maxf(clear, 0.0)) * speed_per_metre, min_speed, max_speed) * speed_scale
	if Input.is_key_pressed(KEY_SHIFT):
		v *= 5.0
	if Input.is_key_pressed(KEY_ALT):
		v *= 0.2
	speed = v if move != Vector3.ZERO else 0.0
	if move != Vector3.ZERO:
		# No collision: flying passes through the ground and the sea (V walks).
		_go(move.normalized() * v * delta)
	_apply()


## Flown by `by`. The view goes round the planet with the ground as long as it looks at the ground. From the horizon that is seen (from high up it is far
## under what is level) it does so less and less, and OFF_ALL over what is level not at all: a flight there is a straight line, out into space.
const OFF_NONE := 1.0  ## degrees over the horizon that is seen
const OFF_ALL := 8.0  ## ... over what is level


func holds_to_ground() -> float:
	var r := planet.get_radius()
	var dip := rad_to_deg(acos(clampf(r / maxf(global_position.length(), r), 0.0, 1.0)))
	return 1.0 - smoothstep(OFF_NONE - dip, OFF_ALL, rad_to_deg(_pitch))


func _go(by: Vector3) -> void:
	if space:
		global_position += by
		return
	var was := global_position.normalized()
	var fwd := (_heading * cos(_pitch) + was * sin(_pitch)).normalized()
	var free := 1.0 - holds_to_ground()
	global_position += by
	var up := global_position.normalized()
	# (A frame's turn is a few ten-thousandths: by the sine, which floats hold, not the cosine.)
	var over := was.cross(up)
	var to := fwd
	if over.length_squared() > 1e-16:
		to = (fwd.rotated(over.normalized(), asin(minf(over.length(), 1.0)) * (1.0 - free))).normalized()
	var flat := to - up * to.dot(up)
	if flat.length() > 0.02:
		_heading = flat.normalized()
		if free > 0.0:
			_pitch = clampf(asin(clampf(to.dot(up), -1.0, 1.0)), -1.55, 1.55)


## The basis from the heading and pitch, with up away from the planet's centre. The heading is kept in
## the tangent plane as the camera moves (it turns with the planet under it).
func _apply() -> void:
	if space:
		return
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
	global_transform.basis = Basis(right, cam_up, -fwd).rotated(fwd, _roll) if _roll != 0.0 else Basis(right, cam_up, -fwd)
