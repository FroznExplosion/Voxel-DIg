extends SceneTree

## The planet's save file (Docs/PlanetPlan.md section 20), headless: VoxelPlanetSave. (With water, falling pieces
## and the player, in the real scene: `--planet-shots --part=save`, then `--part=load`.)
##  1. Edits (spheres, pieces) written and read back: the same voxels in several areas; saved again, the same bytes.
##  2. A damaged save: the one before it is loaded, the damaged one kept. Both damaged: none loaded, both kept.
##  3. A save left half done (only the .tmp and the .bak there): the one before it is loaded.
##  4. A save from a newer version, or of another planet, is refused and left alone.
##  5. A save that cannot be written says so and leaves the one there is.
##  6. What it costs with 100,000 edits and 24 big pieces (printed).
##     godot --headless --path . --script res://tools/probes/planet_save_probe.gd

var dir := OS.get_cache_dir().path_join("voxel_dig_save_probe_%d" % OS.get_process_id())
const SEED := 7
var planet := VoxelPlanet.new()
var rng := RandomNumberGenerator.new()
var dirs: Array[Vector3] = []
var charts: Array[Quaternion] = []
var _n := 0
var _bad := 0


func _init() -> void:
	_run.call_deferred()


func check(what: String, ok: bool, detail: String) -> void:
	_n += 1
	if not ok:
		_bad += 1
	print("[planet_save] %2d %s  %s  (%s)" % [_n, "ok  " if ok else "FAIL", what, detail])


func _rings(a: int) -> VoxelRings:
	var r := VoxelRings.new()
	r.set_planet_chart(charts[a])
	r.create(1, SEED, 2)
	return r


func _store() -> VoxelPlanetEdits:
	var s := VoxelPlanetEdits.new()
	for a in dirs.size():
		s.add_area(dirs[a], charts[a])
	return s


## Edits are [centre, radius, mode, value] or VoxelMaskEdits.
func _add(s: VoxelPlanetEdits, list: Array) -> void:
	for e in list:
		if e is VoxelMaskEdits:
			s.add_masks(e)
		else:
			s.add_sphere(e[0], e[1], e[2], e[3])


func _play(r: VoxelRings, list: Array) -> void:
	for e in list:
		if e is VoxelMaskEdits:
			r.play_mask_edits(e)
		else:
			r.edit_sphere(e[0], e[1], e[2], e[3])
	while r.is_catching_up():  # big pieces of another grid are worked out on a worker
		r.update(Vector3.UP * 2000.0, 8.0, 64 << 20)
		OS.delay_msec(1)


## Rings of area `a` started from the store, their log landed.
func _started(s: VoxelPlanetEdits, a: int) -> VoxelRings:
	var r := _rings(a)
	s.start_rings(a, r)
	while r.is_waiting_for_edits():
		r.update(dirs[a] * 2100.0, 1.0, 1 << 20)
		OS.delay_msec(1)
	return r


func _at(a: int, arc_m: float) -> Vector3:
	var t := dirs[a].cross(Vector3.UP if absf(dirs[a].y) < 0.9 else Vector3.RIGHT).normalized().rotated(dirs[a], rng.randf() * TAU)
	return dirs[a].rotated(t, arc_m / 2000.0)


## `n` edits lying over one another in clumps around area `a`, and the clumps' places.
func _clump(a: int, n: int, spots: Array) -> Array:
	var out := []
	var at := Vector3.ZERO
	for i in n:
		if i % 10 == 0:
			var d := _at(a, rng.randf_range(0.0, 420.0))
			at = d * planet.surface_radius(d)
			spots.append(at)
		var c := at + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		var mode := rng.randi_range(0, 2)
		if i % 5 == 4:
			var r := VoxelRings.new()
			r.set_planet_chart(charts[a])
			var g: Vector3 = r.world_to_grid(c)
			out.append(VoxelMaskEdits.debug_box(charts[a], Vector3i(g), Vector3i(rng.randi_range(5, 90), rng.randi_range(5, 40), rng.randi_range(5, 40)), mode % 2, 1000 + i))
		else:
			out.append([c, rng.randf_range(0.3, 1.5), mode, 1000 + i])
	return out


