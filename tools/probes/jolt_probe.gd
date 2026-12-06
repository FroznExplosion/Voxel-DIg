extends "res://tools/probes/probe.gd"
## Our own Jolt world, compiled into voxcore (Handoff-Phase0.md 4.2): a JPH::PhysicsSystem
## drops a 1 m box from 1 m onto a static box and steps 60 times at 1/60 s. It must come to
## rest on the floor. This is Jolt linked into the extension, not Godot's built-in Jolt.
##     godot --headless --path . --script res://tools/probes/jolt_probe.gd


func _run() -> void:
	var r: Dictionary = VoxCore.jolt_smoke_test(60, 1.0)
	note("rest_y %.4f  speed %.4f  sleeping %s  %.3f ms/step" % [r.rest_y, r.speed, r.sleeping, r.step_ms_mean])
	# The box centre ends half its size above the floor's top face (y = 0): it fell and stopped.
	# Jolt lets resting contacts sink up to its penetration slop (2 cm), so 0.47..0.51 is resting;
	# through the floor or still in the air would be far outside.
	check("box rests on the floor (centre y in 0.47..0.51)", r.rest_y > 0.47 and r.rest_y < 0.51, "%.4f" % r.rest_y)
	# Resting means not moving: under 5 cm/s after one second.
	check("box is still (speed < 0.05 m/s)", r.speed < 0.05, "%.4f" % r.speed)
	check("core reports ok", r.ok)
