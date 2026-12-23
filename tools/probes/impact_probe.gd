extends "res://tools/probes/probe.gd"
## How hard pieces land (Docs/BreakPlan.md): blocks of natural ground dropped on natural ground from known heights, square and
## tilted, and towers let go past their balance. For each: the hardest steps, as the energy the step took per kg
## (written as the speed it is worth, sqrt(2 E / m)), the contacts' closing speed, and where they were. Fixed steps of 1/60 s.
## With --break=N the piece breaks into N at its first hard step (worth BREAK_AT), --rough=V voxels rough, --keep=K of its
## speed before the hit kept: how long the split takes, that no voxel is lost, and what the fragments cost the physics.
##     godot --headless --path . --script res://tools/probes/impact_probe.gd [-- --only=N] [--break=N --rough=V --keep=K]

const DT := 1.0 / 60.0
const BREAK_AT := 4.0  # m/s
var parts := 0
var rough := 2.0
var keep := 0.5
var hull := false
## Name, size (voxels), height of its lowest point over the ground (m), axis, degrees.
const CASES := [
	["1 x 2 x 1 m, 2 m", Vector3i(20, 40, 20), 2.0, Vector3(0.2, 0, 1), 10.0],
	["1 x 2 x 1 m, 10 m", Vector3i(20, 40, 20), 10.0, Vector3(0.2, 0, 1), 10.0],
	["3 m cube, 0.4 m flat", Vector3i(60, 60, 60), 0.4, Vector3(0, 0, 1), 0.0],
	["3 m cube, 2 m", Vector3i(60, 60, 60), 2.0, Vector3(0.2, 0, 1), 10.0],
	["3 m cube, 10 m", Vector3i(60, 60, 60), 10.0, Vector3(0.2, 0, 1), 10.0],
	["10 m cube, 0.4 m flat", Vector3i(200, 200, 200), 0.4, Vector3(0, 0, 1), 0.0],
	["10 m cube, 2 m flat", Vector3i(200, 200, 200), 2.0, Vector3(0, 0, 1), 0.0],
	["10 m cube, 2 m", Vector3i(200, 200, 200), 2.0, Vector3(0.2, 0, 1), 10.0],
	["10 m cube, 5 m", Vector3i(200, 200, 200), 5.0, Vector3(0.2, 0, 1), 10.0],
	["10 m cube, 20 m", Vector3i(200, 200, 200), 20.0, Vector3(0.2, 0, 1), 30.0],
	["6 x 30 x 6 m topples", Vector3i(120, 600, 120), 0.05, Vector3(0, 0, 1), 13.0],
	["6 x 45 x 6 m topples", Vector3i(120, 900, 120), 0.05, Vector3(0, 0, 1), 9.0],
	["6 x 45 x 6 m, 10 m upright", Vector3i(120, 900, 120), 10.0, Vector3(0, 0, 1), 3.0],
]


func _run() -> void:
	var only := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = int(a.trim_prefix("--only="))
		elif a.begins_with("--break="):
			parts = int(a.trim_prefix("--break="))
		elif a.begins_with("--rough="):
			rough = float(a.trim_prefix("--rough="))
		elif a == "--hull":
			hull = true
		elif a.begins_with("--keep="):
			keep = float(a.trim_prefix("--keep="))
	for i in CASES.size():
		if only < 0 or only == i:
			await _case(CASES[i])


## Seeds spread over the box, denser near `at` (voxels): each the best of 12 tries.
static func seeds_for(size: Vector3i, n: int, at: Vector3) -> PackedVector3Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var out := PackedVector3Array()
	var reach := Vector3(size).length()
	for i in n:
		var best := Vector3.ZERO
		var most := -1.0
		for k in 12:
			var p := Vector3(rng.randf() * size.x, rng.randf() * size.y, rng.randf() * size.z)
			var d := INF
			for q in out:
				d = minf(d, p.distance_to(q))
			d = minf(d, reach) / (0.35 + p.distance_to(at) / reach)
			if d > most:
				most = d
				best = p
		out.append(best)
	return out


