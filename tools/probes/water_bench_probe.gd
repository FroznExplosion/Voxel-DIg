extends "res://tools/probes/probe.gd"
## Water cost (Docs/WaterPlan.md step 1 and its A/B): columns of 10, 20 and 40 cm, on a box ground,
## ticks run here (on this thread, as the water's worker would; the pipes' substeps on its team), 100,000 columns a tick at most (the default; 10 cm: 40,000).
##   - rules ns a column (all tick time / columns processed, busy runs);
##   - a pond spill: 10 x 10 x 1 m of water let go on flat ground, 30 s (300 ticks);
##   - a valley breach: a lake 30 x 30 m, 9 m deep (4 m over the valley floor), its dam removed, into a
##     valley 30 m wide and 100 m long, 40 s (400 ticks): busy-tick mean / p95 / worst, how far the
##     flood front got at 10, 20 and 40 s, how much of the lake is left; with the pipes (WaterPlan
##     section 10, the default) and without them (the old head rule, flow_substeps 0);
##   - a calm tick (a settled pond, and the full lake before the breach);
##   - the pipes' substeps on the team's threads (WaterPlan section 12, 4 by default) against one: the
##     20 cm breach ends as the same water to the hash, and how much faster the tick is.
## Writes the table to user://dev/water_bench.txt.
##     godot --headless --path . --script res://tools/probes/water_bench_probe.gd

const SIZES := [2, 4, 8]
const BUDGET := 100000
# 10 cm columns need 4x the columns and 2x the substeps of 20 cm for the same flood: at 100,000 a
# tick its busiest tick was 141 ms, over the 10 Hz worker's 100. 40,000 keeps it under.
const BUDGET_BY_SIZE := {2: 40000, 4: BUDGET, 8: BUDGET}

var w: VoxelWater
var lines := PackedStringArray()


func _row(text: String) -> void:
	lines.append(text)
	note(text)


## Ticks `n` times; returns {mean, p95, worst, ns_col, processed_max, carried_max}.
func _run_ticks(n: int, sample := Callable()) -> Dictionary:
	var ms := PackedFloat64Array()
	var p0 := int(w.get_stats().processed_total)
	var t0 := float(w.get_stats().tick_ms_total)
	var pmax := 0
	var cmax := 0
	for i in n:
		ms.append(w.tick())
		var st: Dictionary = w.get_stats()
		pmax = maxi(pmax, int(st.processed_last))
		cmax = maxi(cmax, int(st.carried_last))
		if sample.is_valid():
			sample.call(i)
	var st2: Dictionary = w.get_stats()
	var cols := int(st2.processed_total) - p0
	var total := float(st2.tick_ms_total) - t0
	var sorted := ms.duplicate()
	sorted.sort()
	return {
		mean = total / n,
		p95 = sorted[int(n * 0.95)],
		worst = sorted[n - 1],
		ns_col = total * 1e6 / maxi(cols, 1),
		processed_max = pmax,
		carried_max = cmax,
	}


func _spill(c: int) -> Dictionary:
	w.ground_reset(0)
	w.create(c, BUDGET_BY_SIZE[c])
	w.set_focus(0, 0)
	w.add_finite(Vector3i(-100, 0, -100), Vector3i(200, 20, 200))
	var r := _run_ticks(300)
	r.wet = int(w.get_stats().wet_columns)
	r.wet_m2 = r.wet * c * c * 0.0025
	return r


