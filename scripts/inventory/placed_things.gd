class_name PlacedThings
extends Node3D
## Chests, workbenches, furnaces and backpacks put down on the planet (Docs/Inventory.md), after brickcity's MineChests.
## Each is a node standing upright at a point of the WORLD (no area's grid changes it), not voxels. It falls when its ground
## is dug away, and the walker stands on it and is stopped by it (`hold`). Its slots are borrowed by the inventory screen
## while it is open. Broken, what it held falls out; a backpack falls as itself, with what is in it. A furnace works on by
## the clock of the game (PlayerItems.clock). Saved with the planet.

const SCALE := 0.8  ## metres: a thing's longest side
const LOOK_WITHIN := 100.0
const NEAR_M := 4.0  ## a station this near can be crafted at
const SETTLE_EVERY := 0.25

var items: PlayerItems
var things := {}  ## key -> {item, pos (the middle of its foot), yaw, slots, node, half (its box), vel, rest, furnace}
var lights_changed := false  ## one came, went, or was switched (CarriedLights looks at once)
var _last_key := 0
var _look := 0
var _settle_in := 0.0


static func is_smelter(item: StringName) -> bool:
	return bool(ItemCatalog.get_def(item).get("smelter", false))


static func slot_count(item: StringName) -> int:
	if is_smelter(item):
		return Smelting.SLOTS
	match ItemCatalog.kind(item):
		"backpack":
			return int(ItemCatalog.get_def(item).slots)
		"chest":
			return Inventory.CHEST_SIZE
	return 0


## Put down at `pos` (the middle of its foot), its front toward `front`. Its key, or "" where there is no room.
func place(item: StringName, pos: Vector3, front: Vector3, slots: Array = [], force := false, wall := Vector3.ZERO, rock := 0, on := Transform3D()) -> String:
	var up := pos.normalized() if rock == 0 else on.basis.y
	var z := front - up * front.dot(up)
	z = z.normalized() if z.length() > 1e-3 else up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized()
	var node := Node3D.new()
	var m := ItemIcons._model(ItemCatalog.get_def(item))
	node.add_child(m)
	var box := _box_of(m)
	var high := float(ItemCatalog.get_def(item).height)
	var size := high if high > 0.0 else SCALE
	m.scale = Vector3.ONE * size
	m.position = Vector3(0, -box.position.y * size, 0)
	var half := box.size * size * 0.5
	var t := {"item": item, "pos": pos, "front": z, "slots": slots, "node": node, "half": half, "vel": 0.0, "rest": rock != 0, "wall": wall, "off": false, "rock": rock, "on": on}
	if not force and not _room(t):
		node.free()
		return ""
	if slots.size() < slot_count(item):
		slots.resize(slot_count(item))  # (a backpack's own array: what is in it goes along)
	if is_smelter(item):
		t["furnace"] = Smelting.new_state(items.clock)
	for part: Node in m.find_children("*", "MeshInstance3D", true, false):
		(part as GeometryInstance3D).visibility_range_end = 250.0
	add_child(node)
	_last_key += 1
	var key := str(_last_key)
	things[key] = t
	lights_changed = true
	_stand(t)
	NodeShade.put(node, NodeShade.light_at(items.scene, _middle(t)))
	return key


## On a floating rock (VoxelRocks.raycast's answer): it goes with the rock from here on, and comes back with it.
func place_on_rock(item: StringName, rock: Dictionary, front: Vector3, slots: Array = []) -> String:
	var rocks := items.scene.space.belt.rocks
	var up: Vector3 = rock.normal
	var z := front - up * front.dot(up)
	z = z.normalized() if z.length() > 1e-3 else up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized()
	var on := Transform3D(Basis(up.cross(z), up, z), rock.position)
	var handle := (randi() << 20) ^ Time.get_ticks_usec()
	if not rocks.hold(handle, rock.id, on):
		return ""
	var key := place(item, on.origin, z, slots, false, Vector3.ZERO, handle, on)
	if key == "":
		rocks.let_go(handle)
	return key


