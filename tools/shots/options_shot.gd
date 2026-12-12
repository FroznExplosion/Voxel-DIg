extends Node

## The options menu (Esc), seen: once the rings are built, the menu is opened (from here: a test
## window never takes Esc) and shots/options_settings.png and options_keys.png are taken.
##     godot --path . res://scenes/rings.tscn -- --options   (worktree with override.cfg)

var scene: RingScene


func _ready() -> void:
	_run.call_deferred()


func _shot(name: String) -> void:
	for i in 10:
		await get_tree().process_frame
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	get_viewport().get_texture().get_image().save_png("res://shots/%s.png" % name)
	print("[options] shots/%s.png" % name)


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	while not scene.world.is_settled() and Time.get_ticks_msec() - t0 < 20000:
		await get_tree().process_frame
	scene.options.open()
	await _shot("options_settings")
	var scroll: ScrollContainer = scene.options.find_children("Settings", "ScrollContainer", true, false)[0]
	scroll.scroll_vertical = 100000
	await _shot("options_settings_end")
	var tabs: TabContainer = scene.options.find_children("*", "TabContainer", true, false)[0]
	tabs.current_tab = 1
	await _shot("options_keys")
	scene.options.close()
	get_tree().quit(0)