func _case(c: Array) -> void:
	var rings := VoxelRings.new()
	rings.gpu_from_ring = 0
	rings.create(6, 1, 0)
	# Flat ground for 50 m, not under the sea.
	var best := INF
	var spot := Vector2.ZERO
	for i in 31:
		for k in 31:
			var at := Vector2(i - 15, k - 15) * 12.0
			var lo := INF
			var hi := -INF
			for j in 25:
				var h := rings.terrain_height(at.x + (j % 5 - 2) * 10.0, at.y + (j / 5 - 2) * 10.0)
				lo = minf(lo, h)
				hi = maxf(hi, h)
			if hi - lo < best:
				best = hi - lo
				spot = at
	var size: Vector3i = c[1]
	var q := Quaternion((c[3] as Vector3).normalized(), deg_to_rad(c[4]))
	var half := Vector3(size) * 0.025
	var down := absf((q * Vector3(half.x, 0, 0)).y) + absf((q * Vector3(0, half.y, 0)).y) + absf((q * Vector3(0, 0, half.z)).y)
	var top := -INF
	for i in 81:
		top = maxf(top, rings.terrain_height(spot.x + (i % 9 - 4) / 4.0 * (half.x + 1.0), spot.y + (i / 9 - 4) / 4.0 * (half.z + 1.0)))
	var cam := Vector3(spot.x, top + 6.0, spot.y)
	var t0 := Time.get_ticks_msec()
	while not rings.is_settled() and Time.get_ticks_msec() - t0 < 60000:
		rings.update(cam, 8.0, 64 << 20)
		await process_frame
	var phys := VoxelPhysics.new()
	phys.create(rings)
	phys.write_back = false
	phys.debug_record_impacts(true)
	# From 20 m under the ground: whole.
	var lo := Vector3i(int(spot.x * 20.0), int((top - 20.0) * 20.0) - size.y, int(spot.y * 20.0))
	var mid := Vector3(spot.x, top + float(c[2]) + down, spot.y)
	var voxels: int = phys.debug_drop_piece(lo, lo + size, mid - (Vector3(lo) + Vector3(size) * 0.5) * 0.05, c[3], c[4])
	var all := []
	var rest := 0
	var frames := 0
	var worst := 0.0
	var broke := false
	var after := []
	var awake := []
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 60000 and rest < 30:
		rings.update(cam, 8.0, 64 << 20)
		phys.update(cam, false, 8.0)
		phys.step_bodies(DT)
		var now: Array = phys.debug_take_impacts()
		all.append_array(now)
		var bs: Dictionary = phys.get_body_stats()
		if broke:
			after.append(bs.step_ms_last)
			awake.append(int(bs.awake))
		for m in now:
			if parts > 0 and not broke and m.lost > 0.0 and sqrt(2.0 * m.lost / m.mass) >= BREAK_AT:
				broke = true
				var b: Dictionary = phys.get_bodies()[0]
				var at: Vector3 = (b.rotation as Quaternion).inverse() * (m.at - b.position) / 0.05
				var r: Dictionary = phys.debug_break_body(b.id, {"seeds": seeds_for(size, parts, at), "rough": rough, "hull": hull}, (m.vel as Vector3) * keep, (m.spin as Vector3) * keep)
				var kept: bool = r.voxels == r.had
				check("%s: broken in %d, no voxel lost" % [c[0], r.parts], kept and r.parts > 1, "%d of %d, %.1f ms" % [r.voxels, r.had, r.ms])
				break
		if int(bs.live) > 0:
			frames += 1
			worst = maxf(worst, bs.step_ms_last)
			rest = rest + 1 if int(bs.awake) == 0 else 0
		await process_frame
	var hard := all.filter(func(m): return m.lost > 0.0)
	hard.sort_custom(func(a, b): return a.lost > b.lost)
	var n := [0, 0, 0]
	for m in hard:
		var v := sqrt(2.0 * m.lost / m.mass)
		for k in 3:
			n[k] += 1 if v >= [1.0, 2.0, 4.0][k] else 0
	var bs: Dictionary = phys.get_body_stats()
	note("%s: %.0f t, %.2f M voxels, %d boxes; at rest after %d steps; worst step %.1f ms; steps worth over 1, 2, 4 m/s: %d, %d, %d" % [c[0], (hard[0].mass if not hard.is_empty() else 0.0) / 1000.0, voxels / 1e6, bs.boxes_last, frames, worst, n[0], n[1], n[2]])
	if broke:
		var sum := 0.0
		for v in after:
			sum += v
		var first: float = after.slice(0, 60).max()
		var span := AABB(phys.get_bodies()[0].centre, Vector3.ZERO)
		for b in phys.get_bodies():
			span = span.expand(b.centre)
		var again := hard.filter(func(m): return sqrt(2.0 * m.lost / m.mass) >= BREAK_AT).size() - 1
		after.sort()
		note("    broken: steps mean %.2f ms, median %.2f, 99%% %.2f, worst %.2f (%.2f in the first second); %d steps out of contacts; middles over %s m; %d more hits over the limit; hulls at least %.0f%% full, shape %.0f ms" % [
				sum / after.size(), after[after.size() / 2], after[int(after.size() * 0.99)], after[-1], first, bs.full_steps, span.size.snapped(Vector3.ONE * 0.1), again, 100.0 * bs.hull_fill_least, bs.shape_ms_last])
		return
	for m in hard.slice(0, 5):
		note("    step %d: took %.0f kJ of %.0f, worth %.2f m/s; speed changed %.2f, spin %.2f; closing %.2f; %d contacts over %s m" % [
				m.step, m.lost / 1000.0, m.had / 1000.0, sqrt(2.0 * m.lost / m.mass), m.dv, m.dspin, m.closing, m.contacts, ((m.hi - m.lo) as Vector3).snapped(Vector3.ONE * 0.1)])
	check("%s: it lands and comes to rest" % c[0], rest >= 30 and not hard.is_empty(), "%d steps" % frames)
