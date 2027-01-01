class_name OptionsMenu
extends CanvasLayer

## The in-game options (Esc): every setting this scene uses (Settings.DEFS, filtered by the
## scene's USED_SETTINGS), each with a control and its description, and the list of keys.
## Opening frees the mouse and holds the camera and the walking player (camera.scripted, which
## they already obey for passes); closing (Esc or Resume) captures the mouse again.
## A choice made here is saved to user://settings.cfg (Settings.set_value(.., true)); test windows
## never open the menu and run on the defaults. The F-key switches (F1 overlay) stay in memory.

const KEYS := [
	["Esc", "this menu (opening frees the mouse)"],
	["Left click", "capture the mouse (look with it)"],
	["Right button held", "look without capturing"],
	["W A S D", "move"],
	["Space / E, Ctrl / Q", "up, down (flying); Space jumps when walking"],
	["Shift, Alt", "fast (held: ramps up to the fly max speed), slow"],
	["V", "walk / fly (no-clip)"],
	["Left / right / middle button", "dig / place / paint (mouse captured); hold to repeat"],
	["Mouse wheel", "edit radius (0.25 - 16 m; big ones take a few frames)"],
	["1 - 4", "material: dirt, rock, sand, snow"],
	["B", "bucket: scoop 1 m^3 of the water you aim at; press again to pour it where you aim"],
	["L", "light the lantern, or put it out"],
	["N", "put (or take away) a spring where you aim"],
	["F", "place a ball of water where you aim, as big as the edit radius (up to 8 m)"],
	["Space in water", "swim up (you float chest deep)"],
	["T", "go to the nearest sea shore (within 4 km); your position is at the bottom left"],
	["F8, F9", "save, load the edits"],
	["F1", "stats overlay"],
	["F2, F3, F4", "cycle the debug view, upscaler, step cap"],
	["F5, F6", "cycle the far LOD (test scene), fog (ring scene)"],
	["F7, F10", "cycle terrain generation (CPU / GPU), ring-1 caves"],
	["", "(F-key changes are not saved; changes made here are)"],
]

var scene: Node  ## the VoxelScene, RingScene or PlanetScene (camera, USED_SETTINGS; MENU_KEYS: its own list of keys)
var _root: Control
var _tabs: TabContainer
var _rows := {}  ## id -> the control showing its value
var _was_captured := false
var _mode: Button  ## the planet: creative or survival
var _quiet := false  ## setting a control from code: do not write the setting back


func _ready() -> void:
	layer = 110
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP  # clicks on the dimmed scene do not capture
	add_child(_root)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.45)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(dim)

	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.custom_minimum_size = Vector2(760, 620)
	panel.position = -panel.custom_minimum_size * 0.5
	panel.anchor_left = 0.5
	panel.anchor_top = 0.5
	panel.anchor_right = 0.5
	panel.anchor_bottom = 0.5
	_root.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 14)
	panel.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	margin.add_child(col)

	var title := Label.new()
	title.text = "Options"
	title.add_theme_font_size_override("font_size", 22)
	col.add_child(title)

	_tabs = TabContainer.new()
	var tabs := _tabs
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(tabs)
	tabs.add_child(_settings_page())
	tabs.add_child(_keys_page())
	if scene.has_method(&"travel"):
		tabs.add_child(_planets_page())

	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 8)
	col.add_child(buttons)
	var reset := Button.new()
	reset.text = "Reset to defaults"
	reset.pressed.connect(_reset)
	buttons.add_child(reset)
	if "items" in scene:
		_mode = Button.new()
		_mode.pressed.connect(func() -> void:
			scene.items.set_creative(not scene.items.inv.creative)
			_name_mode())
		buttons.add_child(_mode)
		buttons.move_child(_mode, 0)
	var resume := Button.new()
	resume.text = "Resume (Esc)"
	resume.pressed.connect(close)
	buttons.add_child(resume)

	Settings.changed.connect(_on_changed)
	visible = false


func _used(id: StringName) -> bool:
	return not ("USED_SETTINGS" in scene) or id in scene.USED_SETTINGS


func _settings_page() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Settings"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 10)
	scroll.add_child(list)
	for def in Settings.all_defs():
		var id: StringName = def["id"]
		if not _used(id):
			continue
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		var name_label := Label.new()
		name_label.text = String(id).capitalize()
		name_label.custom_minimum_size.x = 170
		row.add_child(name_label)
		var ctl := _control_for(def)
		ctl.custom_minimum_size.x = 220
		row.add_child(ctl)
		var doc := Label.new()
		doc.text = def["doc"]
		doc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		doc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		doc.add_theme_font_size_override("font_size", 12)
		doc.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
		row.add_child(doc)
		list.add_child(row)
		_rows[id] = ctl
	return scroll


