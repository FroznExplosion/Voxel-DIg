class_name RockBelt
extends Node
## The belt of floating rocks round the planet here (Docs/Space.md): a ring over its equator (SolarSystem.belt), where the view does not turn with
## the planet any more. The ring is cut into cells; each has its rocks, by the system's number, the planet's and the cell's own, so they are the
## same every time. Those near the player are voxels (VoxelRocks); all the others are in one mesh (rock_far.gdshader) of the same shapes, and the two
## fade into each other. One that was dug or built on stays as it was left, in a file beside the planet's save.

const CELL_M := 170.0
const IN_CELL := 6
const WIDE_M := 130.0  ## to each side of the ring's middle
const THICK_M := 70.0
const NEAR_M := 430.0
const BACK_M := 480.0  ## from here on the mesh comes back
const GONE_M := 560.0
const FADE_S := 0.6
const HIGH := [0.0, 32.0, 0.05, 110.0]  ## from low ground none is seen, from a high mountain they are: they come between these heights (a share of the planet's radius, and metres)
const SIZES := [1.2, 8.0]  ## radius, metres: most are small
const SIDE := 5  ## squares along a face of a far rock

var space: Space
var rocks: VoxelRocks
var out := 0.0  ## the ring's radius; 0: no belt here
var all := {}  ## key -> {index, seed, size, at (in space's axes, from the planet's middle), turned, spin, drift, show}
var far_ms := 0.0  ## what making the mesh took, on a worker
var _drawn_by: VoxelRenderer
var _look := 0
var _far: MeshInstance3D
var _mat: ShaderMaterial
var _img: Image
var _tex: ImageTexture
var _task := -1
var _made: Array = []
var _left: Array = []  ## [task, rocks, frames]: let go, and not ended yet
var _fading := {}  ## key -> true
var _here := {}  ## key -> what get_rocks says of its biggest part


const FREE := 90000  ## cells from here on: what the player froze out of water, a number each

var _read: VoxelRocks  ## the next planet's, read from its file on a thread while it was flown to (read_ahead)
var _read_from := ""


## On a thread: the file of the planet that is made ready, or the frame the player came over waited for it (60 ms for two dug rocks).
func read_ahead(at: String) -> void:
	if at == "" or not FileAccess.file_exists(at):
		return
	var r := VoxelRocks.new()
	if r.from_bytes(FileAccess.get_file_as_bytes(at)):
		_read = r
		_read_from = at


## Another planet: its belt, and its rocks as they were left.
func begin() -> void:
	let_go()
	var b := space.system.bodies[space.here]
	out = SolarSystem.belt(b.radius) if int(b.parent) < 0 else 0.0
	if out == 0.0:
		return
	var at := file()
	var there := _read != null and _read_from == at and at != ""
	rocks = _read if there else VoxelRocks.new()
	_read = null
	rocks.set_frame(space.turn().inverse())
	if not there and at != "" and FileAccess.file_exists(at) and not rocks.from_bytes(FileAccess.get_file_as_bytes(at)):
		push_warning("RockBelt: %s could not be read" % at)
	_list()
	var was := {}
	for k: Dictionary in rocks.get_kept():
		if not all.has(k.key) and int(k.key) / 1600000 == space.here:
			if int(k.key) / 16 % 100000 >= FREE:
				_add_free(k.key, k.at, 2.0)
			else:
				_add_one(int(k.key) / 16 % 100000, int(k.key) % 16)  # (dug when the belt was wider: it is where it was left)
		if all.has(k.key) and (not was.has(k.key) or k.voxels > was[k.key]):
			was[k.key] = k.voxels
			all[k.key].at = k.at
			all[k.key].turned = k.turned
	for key: int in all:
		all[key].show = 0.0 if rocks.is_gone(key) else 1.0
	_make_far()


var _listed := 0


## Every rock of the belt, as it is made.
func _list() -> void:
	all.clear()
	_listed = 0
	for cell in _cells():
		for j in IN_CELL:
			_add_one(cell, j)


func _add_free(key: int, at: Vector3, size_: float) -> void:  # (no shape of it is in the mesh of the far ones)
	all[key] = {"index": -1, "seed": 0, "size": size_, "at": at, "turned": Basis(), "spin": Vector3.ZERO, "drift": Vector3.ZERO, "show": 0.0}


## A ball of `value` out in the open at p (the planet's axes), afloat there from now on. False: there is no belt here to keep it.
func put_free(p: Vector3, radius: float, value: int, velocity := Vector3.ZERO) -> bool:
	if rocks == null:
		return false
	var key := (space.here * 100000 + FREE) * 16
	while all.has(key) or rocks.has(key):
		key += 16
	if key / 16 % 100000 < FREE:
		return false
	var at := space.turn() * p
	_add_free(key, at, radius)
	rocks.add_ball(key, at, radius, value, space.turn() * velocity)
	return true


