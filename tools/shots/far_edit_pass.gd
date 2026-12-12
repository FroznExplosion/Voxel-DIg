extends Node

## Editing past ring 0, seen. After the rings are built the camera looks at ground ~600 m away; the
## edit tool's ray (VoxelRings.raycast: past ring 0 through the generator and the log) finds it, and
## a 16 m crater is dug there. Checks: the target is past ring 0, the ray costs under 5 ms, and the
## picture around the target changes (more than a patch elsewhere does, TAA noise) once the far rings
## regenerate. Pictures shots/far_edit_*.png, with a closer look from 150 m (far_edit_close).
##     godot --path . res://scenes/rings.tscn -- --faredit   (worktree with override.cfg)

var scene: RingScene
var _checks := 0
var _failed := 0


func _ready() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[faredit] %2d %s  %s%s" % [_checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])


func _settle() -> void:
	var t0 := Time.get_ticks_msec()
	while not scene.world.is_settled() and Time.get_ticks_msec() - t0 < 20000:
		await get_tree().process_frame
	for i in 30:
		await get_tree().process_frame


## The share of pixels within 30 px of `c` that differ between the two pictures.
func _changed(a_img: Image, b_img: Image, c: Vector2i) -> float:
	var changed := 0
	var n := 0
	for y in range(c.y - 30, c.y + 31, 2):
		for x in range(c.x - 30, c.x + 31, 2):
			if x < 0 or y < 0 or x >= b_img.get_width() or y >= b_img.get_height():
				continue
			n += 1
			var a := a_img.get_pixel(x, y)
			var b := b_img.get_pixel(x, y)
			if absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b) > 0.15:
				changed += 1
	return float(changed) / maxi(1, n)


func _run() -> void:
	scene.measuring = true
	scene.camera.scripted = true
	while scene.loading:
		await get_tree().process_frame
	var w := scene.world
	var tx := 600.0
	var tz := 150.0
	var ty := w.terrain_height(tx, tz)
	var eye := Vector3(0.0, maxf(w.terrain_height(0, 0), ty) + 80.0, 0.0)
	var target := Vector3(tx, ty, tz)
	scene.camera.look_from(eye, target)
	await _settle()
	var before := get_viewport().get_texture().get_image()
	before.save_png("res://shots/far_edit_before.png")
	var cam: Camera3D = scene.camera
	var hit: Dictionary = w.raycast(cam.global_position, -cam.global_basis.z, 2000.0)
	_check("the ray finds the far ground", not hit.is_empty() and hit.get("far", false) and hit.position.distance_to(target) < 30.0,
			"hit %s (%.2f ms), aimed at %s" % [hit.get("position", "nothing"), hit.get("ms", 0.0), target])
	_check("the far ray is cheap", not hit.is_empty() and hit.ms < 5.0, "%.2f ms" % hit.get("ms", 0.0))
	if hit.is_empty():
		get_tree().quit(1)
		return
	var ms := w.edit_sphere(hit.position, 16.0, 0, 0)
	await _settle()
	var after := get_viewport().get_texture().get_image()
	after.save_png("res://shots/far_edit_after.png")
	# Pixels around the target that changed, against a patch of ground elsewhere (TAA noise alone).
	var p := cam.unproject_position(hit.position)
	var sx := float(after.get_width()) / get_viewport().get_visible_rect().size.x
	var c := Vector2i(p * sx)
	var near := _changed(before, after, c)
	var control := _changed(before, after, Vector2i(after.get_width() / 8, after.get_height() * 7 / 8))
	_check("the crater shows at that distance", near > 2.0 * control and near > 0.1,
			"%.0f%% of pixels around it changed, %.0f%% elsewhere; op %.2f ms" % [100.0 * near, 100.0 * control, ms])
	# A closer look (150 m off, still past ring 0) for the eye.
	scene.camera.look_from(hit.position + Vector3(-100.0, 110.0, -40.0), hit.position)
	await _settle()
	get_viewport().get_texture().get_image().save_png("res://shots/far_edit_close.png")
	print("[faredit] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	get_tree().quit(0 if _failed == 0 else 1)
