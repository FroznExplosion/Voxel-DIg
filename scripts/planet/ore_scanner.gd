class_name OreScanner
extends Node3D
## The ore scanner (Docs/Inventory.md, PlanetPlan section 27): a pulse shows the ore within the scanner's range through the
## ground, each lump where it lies and as big, with its distance and, by the deep scanner, how much is left of it. What is
## shown is counted from the voxels as they are now, on the workers (VoxelRings.scan_ore): a lump dug out is not there.

const SHOWN_S := 25.0
const FADE_S := 2.0
const AGAIN_S := 1.0
const MOST_LABELS := 12  ## the nearest
const MOST_SHOWN := 32
const LEAST_LITRES := 20.0  ## crumbs are not shown
const KINDS: Array[StringName] = [&"", &"coal", &"iron_ore", &"copper_ore", &"gold_ore"]  ## what to look for; "": all

var items: PlayerItems
var kind_index := 0
var found: Array = []  ## of the last pulse: {position, radius, item, litres, ball, label}
var pulses := 0
var _rings: VoxelRings  ## that were asked
var _amounts := false
var _wanted: StringName = &""
var _range := 0.0
var _left := 0.0
var _wait := 0.0
var _told := true
var _labels_in := 0.0


func kind_name() -> String:
	return "all ore" if KINDS[kind_index] == &"" else str(ItemCatalog.get_def(KINDS[kind_index]).name).to_lower()


func next_kind() -> void:
	kind_index = (kind_index + 1) % KINDS.size()
	items.say("Scanner: %s" % kind_name())


func is_busy() -> bool:
	return _rings != null


## A pulse with scanner item `id`. False: one is running, or it was just used.
func pulse(id: StringName) -> bool:
	if _wait > 0.0 or is_busy() or items.scene.world.is_waiting_for_edits():
		return false
	var d := ItemCatalog.get_def(id)
	clear()
	_range = d.range
	_amounts = d.amounts
	_wanted = KINDS[kind_index]
	_wait = AGAIN_S
	_left = SHOWN_S
	_told = false
	pulses += 1
	_rings = items.scene.world
	_rings.take_ore()
	_rings.scan_ore(items.scene.camera.global_position, _range)
	return true


func clear() -> void:
	for f: Dictionary in found:
		f.ball.queue_free()
		f.label.queue_free()
	found.clear()


func _process(delta: float) -> void:
	_wait -= delta
	if _rings != null:
		var busy := _rings.is_scanning_ore()
		for o: Dictionary in _rings.take_ore():
			_add(o)
		if not busy:
			_rings = null
	if found.is_empty() and _told:
		return
	var cam := items.scene.camera.global_position
	if _rings == null and not _told:
		_told = true
		found.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return cam.distance_squared_to(a.position) < cam.distance_squared_to(b.position))
		if found.is_empty():
			items.say("Scanner: no %s within %.0f m" % [kind_name() if kind_index > 0 else "ore", _range])
		else:
			items.say("Scanner: %d %s, the nearest %s, %.0f m" % [found.size(), "lump" if found.size() == 1 else "lumps",
					str(ItemCatalog.get_def(found[0].item).name).to_lower(), cam.distance_to(found[0].position)])
	_left -= delta
	if _left <= 0.0:
		clear()
		return
	var a := clampf(_left / FADE_S, 0.0, 1.0)
	_labels_in -= delta
	var words := _labels_in <= 0.0
	if words:
		_labels_in = 0.2
		if _told:
			found.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return cam.distance_squared_to(x.position) < cam.distance_squared_to(y.position))
	for i in found.size():
		var f: Dictionary = found[i]
		(f.ball.material_override as StandardMaterial3D).albedo_color.a = 0.34 * a
		if words:
			f.ball.visible = i < MOST_SHOWN
			f.label.visible = i < MOST_LABELS
			f.label.text = "%s\n%.0f m%s" % [ItemCatalog.get_def(f.item).name, cam.distance_to(f.position), ", " + ItemCatalog.litres(f.litres) if _amounts else ""]
		f.label.modulate.a = a
		f.label.outline_modulate.a = a


func _add(o: Dictionary) -> void:
	var item := ItemCatalog.block_item(int(o.material))
	var litres := float(o.voxels) / ItemCatalog.VOXELS_PER_LITRE
	if item == &"" or (_wanted != &"" and item != _wanted) or litres < LEAST_LITRES:
		return
	var col: Color = ItemCatalog.get_def(item).colour
	if item == &"coal":
		col = Color(0.55, 0.55, 0.62)  # black would not show
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	mat.albedo_color = Color(col.lightened(0.15), 0.34)
	var mesh := SphereMesh.new()
	# As big as what is left of it would be in one ball.
	mesh.radius = clampf(pow(litres / 1000.0 * 0.75 / PI, 1.0 / 3.0), 0.2, float(o.radius))
	mesh.height = mesh.radius * 2.0
	mesh.radial_segments = 16
	mesh.rings = 8
	var ball := MeshInstance3D.new()
	ball.mesh = mesh
	ball.material_override = mat
	ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ball)
	ball.global_position = o.position
	var label := Label3D.new()
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.fixed_size = true
	label.pixel_size = 0.0011
	label.font_size = 26
	label.outline_size = 8
	label.no_depth_test = true
	label.render_priority = 2
	label.outline_render_priority = 1
	label.modulate = col.lightened(0.7)
	add_child(label)
	label.global_position = o.position
	found.append({"position": o.position, "radius": o.radius, "item": item, "litres": litres, "ball": ball, "label": label})
	_labels_in = 0.0
