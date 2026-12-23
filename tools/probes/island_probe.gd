extends "res://tools/probes/probe.gd"
## Island detection (Docs/IslandPlan.md step 1; SystemDesign 9 step 3, PerfAndVisuals S3, D7): which
## solid voxels near an edit no longer reach the ground, by a bounded bit-parallel flood fill.
##     godot --headless --path . --script res://tools/probes/island_probe.gd
##
## Synthetic scenes (core/islands.cpp island_scene_solid), ground below y = 32, the world 4 x 4
## sectors wide (farther sectors are not available: they anchor whatever reaches them):
##   - an undercut pillar: the part above the 4-voxel gap is one island, exactly its voxels; the
##     stump below stays (anchored);
##   - the same pillar held at its top by a beam to a second pillar: nothing falls;
##   - a floating box across sector edges in x and z: one island, exactly its voxels;
##   - a floating slab past the voxel budget (30 x 2.5 x 30 m, 18 M voxels) and a floating bar past the box limit (52 m
##     long), in a world 18 sectors wide: no island (such pieces count as anchored);
##   - an edit box over plain ground only: no island, and the fill stops at the budget.


func _run() -> void:
	# Undercut pillar: seed the gap's box grown by one voxel.
	var r: Dictionary = VoxCore.island_test(0, Vector3i(9, 39, 9), Vector3i(21, 45, 21))
	_report("undercut pillar", r)
	var ok: bool = r.islands.size() == 1
	if ok:
		var isl: Dictionary = r.islands[0]
		ok = isl.lo == Vector3i(10, 44, 10) and isl.hi == Vector3i(20, 150, 20) and isl.voxels == 10 * 10 * 106 and isl.wrong == 0
	check("undercut pillar: the top falls as one island of exactly its voxels", ok)
	check("undercut pillar: the stump stays (anchored)", r.anchored >= 1, "%d anchored" % r.anchored)

	r = VoxCore.island_test(1, Vector3i(9, 39, 9), Vector3i(21, 45, 21))
	_report("pillar held by a beam", r)
	check("pillar held by a beam: nothing falls", r.islands.is_empty(), "%d islands" % r.islands.size())

	r = VoxCore.island_test(2, Vector3i(49, 99, -6), Vector3i(81, 111, 6))
	_report("floating box across sector edges", r)
	ok = r.islands.size() == 1
	if ok:
		var isl: Dictionary = r.islands[0]
		ok = isl.lo == Vector3i(50, 100, -5) and isl.hi == Vector3i(80, 110, 5) and isl.voxels == 30 * 10 * 10 and isl.wrong == 0
	check("floating box across sector edges: one island of exactly its voxels", ok)

	r = VoxCore.island_test(3, Vector3i(-10, 99, -10), Vector3i(10, 111, 10))
	_report("floating slab past the budget", r)
	check("floating slab past the budget: no island", r.islands.is_empty() and r.anchored >= 1 and r.visited > 1 << 24, "%d islands, %d visited" % [r.islands.size(), r.visited])

	r = VoxCore.island_test(5, Vector3i(-10, 99, -10), Vector3i(10, 111, 10))
	_report("floating bar past the box limit", r)
	check("floating bar past the box limit: no island, for its length", r.islands.is_empty() and r.anchored >= 1 and r.visited < 1040 * 16, "%d islands, %d visited" % [r.islands.size(), r.visited])

	r = VoxCore.island_test(4, Vector3i(-20, 10, -20), Vector3i(20, 40, 20))
	_report("plain ground", r)
	check("plain ground: no island, the fill stops at the budget", r.islands.is_empty() and r.visited <= (1 << 24) * r.components + 64 * 4 * r.components,
			"%d islands, %d visited over %d fills" % [r.islands.size(), r.visited, r.components])


func _report(what: String, r: Dictionary) -> void:
	note("%s: %d components, %d anchored, %d islands, %d voxels visited, %d sectors read; %.3f ms of fill (%.3f ms more fetching the synthetic sectors)" % [
		what, r.components, r.anchored, r.islands.size(), r.visited, r.sectors_read, r.ms - r.fetch_ms, r.fetch_ms])
