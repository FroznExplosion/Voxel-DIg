extends "res://tools/probes/probe.gd"
## The planet's caves as one walks them (Docs/CavePlan.md), from the CPU generator. Headless, ~45 s.
## Three blocks of ground, 77 x 77 m and 45 m deep, at a fifth of a metre: every cave voxel counted, and which of them
## hang together (by steps to the six neighbours). Checked:
##  1. Caves lie level: what is open is far wider than high.
##  2. A person fits: most of the floor has 2 m over it.
##  3. There are caverns: somewhere over 8 m high and 15 m wide.
##  4. They hang together: the largest cave of a block holds a good part of its room.
##  5. Some can be walked into from outside.
## Pictures (a plan of how high it is open, a section) in user://dev/caves_*.png.
##     godot --headless --path . --script res://tools/probes/cave_size_probe.gd

const SEED := 7
const N := 96       ## bricks (0.8 m) a side
const DEEP := 58     ## bricks down
const S := 4         ## samples an axis of a brick: every 4th voxel (20 cm)
const W := N * S
const H := DEEP * S

var _chart := Quaternion()
var _top := 0  ## the highest brick
var _rows: Array[PackedByteArray] = []  ## by brick column: 1 open and under the ground, 2 solid, 0 over the ground


func _column(i: int) -> void:
	var bx := i % N - N / 2
	var bz := i / N - N / 2
	var out := PackedByteArray()
	out.resize(S * S * H)
	var hs := PackedInt32Array()
	for z in S:
		for x in S:
			hs.append(VoxCore.gen_height(SEED, bx * 16 + x * 4 + 2, bz * 16 + z * 4 + 2, 0, _chart))
	for j in DEEP:
		var by := _top - j
		var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, bx, by, bz, _chart)
		for y in S:
			for z in S:
				for x in S:
					var v := dense[(x * 4 + 2) + 16 * ((y * 4 + 2) + 16 * (z * 4 + 2))]
					var under := by * 16 + y * 4 + 2 < hs[x + S * z]
					out[x + S * z + S * S * ((DEEP - 1 - j) * S + y)] = 2 if v != 0 else (1 if under else 0)
	_rows[i] = out


## One block, on a thread of its own.
func _look_at(block: int, blocks: Array) -> void:
	var rows: Array = blocks[block].rows
	var floor_all := 0
	var walk_all := 0
	var highs := PackedFloat32Array()
	var widths := PackedFloat32Array()
	var tallest := 0.0
	var widest_there := 0.0
	var mouths := 0
	# One grid, index x + W * (z + W * y).
	var g := PackedByteArray()
	g.resize(W * W * H)
	for i in N * N:
		var r: PackedByteArray = rows[i]
		var x0 := (i % N) * S
		var z0 := (i / N) * S
		for y in H:
			for z in S:
				for x in S:
					g[x0 + x + W * (z0 + z + W * y)] = r[x + S * z + S * S * y]
	# Heights and widths over each floor.
	var plan := Image.create(W, W, false, Image.FORMAT_RGB8)
	var open := g.count(1)
	for z in W:
		for x in W:
			var run := 0
			var most := 0
			var at := 0
			for y in H + 1:
				var v := g[x + W * (z + W * y)] if y < H else 2
				if v == 1:
					run += 1
				elif run > 0:
					floor_all += 1
					walk_all += 1 if run >= 10 else 0
					highs.append(run * 0.2)
					if run > most:
						most = run
						at = y - run / 2
					run = 0
			if most > 0:
				plan.set_pixel(x, z, Color.from_hsv(0.66 - minf(most * 0.2 / 16.0, 1.0) * 0.66, 1.0, 1.0))
				if (x + z * 7) % 23 == 0:
					var wide := [1, 1]
					for a in 2:
						var step := 1 if a == 0 else W
						for sgn in [-1, 1]:
							var p: int = (x if a == 0 else z) + sgn
							var q: int = x + W * (z + W * at) + sgn * step
							while p >= 0 and p < W and g[q] == 1:
								wide[a] += 1
								p += sgn
								q += sgn * step
					var w := mini(wide[0], wide[1]) * 0.2
					widths.append(w)
					if most * 0.2 > 8.0 and w > widest_there:
						widest_there = w
						tallest = most * 0.2
	var section := Image.create(W, H, false, Image.FORMAT_RGB8)
	for y in H:
		for x in W:
			var v := g[x + W * (W / 2 + W * y)]
			section.set_pixel(x, H - 1 - y, [Color(0.5, 0.7, 1.0), Color.BLACK, Color(0.55, 0.45, 0.35)][v])
	DirAccess.make_dir_recursive_absolute("user://dev")
	plan.save_png("user://dev/caves_%d_plan.png" % block)
	section.save_png("user://dev/caves_%d_section.png" % block)
	# The pieces, and which reach the open air.
	var largest := 0
	for start in range(0, g.size(), 97):
		if g[start] != 1:
			continue
		var todo := PackedInt32Array([start])
		g[start] = 3
		var size := 0
		var out := false
		while not todo.is_empty():
			var q := todo[-1]
			todo.remove_at(todo.size() - 1)
			size += 1
			var x := q % W
			var z := (q / W) % W
			var y := q / (W * W)
			for n: Array in [[x > 0, -1], [x < W - 1, 1], [z > 0, -W], [z < W - 1, W], [y > 0, -W * W], [y < H - 1, W * W]]:
				if n[0]:
					var v := g[q + n[1]]
					if v == 1:
						g[q + n[1]] = 3
						todo.append(q + n[1])
					elif v == 0:
						out = true
		largest = maxi(largest, size)
		if size > 2000 and out:
			mouths += 1
	blocks[block].merge({"open": open, "largest": largest, "floor_all": floor_all, "walk_all": walk_all, "mouths": mouths, "highs": highs, "widths": widths,
			"tallest": tallest, "widest_there": widest_there})


