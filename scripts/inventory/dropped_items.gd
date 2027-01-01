class_name DroppedItems
extends Node3D
## Items lying on the planet (Docs/Inventory.md), after brickcity's: what a broken chest held, what was thrown out of the
## inventory. Each is a stack and a small model of it, turning; it falls toward the planet's centre onto the voxels (a ray,
## no physics body) and again when they go. Come near one and it goes into the inventory; what does not fit stays.
## Positions are the world's, which no area's grid changes. Gone after LIFETIME. Saved with the planet.

const LIFETIME := 600.0
const PICK_RADIUS := 1.5
const PICK_DELAY := 1.0  ## seconds before it can be picked up: not at once by who threw it
const GRAVITY := 9.8
const MAX_DROPS := 200
const MODEL_M := 0.28
const REST_HEIGHT := 0.16  ## of its middle over the ground
const LOOK_WITHIN := 80.0  ## metres from the camera: those further wait

var items: PlayerItems
var drops: Array = []  ## [{stack, pos, vel, age, node, rest}]
var _next := 0


func spawn(s: ItemStack, pos: Vector3, vel := Vector3.ZERO, age := 0.0) -> void:
	if s == null or s.is_empty():
		return
	while drops.size() >= MAX_DROPS:
		_remove(0)
	var node := Node3D.new()
	var m := ItemIcons._model(ItemCatalog.get_def(s.id))
	m.scale = Vector3.ONE * MODEL_M
	node.add_child(m)
	for part: Node in m.find_children("*", "MeshInstance3D", true, false):
		(part as GeometryInstance3D).visibility_range_end = 60.0
	add_child(node)
	node.global_position = pos
	drops.append({"stack": s, "pos": pos, "vel": vel, "age": age, "node": node, "rest": false})
	NodeShade.put(node, NodeShade.light_at(items.scene, pos))


func clear() -> void:
	while not drops.is_empty():
		_remove(drops.size() - 1)


func _remove(i: int) -> void:
	(drops[i].node as Node).queue_free()
	drops.remove_at(i)


func _physics_process(delta: float) -> void:
	var scene := items.scene
	if drops.is_empty() or scene.world == null or scene.world.is_waiting_for_edits():
		return
	var cam := scene.camera.global_position
	var me := scene.walker.feet + scene.walker.feet.normalized() * 0.6 if scene.walker.active else cam
	# One at rest looked at a frame: is its ground still there, how bright is it.
	_next = (_next + 1) % drops.size()
	var look: Dictionary = drops[_next]
	if look.rest and cam.distance_to(look.pos) < LOOK_WITHIN:
		look.rest = not _ground(look.pos, REST_HEIGHT + 0.12).is_empty()
		NodeShade.put(look.node, NodeShade.light_at(scene, look.pos))
	var changed := false
	for i in range(drops.size() - 1, -1, -1):
		var d: Dictionary = drops[i]
		d.age += delta
		if d.age > LIFETIME:
			_remove(i)
			changed = true
			continue
		if cam.distance_to(d.pos) > LOOK_WITHIN:
			continue
		if not d.rest:
			_fall(d, delta)
		if d.age > PICK_DELAY and not scene.camera.scripted and me.distance_to(d.pos) < PICK_RADIUS:
			var name_: String = ItemCatalog.label(d.stack)
			var had: int = d.stack.count
			var left := items.inv.add_item(d.stack)
			if left == null or left.count < had:
				items.say("+ %s" % name_)
				changed = true
			if left == null:
				_remove(i)
				continue
			d.stack = left
		var up: Vector3 = d.pos.normalized()
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized().rotated(up, d.age * 1.6)
		(d.node as Node3D).global_transform = Transform3D(Basis(side, up, side.cross(up)), d.pos + up * (0.04 * sin(d.age * 2.5)))
	if changed:
		scene.saver.changed()


func _ground(p: Vector3, reach: float) -> Dictionary:
	return items.scene.world.raycast(p, -p.normalized(), reach)


func _fall(d: Dictionary, delta: float) -> void:
	var p: Vector3 = d.pos
	var up := p.normalized()
	d.vel = d.vel * exp(-delta * 1.0) - up * GRAVITY * delta
	var go: Vector3 = d.vel * delta
	# What it would fly into: it drops down there.
	var far := go.length()
	if far > 1e-4 and not items.scene.world.raycast(p, go / far, far + 0.1).is_empty():
		d.vel = up * minf(0.0, d.vel.dot(up))
		go = d.vel * delta
	var hit := _ground(p, REST_HEIGHT + maxf(0.0, -go.dot(up)))
	if not hit.is_empty() and go.dot(up) <= 0.0:
		d.pos = up * ((hit.position as Vector3).length() + 0.025 + REST_HEIGHT)
		d.vel = Vector3.ZERO
		d.rest = true
	else:
		d.pos = p + go


func to_save() -> Array:
	return drops.map(func(d: Dictionary) -> Dictionary: return {"stack": (d.stack as ItemStack).to_dict(), "pos": d.pos, "age": d.age})


func restore(saved: Array) -> void:
	clear()
	for e: Dictionary in saved:
		spawn(Inventory._keep_known(ItemStack.from_dict(e.get("stack"))), e.pos, Vector3.ZERO, float(e.get("age", 0.0)))
