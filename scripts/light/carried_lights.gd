class_name CarriedLights
extends Node
## Torches and flashlights on the planet (Docs/Lamp.md): those in the hands and those put down shine on the voxels
## (VoxelRenderer.set_lights, shaders/voxel_lamp.glsl), by the setting "lamp" as the lantern does. What a light is like is in
## data/items.json ("light": reach and half in metres, strength, colour, cone in degrees: none shines all round).

const SHOWN_WITHIN := 400.0  ## metres: a light put down farther than that lights no ground
const FADE_FROM := 300.0
const MOST := 250  ## the renderer's MAX_LIGHTS less the lantern and some: the nearest
const CLEAR := 0.1  ## metres a light in the hand is kept from a wall
const HELD_KEY := 16000000  ## + 0, 1: the lights in the hands (the renderer keeps a shadow map by each light's number)
const ASKED := 24  ## the nearest, for Godot's own meshes (light_at)
const GLOW_FROM := 40.0  ## metres: from here on a light put down is also drawn as a point of light, as far as GLOW_TO
const GLOW_TO := 3000.0
const GLOWS := 1024

var scene: PlanetScene
var _now: Array = []  ## this frame's: [world position, direction (beam) or ZERO, its table, strength share]
var _placed: Array = []  ## those put down and lit, the nearest first, as PlacedThings.lights; looked at anew every LOOK_EVERY frames
var _look := 0
var _glow: MultiMeshInstance3D

const LOOK_EVERY := 6


static func of(id: StringName) -> Dictionary:
	return ItemCatalog.get_def(id).get("light", {})


func _ready() -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var m := ShaderMaterial.new()
	m.shader = preload("res://scripts/light/glow.gdshader")
	quad.material = m
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = quad
	mm.instance_count = GLOWS
	mm.visible_instance_count = 0
	_glow = MultiMeshInstance3D.new()
	_glow.multimesh = mm
	_glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_glow.custom_aabb = AABB(Vector3.ONE * -1e4, Vector3.ONE * 2e4)
	add_child(_glow)


func mode() -> int:
	return int(Settings.get_value(&"lamp"))


func _process(_delta: float) -> void:
	_now.clear()
	var out := PackedFloat32Array()
	if mode() > 0 and scene.items != null and scene.world != null:
		var held := scene.items.held
		var hands := held.lights()
		for h: Array in hands:  # [item, camera-local place]
			_add(out, h[1] * _room(h[1]), of(h[0]), 1.0, true, (Vector3(0, 0, -9.0) - h[1]).normalized(), HELD_KEY + _now.size())
		_look -= 1
		if _look <= 0 or scene.items.placed.lights_changed:
			_look = LOOK_EVERY
			scene.items.placed.lights_changed = false
			_look_round()
		var eye := scene.camera.global_position
		var left := MOST - hands.size()
		for l: Array in _placed:
			var d := eye.distance_to(l[1])
			if left <= 0 or d >= SHOWN_WITHIN:
				break
			left -= 1
			_add(out, l[1], of(l[0]), clampf((SHOWN_WITHIN - d) / (SHOWN_WITHIN - FADE_FROM), 0.0, 1.0), false, l[2], l[3])
	elif _glow.multimesh.visible_instance_count > 0:
		_glow.multimesh.visible_instance_count = 0
		_look = 0
	for r: VoxelRenderer in scene.renderers:
		r.set_lights(mode(), out)


func _look_round() -> void:
	_placed = scene.items.placed.lights()
	var eye := scene.camera.global_position
	_placed.sort_custom(func(a: Array, b: Array) -> bool: return eye.distance_squared_to(a[1]) < eye.distance_squared_to(b[1]))
	var mm := _glow.multimesh
	var n := 0
	for l: Array in _placed:
		var d := eye.distance_to(l[1])
		if d < GLOW_FROM or d > GLOW_TO:
			continue
		if n >= GLOWS:
			break
		var c := Color.html(str(of(l[0]).colour)).srgb_to_linear()
		# A beam is a point of light only from before it.
		var toward := 1.0 if l[0] == &"torch" else clampf((l[2] as Vector3).dot((eye - l[1]) / d) * 2.0, 0.15, 1.0)
		mm.set_instance_transform(n, Transform3D(Basis(), l[1]))
		mm.set_instance_color(n, Color(c.r * toward, c.g * toward, c.b * toward))
		n += 1
	mm.visible_instance_count = n


## What share of the way out to a light in the hand is free of ground.
func _room(at: Vector3) -> float:
	var cam := scene.camera
	var full := at.length()
	var way := cam.global_basis * at / full
	var hit: Dictionary = scene.world.raycast(cam.global_position, way, full + CLEAR)
	return 1.0 if hit.is_empty() else clampf(((hit.position - cam.global_position).dot(way) - CLEAR) / full, 0.05, 1.0)


func _add(out: PackedFloat32Array, at: Vector3, l: Dictionary, share: float, held: bool, way: Vector3, key: int) -> void:
	var c := Color.html(str(l.colour)).srgb_to_linear()
	var s := float(l.strength) * share
	var cone := deg_to_rad(float(l.get("cone", 0.0)))
	out.append_array([at.x, at.y, at.z, 1.0 if held else 0.0, float(l.reach), float(l.half), c.r * s, c.g * s, c.b * s,
			way.x, way.y, way.z, -1.0 if cone <= 0.0 else cos(cone), 1.0 if cone <= 0.0 else cos(cone * 0.45), key])
	if _now.size() >= ASKED:
		return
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