## Voxels that differ around `spots`: [differing, not the bare ground].
func _differ(x: VoxelRings, y: VoxelRings, bare: VoxelRings, spots: Array, per := 400) -> Array:
	var bad := 0
	var edited := 0
	for s in spots:
		var g: Vector3 = x.world_to_grid(s)
		for k in per:
			var v := Vector3i(g) + Vector3i(rng.randi_range(-45, 45), rng.randi_range(-45, 45), rng.randi_range(-45, 45))
			var a: int = x.expected_voxel(0, v)
			bad += 1 if a != y.expected_voxel(0, v) else 0
			edited += 1 if a != bare.expected_voxel(0, v) else 0
	return [bad, edited]


func _nearest(a: int) -> int:
	var best := -1
	for b in dirs.size():
		if b != a and (best < 0 or dirs[b].dot(dirs[a]) > dirs[best].dot(dirs[a])):
			best = b
	return best


func _save(s: VoxelPlanetEdits, path: String, seed := SEED) -> VoxelPlanetSave:
	var v := VoxelPlanetSave.new()
	if not v.capture(seed, s, null, null, var_to_bytes({ "n": s.get_count() })) or not v.write(path):
		return null
	return v


## [what read says, the store, the save]
func _load(path: String, map: VoxelPlanet = null) -> Array:
	var v := VoxelPlanetSave.new()
	var found := v.read(path, SEED)
	var s := _store()
	if found == VoxelPlanetSave.LOADED:
		v.give_edits(s, map)
	return [found, s, v]


func _damage(path: String, at: int) -> void:
	var b := FileAccess.get_file_as_bytes(path)
	b[at] = b[at] ^ 0x10
	_put(path, b)


func _put(path: String, b: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(b)
	f.close()


func _clear() -> void:
	for n in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(n))


