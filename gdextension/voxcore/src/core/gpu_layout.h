// Engine-agnostic. NO Godot headers here.
//
// THE GPU BUFFER LAYOUT of the voxel world, in one place. shaders/voxel_layout.glsl mirrors this
// file; change both together (CLAUDE.md, "Where code goes").
//
// The world is a sparse 64-tree (SystemDesign.md 2.1): top grid of sectors (64^3 voxels, 3.2 m) ->
// bricks (16^3, 0.8 m) -> leaves (4^3, 0.2 m) -> 5 cm voxels. Every level has a 4^3 fan-out and a
// 64-bit child mask; children are packed by popcount: child i of a node with mask m sits at
// base + popcount(m & ((1 << i) - 1)). Masks (what rays read) are kept apart from payload (what a
// hit reads once).
//
// Child index inside a 4^3 node: i = x | (y << 2) | (z << 4), with x, y, z in 0..3 (Y up).
//
// A VALUE is 24 bits: RGB565 colour in bits 0..15, material id in bits 16..23. Material 0 is air, so
// value 0 is air and every solid value is non-zero.
//
// UNIFORM: a node that is entirely one value is stored as that value with UNIFORM_FLAG (bit 31) set,
// in place of a pointer, and has no children and no payload.
//
// Buffers (all std430, little-endian, 64-bit masks as uvec2 {lo, hi}):
//
//   0 sectors    uvec4 per TOP-GRID SLOT {brick_mask.lo, brick_mask.hi, refs_base, state}
//                state 0: empty (air). state UNIFORM_FLAG|value: the whole sector is that value.
//                state SECTOR_HAS_BRICKS: brick_mask says which of the 64 bricks are non-empty; their
//                refs are at refs[refs_base + popcount(...)]. Slot index = x + nx * (y + ny * z) of
//                the sector coordinate (top_slot()).
//   1 refs       uint per non-empty brick of a sector: UNIFORM_FLAG|value, or a brick slot.
//   2 bricks     2 x uvec4 per BRICK SLOT (32 bytes):
//                  [2s]   {leaf_mask.lo, leaf_mask.hi, leaf_base, data_base}
//                  [2s+1] {fill_mask.lo, fill_mask.hi, fill_value, 0}
//                leaf_mask: which of the 64 leaves are non-empty. fill_mask (a subset): the leaves
//                that are full of the brick's FILL VALUE (its most common full-leaf value); they
//                have no leaf entry at all - a ray hits them at leaf level. The other non-empty
//                leaves have entries at leaf_base + popcount((leaf_mask & ~fill_mask) below i).
//                data_base indexes payload (in uints) and has DIRECT_FLAG (bit 31) set for a brick
//                in direct (overflow) mode.
//   3 leaf_masks uvec2 per stored leaf: the 64-bit occupancy of its 4^3 voxels.
//   4 leaf_data  uint per stored leaf: UNIFORM_FLAG|value (a full leaf of one value other than the
//                fill value), or the byte offset of the leaf's voxels from the start of the brick's
//                data block.
//   5 payload    the brick data blocks, packed in uints. A block at data_base (in uints) is
//                  uint  palette_count
//                  uint  palette[palette_count]   (values)
//                  bytes voxels                    (one palette index per solid voxel of each
//                                                   non-uniform leaf, popcount order; or 3 bytes per
//                                                   voxel - RGB565 lo, hi, material - when DIRECT)
//                A leaf's first voxel is at byte (data_base * 4 + leaf_data).
//   6 heights    uint per column cell of a 4-level max-height pyramid (the column height skip,
//                MarchExperiments.md bit 1): level L cells are (16 << 2L) voxels wide in x and z
//                (16, 64, 256, 1024). Level 0 is (nx*4) x (nz*4) cells, each level is the previous
//                divided by 4, rounded up; levels are stored one after another, row-major (x fastest).
//                A cell holds the height (voxels, exclusive) above which its column is empty, exact to
//                the voxel (the top occupied row of the column's highest brick). Stored as int32:
//                absolute voxel height at that world's level (rings: a ring's own voxel units).
//   7 rings      per LOD ring, {ivec4 window_lo, ivec4 window_hi}: the absolute sector coordinates the
//                march may use, [lo, hi) (w of lo: the ring's level). Rings are cubes of 16^3 sectors in
//                toroidal slots: sector c of ring r lives in slot r*4096 + (c.x&15) + 16*((c.y&15) +
//                16*(c.z&15)); its heights at r * heights_layout(16,16).total. heights_layout() gives the sizes and offsets. Voxel v of a leaf with
//                occupancy m is at byte offset popcount(m & ((1 << v) - 1)) (x3 when DIRECT).
#pragma once

#include <cstdint>

namespace vox {

constexpr float VOXEL_SIZE_M = 0.05f;  // one constant, so it can change later (SystemDesign.md 0)

constexpr int LEAF_VOX = 4;      // voxels per leaf edge
constexpr int BRICK_VOX = 16;    // voxels per brick edge
constexpr int SECTOR_VOX = 64;   // voxels per sector edge

constexpr uint32_t UNIFORM_FLAG = 0x80000000u;
constexpr uint32_t DIRECT_FLAG = 0x80000000u;
constexpr uint32_t SECTOR_HAS_BRICKS = 1u;
constexpr uint32_t VALUE_MASK = 0x00FFFFFFu;

enum GpuBuffer : uint8_t {
	BUF_SECTORS = 0,
	BUF_REFS = 1,
	BUF_BRICKS = 2,
	BUF_LEAF_MASKS = 3,
	BUF_LEAF_DATA = 4,
	BUF_PAYLOAD = 5,
	BUF_HEIGHTS = 6,
	BUF_RINGS = 7,
	BUF_COUNT = 8,
};

// Bytes per element of each buffer.
constexpr uint32_t GPU_ELEM_BYTES[BUF_COUNT] = { 16, 4, 32, 8, 4, 4, 4, 32 };

constexpr int HEIGHT_LEVELS = 4;
struct HeightsLayout {
	int w[HEIGHT_LEVELS], h[HEIGHT_LEVELS];  // cells per level in x and z
	uint32_t off[HEIGHT_LEVELS];
	uint32_t total;
};
// Sizes and offsets of the heights pyramid for a world of nx x nz sectors (shader: same math).
inline HeightsLayout heights_layout(int nx, int nz) {
	HeightsLayout l{};
	int w = nx * 4, h = nz * 4;
	uint32_t off = 0;
	for (int i = 0; i < HEIGHT_LEVELS; ++i) {
		l.w[i] = w;
		l.h[i] = h;
		l.off[i] = off;
		off += uint32_t(w) * uint32_t(h);
		w = (w + 3) / 4;
		h = (h + 3) / 4;
	}
	l.total = off;
	return l;
}

using Value = uint32_t;

constexpr Value make_value(uint32_t rgb565, uint32_t material) {
	return (rgb565 & 0xFFFFu) | ((material & 0xFFu) << 16);
}
constexpr uint32_t value_material(Value v) { return (v >> 16) & 0xFFu; }
constexpr uint32_t value_rgb565(Value v) { return v & 0xFFFFu; }

constexpr uint32_t rgb565(uint32_t r8, uint32_t g8, uint32_t b8) {
	return ((r8 >> 3) << 11) | ((g8 >> 2) << 5) | (b8 >> 3);
}

constexpr int child_index(int x, int y, int z) { return x | (y << 2) | (z << 4); }

} // namespace vox
