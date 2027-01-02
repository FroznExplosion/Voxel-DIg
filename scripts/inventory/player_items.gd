class_name PlayerItems
extends Node
## The player's things on the planet (Docs/Inventory.md): the inventory, what is in the hands, the hotbars on the screen, the
## inventory screen, what is put down and what lies about, the scanner; and what digs put in and builds take out. PlanetTool
## asks it what the hands hold; PlanetSaver keeps `to_save`.
##
## CREATIVE (a planet starts so): everything to hand, nothing used up, digs give nothing. SURVIVAL: a dig gives what it took,
## by the litre, a build uses it up, tools have a size and a reach. Each mode has its own belongings, which go with the player from
## planet to planet (`carried`); what is put down stays where it is, the same in both. The mode is changed in the options (Esc).

const MESSAGE_S := 4.0

var scene: PlanetScene
var inv := Inventory.new()
var placed := PlacedThings.new()
var drops := DroppedItems.new()
var scanner := OreScanner.new()
var held := HeldView.new()
var hud := HotbarHud.new()
var screen: InventoryScreen
var clock := 0.0  ## seconds this planet was played: the furnaces' time
var shown := false  ## the hotbars in a test's pictures
var _other := {}  ## the other mode's inventory (Inventory.to_dict), {}: never used
var _was_captured := false
var _message := ""
var _message_left := 0.0
var _rest := {}  ## item -> voxels dug that are not a whole litre yet
var _paid := {}  ## material -> [item, litres taken for builds not counted yet]
var _filled := {}  ## material -> voxels those builds filled
var _layer: CanvasLayer


func _ready() -> void:
	for n: Node in [placed, drops, scanner]:
		n.set("items", self)
		add_child(n)
	held.items = self
	scene.camera.add_child(held)
	_layer = CanvasLayer.new()
	_layer.layer = 92
	add_child(_layer)
	_layer.add_child(hud)
	hud.bind(inv)
	inv.changed.connect(_on_changed)
	if inv.hand() == null and inv.backpack.contents.all(func(s: ItemStack) -> bool: return s == null):
		inv.seed_kit()
	_on_changed()
	_make_icons.call_deferred()


func _make_icons() -> void:
	await ItemIcons.build(self)
	if is_inside_tree():
		hud.redraw()


func _on_changed() -> void:
	hud.redraw()
	if scene.saver != null:
		scene.saver.changed()


func say(what: String) -> void:
	_message = what
	_message_left = MESSAGE_S


func _process(delta: float) -> void:
	clock += delta
	_message_left -= delta
	var words := ItemCatalog.label(inv.main_hand())
	if inv.offhand() != null:
		words += "  |  " + ItemCatalog.label(inv.offhand())
	if ItemCatalog.kind(inv.main_hand().id if inv.main_hand() != null else &"") == "scanner":
		words += " (%s)" % scanner.kind_name()
	if _message_left > 0.0:
		words = _message
	if words != hud.caption:
		hud.caption = words
		hud.redraw()
	hud.visible = (shown or not TestWindow.hands_off) and screen == null and not scene.options.visible


# ---------------------------------------------------------------------------
# Modes

func set_creative(on: bool) -> void:
	if on == inv.creative:
		return
	close()
	settle_builds()
	var mine := inv.to_dict()
	_rest.clear()
	inv.creative = on
	if _other.is_empty():
		inv.seed_kit()
	else:
		inv.from_dict(_other)
		inv.creative = on
	_other = mine
	say("Creative: everything to hand" if on else "Survival: dig for what you need")
	inv.changed.emit()


# ---------------------------------------------------------------------------
# Digs and builds

func ball_litres(radius: float) -> float:
	return 4.0 / 3.0 * PI * pow(radius / 0.05, 3.0) / ItemCatalog.VOXELS_PER_LITRE


