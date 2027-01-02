extends Node

## The settings scaffold (Handoff-Phase0.md 4.5): render scale, upscaler, step cap, debug view,
## far LOD, fog, terrain generation.
##
## Every setting is a runtime switch (SystemDesign.md 11). Values live in memory; `set_value(id, v)`
## changes one and tells listeners. Only `set_value(id, v, true)` writes user://settings.cfg, and
## tests never call that form: a test window runs on the defaults (TestWindow.use_default_settings),
## so a gate's numbers never depend on what somebody chose in a menu (brickcity's rule).
##
## Ray-traced lighting (the settings with a `no_rays` value) is on by default where the graphics card can run it
## (the user's rule, 2026-12-24) and is that value elsewhere: `rays`. A choice in the menu always wins.

signal changed(id: StringName, value: Variant)

const CAVE_LIGHT := [0.15, 0.0]  ## cave_dark: VoxelRenderer.sky_floor
const CLOUDS := [0.0, 0.34, 0.55, 0.85]  ## clouds: VoxelRenderer.clouds
const GROUND_FOG := [0.0, 0.6, 1.3]  ## ground_fog: VoxelRenderer.ground_fog
const MAX_FPS := [0, 30, 45, 60, 90, 120, 144]

const PATH := "user://settings.cfg"
const SLOW_KEY := "too_slow_for_rays_2"  ## (the first one was set for fast cards that were only idling: RayWatch)
const TEST_WINDOW := preload("res://scripts/core/test_window.gd")  ## the script: its autoload comes after this one

