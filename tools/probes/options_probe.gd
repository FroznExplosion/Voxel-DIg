extends Node
## The options menu (scripts/ui/options_menu.gd), with a stand-in scene (a FreeFlyCamera, no world).
## Run as a scene, not with --script: the menu and the camera use the autoloads (Settings,
## TestWindow), which a --script run does not have:
##     godot --headless --path . res://tools/probes/options_probe.tscn
##
## Checks: one row per setting the scene uses, none for the others; an F-key change shows in its
## row; a row changes the setting (the menu saves it: the probe puts user://settings.cfg back as it
## was); ray-traced lighting is on by default only where the graphics card can run it, what was chosen stays, a card
## found too slow is remembered, and Reset forgets that; Esc opens the menu, frees the mouse and holds the camera (scripted), Esc again lets it go.

var _checks := 0
var _failed := 0


func _ready() -> void:
	await _run()
	print("[options_probe] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)


func check(what: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	if not ok:
		_failed += 1
	print("[options_probe] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])


func _run() -> void:
	var settings: Node = Settings
	var scene := Node.new()
	var cam := FreeFlyCamera.new()
	var holder := Node3D.new()
	add_child(holder)
	holder.add_child(cam)
	var s := GDScript.new()
	s.source_code = "extends Node\nvar camera: FreeFlyCamera\nconst USED_SETTINGS := [&\"step_cap\", &\"fog\", &\"islands\"]\n"
	s.reload()
	scene.set_script(s)
	scene.camera = cam
	add_child(scene)
	var menu := OptionsMenu.new()
	menu.scene = scene
	scene.add_child(menu)
	await get_tree().process_frame

	check("one row per used setting", menu._rows.size() == 3, "%d rows" % menu._rows.size())
	check("unused settings left out", not menu._rows.has(&"terrain_gen"))

	var before: int = settings.get_value(&"fog")
	settings.set_value(&"fog", (before + 1) % 3)  # as F6 does
	check("an F-key change shows in the row", (menu._rows[&"fog"] as OptionButton).selected == (before + 1) % 3)
	settings.set_value(&"fog", before)
	var cap: int = settings.get_value(&"step_cap")
	menu._quiet = false
	# A row choice goes through Settings.set_value(.., true): check the value, then put back the file.
	var had_file := FileAccess.file_exists(settings.PATH)
	var old_bytes := FileAccess.get_file_as_bytes(settings.PATH) if had_file else PackedByteArray()
	(menu._rows[&"step_cap"] as SpinBox).value = 512
	check("a row changes the setting", int(settings.get_value(&"step_cap")) == 512)
	settings.set_value(&"step_cap", cap)
	_rays(settings, menu)
	if had_file:
		var f := FileAccess.open(settings.PATH, FileAccess.WRITE)
		f.store_buffer(old_bytes)
		f.close()
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(settings.PATH))

	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	menu._input(esc)
	check("Esc opens the menu and holds the camera", menu.visible and cam.scripted and not cam.is_captured())
	menu._input(esc)
	check("Esc again closes it and lets the camera go", not menu.visible and not cam.scripted)

	# The window settings (vsync, frame limit) are applied by Settings itself, for every scene.
	var fps_before := Engine.max_fps
	settings.set_value(&"max_fps", 3)  # "60"
	check("the frame limit applies", Engine.max_fps == 60, "max_fps %d" % Engine.max_fps)
	settings.set_value(&"max_fps", 0)
	check("unlimited again", Engine.max_fps == 0 and fps_before == 0)
	check("the F1 overlay script loads", (load("res://scripts/ui/debug_overlay.gd") as GDScript).can_instantiate())


## Ray-traced lighting by what the graphics card can run (the probe's caller puts the file back).
func _rays(settings: Node, menu: OptionsMenu) -> void:
	var dir := ProjectSettings.globalize_path(settings.PATH)
	if FileAccess.file_exists(settings.PATH):
		DirAccess.remove_absolute(dir)
	settings.reset([&"sun_shadows", &"ambient_shade"])
	var kind := RenderingDevice.DEVICE_TYPE_DISCRETE_GPU
	check("rays: a dedicated card yes, graphics in the processor no, a card found too slow no",
			settings.can_run_rays(kind, "A", "") and settings.can_run_rays(kind, "A", "B") and not settings.can_run_rays(kind, "A", "A")
			and not settings.can_run_rays(RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU, "A", ""))
	check("rays: on by default here", settings.rays and settings.get_value(&"sun_shadows") == 1 and settings.get_value(&"ambient_shade") == 2 and settings.has_default_rays())
	var watch := RayWatch.new()
	var fast := false
	var slow := 0
	for i in 400:
		fast = watch.look(12.0 if i % 4 else 40.0) or fast  # a stall now and then is no reason
	while not watch.look(15.0) and slow < 400:
		slow += 1
	var idling := RayWatch.new()
	var dropped := false
	for i in 400:
		dropped = idling.look(15.0, 16.7) or dropped
	idling.free()
	check("rays: a card that is only idling (15 ms of passes, no frame late) keeps them", not dropped)
	check("rays: 12 ms a frame with stalls keeps them, 15 ms drops them", not fast and slow < RayWatch.LOOKS, "after %d looks" % slow)
	check("rays: the passes' times add up", is_equal_approx(RayWatch.voxel_ms({"march_gpu_ms": 2.0, "sky_gpu_ms": 0.5, "gen_gpu_ms": 9.0}), 2.5))
	watch.free()
	settings.set_value(&"sun_shadows", 2, true)  # chosen in the menu
	settings.drop_rays(true)
	check("rays: too slow a card: Corners by default, the shadows somebody chose stay", settings.get_value(&"ambient_shade") == 1 and settings.get_value(&"sun_shadows") == 2
			and settings.default_of(&"sun_shadows") == 0 and not settings.has_default_rays())
	var again: Node = load("res://scripts/core/settings.gd").new()
	add_child(again)
	var cfg := ConfigFile.new()
	cfg.load(settings.PATH)
	check("rays: remembered for the card, the choice saved, no default written down", cfg.has_section_key("machine", Settings.SLOW_KEY) and cfg.get_value("settings", "sun_shadows") == 2
			and not cfg.has_section_key("settings", "ambient_shade") and again.get_value(&"sun_shadows") == 2)
	again.queue_free()
	var stand_in := menu.scene
	menu.scene = Node.new()  # no USED_SETTINGS: every setting is this scene's, for Reset in the menu
	settings.rays = true
	menu._reset()
	menu.scene.free()
	menu.scene = stand_in
	cfg = ConfigFile.new()
	cfg.load(settings.PATH)
	check("rays: Reset brings them back and forgets the rest", settings.get_value(&"ambient_shade") == 2 and settings.get_value(&"sun_shadows") == 1
			and not cfg.has_section("machine") and not cfg.has_section_key("settings", "sun_shadows"))
