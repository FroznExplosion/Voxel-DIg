class_name BucketView
extends Node3D

## The bucket drawn (Docs/WaterPlan.md section 17): held at the bottom right of the view, a child of
## the camera. One mesh for the bucket (staves, two hoops, a rim, a handle), a disc of water at its fill
## that sloshes as the view turns and moves, a dip when it scoops, a tip and a falling stream when it
## pours. Shown while it holds water and for a few seconds after B; hidden while a test drives the
## camera unless `force_visible`.

const R_BOTTOM := 0.085
const R_TOP := 0.11
const HEIGHT := 0.17
const WALL := 0.008
const SEGMENTS := 20
const SHOW_AFTER_USE_S := 4.0
const WATER := Color(0.16, 0.36, 0.42, 0.82)
const STREAM := Color(0.7, 0.85, 0.9, 0.6)
const REST := Vector3(0.34, -0.31, -0.64)  ## camera-local position at rest

var fill := 0.0  ## 0..1: how full it is
var force_visible := false
var by_hand := false  ## shown while `held`, else while it holds water
var held := false

var _body: MeshInstance3D
var _water: MeshInstance3D
var _stream: MeshInstance3D
var _wood_mat: StandardMaterial3D
var _water_mat: StandardMaterial3D
var _stream_mat: StandardMaterial3D
var _since_use := INF
var _anim := ""  ## "scoop", "pour" or ""
var _anim_t := 0.0
var _slosh := Vector2.ZERO  ## the water's tilt (radians about x and z)
var _slosh_v := Vector2.ZERO
var _last_basis := Basis()
var _last_pos := Vector3.ZERO


func _ready() -> void:
	_body = MeshInstance3D.new()
	_body.mesh = _bucket_mesh()
	var wood := StandardMaterial3D.new()
	wood.vertex_color_use_as_albedo = true
	wood.roughness = 0.85
	wood.cull_mode = BaseMaterial3D.CULL_DISABLED  # thin walls and the handle are seen from both sides
	_body.material_override = wood
	_wood_mat = wood
	_body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_body)

	_water = MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 1.0
	disc.bottom_radius = 1.0
	disc.height = 0.004
	disc.radial_segments = SEGMENTS
	disc.rings = 1
	_water.mesh = disc
	_water_mat = StandardMaterial3D.new()
	_water_mat.albedo_color = WATER
	_water_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_water_mat.roughness = 0.08
	_water_mat.metallic_specular = 0.9
	_water.material_override = _water_mat
	_water.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_water)

	_stream = MeshInstance3D.new()
	var tube := CylinderMesh.new()
	tube.top_radius = 0.025
	tube.bottom_radius = 0.045
	tube.height = 1.0
	tube.radial_segments = 10
	tube.rings = 1
	tube.cap_top = false
	tube.cap_bottom = false
	_stream.mesh = tube
	_stream_mat = StandardMaterial3D.new()
	_stream_mat.albedo_color = STREAM
	_stream_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_stream_mat.roughness = 0.1
	_stream.material_override = _stream_mat
	_stream.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_stream.visible = false
	add_child(_stream)
	position = REST
	rotation = Vector3(0.12, -0.35, 0.05)
	_last_basis = Basis()


## Scooped: a dip forward and down, coming up full.
func scoop() -> void:
	_anim = "scoop"
	_anim_t = 0.0
	_since_use = 0.0


## The light where it is held (EyeLight), beside the scene's own on it: white in the open, black in a cave.
func set_light(c: Color) -> void:
	c = Color(minf(c.r, 1.0), minf(c.g, 1.0), minf(c.b, 1.0))
	if c == _wood_mat.albedo_color:
		return
	_wood_mat.albedo_color = c
	_wood_mat.metallic_specular = 0.5 * c.get_luminance()  # the sky it mirrors
	_water_mat.albedo_color = Color(WATER * c, WATER.a)
	_water_mat.metallic_specular = 0.9 * c.get_luminance()
	_stream_mat.albedo_color = Color(STREAM * c, _stream_mat.albedo_color.a)
	_stream_mat.metallic_specular = 0.5 * c.get_luminance()


## Poured: tipped forward, the water running out.
func pour() -> void:
	_anim = "pour"
	_anim_t = 0.0
	_since_use = 0.0


## Pressed B with nothing to do (no water in reach, nowhere to pour): shown, unmoved.
func shown() -> void:
	_since_use = 0.0


