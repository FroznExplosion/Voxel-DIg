class_name PlanetScene
extends Node3D


## The planet (Docs/PlanetPlan.md): a 2 km cubed-sphere world you can fly around and leave for space; or a smaller one, of
## another kind, or an asteroid (P; PlanetBodies, Docs/PlanetBodies.md).
## Afar, its height map traced by the renderer's planet pass, the sea and the atmosphere (the sky shader
## past it). Near the ground, 5 cm voxels: the LOD rings on the grid of the AREA the camera is in
## (section 13): 150 fixed areas, a 5 x 5 lattice on each cube face, each with its own chart (a cube
## face's grid turned to be centred on the area: square cells near its centre, under 1.5 degrees off
## square anywhere in it). Every place has the same grid every visit, so what is built there comes back
## voxel for voxel. Crossing into another area (once its centre is `switch_margin_m` nearer than the
## current one's), its rings are built out of sight by a second renderer (hidden) while the current ones
## go on being drawn, then the two swap.
##
## The camera starts in orbit; fly down to the ground (no collision). V: walk on the ground under the
## camera (PlanetWalker) or fly again; with the mouse captured the left button digs and the right
## builds, up to 2 km away (PlanetTool; Ctrl + wheel: size, to 20 m), with what the hands hold (PlayerItems, section 27). T (Shift + T: back) jumps to the next place where the
## cube's faces meet (the 12 edges, then the 8 corners: where the cube's grid was most skewed). M shows
## beacons at the cube's 8 corners (pillars from the sea floor up, labels seen through the ground: the
## corner's name, the sea's depth there and the distance to it). Edits are kept per area
## (VoxelPlanetEdits, section 19): new rings (a jump, another area) start with those within their grid's
## reach, mapped through it (the same mapping on the same grid, the same voxels), or with the log the
## area had when it was last left and what was made since.
##
## Pieces dug loose fall and settle, water flows and the sea has waves (Docs/PlanetPlan.md section 17):
## both are simulated in the current area's grid, where down is -y (VoxelPhysics, VoxelWater, one of each
## per set of rings), and taken over to the next area's at a switch. The bucket and springs: PlanetTool.
##
## The planet is saved by itself and is there again the next time (PlanetSaver, section 20). F8: save now.
##
## Passes (flags after `--`): `--planet-shots` runs tools/shots/planet_pass.gd (pictures from orbit to
## the ground, with the planet pass's GPU time).

## The autoload's script: its static functions are called on the script, not the autoload node.
const TEST_WINDOW := preload("res://scripts/core/test_window.gd")
const SEED := 7  ## (a planet made by the player has its own: PlanetBodies.seed_)
const MAP_SIZE := 1024
const SUN_DIR := Vector3(0.62, 0.45, 0.64)
const SUN_COLOR := Color(1.0, 0.96, 0.9)
const SKY_COLOR := Color(0.38, 0.46, 0.6)
const GROUND_COLOR := Color(0.22, 0.2, 0.18)
## Voxels to ~820 m; past them the smooth height map (its texels are ~3 m: rings 6 and 7, 3.2 and 6.4 m voxels, showed no
## more than it does and reached round the planet).
var rings_count := 6  ## (fewer on a smaller planet: PlanetBodies)
## The areas (Docs/PlanetPlan.md section 13): areas_per_side x areas_per_side centres on each cube face
## (~630 m apart on the sea's sphere), each with a fixed chart. The rings use the area whose centre is
## nearest the camera, switching once another's is `switch_margin_m` nearer (walking along a boundary
## does not switch back and forth; a var: the passes set 0 to switch right at a boundary).
var areas_per_side := 5  ## (fewer on a smaller planet)
var switch_margin_m := 40.0
## Shallow tunnels in ring 1 (25-50 m away), so cave entrances show from there. For the next rings built.
var ring1_caves := true
## Further than this from the current area's centre, the next area's rings take over even if not ready
## (the old rebuild: the planet's map shows until they are).
var area_hard_m := 900.0
## Frames the next chart's rings have all been whole before the swap (their last uploads and generation
## passes have run on the GPU).
const PENDING_SETTLED_FRAMES := 3
## The next chart's rings build within these while the current ones are drawn (frames stay smooth).
const COMMIT_MS_PENDING := 4.0
const UPLOAD_CAP_PENDING := 16 << 20
## The settings used here: the options menu (Esc) shows these.
const USED_SETTINGS := [&"sun_shadows", &"ambient_shade", &"cave_dark", &"bounce_light", &"clouds", &"ground_fog", &"light_shafts", &"lamp", &"debug_view", &"vsync", &"max_fps"]
const MENU_KEYS := [
	["Esc", "this menu (opening frees the mouse)"],
	["Left click", "capture the mouse (look with it)"],
	["Right button held", "look without capturing"],
	["W A S D", "move"],
	["Space / E, C / Q", "up, down (flying); Space jumps when walking"],
	["Shift, Alt", "fast, slow"],
	["Mouse wheel", "the slot in hand"],
	["Ctrl, Shift + wheel", "dig size, flying speed"],
	["V", "walk / fly; in space: float, and walk on the bigger rocks"],
	["Left / right button", "dig, scan, break a chest / build, put down, open, scoop or pour"],
	["1 to 9", "the slot in hand"],
	["X, Shift+X", "the other hotbar, the other off-hand slot"],
	["Z", "the off-hand up (the right button uses it) or down"],
	["B", "the quick slot out (the bucket, in creative), or away"],
	["Tab, I (E on foot)", "inventory and crafting"],
	["G", "scan for ore with the best scanner you carry"],
	["Q (on foot)", "throw one of what is in hand; Ctrl: all of it"],
	["L", "light the lantern, or put it out"],
	["N", "creative: put (or take away) a spring where you aim"],
	["F", "creative: place a ball of water where you aim, as big as the dig size (up to 8 m)"],
	["P", "planets and asteroids: go to another"],
	["T, Shift+T", "next, last cube seam"],
	["M", "the cube corners' beacons"],
	["F1", "the readout top right: all of it, frames alone, nothing"],
	["F8", "save"],
]
## The box of the ground the simulations know around the camera, in 3.2 m sectors across (SimRegion).
const SIM_SECTORS := 60
const WATER_UPLOAD_CAP := 256 << 10
const WATER_UPLOAD_CAP_PENDING := 2 << 20
## A switch waits this long at most for loose pieces still being looked for, or the water to come over.
const HANDOVER_MAX_FRAMES := 240
## GPU generation (as the ring scene): while rings are loading (a window not full yet) a fixed count of
## sectors a frame; otherwise, and for the next chart's rings, a budget of GPU ms a frame.
const GPU_GEN_MS_PLAY := 2.0
const GPU_SECTORS_PLAY := 256
const GPU_SECTORS_LOADING := 2048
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

