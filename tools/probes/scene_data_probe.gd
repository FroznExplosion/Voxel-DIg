extends SceneTree

## shaders/scene_data.glslinc against the engine that runs this: the engine carries its shaders' source as
## text, so its own `struct SceneData` is read out of the executable and must have the same fields in the
## same order. A new Godot that adds one moves every field after it, and the whole of last frame's data:
## false motion vectors, and an FSR2 that averages nothing, with no error anywhere.
##     godot --headless --path . --script res://tools/probes/scene_data_probe.gd

var _checks := 0
var _failed := 0


func _check(what: String, ok: bool, detail: String) -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print("[scene_data_probe] %2d %s  %s  (%s)" % [_checks, "ok  " if ok else "FAIL", what, detail])


## "type name" of each field, without comments and what only a double precision engine has.
func _fields(source: String) -> PackedStringArray:
	var out := PackedStringArray()
	var skip := false
	for line in source.split("\n"):
		line = line.get_slice("//", 0).strip_edges()
		if line.begins_with("#ifdef USE_DOUBLE_PRECISION"):
			skip = true
		elif line.begins_with("#endif"):
			skip = false
		elif line.ends_with(";") and not skip and line != "};":
			out.append(" ".join(line.trim_suffix(";").split(" ", false)))
	return out


func _struct(source: String) -> String:
	var a := source.find("struct SceneData {")
	return source.substr(a, source.find("};", a) - a) if a >= 0 else ""


func _init() -> void:
	# The console wrapper is a small program of its own: the engine is the file beside it.
	var path := OS.get_executable_path().replace("_console.exe", ".exe")
	var ours := _fields(_struct(FileAccess.get_file_as_string("res://shaders/scene_data.glslinc")))
	var theirs := PackedStringArray()
	var f := FileAccess.open(path, FileAccess.READ)
	var key := "struct SceneData {".to_ascii_buffer()
	const PART := 1 << 24
	while f and f.get_position() < f.get_length() and theirs.is_empty():
		var from := f.get_position()
		var part := f.get_buffer(PART)
		var hex := part.hex_encode()
		var i := hex.find(key.hex_encode())
		if i >= 0:
			f.seek(from + i / 2)
			theirs = _fields(_struct(f.get_buffer(8192).get_string_from_ascii()))
		elif part.size() == PART:
			f.seek(from + PART - key.size())
	_check("the engine's SceneData is found", theirs.size() > 20, "%d fields, Godot %s" % [theirs.size(), Engine.get_version_info().string])
	var first := -1
	for i in maxi(ours.size(), theirs.size()):
		if i >= ours.size() or i >= theirs.size() or ours[i] != theirs[i]:
			first = i
			break
	_check("ours is the same", first < 0 and not ours.is_empty(), "%d fields" % ours.size() if first < 0 else "field %d: ours '%s', the engine's '%s'" % [first, ours[first] if first < ours.size() else "-", theirs[first] if first < theirs.size() else "-"])
	print("[scene_data_probe] %d checks, %d failed: %s" % [_checks, _failed, "PASS" if _failed == 0 else "FAIL"])
	quit(0 if _failed == 0 else 1)