func _breach(c: int, substeps: int) -> Dictionary:
	w.set_flow_substeps(substeps)
	w.ground_reset(0)
	# Valley walls (x < 0, x >= 600), its far end (z >= 2000), the lake's back wall (z < -600).
	w.ground_box(Vector3i(-40, 0, -640), Vector3i(0, 200, 2040), true)
	w.ground_box(Vector3i(600, 0, -640), Vector3i(640, 200, 2040), true)
	w.ground_box(Vector3i(0, 0, 2000), Vector3i(600, 200, 2040), true)
	w.ground_box(Vector3i(0, 0, -640), Vector3i(600, 200, -600), true)
	# The lake basin, 5 m into the ground, and the dam.
	w.ground_box(Vector3i(0, -100, -600), Vector3i(600, 0, 0), false)
	w.ground_box(Vector3i(0, 0, 0), Vector3i(600, 120, 40), true)
	w.create(c, BUDGET_BY_SIZE[c])
	w.set_focus(300, 20)
	var units := w.add_finite(Vector3i(0, -100, -600), Vector3i(600, 180, 600))
	# The full lake settles (its columns were woken by the pour), then a calm tick with it held.
	var settle := 0
	while int(w.get_stats().active) > 0 and settle < 100:
		w.tick()
		settle += 1
	var calm := _run_ticks(100)
	# Breach: the dam goes.
	w.ground_box(Vector3i(0, 0, 0), Vector3i(600, 120, 40), false)
	var front := [0.0, 0.0, 0.0]  # metres past the dam at tick 100, 200 and 400
	var fl := [0, 0, 0.0, 0, 0]  # flow nodes, substeps at most; flow ms; nodes and kept nodes summed
	var sample := func(i: int) -> void:
		var st: Dictionary = w.get_stats()
		fl[0] = maxi(fl[0], int(st.flow_nodes_last))
		fl[1] = maxi(fl[1], int(st.flow_substeps_last))
		fl[3] += int(st.flow_nodes_last)
		fl[4] += int(st.flow_kept_last)
		if i == 99 or i == 199 or i == 399:
			var a := w.spans_in(280, 40, 320, 2000)
			var zmax := 0
			for k in range(0, a.size(), 6):
				zmax = maxi(zmax, (a[k + 1] + 1) * c)
			front[0 if i == 99 else (1 if i == 199 else 2)] = maxf(0.0, (zmax - 40) * 0.05)
	var s0: Dictionary = w.get_stats()
	var r := _run_ticks(400, sample)
	var s1: Dictionary = w.get_stats()
	r.split = "decide %.0f, apply %.0f, dry %.0f, level %.0f, ground %.0f ms; pipes: build %.0f, substeps %.0f, fixes %.0f, write %.0f ms" % [
			s1.decide_ms_total - s0.decide_ms_total, s1.apply_ms_total - s0.apply_ms_total, s1.dry_ms_total - s0.dry_ms_total,
			s1.level_ms_total - s0.level_ms_total, s1.ground_ms_total - s0.ground_ms_total,
			s1.flow_build_ms_total - s0.flow_build_ms_total, s1.flow_sub_ms_total - s0.flow_sub_ms_total,
			s1.flow_fix_ms_total - s0.flow_fix_ms_total, s1.flow_write_ms_total - s0.flow_write_ms_total]
	r.units = units
	r.calm_full_lake = calm.mean
	r.front_10s = front[0]
	r.front_20s = front[1]
	r.front_40s = front[2]
	r.flow_nodes = fl[0]
	r.flow_sub = fl[1]
	r.kept = float(fl[4]) / maxf(1.0, float(fl[3]))
	r.build = float(s1.flow_build_ms_total) - float(s0.flow_build_ms_total)
	r.flow_ms = (float(s1.flow_ms_total) - float(s0.flow_ms_total)) / 400.0
	# What is left of the lake (columns behind the dam), as a share of what it held.
	var lake := 0
	var a := w.spans_in(0, -600, 600, 0)
	for k in range(0, a.size(), 6):
		lake += a[k + 3]
	r.lake_left = float(lake) / maxf(1.0, float(units))
	r.hash = w.state_hash()
	r.threads = int(s1.flow_threads_last)
	r.vol_ok = w.count_finite() + int(w.get_stats().units_dried) + int(w.get_stats().units_displaced) + int(w.get_stats().units_absorbed) == int(w.get_stats().units_added)
	return r


func _calm(c: int) -> float:
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -40, 0), Vector3i(128, 0, 128), false)
	w.create(c, BUDGET_BY_SIZE[c])
	w.add_finite(Vector3i(0, -40, 0), Vector3i(128, 30, 128))
	var n := 0
	while int(w.get_stats().active) > 0 and n < 3000:
		w.tick()
		n += 1
	return _run_ticks(200).mean


