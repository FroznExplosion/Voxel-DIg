extends "res://tools/probes/probe.gd"
## Planets of other sizes and kinds (Docs/PlanetBodies.md). Not headless (a local RenderingDevice), ~30 s. On each of a dozen:
##  1. The GPU generator makes the CPU's voxels (gen_dense.glsl with the body's defines), at levels 0-3: surface, neighbours
##     and cave band. (Not to the bit: gpu_gen_probe.)
##  2. A dry planet has no ground under the sea's level but in its landmark; a green one has sea and land.
##  3. Its ground stays over the undiggable core and under PLANET_MAX_Y, and every country and its flats are found on it.
## And Home, set again after them all, is the planet it was.
##     godot --path . --script res://tools/probes/planet_body_probe.gd

const SEED := 7
const LIST := [[1, 2000], [1, 800], [1, 200], [2, 800], [2, 400], [3, 800], [3, 200], [4, 800], [4, 400], [5, 800], [5, 200], [6, 150], [6, 75], [6, 40], [6, 18], [6, 8], [6, 3]]
## Mixed: shape, look, mark, caves, air, sea, ore; radius.
const MIXED := [[[1, 3, 2, 3, 3, 0, 2], 400], [[3, 1, 1, 1, 1, 1, 0], 800], [[5, 2, 3, 0, 2, 0, 1], 200], [[6, 4, 1, 3, 4, 0, 2], 2000], [[2, 6, 0, 2, 1, 1, 1], 400]]
const COLUMNS := 20

var rd: RenderingDevice


func _heights() -> int:
	var out := PackedInt32Array()
	for k in 500:
		out.append(VoxCore.gen_height(SEED, k * 91 - 20000, k * 53 - 11000, 0, VoxCore.planet_face_chart(k % 6)))
	return hash(out)


func _run() -> void:
	rd = RenderingServer.create_local_rendering_device()
	if not check("local RenderingDevice", rd != null):
		return
	var home := _heights()
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for b: Array in LIST:
		_one(b[0], b[1], rng)
	for b: Array in MIXED:
		_one(b[0][0], b[1], rng, b[0])
	VoxelPlanet.set_body(0, 2000.0)
	check("Home is as it was", _heights() == home)
	rd.free()


