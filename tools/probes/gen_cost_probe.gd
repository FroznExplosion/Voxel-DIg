extends "res://tools/probes/probe.gd"
## What ring 0 costs the workers on the planet (Docs/PlanetPlan.md section 23): its 4096 sectors built around three
## places on land, three times each; the least worker time of the three. Headless. A figure to compare builds of the
## library by (run them one after the other on a PC with room); its limit only catches a big step back.
##     godot --headless --path . --script res://tools/probes/gen_cost_probe.gd


func _run() -> void:
	var planet := VoxelPlanet.new()
	planet.create(7, 256)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var total := 0.0
	var places := 0
	while places < 3:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var h := planet.surface_radius(d)
		if h < planet.get_radius() + 15.0:
			continue
		places += 1
		var least := INF
		var hash_ := 0
		for k in 3:
			var r := VoxelRings.new()
			r.set_planet_chart(planet.chart_centred(d, d.cross(Vector3.UP).normalized()))
			r.create(1, 7, 6)
			while int(r.get_frame_stats().get("rings_ready", 0)) < 1:
				r.update(d * (h + 2.0), 50.0, 1 << 26)
				await process_frame
			least = minf(least, float(r.get_stats().gen_ms_total))
			hash_ = int(r.get_stats().packed_bytes)
		note("place %d, %.0f m over the sea: %.0f ms of the workers' time for ring 0, %.3f ms a sector; %d bytes packed" % [places, h - planet.get_radius(), least, least / 4096.0, hash_])
		total += least
	check("ring 0 takes the workers under 2.5 s", total / 3.0 < 2500.0, "%.0f ms, the mean of three places" % (total / 3.0))