var body := {}  ## what it is like (VoxelPlanet.get_body)
var gravity := 9.8  ## m/s2
var planet: VoxelPlanet
var renderer: VoxelRenderer  ## the one drawing (`world`)
var renderers: Array[VoxelRenderer] = []  ## two: one draws, the other builds the next chart's rings (hidden)
var world: VoxelRings  ## the rings on the current chart (named `world` as in the ring scene)
var areas: Array = []  ## [centre direction, chart, name] per area (_make_areas)
var area := -1  ## the rings' area
var chart := Quaternion.IDENTITY  ## its chart
var chart_centre := Vector3.UP  ## its centre direction
var recentres := 0  ## area switches
var recentre_rebuilds := 0  ## switches that could not wait for the next area's rings (the map showed)
var physics: VoxelPhysics  ## the current rings' falling pieces
var water: VoxelWater  ## the current rings' water
var sea_waves := 0.4  ## metres, the swell's height
var pending_physics: VoxelPhysics
var pending_water: VoxelWater
var _import_asked := false  ## the pending water has been given the current one's
var _handover_frames := 0
var _import_from: Array = []  ## after a jump: the old [physics, water, rings], until the new water has theirs
var pending: VoxelRings  ## the next area's rings, building out of sight
var pending_area := -1
var _pending_settled := 0  ## frames the next chart's rings have been ready
var _pending_ms := 0.0
var _built_ready_ms := 0.0
const RETIRE_FRAMES := 8
var _retired: Array = []  ## [physics, water, rings, frames left] (_retire)
var _retire_tasks: Array[int] = []
var _old_renderers: Array = []  ## [renderers, planet, frames left] of a planet left
var _warm: VoxelRings  ## throwaway rings that make the hidden renderer create its pools at the start
var _built_ms := 0.0  ## when the current rings were created
var _last_cam := Vector3.ZERO
## Every edit, in order, by the area it lies in: spheres in world metres, and pieces cut loose and
## settled (VoxelMaskEdits: voxel for voxel on the grid of the area they were made in).
var edits := VoxelPlanetEdits.new()
var walker: PlanetWalker
var tool: PlanetTool
var items: PlayerItems
var lantern: Lantern
var lights: CarriedLights  ## torches and flashlights, in the hand and put down
var saver: PlanetSaver
## Every edit goes through here: alone it is made at once; with others the host makes it (Docs/MultiplayerPlan.md).
var link := WorldLink.new()
var has_glass := false
## What was dug so far: material -> voxels (VoxelRings.take_dug), kept in the save.
var mined := {}
var options: OptionsMenu
var _hud: Label
var space: Space  ## the solar system round it all
var sky_mat: ShaderMaterial
var light_now := [SUN_COLOR, SKY_COLOR, GROUND_COLOR]  ## the sun's, from above, from below
static var sun_now := SUN_DIR.normalized()  ## towards the sun
var stats: StatsCorner  ## frames a second, memory: top right
var seams: Array = []  ## [stand direction, look direction, label] per seam (_make_seams)
var seam_index := -1
var corner_beacons: Node3D  ## M: the corners' beacons (made on first use)
var _corner_labels: Array = []  ## [Label3D, corner direction, name, depth] per corner
var _hud_accum := 0.0


