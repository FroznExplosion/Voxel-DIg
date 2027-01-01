#[compute]
#version 450
#extension GL_ARB_gpu_shader_int64 : require

// The small passes of GPU terrain generation (Docs/GpuGenPlan.md step 3), one per `pc.mode`:
//   0 HEIGHTS  one workgroup per (column job, brick column): its 18 x 18 heights, hmin and hmax and its caves into
//              the column-heights cache (skipped when the cache already holds this column: vertical
//              moves), and its cell of the ring's height pyramid (level 0).
//   1 FREE     one thread per sector job: push the slot's old pages back, empty the slot.
//   2 SETTLE   one thread: fold each stack's pops into its count.
//   3 PYRAMID  one workgroup per ring in ring_mask: pyramid levels 1-3 from level 0.
// gen_sectors.glsl runs between FREE and SETTLE. The renderer orders the dispatches.

layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

#include "gen_common.glslinc"

shared int s_hmin, s_hmax;
shared int s_lv1[256];
shared int s_lv2[16];

#if TG_CAVE_MAX_LEVEL > 0
uint g_base;
#define CAVE_PUT(i, v) gen_scratch[g_base + GEN_SCRATCH_CAVES + uint(i)] = (v)
#define CAVE_HEIGHT(x, z) gen_scratch[g_base + uint(((z) + 1) * 18 + (x) + 1)]
#include "caves_make.glslinc"
#endif

void heights_pass() {
	const uint w = gl_WorkGroupID.x;
	const uint cj = w >> 4u, bc = w & 15u;
	if (cj >= pc.n_col) {
		return;
	}
	const ivec4 job = gen_jobs[cj];  // {sx, sz, ring, storage_y_lo}
	const int level = job.z;
	const int bx = job.x * 4 + int(bc & 3u), bz = job.y * 4 + int(bc >> 2u);
	const uint t = gl_LocalInvocationIndex;
	const uint base = column_scratch(job, bc);
	// Every thread reads the tag before the first barrier; only thread 0 writes it, after the second.
	const bool cached = gen_scratch[base + 326u] == job.x + GEN_SCRATCH_TAG && gen_scratch[base + 327u] == job.y + GEN_SCRATCH_TAG;
	if (t == 0u) {
		s_hmin = 0x7FFFFFFF;
		s_hmax = -0x7FFFFFFF - 1;
	}
	barrier();
	if (!cached) {
		for (uint i = t; i < 18u * 18u; i += 256u) {
			const int x = int(i % 18u) - 1, z = int(i / 18u) - 1;
			const int h = tg_column_height(pc.seed, level, bx * 16 + x, bz * 16 + z);
			gen_scratch[base + i] = h;
			if (x >= 0 && x < 16 && z >= 0 && z < 16) {
				atomicMin(s_hmin, h);
				atomicMax(s_hmax, h);
			}
		}
	}
	memoryBarrierBuffer();
	barrier();
#if TG_CAVE_MAX_LEVEL > 0
	if (!cached) {
		g_base = base;
		make_caves(pc.seed, level, bx, bz, s_hmin, s_hmax);
	}
#endif
	if (t == 0u) {
		if (cached) {
			s_hmax = gen_scratch[base + 325u];
		} else {
			gen_scratch[base + 324u] = s_hmin;
			gen_scratch[base + 325u] = s_hmax;
			gen_scratch[base + 326u] = job.x + GEN_SCRATCH_TAG;
			gen_scratch[base + 327u] = job.y + GEN_SCRATCH_TAG;
		}
		// Level-0 pyramid cell (gpu_layout.h buffer 6): the top of the column's occupied voxels
		// (exclusive, ring-level voxels) inside the ring's storage, as GpuPacker::update_heights. A
		// voxel row y is solid where y * s + threshold <= h, so the top is (hmax - threshold) / s + 1.
		const int s = 1 << level;
		const int top = tg_fdiv(s_hmax - tg_solid_threshold(s), s) + 1;
		const int lo = job.w * 64, hi = (job.w + 16) * 64;
		int top_e = top;
		if (pc.op_lists != 0u) {
			// Placed voxels (fill ops over this column) may stand above the generated ground.
			const uint nf = gen_oplist[0];
			for (uint k = 0u; k < nf; k++) {
				ivec3 ol, oh;
				eop_fill_bounds_at(gen_oplist[1u + k], level, ol, oh);
				if (ol.x < oh.x && ol.x < bx * 16 + 16 && oh.x > bx * 16 && ol.z < bz * 16 + 16 && oh.z > bz * 16) {
					top_e = max(top_e, oh.y);
				}
			}
		}
		const int cell = top_e <= lo ? (-0x7FFFFFFF - 1) : min(top_e, hi);
		heights[uint(level) * HEIGHTS_PER_RING + uint(bx & 63) + 64u * uint(bz & 63)] = uint(cell);
	}
}