## What a dig took came in (PlanetScene): material -> voxels.
func add_dug(got: Dictionary) -> void:
	if inv.creative:
		return
	var lost := {}
	for m: int in got:
		var id := ItemCatalog.block_item(m)
		if id == &"":
			continue
		var voxels: int = int(got[m]) + int(_rest.get(id, 0))
		var litres := voxels / ItemCatalog.VOXELS_PER_LITRE
		_rest[id] = voxels % ItemCatalog.VOXELS_PER_LITRE
		var left := _give(id, litres, bool(ItemCatalog.get_def(id).bulk))
		if left > 0:
			lost[id] = left
	if not lost.is_empty():
		var words := PackedStringArray()
		for id: StringName in lost:
			words.append("%s %s" % [ItemCatalog.litres(lost[id]), str(ItemCatalog.get_def(id).name).to_lower()])
		say("No room, left behind: " + ", ".join(words))


## `litres` of `id` into the inventory, stack by stack; `bulk`: up to BULK_STACKS of it carried. What was left over.
func _give(id: StringName, litres: int, bulk := false) -> int:
	var cap := ItemCatalog.max_stack(id)
	var room := litres
	if bulk:
		room = clampi(ItemCatalog.BULK_STACKS * cap - inv.count_carried({"id": id, "tag": ""}), 0, litres)
	var todo := room
	while todo > 0:
		var n := mini(todo, cap)
		var left := inv.add_item(ItemStack.make(id, n))
		if left != null:
			todo -= n - left.count
			break
		todo -= n
	return litres - room + todo


## The biggest ball up to `radius` that what is in hand fills; 0: not even the smallest.
func build_radius(s: ItemStack, radius: float) -> float:
	if inv.creative or ball_litres(radius) <= s.count:
		return radius
	var r := 0.05 * pow(s.count * ItemCatalog.VOXELS_PER_LITRE * 0.75 / PI, 1.0 / 3.0)
	return r if r >= PlanetTool.SIZES[0] else 0.0


## A ball of `radius` is being filled with what is at `a`: paid as a ball, and set right to the voxel once it is counted. The
## ground that was inside it is given back then (`add_filled`): a fill takes its place.
func pay(a: Dictionary, radius: float) -> void:
	if inv.creative:
		return
	var s := inv.get_slot(a)
	var id := s.id
	var n := mini(ceili(ball_litres(radius)), s.count)
	inv.take_n(a, n)
	var m := int(ItemCatalog.get_def(id).material)
	var had: Array = _paid.get(m, [id, 0])
	if had[0] != id:  # another tint of glass: the one before is settled as it stands
		_refund(m)
		had = [id, 0]
	_paid[m] = [id, int(had[1]) + n]


func add_filled(got: Dictionary) -> void:
	if got.is_empty() or inv.creative:
		return
	for m: int in got.made:
		_filled[m] = int(_filled.get(m, 0)) + int(got.made[m])
	add_dug(got.took)


## Nothing is being counted any more (PlanetScene): what builds took too much goes back.
func settle_builds() -> void:
	for m: int in _paid.keys():
		_refund(m)
	_filled.clear()


func _refund(m: int) -> void:
	var p: Array = _paid[m]
	_paid.erase(m)
	var back := int(p[1]) - ceili(float(_filled.get(m, 0)) / ItemCatalog.VOXELS_PER_LITRE)
	_filled.erase(m)
	if back > 0:
		_give(p[0], back)
	elif back < 0:
		inv.take_item(p[0], -back)


# ---------------------------------------------------------------------------
# Using what is in hand (PlanetTool: a press of the right button)

## The slot the right button uses: the main hand's when that has such a use, else the off-hand's. {} for neither.
func use_addr() -> Dictionary:
	var main := inv.main_hand()
	if main != null and ItemCatalog.OFFHAND_KINDS.has(ItemCatalog.kind(main.id)):
		return inv.main_addr()
	return Inventory.addr(&"offhand", inv.active_offhand) if inv.offhand() != null else {}


## The thing looked at within reach of the hand, nearer than the ground at `ground_d`: its key or "".
func thing_looked_at(ground_d: float) -> String:
	var cam := scene.camera
	var t := placed.ray(cam.global_position, -cam.global_basis.z, 6.0)
	return t.key if not t.is_empty() and t.dist < ground_d else ""


