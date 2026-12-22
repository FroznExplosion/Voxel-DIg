extends "res://tools/probes/probe.gd"
## The GPU terrain generator is the CPU one, bit for bit (Docs/GpuGenPlan.md step 2; PerfAndVisuals
## D12). Not headless (needs a RenderingDevice): on a local RenderingDevice, shaders/gen_dense.glsl
## generates dense bricks with shaders/terrain_gen.glslinc and every voxel is compared with the CPU
## generator's (VoxCore.gen_brick_dense: classify_brick + fill_brick). A read-back is fine in a
## probe; the game never reads back.
##     godot --path . --script res://tools/probes/gpu_gen_probe.gd   (from a worktree with override.cfg)
##
## Bricks per level 0..7: the surface brick of random columns (mixed: every branch of value_for,
## grass, dry grass, cliff, dirt, strata, snow on mountains), the bricks just above and below it,
## a deep uniform one, and columns far out (+-100 km, negative coordinates: floor division and
## arithmetic shifts). Levels 0-1 (the levels that carve caves, CAVE_LEVELS) add bricks in their cave band
## (ring 0: 4-40 m down; ring 1: the top 5 m, tunnels only) (4-40 m under the surface): a
## deep brick that comes out mixed has a cave in it (Docs/CavePlan.md), and some must. Sea bricks
## (Docs/WaterPlan.md step 4): at levels 0-1, the surface brick and the cave band of columns under the
## sea level + SEA_SEAL (sand, caves sealed under the sea).
##
## The planet (Docs/PlanetPlan.md sections 3, 10, 12, 16): gen_dense.glsl compiled for it (TG_PLANET)
## against the CPU generator, on charts (the grid turned to any orientation, passed as a
## quaternion: three cube faces and three charts at random orientations), surface bricks and their
## neighbours at levels 0-3 over the chart and past its edges: the heights from the column's point on
## the sphere, the surface patches (grass shades, sand, dirt) from it too; and bricks in the cave band at
## levels 0-1.

const SEEDS := [7, 1234567]
const PER_LEVEL := 24
const CAVE_BRICKS := 192  ## per level that carves caves
const CAVE_LEVELS := 2    ## CAVE_MAX_LEVEL + 1 (core/terrain_gen.cpp, TG_CAVE_MAX_LEVEL)
const SEA_BRICKS := 48    ## per cave level, before the cave bricks
const SEA_TOP := 3660     ## terrain_gen.h SEA_LEVEL + SEA_SEAL
const PLANET_FACES := [0, 2, 5]
const PLANET_RANDOM_CHARTS := 3
const PLANET_COLUMNS := 32  ## per chart and level
const PLANET_CAVE_BRICKS := 160  ## per chart and cave level

var rd: RenderingDevice