func _process(delta: float) -> void:
	_since_use += delta
	var cam := get_parent() as Node3D
	var scripted: bool = cam != null and "scripted" in cam and cam.scripted
	visible = force_visible or (not scripted and ((held if by_hand else fill > 0.0) or _since_use < SHOW_AFTER_USE_S))
	if not visible or cam == null:
		_last_basis = cam.global_basis if cam != null else Basis()
		_last_pos = cam.global_position if cam != null else Vector3.ZERO
		return
	delta = clampf(delta, 1e-4, 0.05)
	# The view's turn and acceleration this frame push the water the other way (a damped spring).
	var turn := (_last_basis.inverse() * cam.global_basis).get_euler()
	var vel := cam.global_basis.inverse() * (cam.global_position - _last_pos) / delta
	_last_basis = cam.global_basis
	_last_pos = cam.global_position
	var push := Vector2(-turn.x * 6.0 + vel.z * 0.02, turn.y * 6.0 - vel.x * 0.02)
	_slosh_v += push - _slosh * 90.0 * delta - _slosh_v * 6.0 * delta
	_slosh += _slosh_v * delta
	_slosh = _slosh.limit_length(0.35)

	# The arm's motion: a dip to scoop, a tip to pour (in camera space, about the bucket's bottom).
	var offset := Vector3.ZERO
	var tip := 0.0
	var pouring := 0.0
	if _anim != "":
		_anim_t += delta
		var length := 0.55 if _anim == "scoop" else 0.9
		var a := clampf(_anim_t / length, 0.0, 1.0)
		var bell := sin(a * PI)
		if _anim == "scoop":
			offset = Vector3(-0.04, -0.12, -0.12) * bell
			tip = 0.9 * bell
		else:
			offset = Vector3(-0.05, 0.03, -0.1) * bell
			tip = 1.5 * smoothstep(0.0, 0.35, a) * (1.0 - smoothstep(0.7, 1.0, a))
			pouring = smoothstep(0.2, 0.4, a) * (1.0 - smoothstep(0.65, 0.85, a))
		if _anim_t >= length:
			_anim = ""
	position = REST + offset
	rotation = Vector3(0.12 - tip, -0.35, 0.05)  # tipped forward: its mouth away from the view

	# The water: a disc at its fill (the bucket's radius there), tilted by the slosh, level-ish against
	# the bucket's own tip.
	var f := clampf(fill, 0.0, 1.0)
	_water.visible = f > 0.01
	if _water.visible:
		var h := WALL + (HEIGHT - 2.0 * WALL) * f
		var r := lerpf(R_BOTTOM, R_TOP, h / HEIGHT) - WALL
		_water.position = Vector3(0.0, h, 0.0)
		_water.rotation = Vector3(_slosh.x + tip * 0.6, 0.0, _slosh.y)
		_water.scale = Vector3(r, 1.0, r)
	# The stream while pouring: from the front lip down out of view.
	_stream.visible = pouring > 0.02
	if _stream.visible:
		var lip := global_transform * Vector3(0.0, HEIGHT, -R_TOP)
		var drop := 1.2
		_stream.global_transform = Transform3D(Basis.from_scale(Vector3(1.0, drop, 1.0)), lip - Vector3(0.0, drop * 0.5, 0.0))
		_stream_mat.albedo_color.a = 0.6 * pouring


## The bucket: staves (a tapered wall, outside and in, the staves' seams in their colour), two iron
## hoops, a rim, a bottom, and a handle arc over it.
func _bucket_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var wood_a := Color(0.55, 0.38, 0.22)
	var wood_b := Color(0.47, 0.31, 0.17)
	var iron := Color(0.2, 0.2, 0.22)
	for i in SEGMENTS:
		var a0 := TAU * i / SEGMENTS
		var a1 := TAU * (i + 1) / SEGMENTS
		var c := wood_a if i % 2 == 0 else wood_b
		# Outside and inside of the wall.
		_quad(st, _ring(a0, R_BOTTOM, 0.0), _ring(a1, R_BOTTOM, 0.0), _ring(a1, R_TOP, HEIGHT), _ring(a0, R_TOP, HEIGHT), c)
		_quad(st, _ring(a1, R_BOTTOM - WALL, WALL), _ring(a0, R_BOTTOM - WALL, WALL), _ring(a0, R_TOP - WALL, HEIGHT), _ring(a1, R_TOP - WALL, HEIGHT), c.darkened(0.25))
		# The rim.
		_quad(st, _ring(a0, R_TOP, HEIGHT), _ring(a1, R_TOP, HEIGHT), _ring(a1, R_TOP - WALL, HEIGHT), _ring(a0, R_TOP - WALL, HEIGHT), c.lightened(0.1))
		# The bottom, outside and in.
		_tri(st, Vector3.ZERO, _ring(a1, R_BOTTOM, 0.0), _ring(a0, R_BOTTOM, 0.0), c.darkened(0.3))
		_tri(st, Vector3(0.0, WALL, 0.0), _ring(a0, R_BOTTOM - WALL, WALL), _ring(a1, R_BOTTOM - WALL, WALL), c.darkened(0.35))
		# Two hoops, standing a little proud of the wall.
		for y: float in [0.025, HEIGHT - 0.03]:
			var t0 := y / HEIGHT
			var t1 := (y + 0.014) / HEIGHT
			var r0 := lerpf(R_BOTTOM, R_TOP, t0) + 0.002
			var r1 := lerpf(R_BOTTOM, R_TOP, t1) + 0.002
			_quad(st, _ring(a0, r0, y), _ring(a1, r0, y), _ring(a1, r1, y + 0.014), _ring(a0, r1, y + 0.014), iron)
	# The handle: a flat iron arc from side to side over the top.
	var hs := 12
	for i in hs:
		var b0 := PI * i / hs
		var b1 := PI * (i + 1) / hs
		var p0 := Vector3(cos(b0) * (R_TOP + 0.004), HEIGHT - 0.03 + sin(b0) * 0.11, 0.0)
		var p1 := Vector3(cos(b1) * (R_TOP + 0.004), HEIGHT - 0.03 + sin(b1) * 0.11, 0.0)
		var w := Vector3(0.0, 0.0, 0.006)
		_quad(st, p0 - w, p1 - w, p1 + w, p0 + w, iron)
		_quad(st, p0 + w, p1 + w, p1 - w, p0 - w, iron)
	st.generate_normals()
	return st.commit()


func _ring(a: float, r: float, y: float) -> Vector3:
	return Vector3(cos(a) * r, y, sin(a) * r)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, col: Color) -> void:
	_tri(st, a, b, c, col)
	_tri(st, a, c, d, col)


func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, col: Color) -> void:
	st.set_color(col)
	st.add_vertex(a)
	st.set_color(col)
	st.add_vertex(b)
	st.set_color(col)
	st.add_vertex(c)
