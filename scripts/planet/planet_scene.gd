class_name PlanetScene
extends Node3D

## The planet (Docs/PlanetPlan.md): a 2 km cubed-sphere world you can fly around and leave for space.
## Step 2: the planet from afar, its height map traced by the renderer's planet pass, the sea and the
## atmosphere (the sky shader past it). The camera starts in orbit; fly down to the ground.
##
## Passes (flags after `--`): `--planet-shots` runs tools/shots/planet_pass.gd (pictures from orbit to
## the ground, with the planet pass's GPU time).

const SEED := 7
const MAP_SIZE := 1024
const SUN_DIR := Vector3(0.62, 0.45, 0.64)
const SUN_COLOR := Color(1.0, 0.96, 0.9)
const SKY_COLOR := Color(0.38, 0.46, 0.6)
const GROUND_COLOR := Color(0.22, 0.2, 0.18)

@onready var camera: PlanetCamera = $Camera
@onready var sun: DirectionalLight3D = $Sun
@onready var environment: WorldEnvironment = $WorldEnvironment

var planet: VoxelPlanet
var renderer: VoxelRenderer
var _hud: Label
var _hud_accum := 0.0


func _ready() -> void:
	if TestWindow.is_test_window():
		TestWindow.use_default_settings()
	planet = VoxelPlanet.new()
	var ms := planet.create(SEED, MAP_SIZE)
	print("[planet] height map %d x %d a face, baked in %.0f ms; highest ground %.0f m over the sea" % [
			MAP_SIZE, MAP_SIZE, ms, planet.get_max_height()])
	renderer = VoxelRenderer.new()
	renderer.set_planet(planet)
	var sun_dir := SUN_DIR.normalized()
	renderer.set_lighting(sun_dir, SUN_COLOR, SKY_COLOR, GROUND_COLOR)
	sun.look_at_from_position(Vector3.ZERO, -sun_dir, Vector3.UP if absf(sun_dir.y) < 0.99 else Vector3.RIGHT)
	var sky_mat := environment.environment.sky.sky_material as ShaderMaterial
	sky_mat.set_shader_parameter("sun_dir", sun_dir)
	sky_mat.set_shader_parameter("planet_radius", planet.get_radius())
	var comp := Compositor.new()
	comp.compositor_effects = [renderer]
	camera.compositor = comp
	camera.planet = planet
	camera.near = 0.05
	camera.far = 60000.0
	# In orbit over the day side, the terminator in view.
	var from := (sun_dir + Vector3(-0.9, 0.3, 0.2)).normalized() * 7000.0
	camera.look_from(from, Vector3.ZERO)

	var hud_layer := CanvasLayer.new()
	hud_layer.layer = 90
	add_child(hud_layer)
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 14)
	_hud.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	_hud.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	_hud.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hud.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 10)
	hud_layer.add_child(_hud)
	if "--planet-shots" in OS.get_cmdline_user_args():
		var pass_node: Node = load("res://tools/shots/planet_pass.gd").new()
		pass_node.set("scene", self)
		add_child(pass_node)


func _process(delta: float) -> void:
	_hud_accum += delta
	if _hud_accum < 0.2:
		return
	_hud_accum = 0.0
	_hud.visible = not TestWindow.hands_off
	var st: Dictionary = renderer.get_stats()
	var p := camera.global_position
	_hud.text = "%.0f m over the ground (%.0f m from the centre), %.0f m/s, face %d\n%.0f fps, planet pass %.2f ms GPU" % [
			camera.altitude, p.length(), camera.speed, planet.face_of(p), Engine.get_frames_per_second(), float(st.get("planet_gpu_ms", 0.0))]