func open_thing(key: String) -> void:
	if placed.switch_light(key):
		return
	var item := placed.item_of(key)
	var smelter := PlacedThings.is_smelter(item)
	if PlacedThings.slot_count(item) > 0:
		inv.open_chest(key, placed.slots_of(key), ItemCatalog.get_def(item).name, "furnace" if smelter else "", item)
	open()
	if ItemCatalog.kind(item) == "station" and not smelter:
		screen.open_station(item)


func _put_on_rock(a: Dictionary, s: ItemStack, rock: Dictionary) -> bool:
	if float(rock.distance) > 8.0:
		say("Look at the ground nearby to put it down")
		return false
	if placed.place_on_rock(s.id, rock, scene.camera.global_position - (rock.position as Vector3), s.contents) == "":
		say("No room for it there")
		return false
	if Inventory.is_backpack(s) or not inv.creative:
		inv.take_n(a, 1)
	scene.saver.changed()
	return true


## The thing in slot `a` put down where the camera looks. Returns whether it was.
func put_down(a: Dictionary, hit: Dictionary) -> bool:
	var cam := scene.camera
	var s := inv.get_slot(a)
	if hit.has("rock"):
		return _put_on_rock(a, s, hit.rock)
	var at := Vector3.ZERO
	if not hit.is_empty() and cam.global_position.distance_to(hit.position) < 8.0:
		# The ground under the open voxel before what is looked at: a slope is looked at from the side.
		var open_at: Vector3 = scene.world.grid_to_world(Vector3(hit.before) + Vector3.ONE * 0.5)
		var under: Dictionary = scene.world.raycast(open_at, -open_at.normalized(), 0.8)
		if not under.is_empty():
			at = open_at.normalized() * ((under.position as Vector3).length() + 0.025)
	var wall := Vector3.ZERO
	if s.id == &"torch" and not hit.is_empty() and cam.global_position.distance_to(hit.position) < 8.0:
		var out: Vector3 = (scene.world.grid_to_world(Vector3(hit.before) + Vector3.ONE * 0.5) - hit.position as Vector3).normalized()
		var up := (hit.position as Vector3).normalized()
		# A wall goes on over and under what is looked at: the side of a stone on the ground is none.
		var tall := [-0.15, 0.2].all(func(h: float) -> bool:
			return not scene.world.raycast(hit.position + out * 0.1 + up * h, -out, 0.25).is_empty())
		if absf(out.dot(up)) < 0.5 and tall:
			wall = out
			at = hit.position + out * 0.025
	if at == Vector3.ZERO:
		say("Look at the ground nearby to put it down")
		return false
	var key := placed.place(s.id, at, wall if wall != Vector3.ZERO else cam.global_position - at, s.contents, false, wall)
	if key == "":
		say("No room for it there")
		return false
	if Inventory.is_backpack(s) or not inv.creative:
		inv.take_n(a, 1)  # (a backpack goes as it is, what is in it with it)
	scene.saver.changed()
	return true


# ---------------------------------------------------------------------------
# The screen

func is_open() -> bool:
	return screen != null


func open() -> void:
	if screen != null:
		return
	_was_captured = scene.camera.is_captured()
	scene.camera.set_captured(false)
	scene.camera.scripted = true  # holds the camera, the walking player and the tool
	screen = InventoryScreen.new()
	screen.setup(inv, self)
	_layer.add_child(screen)


func close() -> void:
	if screen != null:
		screen.close_screen()


## The screen's host (InventoryScreen).
func inventory_closed() -> void:
	inv.close_chest()
	screen.queue_free()
	screen = null
	scene.camera.scripted = false
	scene.camera.set_captured(_was_captured)
	_on_changed()


func stations_near() -> Array:
	return placed.stations_near(scene.camera.global_position)


func furnace_state(key: String) -> Dictionary:
	return placed.furnace_state(key)