func _ready() -> void:
	if TEST_WINDOW.is_test_window():
		TestWindow.use_default_settings()
	PlanetBodies.begin(PlanetSaver.players_own())
	planet = VoxelPlanet.new()
	var ms := planet.create(PlanetBodies.seed_, MAP_SIZE)
	print("[planet] height map %d x %d a face, baked in %.0f ms; highest ground %.0f m over the sea" % [
			MAP_SIZE, MAP_SIZE, ms, planet.get_max_height()])
	sky_mat = environment.environment.sky.sky_material as ShaderMaterial
	space = Space.new()
	space.name = "Space"
	space.scene = self
	space.begin()
	camera.compositor = Compositor.new()
	_take_planet(planet, make_renderers(planet))
	set_sun(space.seen_at(-1).normalized() if space.on else SUN_DIR.normalized(), 1.0)
	var sun_dir := sun_now
	camera.near = 0.05
	camera.far = 60000.0
	# In orbit over the day side, the terminator in view.
	var from := (sun_dir + Vector3(-0.9, 0.3, 0.2)).normalized() * planet.get_radius() * 2.1
	camera.look_from(from, Vector3.ZERO)
	_make_areas()
	link.world = self
	saver = PlanetSaver.new()
	saver.name = "Saver"
	saver.scene = self
	saver.read()
	if saver.loaded != null:
		saver.loaded.give_edits(edits, planet)
		if edits.has_material(GLASS):
			_see_glass()
		saver.give_view()
	space.first_morning(camera.global_position)
	_build_rings(camera.global_position, saver.saved_area())
	saver.give_world()
	# The hidden renderer's GPU pools (~300 MB) are created now, while loading, not on the first
	# crossing (a stalled frame): rings it is given once, dropped when it has sized its pools.
	_warm = _new_rings(area)
	renderers[1].set_rings(_warm)

	_make_seams()
	walker = PlanetWalker.new()
	walker.name = "Walker"
	walker.scene = self
	add_child(walker)
	options = OptionsMenu.new()
	options.scene = self
	lantern = Lantern.new()
	lantern.scene = self
	camera.add_child(lantern)
	items = PlayerItems.new()
	items.name = "Items"
	items.scene = self
	add_child(items)
	lights = CarriedLights.new()
	lights.name = "Lights"
	lights.scene = self
	add_child(lights)
	tool = PlanetTool.new()
	tool.name = "Tool"
	tool.scene = self
	add_child(tool)
	var eye := EyeLight.new()
	eye.scene = self
	add_child(eye)
	saver.give_player()
	add_child(saver)  # after them: it leaves the tree before they do, and saves
	if Space.eclipse_next and space.on:
		Space.eclipse_next = false
		see_eclipse()
		Space.time -= 25.0  # (the ground is still being made)
		_build_rings(camera.global_position)
	_last_cam = camera.global_position  # no jump: the rings are around it already

	add_child(options)
	add_child(space)
	if space.belt != null:
		space.belt.begin()
	var watch := RayWatch.new()
	watch.scene = self
	add_child(watch)
	Settings.changed.connect(_on_setting)
	for id: StringName in USED_SETTINGS:
		_on_setting(id, Settings.get_value(id))

	var hud_layer := CanvasLayer.new()
	hud_layer.layer = 90
	add_child(hud_layer)
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 14)
	_hud.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	_hud.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	_hud.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT, Control.PRESET_MODE_MINSIZE, 10)
	hud_layer.add_child(_hud)
	stats = StatsCorner.new()
	stats.renderer = func() -> VoxelRenderer: return renderer
	hud_layer.add_child(stats)
	if "--planet-closeups" in OS.get_cmdline_user_args():
		var close_node: Node = load("res://tools/shots/planet_closeups.gd").new()
		close_node.set("scene", self)
		add_child(close_node)
	if "--shadow" in OS.get_cmdline_user_args():
		var shadow_node: Node = load("res://tools/shots/planet_shadow_pass.gd").new()
		shadow_node.set("scene", self)
		add_child(shadow_node)
	if "--planet-shots" in OS.get_cmdline_user_args():
		var pass_node: Node = load("res://tools/shots/planet_pass.gd").new()
		pass_node.set("scene", self)
		add_child(pass_node)


## Two renderers for `p`, as the settings have them: one draws, the other builds the next area's rings. Any time, `p` the planet here or not.
func make_renderers(p: VoxelPlanet) -> Array[VoxelRenderer]:
	var out: Array[VoxelRenderer] = []
	for i in 2:
		var r := VoxelRenderer.new()
		r.set_planet(p)
		r.set_hidden(true)
		r.set_light_shafts(true)
		out.append(r)
	return out


## The next planet's renderers (Space) are called with this one's: hidden, they set themselves up.
func also_draw(more: Array) -> void:
	if is_inside_tree() and camera.compositor != null:
		camera.compositor.compositor_effects = renderers + more


func let_go(its: Array, p: VoxelPlanet) -> void:
	_old_renderers.append([its, p, RETIRE_FRAMES])


## `p` is the planet the player is at from here on: its numbers, its sky, its renderers. No rings yet.
func _take_planet(p: VoxelPlanet, its: Array[VoxelRenderer]) -> void:
	planet = p
	planet.make_current()
	link.place = PlanetBodies.code()
	renderers = its
	renderer = renderers[0]
	renderer.set_hidden(false)
	body = VoxelPlanet.get_body()
	gravity = PlanetBodies.gravity()
	rings_count = PlanetBodies.rings()
	areas_per_side = PlanetBodies.areas_per_side()
	area_hard_m = 900.0 if areas_per_side == 5 else PlanetBodies.radius * 2.4 / areas_per_side
	switch_margin_m = minf(40.0, PlanetBodies.radius * 0.05)
	has_glass = false
	sky_mat.set_shader_parameter("planet_radius", planet.get_radius())
	sky_mat.set_shader_parameter("atm_top", body.air_top)
	sky_mat.set_shader_parameter("atm_h", body.air_high)
	sky_mat.set_shader_parameter("beta", body.air_beta)
	camera.compositor.compositor_effects = [renderers[0], renderers[1]]
	camera.planet = planet
	for id: StringName in USED_SETTINGS:
		_on_setting(id, Settings.get_value(id))


## The sun from here: the way to it, and the share of it no other body covers.
func set_sun(dir: Vector3, seen: float) -> void:
	sun_now = dir
	var kind: Dictionary = PlanetBodies.sky_kind()
	# (An eclipse's shadow on the ground is the shaders' (space_shade.gdshaderinc): they have the whole sun's light.)
	var colour := SUN_COLOR * (1.0 if body.air else 1.5)  # (no air before the sun)
	light_now = [colour, Color(kind.get("sky", SKY_COLOR)), Color(kind.get("ground", GROUND_COLOR))]
	for r in renderers:
		r.set_lighting(dir, light_now[0], light_now[1], light_now[2])
	sun.look_at_from_position(Vector3.ZERO, -dir, Vector3.UP if absf(dir.y) < 0.99 else Vector3.RIGHT)
	sun.light_energy = 1.1 * seen
	sky_mat.set_shader_parameter("sun_dir", dir)


