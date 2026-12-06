extends Node

## A window nobody is at: a test run, on a machine somebody is using. Adapted from brickcity's
## scripts/core/test_window.gd, where the reasons are measured and written down (2026-10-06).
##
## A worktree that runs tests has an `override.cfg` beside its project.godot (a copy of
## tools/test_window.cfg; CLAUDE.md, "Testing"; NEVER in the main folder) with
##
##     [display]
##     window/size/no_focus=true
##
## which must be true before the window exists: a window made without it has already taken the
## keyboard. The same file makes the window a title bar asked for far off the screen, which the
## engine answers by putting it in the bottom right corner. Then, from here, for every scene:
##
##   * the window is parked off the screen, and put back whenever something moves it. It is still
##     drawn: a parked window is not a minimised one;
##   * it is never fullscreen;
##   * the mouse is never captured (FreeFlyCamera.hands_off);
##   * the settings are the defaults, in memory: never the user's saved ones, never saved.
##
## Without the setting this does nothing at all. Do not pass --resolution: the window sizes itself.

## Past any arrangement of monitors; Windows takes window coordinates up to 32767.
const PARK := Vector2i(24000, 24000)
## What a test window draws at: the Low preset's output (SystemDesign.md 11).
const SIZE := Vector2i(1280, 800)

var _sizing := 8
var _defaulted := false

## Set when this run is a test window; cameras read it before capturing the mouse.
static var hands_off := false


static func is_test_window() -> bool:
	return DisplayServer.get_name() != "headless" \
			and DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if not is_test_window():
		set_process(false)
		return
	hands_off = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_park()
	use_default_settings.call_deferred()
	_park.call_deferred()
	print("[test window] off the screen, no focus, no mouse (override.cfg: display/window/size/no_focus)")


## Run on the DEFAULT settings, not the user's. In memory only: user://settings.cfg is not written.
func use_default_settings() -> void:
	if _defaulted:
		return
	_defaulted = true
	var settings := get_node_or_null(^"/root/Settings")
	if settings == null:
		return
	for def in settings.all_defs():
		var id: StringName = (def as Dictionary)["id"]
		settings.set_value(id, settings.default_of(id), false)


func _process(_delta: float) -> void:
	_park()


func _park() -> void:
	var win := get_window()
	if win == null:
		return
	if win.mode != Window.MODE_WINDOWED:
		win.mode = Window.MODE_WINDOWED
	if win.position != PARK:
		win.position = PARK
	if _sizing > 0:
		_sizing -= 1
		if win.size != SIZE:
			win.size = SIZE
