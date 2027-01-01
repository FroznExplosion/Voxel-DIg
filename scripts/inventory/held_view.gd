class_name HeldView
extends Node3D
## What is in the hands, drawn in the view (Docs/Inventory.md): the main hand's item at the bottom right, the off-hand's at
## the bottom left, a child of the camera. ItemIcons' own models. The bucket is BucketView's. Hidden while a test has the
## camera, unless `force_visible`.

const RIGHT := Vector3(0.36, -0.27, -0.62)
const LEFT := Vector3(-0.42, -0.27, -0.68)
const SIZES := {"digger": 0.3, "scanner": 0.2, "misc": 0.11, "light": 0.3, "block": 0.11}
const SIZE := 0.12

var items: PlayerItems
var force_visible := false
var _main: Node3D
var _off: Node3D
var _main_id: StringName = &"-"
var _off_id: StringName = &"-"
var _swing := 1.0
var _light := 1.0


func swing() -> void:
	if _swing >= 1.0:
		_swing = 0.0


func set_light(c: Color) -> void:
	_light = clampf(c.get_luminance(), 0.0, 1.0)
	for n: Node3D in [_main, _off]:
		if n != null:
			NodeShade.put(n, _light)


## The lights in the hands: [item, where it shines from in the camera's axes] each.
func lights() -> Array:
	var out := []
	for h: Array in [[items.inv.main_hand(), RIGHT], [_off_shown(), LEFT]]:
		var s: ItemStack = h[0]
		if s != null and not CarriedLights.of(s.id).is_empty():
			out.append([s.id, h[1] + (Vector3(0, 0.14, 0) if s.id == &"torch" else Vector3(0, 0, -0.16))])
	return out


func _off_shown() -> ItemStack:
	return items.inv.offhand() if not items.scene.lantern.lit else null  # the lantern is in that hand


func _model(s: ItemStack) -> Node3D:
	if s == null or ItemCatalog.kind(s.id) == "bucket":
		return null
	var root := Node3D.new()
	var m := ItemIcons._model(ItemCatalog.get_def(s.id))
	var kind := ItemCatalog.kind(s.id)
	m.scale = Vector3.ONE * float(SIZES.get(kind, SIZE))
	m.rotation = Vector3(0.1, 0.12, 0.0) if kind == "digger" else (Vector3(0.5, 0.15, 0.0) if kind == "scanner" else Vector3(0.1, 0.6, 0.0))
	if kind == "light":
		m.rotation = Vector3(-0.15, 0.3, 0.0) if s.id == &"torch" else Vector3(0.06, 0.05, 0.0)
	for part: Node in m.find_children("*", "MeshInstance3D", true, false):
		(part as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(m)
	add_child(root)
	NodeShade.put(root, _light)
	return root


func _process(delta: float) -> void:
	visible = force_visible or not (items.scene.camera.scripted or TestWindow.hands_off)
	var main := items.inv.main_hand()
	var off := _off_shown()
	var id := main.id if main != null else &""
	if id != _main_id:
		_main_id = id
		if _main != null:
			_main.queue_free()
		_main = _model(main)
	id = off.id if off != null else &""
	if id != _off_id:
		_off_id = id
		if _off != null:
			_off.queue_free()
		_off = _model(off)
	_swing = minf(1.0, _swing + delta / 0.18)
	var push := sin(_swing * PI)
	if _main != null:
		_main.position = RIGHT + Vector3(-0.02, 0.01, -0.07) * push
	if _off != null:
		_off.position = LEFT