func _run() -> void:
	var planet := VoxelPlanet.new()
	planet.create(SEED, 256)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var open_all := 0
	var largest_all := 0
	var floor_all := 0
	var walk_all := 0
	var highs := PackedFloat32Array()
	var widths := PackedFloat32Array()
	var tallest := 0.0
	var widest_there := 0.0
	var mouths := 0
	var share := 0.0
	var blocks := []
	for block in 3:
		var d := Vector3.ZERO
		while d == Vector3.ZERO or planet.surface_radius(d) < 2012.0 + 20.0 * block:
			d = Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		_chart = planet.chart_centred(d, d.cross(Vector3(0.3, 0.5, 0.8)).normalized())
		var hi: int = -1000000
		for z in range(-N * 8, N * 8, 64):
			for x in range(-N * 8, N * 8, 64):
				hi = maxi(hi, VoxCore.gen_height(SEED, x, z, 0, _chart))
		_top = (hi >> 4)
		_rows = []
		_rows.resize(N * N)
		var id := WorkerThreadPool.add_group_task(_column, N * N)
		WorkerThreadPool.wait_for_group_task_completion(id)
		blocks.append({"rows": _rows, "over": planet.surface_radius(d) - 2000.0})
	var id2 := WorkerThreadPool.add_group_task(_look_at.bind(blocks), blocks.size())
	WorkerThreadPool.wait_for_group_task_completion(id2)
	for block in blocks.size():
		var b: Dictionary = blocks[block]
		note("block %d, %.0f m over the sea: %.1f%% of the ground is cave, the largest holds %.0f%% of it" % [block, b.over, 100.0 * b.open / (W * W * H), 100.0 * b.largest / maxi(1, b.open)])
		open_all += b.open
		largest_all += b.largest
		floor_all += b.floor_all
		walk_all += b.walk_all
		mouths += b.mouths
		highs.append_array(b.highs)
		widths.append_array(b.widths)
		if b.widest_there > widest_there:
			widest_there = b.widest_there
			tallest = b.tallest
	share = float(open_all) / (3.0 * W * W * H)
	highs.sort()
	widths.sort()
	var pct := func(a: PackedFloat32Array, q: float) -> float: return a[int(q * (a.size() - 1))] if a.size() > 0 else 0.0
	note("clear height m: p10 %.1f  median %.1f  p90 %.1f  p99 %.1f" % [pct.call(highs, 0.1), pct.call(highs, 0.5), pct.call(highs, 0.9), pct.call(highs, 0.99)])
	note("narrower width m: p10 %.1f  median %.1f  p90 %.1f  p99 %.1f" % [pct.call(widths, 0.1), pct.call(widths, 0.5), pct.call(widths, 0.9), pct.call(widths, 0.99)])
	check("there are caves, and far more rock", share > 0.01 and share < 0.2, "%.1f%% of the ground" % (100.0 * share))
	check("a person fits", walk_all > floor_all * 0.6, "%.0f%% of the floor has 2 m over it" % (100.0 * walk_all / maxi(1, floor_all)))
	check("they lie level: wider than high", pct.call(widths, 0.5) > pct.call(highs, 0.5), "")
	check("there are caverns", tallest > 8.0 and widest_there > 15.0, "%.1f m high, %.1f m wide" % [tallest, widest_there])
	check("they hang together", largest_all > open_all * 0.35, "the largest of each block: %.0f%% of its room" % (100.0 * largest_all / maxi(1, open_all)))
	check("some can be walked into", mouths >= 1, "%d of over 16 m3 reach the open air" % mouths)
