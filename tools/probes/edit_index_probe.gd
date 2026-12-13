extends "res://tools/probes/probe.gd"
## The edit log's storage and index (Docs/BackendPlan.md B2, core/edit_ops EditList):
##     godot --headless --path . --script res://tools/probes/edit_index_probe.gd
##
## A long session's log (20,000 ops along a wandering path, some big, a few trips far away), then
## sector boxes at every ring level near and far from the path. Checks: the index finds exactly the
## ops a test of every op finds, in log order (it may only skip what cannot touch); appending stays
## cheap at the end of a long log (it used to copy the whole log per op); a lookup is much cheaper
## than testing every op.


func _run() -> void:
	for n in [100, 20000]:
		var r: Dictionary = VoxCore.edit_index_test(11 + n, n, 4000)
		note("%d ops: append %.2f ms in all (max %.4f ms), lookup %.2f us with the index vs %.2f us every op, %.1f ops found a query" % [
				n, r.append_ms_total, r.append_ms_max, r.index_us_mean, r.brute_us_mean, r.found_mean])
		check("%d ops: the index finds exactly the ops that touch (4000 queries)" % n, int(r.mismatches) == 0, "%d mismatches" % r.mismatches)
		if n == 20000:
			# The mean (a single maximum is the OS's: preemption while another program runs), and a
			# ceiling the old whole-log copy (~1 ms at 20k ops) would break on every append.
			var mean_us: float = float(r.append_ms_total) * 1000.0 / float(n)
			check("appending to a 20k-op log: mean under 5 us, none over 1 ms", mean_us < 5.0 and float(r.append_ms_max) < 1.0,
					"mean %.2f us, max %.4f ms" % [mean_us, r.append_ms_max])
			check("a lookup is at least 5x cheaper than testing every op", float(r.index_us_mean) * 5.0 < float(r.brute_us_mean),
					"%.2f vs %.2f us" % [r.index_us_mean, r.brute_us_mean])