## Flown here from another planet (Space): that one is saved and let go, and this one's ground, things and edits are there, before the
## next picture. What the player carries comes along.
func arrive(b: Dictionary, p: VoxelPlanet, its: Array[VoxelRenderer], at: Vector3, look: Basis) -> void:
	_step("start")
	items.close()
	var carried := items.carried()
	if space.belt != null:
		space.belt.save()
		space.belt.let_go()
	_step("belt saved")
	saver.leaving = true  # (its save has the player over it, not out here)
	saver.save_now()
	_step("saved")
	_drop_pending()
	_finish_import()
	for r in renderers:
		r.set_hidden(true)
		r.set_physics(null)
		r.set_water(null)
		r.set_rings(null)
	_retire(physics, water, world)
	_old_renderers.append([renderers, planet, RETIRE_FRAMES])
	world = null
	physics = null
	water = null
	_warm = null
	items.scanner.clear()
	if corner_beacons != null:
		corner_beacons.queue_free()
		corner_beacons = null
		_corner_labels.clear()
	_step("let go")
	PlanetBodies.choose(PlanetBodies.index_of(b.kind), b.radius, PlanetSaver.players_own(), b.recipe, true)
	_take_planet(p, its)
	_step("taken")
	edits = VoxelPlanetEdits.new()
	mined = {}
	_make_areas()
	_make_seams()
	seam_index = -1
	camera.set_free(at, look)
	_last_cam = at
	_step("areas")
	saver.start_anew()
	saver.read()
	if saver.loaded != null:
		saver.loaded.give_edits(edits, planet)
		if edits.has_material(GLASS):
			_see_glass()
	_step("read")
	_build_rings(at)
	_step("rings")
	saver.give_world()
	mined = saver.state.get("mined", {})
	items.restore(saver.state.get("items", items.nothing()))
	items.carry(carried)
	_step("given")
	space.belt.begin()
	_step("belt")
	_warm = _new_rings(area)
	renderers[1].set_rings(_warm)
	_step("warm")


## What each part of the last arrival took, ms (Space prints it).
var arrive_steps := {}
var _step_at := 0


func _step(what: String) -> void:
	var now := Time.get_ticks_usec()
	if what == "start":
		arrive_steps = {}
	else:
		arrive_steps[what] = snappedf((now - _step_at) / 1000.0, 0.1)
	_step_at = now


func _on_setting(id: StringName, value: Variant) -> void:
	for r in renderers:
		if id == &"sun_shadows":
			r.set_sun_shadows(int(value))
		elif id == &"ambient_shade":
			r.set_ambient_shade(int(value))
		elif id == &"cave_dark":
			r.set_sky_floor(Settings.CAVE_LIGHT[int(value)])
		elif id == &"bounce_light":
			r.set_bounce_light(int(value) == 1)
		elif id == &"clouds":
			r.set_clouds(Settings.CLOUDS[int(value)] * space.clouds() if body.air else 0.0)
		elif id == &"ground_fog":
			r.set_ground_fog(Settings.GROUND_FOG[int(value)] * space.clouds() if body.air else 0.0)
		elif id == &"light_shafts":
			r.set_light_shafts(int(value) == 1 and body.air)
		elif id == &"debug_view":
			r.set_debug_view(int(value))


## New rings on area `a`'s grid, to start with every edit so far within its reach: gathered on a thread,
## they are built from a frame or more later (is_waiting_for_edits).
func _new_rings(a: int) -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(areas[a][1])
	r.set_gpu_from_ring(1)
	r.ring1_caves = ring1_caves
	r.sim_sectors = SIM_SECTORS
	r.islands_enabled = false  # what these edits cut loose fell when they were made
	r.create(rings_count, PlanetBodies.seed_, 0)
	edits.start_rings(a, r)
	return r


func _new_physics(r: VoxelRings) -> VoxelPhysics:
	var p := VoxelPhysics.new()
	p.create(r)
	p.set_gravity(gravity)
	return p


func _new_water(r: VoxelRings) -> VoxelWater:
	var w := VoxelWater.new()
	w.sea_waves = sea_waves
	w.attach_rings(r)
	return w


## `world`, `physics` and `water` are the ones in play from here on: what is dug loose falls, and what the
## pieces do to the voxels is noted (_sync_masks).
func _put_in_play() -> void:
	world.islands_enabled = true
	world.set_mask_journal(true)
	world.count_digs = true
	physics.set_water(water)
	water.set_paused(false)


## What digs came to, as the workers finish counting: of the rings in play, and of those just left.
func _take_dug() -> void:
	var from: Array[VoxelRings] = [world]
	for box: Array in _retired:
		if box[2].is_counting_digs():
			box[3] = RETIRE_FRAMES  # not freed before it is done
		from.append(box[2])
	if not _import_from.is_empty():
		from.append(_import_from[2])
	var counting := space.belt != null and space.belt.is_busy()
	for r in from:
		items.add_filled(r.take_filled())
		counting = counting or r.is_counting_digs()
		var got := r.take_dug()
		if got.is_empty():
			continue
		for m: int in got:
			mined[m] = int(mined.get(m, 0)) + int(got[m])
		saver.changed()
		tool.dug(got)
		items.add_dug(got)
	if not counting:
		items.settle_builds()


## Every dig made so far is in `mined` (the scene ends: a few ms waited for).
func finish_digs() -> void:
	while true:
		_take_dug()
		var busy := world.is_counting_digs()
		for box: Array in _retired:
			busy = busy or box[2].is_counting_digs()
		if not busy or world.is_waiting_for_edits():
			return
		OS.delay_msec(1)


## Edits the simulations made (pieces cut loose, pieces settled) into the list and the next area's rings.
func _sync_masks() -> void:
	var e: VoxelMaskEdits = world.take_mask_edits()
	if e == null:
		return
	edits.add_masks(e)
	planet.edit_pieces(e)  # the map drawn past the rings
	saver.changed()
	if pending != null:
		pending.play_mask_edits(e)