func _cells() -> int:
	return int(TAU * out / CELL_M)


func _add_one(cell: int, j: int) -> void:
	var key := (space.here * 100000 + cell) * 16 + j
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([Space.number, key])
	if rng.randf() < 0.25:
		return
	var ax := _axes()
	var a := (cell + rng.randf()) / _cells() * TAU
	var r := out + rng.randf_range(-WIDE_M, WIDE_M)
	var at := ax[0] * cos(a) * r + ax[1] * sin(a) * r + ax[2] * rng.randf_range(-THICK_M, THICK_M)
	var size_ := lerpf(SIZES[0], SIZES[1], pow(rng.randf(), 1.7))
	var spin := Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.14 / sqrt(size_)
	var drift := Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.08
	all[key] = {"index": _listed, "seed": rng.randi() & 0x7FFFFFFF, "size": size_, "at": at, "turned": Basis(), "spin": spin, "drift": drift, "show": 1.0}
	_listed += 1


func let_go() -> void:
	if _task >= 0:
		_left.append([_task, null])  # (not waited for: the player is on the way to another planet, and it stood still for up to a second)
		_task = -1
	if _far != null:
		_far.queue_free()
		_far = null
	if _drawn_by != null:
		_drawn_by.set_rocks(null)
		_drawn_by = null
	if rocks != null:
		_left.append([-1, rocks, 8])  # (its own workers may be at it still: ended on a thread, once no picture has it any more)
	rocks = null
	out = 0.0
	all.clear()
	_fading.clear()
	_here.clear()


## What is left of the belts before: taken up as it ends. `now`: all of it, waited for (the game ends).
func _clear_left(now := false) -> void:
	for k in range(_left.size() - 1, -1, -1):
		var l: Array = _left[k]
		if l[0] >= 0:
			if now or WorkerThreadPool.is_task_completed(l[0]):
				WorkerThreadPool.wait_for_task_completion(l[0])
				_left.remove_at(k)
		elif now:
			_left.remove_at(k)
		else:
			l[2] -= 1
			if l[2] <= 0:
				var hold := [l[1]]
				l[1] = null
				l[0] = WorkerThreadPool.add_task(func() -> void: hold.clear(), false, "old rocks")


func _exit_tree() -> void:
	let_go()
	_clear_left(true)


func file() -> String:
	var p := space.scene.saver.path
	return p.get_basename() + "_rocks.dat" if p != "" else ""


func save() -> void:
	if rocks == null or file() == "" or int(rocks.get_stats().changed) == 0:
		return
	var f := FileAccess.open(file() + ".new", FileAccess.WRITE)
	if f == null:
		return
	f.store_buffer(rocks.to_bytes())
	f.close()
	DirAccess.rename_absolute(file() + ".new", file())


## The ring's own axes, in space: two in its plane, and the one it lies round.
func _axes() -> Array[Vector3]:
	var n: Vector3 = space.system.bodies[space.here].axis
	var u := n.cross(Vector3(0.0, 0.0, 1.0)).normalized()
	return [u, n.cross(u), n]


## Of the ring's middle, the place nearest to p (the planet's axes).
func nearest(p: Vector3) -> Vector3:
	var q := space.turn() * p
	var n: Vector3 = space.system.bodies[space.here].axis
	var flat := q - n * q.dot(n)
	if flat.length() < 1.0:
		flat = _axes()[0]
	return space.turn().inverse() * (flat.normalized() * out)


func frame(delta: float) -> void:
	if not _left.is_empty():
		_clear_left()
	if rocks == null:
		return
	var p := space.scene.camera.global_position
	rocks.set_frame(space.turn().inverse())
	if _drawn_by != space.scene.renderer:
		if _drawn_by != null:
			_drawn_by.set_rocks(null)
		_drawn_by = space.scene.renderer
		_drawn_by.set_rocks(rocks)
	_look += 1
	if _look % 10 == 0:
		_around(p)
	rocks.update(delta)
	_show_far(delta, p)
	var got := rocks.take_dug()
	if not got.is_empty():
		space.scene.tool.dug(got)
		space.scene.items.add_dug(got)
		space.scene.saver.changed()
	var filled := rocks.take_filled()
	if not filled.is_empty():
		space.scene.items.add_filled(filled)
		space.scene.saver.changed()


func is_busy() -> bool:
	return rocks != null and int(rocks.get_stats().digging) > 0


