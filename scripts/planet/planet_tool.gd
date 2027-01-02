class_name PlanetTool
extends Node

## Digging and building on the planet (Docs/PlanetPlan.md step 4 and sections 14, 27), with what is in the hands
## (PlayerItems): with the mouse captured, the left button digs a sphere where the view meets the ground (the ray
## follows the planet's curve: VoxelRings.raycast), as big and as far away as the digger held can; with a scanner in hand it
## scans. The right button opens the chest looked at, or uses the item in the main hand, else the off-hand's: fills a sphere
## with it, puts it down, scoops and pours. Digging and building repeat while held, waiting for a big edit to be applied.
## Ctrl + wheel changes the size. Edits go into the scene's list and every ring (PlanetScene.edit_sphere).
## In creative, N: a spring on the ground aimed at, or takes away the one there; F: a ball of water of the dig size (at most
## BALL_MAX) on the ground aimed at.

const REACH := 2000.0
const REPEAT_S := 0.12
const BUCKET_REACH := 6.0
const BALL_MAX := 8.0  ## metres: VoxelWater.pour_ball's biggest
const VOXEL_M3 := 0.05 * 0.05 * 0.05
const DUG_SHOWN_S := 2.5  ## how long what a dig took stays under the crosshair
const ORES := [9, 10, 11, 12]  ## terrain_gen.h GMAT_COAL .. GMAT_GOLD
const BARE_SIZE := 0.3  ## survival without a digger in hand
const BARE_REACH := 5.0
const SIZES := [0.15, 0.3, 0.5, 0.8, 1.2, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 20.0]

var scene: PlanetScene
var size_index := 2
var last_distance := -1.0  ## metres to the last target (-1: none yet, or nothing within REACH)
## Water (VoxelWater units) in the bucket in hand, else in the first one carried.
var bucket_units: int:
	get:
		var b := _bucket()
		return int(b.data.get("units", 0)) if b != null else 0
	set(v):
		var b := _bucket()
		if b != null:
			b.data = {"units": v} if v > 0 else {}
			scene.items.inv.changed.emit()
var bucket_view: BucketView
var last_action := ""
var _water_key := 0  ## B, N or F waiting: water is touched between its ticks only, and not during a switch
var _cooldown := 0.0
var _dig_held := false
var _build_held := false
var _crosshair: Label
var _dug_label: Label
var _dug := {}  ## material -> voxels, of the digs not long ago
var _dug_left := 0.0
var shown := false  ## the crosshair and that text without the mouse captured (pictures)


func _ready() -> void:
	bucket_view = BucketView.new()
	bucket_view.name = "Bucket"
	bucket_view.by_hand = true
	scene.camera.add_child(bucket_view)
	var layer := CanvasLayer.new()
	layer.layer = 90
	add_child(layer)
	_crosshair = Label.new()
	_crosshair.text = "+"
	_crosshair.add_theme_font_size_override("font_size", 20)
	_crosshair.add_theme_color_override("font_outline_color", Color.BLACK)
	_crosshair.add_theme_constant_override("outline_size", 4)
	_crosshair.set_anchors_preset(Control.PRESET_CENTER)
	_crosshair.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_crosshair.grow_vertical = Control.GROW_DIRECTION_BOTH
	_crosshair.visible = false
	layer.add_child(_crosshair)
	_dug_label = Label.new()
	_dug_label.add_theme_font_size_override("font_size", 15)
	_dug_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_dug_label.add_theme_constant_override("outline_size", 4)
	_dug_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_dug_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_dug_label.offset_top = 28.0
	_dug_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_dug_label.visible = false
	layer.add_child(_dug_label)


## What a dig took came in (PlanetScene): shown under the crosshair, ore first, added up while digging goes on.
func dug(got: Dictionary) -> void:
	for m: int in got:
		_dug[m] = int(_dug.get(m, 0)) + int(got[m])
	_dug_left = DUG_SHOWN_S
	_dug_label.text = "\n".join(volumes(_dug, "+"))
	_dug_label.modulate = Color(1.0, 0.9, 0.5) if ORES.any(func(m: int) -> bool: return _dug.has(m)) else Color.WHITE