## id -> definition. `options` (when present) names the values of an int setting. `no_rays` (when present): the
## default where the graphics card cannot run ray-traced lighting.
const DEFS := [
	{"id": &"render_scale", "default": 0.67, "min": 0.25, "max": 1.0,
		"doc": "3D render scale. Low (Legion Go) is 0.67 at 1280 x 800 output."},
	{"id": &"upscaler", "default": 2, "options": ["Bilinear", "FSR1", "FSR2"],
		"doc": "Viewport.Scaling3DMode: 0 bilinear, 1 FSR1, 2 FSR2."},
	{"id": &"step_cap", "default": 256, "min": 16, "max": 2048,
		"doc": "Most march steps per ray; past it the ray returns the sky colour (R5)."},
	{"id": &"far_lod", "default": 0, "options": ["Off", "On"],
		"doc": "Past ~40 m a non-empty 20 cm leaf (past ~160 m an 80 cm brick) is drawn as one block: faster, slightly chunkier far away (MarchExperiments.md, switch L)."},
	{"id": &"fog", "default": 2, "options": ["Off", "Light", "Normal"],
		"doc": "Distance haze (Godot Environment fog, matched by the voxel march). It also hides the edge of the farthest LOD ring."},
	{"id": &"debug_view", "default": 0, "options": ["Shaded", "Steps", "Normals", "Depth", "Albedo", "Motion", "Rings", "Shadow", "Ambient", "Bounce light"],
		"doc": "The voxel renderer's output: shaded, step-count heat map, normals, linear depth, albedo. Shadow (with sun shadows on): white in the sun, red in a shadow, blue facing away from the sun. Ambient (with ambient shade on): how much of the ambient light is left, white all of it. Bounce light (the planet): the light sunlit ground throws on what is around it, as a share of the ambient light in the open."},
	{"id": &"sun_shadows", "default": 1, "no_rays": 0, "options": ["Off", "Hard", "Soft"],
		"doc": "The ground, what is built on it and loose pieces cast sun shadows, as far as the voxels reach: from each sunlit pixel a ray is walked through the voxels towards the sun (Docs/Handoff-SunShadows.md). Soft: edges blur with the distance from what casts them, as the real sun's do; it needs the FSR2 upscaler, without it the shadows are hard. By default Hard where the graphics card can run ray-traced lighting, else Off."},
	{"id": &"ambient_shade", "default": 2, "no_rays": 1, "options": ["Off", "Corners", "Corners and sky"],
		"doc": "Where voxels keep the light of the sky from each other (Docs/Handoff-Lighting.md). Corners: a little shade where voxels meet, near you. Corners and sky: caves, overhangs, rooms and pits also get darker the less open sky they see, by a ray from every fourth pixel each frame or two. By default Corners and sky where the graphics card can run ray-traced lighting, else Corners, which costs little."},
	{"id": &"cave_dark", "default": 1, "options": ["Dim", "Pitch black"],
		"doc": "What is left of the sky's light where no sky is seen: 15%, or none, the default (light the lantern with L). Needs Ambient Shade at Corners and sky; without it caves are as light as open shade."},
	{"id": &"bounce_light", "default": 1, "no_rays": 0, "options": ["Off", "On"],
		"doc": "The planet: ground in the sun throws its light, in its colour, on what is around it: pits, overhangs and cave mouths are lit by the sunlit side. The rays of Ambient Shade look on to the sun where they meet ground, so it needs that at Corners and sky. By default on where the graphics card can run ray-traced lighting."},
	{"id": &"clouds", "default": 1, "no_rays": 0, "options": ["Off", "A few", "Many", "Overcast"],
		"doc": "Clouds that drift with the wind, seen from the ground, from among them and, on the planet, from space. Their shadows run over the ground, on voxels where Sun Shadows are on. By default a few where the graphics card can run ray-traced lighting, else none."},
	{"id": &"ground_fog", "default": 1, "no_rays": 0, "options": ["Off", "Thin", "Thick"],
		"doc": "Banks of fog that lie on the ground, more of it low down and by the sea. By default thin where the graphics card can run ray-traced lighting, else none."},
	{"id": &"light_shafts", "default": 1, "no_rays": 0, "options": ["Off", "On"],
		"doc": "Shafts of light: the sun through a cave's mouth, a window or a pane of coloured glass is seen in the air under the roof, and hills and walls throw shadows into the fog. One to three rays through the voxels for every fourth pixel. By default on where the graphics card can run ray-traced lighting."},
	{"id": &"lamp", "default": 2, "no_rays": 1, "options": ["Off", "Light", "Light and shadows"],
		"doc": "The lantern you carry (L lights it and puts it out). Light: it shines through what is in its way. Light and shadows: voxels and loose pieces cast shadows in its light, by a ray from each pixel it reaches. Unlit it costs nothing. By default Light and shadows where the graphics card can run ray-traced lighting, else Light."},
	{"id": &"terrain_gen", "default": 1, "options": ["CPU", "GPU"],
		"doc": "Who generates LOD rings 1+ (ring 0, which physics reads, is always generated on the CPU): CPU workers with uploads, or compute passes on the GPU within a per-frame budget (Docs/GpuGenPlan.md). Switching rebuilds the rings (about a second)."},
	{"id": &"ring1_caves", "default": 1, "options": ["Off", "On"],
		"doc": "Caves more than 25 m away (rings 1 and 2, to 100 m; past 50 m only their mouths): a cavern's far side, and entrances seen from afar. Ring 0 always has every cave. Switching rebuilds the rings."},
	{"id": &"lod_rings", "default": 4, "options": ["4 rings (~400 m)", "5 rings (~800 m)", "6 rings (~1.6 km)", "7 rings (~3.3 km)", "8 rings (~6.5 km)"],
		"doc": "How far the terrain reaches: each LOD ring doubles the distance. Fewer rings: less GPU memory (5 rings 168 MB vs 250 MB) and shorter rays (march 4.5 vs 6.0 ms); streaming barely changes (the near rings do most of it). Switching rebuilds the rings."},
	{"id": &"sim_region", "default": 2, "options": ["Off", "128 m", "192 m", "256 m"],
		"doc": "Full-detail terrain kept on the CPU around you (collision, aiming, water): past it bodies and aiming wake sectors on demand; Off stops water (it reads its ground from here). Bigger: more memory (192 m ~110 MB) and worker time. Switching rebuilds the rings."},
	{"id": &"ring_edge", "default": 0, "options": ["Hard", "Dithered"],
		"doc": "Where one LOD ring meets the next: a hard edge, or pixels switching a sector early or late (blended by TAA; softer, a little fuzzy)."},
	{"id": &"fly_max_speed", "default": 300.0, "min": 50.0, "max": 1000.0, "step": 10.0, "slider": true,
		"doc": "Flying (no-clip): holding Shift ramps the speed up from 48 m/s to this over 3 s (m/s). Past ~100 m/s the near rings cannot keep up: the ground near you shows coarse until they catch up."},
	{"id": &"vsync", "default": 0, "options": ["On", "Off", "Adaptive"],
		"doc": "Wait for the screen's refresh. On caps at the refresh rate; the iGPU then clocks down, so F1's GPU ms reads high (not slow). Off: as fast as it goes (tearing, more heat). Adaptive: on, but a late frame shows at once."},
	{"id": &"max_fps", "default": 0, "options": ["Unlimited", "30", "45", "60", "90", "120", "144"],
		"doc": "Frame-rate limit (with vsync off, or below the refresh rate). Lower saves heat and battery on the Legion Go."},
	{"id": &"islands", "default": 1, "options": ["Off", "On"],
		"doc": "Pieces cut loose by digging fall as physics bodies (Docs/IslandPlan.md). Off: they stay floating where they were cut."},
]