## Those on rocks go as their rocks go; one whose ground is gone comes loose: back to who carries things here, or afloat no more.
func _with_rocks() -> void:
	var belt: RockBelt = items.scene.space.belt if items.scene.space != null else null
	if belt == null or belt.rocks == null:
		return
	for key: String in things.keys():
		var t: Dictionary = things[key]
		if t.rock == 0:
			continue
		var on: Variant = belt.rocks.held_at(t.rock)
		(t.node as Node3D).visible = on != null
		if on != null:
			t.on = on
			t.pos = t.on.origin
			_stand(t)
		elif not belt.rocks.is_held(t.rock):
			var all: Array = t.slots.filter(func(s: ItemStack) -> bool: return s != null)
			if ItemCatalog.kind(t.item) == "backpack":
				var bag := ItemStack.make(t.item)
				bag.contents = t.slots
				all = [bag]
			elif not items.inv.creative:
				all.append(ItemStack.make(t.item))
			remove(key)
			for s: ItemStack in all:
				var left := items.inv.add_item(s)
				if left != null:
					items.drops.spawn(left, t.pos, Vector3.ZERO)


static func _box_of(m: Node3D) -> AABB:
	var out := AABB()
	var first := true
	for n: Node in m.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		var b := (mi.get_parent() as Node3D).transform * mi.transform * mi.mesh.get_aabb()
		out = b if first else out.merge(b)
		first = false
	return out


func _frame(t: Dictionary) -> Transform3D:
	if t.rock != 0:
		return t.on
	var up: Vector3 = t.pos.normalized()
	if t.wall != Vector3.ZERO:
		up = (up + t.wall * 0.55).normalized()  # a torch on a wall leans out from it
	var z: Vector3 = (t.front - up * t.front.dot(up)).normalized()
	return Transform3D(Basis(up.cross(z), up, z), t.pos)


func _stand(t: Dictionary) -> void:
	(t.node as Node3D).global_transform = _frame(t)


func _middle(t: Dictionary) -> Vector3:
	return t.pos + (t.pos.normalized() if t.rock == 0 else t.on.basis.y) * t.half.y


func _aabb(t: Dictionary) -> AABB:
	return AABB(Vector3(-t.half.x, 0, -t.half.z), t.half * 2.0)


## Open ground, nothing else there, nobody in it.
func _room(t: Dictionary) -> bool:
	if is_light(t):
		for key: String in things:
			if (things[key].pos as Vector3).distance_to(t.pos) < (0.15 if is_light(things[key]) else things[key].half.x):
				return false
		return true
	var f := _frame(t)
	var up := f.basis.y
	for x: float in [-0.7, 0.0, 0.7]:
		for z: float in [-0.7, 0.0, 0.7]:
			var from: Vector3 = f * Vector3(t.half.x * x, 0.3, t.half.z * z)
			if not items.scene.world.raycast(from, up, maxf(t.half.y * 2.0 - 0.3, 0.05)).is_empty():
				return false
	var reach: float = t.half.length()
	for key: String in things:
		var o: Dictionary = things[key]
		if _middle(o).distance_to(_middle(t)) < (reach + o.half.length()) * 0.72:
			return false
	var w := items.scene.walker
	if w.active:
		var p := f.affine_inverse() * w.feet
		if _aabb(t).grow(PlanetWalker.HALF_WIDTH).has_point(p + Vector3(0, 0.3, 0)):
			return false
	return true


static func is_light(t: Dictionary) -> bool:
	return ItemCatalog.kind(t.item) == "light"


## Every light put down and lit: [item, where it shines from, a beam's direction, its key as a number].
func lights() -> Array:
	var out := []
	for key: String in things:
		var t: Dictionary = things[key]
		if is_light(t) and not t.off:
			var f := _frame(t)
			out.append([t.item, f * (Vector3(0, t.half.y * 1.8, 0) if t.item == &"torch" else Vector3(0, t.half.y + 0.03, -t.half.z - 0.03)) + t.wall * 0.15, -f.basis.z, int(key)])
	return out


## A light put down goes out, or on again. False: it is no light.
func switch_light(key: String) -> bool:
	if not is_light(things[key]):
		return false
	_set_off(things[key], not things[key].off)
	items.scene.saver.changed()
	return true


