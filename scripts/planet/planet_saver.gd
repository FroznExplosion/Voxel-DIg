class_name PlanetSaver
extends Node

## The planet's save file (Docs/PlanetPlan.md section 20): loaded when the scene starts, written a while after
## something was changed (on a thread), on F8, and when the scene ends. In it: every edit, the water, the
## pieces still falling, where the player is. Shift + F9, twice: a new planet; the old one's file is kept.
##
## Test windows, headless runs and runs with flags never read or write the player's save. `--save=PATH`
## gives a run a file of its own; `--save` alone turns saving on in a run with other flags.

const TEST_WINDOW := preload("res://scripts/core/test_window.gd")  ## the script: its function is static
const EVERY_S := 20.0  ## after a change, at the soonest since the last save
const BUSY_SHARE := 20.0  ## ... and this many times what the last save took to write
const NOTE_S := 5.0
const NEW_PLANET_S := 3.0

var scene: PlanetScene
var path := ""  ## "": this run saves nothing
var note := ""  ## for the scene's text
var loaded: VoxelPlanetSave  ## what was read, until it is given out (null: a new planet)
var state := {}  ## the loaded scene's own part
var saves := 0  ## written so far
var last: Dictionary = {}  ## the last save's stats

var leaving := false  ## this save is the one a player who flies away leaves

var _dirty := false
var _asked := false
var _last_ms := 0
var _water: VoxelWater  ## asked for a copy
var _save: VoxelPlanetSave
var _task := -1
var _written := false
var _note_until := 0
var _new_until := 0


## The player's own game: no test, no flags.
static func players_own() -> bool:
	return OS.get_cmdline_user_args().is_empty() and DisplayServer.get_name() != "headless" and not TEST_WINDOW.is_test_window()


## Which file this run uses.
func choose_path() -> void:
	var own := ""
	var on := players_own()
	for a in OS.get_cmdline_user_args():
		if a == "--save":
			on = not TEST_WINDOW.is_test_window()
		elif a.begins_with("--save="):
			own = a.trim_prefix("--save=")
	path = _file_of(own, on)
	if path == "":
		print("[planet] this run is not saved (a test, or flags without --save)")


## The file a run was given (--save=FILE).
static func runs_own() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--save="):
			return a.trim_prefix("--save=")
	return ""


static func _file_of(own: String, on: bool) -> String:
	if own != "" and PlanetBodies.theme != PlanetBodies.HOME:  # a run's own file: one a planet
		own = own.get_basename() + "_%s." % PlanetBodies.code() + own.get_extension()
	return own if own != "" else ("user://%s.save" % PlanetBodies.save_name() if on else "")


## For the next planet.
func start_anew() -> void:
	if _task >= 0:
		_land_task()
	leaving = false
	path = ""
	loaded = null
	state = {}
	last = {}
	_dirty = false
	_asked = false
	_water = null
	_save = null


## The file with what the player carries, whichever planet they are at.
func player_path() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--save="):
			return a.trim_prefix("--save=").get_basename() + "_player.dat"
	return "user://player.dat" if path != "" else ""


func _write_player() -> void:
	var to := player_path()
	if path == "" or to == "" or scene.items == null:
		return
	var f := FileAccess.open(to + ".new", FileAccess.WRITE)
	if f == null:
		return
	f.store_buffer(var_to_bytes(scene.items.carried()))
	f.close()
	if f.get_error() == OK or FileAccess.get_file_as_bytes(to + ".new").size() > 8:
		DirAccess.rename_absolute(to + ".new", to)


func _read_player() -> Dictionary:
	var at := player_path()
	if at == "" or not FileAccess.file_exists(at):
		return {}
	var bytes := FileAccess.get_file_as_bytes(at)
	var v: Variant = bytes_to_var(bytes) if bytes.size() >= 8 else null
	return v if v is Dictionary else {}


## Read the save, if there is one.
func read() -> void:
	choose_path()
	if path == "":
		return
	var s := VoxelPlanetSave.new()
	match s.read(path, PlanetBodies.seed_):
		VoxelPlanetSave.LOADED:
			loaded = s
			var v: Variant = bytes_to_var(s.get_state())
			state = v if v is Dictionary else {}
			last = s.get_stats()
			if last.previous:
				say("The last save was missing or damaged: this is the one before it.", 20.0)
			print("[planet] loaded %s: %d edits, %d falling pieces, %d columns of water, %.1f kB, read in %.0f ms" % [
					path, last.edits, last.bodies, last.water_columns, last.file_bytes / 1024.0, last.read_ms])
		VoxelPlanetSave.BROKEN:
			say("The save was damaged and could not be read. It is kept beside the new one, as .bad.", 60.0)
			push_warning("PlanetSaver: %s is damaged; kept as .bad" % path)
		VoxelPlanetSave.NEWER, VoxelPlanetSave.OTHER_PLANET:
			say("The save is from a newer version or another planet. It is left alone, and nothing is saved now.", 1e6)
			push_warning("PlanetSaver: %s is from a newer version or another planet; not saving" % path)
			path = ""
	_last_ms = Time.get_ticks_msec()


## The area whose grid the saved water and pieces are on (-1: none).
func saved_area() -> int:
	var a := int(state.get("area", -1))
	return a if a >= 0 and a < scene.areas.size() else -1


## The view, before the rings are built around it.
func give_view() -> void:
	if state.has("position"):
		scene.camera.set_view(state.position, state.heading, state.pitch)
		scene.camera.speed_scale = state.get("speed_scale", 1.0)


## The pieces and the water, once the rings are there.
func give_world() -> void:
	if loaded == null:
		return
	var n := loaded.give_bodies(scene.physics)
	if n < int(last.bodies) or not loaded.give_water(scene.water):
		push_error("PlanetSaver: not all of the save could be put back")
	loaded = null