func _around(p: Vector3) -> void:
	_here.clear()
	for r: Dictionary in rocks.get_rocks():
		if all.has(r.key) and (not _here.has(r.key) or r.voxels > _here[r.key].voxels):
			_here[r.key] = r
	var q := space.turn() * p
	for key: int in _here:
		# As it is now it is seen from afar, and comes back.
		var r: Dictionary = _here[key]
		var one: Dictionary = all[key]
		one.at = space.turn() * (r.position as Vector3)
		one.turned = (r.own as Transform3D).basis
		var want := 1.0 if one.at.distance_to(q) > BACK_M or not (r.drawn or space.scene.renderer == null) else 0.0
		if not is_equal_approx(one.show, want):
			one["want"] = want
			_fading[key] = true
		_put(one)
	rocks.keep_near(q, GONE_M)
	for key: int in all:
		var one: Dictionary = all[key]
		if one.at.distance_to(q) < NEAR_M and not _here.has(key) and not rocks.has(key):
			rocks.add_rock(key, one.seed, one.size, one.at, one.drift, one.spin, one.turned)


# ---------------------------------------------------------------------------
# The far ones

func _make_far() -> void:
	var list := all.values().filter(func(o: Dictionary) -> bool: return o.index >= 0).map(func(o: Dictionary) -> Array: return [o.index, o.seed, o.size])
	var made := []  # (its own: one let go may end after the next began)
	_made = made
	_task = WorkerThreadPool.add_task(func() -> void:
		var t0 := Time.get_ticks_usec()
		var at := PackedVector3Array()
		var n := PackedVector3Array()
		var c := PackedColorArray()
		var uv := PackedVector2Array()
		var tri := PackedInt32Array()
		for o: Array in list:
			var s := VoxelRocks.far_shape(o[1], o[2], SIDE)
			var base := at.size()
			at.append_array(s[0])
			n.append_array(s[1])
			c.append_array(s[2])
			var mine := PackedVector2Array()
			mine.resize(s[0].size())
			mine.fill(Vector2(o[0], o[2]))
			uv.append_array(mine)
			for i: int in s[3]:
				tri.append(base + i)
		made.append([at, n, c, uv, tri, (Time.get_ticks_usec() - t0) / 1000.0]), false, "far rocks")


func _put(one: Dictionary) -> void:
	if _img == null or one.index < 0:
		return
	var q := Quaternion((one.turned as Basis).orthonormalized())
	_img.set_pixel(one.index, 0, Color(one.at.x, one.at.y, one.at.z, one.show))
	_img.set_pixel(one.index, 1, Color(q.x, q.y, q.z, q.w))


func _show_far(delta: float, p: Vector3) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		var m: Array = _made[0]
		far_ms = m[5]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = m[0]
		arrays[Mesh.ARRAY_NORMAL] = m[1]
		arrays[Mesh.ARRAY_COLOR] = m[2]
		arrays[Mesh.ARRAY_TEX_UV] = m[3]
		arrays[Mesh.ARRAY_INDEX] = m[4]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.custom_aabb = AABB(Vector3.ONE * -out * 1.3, Vector3.ONE * out * 2.6)
		_img = Image.create_empty(maxi(all.size(), 1), 2, false, Image.FORMAT_RGBAF)
		for key: int in all:
			_put(all[key])
		_tex = ImageTexture.create_from_image(_img)
		_mat = ShaderMaterial.new()
		_mat.shader = load("res://shaders/rock_far.gdshader")
		_mat.set_shader_parameter("rocks", _tex)
		mesh.surface_set_material(0, _mat)
		_far = MeshInstance3D.new()
		_far.mesh = mesh
		_far.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_far)
	if _far == null:
		return
	var scene := space.scene
	_far.global_transform = Transform3D(space.turn().inverse(), Vector3.ZERO)
	var r := scene.planet.get_radius()
	_mat.set_shader_parameter("all_show", smoothstep(HIGH[0] * r + HIGH[1], HIGH[2] * r + HIGH[3], p.length() - r))
	_mat.set_shader_parameter("sun_dir", PlanetScene.sun_now)
	var sun := space.seen_at(-1)
	_mat.set_shader_parameter("space_shade", space.shade_here)
	_mat.set_shader_parameter("space_sun", Vector4(sun.x, sun.y, sun.z, SolarSystem.SUN_RADIUS))
	_mat.set_shader_parameter("planet_radius", scene.planet.get_radius())
	var l := scene.light_now
	_mat.set_shader_parameter("sun_color", Vector3(l[0].r, l[0].g, l[0].b))
	_mat.set_shader_parameter("sky_color", Vector3(l[1].r, l[1].g, l[1].b))
	_mat.set_shader_parameter("ground_color", Vector3(l[2].r, l[2].g, l[2].b))
	for key: int in _fading.keys():
		var one: Dictionary = all[key]
		one.show = move_toward(one.show, one.want, delta / FADE_S)
		if is_equal_approx(one.show, one.want):
			_fading.erase(key)
		_put(one)
	if not _fading.is_empty() or _look % 10 == 0:
		_tex.update(_img)