## The 150 areas: on each cube face, centres at face coordinates (2i + 1) / N - 1 (never on an edge),
## each chart centred there with the face's own x axis made tangent (a fixed heading per area).
func _make_areas() -> void:
	areas.clear()
	var n := areas_per_side
	var half := float(VoxelPlanet.get_body().face_half)
	for f in 6:
		var face_u: Vector3 = planet.chart_axes(VoxCore.planet_face_chart(f))[1]
		for j in n:
			for i in n:
				var t := -1.0 + (2.0 * i + 1.0) / n
				var s2 := -1.0 + (2.0 * j + 1.0) / n
				var d := planet.to_world(f, Vector3(t * half, 3600.0, s2 * half)).normalized()
				areas.append([d, planet.chart_centred(d, face_u), "face %d (%d, %d)" % [f, i, j]])
				edits.add_area(d, areas.back()[1])


## The area whose centre is nearest direction `d`.
func nearest_area(d: Vector3) -> int:
	var best := 0
	var best_dot := -2.0
	for k in areas.size():
		var c: Vector3 = areas[k][0]
		var dt := c.dot(d)
		if dt > best_dot:
			best_dot = dt
			best = k
	return best


## Rings on the grid of the area around `p`, drawn at once (a jump: until they are built the planet's
## map shows). `a`: on that area's grid (a save's), else the nearest one's.
func _build_rings(p: Vector3, a := -1) -> void:
	_drop_pending()
	if world != null:
		physics.write_bodies()  # falling pieces stay where they are
		_sync_masks()
		edits.keep(area, world)
		_finish_import()
		water.set_paused(true)
		_import_from = [physics, water, world]
	area = a if a >= 0 else nearest_area(p.normalized())
	chart = areas[area][1]
	chart_centre = areas[area][0]
	world = _new_rings(area)
	physics = _new_physics(world)
	water = _new_water(world)
	_put_in_play()
	renderer.set_rings(world)
	renderer.set_physics(physics)
	renderer.set_water(water)
	_take_import()
	_built_ms = Time.get_ticks_msec()


## After a jump: the new water takes the old one's over once neither is ticking.
func _take_import() -> void:
	if not _import_from.is_empty() and water.begin_import(_import_from[1]):
		_retire(_import_from[0], _import_from[1], _import_from[2])
		_import_from = []


## The same, waited for (another jump at once: rare, a few ms).
func _finish_import() -> void:
	while not _import_from.is_empty():
		_take_import()
		if not _import_from.is_empty():
			OS.delay_msec(1)


## Rings no longer used are freed on a worker: it takes tens of ms (their voxels, and their threads'
## last jobs waited for), a dropped frame if done here. A few frames later, once no renderer holds them
## (the last to let go would free them, on the render thread). With their physics and water, before them.
func _retire(p: VoxelPhysics, w: VoxelWater, r: VoxelRings) -> void:
	if r != null:
		_retired.append([p, w, r, RETIRE_FRAMES])


func _free_retired() -> void:
	for k in range(_old_renderers.size() - 1, -1, -1):
		_old_renderers[k][2] -= 1
		if _old_renderers[k][2] <= 0:
			_old_renderers.remove_at(k)
	for k in range(_retire_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_retire_tasks[k]):
			WorkerThreadPool.wait_for_task_completion(_retire_tasks[k])
			_retire_tasks.remove_at(k)
	for k in range(_retired.size() - 1, -1, -1):
		var box: Array = _retired[k]
		box[3] -= 1
		if box[3] <= 0:
			_retired.remove_at(k)
			_retire_tasks.append(WorkerThreadPool.add_task(box.clear, false, "free old rings"))


func _exit_tree() -> void:
	for t in _retire_tasks:
		WorkerThreadPool.wait_for_task_completion(t)
	_retire_tasks.clear()
	# The renderers (resources that may outlive the scene) let go of the rings and the simulations, and all
	# are freed here: their workers end before the program does.
	for r in renderers:
		r.set_hidden(true)
		r.set_physics(null)
		r.set_water(null)
		r.set_rings(null)
	for box in _retired:
		box.clear()
	_import_from.clear()
	pending_physics = null
	pending_water = null
	pending = null
	physics = null
	water = null
	world = null
	_warm = null


func _other_renderer() -> VoxelRenderer:
	return renderers[1] if renderer == renderers[0] else renderers[0]


func _drop_pending() -> void:
	if pending != null:
		_other_renderer().set_rings(null)
		_other_renderer().set_water(null)
		_other_renderer().set_physics_ahead(null)
		edits.keep(pending_area, pending)
		_retire(pending_physics, pending_water, pending)
		pending = null
		pending_physics = null
		pending_water = null
		_import_asked = false
		water.set_paused(false)
		pending_area = -1


## Metres over the sea's sphere between two directions.
func _arc_m(a: Vector3, b: Vector3) -> float:
	return a.angle_to(b) * planet.get_radius()