## The walker and the tool.
func give_player() -> void:
	scene.tool.size_index = clampi(int(state.get("size_index", scene.tool.size_index)), 0, PlanetTool.SIZES.size() - 1)
	scene.mined = state.get("mined", {})
	if state.has("items"):
		scene.items.restore(state.items)
	var carried := _read_player()
	if not carried.is_empty():
		scene.items.carry(carried)
	if state.has("items"):
		pass
	elif int(state.get("bucket_units", 0)) > 0:  # saved before there were items: the kit's bucket
		scene.tool.bucket_units = int(state.bucket_units)
	if state.get("walking", false):
		scene.walker.place(state.feet)
		scene.camera.move_enabled = false


func _state() -> PackedByteArray:
	var cam := scene.camera
	# Before the player's things travelled with them each planet had its own: kept as they were.
	var old: Variant = state.get("items_before_space", state.get("items") if not state.get("travels", false) and not state.is_empty() else null)
	var at := cam.global_position
	var heading := cam.get_heading()
	var pitch := cam.get_pitch()
	if leaving or cam.space:  # the next time by the menu: over it, not where the player left it in space
		at = at.normalized() * scene.planet.get_radius() * 2.0
		heading = at.cross(Vector3(0.3, 1.0, 0.2)).normalized()
		pitch = -1.2
	return var_to_bytes({
		"travels": true,
		"items_before_space": old,
		"area": scene.area,
		"position": at,
		"heading": heading,
		"pitch": pitch,
		"speed_scale": cam.speed_scale,
		"walking": scene.walker.active,
		"feet": scene.walker.feet,
		"size_index": scene.tool.size_index,
		"items": scene.items.to_save(),
		"mined": scene.mined,
	})


## Something worth saving happened.
func changed() -> void:
	_dirty = true


func save_soon() -> void:
	if path == "":
		say("This run is not saved.")
		return
	_asked = true


func say(what: String, seconds := NOTE_S) -> void:
	note = what
	_note_until = Time.get_ticks_msec() + int(seconds * 1000.0)


func is_saving() -> bool:
	return _asked or _water != null or _task >= 0


## Once a frame, after the simulations.
func frame() -> void:
	var now := Time.get_ticks_msec()
	if note != "" and now > _note_until:
		note = ""
	if path == "":
		return
	if _task >= 0:
		if WorkerThreadPool.is_task_completed(_task):
			_land_task()
		return
	if _water == null:
		var every := maxf(EVERY_S * 1000.0, BUSY_SHARE * float(last.get("write_ms", 0.0)))
		if not (_asked or (_dirty and now - _last_ms > every)):
			return
	if not scene._import_from.is_empty():
		_water = null  # after a jump: the water is on its way to the new rings
		return
	if _water != scene.water:
		_water = scene.water
		_water.begin_save()
	elif _water.is_save_ready():
		_water = null
		if _capture():
			_dirty = false
			_task = WorkerThreadPool.add_task(_write, false, "save the planet")


func _capture() -> bool:
	_save = VoxelPlanetSave.new()
	return _save.capture(PlanetBodies.seed_, scene.edits, scene.water, scene.physics, _state())


func _write() -> void:
	_written = _save.write(path)


func _land_task() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	_last_ms = Time.get_ticks_msec()
	if _written:
		_write_player()
		if scene.space != null and scene.space.belt != null:
			scene.space.belt.save()
		if scene.space != null and players_own():
			Space.write()
		saves += 1
		last = _save.get_stats()
		if _asked:
			say("Saved.")
	else:
		_dirty = true
		say("SAVING FAILED: %s could not be written. It is tried again." % ProjectSettings.globalize_path(path), 60.0)
		push_error("PlanetSaver: %s could not be written" % path)
	_asked = false
	_save = null


## Saved here and now (the scene ends). Returns whether it was written.
func save_now() -> bool:
	if path == "" or scene.world == null:
		return false
	if _task >= 0:
		_land_task()
	scene._finish_import()
	scene.items.close()  # what the mouse holds goes back
	scene.finish_digs()
	scene._sync_masks()
	scene.water.finish_save()
	_water = null
	if not _capture():
		return false
	_write()
	_land_task()
	return _written


func _exit_tree() -> void:
	if save_now():
		print("[planet] saved %s: %d edits, %.1f kB in %.0f ms" % [path, last.edits, last.file_bytes / 1024.0, last.write_ms])


func _unhandled_key_input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo() or scene.camera.scripted:
		return
	var k := event as InputEventKey
	if k.keycode == KEY_F8:
		save_soon()
	elif k.keycode == KEY_F9 and k.shift_pressed:
		if path == "":
			say("This run is not saved.")
		elif Time.get_ticks_msec() < _new_until:
			new_planet()
		else:
			_new_until = Time.get_ticks_msec() + int(NEW_PLANET_S * 1000.0)
			say("Shift + F9 again: start a new planet. This one's file is kept.", NEW_PLANET_S)


## The planet as it was made. This one is saved and its file set aside, with the time in its name.
func new_planet() -> void:
	if not save_now():
		say("This planet could not be saved, so it stays.")
		return
	var aside := "%s_%s.%s" % [path.get_basename(), Time.get_datetime_string_from_system().replace(":", "-"), path.get_extension()]
	if DirAccess.rename_absolute(path, aside) != OK:
		say("This planet's file could not be set aside, so it stays.")
		return
	if FileAccess.file_exists(path + ".bak"):
		DirAccess.rename_absolute(path + ".bak", aside + ".bak")
	print("[planet] a new planet; the old one is %s" % aside)
	path = ""
	get_tree().reload_current_scene.call_deferred()
