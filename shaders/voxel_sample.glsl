#[compute]
#version 450

// PROBES ONLY: the value of given voxels as the march would find them in the GPU pools (sector ->
// brick -> leaf -> voxel, same walk as voxel_rings_march.glsl), so a probe can compare what the GPU
// holds with the generator. VoxelRenderer.request_samples runs it and reads the result back
// asynchronously; the game never calls it (no read-backs in play).

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// {x, y, z, ring}: absolute voxel coordinates at that ring's level.
layout(set = 0, binding = 0, std430) restrict readonly buffer Points { ivec4 points[]; };
// The value, or 0xFFFFFFFF outside the ring's render window.
layout(set = 0, binding = 1, std430) restrict writeonly buffer Values { uint values[]; };

layout(push_constant, std430) uniform Params {
	uint count;
	uint pad0, pad1, pad2;
} pc;

#define SLOTS_PER_RING 4096u

uint sample_voxel(ivec3 c, int L) {
	ivec3 sc = c >> 6;
	if (any(lessThan(sc, rings[L].lo.xyz)) || any(greaterThanEqual(sc, rings[L].hi.xyz))) {
		return 0xFFFFFFFFu;
	}
	uint slot = uint(L) * SLOTS_PER_RING + uint(sc.x & 15) + 16u * (uint(sc.y & 15) + 16u * uint(sc.z & 15));
	uvec4 s = sectors[slot];
	if (s.w == 0u) {
		return 0u;
	}
	if ((s.w & UNIFORM_FLAG) != 0u) {
		return s.w & VALUE_MASK;
	}
	uint bi = child_index(uvec3((c >> 4) & 3));
	if (!mask_bit(s.xy, bi)) {
		return 0u;
	}
	uint r = refs[s.z + popc_below(s.xy, bi)];
	if ((r & UNIFORM_FLAG) != 0u) {
		return r & VALUE_MASK;
	}
	uvec4 b = bricks[2u * r];
	uvec4 f = bricks[2u * r + 1u];
	uint li = child_index(uvec3((c >> 2) & 3));
	if (!mask_bit(b.xy, li)) {
		return 0u;
	}
	if (mask_bit(f.xy, li)) {
		return f.z;
	}
	uint lidx = b.z + popc_below(b.xy & ~f.xy, li);
	uvec2 m = leaf_masks[lidx];
	uint vi = child_index(uvec3(c & 3));
	if (!mask_bit(m, vi)) {
		return 0u;
	}
	return fetch_voxel(b, lidx, m, vi);
}

void main() {
	uint i = gl_GlobalInvocationID.x;
	if (i >= pc.count) {
		return;
	}
	ivec4 p = points[i];
	values[i] = sample_voxel(p.xyz, p.w);
}