func _run() -> void:
	rng.seed = 5
	planet.create(SEED, 256)
	for f in 6:
		var u: Vector3 = planet.chart_axes(VoxCore.planet_face_chart(f))[1]
		for j in 5:
			for i in 5:
				var d := planet.to_world(f, Vector3((-1.0 + (2.0 * i + 1.0) / 5.0) * 32768.0, 3600.0, (-1.0 + (2.0 * j + 1.0) / 5.0) * 32768.0)).normalized()
				dirs.append(d)
				charts.append(planet.chart_centred(d, u))
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("a.save")

	# 1
	var store := _store()
	var near := _nearest(12)
	var spots := {}
	for a in [12, near, 77]:
		spots[a] = []
		_add(store, _clump(a, 150, spots[a]))
	var none := VoxelPlanetSave.new().read(path, SEED)
	_save(store, path)
	var got := _load(path)
	var bad := 0
	var edited := 0
	for a in [12, near, 77]:
		var r := _differ(_started(store, a), _started(got[1], a), _rings(a), spots[a])
		bad += r[0]
		edited += r[1]
	check("read back, the edits make the same voxels", none == VoxelPlanetSave.NONE and got[0] == VoxelPlanetSave.LOADED and bad == 0 and edited > 1000
			and got[1].get_count() == store.get_count() and got[1].get_mask_count() == store.get_mask_count(),
			"%d differ, %d edited; %d edits, %d of them pieces" % [bad, edited, got[1].get_count(), got[1].get_mask_count()])
	_save(got[1], dir.path_join("b.save"))
	check("saved again, the same file", FileAccess.get_file_as_bytes(path) == FileAccess.get_file_as_bytes(dir.path_join("b.save"))
			and bytes_to_var(got[2].get_state()) == { "n": store.get_count() }, "%d bytes" % FileAccess.get_file_as_bytes(path).size())

	# 2 (the second save has one edit more)
	var n0 := store.get_count()
	store.add_sphere(dirs[3] * 2000.0, 1.0, 0, 0)
	_save(store, path)
	_damage(path, 5000)
	var broken := FileAccess.get_file_as_bytes(path)
	got = _load(path)
	check("damaged, the save before it is loaded and the damaged one kept", got[0] == VoxelPlanetSave.LOADED and got[2].get_stats().previous and got[1].get_count() == n0
			and FileAccess.get_file_as_bytes(path + ".bad") == broken and not FileAccess.file_exists(path), "%d edits of %d" % [got[1].get_count(), n0 + 1])
	_clear()
	_save(store, path)
	_save(store, path)
	_put(path, FileAccess.get_file_as_bytes(path).slice(0, 3000))
	_put(path + ".bak", PackedByteArray([1, 2, 3]))
	got = _load(path)
	check("both damaged: neither is loaded, both are kept", got[0] == VoxelPlanetSave.BROKEN and got[1].get_count() == 0 and FileAccess.file_exists(path + ".bad")
			and FileAccess.file_exists(path + ".bak.bad"), "read says %d" % got[0])

	# 3
	_clear()
	_save(store, path)
	DirAccess.rename_absolute(path, path + ".bak")
	_put(path + ".tmp", PackedByteArray([1, 2, 3]))
	got = _load(path)
	var again: bool = _save(store, path) != null and _load(path)[0] == VoxelPlanetSave.LOADED
	check("ended in the middle of a save: the one before it is loaded, and saving goes on", got[0] == VoxelPlanetSave.LOADED and got[1].get_count() == n0 + 1 and again, "read says %d" % got[0])

	# 4
	_clear()
	_save(store, path)
	_save(store, path)
	var b := FileAccess.get_file_as_bytes(path)
	b.encode_u32(4, 99)
	_put(path, b)
	var newer: int = _load(path)[0]
	var kept := FileAccess.get_file_as_bytes(path) == b
	_save(store, path, SEED + 1)
	var other: int = _load(path)[0]
	check("a newer version's or another planet's is refused and left alone", newer == VoxelPlanetSave.NEWER and kept and other == VoxelPlanetSave.OTHER_PLANET and FileAccess.file_exists(path),
			"read says %d and %d" % [newer, other])

	# 5: a folder stands where the .tmp goes
	_clear()
	_save(store, path)
	b = FileAccess.get_file_as_bytes(path)
	DirAccess.make_dir_absolute(path + ".tmp")
	var refused: bool = _save(store, path) == null
	DirAccess.remove_absolute(path + ".tmp")
	check("one that cannot be written says so and leaves the one there is", refused and FileAccess.get_file_as_bytes(path) == b, "")

	# 6
	_clear()
	store = _store()
	for i in 100000:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		store.add_sphere(d * planet.surface_radius(d), rng.randf_range(0.15, 3.0), i % 2, 1000 + i % 7)
	var at: Vector3 = _rings(12).world_to_grid(dirs[12] * planet.surface_radius(dirs[12]))
	for k in 24:
		store.add_masks(VoxelMaskEdits.debug_box(charts[12], Vector3i(at) + Vector3i(300 * (k % 5), 70 * (k / 5), 0), Vector3i(256, 64, 256), 1, 777 + 10 * k, 8))
	var st := _save(store, path).get_stats()
	var t := Time.get_ticks_usec()
	got = _load(path, planet)
	var load_ms := (Time.get_ticks_usec() - t) / 1000.0
	check("100,000 edits and 24 big pieces", got[1].get_count() == 100024, "%.1f MB, %.1f in the file; main thread %.2f ms, written in %.0f ms on a thread; loaded in %.0f ms (the file %.0f)" % [
			st.raw_bytes / 1e6, st.file_bytes / 1e6, st.capture_ms, st.write_ms, load_ms, got[2].get_stats().read_ms])
	_clear()
	DirAccess.remove_absolute(dir)
	print("[planet_save] %d checks, %d failed" % [_n, _bad])
	quit(0 if _bad == 0 else 1)