## In another area (its centre `switch_margin_m` nearer than the current one's): its rings are built out
## of sight and swapped in once ready; back in the current area, dropped. Past area_hard_m from the
## current centre, built at once.
func _check_area() -> void:
	var d := camera.global_position.normalized()
	var best := nearest_area(d)
	var off := _arc_m(d, chart_centre)
	if best == area or off - _arc_m(d, areas[best][0]) < switch_margin_m:
		if pending != null and best == area:
			_drop_pending()  # turned back
		return
	if pending_area != best:
		_drop_pending()
		_warm = null
		pending_area = best
		pending = _new_rings(best)
		pending.set_background(true)  # its 4096 sectors of ring 0 kept the workers from the ground flown over
		pending.gpu_sectors_per_frame = GPU_SECTORS_PLAY
		pending.gpu_gen_ms = GPU_GEN_MS_PLAY
		pending_physics = _new_physics(pending)
		pending_water = _new_water(pending)
		pending_water.set_paused(true)
		_import_asked = false
		_handover_frames = 0
		_pending_settled = 0
		_pending_ms = Time.get_ticks_msec()
		_other_renderer().set_rings(pending)
		_other_renderer().set_water(pending_water)
		_other_renderer().set_physics_ahead(physics)  # the pieces it will draw after the switch
	if _pending_settled >= PENDING_SETTLED_FRAMES and _handed_over():
		_sync_masks()
		if pending.is_catching_up():
			return  # a big piece cut here is not out of the next area's ground yet
		var old := renderer
		var r := _other_renderer()
		old.set_hidden(true)
		old.set_rings(null)
		old.set_physics(null)
		old.set_water(null)
		pending_physics.take_bodies_from(physics)
		_sync_masks()  # specks it wrote back
		edits.keep(area, world)
		r.set_physics(pending_physics)
		r.set_hidden(false)
		renderer = r
		_retire(physics, water, world)
		world = pending
		world.set_background(false)
		physics = pending_physics
		water = pending_water
		_put_in_play()
		print("[planet] area %s -> %s (built out of sight in %.0f ms)" % [areas[area][2], areas[best][2], _built_ready_ms])
		area = best
		chart = areas[best][1]
		chart_centre = areas[best][0]
		pending = null
		pending_physics = null
		pending_water = null
		_import_asked = false
		pending_area = -1
		recentres += 1
		_built_ms = Time.get_ticks_msec()
	elif off > area_hard_m:
		recentres += 1
		recentre_rebuilds += 1
		print("[planet] area %s -> %s, not ready: built anew" % [areas[area][2], areas[best][2]])
		_build_rings(camera.global_position)


## Before a switch: no loose piece still being looked for on the old rings, and the water laid on the
## new grid and sent to its renderer. The old water stands still meanwhile (a few frames).
func _handed_over() -> bool:
	_handover_frames += 1
	if not _import_asked:
		if not _import_from.is_empty():
			return false  # a jump's water is still on its way here
		water.set_paused(true)
		_import_asked = pending_water.begin_import(water)
		return false
	if pending_water.is_busy():
		return false
	return (world.are_islands_idle() and pending_water.is_packed()) or _handover_frames > HANDOVER_MAX_FRAMES


const GLASS := 13  ## terrain_gen.h GMAT_GLASS


## From the first glass on the planet's rays go through it (VoxelRenderer.glass).
func _see_glass() -> void:
	has_glass = true
	for r in renderers:
		r.set_glass(true)


## An edit of the list all copies of the planet share (WorldLink): [centre, radius, mode, value], or a piece's.
func make_edit(e: Variant) -> void:
	if e is VoxelMaskEdits:
		_sync_masks()
		edits.add_masks(e)
		planet.edit_pieces(e)
		world.play_mask_edits(e)
		if pending != null:
			pending.play_mask_edits(e)
		saver.changed()
	else:
		edit_sphere(e[0], e[1], e[2], e[3])


## A sphere edit (mode 0 carve, 1 fill, 2 paint), kept for the rings built after this one.
func edit_sphere(centre: Vector3, radius: float, mode: int, value: int) -> void:
	# The core of a small planet cannot be dug: near its middle the voxels would be slivers.
	if mode == 0 and PlanetBodies.theme != PlanetBodies.HOME:
		radius = minf(radius, centre.length() - float(body.core_radius))
		if radius < 0.05:
			return
	_sync_masks()  # those before it first
	if not has_glass and mode > 0 and (value >> 16) == GLASS:
		_see_glass()
	saver.changed()
	edits.add_sphere(centre, radius, mode, value)
	planet.edit_sphere(centre, radius, mode)  # the map drawn past the rings
	world.edit_sphere(centre, radius, mode, value)
	if pending != null:
		pending.edit_sphere(centre, radius, mode, value)


## Metres from the centre to the ground under `p`, as it is now (caves, digs and builds): the floor under
## it, or, inside solid ground, the top of the ground there. Without edits' reach: the generated ground.
func ground_under(p: Vector3) -> float:
	var d := p.normalized()
	for from in [p, d * (planet.get_radius() + 700.0)]:
		var hit: Dictionary = world.raycast(from, -d, 2000.0)
		if not hit.is_empty() and hit.hit != hit.before:
			return world.grid_to_world(Vector3(hit.hit) + Vector3(0.5, 1.0, 0.5)).length()
	return planet.surface_radius(d)


## Out of fly mode (true): fall to the ground under the camera and walk, or in space float (SpaceWalker); or fly (false) from there.
func set_walking(on: bool) -> void:
	if on:
		var p := camera.global_position
		if space.on and (camera.space or p.length() - maxf(planet.surface_radius(p.normalized()), planet.get_radius()) > SpaceWalker.LAND_M):
			space.walker.start()
		else:
			fall_from_here()
	else:
		walker.active = false
		if space.walker != null and space.walker.active:
			space.walker.stop()
		camera.move_enabled = true


func is_walking() -> bool:
	return walker.active or (space.walker != null and space.walker.active)


## On foot from where the camera is, with speed `v`: down to the ground by its own weight. In rock: on the ground there.
func fall_from_here(v := Vector3.ZERO) -> void:
	var p := camera.global_position
	var d := p.normalized()
	var ground := ground_under(p)
	walker.place(d * maxf(p.length() - PlanetWalker.EYE, ground + 0.02))
	walker.velocity = v
	camera.move_enabled = false


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and not camera.scripted:
		if event.keycode == KEY_V:
			set_walking(not is_walking())
		elif event.keycode == KEY_T:
			go_to_seam(seam_index + (-1 if event.shift_pressed else 1))
		elif event.keycode == KEY_P:
			options.open_planets()
		elif event.keycode == KEY_M:
			toggle_corner_beacons()