func drop_from_player(s: ItemStack) -> void:
	var cam := scene.camera
	var way := -cam.global_basis.z
	drops.spawn(s, cam.global_position + way * 0.4 - cam.global_position.normalized() * 0.2, way * 4.0 + cam.global_position.normalized() * 1.0)
	scene.saver.changed()


## The backpack put down that is open is worn; the one worn stands in its place.
func take_backpack(key: String) -> void:
	var t: Dictionary = placed.things[key]
	var bag := ItemStack.make(t.item)
	bag.contents = t.slots
	var mine := inv.backpack
	var pos: Vector3 = t.pos
	var front: Vector3 = t.front
	close()
	placed.remove(key)
	inv.set_slot(Inventory.addr(&"backpack"), bag)
	if mine != null:
		placed.place(mine.id, pos, front, mine.contents, true)
	inv.changed.emit()


func _unhandled_input(event: InputEvent) -> void:
	var cam := scene.camera
	if cam.scripted or screen != null:
		return
	var k := event as InputEventKey
	if k != null and k.pressed and not k.echo:
		if k.keycode in [KEY_TAB, KEY_I] or (k.keycode == KEY_E and scene.walker.active):
			open()
			get_viewport().set_input_as_handled()
			return
		if not cam.is_captured():
			return
		if k.keycode >= KEY_1 and k.keycode <= KEY_9:
			inv.select_slot(k.keycode - KEY_1)
		elif k.keycode == KEY_X:
			if k.shift_pressed:
				inv.toggle_offhand()
			elif not inv.put_away_quick():
				inv.toggle_hotbar()
		elif k.keycode == KEY_Z:
			inv.toggle_offhand_up()
		elif k.keycode == KEY_B:
			inv.toggle_quick()
		elif k.keycode == KEY_G:
			scan()
		elif k.keycode == KEY_Q and scene.walker.active:
			var s := inv.take_from(inv.main_addr(), k.ctrl_pressed)
			if s != null:
				drop_from_player(s)
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and cam.is_captured() and not mb.ctrl_pressed and not mb.shift_pressed:
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			inv.scroll(-1)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			inv.scroll(1)


## A pulse of the best scanner carried (G), whatever is in hand.
func scan() -> bool:
	var best: StringName = &""
	for a: Dictionary in inv.all_addrs():
		var s := inv.get_slot(a)
		if s != null and a.area != &"chest" and ItemCatalog.kind(s.id) == "scanner" \
				and (best == &"" or ItemCatalog.get_def(s.id).range > ItemCatalog.get_def(best).range):
			best = s.id
	if best == &"":
		say("No scanner carried")
		return false
	return scanner.pulse(best)


# ---------------------------------------------------------------------------
# Saving

func to_save() -> Dictionary:
	return {"format": 1, "creative": inv.creative, "bag": inv.to_dict(), "other": _other, "placed": placed.to_save(),
			"drops": drops.to_save(), "clock": clock, "rest": _rest}


func restore(d: Dictionary) -> void:
	if int(d.get("format", 0)) != 1:
		return  # a planet from before there were items: the kit
	clock = float(d.clock)
	_rest = d.get("rest", {})
	_other = d.get("other", {})
	inv.creative = bool(d.creative)
	inv.from_dict(d.bag)
	inv.creative = bool(d.creative)
	placed.restore(d.placed)
	drops.restore(d.drops)


## What goes with the player to another planet: the two modes' belongings, and which mode it is.
func carried() -> Dictionary:
	return {"format": 1, "creative": inv.creative, "bag": inv.to_dict(), "other": _other, "rest": _rest}


func carry(d: Dictionary) -> void:
	if int(d.get("format", 0)) != 1:
		return
	_rest = d.get("rest", {})
	_other = d.get("other", {})
	inv.creative = bool(d.creative)
	inv.from_dict(d.bag)
	inv.creative = bool(d.creative)


## A planet where nothing was put down yet.
func nothing() -> Dictionary:
	var d := carried()
	d.merge({"placed": [], "drops": [], "clock": 0.0})
	return d
