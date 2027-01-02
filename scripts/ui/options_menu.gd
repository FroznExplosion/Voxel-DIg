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
		tabs.add_child(_system_page())
		tabs.add_child(_planets_page())
		tabs.add_child(_maker_page())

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


var _system_rows: VBoxContainer


## The sun's planets, moons and rocks (Space): what is where, a button to be there at once; the time; the next eclipse; other systems.
func _system_page() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Solar system"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 8)
	scroll.add_child(list)
	var head := Label.new()
	head.text = "Fly up, and on to any of these: they are in the sky. Or go there at once."
	head.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
	list.add_child(head)
	_system_rows = VBoxContainer.new()
	list.add_child(_system_rows)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var l := Label.new()
	l.text = "Time"
	l.custom_minimum_size.x = 90
	row.add_child(l)
	var speed := OptionButton.new()
	speed.name = "Time_rate"
	for t: String in Space.RATE_NAMES:
		speed.add_item(t)
	speed.selected = Space.rate
	speed.item_selected.connect(func(i: int) -> void: Space.rate = i)
	row.add_child(speed)
	var eclipse := Button.new()
	eclipse.name = "See_eclipse"
	eclipse.text = "See the next eclipse from this planet"
	eclipse.pressed.connect(func() -> void:
		var what: String = scene.see_eclipse(eclipse.text.begins_with("No moon"))
		if what == "":
			close()
		else:
			eclipse.text = what)
	row.add_child(eclipse)
	var rocks := Button.new()
	rocks.name = "See_rocks"
	rocks.text = "Go to its floating rocks"
	rocks.pressed.connect(func() -> void:
		var what: String = scene.see_rocks()
		if what == "":
			close()
		else:
			rocks.text = what)
	row.add_child(rocks)
	list.add_child(row)
	var other := HBoxContainer.new()
	other.add_theme_constant_override("separation", 8)
	var o := Label.new()
	o.text = "System"
	o.custom_minimum_size.x = 90
	other.add_child(o)
	var number := SpinBox.new()
	number.name = "System_number"
	number.min_value = 1
	number.max_value = 999999
	number.value = Space.number
	other.add_child(number)
	var go := Button.new()
	go.name = "System_go"
	go.text = "Go to the system of this number (1: the first one)"
	go.pressed.connect(func() -> void:
		var s := SolarSystem.make(int(number.value))
		Space.number = int(number.value)
		var b: Dictionary = s.bodies[2 if s.number == 1 else 0]
		if scene.travel(PlanetBodies.index_of(b.kind), b.radius, b.recipe):
			go.text = "On the way...")
	other.add_child(go)
	list.add_child(other)
	return scroll


func _system_list() -> void:
	for c in _system_rows.get_children():
		c.queue_free()
	var sp: Space = scene.space
	for i in sp.system.bodies.size():
		var b: Dictionary = sp.system.bodies[i]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var l := Label.new()
		l.text = ("    " if int(b.parent) >= 0 else "") + String(b.name)
		l.custom_minimum_size.x = 130
		row.add_child(l)
		var what := Label.new()
		what.text = "%s, %s%s" % [PlanetBodies.KINDS[PlanetBodies.index_of(b.kind)].name if b.recipe.is_empty() else "a mix", PlanetBodies.size_name(b.radius, PlanetBodies.index_of(b.kind)),
				"" if i == sp.here else ", %.1f km away" % (sp.seen_at(i).length() / 1000.0)]
		what.custom_minimum_size.x = 300
		what.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
		row.add_child(what)
		var go := Button.new()
		go.name = "Body_%d" % i
		go.text = "You are here" if i == sp.here else "Go"
		go.disabled = i == sp.here
		go.pressed.connect(func() -> void:
			if scene.travel(PlanetBodies.index_of(b.kind), b.radius, b.recipe):
				go.text = "On the way...")
		row.add_child(go)
		_system_rows.add_child(row)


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
	head.text = "You are on: %s. Each keeps its own save; what you carry comes with you." % PlanetBodies.title()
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
			b.disabled = PlanetBodies.recipe.is_empty() and k == PlanetBodies.theme and is_equal_approx(r, PlanetBodies.radius)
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


