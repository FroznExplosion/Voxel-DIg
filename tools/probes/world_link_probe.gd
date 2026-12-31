extends "res://tools/probes/probe.gd"
## Copies of a planet kept alike by messages (scripts/net/world_link.gd, Docs/MultiplayerPlan.md). Headless, no connection: a
## post office here loses a fifth of the messages that may be lost, delivers all others late, out of order and some twice.
##  1. A host and two guests who all dig and build at once, and pieces the host's physics laid down, end with the same list.
##  2. ... and the same voxels, on every guest's own rings, on two areas' grids.
##  3. A guest who comes later, to a planet much dug about, gets it all.
##  4. The host makes no edit out of reach, too big, with a broken value or too many at once; bytes that are no message do nothing.
##  5. Another version or another planet is turned away. A guest whose edits are not the host's is told so.
##  6. What an edit and a pose take on the way.
##     godot --headless --path . --script res://tools/probes/world_link_probe.gd

const SEED := 7
var rng := RandomNumberGenerator.new()
var planet := VoxelPlanet.new()
var dirs: Array[Vector3] = []
var charts: Array[Quaternion] = []
var post := []  ## [to, from, bytes, frames left]
var links := {}
var sent_bytes := 0


class Copy:
	var edits := VoxelPlanetEdits.new()

	func make_edit(e: Variant) -> void:
		if e is VoxelMaskEdits:
			edits.add_masks(e)
		else:
			edits.add_sphere(e[0], e[1], e[2], e[3])


func _copy() -> Copy:
	var c := Copy.new()
	for a in dirs.size():
		c.edits.add_area(dirs[a], charts[a])
	return c


func _link(id: int) -> WorldLink:
	var l := WorldLink.new()
	l.send = func(to: int, bytes: PackedByteArray, sure: bool) -> void:
		sent_bytes += bytes.size()
		if not sure and rng.randf() < 0.2:
			return
		post.append([to, id, bytes, rng.randi_range(1, 12)])
		if rng.randf() < 0.1:
			post.append([to, id, bytes, rng.randi_range(1, 30)])
	links[id] = l
	return l


func _frames(n: int) -> void:
	for f in n:
		for l: WorldLink in links.values():
			l.frame(1.0 / 60.0)
		var due := post.filter(func(p: Array) -> bool: p[3] -= 1; return p[3] <= 0)
		post = post.filter(func(p: Array) -> bool: return p[3] > 0)
		for p: Array in due:
			if links.has(p[0]):
				links[p[0]].receive(p[1], p[2])


func _spot(a: int) -> Vector3:
	var t := dirs[a].cross(Vector3.UP).normalized().rotated(dirs[a], rng.randf() * TAU)
	var d := dirs[a].rotated(t, rng.randf_range(0.0, 0.004))
	return d * (planet.surface_radius(d) + rng.randf_range(-1.0, 1.0))


func _any_edit(l: WorldLink, a: int) -> void:
	var mode := rng.randi_range(0, 2)
	l.edit(_spot(a), rng.randf_range(0.3, 2.0), mode, 0 if mode == 0 else VoxelRings.make_value(Color(rng.randf(), rng.randf(), rng.randf()), 13))


func _voxels(c: Copy, a: int) -> PackedInt32Array:
	var r := VoxelRings.new()
	r.set_planet_chart(charts[a])
	r.create(1, SEED, 4)
	c.edits.start_rings(a, r)
	while r.is_waiting_for_edits():
		r.update(dirs[a] * 2100.0, 1.0, 1 << 20)
		OS.delay_msec(1)
	var out := PackedInt32Array()
	var g := Vector3i(r.world_to_grid(dirs[a] * planet.surface_radius(dirs[a])))
	for y in range(-24, 24, 3):
		for z in range(-150, 150, 5):
			for x in range(-150, 150, 5):
				out.append(r.expected_voxel(0, g + Vector3i(x, y, z)))
	return out


