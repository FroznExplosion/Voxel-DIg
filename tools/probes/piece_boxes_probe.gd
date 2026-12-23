extends "res://tools/probes/probe.gd"
## What big pieces' collision boxes cost in Jolt (Docs/Handoff-BigPieces.md step 4), and whether they hold. Blocks of the
## generated ground, up to the sizes IslandLimits is to allow, are made bodies as they are (nothing is looked for: the
## limits do not matter) and dropped half a metre onto natural ground at the flattest and the steepest place near the
## start: standing, on their heads (rough top against rough ground), and tilted, so that they topple. `slot`: cut free
## by a gap of one voxel all round and let fall in it. `pile`: 16 pieces on top of each other.
## Checked: our search for contacts (core/compound_collide) finds those Jolt's own does; every contact found room, it comes to rest, and what is written back does not overlap the ground it lies on
## by more than a layer of voxels under it. Printed: boxes, the shape's worker ms, the step's ms.
## Run it alone: it is a timing. Headless.
##     godot --headless --path . --script res://tools/probes/piece_boxes_probe.gd [-- --piece=N --spot=N --way=N|--part=slot|--part=pile]

const SEED := 1
const RINGS := 6
const DT := 1.0 / 60.0
const STEPS := 3600  # a minute

const PIECES := [
	["3 x 5 x 3 m", Vector3i(60, 100, 60)],
	["5 m cube", Vector3i(100, 100, 100)],
	["8 m cube", Vector3i(160, 160, 160)],
	["10 m cube", Vector3i(200, 200, 200)],
	["6 x 30 x 6 m", Vector3i(120, 600, 120)],
	["6 x 45 x 6 m", Vector3i(120, 900, 120)],
]
const WAYS := [["standing", 0.0], ["on its head", 180.0], ["tilted", 25.0]]

var rings: VoxelRings
var phys: VoxelPhysics
var cam := Vector3.ZERO
var spots := []  # [name, x, z] in metres


func _run() -> void:
	var only := -1
	var part := ""
	var way := -1
	var spot := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--piece="):
			only = int(a.trim_prefix("--piece="))
		elif a.begins_with("--part="):
			part = a.trim_prefix("--part=")
		elif a.begins_with("--way="):
			way = int(a.trim_prefix("--way="))
		elif a.begins_with("--spot="):
			spot = int(a.trim_prefix("--spot="))
	if part == "":
		for i in PIECES.size():
			if only < 0 or only == i:
				for s in 2:
					for w in WAYS.size():
						if (way < 0 or way == w) and (spot < 0 or spot == s):
							await _drop(PIECES[i][0], PIECES[i][1], s, WAYS[w][0], WAYS[w][1])
	if part == "slot" or (part == "" and only < 0):
		await _slot("5 m cube", PIECES[1][1])
		await _slot("10 m cube", PIECES[3][1])
	if part == "pile" or (part == "" and only < 0):
		await _pile()


## A world of its own, settled around spot `s`.
func _world(s: int) -> void:
	rings = VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(RINGS, SEED, 0)
	if spots.is_empty():
		var flat := INF
		var steep := 0.0
		spots = [["flat", 0.0, 0.0], ["steep", 0.0, 0.0]]
		for i in 41:
			for k in 41:
				var x := (i - 20) * 10.0
				var z := (k - 20) * 10.0
				var h := _range(x, z, 8.0)
				if h[0] < 2.0:
					continue  # at the sea
				if h[1] - h[0] < flat:
					flat = h[1] - h[0]
					spots[0] = ["flat (%.1f m over 16)" % flat, x, z]
				if h[1] - h[0] > steep:
					steep = h[1] - h[0]
					spots[1] = ["steep (%.1f m over 16)" % steep, x, z]
	cam = Vector3(spots[s][1], rings.terrain_height(spots[s][1], spots[s][2]) + 6.0, spots[s][2])
	var t0 := Time.get_ticks_msec()
	while not rings.is_settled() and Time.get_ticks_msec() - t0 < 60000:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	phys = VoxelPhysics.new()
	phys.create(rings)
	phys.write_back = false
	phys.breaking = false  # whole pieces, however they land (their fragments: impact_probe --break)