func _one(theme: int, radius: float, rng: RandomNumberGenerator, mix := []) -> void:
	VoxelPlanet.set_body(theme, radius)
	if mix:
		var own := {}
		for k in PlanetBodies.PARTS.size():
			own[PlanetBodies.PARTS[k].id] = mix[k]
		VoxelPlanet.set_recipe(own, radius)
	var body := VoxelPlanet.get_body()
	var planet := VoxelPlanet.new()
	var bake := planet.create(SEED, 512)
	var nm: String = "%s, %.0f m" % [mix if mix else "theme %d" % theme, radius]
	var src := FileAccess.get_file_as_string("res://shaders/gen_dense.glsl")
	var shader := _shader("res://shaders/gen_dense.glsl", "#define TG_PLANET\n" + str(body.defines))
	if not check("%s: compiles" % nm, shader.is_valid() and src != ""):
		return
	var pipe := rd.compute_pipeline_create(shader)
	var bad := 0
	var total := 0
	var first := ""
	for c in 3:
		var chart := Quaternion(Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized(), rng.randf() * TAU)
		var bricks := PackedInt32Array()
		for level in 4:
			var s := 1 << level
			for k in COLUMNS:
				var lim := maxi(1, int(0.9 * float(body.face_half)) / (16 * s))
				var bx := rng.randi_range(-lim, lim - 1)
				var bz := rng.randi_range(-lim, lim - 1)
				var by := floori(float(VoxCore.gen_height(SEED, bx * 16 * s + 8 * s, bz * 16 * s + 8 * s, level, chart)) / (16 * s))
				for dy: int in [0, 1, -1, -rng.randi_range(2, maxi(3, 30 >> level))]:
					bricks.append_array([bx, by + dy, bz, level])
		var gpu := _generate(shader, pipe, bricks, chart)
		for i in bricks.size() / 4:
			var cpu: PackedInt32Array = VoxCore.gen_brick_dense(SEED, bricks[4 * i + 3], bricks[4 * i], bricks[4 * i + 1], bricks[4 * i + 2], chart)
			total += 4096
			if cpu == gpu.slice(i * 4096, i * 4096 + 4096):
				continue
			for v in 4096:
				if gpu[i * 4096 + v] != cpu[v]:
					bad += 1
					if first == "":
						first = "level %d, brick %s, voxel %d: gpu %x, cpu %x" % [bricks[4 * i + 3], [bricks[4 * i], bricks[4 * i + 1], bricks[4 * i + 2]], v, gpu[i * 4096 + v], cpu[v]]
	rd.free_rid(pipe)
	rd.free_rid(shader)
	check("%s: the GPU's ground is the CPU's" % nm, bad <= total / 300, "%.3f%% of voxels differ; %s" % [100.0 * bad / total, first])
	# The whole of it, from points all over.
	var lo := INF
	var hi := -INF
	var wet := 0
	var mark: Vector3 = body.landmark
	var colours := {}
	for i in 6000:
		var y := 1.0 - (float(i) + 0.5) / 3000.0
		var d := Vector3(cos(i * 2.39996) * sqrt(1.0 - y * y), y, sin(i * 2.39996) * sqrt(1.0 - y * y))
		var over := planet.surface_radius(d) - radius
		if over < 0.0:
			wet += 1 if d.angle_to(mark) * radius > float(body.landmark_radius) * 1.05 else 0
		lo = minf(lo, over)
		hi = maxf(hi, over)
	for k in 240:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var chart := planet.chart_centred(d, d.cross(Vector3(0.3, 0.5, 0.8)).normalized())
		var h := VoxCore.gen_height(SEED, 0, 0, 0, chart)
		var dense: PackedInt32Array = VoxCore.gen_brick_dense(SEED, 0, 0, (h - 1) >> 4, 0, chart)
		var v: int = dense[16 * ((h - 1) & 15)]
		colours[v] = int(colours.get(v, 0)) + 1
	check("%s: %s" % [nm, "sea and land" if body.sea else "dry but for its landmark"], (wet > (900 if mix.is_empty() else 0) and wet < 4500) if body.sea else wet == 0, "%d of 6000 points under the sea's level; ground from %.1f to %.1f m over it" % [wet, lo, hi])
	check("%s: its ground is over its core, and varied" % nm, radius + lo > float(body.core_radius) + minf(2.0, 0.3 * radius) and hi * 20.0 + 3600 < 14000 and colours.size() >= 8,
			"core %.0f m, %d colours; map baked in %.0f ms" % [body.core_radius, colours.size(), bake])


func _generate(shader: RID, pipe: RID, bricks: PackedInt32Array, chart: Quaternion) -> PackedInt32Array:
	var count := bricks.size() / 4
	var in_buf := rd.storage_buffer_create(bricks.size() * 4, bricks.to_byte_array())
	var out_buf := rd.storage_buffer_create(count * 4096 * 4)
	var u := []
	for k in 2:
		var one := RDUniform.new()
		one.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		one.binding = k
		one.add_id([in_buf, out_buf][k])
		u.append(one)
	var uset := rd.uniform_set_create(u, shader, 0)
	var push := PackedInt32Array([SEED, count, 0, 0]).to_byte_array()
	push.append_array(PackedFloat32Array([chart.x, chart.y, chart.z, chart.w]).to_byte_array())
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, pipe)
	rd.compute_list_bind_uniform_set(cl, uset, 0)
	rd.compute_list_set_push_constant(cl, push, push.size())
	rd.compute_list_dispatch(cl, count, 1, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()
	var out := rd.buffer_get_data(out_buf).to_int32_array()
	rd.free_rid(uset)
	rd.free_rid(in_buf)
	rd.free_rid(out_buf)
	return out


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
