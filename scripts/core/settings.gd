extends Node

## The settings scaffold (Handoff-Phase0.md 4.5): render scale, upscaler, step cap, debug view,
## far LOD, fog, terrain generation.
##
## Every setting is a runtime switch (SystemDesign.md 11). Values live in memory; `set_value(id, v)`
## changes one and tells listeners. Only `set_value(id, v, true)` writes user://settings.cfg, and
## tests never call that form: a test window runs on the defaults (TestWindow.use_default_settings),
## so a gate's numbers never depend on what somebody chose in a menu (brickcity's rule).

signal changed(id: StringName, value: Variant)

const MAX_FPS := [0, 30, 45, 60, 90, 120, 144]

const PATH := "user://settings.cfg"

## id -> definition. `options` (when present) names the values of an int setting.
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
	{"id": &"debug_view", "default": 0, "options": ["Shaded", "Steps", "Normals", "Depth", "Albedo", "Motion", "Rings", "Shadow", "Ambient"],
		"doc": "The voxel renderer's output: shaded, step-count heat map, normals, linear depth, albedo. Shadow (with sun shadows on): white in the sun, red in a shadow, blue facing away from the sun. Ambient (with ambient shade on): how much of the ambient light is left, white all of it."},
	{"id": &"sun_shadows", "default": 1, "options": ["Off", "Hard", "Soft"],
		"doc": "The ground, what is built on it and loose pieces cast sun shadows, as far as the voxels reach: from each sunlit pixel a ray is walked through the voxels towards the sun (Docs/Handoff-SunShadows.md). Soft: edges blur with the distance from what casts them, as the real sun's do; it needs the FSR2 upscaler, without it the shadows are hard."},
	{"id": &"ambient_shade", "default": 1, "options": ["Off", "Corners", "Corners and sky"],
		"doc": "Where voxels keep the light of the sky from each other (Docs/Handoff-Lighting.md). Corners: a little shade where voxels meet, near you. Corners and sky: caves, overhangs, rooms and pits also get darker the less open sky they see, by a ray from every fourth pixel each frame or two."},
	{"id": &"terrain_gen", "default": 1, "options": ["CPU", "GPU"],
		"doc": "Who generates LOD rings 1+ (ring 0, which physics reads, is always generated on the CPU): CPU workers with uploads, or compute passes on the GPU within a per-frame budget (Docs/GpuGenPlan.md). Switching rebuilds the rings (about a second)."},
	{"id": &"ring1_caves", "default": 1, "options": ["Off", "Near the surface"],
		"doc": "Caves in LOD ring 1 (25-50 m away): tunnels in the top 5 m, so entrances show from afar. Ring 0 always has every cave. Switching rebuilds the rings."},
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

var _values := {}


func _ready() -> void:
	for def in DEFS:
		_values[def["id"]] = def["default"]
	var cfg := ConfigFile.new()
	if cfg.load(PATH) == OK:
		for def in DEFS:
			var id: StringName = def["id"]
			if cfg.has_section_key("settings", String(id)):
				_values[id] = cfg.get_value("settings", String(id))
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


func all_defs() -> Array:
	return DEFS


func default_of(id: StringName) -> Variant:
	for def in DEFS:
		if def["id"] == id:
			return def["default"]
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
		var cfg := ConfigFile.new()
		cfg.load(PATH)
		cfg.set_value("settings", String(id), value)
		cfg.save(PATH)
