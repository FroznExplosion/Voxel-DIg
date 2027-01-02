class_name StatsCorner
extends Label
## Top right: frames a second, and under it what the game takes of the computer. F1: all of it, the frames alone, nothing.

const EVERY_S := 0.5
enum { ALL, FRAMES, NOTHING }

var renderer: Callable  ## the VoxelRenderer drawing now
var shown := ALL

var _more: Label
var _since := 0.0
var _frames := 0
var _worst := 0.0
var _card := ""


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	grow_horizontal = Control.GROW_DIRECTION_BEGIN
	offset_right = -14.0
	offset_top = 8.0
	horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_theme_font_size_override("font_size", 22)
	_outline(self, 6)
	_more = Label.new()
	_more.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_more.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_more.offset_top = 32.0
	_more.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_more.add_theme_font_size_override("font_size", 13)
	_outline(_more, 4)
	add_child(_more)
	_card = RenderingServer.get_video_adapter_name()
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _outline(l: Label, size_: int) -> void:
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	l.add_theme_constant_override("outline_size", size_)


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k != null and k.pressed and not k.echo and k.keycode == KEY_F1:
		shown = (shown + 1) % 3
		_since = EVERY_S


func _process(delta: float) -> void:
	_since += delta
	_frames += 1
	_worst = maxf(_worst, delta)
	visible = shown != NOTHING and not TestWindow.hands_off
	if _since < EVERY_S:
		return
	text = "%d fps" % roundi(Engine.get_frames_per_second())
	_more.visible = shown == ALL
	if visible and shown == ALL:
		_more.text = readout(_since / _frames, _worst)
	_since = 0.0
	_frames = 0
	_worst = 0.0


func readout(mean_s: float, worst_s: float) -> String:
	var vp := get_viewport().get_viewport_rid()
	var m: Dictionary = VoxCore.memory(_card)
	var out := PackedStringArray()
	out.append("frame %.1f ms, slowest %.1f" % [mean_s * 1000.0, worst_s * 1000.0])
	out.append("graphics card %.1f ms" % RenderingServer.viewport_get_measured_render_time_gpu(vp))
	if m.has("cpu"):
		out.append("processor %d%%" % roundi(100.0 * float(m.cpu)))
	if m.has("ram"):
		out.append("RAM %.1f GB (computer %.1f of %.0f)" % [_gb(m.ram), _gb(m.pc_ram_used), _gb(m.pc_ram)])
	if m.has("vram"):
		out.append("VRAM %.1f of %.0f GB" % [_gb(m.vram), _gb(m.vram_all)])
	else:
		out.append("VRAM %.1f GB" % _gb(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)))
	if renderer.is_valid() and renderer.call() != null:
		var size_: Variant = renderer.call().get_stats().get("internal_size")
		if size_ != null:
			out.append("drawn at %d x %d" % [size_.x, size_.y])
	return "\n".join(out)


static func _gb(bytes: int) -> float:
	return bytes / 1073741824.0