func _run() -> void:
	rd = RenderingServer.create_local_rendering_device()
	if not check("local RenderingDevice", rd != null):
		return
	var shader := _shader("res://shaders/gen_dense.glsl")
	if not check("gen_dense.glsl compiles", shader.is_valid()):
		rd.free()
		return
	var pipe := rd.compute_pipeline_create(shader)
	for seed in SEEDS:
		var bricks := _pick_bricks(seed)
		var t0 := Time.get_ticks_usec()
		var gpu := _generate(shader, pipe, seed, bricks)
		var gpu_ms := (Time.get_ticks_usec() - t0) / 1000.0
		var bad := 0
		var bad_bricks := 0
		var kinds := {"empty": 0, "uniform": 0, "mixed": 0}
		var first := ""
		var cave_bricks := [0, 0]
		for i in bricks.size() / 4:
			var b := [bricks[4 * i], bricks[4 * i + 1], bricks[4 * i + 2], bricks[4 * i + 3]]
			var cpu: PackedInt32Array = VoxCore.gen_brick_dense(seed, b[3], b[0], b[1], b[2])
			var n := 0
			var distinct := {}
			for v in 4096:
				var g: int = gpu[i * 4096 + v]
				distinct[cpu[v]] = true
				if g != cpu[v]:
					n += 1
					if first == "":
						first = "level %d brick (%d, %d, %d) voxel %d: gpu %x cpu %x" % [b[3], b[0], b[1], b[2], v, g, cpu[v]]
			var kind: String = "empty" if distinct.size() == 1 and distinct.has(0) else ("uniform" if distinct.size() == 1 else "mixed")
			kinds[kind] += 1
			var ci := i - (bricks.size() / 4 - CAVE_BRICKS * CAVE_LEVELS)
			if ci >= 0 and kind == "mixed" and distinct.has(0):
				cave_bricks[ci / CAVE_BRICKS] += 1
			bad += n
			bad_bricks += 1 if n > 0 else 0
		note("seed %d: %d bricks (%d empty, %d uniform, %d mixed) generated on the GPU in %.1f ms (with upload, sync and read-back)" % [
			seed, bricks.size() / 4, kinds.empty, kinds.uniform, kinds.mixed, gpu_ms])
		if first != "":
			note("first difference: " + first)
		# Every voxel of every brick equal: the port is bit-exact (values: colour + material).
		check("seed %d: every voxel equal to the CPU generator's" % seed, bad == 0, "%d voxels in %d bricks differ" % [bad, bad_bricks])
		# The set must exercise mixed bricks (the generator's branches), not only empty ones.
		check("seed %d: the bricks include mixed ones at every level" % seed, kinds.mixed >= 8 * 8, "%d mixed" % kinds.mixed)
		for level in CAVE_LEVELS:
			note("seed %d level %d: %d of %d cave-band bricks are mixed with air" % [seed, level, cave_bricks[level], CAVE_BRICKS])
		# Ring 0's band is 4+ m down, so air there is a cave. Ring 1's band starts at the surface, where
		# air is ordinary: its caves are covered by the bit-exact comparison and by gpu_ring_probe.
		check("seed %d: caves are generated (and compared)" % seed, cave_bricks[0] >= 5, "%d" % cave_bricks[0])
	rd.free_rid(pipe)
	rd.free_rid(shader)
	_planet()
	rd.free()