func _run() -> void:
	planet.create(SEED, 256)
	rng.seed = 4
	while dirs.size() < 2:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		if planet.surface_radius(d) > planet.get_radius() + 15.0:
			dirs.append(d)
			charts.append(planet.chart_centred(d, d.cross(Vector3(0.3, 0.5, 0.8)).normalized()))
	var truth := _copy()
	var host := _link(1)
	host.host(truth, SEED)
	var copies := [_copy(), _copy()]
	var strayed := [0]
	for k in 2:
		var g := _link(2 + k)
		g.strayed.connect(func(_at: int) -> void: strayed[0] += 1)
		g.join(copies[k], SEED)
	_frames(120)
	for f in 600:
		if f % 6 == 0:
			for id: int in links:
				links[id].pose(dirs[id % 2] * 2100.0, 0.1 * id, 0.2, true)
		if f % 4 == 0:
			_any_edit(links[1 + (f / 4) % 3], (1 + (f / 4) % 3) % 2)
		if f % 100 == 50:
			var at := _copy()  # a piece laid down on the host's own ground
			var g := Vector3i(0, roundi((planet.surface_radius(dirs[0]) - 2000.0) / 0.05) + 3600 + f / 20, 0)
			at.edits.add_masks(VoxelMaskEdits.debug_box(charts[0], g, Vector3i(20, 9, 14), 1, VoxelRings.make_value(Color(0.9, 0.2, 0.1), 3), 5))
			truth.make_edit(VoxelPlanetEdits.unpack(at.edits.pack(0, 1 << 20))[0])
		_frames(1)
	_frames(900)
	var n := truth.edits.get_count()
	var same := true
	for c: Copy in copies:
		same = same and c.edits.get_count() == n and c.edits.fingerprint(n) == truth.edits.fingerprint(n) and c.edits.pack(0, 1 << 28) == truth.edits.pack(0, 1 << 28)
	check("everybody's edits come to one list, the same everywhere", same and n >= 140 and truth.edits.get_mask_count() == 6 and strayed[0] == 0,
			"%d edits, %d of them pieces; the guests have %d and %d" % [n, truth.edits.get_mask_count(), copies[0].edits.get_count(), copies[1].edits.get_count()])
	var all := 0
	var apart := 0
	var solid := 0
	for a in 2:
		var v := _voxels(truth, a)
		var plain := _voxels(_copy(), a)
		for c: Copy in copies:
			var o := _voxels(c, a)
			for i in v.size():
				all += 1
				apart += 1 if o[i] != v[i] else 0
				solid += 1 if plain[i] != v[i] else 0
	check("... and to the same voxels", apart == 0 and solid > 2000, "%d looked at, %d of them edited, %d apart" % [all, solid, apart])
	check("everybody knows where the others are", host.poses.size() == 2 and links[2].poses.has(1) and links[2].poses.has(3) and not links[2].poses.has(2), "%s" % [links[2].poses.keys()])

	var late := _copy()
	var newcomer := _link(9)
	newcomer.join(late, SEED)
	var took := 0
	while late.edits.get_count() < n and took < 3000:
		_frames(1)
		took += 1
	check("one who comes later gets it all", late.edits.get_count() == n and late.edits.fingerprint(n) == truth.edits.fingerprint(n), "%d edits in %d frames" % [late.edits.get_count(), took])

	var no := []
	links[2].refused.connect(func(why: String) -> void: no.append(why))
	links[2].pose(dirs[0] * 2100.0, 0.0, 0.0, true)
	_frames(60)
	var glass := VoxelRings.make_value(Color.RED, 13)
	links[2].edit(-dirs[0] * 2100.0, 1.0, 0, 0)
	links[2].edit(dirs[0] * 2100.0, 500.0, 0, 0)
	links[2].edit(dirs[0] * 2100.0, NAN, 0, 0)
	links[2].edit(dirs[0] * 2100.0, 1.0, 7, 0)
	links[2].edit(dirs[0] * 2100.0, 1.0, 1, 5)
	_frames(60)
	var before := truth.edits.get_count()
	for k in 60:
		host.receive(2, PackedByteArray([k, 1, 2]) if k % 2 == 0 else var_to_bytes([rng.randi_range(0, 9), k, "x"]))
		links[2].receive(1, var_to_bytes([rng.randi_range(0, 9), k]))
	var mid := truth.edits.get_count()
	for k in 60:
		links[2].edit(dirs[0] * 2100.0, 0.3, 1, glass)
	_frames(60)
	var flood := truth.edits.get_count() - mid
	check("the host makes no edit it should not", before == n and mid == n and no.count("out of reach") >= 1 and no.count("no such edit") >= 4 and flood >= 15 and flood <= 45 and no.has("too many at once"),
			"%d refused; of 60 at once %d made" % [no.size(), flood])

	var turned := []
	var stranger := _link(20)
	stranger.refused.connect(func(why: String) -> void: turned.append(why))
	stranger.join(_copy(), SEED + 1)
	_frames(60)
	var bent := _copy()
	bent.make_edit([dirs[0] * 2100.0, 3.0, 0, 0])
	var liar := _link(21)
	var told := [0]
	liar.strayed.connect(func(_at: int) -> void: told[0] += 1)
	liar.join(bent, SEED)
	_frames(900)
	check("another planet is turned away, a copy that strayed is told", not turned.is_empty() and not stranger.ready and told[0] > 0, "%s; strayed %d times" % [turned.slice(0, 1), told[0]])

	var one := _copy()
	one.make_edit([dirs[0] * 2000.0, 1.0, 1, glass])
	var bytes := var_to_bytes([WorldLink.EDITS, 0, 1, 1, one.edits.pack(0, 100)]).size()
	var pose_bytes := var_to_bytes([WorldLink.POSE, 2, 1, Vector3.ONE, 0.5, 0.5, true]).size()
	check("an edit and a pose are small", bytes < 200 and pose_bytes < 100, "%d and %d bytes; all of this %.0f kB" % [bytes, pose_bytes, sent_bytes / 1024.0])
