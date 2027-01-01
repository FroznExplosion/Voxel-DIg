extends "res://tools/probes/probe.gd"
## Water runs off every edge it can, and its surface moves without jumping (Docs/WaterPlan.md section 25).
## Headless, on a box ground, at the game's column size (20 cm). `--part=NAME` runs one part, `--trace` prints how it went.
##   - poured on a ledge 6.4 m square with a clean edge, or an edge with teeth and lips one to three voxels high
##     (gaps one to three voxels wide, all narrower than a column), it runs off: none stands three voxels tall at
##     the brink, and only what hollows hold is left;
##   - a wall one voxel thick, with no gap, still holds water;
##   - a cliff deeper than the ground is looked up (51 m) is a fall too;
##   - a pit filling: how often a column's drawn top turns round, and how far it jumps in a tick; one draining: how
##     soon its water stops swinging (before the damping it never did); calm, it is drawn where it is;
##   - volume is conserved to the unit throughout.
##     godot --headless --path . --script res://tools/probes/water_edge_probe.gd

const C := 4
const N := 128  # the ledge, voxels

var w: VoxelWater
var vol_err := 0
var trace := false


var _by_second := []


func _error() -> int:
	var s: Dictionary = w.get_stats()
	return absi(w.count_finite() + int(s.units_dried) + int(s.units_displaced) + int(s.units_absorbed) + int(s.units_scooped) - int(s.units_added) - int(s.units_cut_off) - int(s.units_sprung))


func _ticks(n: int) -> void:
	for i in n:
		w.tick()
	vol_err = maxi(vol_err, _error())


func _on(x0: int, z0: int, x1: int, z1: int, y: int) -> Array:
	var a := w.spans_in(x0, z0, x1, z1)
	var n := 0
	var deep := 0
	for k in range(0, a.size(), 6):
		if a[k + 2] >= y:
			n += a[k + 3]
			deep = maxi(deep, a[k + 3])
	return [n, deep]


func _ledge(rim: String, drop: int) -> void:
	# The ledge is `drop` voxels up, its four sides free; `rim` what stands on its edge.
	w.ground_reset(-drop)
	w.ground_box(Vector3i(0, -drop, 0), Vector3i(N, 0, N), true)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	if rim != "clean":
		for side in 4:
			var i := 0
			while i < N:
				# A tooth of 1 to 3 voxels, then (not for a wall) a gap of 1 to 3.
				var wide := rng.randi_range(1, 3) if rim == "teeth" else N
				var high := rng.randi_range(1, 4) if rim == "teeth" else 12
				var at := rng.randi_range(0, 2) if rim == "teeth" else 1
				var lo := [Vector3i(at, 0, i), Vector3i(N - 1 - at, 0, i), Vector3i(i, 0, at), Vector3i(i, 0, N - 1 - at)][side] as Vector3i
				var size := Vector3i(1, high, mini(wide, N - i)) if side < 2 else Vector3i(mini(wide, N - i), high, 1)
				w.ground_box(lo, lo + size, true)
				i += wide + (rng.randi_range(1, 3) if rim == "teeth" else 0)
	w.create(C, 100000)
	vol_err = 0


func _edges(rim: String, drop: int) -> void:
	_ledge(rim, drop)
	var added := w.add_finite(Vector3i(48, 0, 48), Vector3i(32, 24, 32))
	for s in 20:
		_ticks(20)
		if trace:
			note("%s %d s: on the ledge %s, at a brink %d, active %d" % [rim, 2 * s + 2, _on(0, 0, N, N, 0), w.debug_perched(3).size() / 6, w.get_stats().active])
	var left := _on(0, 0, N, N, 0)
	var at := w.debug_perched(3)
	if rim == "wall":
		var gone: int = w.spans_in(-400, -400, 400, 400).size() - w.spans_in(0, 0, N, N).size()
		check("a wall one voxel thick round a ledge holds the water", left[0] > 0 and gone == 0 and vol_err == 0,
				"%d of %d units on it (the rest dried), %d columns wet outside, volume error %d" % [left[0], added, gone / 6, vol_err])
		return
	check("water poured on a ledge with a %s edge, %.1f m up, runs off it" % [rim, drop * 0.05], left[0] < added * 0.1 and at.is_empty() and vol_err == 0,
			"%d of %d units left on it after 40 s, %d deep; %d columns stand at the brink %s; volume error %d" % [left[0], added, left[1], at.size() / 6, at.slice(0, 6), vol_err])