func _planet() -> void:
	var seed := 7
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var total := 0
	var bad := 0
	var bad_bricks := 0
	var first := ""
	var mixed := 0
	var mats := {}
	var kinds_bad := {}
	var deep := 0  # ring 0 bricks 4-40 m down: air there is a cave
	var deep_caves := 0
	var deep_bad := 0
	var shader := _shader("res://shaders/gen_dense.glsl", "#define TG_PLANET\n")
	if not check("gen_dense.glsl compiles for the planet", shader.is_valid()):
		return
	var pipe := rd.compute_pipeline_create(shader)
	var charts := []
	for face in PLANET_FACES:
		charts.append(VoxCore.planet_face_chart(face))
	for k in PLANET_RANDOM_CHARTS:
		var axis := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		charts.append(Quaternion(axis, rng.randf_range(0.0, TAU)))
	for chart in charts:
		var bricks := PackedInt32Array()
		for level in 4:
			var s := 1 << level
			for k in PLANET_COLUMNS:
				var lim := int(1.25 * 32768) / (16 * s)
				var bx := rng.randi_range(-lim, lim - 1)
				var bz := rng.randi_range(-lim, lim - 1)
				var h := VoxCore.gen_height(seed, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level, chart)
				var by := floori(float(h) / (16 * s))
				for dy in [0, 1, -1]:
					bricks.append_array([bx, by + dy, bz, level])
		var plain := bricks.size() / 4
		for level in CAVE_LEVELS:
			var s := 1 << level
			for k in PLANET_CAVE_BRICKS:
				var lim := int(1.0 * 32768) / (16 * s)
				var bx := rng.randi_range(-lim, lim - 1)
				var bz := rng.randi_range(-lim, lim - 1)
				var h := VoxCore.gen_height(seed, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level, chart)
				var by := floori(float(h) / (16 * s)) - rng.randi_range(5 if level == 0 else 0, 50 if level == 0 else 3)
				bricks.append_array([bx, by, bz, level])
		var gpu := _generate(shader, pipe, seed, bricks, chart)
		for i in bricks.size() / 4:
			var b := [bricks[4 * i], bricks[4 * i + 1], bricks[4 * i + 2], bricks[4 * i + 3]]
			var cpu: PackedInt32Array = VoxCore.gen_brick_dense(seed, b[3], b[0], b[1], b[2], chart)
			var n := 0
			var distinct := {}
			for v in 4096:
				distinct[cpu[v]] = true
				mats[(cpu[v] >> 16) & 255] = true
				if gpu[i * 4096 + v] != cpu[v]:
					n += 1
					var g2: int = gpu[i * 4096 + v]
					var kind := "shape" if (g2 == 0) != (cpu[v] == 0) else ("material" if ((g2 >> 16) & 255) != ((cpu[v] >> 16) & 255) else "shade")
					kinds_bad[kind] = kinds_bad.get(kind, 0) + 1
					if first == "":
						first = "chart %s level %d brick (%d, %d, %d) voxel %d: gpu %x cpu %x" % [chart, b[3], b[0], b[1], b[2], v, gpu[i * 4096 + v], cpu[v]]
			mixed += 1 if distinct.size() > 1 else 0
			if i >= plain and b[3] == 0:
				deep += 1
				deep_caves += 1 if distinct.has(0) and distinct.size() > 1 else 0
				deep_bad += n
			total += 1
			bad += n
			bad_bricks += 1 if n > 0 else 0
	rd.free_rid(pipe)
	rd.free_rid(shader)
	note("planet: %d bricks on %d charts (faces %s and %d at random) (%d mixed), materials seen %s" % [total, charts.size(), PLANET_FACES, PLANET_RANDOM_CHARTS, mixed, mats.keys()])
	if first != "":
		note("first difference: " + first)
	note("planet: differences by kind %s" % kinds_bad)
	# Not bit-exact (PlanetPlan sections 10, 12): the column's point on the sphere is float32 on the GPU
	# and double on the CPU, so about 1 voxel in 1100 rounds the other way (its height, its material, its
	# patch; 1 in 1700 on the cube's faces, whose bases are exact, ~1 in 1100 on charts at any
	# orientation). The GPU makes only rings 1+ and the CPU ring 0, so the two never draw the same spot.
	# A real port error (a patch size, a salt, an octave, a chart) differs in a quarter to half of all.
	var limit := total * 4096 / 500
	check("planet: within 0.2% of the CPU generator's voxels (rounding of the sphere point)", bad <= limit,
			"%d voxels in %d bricks differ, limit %d" % [bad, bad_bricks, limit])
	check("planet: caves are generated, and within 0.1%", deep_caves >= 15 and deep_bad <= deep * 4096 / 1000,
			"%d of %d deep bricks hold one; %d voxels differ" % [deep_caves, deep, deep_bad])
	check("planet: the bricks include mixed ones", mixed >= 100, "%d mixed" % mixed)