## Ray-traced lighting is on by default: this machine's graphics card can run it, as far as is known.
var rays := true

var _values := {}
var _chosen := {}  ## ids somebody chose a value for (saved)


func _ready() -> void:
	var cfg := ConfigFile.new()
	var saved := cfg.load(PATH) == OK
	if DisplayServer.get_name() != "headless" and not TEST_WINDOW.is_test_window():  # tests: the same defaults on every machine
		rays = can_run_rays(RenderingServer.get_video_adapter_type(), RenderingServer.get_video_adapter_name(), str(cfg.get_value("machine", SLOW_KEY, "")))
	for def in DEFS:
		_values[def["id"]] = default_of(def["id"])
	if saved:
		for def in DEFS:
			var id: StringName = def["id"]
			if cfg.has_section_key("settings", String(id)):
				_values[id] = cfg.get_value("settings", String(id))
				_chosen[id] = true
	_apply_display(&"vsync")
	_apply_display(&"max_fps")


## Settings that belong to the window, not a scene: applied here for every scene.
func _apply_display(id: StringName) -> void:
	match id:
		&"vsync":
			var modes := [DisplayServer.VSYNC_ENABLED, DisplayServer.VSYNC_DISABLED, DisplayServer.VSYNC_ADAPTIVE]
			DisplayServer.window_set_vsync_mode(modes[clampi(int(_values[id]), 0, 2)])
		&"max_fps":
			Engine.max_fps = MAX_FPS[clampi(int(_values[id]), 0, MAX_FPS.size() - 1)]


## A dedicated card, unless it was found too slow before (`too_slow`: its name). Graphics built into the processor
## cannot: on a Radeon of 2 cores they take 23 ms a frame on the planet beside 16 for everything else.
static func can_run_rays(type: RenderingDevice.DeviceType, card: String, too_slow: String) -> bool:
	return type == RenderingDevice.DEVICE_TYPE_DISCRETE_GPU and card != too_slow


## Are there rays in the picture that nobody asked for (RayWatch: only those may be turned off)?
func has_default_rays() -> bool:
	return rays and DEFS.any(func(def: Dictionary) -> bool:
		return def.has("no_rays") and not _chosen.has(def["id"]) and _values[def["id"]] != def["no_rays"])


## This card is too slow for ray-traced lighting: off by default from now on, remembered for this card (`save`).
func drop_rays(save: bool) -> void:
	rays = false
	for def in DEFS:
		if def.has("no_rays") and not _chosen.has(def["id"]):
			set_value(def["id"], def["no_rays"])
	if save:
		var cfg := ConfigFile.new()
		cfg.load(PATH)
		cfg.set_value("machine", SLOW_KEY, RenderingServer.get_video_adapter_name())
		cfg.save(PATH)


## Back to the defaults (`ids`: of these settings), what the graphics card can run looked at afresh.
func reset(ids: Array) -> void:
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	if cfg.has_section("machine"):
		cfg.erase_section("machine")
	for id: StringName in ids:
		_chosen.erase(id)
		if cfg.has_section_key("settings", String(id)):
			cfg.erase_section_key("settings", String(id))
	cfg.save(PATH)
	if DisplayServer.get_name() != "headless" and not TEST_WINDOW.is_test_window():
		rays = can_run_rays(RenderingServer.get_video_adapter_type(), RenderingServer.get_video_adapter_name(), "")
	for id: StringName in ids:
		if get_value(id) != default_of(id):
			set_value(id, default_of(id))


func all_defs() -> Array:
	return DEFS


func default_of(id: StringName) -> Variant:
	for def in DEFS:
		if def["id"] == id:
			return def["default"] if rays else def.get("no_rays", def["default"])
	push_error("Settings: no setting %s" % id)
	return null


func get_value(id: StringName) -> Variant:
	return _values.get(id, default_of(id))


## `save` writes user://settings.cfg. Tests never pass true.
func set_value(id: StringName, value: Variant, save: bool = false) -> void:
	_values[id] = value
	_apply_display(id)
	changed.emit(id, value)
	if save:
		_chosen[id] = true
		var cfg := ConfigFile.new()
		cfg.load(PATH)
		cfg.set_value("settings", String(id), value)
		cfg.save(PATH)