## "0.52 m³ rock" a material, ore first, then the most of it.
static func volumes(of: Dictionary, sign_ := "") -> PackedStringArray:
	var ids := of.keys()
	ids.sort_custom(func(a: int, b: int) -> bool:
		if (a in ORES) != (b in ORES):
			return a in ORES
		return of[a] > of[b])
	var out := PackedStringArray()
	for m: int in ids:
		var m3: float = of[m] * VOXEL_M3
		var amount := "%.0f L" % maxf(1.0, m3 * 1000.0) if m3 < 0.1 else ("%.2f m³" % m3 if m3 < 100.0 else "%.0f m³" % m3)
		var called := VoxelRings.material_name(m)
		out.append("%s%s %s" % [sign_, amount, called if called != "" else "material %d" % m])
	return out


func _bucket() -> ItemStack:
	var inv := scene.items.inv
	for s: ItemStack in [inv.main_hand(), inv.offhand()]:
		if s != null and ItemCatalog.kind(s.id) == "bucket":
			return s
	for a: Dictionary in inv.all_addrs():
		var s := inv.get_slot(a)
		if a.area != &"chest" and s != null and ItemCatalog.kind(s.id) == "bucket":
			return s
	return null


## The digger in hand; creative without one: the biggest; survival: bare hands. [biggest radius, reach, seconds between two].
func digger() -> Array:
	var s := scene.items.inv.main_hand()
	var d := ItemCatalog.get_def(s.id) if s != null else {}
	if d.get("kind", "") == "digger":
		return [d.size, d.reach, d.repeat]
	return [SIZES[-1], REACH, REPEAT_S] if scene.items.inv.creative else [BARE_SIZE, BARE_REACH, 0.35]


func radius() -> float:
	return minf(SIZES[size_index], digger()[0])


func _unhandled_input(event: InputEvent) -> void:
	if not scene.camera.is_captured():
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_N, KEY_F] and scene.items.inv.creative:
		_water_key = event.keycode
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_press_left()
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			_press_right()
	if event is InputEventMouseButton and event.pressed and event.ctrl_pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			while size_index < SIZES.size() - 1:  # (from past what this digger can: to its biggest)
				size_index += 1
				if SIZES[size_index] <= digger()[0]:
					break
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			while size_index > 0:
				size_index -= 1
				if SIZES[size_index] < digger()[0]:
					break


## A press of the left button that is not a dig: a scan, or the chest looked at broken. Digging is `_process`'s.
func _press_left() -> void:
	_dig_held = false
	var items := scene.items
	var main := items.inv.main_hand()
	items.held.swing()
	if main != null and ItemCatalog.kind(main.id) == "scanner":
		items.scanner.pulse(main.id)
		return
	var key := items.thing_looked_at(_ground_d())
	if key != "":
		items.placed.break_thing(key)
		return
	_dig_held = true


## A press of the right button: what is looked at opened, or the item in hand used. Building is `_process`'s.
func _press_right() -> void:
	_build_held = false
	var items := scene.items
	var key := items.thing_looked_at(_ground_d())
	if key != "":
		items.open_thing(key)
		return
	var main := items.inv.main_hand()
	if main != null and ItemCatalog.kind(main.id) == "scanner":
		items.scanner.next_kind()
		return
	var a := items.use_addr()
	var s := items.inv.get_slot(a) if not a.is_empty() else null
	if s == null:
		return
	items.held.swing()
	match ItemCatalog.kind(s.id):
		"block":
			_build_held = true
		"chest", "station", "backpack", "light":
			items.put_down(a, _aim(REACH))
		"bucket":
			_water_key = KEY_B
		"fluid":
			_water_key = KEY_N if s.id == &"spring" else KEY_F


func _aim(reach: float) -> Dictionary:
	var cam := scene.camera
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_basis.z, reach)
	var belt: RockBelt = scene.space.belt
	if belt != null and belt.rocks != null:
		var rock: Dictionary = belt.rocks.raycast(cam.global_position, -cam.global_basis.z, minf(reach, 60.0))
		if not rock.is_empty() and (hit.is_empty() or float(rock.distance) < cam.global_position.distance_to(hit.position)):
			return {"position": rock.position, "rock": rock}
	return hit


func _ground_d() -> float:
	var hit := _aim(8.0)
	return scene.camera.global_position.distance_to(hit.position) if not hit.is_empty() else INF