func _run() -> void:
	w = VoxelWater.new()
	_row("water bench, %s, %d columns a tick at most (10 cm: %d), the pipes on 4 threads" % [Time.get_datetime_string_from_system(), BUDGET, BUDGET_BY_SIZE[2]])
	var res := {}
	for c in SIZES:
		var cm: int = c * 5
		var sp := _spill(c)
		var br := _breach(c, -1)
		var old := _breach(c, 0)
		w.set_flow_substeps(-1)
		var calm := _calm(c)
		res[c] = {sp = sp, br = br, calm = calm}
		_row("%d cm: pond spill 300 ticks: mean %.2f ms, p95 %.2f, worst %.2f; %.0f ns a column; up to %d columns a tick (%d carried); %d wet columns (%.0f m^2) at 30 s" % [
				cm, sp.mean, sp.p95, sp.worst, sp.ns_col, sp.processed_max, sp.carried_max, sp.wet, sp.wet_m2])
		_row("%d cm: breach 400 ticks: mean %.2f ms, p95 %.2f, worst %.2f; %.0f ns a column; up to %d columns a tick (%d carried); front %.1f m at 20 s, %.1f m at 40 s; lake %d units" % [
				cm, br.mean, br.p95, br.worst, br.ns_col, br.processed_max, br.carried_max, br.front_20s, br.front_40s, br.units])
		_row("%d cm: breach: front %.1f m at 10 s; %.0f%% of the lake left at 40 s; pipes %.2f ms a tick, up to %d nodes, %d substeps" % [
				cm, br.front_10s, br.lake_left * 100.0, br.flow_ms, br.flow_nodes, br.flow_sub])
		_row("%d cm: breach split: %s" % [cm, br.split])
		_row("%d cm: breach, old head rule: mean %.2f ms, p95 %.2f, worst %.2f; front %.1f m at 10 s, %.1f at 20 s, %.1f at 40 s; %.0f%% of the lake left" % [
				cm, old.mean, old.p95, old.worst, old.front_10s, old.front_20s, old.front_40s, old.lake_left * 100.0])
		_row("%d cm: calm tick: settled pond %.4f ms, full lake held %.4f ms" % [cm, calm, br.calm_full_lake])
		check("%d cm: the breach conserves volume" % cm, br.vol_ok and old.vol_ok)
		check("%d cm: a calm tick costs nothing (under 0.02 ms)" % cm, calm < 0.02 and br.calm_full_lake < 0.02,
				"pond %.4f, lake %.4f ms" % [calm, br.calm_full_lake])
		# The water's worker ticks at 10 Hz: a tick must finish inside 100 ms, nearest columns first.
		check("%d cm: the busiest tick fits a 10 Hz worker (under 100 ms)" % cm, sp.worst < 100.0 and br.worst < 100.0,
				"spill %.1f, breach %.1f ms" % [sp.worst, br.worst])
	# The substeps on one thread: the same water, and the time the team saves.
	w.set_flow_threads(1)
	var one := _breach(4, -1)
	w.set_flow_threads(4)
	var team: Dictionary = res[4].br
	_row("20 cm: breach on 1 thread: mean %.2f ms, p95 %.2f, worst %.2f; split %s" % [one.mean, one.p95, one.worst, one.split])
	_row("20 cm: breach on %d threads: mean %.2f ms, p95 %.2f, worst %.2f (%.0f%% of one thread's mean)" % [
			team.threads, team.mean, team.p95, team.worst, 100.0 * team.mean / maxf(0.001, one.mean)])
	check("20 cm: the pipes on %d threads make the same water as on one" % team.threads, team.hash == one.hash and team.threads > 1,
			"hash %d / %d, %d threads" % [team.hash, one.hash, team.threads])
	# The node graph made anew every tick (WaterPlan section 15 keeps it): the same flood, a dearer build.
	w.set_flow_keep_graph(false)
	var fresh := _breach(4, -1)
	w.set_flow_keep_graph(true)
	_row("20 cm: breach, nodes made anew each tick: mean %.2f ms, worst %.2f; build %.0f ms; front %.1f m at 10 s, %.1f at 20 s, %.1f at 40 s; %.0f%% of the lake left" % [
			fresh.mean, fresh.worst, fresh.build, fresh.front_10s, fresh.front_20s, fresh.front_40s, fresh.lake_left * 100.0])
	_row("20 cm: breach, nodes kept: mean %.2f ms, worst %.2f; build %.0f ms (%.0f%% of anew); %.0f%% of nodes kept from the tick before" % [
			team.mean, team.worst, team.build, 100.0 * team.build / maxf(0.001, fresh.build), team.kept * 100.0])
	check("20 cm: the kept node graph floods as the fresh one does (front at 40 s within 10%, lake within 3 points)",
			absf(team.front_40s - fresh.front_40s) <= 0.1 * fresh.front_40s and absf(team.lake_left - fresh.lake_left) <= 0.03 and fresh.vol_ok,
			"front %.1f / %.1f m, lake %.0f%% / %.0f%%" % [team.front_40s, fresh.front_40s, team.lake_left * 100.0, fresh.lake_left * 100.0])
	check("20 cm: keeping the node graph makes the build cheaper (under 70% of anew)", team.build < 0.7 * fresh.build,
			"%.0f / %.0f ms" % [team.build, fresh.build])
	DirAccess.make_dir_recursive_absolute("user://dev")
	var f := FileAccess.open("user://dev/water_bench.txt", FileAccess.WRITE)
	if f:
		f.store_string("\n".join(lines) + "\n")