## The lowest and highest ground within `r` metres of (x, z).
func _range(x: float, z: float, r: float) -> Array:
	var lo := INF
	var hi := -INF
	for i in 21:
		for k in 21:
			var h := rings.terrain_height(x + (i - 10) / 10.0 * r, z + (k - 10) / 10.0 * r)
			lo = minf(lo, h)
			hi = maxf(hi, h)
	return [lo, hi]


## A block around spot `s` whose top is the ground's own. Returns [lo, hi].
func _block(size: Vector3i, s: int) -> Array:
	var r := _range(spots[s][1], spots[s][2], maxf(size.x, size.z) * 0.025 + 0.2)
	var c := Vector3i(int(spots[s][1] / 0.05), int(r[0] / 0.05), int(spots[s][2] / 0.05))
	var lo := c - Vector3i(size.x / 2, size.y, size.z / 2)
	return [lo, Vector3i(lo.x + size.x, int(r[1] / 0.05) + 4, lo.z + size.z)]


## Steps until all sleep. Returns the steps' ms and how long it took.
func _settle(count: int) -> Dictionary:
	var ms := []
	var step := 0
	var idle := 0
	var worst_at := 0
	var worst := 0.0
	var finds := []
	while step < STEPS and idle < 10:
		# The ground is there before it falls on: this measures steps, not how fast collision is built.
		phys.update(cam, false, 50.0)
		var st: Dictionary = phys.get_frame_stats()
		if int(st.building) + int(st.waiting) > 0:
			await process_frame
			continue
		phys.step_bodies(DT)
		var b: Dictionary = phys.get_body_stats()
		if int(b.live) < count:
			await process_frame
			if step == 0:
				continue
		step += 1
		if count == 1 and step % 6 == 0 and int(b.awake) > 0:
			finds.append(phys.debug_contacts())
		idle = idle + 1 if int(b.awake) == 0 else 0
		if idle == 0:
			ms.append(float(b.step_ms_last))
			if ms[-1] > worst:
				worst = ms[-1]
				worst_at = step
	ms.sort()
	var found := ""
	if not finds.is_empty():
		var other := finds.filter(func(f): return not f[3]).size()
		var ours := finds.map(func(f): return f[0])
		var jolts := finds.map(func(f): return f[1])
		ours.sort()
		jolts.sort()
		found = "; contacts found in %.2f ms median, %.2f max (Jolt's way %.2f, %.2f)" % [ours[ours.size() / 2], ours[-1], jolts[jolts.size() / 2], jolts[-1]]
		check("the contacts are exactly those Jolt's own way finds", other == 0, "%d of %d poses differ" % [other, finds.size()])
	var over := 0
	for m in ms:
		over += 1 if m > 2.0 else 0
	return { "rest": idle >= 10, "text": "step median %.2f, p99 %.2f, max %.2f ms (step %d), %d of %d over 2 ms; %s" % [
			ms[ms.size() / 2], ms[ms.size() * 99 / 100], ms[-1], worst_at, over, ms.size(), "asleep after %.1f s" % (step * DT) if idle >= 10 else "STILL AWAKE"] + found }


## Writes all bodies into the world and says how many voxels lie where there was ground.
func _overlap(voxels: int) -> int:
	var lo := Vector3i(1 << 30, 1 << 30, 1 << 30)
	var hi := -lo
	for b in phys.get_bodies():
		var q: Quaternion = b.rotation
		for c in 8:
			var p: Vector3 = b.position + q * (Vector3(b.size) * Vector3(c & 1, (c >> 1) & 1, c >> 2) * 0.05)
			lo = lo.min(Vector3i((p / 0.05).floor()) - Vector3i.ONE)
			hi = hi.max(Vector3i((p / 0.05).floor()) + Vector3i(2, 2, 2))
	var before := rings.debug_count_solid(lo, hi)
	phys.write_bodies()
	for i in 3:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	return before + voxels - rings.debug_count_solid(lo, hi)