func _process(delta: float) -> void:
	_crosshair.visible = scene.camera.is_captured() or shown
	_dug_left -= delta
	_dug_label.visible = _crosshair.visible and _dug_left > 0.0
	if _dug_left <= 0.0 and not _dug.is_empty():
		_dug.clear()
	var main := scene.items.inv.main_hand()
	bucket_view.held = main != null and ItemCatalog.kind(main.id) == "bucket"
	bucket_view.fill = float(bucket_units) / float(maxi(1, scene.water.get_bucket_units()))
	if _water_key != 0 and water_ready():
		if _water_key == KEY_B:
			use_bucket()
		elif _water_key == KEY_F:
			use_ball()
		else:
			use_spring()
		scene.items.say(last_action)
		scene.saver.changed()
		_water_key = 0
	_cooldown -= delta
	if _cooldown > 0.0 or scene.world == null or not scene.camera.is_captured():
		return
	_dig_held = _dig_held and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	_build_held = _build_held and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	var dig := _dig_held
	var build := _build_held
	# Held: the next one waits until the last big one is applied (no backlog grows).
	if (dig or build) and int(scene.world.get_frame_stats().get("edits_queued", 0)) == 0:
		use(dig)
		scene.items.held.swing()


## One dig (true) or fill (false) where the camera looks. Returns whether it was done: false with
## nothing within reach, nothing to fill with, or when a fill would bury the walker.
func use(dig: bool) -> bool:
	var with := digger()
	_cooldown = with[2]
	var cam := scene.camera
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_transform.basis.z, with[1])
	last_distance = -1.0
	# A floating rock before any ground.
	var belt: RockBelt = scene.space.belt
	if belt != null and belt.rocks != null:
		var rock: Dictionary = belt.rocks.raycast(cam.global_position, -cam.global_transform.basis.z, with[1])
		if not rock.is_empty() and (hit.is_empty() or float(rock.distance) < cam.global_position.distance_to(hit.position)):
			last_distance = rock.distance
			if dig:
				return belt.rocks.dig(rock.position, radius())
			return _build_on(rock)
	if hit.is_empty():
		return false
	var at: Vector3 = hit.position
	last_distance = cam.global_position.distance_to(at)
	if dig:
		scene.link.edit(at, radius(), 0, 0)
		return true
	# Around the open voxel in front of the surface, as the flat world's tool.
	at = scene.world.grid_to_world(Vector3(hit.before) + Vector3.ONE * 0.5)
	var items := scene.items
	var a := items.use_addr()
	var s := items.inv.get_slot(a) if not a.is_empty() else null
	if s == null or ItemCatalog.kind(s.id) != "block":
		return false
	var r := items.build_radius(s, radius())
	if r <= 0.0:
		items.say("Not enough %s left" % str(ItemCatalog.get_def(s.id).name).to_lower())
		return false
	if _buries_walker(at):
		return false
	var value := ItemCatalog.value_of(s.id)
	items.pay(a, r)
	scene.link.edit(at, r, 1, value)
	return true


## A ball of what is in the hand put to a floating rock.
func _build_on(rock: Dictionary) -> bool:
	var items := scene.items
	var a := items.use_addr()
	var s := items.inv.get_slot(a) if not a.is_empty() else null
	if s == null or ItemCatalog.kind(s.id) != "block":
		return false
	var r := items.build_radius(s, minf(radius(), 4.0))
	if r <= 0.0:
		items.say("Not enough %s left" % str(ItemCatalog.get_def(s.id).name).to_lower())
		return false
	var at: Vector3 = rock.position + (rock.normal as Vector3) * 0.03
	var sw := scene.space.walker
	if sw.active and Geometry3D.get_closest_point_to_segment(at, scene.camera.global_position, scene.camera.global_position - sw.up * SpaceWalker.EYE).distance_to(at) < r + SpaceWalker.FOOT_R + 0.05:
		return false
	if not scene.space.belt.rocks.fill(at, r, ItemCatalog.value_of(s.id)):
		return false
	items.pay(a, r)
	return true


func water_ready() -> bool:
	return not scene.water.is_busy() and not scene.water.get_paused()