## A planet of one's own: a choice for each of its parts, in any mix (PlanetBodies.PARTS). The same choices and number make the same
## planet again; each has its own save.
func _maker_page() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Make a planet"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 8)
	scroll.add_child(list)
	var head := Label.new()
	head.text = "Mix any ground, colours, caves and air. The same choices and number always make the same planet."
	head.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
	list.add_child(head)
	var picks := {}
	var row := func(text: String, ctl: Control) -> void:
		var h := HBoxContainer.new()
		var l := Label.new()
		l.text = text
		l.custom_minimum_size.x = 110
		ctl.custom_minimum_size.x = 260
		h.add_child(l)
		h.add_child(ctl)
		list.add_child(h)
	var size_pick := OptionButton.new()
	size_pick.name = "Make_size"
	for r: int in PlanetBodies.MADE_SIZES:
		size_pick.add_item(PlanetBodies.size_name(r))
	row.call("Size", size_pick)
	for p: Dictionary in PlanetBodies.PARTS:
		var o := OptionButton.new()
		o.name = "Make_%s" % p.id
		for t: String in p.options:
			o.add_item(t)
		picks[p.id] = o
		row.call(p.name, o)
	var number := SpinBox.new()
	number.name = "Make_seed"
	number.min_value = 1
	number.max_value = 999999
	row.call("Number", number)
	var show_recipe := func(own: Dictionary, r: float) -> void:
		for p: Dictionary in PlanetBodies.PARTS:
			picks[p.id].selected = int(own[p.id]) - int(p.from)
		number.value = own.seed
		size_pick.selected = maxi(0, PlanetBodies.MADE_SIZES.find(int(r)))
	show_recipe.call(PlanetBodies.recipe if PlanetBodies.recipe else PlanetBodies.any_recipe(), PlanetBodies.radius if PlanetBodies.recipe else 400.0)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	var dice := Button.new()
	dice.name = "Make_any"
	dice.text = "Surprise me"
	dice.pressed.connect(func() -> void: show_recipe.call(PlanetBodies.any_recipe(), PlanetBodies.MADE_SIZES[size_pick.selected]))
	buttons.add_child(dice)
	var go := Button.new()
	go.name = "Make_go"
	go.text = "Make it and go there"
	go.pressed.connect(func() -> void:
		var own := {"seed": int(number.value)}
		for p: Dictionary in PlanetBodies.PARTS:
			own[p.id] = picks[p.id].selected + int(p.from)
		if scene.travel(0, PlanetBodies.MADE_SIZES[size_pick.selected], PlanetBodies.whole(own)):
			go.text = "On the way...")
	buttons.add_child(go)
	list.add_child(buttons)
	if not PlanetBodies.made.is_empty():
		var before := Label.new()
		before.text = "Made before"
		before.add_theme_color_override("font_color", Color(1.0, 0.85, 0.5))
		list.add_child(before)
		var flow := HFlowContainer.new()
		for m: Array in PlanetBodies.made:
			var b := Button.new()
			b.text = "%s, %s" % [PlanetBodies.name_of(m[0]), PlanetBodies.size_name(m[1], m[0].shape)]
			b.disabled = m[0] == PlanetBodies.recipe and is_equal_approx(m[1], PlanetBodies.radius)
			b.pressed.connect(func() -> void:
				if scene.travel(0, m[1], m[0]):
					b.text = "On the way...")
			flow.add_child(b)
		list.add_child(flow)
	return scroll


func open_planets() -> void:
	_system_list()
	_tabs.current_tab = _tabs.get_node("Solar system" if scene.space.on else "Planets").get_index()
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
	_mode.text = "Creative (change to survival)" if scene.items.inv.creative else "Survival (change to creative)"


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
