extends "res://tools/probes/probe.gd"
## Water goes down into holes and fills them (Docs/WaterPlan.md section 24). Headless, on a box ground,
## at the game's column size (20 cm). `--trace` prints how each fill went.
##   - a bucket poured on flat ground 1 m from a pit runs to the pit, most of it;
##   - one poured at the top of a gentle slope runs down it into the pit at its foot and leaves no film;
##   - a spring beside a pit fills it to the brim, then runs on past it; taken away, what filled the pit
##     stays, and the stream dries;
##   - a shaft dug under a pond: the water drops down it and fills it, none lost while some of it is in the air;
##   - volume is conserved to the unit throughout, what a spring gave included.
##     godot --headless --path . --script res://tools/probes/water_hole_probe.gd

const C := 4

var w: VoxelWater
var vol_err := 0
var trace := false


func _error() -> int:
	var s: Dictionary = w.get_stats()
	return absi(w.count_finite() + int(s.units_dried) + int(s.units_displaced) + int(s.units_absorbed) + int(s.units_scooped) - int(s.units_added) - int(s.get("units_cut_off", 0)) - int(s.get("units_sprung", 0)))


func _ticks(n: int) -> void:
	for i in n:
		w.tick()
	vol_err = maxi(vol_err, _error())


## Units (one column, one voxel) of water of any kind in [x0, x1) x [z0, z1), and the lowest and highest tops.
func _held(x0: int, z0: int, x1: int, z1: int) -> Array:
	var a := w.spans_in(x0, z0, x1, z1)
	var n := 0
	var lo := 1 << 30
	var hi := -(1 << 30)
	for k in range(0, a.size(), 6):
		n += a[k + 3]
		lo = mini(lo, a[k + 2] + a[k + 3])
		hi = maxi(hi, a[k + 2] + a[k + 3])
	return [n, lo, hi, a.size() / 6]


## All the water that is not outside [x0, x1) x [z0, z1), with the parts of a voxel the spans hold too.
func _inside(x0: int, z0: int, x1: int, z1: int) -> int:
	return w.count_finite() - (_held(-400, -400, 400, 400)[0] - _held(x0, z0, x1, z1)[0])


func _flat() -> void:
	# A pit 1.6 x 1.6 m, 1 m deep; 1 m^3 poured with its middle 1.8 m from the pit's edge.
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -20, 0), Vector3i(32, 0, 32), false)
	w.create(C, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(-48, 0, 8), Vector3i(20, 20, 20))
	for s in 30:
		_ticks(20)
		if trace and s % 3 == 0:
			note("flat %d s: %s in the pit, %s in all" % [2 * s + 2, _held(0, 0, 32, 32), _held(-400, -400, 400, 400)])
	var got: Array = [_inside(0, 0, 32, 32)]
	check("a bucket poured on the flat 1 m from a pit runs into it", got[0] > added * 0.6 and vol_err == 0,
			"%d of %d units in it after 60 s, volume error %d" % [got[0], added, vol_err])


func _slope() -> void:
	# 5 cm down every 40 cm along +x (1 in 8) for 6.4 m, 3.2 m wide between walls, to a pit 1.6 m long.
	w.ground_reset(0)
	for k in 16:
		w.ground_box(Vector3i(8 * k, 0, 0), Vector3i(8 * k + 8, 16 - k, 64), true)
	w.ground_box(Vector3i(-8, 0, -8), Vector3i(0, 60, 72), true)
	w.ground_box(Vector3i(0, 0, -8), Vector3i(168, 60, 0), true)
	w.ground_box(Vector3i(0, 0, 64), Vector3i(168, 60, 72), true)
	w.ground_box(Vector3i(160, 0, 0), Vector3i(168, 60, 64), true)
	w.ground_box(Vector3i(128, -20, 0), Vector3i(160, 0, 64), false)
	w.create(C, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(8, 16, 22), Vector3i(20, 20, 20))
	for s in 15:
		_ticks(20)
		if trace:
			note("slope %d s: %s in the pit, %s on the slope" % [2 * s + 2, _held(128, 0, 160, 64), _held(0, 0, 128, 64)])
	var got: Array = [_inside(128, 0, 160, 64)]
	var left: Array = _held(0, 0, 128, 64)
	check("one poured at the top of a slope runs down into the pit at its foot", got[0] > added * 0.9 and vol_err == 0,
			"%d of %d units in it after 30 s, volume error %d" % [got[0], added, vol_err])
	check("and leaves no film on the slope", left[3] <= 8, "%d columns still wet" % left[3])


func _spring() -> void:
	# A pit 1.6 x 1.6 m, 1 m deep; a spring 80 cm from it on flat ground.
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -20, 0), Vector3i(32, 0, 32), false)
	w.create(C, 20000)
	vol_err = 0
	w.add_source(-14, 14, 4)
	var brim := -1
	for s in 60:
		_ticks(20)
		var got: Array = _held(0, 0, 32, 32)
		if trace and s % 5 == 0:
			note("spring %d s: %s in the pit, %s in all, %d active" % [2 * s + 2, got, _held(-400, -400, 400, 400), w.get_stats().active])
		if brim < 0 and got[3] == 64 and got[1] >= -1:
			brim = 2 * s + 2
	check("a spring beside a pit fills it to the brim", brim > 0, "full after %d s; tops %s" % [brim, _held(0, 0, 32, 32)])
	var calm: Dictionary = w.get_stats()
	check("then it stands: little is worked out while the spring runs on", int(calm.active) < 3000 and vol_err == 0,
			"%d active columns, volume error %d" % [calm.active, vol_err])
	w.remove_source(-14, 14)
	_ticks(1200)
	var kept: Array = _held(0, 0, 32, 32)
	var all: Array = _held(-400, -400, 400, 400)
	check("the spring taken away, the pit stays full and the rest dries", kept[0] > 64 * 16 and all[0] - kept[0] < 64 and vol_err == 0,
			"%d of 1280 units in the pit, %d outside it, volume error %d" % [kept[0], all[0] - kept[0], vol_err])


func _shaft() -> void:
	# A pond 3.2 x 3.2 m, 40 cm deep in a pit, then a shaft 80 cm square and 3 m deep under its corner.
	w.ground_reset(0)
	w.ground_box(Vector3i(0, -12, 0), Vector3i(64, 0, 64), false)
	w.create(C, 20000)
	vol_err = 0
	var added := w.add_finite(Vector3i(0, -12, 0), Vector3i(64, 8, 64))
	_ticks(100)
	w.ground_box(Vector3i(40, -72, 40), Vector3i(56, -12, 56), false)
	for i in 400:
		_ticks(1)
	var got: Array = _held(40, 40, 56, 56)
	check("a shaft dug under a pond fills with its water, none of it lost", got[0] >= 16 * 60 and vol_err == 0,
			"%d of 960 units in the shaft, %d poured, volume error %d" % [got[0], added, vol_err])


func _run() -> void:
	trace = "--trace" in OS.get_cmdline_user_args()
	w = VoxelWater.new()
	_flat()
	_slope()
	_spring()
	_shaft()