## How a surface moves over `ticks` ticks in [x0, x1) x [z0, z1), as simulated (voxels) and as drawn: {turns: times a
## column's surface went up by over a quarter voxel within half a second of going down that far, or the other way
## round, per column and 10 s; jump: the biggest step of one column in a tick, water new there left out; late: how far
## the drawn surface is from the real one, mean, at the end}.
func _watch(ticks: int, x0: int, z0: int, x1: int, z1: int) -> Array:
	var was := [{}, {}]
	var turns := [0, 0]
	_by_second = []
	var jump := [0.0, 0.0]
	var gap := 0.0
	var cols := {}
	for t in ticks:
		if t % 10 == 0:
			_by_second.append(0)
		_ticks(1)
		var a := w.spans_in(x0, z0, x1, z1)
		var sh := w.debug_shown(x0, z0, x1, z1)
		gap = 0.0
		for k in range(0, a.size(), 6):
			var id := Vector3i(a[k], a[k + 1], a[k + 2])
			cols[id] = true
			gap += absf(sh[k / 6] - a[k + 2] - a[k + 3]) / (a.size() / 6)
			for m in 2:
				var y: float = a[k + 2] + a[k + 3] if m == 0 else sh[k / 6]
				var o: Array = was[m].get(id, [])  # [the last height, its way, when it last moved that way, seen at, from]
				if o.is_empty() or o[3] < t - 1:
					was[m][id] = [y, 0, t, t, y]
					continue
				jump[m] = maxf(jump[m], absf(y - o[0]))
				o[0] = y
				o[3] = t
				if absf(y - o[4]) >= 0.25:
					var way := 1 if y > o[4] else -1
					if o[1] == -way and t - o[2] <= 5:
						turns[m] += 1
						_by_second[-1] += m
					o[1] = way
					o[2] = t
					o[4] = y
	var per := maxf(1.0, cols.size()) * ticks / 100.0
	return [turns[0] / per, turns[1] / per, jump[0], jump[1], gap]


func _surface() -> void:
	# A pit 3.2 m square and 1.5 m deep with a rough floor: a spring pours in, then it drains down a shaft.
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -30, 0), Vector3i(64, 0, 64), false)
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	for k in 60:
		var at := Vector3i(rng.randi_range(0, 60), -30, rng.randi_range(0, 60))
		w.ground_box(at, at + Vector3i(rng.randi_range(2, 8), rng.randi_range(1, 6), rng.randi_range(2, 8)), true)
	w.ground_box(Vector3i(64, -30, 0), Vector3i(72, 0, 64), true)
	w.create(C, 100000)
	vol_err = 0
	for k in 4:
		w.add_source(-6, 20 + 4 * k, 4)
	_ticks(60)
	var fill := _watch(300, 0, 0, 64, 64)
	note("filling: a column's surface turns round %.1f times in 10 s as simulated, %.2f as drawn; its biggest step in a tick %.1f and %.2f voxels; %.2f voxels apart at the end" % fill)
	for k in 4:
		w.remove_source(-6, 20 + 4 * k)
	w.add_finite(Vector3i(0, -10, 0), Vector3i(64, 8, 64))
	_ticks(100)
	w.ground_box(Vector3i(28, -130, 28), Vector3i(36, -30, 36), false)
	_ticks(1)
	var drain := _watch(200, 0, 0, 64, 64)
	var late := 0
	for k in range(4, _by_second.size()):
		late += _by_second[k]
	note("draining: %.1f and %.2f times in 10 s; biggest step %.1f and %.2f voxels; %.2f voxels apart at the end" % drain)
	check("a pit filling: the drawn surface rises without twitching", fill[1] < 0.15 and fill[3] <= 1.5, "%.2f turns a column in 10 s (%.1f simulated), biggest step %.2f voxels (%.1f)" % [fill[1], fill[0], fill[3], fill[2]])
	# The shaft fills at once and the pit's water swings once or twice: then it is over.
	check("a pit drained by a shaft stops swinging within 4 s", late == 0, "%d turns after 4 s; by second %s" % [late, _by_second])
	_ticks(600)
	var still := _watch(50, 0, 0, 64, 64)
	var runs := 0
	for cx in 16:
		for cz in 16:
			var d := w.debug_drawn_top(Vector2i(cx, cz))
			runs += 1 if absf(d.y) + absf(d.z) > 0.0 else 0
	check("once calm it is not drawn running", runs == 0, "%d of 256 columns" % runs)
	check("once calm it stands where the water is", still[0] + still[1] == 0.0 and still[4] < 1.01 and vol_err == 0, "%.2f voxels apart, %d active, volume error %d" % [still[4], w.get_stats().active, vol_err])


