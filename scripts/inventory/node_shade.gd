class_name NodeShade
extends RefCounted
## Godot's meshes among the voxels (things put down, things lying about) get no shadow and no dark from them: the sun and the
## sky's light on them are worked out here, by two rays each, and put into their materials' colours.

const LEAST := 0.07
const AMBIENT := 0.3  ## of its colour a side away from the sun shows: the scene has no light of the sky for meshes


## How bright it is at `p` (0..1): is the sun over it, is the sky.
static func light_at(scene: PlanetScene, p: Vector3) -> float:
	var up := p.normalized()
	var sun := PlanetScene.SUN_DIR.normalized()
	var day := clampf(up.dot(sun) * 6.0 + 0.5, 0.0, 1.0)
	var l := LEAST
	if scene.world.raycast(p, (up + sun * 0.3).normalized(), 20.0).is_empty():
		l += 0.43
	if day > 0.0 and scene.world.raycast(p, sun, 40.0).is_empty():
		l += 0.5 * day
	if scene.lantern.lit and scene.lantern.mode() > 0:
		l += 0.6 * clampf(1.0 - p.distance_to(scene.camera.global_position) / 10.0, 0.0, 1.0)
	if scene.lights != null:
		l += scene.lights.light_at(p)
	return minf(l, 1.0)


## `root`'s own materials (ItemIcons makes them anew for each model) at brightness `l`.
static func put(root: Node, l: float) -> void:
	if absf(float(root.get_meta(&"shade", -1.0)) - l) < 0.02:
		return
	root.set_meta(&"shade", l)
	for n: Node in root.find_children("*", "MeshInstance3D", true, false):
		var m := (n as MeshInstance3D).material_override as StandardMaterial3D
		if m == null or (m.emission_enabled and not m.has_meta(&"colour")):
			continue  # it glows by itself
		if not m.has_meta(&"colour"):
			m.set_meta(&"colour", m.albedo_color)
			m.emission_enabled = true
		var c: Color = m.get_meta(&"colour")
		m.albedo_color = Color(c.r * l, c.g * l, c.b * l, c.a)
		m.emission = Color(c.r * l * AMBIENT, c.g * l * AMBIENT, c.b * l * AMBIENT)
		m.metallic_specular = 0.5 * l
