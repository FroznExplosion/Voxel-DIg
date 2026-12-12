class_name FreeFlyCamera
extends Camera3D

## A free-fly camera for the test scene (Handoff-Phase0.md 4.5), and the player's eyes in the ring
## scene (PlayerController moves it while walking: `move_enabled` off).
## Look: right mouse button held, or click to capture the mouse (Esc frees it). WASD: move, Q/E or
## Ctrl/Space: down/up, Shift: fast, Alt: slow.
## Never captures the mouse in a test window (TestWindow.hands_off) or while a pass drives it.

@export var speed := 8.0          ## m/s
@export var fast_factor := 6.0
@export var slow_factor := 0.2
@export var mouse_sensitivity := 0.0025

const BOOST_RAMP_S := 3.0       ## Shift held: speed * fast_factor rises to Settings fly_max_speed over this

var scripted := false             ## a pass moves the camera; input is ignored
var move_enabled := true          ## false: something else (the walking player) moves it; look stays
var _yaw := 0.0
var _pitch := 0.0
var _looking := false
var _captured := false
var _boost := 0.0                 ## seconds Shift has been held


func _ready() -> void:
	_sync_angles()


## Point at a world position (also used by bench shots).
func look_from(pos: Vector3, target: Vector3) -> void:
	global_position = pos
	look_at(target, Vector3.UP)
	_sync_angles()


## The mouse is captured (click to capture, Esc to free): its buttons are free for tools.
func is_captured() -> bool:
	return _captured


## Capture or free the mouse (the options menu). Never captures in a test window.
func set_captured(on: bool) -> void:
	_looking = false
	_captured = on and not TestWindow.hands_off
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _captured else Input.MOUSE_MODE_VISIBLE


func _sync_angles() -> void:
	var e := global_transform.basis.get_euler()
	_pitch = e.x
	_yaw = e.y


func _unhandled_input(event: InputEvent) -> void:
	if scripted:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and not _captured:
		_looking = event.pressed
		if not TestWindow.hands_off:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _looking else Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed and not _captured:
		if not TestWindow.hands_off:
			_captured = true
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE and _captured:
		_captured = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseMotion and (_looking or _captured):
		_yaw -= event.relative.x * mouse_sensitivity
		_pitch = clampf(_pitch - event.relative.y * mouse_sensitivity, -1.55, 1.55)
		basis = Basis.from_euler(Vector3(_pitch, _yaw, 0.0))


func _process(delta: float) -> void:
	if scripted or not move_enabled:
		return
	var dir := Vector3.ZERO
	if Input.is_key_pressed(KEY_W):
		dir -= basis.z
	if Input.is_key_pressed(KEY_S):
		dir += basis.z
	if Input.is_key_pressed(KEY_A):
		dir -= basis.x
	if Input.is_key_pressed(KEY_D):
		dir += basis.x
	if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE):
		dir += Vector3.UP
	if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_CTRL):
		dir -= Vector3.UP
	_boost = _boost + delta if Input.is_key_pressed(KEY_SHIFT) else 0.0
	if dir == Vector3.ZERO:
		return
	var s := speed
	if _boost > 0.0:
		# From speed * fast_factor up to the max, exponentially (the same feel at 50 and 500 m/s).
		var lo := speed * fast_factor
		var hi := maxf(lo, float(Settings.get_value(&"fly_max_speed")))
		s = lo * pow(hi / lo, clampf(_boost / BOOST_RAMP_S, 0.0, 1.0))
	if Input.is_key_pressed(KEY_ALT):
		s *= slow_factor
	global_position += dir.normalized() * s * delta
