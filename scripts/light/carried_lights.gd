class_name CarriedLights
extends Node
## Torches and flashlights on the planet (Docs/Lamp.md): those in the hands and those put down shine on the voxels
## (VoxelRenderer.set_lights, shaders/voxel_lamp.glsl), by the setting "lamp" as the lantern does. What a light is like is in
## data/items.json ("light": reach and half in metres, strength, colour, cone in degrees: none shines all round).

const SHOWN_WITHIN := 120.0  ## metres: a light put down farther than that is out
const FADE_FROM := 90.0
const MOST := 22  ## the renderer's MAX_LIGHTS less the lantern and one: the nearest
const CLEAR := 0.1  ## metres a light in the hand is kept from a wall

var scene: PlanetScene
var _now: Array = []  ## this frame's: [world position, direction (beam) or ZERO, its table, strength share]


static func of(id: StringName) -> Dictionary:
	return ItemCatalog.get_def(id).get("light", {})


func mode() -> int:
	return int(Settings.get_value(&"lamp"))


func _process(_delta: float) -> void:
	_now.clear()
	var out := PackedFloat32Array()
	if mode() > 0 and scene.items != null and scene.world != null:
		var held := scene.items.held
		for h: Array in held.lights():  # [item, camera-local place]
			_add(out, h[1] * _room(h[1]), of(h[0]), 1.0, true, (Vector3(0, 0, -9.0) - h[1]).normalized())
		var eye := scene.camera.global_position
		var near: Array = []
		for l: Array in scene.items.placed.lights():  # [item, place, direction]
			var d := eye.distance_to(l[1])
			if d < SHOWN_WITHIN:
				near.append([d, l])
		near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		for e: Array in near.slice(0, MOST - held.lights().size()):
			_add(out, e[1][1], of(e[1][0]), clampf((SHOWN_WITHIN - e[0]) / (SHOWN_WITHIN - FADE_FROM), 0.0, 1.0), false, e[1][2])
	for r: VoxelRenderer in scene.renderers:
		r.set_lights(mode(), out)


## What share of the way out to a light in the hand is free of ground.
func _room(at: Vector3) -> float:
	var cam := scene.camera
	var full := at.length()
	var way := cam.global_basis * at / full
	var hit: Dictionary = scene.world.raycast(cam.global_position, way, full + CLEAR)
	return 1.0 if hit.is_empty() else clampf(((hit.position - cam.global_position).dot(way) - CLEAR) / full, 0.05, 1.0)


func _add(out: PackedFloat32Array, at: Vector3, l: Dictionary, share: float, held: bool, way: Vector3) -> void:
	var c := Color.html(str(l.colour)).srgb_to_linear()
	var s := float(l.strength) * share
	var cone := deg_to_rad(float(l.get("cone", 0.0)))
	out.append_array([at.x, at.y, at.z, 1.0 if held else 0.0, float(l.reach), float(l.half), c.r * s, c.g * s, c.b * s,
			way.x, way.y, way.z, -1.0 if cone <= 0.0 else cos(cone), 1.0 if cone <= 0.0 else cos(cone * 0.45)])
	var cam := scene.camera.global_transform
	_now.append([cam * at if held else at, Vector3.ZERO if cone <= 0.0 else (cam.basis * way if held else way), l, share])


## How much of them falls at `p` (0..1), for Godot's own meshes (NodeShade): walls are not asked about.
func light_at(p: Vector3) -> float:
	var sum := 0.0
	for e: Array in _now:
		var to: Vector3 = p - e[0]
		var d := to.length()
		var l: Dictionary = e[2]
		if d >= float(l.reach):
			continue
		var beam := 1.0
		if e[1] != Vector3.ZERO:
			var edge := cos(deg_to_rad(float(l.cone)))
			beam = smoothstep(edge, lerpf(edge, 1.0, 0.7), to.dot(e[1]) / maxf(d, 1e-3))
		sum += float(l.strength) * e[3] * beam / (1.0 + d * d / (float(l.half) * float(l.half))) * (1.0 - pow(d / float(l.reach), 4.0))
	return clampf(sum * 0.45, 0.0, 1.0)