void free_pass() {
	const uint i = gl_GlobalInvocationID.x;
	if (i >= pc.n_sec) {
		return;
	}
	const uint slot = uint(gen_jobs[pc.n_col + i].z);
	const uint l = slot_list(slot);
	const uint bp = gen_state[l];
	if (bp != 0u) {
		push_page(H_BRICK_COUNT, brick_stack(), bp - 1u);
	}
	const uint nl = gen_state[l + 1u], np = gen_state[l + 2u];
	for (uint k = 0u; k < nl; k++) {
		push_page(H_LEAF_COUNT, leaf_stack(), gen_state[l + 4u + k]);
	}
	for (uint k = 0u; k < np; k++) {
		push_page(H_PAY_COUNT, payload_stack(), gen_state[l + 4u + GEN_MAX_LEAF_PAGES + k]);
	}
	gen_state[l] = 0u;
	gen_state[l + 1u] = 0u;
	gen_state[l + 2u] = 0u;
	sectors[slot] = uvec4(0u);
}

void settle_pass() {
	if (gl_GlobalInvocationID.x != 0u) {
		return;
	}
	for (uint k = 0u; k < 6u; k += 2u) {
		const uint c = gen_state[k], p = gen_state[k + 1u];
		gen_state[k] = c - min(p, c);
		gen_state[k + 1u] = 0u;
	}
}

void pyramid_pass() {
	const uint r = gl_WorkGroupID.x;
	if (r >= 32u || (pc.ring_mask & (1u << r)) == 0u) {
		return;
	}
	const uint base = r * HEIGHTS_PER_RING;
	const uint t = gl_LocalInvocationIndex;
	{
		const uint cx = t & 15u, cz = t >> 4u;
		int m = -0x7FFFFFFF - 1;
		for (uint dz = 0u; dz < 4u; dz++) {
			for (uint dx = 0u; dx < 4u; dx++) {
				m = max(m, int(heights[base + cx * 4u + dx + 64u * (cz * 4u + dz)]));
			}
		}
		heights[base + 4096u + t] = uint(m);
		s_lv1[t] = m;
	}
	barrier();
	if (t < 16u) {
		const uint cx = t & 3u, cz = t >> 2u;
		int m = -0x7FFFFFFF - 1;
		for (uint dz = 0u; dz < 4u; dz++) {
			for (uint dx = 0u; dx < 4u; dx++) {
				m = max(m, s_lv1[cx * 4u + dx + 16u * (cz * 4u + dz)]);
			}
		}
		heights[base + 4352u + t] = uint(m);
		s_lv2[t] = m;
	}
	barrier();
	if (t == 0u) {
		int m = -0x7FFFFFFF - 1;
		for (uint k = 0u; k < 16u; k++) {
			m = max(m, s_lv2[k]);
		}
		heights[base + 4368u] = uint(m);
	}
}

void main() {
#ifdef TG_PLANET
	tg_set_chart(pc.chart);
#endif
	switch (pc.mode) {
		case 0u: heights_pass(); break;
		case 1u: free_pass(); break;
		case 2u: settle_pass(); break;
		default: pyramid_pass(); break;
	}
}
