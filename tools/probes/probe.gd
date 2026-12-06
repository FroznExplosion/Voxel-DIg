extends SceneTree
## Shared base for headless probes: numbered checks, one line each, and an exit
## code (0 all passed, 1 any failed). "Nothing here is believed without a probe."
##
## A probe extends this file, overrides _run() and calls check() for each claim.
## Before trusting a check, read what it is FOR (its comment), not just its name
## (CLAUDE.md, "Testing").

var _name := "probe"
var _checks := 0
var _failed := 0


func _init() -> void:
	_name = get_script().resource_path.get_file().get_basename()
	_start.call_deferred()


func _start() -> void:
	if not ClassDB.class_exists(&"VoxCore"):
		printerr("[%s] voxcore extension not loaded: build it (python -m SCons in gdextension/voxcore)" % _name)
		quit(1)
		return
	await _run()
	print("[%s] %d checks, %d failed: %s" % [_name, _checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	quit(0 if _failed == 0 else 1)


## Override. May await.
func _run() -> void:
	pass


func check(what: String, ok: bool, detail: String = "") -> bool:
	_checks += 1
	if not ok:
		_failed += 1
	print("[%s] %2d %s  %s%s" % [_name, _checks, "ok  " if ok else "FAIL", what, ("  (" + detail + ")") if detail != "" else ""])
	return ok


func note(text: String) -> void:
	print("[%s]    %s" % [_name, text])
