class_name EditTool
extends Node

## Dig, place and paint (Docs/EditPlan.md). With the mouse captured (click; Esc frees it): left button
## digs, right button places, middle button paints; held, each repeats every REPEAT_S. The wheel
## sets the radius, 1-8 the material (5 to 8: glass). The target is the first solid voxel along the view
## (VoxelRings.raycast: a CPU walk through ring 0, then past it through the generator and the edit
## log, core/far_terrain; no read-back), at most REACH metres away: a mountain can be edited from
## afar. A big op is applied over several frames (RingSet budget). Every op goes through
## VoxelRings.edit_sphere: into the edit log, applied to the CPU rings now and to every later slab.
## F8 saves the log to SAVE_PATH, F9 loads it (the rings rebuild from the generator and the log).

const SAVE_PATH := "user://edits.bin"
const REACH := 2000.0
const REPEAT_S := 0.12
const BUCKET_REACH := 6.0  ## metres: how far the bucket reaches for water
const BALL_MAX := 8.0  ## metres: VoxelWater.pour_ball's biggest
const RADII := [0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0]
## [name, colour, material id] (terrain_gen.h material ids).
const MATERIALS := [
	["dirt", Color(0.42, 0.31, 0.21), 2],
	["rock", Color(0.52, 0.5, 0.47), 3],
	["sand", Color(0.86, 0.78, 0.55), 7],
	["snow", Color(0.94, 0.95, 0.97), 8],
	["clear glass", Color(0.93, 0.98, 0.97), 13],
	["red glass", Color(0.92, 0.16, 0.12), 13],
	["amber glass", Color(0.98, 0.66, 0.14), 13],
	["blue glass", Color(0.20, 0.38, 0.95), 13],
]

var scene: Node  ## the RingScene (world, camera, player)
var radius_index := 3
var material_index := 0
var last_ms := 0.0
var last_action := ""
## Finite water units in the bucket (VoxelWater: one bucket is get_bucket_units(), 1 m^3).
var bucket_units := 0
var _bucket_pending := false
var _ball_pending := false
## The bucket drawn (Docs/WaterPlan.md section 17), held in view.
var bucket_view: BucketView
var last_target := {}
var _held := -1
var _repeat := 0.0
var _crosshair: Label


func _ready() -> void:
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
	_crosshair.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_crosshair.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	layer.add_child(_crosshair)
	bucket_view = BucketView.new()
	bucket_view.name = "Bucket"
	scene.camera.add_child(bucket_view)


