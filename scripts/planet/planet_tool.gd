class_name PlanetTool
extends Node

## Digging and building on the planet (Docs/PlanetPlan.md step 4): with the mouse captured, the left
## button digs a sphere where the view meets the ground (within REACH), the right button fills one in
## front of it with dirt, held down they repeat. The mouse wheel changes the size. Edits go into the
## rings' log in the face's grid (VoxelRings.edit_sphere maps the centre through it).

const REACH := 10.0
const REPEAT_S := 0.12
const SIZES := [0.15, 0.3, 0.5, 0.8, 1.2]

var scene: PlanetScene
var size_index := 2
var _cooldown := 0.0
var _dirt := 0


func _ready() -> void:
	_dirt = VoxelRings.make_value(Color(0.47, 0.34, 0.23), 2)


func _unhandled_input(event: InputEvent) -> void:
	if not scene.camera.is_captured():
		return
	if event is InputEventMouseButton and event.pressed and Input.is_key_pressed(KEY_CTRL):
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			size_index = mini(size_index + 1, SIZES.size() - 1)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			size_index = maxi(size_index - 1, 0)


func _process(delta: float) -> void:
	_cooldown -= delta
	if _cooldown > 0.0 or scene.world == null or not scene.camera.is_captured():
		return
	var dig := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var build := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if dig or build:
		use(dig)


## One dig (true) or fill (false) where the camera looks. Returns whether it reached the ground.
func use(dig: bool) -> bool:
	var cam := scene.camera
	var o := cam.global_position
	var d := -cam.global_transform.basis.z
	var hit: Dictionary = scene.world.raycast(o, d, REACH)
	if hit.is_empty():
		return false
	var r: float = SIZES[size_index]
	var at: Vector3 = hit.position
	if dig:
		scene.world.edit_sphere(at, r, 0, 0)
	else:
		scene.world.edit_sphere(at - d * (r + 0.05), r, 1, _dirt)
	_cooldown = REPEAT_S
	return true
