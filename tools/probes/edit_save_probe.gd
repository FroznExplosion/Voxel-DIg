extends "res://tools/probes/probe.gd"
## Saved edit logs (core/edit_ops.h EditLog::save), headless:
##   - saves made before pieces were one Delta op each (version 3: a box of bits per piece and value) load and
##     hold the voxels they held then, at every level looked at: `a` with its ops as made, `b` with a compacted
##     head and more ops after it; so does one that says version 2;
##   - saved again (version 4) and loaded they still do; compacted too, at level 0 (a coarse voxel at a sphere's or
##     a box's edge goes by the level-0 voxel at its middle from then on: compaction_probe);
##   - a save cut short, or of a version to come, is refused.
## data/edits_v3.bin was written on 2026-12-22 by the build of d939565: a banded tower that toppled and a block of
## natural ground cut out, both settled, on the terrain of seed 1; voxels of the generator + the log then, and how
## many were solid in a box around them. It cannot be made again with a later build.
##     godot --headless --path . --script res://tools/probes/edit_save_probe.gd

const DATA := "res://tools/probes/data/edits_v3.bin"


func _rings(save: PackedByteArray) -> VoxelRings:
	var r := VoxelRings.new()
	r.gpu_from_ring = 0
	r.create(6, 1, 0)
	return r if r.load_edits(save) else null


## Voxels that are not as they were, at levels up to `top`.
func _off(r: VoxelRings, was: Dictionary, top: int) -> int:
	var bad := 0
	for i in was.want.size():
		if was.where[4 * i] > top:
			continue
		bad += 1 if r.expected_voxel(was.where[4 * i], Vector3i(was.where[4 * i + 1], was.where[4 * i + 2], was.where[4 * i + 3])) != was.want[i] else 0
	return bad + absi(r.debug_count_solid(was.lo, was.hi) - int(was.solid))


func _holds(what: String, save: PackedByteArray, was: Dictionary, top := 7) -> VoxelRings:
	var r := _rings(save)
	var bad := -1 if r == null else _off(r, was, top)
	check(what, bad == 0, "%d of %d voxels differ; %d bytes%s" % [bad, was.want.size(), save.size(), "" if r == null else ", %d ops, %d uints of pieces" % [
			r.get_compaction_stats().ops, r.get_compaction_stats().piece_uints]])
	return r


func _run() -> void:
	var f := FileAccess.open_compressed(DATA, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	var old: Dictionary = f.get_var()
	for k in ["a", "b"]:
		var save: PackedByteArray = old[k]
		var r := _holds("%s: a version %d save loads as it was" % [k, save.decode_u32(4)], save, old[k + "_is"])
		if r == null:
			continue
		var again := r.save_edits()
		var r4 := _holds("%s: saved again as version %d and loaded" % [k, again.decode_u32(4)], again, old[k + "_is"])
		if r4 == null:
			continue
		var cam := Vector3(0.0, r4.terrain_height(0.0, 0.0) + 6.0, 0.0)
		r4.compact_now()
		var t0 := Time.get_ticks_msec()
		while int(r4.get_compaction_stats().done) == 0 and Time.get_ticks_msec() - t0 < 30000:
			r4.update(cam, 8.0, 64 << 20)
			await process_frame
		check("%s: compacted" % k, int(r4.get_compaction_stats().live_ops) == 1 and int(r4.get_compaction_stats().piece_uints) == 0 and _off(r4, old[k + "_is"], 0) == 0,
				"%s" % [r4.get_compaction_stats()])
		_holds("%s: that saved and loaded" % k, r4.save_edits(), old[k + "_is"], 0)
	var two: PackedByteArray = old.a.duplicate()
	two.encode_u32(4, 2)
	_holds("a: as version 2", two, old.a_is)
	var later: PackedByteArray = _rings(old.b).save_edits()
	later.encode_u32(4, 5)
	var short := 0
	for cut in [8, 40, old.b.size() / 2, old.b.size() - 3]:
		short += 1 if _rings(old.b.slice(0, cut)) == null else 0
	check("cut short or of a later version: refused", _rings(later) == null and short == 4, "%d of 4 cut short" % short)
