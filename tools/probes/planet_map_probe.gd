extends SceneTree

## Edits on the planet's far map (Docs/PlanetPlan.md section 15), headless, against the voxels:
##  1. Edits (big, small, overlapping, digs into fills, fills in digs, an overhang) in the middle of a
##     face, over a cube edge and at a cube corner: every texel near them holds the top of the voxels
##     there (VoxelRings.raycast straight down), but for rounding and the balls' rims.
##  2. Texels away from them are as baked; every tile's maximum is its texels'.
##  3. A shaft dug by many small digs shows (no skin left over it).
##  4. Pieces cut loose and set down (made on this grid and on another area's), at the same three places: the
##     same comparison; a slab put on the ground and cut out again leaves the map as it was.
##  5. What an edit costs.
##     godot --headless --path . --script res://tools/probes/planet_map_probe.gd

const SEED := 7
const S := 1024
var _n := 0
var _bad := 0


func _init() -> void:
	_run.call_deferred()


func check(what: String, ok: bool, detail: String) -> void:
	_n += 1
	if not ok:
		_bad += 1
	print("[planet_map] %2d %s  %s  (%s)" % [_n, "ok  " if ok else "FAIL", what, detail])


## [face, i, j, the direction of its middle] of the map's texels within `n` of the one under `c`, on every face.
func _texels(planet: VoxelPlanet, c: Vector3, n: int) -> Array:
	var out := []
	for f in 6:
		var gc := planet.to_grid(f, c * 2000.0)
		if is_nan(gc.x):
			continue
		var ci := floori((gc.x / 32768.0 * 0.5 + 0.5) * S)
		var cj := floori((gc.z / 32768.0 * 0.5 + 0.5) * S)
		for j in range(maxi(0, cj - n), mini(S, cj + n + 1)):
			for i in range(maxi(0, ci - n), mini(S, ci + n + 1)):
				out.append([f, i, j, planet.to_world(f, Vector3(((i + 0.5) / S * 2.0 - 1.0) * 32768.0, 3600.0, ((j + 0.5) / S * 2.0 - 1.0) * 32768.0)).normalized()])
	return out


func _pieces(planet: VoxelPlanet, baked: VoxelPlanet, rng: RandomNumberGenerator) -> void:
	var changed := 0
	var off := 0
	var worst := 0.0
	var faces := {}
	var ms := 0.0
	var count := 0
	# (Beside the balls' places.)
	for spot: Vector3 in [Vector3(-0.3, 1.0, 0.2), Vector3(1.0, 1.0, -0.31), Vector3(1.0, -1.0, 1.0)]:
		var c := spot.normalized()
		var side := c.cross(Vector3(0.3, 0.5, -0.8)).normalized()
		var own := planet.chart_centred(c, side)
		var other := planet.chart_centred(c.rotated(side, 0.12), side.rotated(c, 0.7))
		var rings := VoxelRings.new()
		rings.set_planet_chart(own)
		rings.create(1, SEED, 0)
		for k in 24:
			var d := c.rotated(side, rng.randf_range(-0.02, 0.02)).rotated(c.cross(side), rng.randf_range(-0.02, 0.02))
			var chart := own if k % 3 != 0 else other
			var g: Vector3 = planet.chart_to_grid(chart, d * (planet.surface_radius(d) + rng.randf_range(-3.0, 3.0)))
			var e := VoxelMaskEdits.debug_box(chart, Vector3i(g), Vector3i(rng.randi_range(40, 300), rng.randi_range(20, 120), rng.randi_range(40, 300)), k % 2, 900)
			rings.play_mask_edits(e)
			var t0 := Time.get_ticks_usec()
			planet.edit_pieces(e)
			ms += (Time.get_ticks_usec() - t0) / 1000.0
			count += 1
		while rings.is_catching_up():  # big pieces of another grid are worked out on a worker
			rings.update(c * 2000.0, 8.0, 64 << 20)
			OS.delay_msec(1)
		for t in _texels(planet, c, 30):
			var y: int = planet.map_texel(t[0], t[1], t[2])
			if y == baked.map_texel(t[0], t[1], t[2]):
				continue
			changed += 1
			faces[t[0]] = true
			var h: Dictionary = rings.raycast(t[3] * 2350.0, -t[3], 700.0)
			var apart := absf(((h.position as Vector3).length() + 0.025 - 1820.0) / 0.05 - y) * 0.05
			worst = maxf(worst, apart)
			off += 1 if apart > 0.3 else 0
	check("pieces cut loose and set down: the map's texels hold the top of the voxels", changed > 100 and faces.size() >= 4 and off <= changed / 50,
			"%d texels changed on %d faces, %d over 0.3 m off (the pieces' edges, on another area's grid), at most %.1f m; %.3f ms a piece" % [changed, faces.size(), off, worst, ms / count])
	# A slab on the ground, then out again.
	var c2 := Vector3(0.2, -0.3, -1.0).normalized()
	var q := planet.chart_centred(c2, c2.cross(Vector3.UP).normalized())
	var at := Vector3i(planet.chart_to_grid(q, c2 * (planet.surface_radius(c2) + 2.0)))
	var lifted := 0
	var left := 0
	planet.edit_pieces(VoxelMaskEdits.debug_box(q, at, Vector3i(200, 90, 200), 1, 900))
	for t in _texels(planet, c2, 8):
		lifted += 1 if planet.map_texel(t[0], t[1], t[2]) == at.y + 90 else 0
	planet.edit_pieces(VoxelMaskEdits.debug_box(q, at, Vector3i(200, 90, 200), 0, 0))
	for t in _texels(planet, c2, 8):
		left += 1 if absi(planet.map_texel(t[0], t[1], t[2]) - baked.map_texel(t[0], t[1], t[2])) > 20 else 0
	check("a slab set down shows at its top, and cut loose again it is gone", lifted >= 9 and left == 0, "%d texels at its top, %d still not as baked" % [lifted, left])