## A spring running down a stony slope: how often a column of the stream goes wet and dry, up and down, and its drawn
## velocity changes, in 10 s, as simulated and as drawn; how tall the drawn stream is at most, and how tall on average.
func _stream() -> void:
	w.ground_reset(0)
	for k in 40:
		w.ground_box(Vector3i(6 * k, 0, 0), Vector3i(6 * k + 6, 40 - k, 64), true)  # 1 in 6
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for k in 900:
		var x := rng.randi_range(0, 236)
		var z := rng.randi_range(0, 62)
		var y := 40 - x / 6
		w.ground_box(Vector3i(x, y - 1, z), Vector3i(x + rng.randi_range(1, 2), y + rng.randi_range(1, 2), z + rng.randi_range(1, 2)), true)
	w.create(C, 100000)
	vol_err = 0
	w.add_source(8, 32, 44)
	_ticks(150)
	var was := {}
	var flips := [0, 0]
	var turns := [0, 0]
	var vels := 0
	var cols := {}
	var tall := 0.0
	var sum := 0.0
	var n := 0
	for t in 100:
		_ticks(1)
		for cx in range(5, 50):
			for cz in 16:
				var c := Vector2i(cx, cz)
				var a := w.spans_in(cx * C, cz * C, cx * C + C, cz * C + C)
				var d := w.debug_drawn_top(c)
				var ys := [float(a[a.size() - 4] + a[a.size() - 3]) if a.size() else -1e6, d.x]
				if a.size():
					cols[c] = true
					var h: float = d.x - a[a.size() - 4]
					tall = maxf(tall, h)
					sum += h
					n += 1
				if was.has(c):
					var o: Array = was[c]
					for m in 2:
						if (ys[m] < -1e5) != (o[m] < -1e5):
							flips[m] += 1
						elif ys[m] > -1e5 and absf(ys[m] - o[m]) >= 0.25:
							var way := 1 if ys[m] > o[m] else -1
							turns[m] += 1 if o[3 + m] == -way else 0
							o[3 + m] = way
					vels += 1 if Vector2(d.y, d.z) != o[2] else 0
					was[c] = [ys[0], ys[1], Vector2(d.y, d.z), o[3], o[4]]
				else:
					was[c] = [ys[0], ys[1], Vector2(d.y, d.z), 0, 0]
	var per := maxf(1.0, cols.size())
	check("a stream down a stony slope does not blink or twitch", flips[1] / per < 3.0 and turns[1] / per < 1.0 and vol_err == 0,
			"in 10 s a column goes wet or dry %.1f times simulated, %.2f drawn; turns %.1f, %.2f; its look's velocity changes %.1f times; %d columns" % [
			flips[0] / per, flips[1] / per, turns[0] / per, turns[1] / per, vels / per, cols.size()])
	check("and lies thin on it", tall < 3.0 and sum / maxf(1.0, n) < 1.5, "at most %.1f voxels over its highest stone, %.2f on average" % [tall, sum / maxf(1.0, n)])


func _run() -> void:
	var part := ""
	for a in OS.get_cmdline_user_args():
		trace = trace or a == "--trace"
		if a.begins_with("--part="):
			part = a.trim_prefix("--part=")
	w = VoxelWater.new()
	if part == "" or part == "clean":
		_edges("clean", 40)
	if part == "" or part == "teeth":
		_edges("teeth", 40)
	if part == "" or part == "wall":
		_edges("wall", 40)
	if part == "" or part == "surface":
		_surface()
	if part == "" or part == "stream":
		_stream()
	if part == "" or part == "deep":
		_edges("clean", 1400)