## The bucket. Only while water_ready().
func use_bucket() -> void:
	if _bucket() == null:
		return
	var water := scene.water
	var cam := scene.camera
	var dir := -cam.global_basis.z
	var hit: Dictionary = scene.world.raycast(cam.global_position, dir, REACH)
	var ground_d := cam.global_position.distance_to(hit.position) if not hit.is_empty() else INF
	if bucket_units == 0:
		var w: Dictionary = water.raycast(cam.global_position, dir, minf(BUCKET_REACH, ground_d + 0.1))
		if w.is_empty():
			last_action = "the bucket is empty: aim at water within %.0f m" % BUCKET_REACH
			bucket_view.shown()
			return
		bucket_units = maxi(0, water.scoop(w.column, w.bottom, water.get_bucket_units()))
		last_action = "scooped %.2f m³" % (bucket_units * water.get_unit_m3())
		bucket_view.scoop()
	elif (cam.space or _aim(REACH).has("rock") or scene.space.walker != null and scene.space.walker.active) and ground_d > 60.0:
		var m3 := bucket_units * water.get_unit_m3()
		if _freeze(clampf(pow(m3 / 4.19, 1.0 / 3.0), 0.1, 2.0)) > 0.0:
			bucket_units = 0
			bucket_view.pour()
	elif ground_d > 60.0:
		last_action = "aim at the ground nearby to pour"
		bucket_view.shown()
	else:
		var at: Vector3 = hit.position
		var up := at.normalized()
		var poured: int = water.pour_units(at + up, bucket_units)
		bucket_units -= maxi(poured, 0)
		last_action = "poured %.2f m³%s" % [poured * water.get_unit_m3(), "" if bucket_units == 0 else " (no room for the rest)"]
		bucket_view.pour()
		if poured > 0:
			water.splash(at + up * 0.05, 0.5, 4.4, 0.0)


## F. Only while water_ready(). Returns the m³ of water made.
func use_ball() -> float:
	var water := scene.water
	var cam := scene.camera
	var iced := _freeze(minf(radius(), 4.0))
	if iced >= 0.0:
		return iced
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_basis.z, 60.0)
	if hit.is_empty():
		last_action = "aim at the ground nearby to place water"
		return 0.0
	var size := minf(radius(), BALL_MAX)
	var m3: float = maxi(0, water.pour_ball(hit.before, size)) * water.get_unit_m3()
	last_action = "placed %.2f m³ of water%s" % [m3, " (%.0f m is the biggest)" % BALL_MAX if radius() > BALL_MAX else ""] if m3 > 0.0 else "no room for water here"
	if m3 > 0.0:
		water.splash(hit.position + hit.position.normalized() * 0.05, minf(size, 1.0), 4.4, 0.0)
	return m3


## Water let go out in space freezes: on the floating rock looked at, or a ball of ice afloat by itself. Returns the m3 of it; -1: this is no place for that.
func _freeze(r: float) -> float:
	var cam := scene.camera
	var belt: RockBelt = scene.space.belt
	var out := cam.space or scene.space.walker != null and scene.space.walker.active
	var hit := _aim(60.0)
	if not hit.has("rock") and not (out and hit.is_empty()):
		return -1.0
	if belt == null or belt.rocks == null:
		last_action = "water freezes only among a planet's floating rocks"
		return 0.0
	var ice := ItemCatalog.value_of(&"ice")
	var done := false
	if hit.has("rock"):
		done = belt.rocks.fill((hit.rock.position as Vector3) + (hit.rock.normal as Vector3) * 0.03, r, ice)
	else:
		done = belt.put_free(cam.global_position - cam.global_basis.z * (r + 2.5), r, ice)
	last_action = "%.2f m³ of water froze" % (4.19 * r * r * r) if done else "wait until the rock is ready"
	return 4.19 * r * r * r if done else 0.0


## N. Only while water_ready().
func use_spring() -> void:
	var cam := scene.camera
	if _freeze(0.4) >= 0.0:
		last_action = "a spring freezes at once out here"
		return
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_basis.z, 60.0)
	if hit.is_empty():
		last_action = "aim at the ground nearby for a spring"
		return
	var c: Vector3i = hit.before
	if scene.water.remove_source(c.x, c.z) > 0:
		last_action = "spring removed"
	else:
		last_action = "spring placed" if place_spring(c) else "no room for a spring here"


## A spring over open voxel `c`: its column is 4 voxels wide, so on a slope the first tops may be in the ground.
func place_spring(c: Vector3i) -> bool:
	for up: int in [5, 7, 9, 12, 16]:
		if scene.water.add_source(c.x, c.z, c.y + up):
			return true
	return false


func _buries_walker(centre: Vector3) -> bool:
	var w := scene.walker
	if not w.active:
		return false
	var top := w.feet + w.feet.normalized() * PlanetWalker.HEIGHT
	var near := Geometry3D.get_closest_point_to_segment(centre, w.feet, top)
	# The body is a box: its corners are sqrt(2) half widths out. Cells away from an area's centre are
	# up to ~10% wider than 5 cm, and a ball of cells with them.
	return near.distance_to(centre) < radius() * 1.1 + PlanetWalker.HALF_WIDTH * 1.42 + 0.05
