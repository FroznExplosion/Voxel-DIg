class_name Lantern
extends Node3D

## The light the player carries (Docs/Lamp.md): a lantern in the left hand, a child of the camera, in both worlds. L
## lights it and puts it out. Its light on the voxels is the renderer's (VoxelRenderer.set_lamp, shaders/voxel_lamp.glsl),
## by the setting "lamp": none, light alone, or light and shadows. Here: where it hangs, drawn in from a wall before it
## (inside one it would light nothing), and the lantern itself as a small mesh while it is lit.
## A test drives it by `lit`; its mesh is hidden while a test has the camera, unless `force_visible`.

const REST := Vector3(-0.36, -0.27, -0.62)  ## camera-local: the flame. Off the eye, so that its shadows show
const REACH := 16.0  ## metres; ring 0's voxels are all round that far
const STRENGTH := 2.2  ## at the flame, beside the sun's 1.1 and the sky's 0.4-0.6
const CLEAR := 0.12  ## metres kept from a wall
const TINT := Color(1.0, 0.74, 0.44)  ## as LAMP_TINT (shaders/lamp.glslinc)
const FADE_S := 0.12  ## to light, to go out

var scene: Node  ## the RingScene or PlanetScene (camera, world, renderer or renderers)
var lit := false
var force_visible := false
var burn := 0.0  ## 0..1: how far it is lit
var _out := 1.0  ## how far it is held out, a share of REST
var _body: Node3D


func _ready() -> void:
	name = "Lantern"
	position = REST
	_body = _make_body()
	add_child(_body)
	_body.visible = false


func mode() -> int:
	return int(Settings.get_value(&"lamp"))


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k != null and k.pressed and not k.echo and k.keycode == KEY_L and not scene.camera.scripted:
		lit = not lit


func _process(delta: float) -> void:
	var on := lit and mode() > 0
	burn = move_toward(burn, 1.0 if on else 0.0, delta / FADE_S)
	_body.visible = burn > 0.0 and (force_visible or not scene.camera.scripted)
	if burn > 0.0:
		_hold(delta)
	var renderers: Array = scene.renderers if "renderers" in scene else [scene.renderer]
	for r: VoxelRenderer in renderers:
		r.set_lamp(mode() if burn > 0.0 else 0, position, STRENGTH * burn, REACH)


## Out to its place, or as far as the wall in the way: drawn in at once, held out again slowly.
func _hold(delta: float) -> void:
	var cam: Node3D = scene.camera
	var full := REST.length()
	var way := cam.global_basis * REST / full
	var room := full
	if scene.world != null:
		var hit: Dictionary = scene.world.raycast(cam.global_position, way, full + CLEAR)
		if not hit.is_empty():
			room = clampf((hit.position - cam.global_position).dot(way) - CLEAR, 0.0, full)
	_out = minf(room / full, move_toward(_out, 1.0, delta * 3.0))
	position = REST * _out
	_body.scale = Vector3.ONE * maxf(_out, 0.05)  # as big in the view as ever


## A flame behind glass in an iron frame, 16 cm high, a ring to hold it by. It is its own light: no other falls on it.
func _make_body() -> Node3D:
	var body := Node3D.new()
	var iron := _plain(Color(0.13, 0.11, 0.1))
	_box(body, Vector3(0, -0.07, 0), Vector3(0.09, 0.012, 0.09), iron)
	_box(body, Vector3(0, 0.055, 0), Vector3(0.09, 0.012, 0.09), iron)
	_box(body, Vector3(0, 0.07, 0), Vector3(0.05, 0.02, 0.05), iron)
	for i in 4:
		_box(body, Vector3(0.039 * (1 if i & 1 else -1), -0.008, 0.039 * (1 if i & 2 else -1)), Vector3(0.008, 0.12, 0.008), iron)
	var ring := TorusMesh.new()
	ring.inner_radius = 0.022
	ring.outer_radius = 0.028
	ring.rings = 16
	ring.ring_segments = 6
	_mesh(body, ring, Vector3(0, 0.1, 0), iron).rotation.x = PI / 2
	_box(body, Vector3(0, -0.022, 0), Vector3(0.022, 0.06, 0.022), _plain(Color(3.2, 2.3, 1.1)))
	var glass := _plain(Color(1.0, 0.62, 0.25, 0.3))
	glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_box(body, Vector3(0, -0.008, 0), Vector3(0.07, 0.112, 0.07), glass)
	return body


func _plain(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.disable_fog = true
	m.albedo_color = c
	return m


func _box(to: Node3D, at: Vector3, size: Vector3, m: Material) -> void:
	var b := BoxMesh.new()
	b.size = size
	_mesh(to, b, at, m)


func _mesh(to: Node3D, mesh: Mesh, at: Vector3, m: Material) -> MeshInstance3D:
	var i := MeshInstance3D.new()
	i.mesh = mesh
	i.position = at
	i.material_override = m
	i.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	to.add_child(i)
	return i