func _drop(what: String, size: Vector3i, s: int, way: String, deg: float) -> void:
	await _world(s)
	var box := _block(size, s)
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	var full := Vector3(hi - lo) * 0.05
	var mid := (Vector3(lo) + Vector3(hi)) * 0.5 * 0.05
	# Half a metre over the highest ground under it.
	var a := deg_to_rad(deg)
	var half := 0.5 * (absf(cos(a)) * full.y + absf(sin(a)) * full.x)
	var y: float = _range(mid.x, mid.z, 0.5 * maxf(full.x, full.z) + 0.5)[1] + half + 0.5
	var voxels := phys.debug_drop_piece(lo, hi, Vector3(0, y - mid.y, 0), Vector3(0, 0, 1), deg)
	var r: Dictionary = await _settle(1)
	var b: Dictionary = phys.get_body_stats()
	var body: Dictionary = phys.get_bodies()[0]
	var tilt := rad_to_deg((body.rotation as Quaternion * Vector3.UP).angle_to(Vector3.UP))
	var over: int = await _overlap(voxels)
	note("%s, %s, %s: %.2f M voxels, %d boxes (shape %.0f ms on a worker), %s, turned %.0f degrees" % [
			what, spots[s][0], way, voxels / 1e6, b.boxes_last, b.shape_ms_last, r.text, tilt])
	_verdict("%s, %s, %s" % [what, spots[s][0], way], r.rest, int(b.full_steps), over, size)


func _verdict(what: String, rest: bool, full: int, over: int, size: Vector3i) -> void:
	# A layer of voxels under its biggest side.
	var side := maxi(size.x * size.z, maxi(size.x, size.z) * size.y)
	check("%s: it rests, in the ground by less than a layer" % what, rest and full == 0 and over < side + side / 4, "%d voxels in the ground, its side has %d; %d steps with contacts left out" % [over, side, full])


## Cut free by a gap of one voxel, over a hole 1 m deep: it falls between its walls.
func _slot(what: String, size: Vector3i) -> void:
	await _world(1)
	var box := _block(size, 1)
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	var voxels := phys.debug_drop_piece(lo, hi, Vector3.ZERO, Vector3.UP, 0.0)
	rings.edit_box((Vector3(lo) + Vector3(-0.75, -19.75, -0.75)) * 0.05, (Vector3(hi) + Vector3(1.25, 20.25, 1.25)) * 0.05, 0, 0)
	for i in 5:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	while not rings.is_settled():
		rings.update(cam, 8.0, 64 << 20)
		phys.update(cam, false, 50.0)
		await process_frame
	var r: Dictionary = await _settle(1)
	var b: Dictionary = phys.get_body_stats()
	note("%s in its slot: %d boxes, %s" % [what, b.boxes_last, r.text])
	var over: int = await _overlap(voxels)
	_verdict("%s in its slot" % what, r.rest, int(b.full_steps), over, size)


## 16 pieces of 3 x 5 x 3 m in stacks of four, dropped a little out of line.
func _pile() -> void:
	await _world(0)
	var size: Vector3i = PIECES[0][1]
	var box := _block(size, 0)
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	var full := Vector3(hi - lo) * 0.05
	var top: float = _range(spots[0][1], spots[0][2], 6.0)[1]
	var voxels := 0
	for i in 16:
		var at := Vector3((i % 2) * (full.x + 0.1) + (i / 4) * 0.4, top + 0.5 + (i / 4) * (full.y + 0.3) - lo.y * 0.05, ((i / 2) % 2) * (full.z + 0.1) + (i / 4) * 0.3)
		voxels += phys.debug_drop_piece(lo, hi, at, Vector3(0, 1, 0.1), 10.0 * i)
	var r: Dictionary = await _settle(16)
	var b: Dictionary = phys.get_body_stats()
	note("16 of 3 x 5 x 3 m in a pile: %d boxes each, %s" % [b.boxes_last, r.text])
	var over: int = await _overlap(voxels)
	check("a pile of 16: they rest, no contact left out", r.rest and int(b.full_steps) == 0, "%d of %d voxels in each other or the ground; %d steps with contacts left out" % [over, voxels, b.full_steps])
