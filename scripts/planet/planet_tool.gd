class_name PlanetTool
extends Node

## Digging and building on the planet (Docs/PlanetPlan.md step 4 and section 14): with the mouse
## captured, the left button digs a sphere where the view meets the ground, up to REACH away (the ray
## follows the planet's curve: VoxelRings.raycast), the right button fills one there with dirt; held
## down they repeat, waiting for a big edit to be applied. Ctrl + wheel changes the size. Edits go
## into the scene's list and every ring (PlanetScene.edit_sphere). B: the bucket (empty: scoops 1 m^3 of the
## water aimed at; full: pours it over the ground aimed at). N: a spring on the ground aimed at, or
## takes away the one there. F: a ball of water of the dig size (at most BALL_MAX) on the ground aimed at.

const REACH := 2000.0
const REPEAT_S := 0.12
const BUCKET_REACH := 6.0
const BALL_MAX := 8.0  ## metres: VoxelWater.pour_ball's biggest
const VOXEL_M3 := 0.05 * 0.05 * 0.05
const DUG_SHOWN_S := 2.5  ## how long what a dig took stays under the crosshair
const ORES := [9, 10, 11, 12]  ## terrain_gen.h GMAT_COAL .. GMAT_GOLD
## What the right button builds with (keys 1 to 8): name, colour, material.
const MATERIALS := [
	["dirt", Color(0.47, 0.34, 0.23), 2], ["rock", Color(0.55, 0.52, 0.49), 3], ["clear glass", Color(0.93, 0.98, 0.97), 13], ["red glass", Color(0.92, 0.16, 0.12), 13],
	["amber glass", Color(0.98, 0.66, 0.14), 13], ["green glass", Color(0.22, 0.80, 0.32), 13], ["blue glass", Color(0.20, 0.38, 0.95), 13], ["violet glass", Color(0.66, 0.26, 0.92), 13]]
const SIZES := [0.15, 0.3, 0.5, 0.8, 1.2, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 20.0]

var scene: PlanetScene
var size_index := 2
var last_distance := -1.0  ## metres to the last target (-1: none yet, or nothing within REACH)
var bucket_units := 0  ## water in the bucket (VoxelWater units)
var bucket_view: BucketView
var last_action := ""
var _water_key := 0  ## B, N or F waiting: water is touched between its ticks only, and not during a switch
var _cooldown := 0.0
var material_index := 0
var _crosshair: Label
var _dug_label: Label
var _dug := {}  ## material -> voxels, of the digs not long ago
var _dug_left := 0.0
var shown := false  ## the crosshair and that text without the mouse captured (pictures)


func _ready() -> void:
	bucket_view = BucketView.new()
	bucket_view.name = "Bucket"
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


## The value built with.
func value() -> int:
	return VoxelRings.make_value(MATERIALS[material_index][1], MATERIALS[material_index][2])


func radius() -> float:
	return SIZES[size_index]


func _unhandled_input(event: InputEvent) -> void:
	if not scene.camera.is_captured():
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode >= KEY_1 and event.keycode < KEY_1 + MATERIALS.size():
		material_index = event.keycode - KEY_1
		last_action = "building with %s" % MATERIALS[material_index][0]
	if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_B, KEY_N, KEY_F]:
		_water_key = event.keycode
	if event is InputEventMouseButton and event.pressed and event.ctrl_pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			size_index = mini(size_index + 1, SIZES.size() - 1)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			size_index = maxi(size_index - 1, 0)


func _process(delta: float) -> void:
	_crosshair.visible = scene.camera.is_captured() or shown
	_dug_left -= delta
	_dug_label.visible = _crosshair.visible and _dug_left > 0.0
	if _dug_left <= 0.0 and not _dug.is_empty():
		_dug.clear()
	bucket_view.fill = float(bucket_units) / float(maxi(1, scene.water.get_bucket_units()))
	if _water_key != 0 and water_ready():
		if _water_key == KEY_B:
			use_bucket()
		elif _water_key == KEY_F:
			use_ball()
		else:
			use_spring()
		scene.saver.changed()
		_water_key = 0
	_cooldown -= delta
	if _cooldown > 0.0 or scene.world == null or not scene.camera.is_captured():
		return
	var dig := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var build := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	# Held: the next one waits until the last big one is applied (no backlog grows).
	if (dig or build) and int(scene.world.get_frame_stats().get("edits_queued", 0)) == 0:
		use(dig)


## One dig (true) or fill (false) where the camera looks. Returns whether it was done: false with
## nothing within REACH, or when a fill would bury the walker.
func use(dig: bool) -> bool:
	_cooldown = REPEAT_S
	var cam := scene.camera
	var hit: Dictionary = scene.world.raycast(cam.global_position, -cam.global_transform.basis.z, REACH)
	last_distance = -1.0
	if hit.is_empty():
		return false
	var at: Vector3 = hit.position
	last_distance = cam.global_position.distance_to(at)
	if dig:
		scene.link.edit(at, radius(), 0, 0)
		return true
	# Around the open voxel in front of the surface, as the flat world's tool.
	at = scene.world.grid_to_world(Vector3(hit.before) + Vector3.ONE * 0.5)
	if _buries_walker(at):
		return false
	scene.link.edit(at, radius(), 1, value())
	return true


func water_ready() -> bool:
	return not scene.water.is_busy() and not scene.water.get_paused()


## B. Only while water_ready().
func use_bucket() -> void:
	var water := scene.water
	var cam := scene.camera
	var dir := -cam.global_basis.z
	var hit: Dictionary = scene.world.raycast(cam.global_position, dir, REACH)
	var ground_d := cam.global_position.distance_to(hit.position) if not hit.is_empty() else INF
	if bucket_units == 0:
		var w: Dictionary = water.raycast(cam.global_position, dir, minf(BUCKET_REACH, ground_d + 0.1))
		if w.is_empty():
			last_action = "the bucket is empty: aim at water within %.0f m (N makes a spring)" % BUCKET_REACH
			bucket_view.shown()
			return
		bucket_units = maxi(0, water.scoop(w.column, w.bottom, water.get_bucket_units()))
		last_action = "scooped %.2f m³" % (bucket_units * water.get_unit_m3())
		bucket_view.scoop()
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


## N. Only while water_ready().
func use_spring() -> void:
	var cam := scene.camera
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
