class_name RockBelt
extends Node
## The belt of floating rocks round the planet here (Docs/Space.md): a ring over its equator, 3 radii out, where the view does not turn with
## the planet any more. The ring is cut into cells; each has its rocks, by the system's number, the planet's and the cell's own, so they are the
## same every time. Only those near the player are there (VoxelRocks); one that was dug stays as it was left, in a file beside the
## planet's save.

const CELL_M := 170.0
const IN_CELL := 6
const WIDE_M := 130.0  ## to each side of the ring's middle
const THICK_M := 70.0
const NEAR_M := 430.0
const GONE_M := 560.0
const SIZES := [1.2, 8.0]  ## radius, metres: most are small

var space: Space
var rocks: VoxelRocks
var out := 0.0  ## the ring's radius; 0: no belt here
var _drawn_by: VoxelRenderer
var _look := 0
var _changed := 0


## Another planet: its belt, and its rocks as they were left.
func begin() -> void:
	let_go()
	var b := space.system.bodies[space.here]
	out = 3.0 * float(b.radius) + 700.0 if int(b.parent) < 0 else 0.0
	if out == 0.0:
		return
	rocks = VoxelRocks.new()
	rocks.set_frame(space.turn().inverse())
	_changed = 0
	var at := file()
	if at != "" and FileAccess.file_exists(at) and not rocks.from_bytes(FileAccess.get_file_as_bytes(at)):
		push_warning("RockBelt: %s could not be read" % at)


func let_go() -> void:
	if _drawn_by != null:
		_drawn_by.set_rocks(null)
		_drawn_by = null
	rocks = null
	out = 0.0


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
	var got := rocks.take_dug()
	if not got.is_empty():
		space.scene.tool.dug(got)
		space.scene.items.add_dug(got)
		space.scene.saver.changed()


func _around(p: Vector3) -> void:
	var q := space.turn() * p
	var ax := _axes()
	var high := q.dot(ax[2])
	var flat := Vector2(q.dot(ax[0]), q.dot(ax[1]))
	rocks.keep_near(q, GONE_M)
	if absf(high) > NEAR_M + THICK_M or absf(flat.length() - out) > NEAR_M + WIDE_M:
		return
	var cells := int(TAU * out / CELL_M)
	var mid := floori(fposmod(flat.angle(), TAU) / TAU * cells)
	for k in range(-4, 5):
		var cell := posmod(mid + k, cells)
		for j in IN_CELL:
			var key := (space.here * 100000 + cell) * 16 + j
			if rocks.has(key):
				continue
			var rng := RandomNumberGenerator.new()
			rng.seed = hash([Space.number, key])
			if rng.randf() < 0.25:
				continue
			var a := (cell + rng.randf()) / cells * TAU
			var r := out + rng.randf_range(-WIDE_M, WIDE_M)
			var at := ax[0] * cos(a) * r + ax[1] * sin(a) * r + ax[2] * rng.randf_range(-THICK_M, THICK_M)
			var size_ := lerpf(SIZES[0], SIZES[1], pow(rng.randf(), 1.7))
			if at.distance_to(q) > NEAR_M:
				continue
			var spin := Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.14 / sqrt(size_)
			var drift := Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.08
			rocks.add_rock(key, rng.randi() & 0x7FFFFFFF, size_, at, drift, spin)
