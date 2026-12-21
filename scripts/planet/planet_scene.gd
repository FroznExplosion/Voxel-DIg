class_name PlanetScene
extends Node3D

## The planet (Docs/PlanetPlan.md): a 2 km cubed-sphere world you can fly around and leave for space.
## Afar, its height map traced by the renderer's planet pass, the sea and the atmosphere (the sky shader
## past it). Near the ground, 5 cm voxels: the LOD rings on the grid of the cube face under the camera
## (its home face), drawn by the curved march; past a margin beyond that face's edge the rings are
## built again on the next face. The camera starts in orbit; fly down to the ground. V: walk on the
## ground under the camera (PlanetWalker) or fly again; with the mouse captured the left button digs and
## the right builds (PlanetTool; Ctrl + wheel: size). Edits are kept here in world metres and played
## into every new set of rings (a jump, or a new home face), mapped through that face's grid.
##
## Passes (flags after `--`): `--planet-shots` runs tools/shots/planet_pass.gd (pictures from orbit to
## the ground, with the planet pass's GPU time).

const SEED := 7
const MAP_SIZE := 1024
const SUN_DIR := Vector3(0.62, 0.45, 0.64)
const SUN_COLOR := Color(1.0, 0.96, 0.9)
const SKY_COLOR := Color(0.38, 0.46, 0.6)
const GROUND_COLOR := Color(0.22, 0.2, 0.18)
const RINGS := 8
## The rings move to the next face once the camera is this far past the home face's edge (in face
## coordinates t: 0.04 is ~60 m at the sea's radius), so walking along an edge does not rebuild them.
const FACE_MARGIN := 0.04
const COMMIT_MS_PLAY := 2.0
const COMMIT_MS_LOADING := 12.0
const UPLOAD_CAP_PLAY := 1 << 20
const UPLOAD_CAP_LOADING := 64 << 20
## A jump of more than this in a frame (a teleport) builds the rings anew: they move a sector a step,
## so following a long jump would take hundreds of moves.
const JUMP_REBUILD_M := 300.0

@onready var camera: PlanetCamera = $Camera
@onready var sun: DirectionalLight3D = $Sun
@onready var environment: WorldEnvironment = $WorldEnvironment

var planet: VoxelPlanet
var renderer: VoxelRenderer
var world: VoxelRings  ## the rings on the home face (named `world` as in the ring scene)
var home_face := -1
var face_switches := 0
var _built_ms := 0.0  ## when the current rings were created
var _last_cam := Vector3.ZERO
var edits: Array = []  ## [centre: Vector3 (world metres), radius, mode, value] per edit, in order
var walker: PlanetWalker
var tool: PlanetTool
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
	_build_rings(planet.face_of(camera.global_position))

	walker = PlanetWalker.new()
	walker.name = "Walker"
	walker.scene = self
	add_child(walker)
	tool = PlanetTool.new()
	tool.name = "Tool"
	tool.scene = self
	add_child(tool)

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


## The rings on face `f`'s grid (any rings before go: their edits are not carried over yet).
func _build_rings(f: int) -> void:
	world = VoxelRings.new()
	world.set_planet_face(f)
	world.set_gpu_from_ring(1)
	world.create(RINGS, SEED, 0)
	for e in edits:
		world.edit_sphere(e[0], e[1], e[2], e[3])
	renderer.set_rings(world)
	home_face = f
	_built_ms = Time.get_ticks_msec()


## Past the margin beyond the home face's edge: the face under the camera becomes home.
func _check_face() -> void:
	var p := camera.global_position
	var g := planet.to_grid(home_face, p)
	var lim := (1.0 + FACE_MARGIN) * 32768.0
	if is_nan(g.x) or absf(g.x) > lim or absf(g.z) > lim:
		var f := planet.face_of(p)
		if f != home_face:
			face_switches += 1
			print("[planet] home face %d -> %d" % [home_face, f])
			_build_rings(f)


## A sphere edit (mode 0 carve, 1 fill, 2 paint), kept for the rings built after this one.
func edit_sphere(centre: Vector3, radius: float, mode: int, value: int) -> void:
	edits.append([centre, radius, mode, value])
	world.edit_sphere(centre, radius, mode, value)


## Walk (true) on the ground under the camera, or fly (false) from where the walker is.
func set_walking(on: bool) -> void:
	if on:
		var d := camera.global_position.normalized()
		walker.place(d * (planet.surface_radius(d) + 0.02))
		camera.move_enabled = false
	else:
		walker.active = false
		camera.move_enabled = true


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_V and not camera.scripted:
		set_walking(not walker.active)


func is_settled() -> bool:
	return world != null and world.is_settled()


func _process(delta: float) -> void:
	var p_now := camera.global_position
	if p_now.distance_to(_last_cam) > JUMP_REBUILD_M:
		_build_rings(planet.face_of(p_now))
	_last_cam = p_now
	_check_face()
	var loading := not world.is_settled()
	world.update(camera.global_position, COMMIT_MS_LOADING if loading else COMMIT_MS_PLAY, UPLOAD_CAP_LOADING if loading else UPLOAD_CAP_PLAY)
	_hud_accum += delta
	if _hud_accum < 0.2:
		return
	_hud_accum = 0.0
	_hud.visible = not TestWindow.hands_off
	var st: Dictionary = renderer.get_stats()
	var p := camera.global_position
	var mode := "walking%s" % (" (waiting for the ground)" if walker.waiting else "") if walker.active else "flying %.0f m/s" % camera.speed
	_hud.text = "%.0f m over the ground (%.0f m from the centre), %s, face %d (rings on %d%s), dig size %.2f m\n%.0f fps, march %.2f ms, planet pass %.2f ms GPU" % [
			camera.altitude, p.length(), mode, planet.face_of(p), home_face, "" if world.is_settled() else ", building", PlanetTool.SIZES[tool.size_index],
			Engine.get_frames_per_second(), float(st.get("march_gpu_ms", 0.0)), float(st.get("planet_gpu_ms", 0.0))]