func _control_for(def: Dictionary) -> Control:
	var id: StringName = def["id"]
	var value: Variant = Settings.get_value(id)
	if def.has("options"):
		var ob := OptionButton.new()
		for o in def["options"]:
			ob.add_item(o)
		ob.selected = int(value)
		ob.item_selected.connect(func(i: int) -> void: _apply(id, i))
		return ob
	if def.get("slider", false):
		var box := HBoxContainer.new()
		var sl := HSlider.new()
		sl.min_value = def["min"]
		sl.max_value = def["max"]
		sl.step = def.get("step", 1.0)
		sl.value = value
		sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var shown := Label.new()
		shown.custom_minimum_size.x = 56
		shown.text = "%d" % int(value)
		sl.value_changed.connect(func(v: float) -> void:
			shown.text = "%d" % int(v)
			_apply(id, v))
		box.add_child(sl)
		box.add_child(shown)
		box.set_meta(&"slider", sl)
		return box
	var sb := SpinBox.new()
	sb.min_value = def["min"]
	sb.max_value = def["max"]
	var is_float := typeof(def["default"]) == TYPE_FLOAT
	sb.step = 0.01 if is_float else 1.0
	sb.value = value
	if is_float:
		sb.value_changed.connect(func(v: float) -> void: _apply(id, v))
	else:
		sb.value_changed.connect(func(v: float) -> void: _apply(id, int(v)))
	return sb


func _keys_page() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Keys"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 24)
	grid.add_theme_constant_override("v_separation", 6)
	scroll.add_child(grid)
	for k in (scene.MENU_KEYS if "MENU_KEYS" in scene else KEYS):
		var a := Label.new()
		a.text = k[0]
		a.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
		grid.add_child(a)
		var b := Label.new()
		b.text = k[1]
		grid.add_child(b)
	return scroll


## Where one can go: every kind of planet, a button a size (PlanetBodies).
func _planets_page() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Planets"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 12)
	scroll.add_child(list)
	var head := Label.new()
	head.text = "You are on: %s. Each keeps its own save, and its own things." % PlanetBodies.title()
	head.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
	list.add_child(head)
	for k in PlanetBodies.KINDS.size():
		var kind: Dictionary = PlanetBodies.KINDS[k]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var name_label := Label.new()
		name_label.text = kind.name
		name_label.custom_minimum_size.x = 90
		row.add_child(name_label)
		for r: int in kind.sizes:
			var b := Button.new()
			b.name = "Go_%s_%d" % [kind.id, r]
			b.text = PlanetBodies.size_name(r, k)
			b.disabled = k == PlanetBodies.theme and is_equal_approx(r, PlanetBodies.radius)
			b.pressed.connect(func() -> void:
				if scene.travel(k, r):
					b.text = "On the way...")
			row.add_child(b)
		list.add_child(row)
		var about := Label.new()
		about.text = kind.about
		about.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		about.add_theme_font_size_override("font_size", 12)
		about.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
		list.add_child(about)
	return scroll


func open_planets() -> void:
	_tabs.current_tab = _tabs.get_tab_count() - 1
	open()


func _apply(id: StringName, v: Variant) -> void:
	if not _quiet:
		Settings.set_value(id, v, true)


func _on_changed(id: StringName, value: Variant) -> void:
	# An F key (or Reset) changed it: show the new value.
	var ctl: Control = _rows.get(id)
	if ctl == null:
		return
	_quiet = true
	if ctl is OptionButton:
		(ctl as OptionButton).selected = int(value)
	elif ctl is SpinBox:
		(ctl as SpinBox).value = value
	elif ctl.has_meta(&"slider"):
		(ctl.get_meta(&"slider") as HSlider).value = value
	_quiet = false


func _reset() -> void:
	Settings.reset(Settings.all_defs().map(func(def: Dictionary) -> StringName: return def["id"]).filter(_used))


func _input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo or k.keycode != KEY_ESCAPE:
		return
	var cam: Node = scene.camera  # a FreeFlyCamera or a PlanetCamera
	if cam == null or TestWindow.hands_off or (cam.scripted and not visible):
		return  # a pass drives the camera, or a test window: no menu
	get_viewport().set_input_as_handled()
	if visible:
		close()
	else:
		open()


func _name_mode() -> void:
	_mode.text = "This planet: creative (change to survival)" if scene.items.inv.creative else "This planet: survival (change to creative)"


func open() -> void:
	if _mode != null:
		_name_mode()
	var cam: Node = scene.camera  # a FreeFlyCamera or a PlanetCamera
	_was_captured = cam.is_captured()
	cam.set_captured(false)
	cam.scripted = true  # holds the camera, the walking player and the edit tool
	visible = true


func close() -> void:
	var cam: Node = scene.camera  # a FreeFlyCamera or a PlanetCamera
	visible = false
	cam.scripted = false
	cam.set_captured(_was_captured)