func _set_off(t: Dictionary, off: bool) -> void:
	t.off = off
	lights_changed = true
	for n: Node in (t.node as Node).find_children("*", "MeshInstance3D", true, false):
		var m := (n as MeshInstance3D).material_override as StandardMaterial3D
		if m != null and m.emission_enabled and not m.has_meta(&"colour"):
			m.emission_energy_multiplier = 0.0 if off else 1.0


## The nearest thing along a ray: {key, dist}, or {}.
func ray(from: Vector3, dir: Vector3, reach: float) -> Dictionary:
	var best := {}
	for key: String in things:
		var t: Dictionary = things[key]
		if from.distance_to(t.pos) > reach + 2.0:
			continue
		var inv_f := _frame(t).affine_inverse()
		var at: Variant = (_aabb(t).grow(0.06) if is_light(t) else _aabb(t)).intersects_ray(inv_f * from, inv_f.basis * dir)
		if at != null:
			var d := (inv_f * from).distance_to(at)
			if d <= reach and (best.is_empty() or d < best.dist):
				best = {"key": key, "dist": d}
	return best


func slots_of(key: String) -> Array:
	return things[key].slots if things.has(key) else []


func item_of(key: String) -> StringName:
	return things[key].item if things.has(key) else &""


func furnace_state(key: String) -> Dictionary:
	return things[key].get("furnace", {}) if things.has(key) else {}


func stations_near(p: Vector3) -> Array:
	var out: Array = []
	for key: String in things:
		var t: Dictionary = things[key]
		if ItemCatalog.kind(t.item) == "station" and not out.has(t.item) and _middle(t).distance_to(p) <= NEAR_M:
			out.append(t.item)
	return out


## Taken away as it is, nothing dropped.
func remove(key: String) -> void:
	(things[key].node as Node).queue_free()
	things.erase(key)
	lights_changed = true
	items.scene.saver.changed()


## It goes; what it held falls out, and itself.
func break_thing(key: String) -> void:
	var t: Dictionary = things[key]
	var all: Array = t.slots.filter(func(s: ItemStack) -> bool: return s != null)
	if ItemCatalog.kind(t.item) == "backpack":
		var bag := ItemStack.make(t.item)
		bag.contents = t.slots
		all = [bag]
	elif not items.inv.creative:
		all.append(ItemStack.make(t.item))
	var f := _frame(t)
	var at := _middle(t)
	if t.rock != 0:
		items.scene.space.belt.rocks.let_go(t.rock)
	remove(key)
	for i in all.size():
		var way := f.basis * Vector3(1, 0, 0).rotated(Vector3.UP, i * 2.4)
		items.drops.spawn(all[i], at, way * 0.9 + f.basis.y * 2.2)


func clear() -> void:
	for key: String in things:
		(things[key].node as Node).queue_free()
	things.clear()
	lights_changed = true


func _process(delta: float) -> void:
	_with_rocks()
	_settle_in -= delta
	if _settle_in <= 0.0:
		_settle_in = SETTLE_EVERY
		settle_furnaces()


func settle_furnaces() -> void:
	for key: String in things:
		var t: Dictionary = things[key]
		if t.has("furnace") and Smelting.settle(t.furnace, t.slots, items.clock):
			items.scene.saver.changed()
			if items.inv.chest_key == key:
				items.inv.changed.emit()


func _physics_process(delta: float) -> void:
	var scene := items.scene
	if things.is_empty() or scene.world == null or scene.world.is_waiting_for_edits():
		return
	var cam := scene.camera.global_position
	_look = (_look + 1) % things.size()
	var t: Dictionary = things[things.keys()[_look]]
	if t.rest and cam.distance_to(t.pos) < LOOK_WITHIN:
		t.rest = t.rock != 0 or _stays(t)
		NodeShade.put(t.node, NodeShade.light_at(scene, _middle(t)))
	for key: String in things:
		t = things[key]
		if t.rest or cam.distance_to(t.pos) > LOOK_WITHIN:
			continue
		if t.wall != Vector3.ZERO and _stays(t):
			t.rest = true
			continue
		t.vel += items.scene.gravity * delta
		var step: float = t.vel * delta
		var down := _under(t, step + 0.05)
		if down >= 0.0:
			step = minf(step, down)
			t.vel = 0.0
			t.rest = true
		t.pos -= t.pos.normalized() * step
		_stand(t)
		scene.saver.changed()


