class_name ItemIcons
extends RefCounted
## Item icons and the frames that spin them (Docs/Inventory.md), ported from brickcity's ItemIcons.
##
## Rendered ONCE, at load (`build`): every catalog item is a small 3D model, laid out FRAMES times in a row, each copy
## turned a further 1/FRAMES of a circle, one row an item, in one SubViewport. The picture is then copied ONCE into an
## ImageTexture (a read-back at load; none during play) and the viewport freed. A slot spins its icon by choosing the
## frame (`draw_icon`). Headless there are no icons and slots draw swatches. `model` is also what is held in the hand,
## what lies on the ground and what stands placed.

const SIZE := 56
const FRAMES := 32
const COLUMNS := 1
## World size of one cell; the models are fitted to 1.0.
const CELL := 1.8
const PITCH := -28.0
const YAW := 35.0

static var texture: Texture2D = null
static var ready := false
## The last build, ms on the main thread: the models made, the sheet read back.
static var made_ms := 0.0
static var read_ms := 0.0
static var _rows := {}
static var _viewport: SubViewport = null


## Render every catalog item's frames under `host` (any node in the tree).
## Await it; `ready` says it worked.
static func build(host: Node) -> void:
	ready = false
	texture = null
	_rows.clear()
	if DisplayServer.get_name() == "headless" or host == null or not host.is_inside_tree():
		return
	if _viewport != null and is_instance_valid(_viewport):
		_viewport.queue_free()
	var t0 := Time.get_ticks_usec()
	var ids := ItemCatalog.ids()
	var n := ids.size()
	var vp := SubViewport.new()
	vp.name = "ItemIcons"
	var rows := ceili(float(n) / COLUMNS)
	vp.size = Vector2i(COLUMNS * FRAMES * SIZE, rows * SIZE)
	vp.own_world_3d = true
	vp.transparent_bg = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR  # the project's FSR 2 would be used here too, and leaves no alpha
	vp.scaling_3d_scale = 1.0
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var basis := Basis.from_euler(Vector3(deg_to_rad(PITCH), deg_to_rad(YAW), 0.0))
	var w := COLUMNS * FRAMES * CELL
	var h := rows * CELL
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = h
	cam.near = 0.1
	cam.far = 200.0
	cam.transform = Transform3D(basis, basis * Vector3(w * 0.5, -h * 0.5, 60.0))
	cam.current = true
	var env := Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.background_color = Color(0, 0, 0, 0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.72, 0.72, 0.76)
	env.ambient_light_energy = 0.9
	cam.environment = env
	vp.add_child(cam)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(deg_to_rad(-55.0), deg_to_rad(-25.0), 0.0)
	sun.light_energy = 1.25
	vp.add_child(sun)
	var models := Node3D.new()
	vp.add_child(models)
	for i in n:
		_rows[ids[i]] = i
		var model := _model(ItemCatalog.get_def(ids[i]))
		var inner := model.get_child(0) as Node3D
		var spots: Array[Transform3D] = []
		for f in FRAMES:
			@warning_ignore("integer_division")
			var at := basis * Vector3((f + (i % COLUMNS) * FRAMES + 0.5) * CELL, -(i / COLUMNS + 0.5) * CELL, 0.0)
			spots.append(Transform3D(Basis(Vector3.UP, TAU * f / FRAMES), at) * inner.transform)
		for part: MeshInstance3D in inner.get_children():
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = part.mesh
			mm.instance_count = FRAMES
			for f in FRAMES:
				mm.set_instance_transform(f, spots[f] * part.transform)
			var mi := MultiMeshInstance3D.new()
			mi.multimesh = mm
			mi.material_override = part.material_override
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			models.add_child(mi)
		model.free()
	host.add_child(vp)
	_viewport = vp
	made_ms = (Time.get_ticks_usec() - t0) / 1000.0
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	if not is_instance_valid(vp):
		return
	models.queue_free()
	t0 = Time.get_ticks_usec()
	var img := vp.get_texture().get_image()
	read_ms = (Time.get_ticks_usec() - t0) / 1000.0
	vp.queue_free()
	_viewport = null
	if img == null or img.is_empty():
		return
	texture = ImageTexture.create_from_image(img)
	ready = true


