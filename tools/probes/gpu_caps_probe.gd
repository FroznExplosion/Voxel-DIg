extends "res://tools/probes/probe.gd"
## Not headless (needs a RenderingDevice). Handoff-Phase0.md section 5, spikes 4 and 5, on a local
## RenderingDevice (not the one drawing the window):
##   4. the largest storage buffer the driver gives us: buffers of 512 MiB, 1 GiB and just under
##      2 GiB are created one at a time, a compute shader writes and reads back their LAST uint, and
##      each is freed before the next (free RAM on this machine is often low, brickcity CLAUDE.md).
##      vulkaninfo's maxBufferSize / maxMemoryAllocationSize (2 GiB) say why no bigger one is tried.
##   5. whether 64-bit integers (GL_ARB_gpu_shader_int64) and subgroup ops compile and give right
##      answers. The renderer uses uvec2 masks unless int64 works.
## A buffer over 2 GiB is not tried: storage_buffer_create takes a uint32 size and the driver's
## maxBufferSize is 2 GiB, so the pools are sized under it (VoxelWorld.set_gpu_capacity clamps).
##     godot --path . --script res://tools/probes/gpu_caps_probe.gd   (from a worktree with override.cfg)

const BASE := """
#version 450
layout(local_size_x = 64) in;
layout(set = 0, binding = 0, std430) restrict buffer Big { uint data[]; };
layout(set = 0, binding = 1, std430) restrict buffer Out { uint o[16]; };
layout(push_constant, std430) uniform P { uint last; uint pad0; uint pad1; uint pad2; } pc;
void main() {
	if (gl_LocalInvocationIndex == 0u) {
		data[pc.last] = 0xC0FFEEu;
		memoryBarrierBuffer();
		o[0] = data[pc.last];
	}
}
"""

const EXT := """
#version 450
#extension GL_ARB_gpu_shader_int64 : require
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_ballot : require
layout(local_size_x = 64) in;
layout(set = 0, binding = 0, std430) restrict buffer Big { uint data[]; };
layout(set = 0, binding = 1, std430) restrict buffer Out { uint o[16]; };
layout(push_constant, std430) uniform P { uint last; uint pad0; uint pad1; uint pad2; } pc;
void main() {
	uvec4 ballot = subgroupBallot(true);
	if (gl_LocalInvocationIndex == 0u) {
		uint64_t m = (uint64_t(0xF0F0F0F0u) << 32) | uint64_t(0x0F0F0F0Fu);
		uint64_t below = m & ((uint64_t(1) << 40) - uint64_t(1));
		uvec2 parts = unpackUint2x32(below);
		o[1] = uint(bitCount(parts.x) + bitCount(parts.y));   // expect 16 + 4 = 20
		o[2] = uint(m >> 36);                                  // expect 0x0F0F0F0F
		o[3] = gl_SubgroupSize;
		o[4] = subgroupBallotBitCount(ballot);
	}
}
"""

var rd: RenderingDevice


func _run() -> void:
	rd = RenderingServer.create_local_rendering_device()
	if not check("local RenderingDevice", rd != null):
		return
	note("device: %s / %s" % [rd.get_device_vendor_name(), rd.get_device_name()])
	note("limits: uniform buffer %d B, push constants %d B, compute shared %d B, workgroup invocations %d" % [
		rd.limit_get(RenderingDevice.LIMIT_MAX_UNIFORM_BUFFER_SIZE), rd.limit_get(RenderingDevice.LIMIT_MAX_PUSH_CONSTANT_SIZE),
		rd.limit_get(RenderingDevice.LIMIT_MAX_COMPUTE_SHARED_MEMORY_SIZE), rd.limit_get(RenderingDevice.LIMIT_MAX_COMPUTE_WORKGROUP_INVOCATIONS)])

	var base := _shader(BASE)
	check("plain shader compiles", base.is_valid())
	var sizes := [512 << 20, 1 << 30, (2 << 30) - 16]
	var largest := 0
	for size in sizes:
		var ok := _try_buffer(base, size)
		check("storage buffer of %.2f GiB: created, last uint written and read back" % (size / float(1 << 30)), ok)
		if ok:
			largest = size
	note("largest storage buffer that worked: %.2f GiB" % (largest / float(1 << 30)))

	var ext := _shader(EXT)
	var int64_ok := ext.is_valid()
	check("int64 + subgroup shader compiles", int64_ok)
	if int64_ok:
		var o := _dispatch(ext, 1024, 0)
		note("int64 popcount %d (want 20), shift %x (want f0f0f0f), subgroup size %d, ballot count %d" % [o[1], o[2], o[3], o[4]])
		check("int64 arithmetic gives right answers", o[1] == 20 and o[2] == 0x0F0F0F0F, "%d %x" % [o[1], o[2]])
		check("subgroup size reported (32 or 64 on RDNA3)", o[3] == 32 or o[3] == 64, str(o[3]))
		check("subgroup ballot counts the whole subgroup", o[4] == o[3], "%d of %d" % [o[4], o[3]])
		rd.free_rid(ext)
	rd.free_rid(base)
	rd.free()


func _shader(code: String) -> RID:
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = code
	var spirv := rd.shader_compile_spirv_from_source(src)
	if spirv.compile_error_compute != "":
		note("compile error: " + spirv.compile_error_compute)
		return RID()
	return rd.shader_create_from_spirv(spirv)


func _try_buffer(shader: RID, size: int) -> bool:
	var o := _dispatch(shader, size, size / 4 - 1)
	return o.size() > 0 and o[0] == 0xC0FFEE


func _dispatch(shader: RID, size: int, last: int) -> PackedInt32Array:
	var big := rd.storage_buffer_create(size)
	if not big.is_valid():
		note("storage_buffer_create(%d) failed" % size)
		return PackedInt32Array()
	var out := rd.storage_buffer_create(64)
	var u0 := RDUniform.new()
	u0.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u0.binding = 0
	u0.add_id(big)
	var u1 := RDUniform.new()
	u1.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u1.binding = 1
	u1.add_id(out)
	var set := rd.uniform_set_create([u0, u1], shader, 0)
	var pipe := rd.compute_pipeline_create(shader)
	var push := PackedInt32Array([last, 0, 0, 0]).to_byte_array()
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, pipe)
	rd.compute_list_bind_uniform_set(cl, set, 0)
	rd.compute_list_set_push_constant(cl, push, push.size())
	rd.compute_list_dispatch(cl, 1, 1, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()  # a probe may wait; the game never does
	var data := rd.buffer_get_data(out).to_int32_array()
	rd.free_rid(pipe)
	rd.free_rid(set)
	rd.free_rid(out)
	rd.free_rid(big)
	return data
