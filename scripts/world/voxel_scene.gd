class_name VoxelScene
extends Node3D

## The Phase 0 test scene (Handoff-Phase0.md 4.5): the CPU-generated test world drawn by the C++
## VoxelRenderer, a free-fly camera, the F1 overlay, a Godot test cube half sunk in the ground (it
## must occlude and be occluded by voxels), and the settings scaffold applied at runtime.
##
## Passes (flags after `--`): `--bench` runs the fixed camera shots of tools/shots/bench_pass.gd
## and quits; `--sweep` compares march switches (tools/shots/march_sweep.gd). A pass never saves settings.

## March switches always on (Docs/MarchExperiments.md, measured 2026-12-06): exposed faces only (1),
## column height skip (2), node cache (32), int64 masks (16, used only if the device has them),
## specialised pipelines (64). The far LOD (4) is the far_lod setting.
const MARCH_FLAGS := 1 | 2 | 16 | 32 | 64
const MARCH_FLAG_LOD := 4

## Upload byte cap per frame (D2): large while loading, small in play.
const UPLOAD_CAP_LOADING := 64 << 20
const UPLOAD_CAP_PLAY := 2 << 20

@onready var camera: FreeFlyCamera = $Camera
@onready var sun: DirectionalLight3D = $Sun
@onready var test_cube: MeshInstance3D = $TestCube

## The settings _on_setting applies here: the options menu (Esc) shows these.
const USED_SETTINGS := [&"render_scale", &"upscaler", &"step_cap", &"debug_view", &"far_lod", &"fly_max_speed", &"vsync", &"max_fps"]

var world: VoxelWorld
var renderer: VoxelRenderer
var overlay: DebugOverlay
var options: OptionsMenu
var info: Dictionary
var loading := true
var measuring := false
var load_ms := 0.0
var _load_t0 := 0


func _ready() -> void:
	_load_t0 = Time.get_ticks_msec()
	world = VoxelWorld.new()
	var gen_ms := world.generate_test_world(7, OS.get_processor_count())
	info = world.get_test_world_info()
	world.auto_gpu_capacity(1.3)
	print("[scene] test world generated in %.0f ms; GPU pools %.0f MB" % [gen_ms, world.get_gpu_capacity().total_bytes / 1e6])

	renderer = VoxelRenderer.new()
	renderer.set_world(world)
	var comp := Compositor.new()
	comp.compositor_effects = [renderer]
	camera.compositor = comp

	var vs := world.get_voxel_size()
	var spawn: Vector3 = Vector3(info.spawn) * vs
	var building_mid: Vector3 = (Vector3(info.building_lo) + Vector3(info.building_hi)) * 0.5 * vs
	camera.look_from(spawn, Vector3(building_mid.x, spawn.y - 2.0, building_mid.z))
	# The test cube: 1 m, half in the ground 6 m in front of the spawn point, so voxels hide its
	# lower half and it hides the ground behind it.
	var fwd := -camera.global_transform.basis.z
	fwd.y = 0.0
	var at := spawn + fwd.normalized() * 6.0
	test_cube.global_position = Vector3(at.x, _ground_height(at), at.z)

	overlay = DebugOverlay.new()
	overlay.scene = self
	add_child(overlay)
	options = OptionsMenu.new()
	options.scene = self
	add_child(options)

	Settings.changed.connect(_on_setting)
	for def in Settings.all_defs():
		_on_setting(def["id"], Settings.get_value(def["id"]))

	if "--sweep" in OS.get_cmdline_user_args():
		_start_pass("res://tools/shots/march_sweep.gd")
	if "--bench" in OS.get_cmdline_user_args():
		_start_pass("res://tools/shots/bench_pass.gd")


## A pass that fails to load must not leave a window idling on the user's machine: quit.
func _start_pass(path: String) -> void:
	var script := load(path) as GDScript
	if script == null or not script.can_instantiate():
		push_error("pass %s failed to load" % path)
		get_tree().quit(1)
		return
	var p: Node = script.new()
	p.scene = self
	add_child(p)


## Top of the ground (metres) at a world position, from the CPU world (no renderer read-back).
func _ground_height(p: Vector3) -> float:
	var vs := world.get_voxel_size()
	var x := int(p.x / vs)
	var z := int(p.z / vs)
	for y in range(world.get_size_voxels().y - 1, -1, -1):
		if world.get_voxel(Vector3i(x, y, z)) != 0:
			return (y + 1) * vs
	return 0.0


func _on_setting(id: StringName, value: Variant) -> void:
	match id:
		&"render_scale":
			get_viewport().scaling_3d_scale = float(value)
		&"upscaler":
			get_viewport().scaling_3d_mode = int(value) as Viewport.Scaling3DMode
		&"step_cap":
			renderer.set_step_cap(int(value))
		&"debug_view":
			renderer.set_debug_view(int(value))
		&"far_lod":
			renderer.set_march_flags(MARCH_FLAGS | (MARCH_FLAG_LOD if int(value) == 1 else 0))


func _process(_delta: float) -> void:
	var dir := sun.global_transform.basis.z.normalized()  # towards the sun
	var e := sun.light_energy
	renderer.set_lighting(dir, sun.light_color * e, Color(0.36, 0.44, 0.58), Color(0.2, 0.18, 0.16))
	world.pack_uploads(UPLOAD_CAP_LOADING if loading else UPLOAD_CAP_PLAY)
	if loading and world.get_dirty_sector_count() == 0:
		loading = false
		load_ms = Time.get_ticks_msec() - _load_t0
		print("[scene] world uploaded; ready after %.0f ms" % load_ms)
