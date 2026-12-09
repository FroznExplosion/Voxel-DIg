class_name RingScene
extends Node3D

## The Phase 1 scene: the generated terrain drawn through the LOD rings (Docs/Phase1Plan.md).
## Rings build on worker threads; each frame the main thread moves them with the camera, commits
## finished sectors within a time budget and packs uploads under a byte cap (D4, D6). F1 overlay as
## in the test scene; debug view "Rings" colours each pixel by the ring it came from.
##
## The player walks on the terrain (PlayerController, VoxelPhysics: our own Jolt world); V toggles
## no-clip flight.
##
## Passes (flags after `--`): `--fly` runs tools/shots/fly_pass.gd (the Phase 1 gate flight),
## `--walk` runs tools/shots/walk_pass.gd (the player walking, with timings). `--gpu-gen` generates
## rings 1+ on the GPU (Docs/GpuGenPlan.md step 3; ring 0 stays on the CPU).

const RINGS := 8
const SEED := 7
## Main-thread budgets per frame (D6): ms of sector commits, bytes of uploads. Larger while loading.
const COMMIT_MS_PLAY := 2.0
const COMMIT_MS_LOADING := 12.0
const UPLOAD_CAP_PLAY := 1 << 20
const UPLOAD_CAP_LOADING := 64 << 20
## GPU-generated sectors per frame (GPU generation only): ~0.007 ms of GPU each (gpu_ring_probe).
const GPU_SECTORS_PLAY := 128
const GPU_SECTORS_LOADING := 2048

@onready var camera: FreeFlyCamera = $Camera
@onready var sun: DirectionalLight3D = $Sun

var world: VoxelRings  ## named `world` so the F1 overlay reads its stats
var renderer: VoxelRenderer
var physics: VoxelPhysics
var player: PlayerController
var overlay: DebugOverlay
var loading := true
var measuring := false
var load_ms := 0.0
var _t0 := 0


func _ready() -> void:
	_t0 = Time.get_ticks_msec()
	world = VoxelRings.new()
	if "--gpu-gen" in OS.get_cmdline_user_args():
		world.gpu_from_ring = 1
	world.gpu_sectors_per_frame = GPU_SECTORS_LOADING
	world.create(RINGS, SEED, 0)
	renderer = VoxelRenderer.new()
	renderer.set_rings(world)
	var comp := Compositor.new()
	comp.compositor_effects = [renderer]
	camera.compositor = comp
	camera.far = 8000.0
	camera.speed = 15.0
	var ground := world.terrain_height(0.0, 0.0)
	camera.look_from(Vector3(0.0, ground + 1.65, 0.0), Vector3(200.0, ground, 300.0))
	physics = VoxelPhysics.new()
	physics.create(world)
	player = PlayerController.new()
	player.name = "Player"
	add_child(player)
	player.setup(camera, physics)
	player.spawn(Vector3(0.0, ground + 0.1, 0.0))

	overlay = DebugOverlay.new()
	overlay.scene = self
	add_child(overlay)
	Settings.changed.connect(_on_setting)
	for def in Settings.all_defs():
		_on_setting(def["id"], Settings.get_value(def["id"]))
	if "--fly" in OS.get_cmdline_user_args():
		_start_pass("res://tools/shots/fly_pass.gd")
	elif "--walk" in OS.get_cmdline_user_args():
		_start_pass("res://tools/shots/walk_pass.gd")


func _start_pass(path: String) -> void:
	var script := load(path) as GDScript
	if script == null or not script.can_instantiate():
		push_error("pass %s failed to load" % path)
		get_tree().quit(1)
		return
	var p: Node = script.new()
	p.scene = self
	add_child(p)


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
		&"fog":
			var env: Environment = $WorldEnvironment.environment
			env.fog_enabled = int(value) > 0
			env.fog_density = [0.0, 0.0003, 0.00045][int(value)]


func _process(delta: float) -> void:
	player.tick(delta)
	var dir := sun.global_transform.basis.z.normalized()
	renderer.set_lighting(dir, sun.light_color * sun.light_energy, Color(0.36, 0.44, 0.58), Color(0.2, 0.18, 0.16))
	world.update(camera.global_position, COMMIT_MS_LOADING if loading else COMMIT_MS_PLAY,
			UPLOAD_CAP_LOADING if loading else UPLOAD_CAP_PLAY)
	if loading and world.is_settled():
		loading = false
		world.gpu_sectors_per_frame = GPU_SECTORS_PLAY
		load_ms = Time.get_ticks_msec() - _t0
		print("[rings] all %d rings built and uploaded after %.0f ms" % [RINGS, load_ms])
