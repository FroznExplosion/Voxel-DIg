class_name EyeLight
extends Node

## How much sky there is where the camera is, for what the sky pass cannot know: the haze between the eye and a cave's walls
## and what is in the hands (Godot's meshes, which no voxel shades). RAYS rays through the voxels up into the sky, always the
## same ones, one a frame, or all after a jump. In both worlds.

const RAYS := 32
const REACH := 20.0  ## metres: within ring 0. A roof higher than that counts as sky
const ALL := 0.25  ## a share of open rays from which on it is as light as outside (OPEN_ALL, shaders/sky_here.glslinc)
const JUMP := 2.0

var scene: Node  ## the RingScene or PlanetScene
var open := 1.0  ## 0..1
var ms := 0.0  ## of the last frame's rays
var _free := PackedByteArray()
var _next := 0
var _last := Vector3.INF


func _ready() -> void:
	_free.resize(RAYS)
	_free.fill(1)


func _process(_delta: float) -> void:
	if scene.world == null:
		return
	var t0 := Time.get_ticks_usec()
	var at: Vector3 = scene.camera.global_position
	for i in (RAYS if at.distance_to(_last) > JUMP else 1):
		_free[_next] = 1 if scene.world.raycast(at, _way(_next, at), REACH).is_empty() else 0
		_next = (_next + 1) % RAYS
	_last = at
	open = clampf(_free.count(1) / float(RAYS) / ALL, 0.0, 1.0)
	ms = (Time.get_ticks_usec() - t0) / 1000.0
	for r: VoxelRenderer in (scene.renderers if "renderers" in scene else [scene.renderer]):
		r.set_eye_open(open)
	var tool: Node = scene.edit_tool if "edit_tool" in scene else scene.tool
	if tool != null:
		var l: Lantern = scene.lantern
		var least: float = scene.renderer.get_sky_floor() if scene.renderer.get_ambient_shade() == 2 else 1.0
		var c := Color.WHITE * lerpf(least, 1.0, open) + Lantern.TINT * (0.6 * l.burn if l.mode() > 0 else 0.0) + _in_hand()
		tool.bucket_view.set_light(c)
		if "items" in scene:
			scene.items.held.set_light(c)


## Evenly over the upper half, turned by the golden angle.
func _way(i: int, at: Vector3) -> Vector3:
	var up := at.normalized() if "planet" in scene else Vector3.UP
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized()
	var high := (i + 0.5) / RAYS
	return up * high + side.rotated(up, i * 2.39996) * sqrt(1.0 - high * high)


## A torch in a hand lights the hands.
func _in_hand() -> Color:
	if not ("lights" in scene) or scene.items == null or scene.lights.mode() == 0:
		return Color(0, 0, 0, 0)
	var n := 0.0
	for h: Array in scene.items.held.lights():
		n = maxf(n, 0.6 if h[0] == &"torch" else 0.25)
	return Lantern.TINT * n