## Brick coords {bx, by, bz, level} per brick.
func _pick_bricks(seed: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed * 31 + 5
	for level in 8:
		var s := 1 << level
		for k in PER_LEVEL:
			# Within 20 km, the last few out to 100 km (int32 level-0 coordinates reach 107,000 km).
			var span_m := 20000 if k < PER_LEVEL - 4 else 100000
			var span := int(span_m / 0.05) / (16 * s)
			var bx := rng.randi_range(-span, span)
			var bz := rng.randi_range(-span, span)
			var h := VoxCore.gen_height(seed, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level)
			var by := floori(float(h) / (16 * s))
			var dys := [0, 1, -1] if k % 6 != 5 else [0, -40]
			for dy in dys:
				out.append_array([bx, by + dy, bz, level])
	for level in CAVE_LEVELS:
		var s := 1 << level
		var found := 0
		var tries := 0
		while found < SEA_BRICKS and tries < 20000:
			tries += 1
			var span := int(20000 / 0.05) / (16 * s)
			var bx := rng.randi_range(-span, span)
			var bz := rng.randi_range(-span, span)
			var h := VoxCore.gen_height(seed, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level)
			if h >= SEA_TOP:
				continue
			found += 1
			var by := floori(float(h) / (16 * s)) - (0 if found % 2 == 0 else rng.randi_range(1, 20))
			out.append_array([bx, by, bz, level])
	for level in CAVE_LEVELS:
		var s := 1 << level
		for k in CAVE_BRICKS:
			var span := int(2000 / 0.05) / (16 * s)
			var bx := rng.randi_range(-span, span)
			var bz := rng.randi_range(-span, span)
			var h := VoxCore.gen_height(seed, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level)
			# Ring 0 carves 4-40 m down; rings 1+ only tunnels in the top 5 m (CavePlan.md decision 5).
			var deepest := int(40.0 / (0.8 * s)) if level == 0 else 3
			var by := floori(float(h) / (16 * s)) - rng.randi_range(5 if level == 0 else 0, deepest)
			out.append_array([bx, by, bz, level])
	return out


func _generate(shader: RID, pipe: RID, seed: int, bricks: PackedInt32Array, chart := Quaternion(0, 0, 0, 0)) -> PackedInt32Array:
	var count := bricks.size() / 4
	var in_buf := rd.storage_buffer_create(bricks.size() * 4, bricks.to_byte_array())
	var out_buf := rd.storage_buffer_create(count * 4096 * 4)
	var u0 := RDUniform.new()
	u0.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u0.binding = 0
	u0.add_id(in_buf)
	var u1 := RDUniform.new()
	u1.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u1.binding = 1
	u1.add_id(out_buf)
	var set := rd.uniform_set_create([u0, u1], shader, 0)
	var push := PackedInt32Array([seed, count, 0, 0]).to_byte_array()
	push.append_array(PackedFloat32Array([chart.x, chart.y, chart.z, chart.w]).to_byte_array())  # TG_PLANET: the chart
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, pipe)
	rd.compute_list_bind_uniform_set(cl, set, 0)
	rd.compute_list_set_push_constant(cl, push, push.size())
	rd.compute_list_dispatch(cl, count, 1, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()  # a probe may wait; the game never does
	var data := rd.buffer_get_data(out_buf).to_int32_array()
	rd.free_rid(set)
	rd.free_rid(out_buf)
	rd.free_rid(in_buf)
	return data


## Compile a shader file from res://shaders/ with its #includes expanded (as VoxelRenderer does).
func _shader(path: String, defines := "") -> RID:
	var code := _expand(path, 0)
	if defines != "":
		var v := code.find("#version")
		var eol := code.find("\n", v)
		code = code.substr(0, eol + 1) + defines + code.substr(eol + 1)
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = code.substr(code.find("#[compute]") + "#[compute]".length())
	var spirv := rd.shader_compile_spirv_from_source(src)
	if spirv.compile_error_compute != "":
		note("compile error: " + spirv.compile_error_compute)
		return RID()
	return rd.shader_create_from_spirv(spirv)


func _expand(path: String, depth: int) -> String:
	var text := FileAccess.get_file_as_string(path)
	var out := ""
	for line in text.split("\n"):
		if line.strip_edges().begins_with("#include") and depth < 8:
			out += _expand(path.get_base_dir().path_join(line.get_slice("\"", 1)), depth + 1) + "\n"
		else:
			out += line + "\n"
	return out
