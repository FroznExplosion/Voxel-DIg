#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require

// Dense bricks from the GPU generator (Docs/GpuGenPlan.md step 2): one workgroup per brick writes its
// 16^3 values (dense index x + 16 * (y + 16 * z), as core/world.h) exactly as TerrainGen's
// classify_brick + fill_brick would. gpu_gen_probe compares them with the CPU, voxel for voxel.

layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

#include "terrain_gen.glslinc"

// Per brick: {bx, by, bz, level} in that level's brick coordinates.
layout(set = 0, binding = 0, std430) restrict readonly buffer Bricks { ivec4 bricks[]; };
layout(set = 0, binding = 1, std430) restrict writeonly buffer Dense { uint dense[]; };

layout(push_constant, std430) uniform Push {
	uint seed;
	uint count;
	uint pad0, pad1;
	vec4 chart;  // the planet (TG_PLANET): the chart, a rotation quaternion (core/planet.h)
} pc;

shared int hs[18 * 18];
shared int s_hmin, s_hmax;
shared int s_caves[TG_CAVE_INTS];
#define CAVE_PUT(i, v) s_caves[i] = (v)
#define CAVE_HEIGHT(x, z) hs[((z) + 1) * 18 + (x) + 1]
#define CAVE_WORD(i) s_caves[i]
#include "caves_make.glslinc"
#include "caves_read.glslinc"

void main() {
#ifdef TG_PLANET
	tg_set_chart(pc.chart);
#endif
	const uint bi = gl_WorkGroupID.x;
	if (bi >= pc.count) {
		return;
	}
	const ivec4 b = bricks[bi];
	const int level = b.w;
	const uint t = gl_LocalInvocationIndex;
	if (t == 0u) {
		s_hmin = 0x7FFFFFFF;
		s_hmax = -0x7FFFFFFF - 1;
	}
	barrier();
	// The brick column's 18 x 18 heights (16 x 16 and a border of one, for slopes).
	for (uint i = t; i < 18u * 18u; i += 256u) {
		const int x = int(i % 18u) - 1, z = int(i / 18u) - 1;
		const int h = tg_column_height(pc.seed, level, b.x * 16 + x, b.z * 16 + z);
		hs[i] = h;
		if (x >= 0 && x < 16 && z >= 0 && z < 16) {
			atomicMin(s_hmin, h);
			atomicMax(s_hmax, h);
		}
	}
	barrier();
	make_caves(pc.seed, level, b.x, b.z, s_hmin, s_hmax);
	barrier();
	uint u;
	const uint cf = cr_flag(level, b.y, s_hmin, s_hmax) | tg_ore_flag(pc.seed, level, b.x, b.y, b.z, s_hmin, s_hmax);
	const uint kind = tg_classify_flags(pc.seed, level, b.x, b.y, b.z, s_hmin, s_hmax, cf, u);
	for (uint v = t; v < 4096u; v += 256u) {
		uint value = 0u;
		if (kind == 1u) {
			value = u;
		} else if (kind == 2u) {
			const int x = int(v & 15u), y = int((v >> 4u) & 15u), z = int(v >> 8u);
			const int h = hs[(z + 1) * 18 + (x + 1)];
			const int slope = max(max(abs(hs[(z + 1) * 18 + (x + 2)] - h), abs(hs[(z + 1) * 18 + x] - h)),
					max(abs(hs[(z + 2) * 18 + (x + 1)] - h), abs(hs[z * 18 + (x + 1)] - h)));
			value = tg_fill_voxel(pc.seed, level, b.x, b.y, b.z, x, y, z, h, slope, cf);
			if ((cf & 1u) != 0u && value != 0u && cr_cave(level, x, z, (b.y * 16 + y) * (1 << level) + ((1 << level) >> 1), h)) {
				value = 0u;
			}
		}
		dense[bi * 4096u + v] = value;
	}
}