const FACE_NAMES := ["+X", "-X", "+Y", "-Y", "+Z", "-Z"]
const FACE_NORMALS := [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
## How far before a seam a jump puts you (in cube coordinates: 0.015 is ~15 m on the ground).
const SEAM_BACK := 0.015


## The 12 edges (two faces meet), then the 8 corners (three meet). Each is stood on from its first
## face, looking across the seam.
func _make_seams() -> void:
	seams.clear()
	for i in 6:
		for j in range(i + 1, 6):
			if j == i + 1 and i % 2 == 0:
				continue  # opposite faces
			var n1: Vector3 = FACE_NORMALS[i]
			var n2: Vector3 = FACE_NORMALS[j]
			seams.append([(n1 + n2 * (1.0 - SEAM_BACK)).normalized(), (n1 + n2 * (1.0 + SEAM_BACK)).normalized(),
					"edge %s | %s" % [FACE_NAMES[i], FACE_NAMES[j]]])
	for c in 8:
		var k := Vector3(1 if c & 1 else -1, 1 if c & 2 else -1, 1 if c & 4 else -1)
		var n1 := Vector3(k.x, 0, 0)
		var rest := Vector3(0, k.y, k.z)
		seams.append([(n1 + rest * (1.0 - SEAM_BACK)).normalized(), k.normalized(),
				"corner %s %s %s" % ["+X" if k.x > 0 else "-X", "+Y" if k.y > 0 else "-Y", "+Z" if k.z > 0 else "-Z"]])


const BEACON_HEIGHT := 150.0  ## metres over the sea
const BEACON_COLOR := Color(1.0, 0.55, 0.15)


## M: beacons at the cube's 8 corners, so they can be found and looked at (all are under the sea on
## seed 7: the largest noise octave's lattice puts every corner near a cell's middle, the least varied
## spot; PlanetPlan section 11).
func toggle_corner_beacons() -> void:
	if corner_beacons == null:
		corner_beacons = Node3D.new()
		corner_beacons.name = "CornerBeacons"
		add_child(corner_beacons)
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = BEACON_COLOR
		var r := planet.get_radius()
		for c in 8:
			var k := Vector3(1 if c & 1 else -1, 1 if c & 2 else -1, 1 if c & 4 else -1).normalized()
			var floor_r := planet.surface_radius(k)
			var top_r := r + BEACON_HEIGHT
			var pillar := MeshInstance3D.new()
			var mesh := CylinderMesh.new()
			mesh.top_radius = 1.5
			mesh.bottom_radius = 1.5
			mesh.height = top_r - floor_r
			mesh.radial_segments = 12
			mesh.material = mat
			pillar.mesh = mesh
			pillar.position = k * (floor_r + top_r) * 0.5
			# The cylinder's axis (y) along the radius.
			var side := k.cross(Vector3.UP if absf(k.y) < 0.9 else Vector3.RIGHT).normalized()
			pillar.basis = Basis(side, k, side.cross(k))
			corner_beacons.add_child(pillar)
			var label := Label3D.new()
			label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			label.fixed_size = true
			label.pixel_size = 0.0012
			label.font_size = 28
			label.outline_size = 8
			label.no_depth_test = true
			label.modulate = Color(1.0, 0.85, 0.6)
			label.position = k * (top_r + 8.0)
			corner_beacons.add_child(label)
			var nm := "corner %s%s%s" % ["+X" if k.x > 0 else "-X", "+Y" if k.y > 0 else "-Y", "+Z" if k.z > 0 else "-Z"]
			_corner_labels.append([label, k, nm, r - floor_r])
		_update_corner_labels()
	else:
		corner_beacons.visible = not corner_beacons.visible


func _update_corner_labels() -> void:
	var cam := camera.global_position
	for e in _corner_labels:
		var k: Vector3 = e[1]
		var at := k * planet.get_radius()
		var depth: float = e[3]
		# Only the corners on the camera's half of the planet: the others would show through it.
		e[0].visible = cam.normalized().dot(k) > 0.0
		e[0].text = "%s\n%s, %s away" % [e[2], ("sea %.0f m deep" % depth) if depth > 0.0 else ("land %.0f m up" % -depth),
				("%.1f km" % (cam.distance_to(at) / 1000.0)) if cam.distance_to(at) >= 1000.0 else ("%.0f m" % cam.distance_to(at))]


## Jump to seam `i` (wrapping): 1.7 m over its ground (or the sea), looking across it; walking, the
## walker is put on the ground there.
func go_to_seam(i: int) -> void:
	seam_index = posmod(i, seams.size())
	var s: Array = seams[seam_index]
	var d: Vector3 = s[0]
	var ground := planet.surface_radius(d)
	var at := d * (maxf(ground, planet.get_radius()) + 1.7)
	var across: Vector3 = s[1]
	camera.look_from(at, across * at.length())
	if walker.active:
		walker.place(d * (ground + 0.02))
	print("[planet] seam %d/%d: %s" % [seam_index + 1, seams.size(), s[2]])


## Into the belt of rocks round this planet. Returns why not.
func see_rocks() -> String:
	if space.belt == null or space.belt.out == 0.0:
		return "There are none round this one."
	if is_walking():
		set_walking(false)
	var at := space.belt.nearest(camera.global_position)
	var n: Vector3 = space.turn().inverse() * space.system.bodies[space.here].axis
	camera.look_from(at, at + n.cross(at).normalized() * 50.0)
	camera.space = true
	return ""


## The clock put forward to just before the next eclipse, and the player where its shadow falls, looking at the sun. Returns why not.
## `go`: when there is none here, to the planet where one comes soonest.
func see_eclipse(go := false) -> String:
	if not space.on:
		return "The sun stands still in this run."
	var e := space.next_eclipse()
	if e.is_empty():
		var other := space.eclipse_elsewhere()
		if other.is_empty():
			return "None here in the next ten hours."
		if not go:
			return "No moon passes before the sun here. Press again to go and see one from %s" % space.system.bodies[other.body].name
		var b: Dictionary = space.system.bodies[other.body]
		Space.eclipse_next = true
		return "On the way..." if travel(PlanetBodies.index_of(b.kind), b.radius, b.recipe) else "This planet could not be saved, so you stay."
	var d: Vector3 = e.way
	# From when the first bit of the sun is gone, or, where that goes on for long, from a minute and a half before it is nearly all gone.
	var spot := d * maxf(planet.surface_radius(d), planet.get_radius())
	var t: float = e.time
	while t > float(e.time) - 3000.0 and space.sun_seen(spot, t) < 0.08:
		t -= 3.0
	var dark := t
	while t > dark - 90.0 and space.sun_seen(spot, t) < 0.995:
		t -= 3.0
	Space.time = t - 5.0 * maxf(Space.RATES[Space.rate], 0.5)
	if is_walking():
		set_walking(false)
	var eye := d * (maxf(planet.surface_radius(d), planet.get_radius()) + 2.5)
	camera.look_from(eye, eye + (space.seen_at(-1, e.time) - eye).normalized() * 10.0)
	return ""


## To another planet or asteroid (PlanetBodies.KINDS, a radius): this one is saved, and the scene starts again there.
func travel(kind: int, r: float, recipe := {}) -> bool:
	if saver.path != "" and not saver.save_now():
		saver.say("This planet could not be saved, so you stay.")
		return false
	PlanetBodies.choose(kind, r, PlanetSaver.players_own(), recipe)
	get_tree().reload_current_scene.call_deferred()
	return true


func is_settled() -> bool:
	return world != null and world.is_settled()


func _process(delta: float) -> void:
	space.frame(delta)
	var p_now := camera.global_position
	if p_now.distance_to(_last_cam) > JUMP_REBUILD_M:
		_build_rings(p_now)
	_last_cam = p_now
	_free_retired()
	_check_area()
	# Loading: a ring's window not full (just built after a jump, or catching up by several layers in a fast
	# flight). Not is_settled: moving, new sectors are always on the way, and the loading budgets would cost
	# smooth frames.
	var loading := int(world.get_frame_stats().get("rings_ready", 0)) < rings_count
	world.gpu_sectors_per_frame = GPU_SECTORS_LOADING if loading else GPU_SECTORS_PLAY
	world.gpu_gen_ms = 0.0 if loading else GPU_GEN_MS_PLAY
	world.update(camera.global_position, COMMIT_MS_LOADING if loading else COMMIT_MS_PLAY, UPLOAD_CAP_LOADING if loading else UPLOAD_CAP_PLAY)
	_sync_masks()
	_take_import()
	water.frame(camera.global_position, WATER_UPLOAD_CAP)
	physics.update(Vector3.ZERO, false, 1.0)
	physics.step_bodies(delta)
	_sync_masks()
	_take_dug()
	saver.frame()
	if _warm != null:
		_warm.update(camera.global_position, 0.5, 1 << 16)
		if int(renderers[1].get_stats().get("gpu_pool_bytes", 0)) > 0:
			renderers[1].set_rings(null)
			_warm = null
	if pending != null:
		pending.update(camera.global_position, COMMIT_MS_PENDING, UPLOAD_CAP_PENDING)
		pending_water.frame(camera.global_position, WATER_UPLOAD_CAP_PENDING)
		# Ready: every ring has been whole (moving, new sectors are always on the way, so is_settled is
		# seldom true, nor in a fast flight a full window), and is around the camera now: swapped in while
		# ring 0 was still behind it, the 5 cm ground was missing for a second. (Far past the boundary: whole is enough.)
		var ps: Dictionary = pending.get_frame_stats()
		var there := int(ps.get("rings_near", 0)) == rings_count or _arc_m(camera.global_position.normalized(), chart_centre) > area_hard_m * 0.85
		if int(ps.get("rings_built", 0)) == rings_count and there:
			if _pending_settled == 0:
				_built_ready_ms = Time.get_ticks_msec() - _pending_ms
			_pending_settled += 1
		else:
			_pending_settled = 0
	_hud_accum += delta
	if _hud_accum < 0.2:
		return
	_hud_accum = 0.0
	if corner_beacons != null and corner_beacons.visible:
		_update_corner_labels()
	_hud.visible = not TestWindow.hands_off
	var st: Dictionary = renderer.get_stats()
	var trouble := DebugOverlay.piece_trouble(world, physics, renderer)
	var p := camera.global_position
	var mode := ("swimming" if walker.in_water > 0.6 else "walking%s" % (" (waiting for the ground)" if walker.waiting else "")) if walker.active else space.walker.text() if space.walker != null and space.walker.active else "flying %.0f m/s" % camera.speed
	_hud.text = "%.0f m over the ground (%.0f m from the centre), %s, area %s, its centre %.0f m away%s%s, dig size %.2f m%s%s\n%.0f fps, march %.2f ms, planet pass %.2f ms GPU%s\nTab inventory, G scan, V walk/fly, L lantern, T next cube seam, M cube corner beacons, F8 save, Esc options%s" % [
			camera.altitude, p.length(), mode, areas[area][2], _arc_m(p.normalized(), chart_centre), "" if world.is_settled() else ", building",
			"" if pending == null else ", next area %s" % ("ready" if _pending_settled > 0 else "building out of sight"), tool.radius(),
			"" if tool.last_distance < 0.0 else " (last %.0f m away)" % tool.last_distance,
			"" if seam_index < 0 else "\nseam %d/%d: %s (T next, Shift+T back)" % [seam_index + 1, seams.size(), seams[seam_index][2]],
			Engine.get_frames_per_second(), float(st.get("march_gpu_ms", 0.0)), float(st.get("planet_gpu_ms", 0.0)),
			"" if int(physics.get_body_stats().get("bodies", 0)) == 0 else ", %d loose pieces" % int(physics.get_body_stats().bodies),
			("" if mined.is_empty() else "\ndug: " + ", ".join(PlanetTool.volumes(mined))) + ("" if tool.last_action == "" else "\n" + tool.last_action) + ("" if trouble == "" else "\n" + trouble) + ("" if saver.note == "" else "\n" + saver.note) + space.text()]