func _run() -> void:
	var planet := VoxelPlanet.new()
	planet.create(SEED, S)
	var baked := VoxelPlanet.new()
	baked.create(SEED, S)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var touched := {}  # texels compared
	for spot in [["mid-face", Vector3(0.3, 1.0, 0.2)], ["a cube edge", Vector3(1.0, 1.0, 0.13)], ["a cube corner", Vector3(1.0, 1.0, 1.0)]]:
		var c: Vector3 = (spot[1] as Vector3).normalized()
		var side := c.cross(Vector3(0.3, 0.5, -0.8)).normalized()
		var rings := VoxelRings.new()
		rings.set_planet_chart(planet.chart_centred(c, side))
		rings.create(1, SEED, 0)
		var ops := []
		var g := planet.surface_radius(c)
		ops.append([c * g, 20.0, 0])
		ops.append([c * (g + 4.0) + side * 22.0, 15.0, 1])
		ops.append([c * (g + 6.0) + side * 26.0, 8.0, 0])
		ops.append([c * (g + 45.0) - side * 25.0, 12.0, 1])  # floating
		ops.append([c * (g - 14.0) - side * 40.0, 8.0, 0])  # a cave: no change from above
		for k in 25:
			var d := c.rotated(side, rng.randf_range(-0.03, 0.03)).rotated(c.cross(side), rng.randf_range(-0.03, 0.03))
			ops.append([d * (planet.surface_radius(d) + rng.randf_range(-5.0, 5.0)), rng.randf_range(1.0, 12.0), k % 2])
		for o in ops:
			rings.edit_sphere(o[0], o[1], o[2], VoxelRings.make_value(Color(0.5, 0.4, 0.3), 2))
			planet.edit_sphere(o[0], o[1], o[2])
		var seen := {}
		var far_off := 0
		var changed := 0
		var sum := 0.0
		for f in 6:
			var gc := planet.to_grid(f, c * 2000.0)
			if is_nan(gc.x):
				continue
			var ci := floori((gc.x / 32768.0 * 0.5 + 0.5) * S)
			var cj := floori((gc.z / 32768.0 * 0.5 + 0.5) * S)
			for j in range(maxi(0, cj - 40), mini(S, cj + 41)):
				for i in range(maxi(0, ci - 40), mini(S, ci + 41)):
					var d := planet.to_world(f, Vector3(((i + 0.5) / S * 2.0 - 1.0) * 32768.0, 3600.0, ((j + 0.5) / S * 2.0 - 1.0) * 32768.0)).normalized()
					touched[f * S * S + j * S + i] = true
					if planet.map_texel(f, i, j) == baked.map_texel(f, i, j):
						if (i + j) % 7 != 0:
							continue  # unchanged ones: a sample
					else:
						changed += 1
					var h: Dictionary = rings.raycast(d * 2350.0, -d, 700.0)
					var top: float = ((h.position as Vector3).length() + 0.025 - 1820.0) / 0.05
					var off := absf(top - planet.map_texel(f, i, j)) * 0.05
					seen[f] = true
					sum += off
					if off > 1.5:
						far_off += 1
		check("%s: the map's texels hold the top of the voxels" % spot[0], changed > 200 and far_off <= changed / 20,
				"%d texels changed on %d faces, %d over 1.5 m off (balls' rims)" % [changed, seen.size(), far_off])
	var moved := 0
	var bad_tiles := 0
	for f in 6:
		for tj in S / 16:
			for ti in S / 16:
				if planet.map_tile_max(f, ti, tj) == baked.map_tile_max(f, ti, tj) and (ti + tj * 3) % 11 != 0:
					continue
				var m := -32768
				for j in 16:
					for i in 16:
						m = maxi(m, planet.map_texel(f, ti * 16 + i, tj * 16 + j))
				if m != planet.map_tile_max(f, ti, tj):
					bad_tiles += 1
	for k in 200000:
		var f := rng.randi() % 6
		var i := rng.randi() % S
		var j := rng.randi() % S
		if not touched.has(f * S * S + j * S + i) and planet.map_texel(f, i, j) != baked.map_texel(f, i, j):
			moved += 1
	check("texels away from the edits are as baked, tiles hold their texels' maximum", moved == 0 and bad_tiles == 0,
			"%d of 200000 moved, %d tiles wrong" % [moved, bad_tiles])

	# A 12 m shaft of 0.8 m digs at a texel's centre.
	var t := planet.to_world(2, Vector3((200.5 / S * 2.0 - 1.0) * 32768.0, 3600.0, (300.5 / S * 2.0 - 1.0) * 32768.0)).normalized()
	var top0 := planet.surface_radius(t)
	for k in 24:
		planet.edit_sphere(t * (top0 - 0.5 * k), 0.8, 0)
	var deep := top0 - (1820.0 + planet.map_texel(2, 200, 300) * 0.05)
	check("a shaft of small digs shows", absf(deep - 12.3) < 0.3, "%.2f m deep" % deep)

	_pieces(planet, baked, rng)

	for r in [0.5, 4.0, 20.0]:
		var t0 := Time.get_ticks_usec()
		for k in 500:
			var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
			planet.edit_sphere(d * planet.surface_radius(d), r, 0)
		print("[planet_map]    a %.1f m dig: %.3f ms mean" % [r, float(Time.get_ticks_usec() - t0) / 500000.0])
	print("[planet_map] %d checks, %d failed" % [_n, _bad])
	quit(0 if _bad == 0 else 1)