## Is what holds it still there?
func _stays(t: Dictionary) -> bool:
	if t.wall == Vector3.ZERO:
		return _under(t, 0.1) >= 0.0
	if not items.scene.world.raycast(t.pos + t.wall * 0.1, -t.wall, 0.3).is_empty():
		return true
	t.wall = Vector3.ZERO  # its wall is gone: it falls
	return false


## Metres down to the ground under its foot (the nearest of five rays), at most `reach`; -1: none.
func _under(t: Dictionary, reach: float) -> float:
	const ABOVE := 0.3
	var f := _frame(t)
	var best := -1.0
	for c: Vector2 in [Vector2.ZERO, Vector2(0.7, 0.7), Vector2(-0.7, 0.7), Vector2(0.7, -0.7), Vector2(-0.7, -0.7)]:
		var from := f * Vector3(t.half.x * c.x, ABOVE, t.half.z * c.y)
		var hit: Dictionary = items.scene.world.raycast(from, -f.basis.y, ABOVE + reach)
		if not hit.is_empty():
			var d := maxf(0.0, from.distance_to(hit.position) - 0.025 - ABOVE)
			best = d if best < 0.0 else minf(best, d)
	return best


## The walker's move past the things near it: [the move left, does it stand on one].
func hold(feet: Vector3, move: Vector3) -> Array:
	var stands := false
	for key: String in things:
		var t: Dictionary = things[key]
		if feet.distance_squared_to(t.pos) > 9.0 or is_light(t):
			continue
		var f := _frame(t)
		var to := f.affine_inverse()
		var p := to * feet
		var m := to.basis * move
		var hx: float = t.half.x + PlanetWalker.HALF_WIDTH
		var hz: float = t.half.z + PlanetWalker.HALF_WIDTH
		var top: float = t.half.y * 2.0
		var q := p + m
		if absf(q.x) >= hx or absf(q.z) >= hz or q.y >= top or q.y + PlanetWalker.HEIGHT <= 0.0:
			continue
		if p.y >= top - 0.06:
			m.y = top - p.y  # onto it
			stands = true
		elif absf(p.x) >= hx:
			m.x = 0.0
		elif absf(p.z) >= hz:
			m.z = 0.0
		elif p.y + PlanetWalker.HEIGHT <= 0.0:
			m.y = minf(m.y, 0.0)
		elif hx - absf(p.x) < hz - absf(p.z):  # in it: out the short way
			m.x = signf(p.x) * minf(hx - absf(p.x), 0.05)
		else:
			m.z = signf(p.z) * minf(hz - absf(p.z), 0.05)
		move = f.basis * m
	return [move, stands]


func to_save() -> Array:
	var out := []
	for key: String in things:
		var t: Dictionary = things[key]
		var e := {"item": String(t.item), "pos": t.pos, "front": t.front, "slots": Inventory._save_array(t.slots), "rock": t.rock}
		if is_light(t):
			e["wall"] = t.wall
			e["off"] = t.off
		if t.has("furnace"):
			e["furnace"] = t.furnace.duplicate()
		out.append(e)
	return out


func restore(saved: Array) -> void:
	clear()
	for e: Dictionary in saved:
		var item := StringName(str(e.item))
		if not ItemCatalog.has(item):
			continue
		var slots := Inventory._empty(slot_count(item))
		Inventory._load_array(slots, e.slots)
		var key := place(item, e.pos, e.front, slots, true, e.get("wall", Vector3.ZERO), int(e.get("rock", 0)))
		if int(e.get("rock", 0)) != 0:
			(things[key].node as Node3D).visible = false  # (until its rock is there)
		if e.get("off", false):
			_set_off(things[key], true)
		if e.has("furnace") and things[key].has("furnace"):
			things[key].furnace = e.furnace.duplicate()
