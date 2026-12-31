class_name RayWatch
extends Node

## Watches whether the graphics card keeps up with ray-traced lighting that is on by default (Settings.rays): a
## dedicated card can still be too slow for it. When the voxel passes take more than LIMIT_MS of a frame while somebody
## plays, rays go off, once, and stay off by default for this card (Settings.drop_rays; Options, Reset, tries again).
## What somebody chose in the menu is left alone. It reads the times the renderer already takes, ten times a second.

## Of the 16.7 ms of a frame at 60 fps: what is left is for Godot's own passes, FSR2 the most of them (1.5-3 ms).
const LIMIT_MS := 13.0
const EVERY := 0.1
## Looks it is judged on (their median): 8 s of play. A stall, a view into the ground or a window dragged is not enough.
const LOOKS := 80
const HALF_LOOKS := 40
## The autoload's script: its static functions are called on the script, not the autoload node.
const TEST_WINDOW := preload("res://scripts/core/test_window.gd")
const PASSES := ["march", "objects", "sky", "ambient", "shadow", "lamp", "water", "planet", "composite"]

var scene: Node  ## the RingScene or PlanetScene
var _wait := 0.0
var _ms: Array[float] = []


func _ready() -> void:
	if DisplayServer.get_name() == "headless" or TEST_WINDOW.is_test_window():
		set_process(false)


func _process(delta: float) -> void:
	_wait += delta
	if _wait < EVERY:
		return
	_wait = 0.0
	if not Settings.has_default_rays() or ("loading" in scene and scene.loading) or scene.camera.scripted or not get_window().has_focus():
		_ms.clear()  # a menu, a pass, a window in the background: not play
		return
	if look(voxel_ms(scene.renderer.get_stats())):
		print("[ray watch] ray-traced lighting off by default: this graphics card is too slow for it (over %.0f ms a frame)" % LIMIT_MS)
		Settings.drop_rays(true)


## What the voxel passes took of a frame.
static func voxel_ms(stats: Dictionary) -> float:
	var ms := 0.0
	for p: String in PASSES:
		ms += float(stats.get(p + "_gpu_ms", 0.0))
	return ms


## One more frame time; true when the last LOOKS of them say the card is too slow.
func look(ms: float) -> bool:
	_ms.append(ms)
	if _ms.size() < LOOKS:
		return false
	var a := _ms.duplicate()
	a.sort()
	_ms = _ms.slice(HALF_LOOKS)
	return a[HALF_LOOKS] > LIMIT_MS