func radius() -> float:
	return RADII[radius_index]


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo or scene.camera.scripted:
		return
	if k.keycode == KEY_F8:
		# Compressed: a compacted log's Delta (BackendPlan B4) is megabytes of bitmasks.
		var f := FileAccess.open_compressed(SAVE_PATH, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
		if f != null:
			f.store_buffer(scene.world.save_edits())
			last_action = "saved %d ops" % scene.world.get_edit_count()
	elif k.keycode in [KEY_B, KEY_N, KEY_F] and "water" in scene and scene.water != null:
		# Water (Docs/WaterPlan.md steps 2-3): B is the bucket (empty: scoop the water aimed at; full:
		# pour it 1 m above the aimed point); N puts a spring (a source) there, or takes it away;
		# F makes a ball of water there, as big as the edit radius.
		if k.keycode == KEY_B:
			_bucket()
			return
		if k.keycode == KEY_F:
			_ball()
			return
		var t := target()
		if t.is_empty():
			return
		var at: Vector3 = t.position
		var x := floori(at.x / 0.05)
		var z := floori(at.z / 0.05)
		var removed: int = scene.water.remove_source(x, z)
		if removed > 0:
			last_action = "spring removed"
		elif removed < 0:
			last_action = "spring: try again (water busy)"
		else:
			var ok: bool = scene.water.add_source(x, z, floori(at.y / 0.05) + 5)
			last_action = "spring placed" if ok else "no room for a spring here"
	elif k.keycode == KEY_F9 and FileAccess.file_exists(SAVE_PATH):
		var data := PackedByteArray()
		var f := FileAccess.open_compressed(SAVE_PATH, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
		if f != null:
			data = f.get_buffer(f.get_length())
		else:
			data = FileAccess.get_file_as_bytes(SAVE_PATH)  # an older, uncompressed save
		scene.load_edits(data)
		last_action = "loaded %d ops" % scene.world.get_edit_count()


func _unhandled_input(event: InputEvent) -> void:
	var cam: FreeFlyCamera = scene.camera
	if cam == null or cam.scripted or not cam.is_captured():
		return
	var mb := event as InputEventMouseButton
	if mb != null:
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					radius_index = mini(radius_index + 1, RADII.size() - 1)
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					radius_index = maxi(radius_index - 1, 0)
			MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				if mb.pressed:
					_held = mb.button_index
					_repeat = REPEAT_S
					act(_mode_of(_held))
				elif mb.button_index == _held:
					_held = -1
		return
	var k := event as InputEventKey
	if k != null and k.pressed and not k.echo and k.keycode >= KEY_1 and k.keycode < KEY_1 + MATERIALS.size():
		material_index = k.keycode - KEY_1


func _mode_of(button: int) -> int:
	return 0 if button == MOUSE_BUTTON_LEFT else (1 if button == MOUSE_BUTTON_RIGHT else 2)


## The bucket (B): scoops 1 m^3 from the water aimed at when empty, pours what it holds when not.
## Water is touched between its worker's ticks only: a press during a tick waits for the next frame.
func _bucket() -> void:
	var water: VoxelWater = scene.water
	if water.is_busy():
		_bucket_pending = true
		return
	_bucket_pending = false
	var cam: Camera3D = scene.camera
	var dir := -cam.global_basis.z
	var t := target()
	var ground_d := cam.global_position.distance_to(t.position) if not t.is_empty() else INF
	if bucket_units == 0:
		var w: Dictionary = water.raycast(cam.global_position, dir, minf(BUCKET_REACH, ground_d + 0.1))
		if w.is_empty():
			last_action = "the bucket is empty: aim at water within %.0f m (N makes a spring)" % BUCKET_REACH
			bucket_view.shown()
			return
		bucket_units = maxi(0, water.scoop(w.column, w.bottom, water.get_bucket_units()))
		last_action = "scooped %.2f m^3%s" % [bucket_units * water.get_unit_m3(), " from a spring" if int(w.kind) != 1 else ""]
		bucket_view.scoop()
	elif t.is_empty():
		last_action = "aim at the ground to pour"
		bucket_view.shown()
	else:
		var poured: int = water.pour_units(t.position + Vector3(0, 1.0, 0), bucket_units)
		bucket_units -= maxi(poured, 0)
		last_action = "poured %.2f m^3%s" % [poured * water.get_unit_m3(), "" if bucket_units == 0 else " (no room for the rest)"]
		bucket_view.pour()
		if poured > 0:
			# It lands with a splash (drawn; the water poured is new, nothing to push).
			water.splash(t.position + Vector3(0, 0.05, 0), 0.5, 4.4, 0.0)


## A ball of water on the ground aimed at (F). Between ticks only, as the bucket.
func _ball() -> void:
	var water: VoxelWater = scene.water
	_ball_pending = water.is_busy()
	if _ball_pending:
		return
	var t := target()
	if t.is_empty():
		last_action = "aim at the ground to place water"
		return
	var size := minf(radius(), BALL_MAX)
	var m3: float = maxi(0, water.pour_ball(t.before, size)) * water.get_unit_m3()
	last_action = "placed %.2f m^3 of water" % m3 if m3 > 0.0 else "no room for water here"
	if m3 > 0.0:
		water.splash(t.position + Vector3(0, 0.05, 0), minf(size, 1.0), 4.4, 0.0)


func _process(delta: float) -> void:
	_crosshair.visible = scene.camera != null and scene.camera.is_captured()
	if "water" in scene and scene.water != null:
		bucket_view.fill = float(bucket_units) / float(maxi(1, scene.water.get_bucket_units()))
	if _bucket_pending:
		_bucket()
	if _ball_pending:
		_ball()
	if _held < 0:
		return
	_repeat -= delta
	if _repeat <= 0.0:
		_repeat += REPEAT_S
		# Held: the next op waits until the last big one is applied (no backlog grows).
		if int(scene.world.get_frame_stats().get("edits_queued", 0)) == 0:
			act(_mode_of(_held))


## The voxel the view points at: {hit, before, position} (VoxelRings.raycast), or empty.
func target() -> Dictionary:
	var cam: Camera3D = scene.camera
	return scene.world.raycast(cam.global_position, -cam.global_basis.z, REACH)


## One op at the target: 0 dig, 1 place (in front of the surface hit), 2 paint. Returns its ms, or
## -1 when there is no target (or placing would bury the player).
func act(mode: int) -> float:
	var t := target()
	last_target = t
	if t.is_empty():
		return -1.0
	var vs: float = scene.world.get_voxel_size()
	var centre: Vector3 = t.position
	if mode == 1:
		centre = (Vector3(t.before) + Vector3.ONE * 0.5) * vs
		if _buries_player(centre):
			return -1.0
	var m: Array = MATERIALS[material_index]
	var value := VoxelRings.make_value(m[1], m[2])
	# A big op is applied over several frames (RingSet: ~2 ms now, ~3 ms a frame after).
	if mode > 0 and m[2] == 13:
		scene.renderer.set_glass(true)
	last_ms = scene.world.edit_sphere(centre, radius(), mode, value)
	last_action = ["dig", "place", "paint"][mode]
	return last_ms


func _buries_player(centre: Vector3) -> bool:
	if not scene.player.walking:
		return false
	var feet: Vector3 = scene.physics.get_player_position()
	var h: float = scene.physics.get_player_height()
	var top := feet + Vector3(0, h, 0)
	# Distance from the sphere's centre to the capsule's axis.
	var y := clampf(centre.y, feet.y, top.y)
	var d := Vector2(centre.x - feet.x, centre.z - feet.z).length()
	return Vector2(d, centre.y - y).length() < radius() + scene.physics.get_player_radius() + 0.05


func status() -> String:
	var aim := ""
	if not last_target.is_empty():
		aim = "; last target %.0f m%s (ray %.2f ms)" % [scene.camera.global_position.distance_to(last_target.position),
				" past ring 0" if last_target.get("far", false) else "", last_target.get("ms", 0.0)]
	var queued := int(scene.world.get_frame_stats().get("edits_queued", 0))
	if queued > 0:
		aim += "; applying (%d sectors left)" % queued
	return "edit: %s, radius %.2f m, %s; last %s %.2f ms; %d ops%s   [LMB dig  RMB place  MMB paint  wheel radius  1-4 material  F8 save  F9 load]" % [
			"on" if scene.camera.is_captured() else "click to capture the mouse", radius(), MATERIALS[material_index][0],
			last_action if last_action != "" else "-", last_ms, scene.world.get_edit_count(), aim]