static func has_icon(id: StringName) -> bool:
	return ready and _rows.has(id)


## Draw item `id` into `r`, turned `angle` radians (the nearest of FRAMES).
## False when there is no icon for it (then draw a swatch instead).
static func draw_icon(ci: CanvasItem, r: Rect2, id: StringName, angle := 0.0,
		tint := Color.WHITE) -> bool:
	if not has_icon(id):
		return false
	var frame := posmod(roundi(angle / TAU * FRAMES), FRAMES)
	ci.draw_texture_rect_region(texture, r, region(id, frame), tint)
	return true


## Where item `id`'s frame is on the sheet, pixels.
static func region(id: StringName, frame := 0) -> Rect2:
	var i := int(_rows[id])
	@warning_ignore("integer_division")
	return Rect2((frame + (i % COLUMNS) * FRAMES) * SIZE, (i / COLUMNS) * SIZE, SIZE, SIZE)


# ---------------------------------------------------------------------------
# The models, fitted to 1.0 and centred on their middle

static func _mat(c: Color, rough := 0.4, alpha := 1.0, glow := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(c.r, c.g, c.b, alpha)
	m.roughness = rough
	if alpha < 1.0:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	if glow:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = 0.8
	return m


static func _part(root: Node3D, mesh: Mesh, mat: Material, at: Vector3, rot := Basis()) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.transform = Transform3D(rot, at)
	root.add_child(mi)


static func _box(sz: Vector3) -> BoxMesh:
	var b := BoxMesh.new()
	b.size = sz
	return b


static func _cyl(top: float, bottom: float, h: float, seg := 20) -> CylinderMesh:
	var c := CylinderMesh.new()
	c.top_radius = top
	c.bottom_radius = bottom
	c.height = h
	c.radial_segments = seg
	return c


## Item `d`'s model, fitted to 1.0 on its longest side and centred on the origin.
static func _model(d: Dictionary) -> Node3D:
	var inner := Node3D.new()
	var col: Color = d.get("colour", Color(0.8, 0.8, 0.8))
	var kind := str(d.get("kind", ""))
	var look := str(d.get("model", ""))
	var dark := _mat(Color(0.16, 0.17, 0.19), 0.5)
	match look if look != "" else kind:
		"ingot":
			_part(inner, _box(Vector3(1.0, 0.24, 0.5)), _mat(col, 0.25), Vector3(0, 0.12, 0))
			_part(inner, _box(Vector3(0.8, 0.16, 0.36)), _mat(col.lightened(0.15), 0.25), Vector3(0, 0.32, 0))
		"ore":
			# Rock with lumps of it showing.
			_part(inner, _box(Vector3(0.9, 0.8, 0.9)), _mat(Color(0.5, 0.47, 0.44), 0.9), Vector3(0, 0.4, 0))
			var m := _mat(col, 0.35)
			for at: Vector3 in [Vector3(0.3, 0.7, 0.35), Vector3(-0.2, 0.45, 0.42), Vector3(0.42, 0.3, -0.1), Vector3(-0.42, 0.62, 0.0),
					Vector3(-0.1, 0.78, -0.2), Vector3(-0.25, 0.3, -0.42), Vector3(0.25, 0.6, -0.42), Vector3(-0.42, 0.2, 0.28)]:
				_part(inner, _box(Vector3(0.28, 0.24, 0.28)), m, at)
		"block":
			# A heap of voxels: a cube with its corners stepped.
			var glass := int(d.material) == 13
			var m := _mat(col, 0.15 if glass else 0.85, 0.55 if glass else 1.0)
			if glass:
				_part(inner, _box(Vector3(0.9, 0.9, 0.9)), m, Vector3.ZERO)
			else:
				_part(inner, _box(Vector3(0.75, 1.0, 0.75)), m, Vector3.ZERO)
				_part(inner, _box(Vector3(1.0, 0.75, 0.75)), _mat(col.darkened(0.06), 0.85), Vector3.ZERO)
				_part(inner, _box(Vector3(0.75, 0.75, 1.0)), _mat(col.lightened(0.05), 0.85), Vector3.ZERO)
		"fluid":
			if d.id == &"spring":
				_part(inner, _cyl(0.5, 0.5, 0.14), _mat(Color(0.5, 0.48, 0.45), 0.8), Vector3(0, 0.07, 0))
				_part(inner, _cyl(0.12, 0.2, 0.7), _mat(col, 0.1, 0.8), Vector3(0, 0.45, 0))
			else:
				var ball := SphereMesh.new()
				ball.radius = 0.5
				ball.height = 1.0
				ball.radial_segments = 20
				ball.rings = 10
				_part(inner, ball, _mat(col, 0.1, 0.8), Vector3.ZERO)
		"bucket":
			var m := _mat(col, 0.3)
			_part(inner, _cyl(0.44, 0.33, 0.75), m, Vector3(0, 0.375, 0))
			_part(inner, _cyl(0.39, 0.39, 0.02), _mat(col.darkened(0.6), 0.6), Vector3(0, 0.751, 0))
			var handle := TorusMesh.new()
			handle.inner_radius = 0.4
			handle.outer_radius = 0.45
			_part(inner, handle, m, Vector3(0, 0.75, 0), Basis(Vector3.RIGHT, PI * 0.5))
		"digger":
			# A drill pointing along -Z: a body, a grip, a collar, a stepped bit.
			var m := _mat(col, 0.3)
			_part(inner, _box(Vector3(0.26, 0.28, 0.5)), _mat(Color(0.85, 0.52, 0.14), 0.5), Vector3(0, 0, 0.2))
			_part(inner, _box(Vector3(0.14, 0.34, 0.16)), dark, Vector3(0, -0.28, 0.32), Basis(Vector3.RIGHT, 0.25))
			_part(inner, _box(Vector3(0.3, 0.1, 0.2)), dark, Vector3(0, 0.1, 0.2))
			for k in 4:
				_part(inner, _cyl(0.17 - 0.04 * k, 0.17 - 0.04 * k, 0.15), m if k % 2 == 0 else _mat(col.darkened(0.25), 0.3),
						Vector3(0, 0, -0.12 - 0.14 * k), Basis(Vector3.RIGHT, PI * 0.5))
		"scanner":
			# A box with a lit screen toward the eye and a dish ahead.
			_part(inner, _box(Vector3(0.6, 0.16, 0.8)), dark, Vector3.ZERO)
			_part(inner, _box(Vector3(0.46, 0.03, 0.42)), _mat(col, 0.2, 1.0, true), Vector3(0, 0.09, 0.12))
			_part(inner, _cyl(0.24, 0.1, 0.14), _mat(Color(0.7, 0.72, 0.76), 0.3), Vector3(0, 0.04, -0.46), Basis(Vector3.RIGHT, -PI * 0.5))
			_part(inner, _cyl(0.02, 0.02, 0.4), _mat(Color(0.7, 0.72, 0.76), 0.3), Vector3(0.24, 0.24, -0.3))
			_part(inner, _box(Vector3(0.07, 0.07, 0.07)), _mat(col, 0.2, 1.0, true), Vector3(0.24, 0.45, -0.3))
		"torch":
			_part(inner, _box(Vector3(0.1, 0.72, 0.1)), _mat(Color(0.42, 0.3, 0.2), 0.9), Vector3(0, 0.36, 0))
			_part(inner, _box(Vector3(0.15, 0.1, 0.15)), dark, Vector3(0, 0.74, 0))
			_part(inner, _box(Vector3(0.14, 0.18, 0.14)), _mat(col, 0.5, 1.0, true), Vector3(0, 0.88, 0))
			_part(inner, _box(Vector3(0.07, 0.1, 0.07)), _mat(Color(1.0, 0.92, 0.6), 0.5, 1.0, true), Vector3(0, 1.0, 0))
		"flashlight":
			# Lying along Z, its glass toward -Z.
			var along := Basis(Vector3.RIGHT, PI * 0.5)
			_part(inner, _cyl(0.1, 0.1, 0.66), _mat(col, 0.4), Vector3(0, 0, 0.14), along)
			_part(inner, _cyl(0.11, 0.17, 0.2), dark, Vector3(0, 0, -0.28), Basis(Vector3.RIGHT, -PI * 0.5) * Basis(Vector3.RIGHT, PI))
			_part(inner, _cyl(0.15, 0.15, 0.03), _mat(Color(1.0, 0.98, 0.9), 0.1, 1.0, true), Vector3(0, 0, -0.39), along)
			_part(inner, _box(Vector3(0.05, 0.03, 0.1)), _mat(Color(0.85, 0.25, 0.15), 0.4), Vector3(0, 0.11, 0.0))
		"backpack":
			var m := _mat(col, 0.7)
			var trim := _mat(col.darkened(0.3), 0.7)
			_part(inner, _box(Vector3(0.7, 0.9, 0.42)), m, Vector3(0, 0.45, 0))
			_part(inner, _box(Vector3(0.74, 0.2, 0.46)), trim, Vector3(0, 0.86, 0.01))
			_part(inner, _box(Vector3(0.46, 0.32, 0.12)), trim, Vector3(0, 0.3, 0.26))
			for x: float in [-0.2, 0.2]:
				_part(inner, _box(Vector3(0.08, 0.8, 0.06)), trim, Vector3(x, 0.45, -0.24))
		"furnace":
			_part(inner, _box(Vector3(1.0, 0.9, 0.8)), _mat(col, 0.8), Vector3(0, 0.45, 0))
			_part(inner, _box(Vector3(0.5, 0.32, 0.04)), _mat(Color(1.0, 0.45, 0.1), 0.3, 1.0, true), Vector3(0, 0.3, 0.41))
			_part(inner, _box(Vector3(0.22, 0.3, 0.22)), _mat(col.darkened(0.3), 0.8), Vector3(0.3, 1.05, -0.2))
		"table":
			_part(inner, _box(Vector3(1.0, 0.14, 0.8)), _mat(col, 0.6), Vector3(0, 0.73, 0))
			for x: float in [-0.4, 0.4]:
				for z: float in [-0.3, 0.3]:
					_part(inner, _box(Vector3(0.12, 0.66, 0.12)), _mat(col.darkened(0.3), 0.7), Vector3(x, 0.33, z))
			_part(inner, _box(Vector3(0.34, 0.06, 0.1)), _mat(Color(0.7, 0.72, 0.76), 0.3), Vector3(0.15, 0.83, 0.1), Basis(Vector3.UP, 0.5))
		"chest":
			_part(inner, _box(Vector3(1.0, 0.6, 0.72)), _mat(col, 0.6), Vector3(0, 0.3, 0))
			_part(inner, _box(Vector3(1.04, 0.24, 0.76)), _mat(col.darkened(0.25), 0.6), Vector3(0, 0.72, 0))
			_part(inner, _box(Vector3(0.14, 0.18, 0.06)), _mat(Color(0.95, 0.78, 0.3), 0.2), Vector3(0, 0.6, 0.39))
		_:
			_part(inner, _box(Vector3(0.8, 0.8, 0.8)), _mat(col, 0.5), Vector3.ZERO)
	# Fit: the biggest extent 1.0, the middle on the origin.
	var box := AABB()
	var first := true
	for c in inner.get_children():
		var mi := c as MeshInstance3D
		var b := mi.transform * mi.mesh.get_aabb()
		box = b if first else box.merge(b)
		first = false
	var k := 1.0 / maxf(box.get_longest_axis_size(), 0.001)
	inner.transform = Transform3D(Basis.from_scale(Vector3.ONE * k), -box.get_center() * k)
	var root := Node3D.new()
	root.add_child(inner)
	return root
