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
//
// Water (Docs/WaterPlan.md steps 2 and 4; core/water; mirrored in shaders/voxel_water.glsl), two
// buffers of the water pass, apart from the world's:
//   water tiles  a table of WATER_TABLE_EDGE^2 uvec4 {tx, tz, flags, column_vox}: the water tile (a
//                sector footprint, 64 x 64 level-0 voxels) held in entry (tx & 63) + 64 * (tz & 63): a
//                64 x 64 window of tiles around the camera (205 m: the simulation region). flags bit 0:
//                it has water; bits 8-19: its slot in the column pool; 20-31: when it was sent, on the water
//                pass's clock (1/64 s, going round each minute).  An entry whose tx, tz is not the
//                tile asked for is no water there.
//   water cols   WATER_POOL_UINTS uints (8 MB) in slots of water_slot_uints(column_vox) = n * n * 8,
//                water_pool_slots(column_vox) of them (256 at 10 cm, 1024 at 20, 4096 at 40): the wet
//                tiles' columns (n = 64 / column_vox per edge), column (lx, lz) at (lz * n + lx) * 2
//                in its slot, its two spans lowest
//                first, each packed as water_pack_span (core/water.h): bits 0-19 bottom (signed,
//                level-0 voxels), 20-29 depth (voxels, at most 1023), 30-31 kind (1 finite, 2 source,
//                3 flowing); 0 = none. Then, at n * n * 2 + lz * n + lx, the column's motion word
//                (WaterPlan section 11, water_pack_motion): bits 0-3 water falls in over the edge
//                toward +x, -x, +z, -z (a sea column: the edges with no sea past them, where its side is drawn); 4-11 the fall's height over the landing span's top (voxels);
//                12-13 the falling sheet's thickness (1-4 quarters of a column); 14 the landing span
//                (0 or 1); 16-19 foam (0-15); 20-25 and 26-31 the top span's surface velocity in x
//                and z (signed, 0.25 m/s). Then, at
//                n * n * 3 + lz * n + lx, its bank word (core/water_bank.cpp, water_pack_bank): voxels
//                beside water drawn wet, over any water of its own: bits 0-15 its cells, (x, z) at
//                z * e + x, e = min(column_vox, 4) along an edge; 16-25 its top over the tile's bank
//                base; 26-31 its depth. The tile's column_vox word holds the base in bits 8-31 (signed)
//                and flags bit 1 says the banks at the sea's level are sea. Then two ease words (WaterPlan
//                section 25): the drawn surface is a little under the packed top, and moves from where it
//                was a tick ago to where it is now over WATER_EASE_S from the tile's time. In 1/16 voxel
//                under the top, from and to, a byte each: at n * n * 4 + lz * n + lx the first span's
//                (bits 0-7, 8-15) and the second's (16-23, 24-31), at n * n * 5 + lz * n + lx the bank's (0-15).
//                There bits 16 and 17: the first, the second span is a film lying on the floor's voxels one by
//                one. They are (n * n * 6 + and n * n * 7 + lz * n + lx, 20 cm columns only), cell z * 4 + x in 4
//                bits: how far under the span's bottom its floor is; 15: no water on it. It is as thick there as the span. The nearest wet tiles get slots; past the pool's slots the
//                rest are not drawn.
//                After the table, two more uvec4: the box of every drawn span (level-0 voxels: lo.xyz,
//                then hi.xyz, as ints; lo > hi: none), so rays that miss it skip the walk.
//
// Far water (Docs/WaterPlan.md section 13; core/water pack_far; mirrored in shaders/voxel_water.glsl), a
// third buffer of the water pass, WATER_FAR_UINTS uints:
//   far table   WATER_FAR_TABLE entries of 2 uints {key, slot + 1} at (tx & 255) + 256 * (tz & 255): a
//               window of 256 x 256 tiles (819 m) around the camera; key = (tx & 0xFFFF) | (tz << 16)
//               (a key of another tile, or slot + 1 = 0: no far water there). Only wet tiles the near
//               table does not draw are here.
//   far box     at WATER_FAR_BOX, 8 uints: lo.xyz, 0, hi.xyz, 0 (ints, level-0 voxels; lo > hi: none).
//   far pool    at WATER_FAR_POOL, WATER_FAR_SLOTS slots of 64 uints: a tile's 8 x 8 cells of 8 voxels
//               (40 cm), cell (lx, lz) at lz * 8 + lx, each packed as water_pack_span: from the lowest
//               bottom to the highest top of the top spans of the columns over it (the sea left out: its
//               plane draws it); 0 = no water.
#pragma once

#include <cstdint>

namespace vox {

constexpr uint32_t WATER_TABLE_EDGE = 64;
constexpr uint32_t WATER_TABLE = WATER_TABLE_EDGE * WATER_TABLE_EDGE;
// Splashes (WaterPlan section 16): after the table and the box, WATER_SPLASHES of 2 uvec4: {x, y, z
// (ints, level-0 voxels: the water's surface where it landed), strength (float bits; 0: none)},
// {start time (float bits, seconds on the water pass's clock), radius (float bits, level-0 voxels), 0, 0}.
// Then the sea's waves (WaterPlan section 18): one uvec4 {amplitude (float bits, metres), 0, 0, 0}.
constexpr uint32_t WATER_SPLASHES = 8;
constexpr uint32_t WATER_SPLASH_BASE = WATER_TABLE + 2;
constexpr uint32_t WATER_WAVES = WATER_SPLASH_BASE + WATER_SPLASHES * 2;
constexpr uint32_t WATER_EXTRA_UINTS = WATER_SPLASHES * 8 + 4;  // the splashes and the waves, uploaded together
constexpr uint32_t WATER_TABLE_UVEC4 = WATER_WAVES + 1;  // the table, the water's box, the splashes, the waves
constexpr uint32_t WATER_POOL_UINTS = 256u * 32u * 32u * 8u;  // 256 tiles of 10 cm columns (the finest)
// A tile's columns x (2 spans + the motion word + the bank word + 2 ease words + 2 of a film's cells); a flood down a valley at 20 cm is about 450 tiles.
constexpr uint32_t water_slot_uints(int column_vox) {
	const uint32_t n = 64u / uint32_t(column_vox);
	return n * n * 8u;
}
constexpr uint32_t water_pool_slots(int column_vox) {
	return WATER_POOL_UINTS / water_slot_uints(column_vox);
}

constexpr uint32_t WATER_FAR_EDGE = 256;
constexpr uint32_t WATER_FAR_TABLE = WATER_FAR_EDGE * WATER_FAR_EDGE;
constexpr uint32_t WATER_FAR_CELL_VOX = 8;   // a cell is 8 x 8 level-0 voxels (40 cm)
constexpr uint32_t WATER_FAR_CELLS = 64u / WATER_FAR_CELL_VOX;  // per tile edge
constexpr uint32_t WATER_FAR_SLOT_UINTS = WATER_FAR_CELLS * WATER_FAR_CELLS;
constexpr uint32_t WATER_FAR_SLOTS = 2048;
constexpr uint32_t WATER_FAR_BOX = WATER_FAR_TABLE * 2u;
constexpr uint32_t WATER_FAR_POOL = WATER_FAR_BOX + 8u;
// Distant water (WaterPlan section 19), after the far pool in the same buffer: wet tiles past the far
// table (or past its slots) in entries of 8 x 8 tiles (25.6 m), a cell a tile (one span: its water's
// lowest bottom to its highest top), in a 256 x 256 entry table {key (entry x & 0xFFFF | z << 16),
// slot + 1} (a window of 6.5 km: out to ~3.3 km, the last ring), its box, and a pool of 1,024 slots.
constexpr uint32_t WATER_DIST_EDGE = 256;
constexpr uint32_t WATER_DIST_TABLE = WATER_DIST_EDGE * WATER_DIST_EDGE;
constexpr uint32_t WATER_DIST_TILES = 8;  // tiles along an entry's edge (a cell is a tile)
constexpr uint32_t WATER_DIST_SLOT_UINTS = WATER_DIST_TILES * WATER_DIST_TILES;
constexpr uint32_t WATER_DIST_SLOTS = 1024;
constexpr uint32_t WATER_DIST_BASE = WATER_FAR_POOL + WATER_FAR_SLOTS * WATER_FAR_SLOT_UINTS;
constexpr uint32_t WATER_DIST_BOX = WATER_DIST_BASE + WATER_DIST_TABLE * 2u;
constexpr uint32_t WATER_DIST_POOL = WATER_DIST_BOX + 8u;
constexpr uint32_t WATER_FAR_UINTS = WATER_DIST_POOL + WATER_DIST_SLOTS * WATER_DIST_SLOT_UINTS;  // ~1.8 MB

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
	BUF_COUNT = 8,  // the buffers the march reads
	// GPU terrain generation (Docs/GpuGenPlan.md; shaders/gen_common.glslinc). Not read by the march.
	BUF_GEN_STATE = 8,    // uint: counters, the three page stacks, the per-slot page lists
	BUF_GEN_JOBS = 9,     // ivec4: one chunk's column jobs then sector jobs (rewritten per chunk)
	BUF_GEN_SCRATCH = 10, // int: the column-heights cache of the GPU rings
	BUF_GEN_OPS = 11,     // ivec4 x 2 per edit op: the edit log, appended in order (EditPlan step 2)
	BUF_GEN_OPLIST = 12,  // uint: one chunk's op index lists (rewritten per chunk)
	BUF_GEN_RECS = 13,    // uint: one chunk's per-brick records (shaders/gen_bricks.glsl)
	BUF_GEN_DELTAS = 14,  // uint: Delta ops' data (loose pieces, the log's compacted head)
	BUF_ALL = 15,
};

// Bytes per element of each buffer.
constexpr uint32_t GPU_ELEM_BYTES[BUF_ALL] = { 16, 4, 32, 8, 4, 4, 4, 32, 4, 16, 4, 16, 4, 4, 4 };

// GPU TERRAIN GENERATION (Docs/GpuGenPlan.md step 3). Rings >= first_ring are generated by compute
// passes (shaders/gen_*.glsl) into the HIGH part of each pool; the CPU packer allocates ring 0 from
// the low part. The march cannot tell who wrote a sector.
//
// Pages, popped from GPU stacks by the sector that uses them (one workgroup per sector):
//   brick page   GEN_BRICK_PAGE brick slots at bricks_base + page * 64 (a sector with mixed bricks
//                takes one). A sector's refs have fixed room: refs_base + (slot - slot_base) * 64
//                (most sectors under ground are lists of uniform bricks of several rock bands).
//   leaf page    GEN_LEAF_PAGE leaf masks + leaf data entries at leaves_base + page * 256.
//   payload page GEN_PAYLOAD_PAGE uints at payload_base + page * 2048.
// A brick's leaves and its data block never cross a page. A sector that cannot get a page draws
// the bricks it could not store magenta (OVERFLOW_VALUE) and counts them.
//
// BUF_GEN_STATE, in uints:
//   [0, 16)  header: brick stack count, brick pops, leaf count, leaf pops, payload count, payload
//            pops, overflow bricks, overflow sectors, bricks generated, sectors generated (totals).
//            A pass only pops or only pushes; the settle pass folds the pops into the counts.
//   then     brick stack[brick_pages], leaf stack[leaf_pages], payload stack[payload_pages]
//   then     per GPU sector slot (global slot - slot_base) GEN_SLOT_LIST uints:
//            {brick page + 1 (0: none), leaf page count, payload page count, 0,
//             leaf pages[GEN_MAX_LEAF_PAGES], payload pages[GEN_MAX_PAYLOAD_PAGES]}
// BUF_GEN_JOBS (ivec4): column jobs {sx, sz, ring, storage_y_lo} then sector jobs
//            {column job index, sy, global slot, 0}. BUF_GEN_SCRATCH (int): the column-heights cache,
//            per GPU ring, per sector-column slot (sx & 15) + 16 (sz & 15), per brick column (16)
//            GEN_SCRATCH_COLUMN ints: 18 x 18 heights, hmin, hmax (inner 16 x 16), then the column
//            it holds as sx + GEN_SCRATCH_TAG, sz + GEN_SCRATCH_TAG (zero: none), then its caves (gen_common.glslinc). Vertical ring
//            moves find their columns there and skip the heights (as the CPU's ColumnHeights cache).
constexpr uint32_t GEN_BRICK_PAGE = 64;
constexpr uint32_t GEN_LEAF_PAGE = 256;
constexpr uint32_t GEN_PAYLOAD_PAGE = 2048;
constexpr uint32_t GEN_SLOT_LIST = 64;
constexpr uint32_t GEN_MAX_LEAF_PAGES = 16;
constexpr uint32_t GEN_MAX_PAYLOAD_PAGES = 44;
constexpr uint32_t GEN_HEADER = 16;
constexpr uint32_t GEN_SCRATCH_COLUMN = 470;
constexpr int32_t GEN_SCRATCH_TAG = 0x10000000;
constexpr uint32_t GEN_MAX_SECTORS = 256;
// Edit ops on the GPU (Docs/EditPlan.md step 2). BUF_GEN_OPS: op i at ivec4 2i, 2i+1:
//   {shape | mode << 8, value, a.x, a.y}, {a.z, sphere ? r : b.x, b.y, b.z}.
// BUF_GEN_OPLIST (uint), per chunk: [n, n op indices] (the chunk's fill ops, for the heights pass),
// then per sector with ops [n, n indices in log order]; a sector job's w is its list's offset + 1
// (0: no ops).
constexpr uint32_t GEN_MAX_OPS = 65536;
constexpr uint32_t GEN_OPLIST_MAX = 1u << 16;  // sector jobs per chunk (column jobs too)
// BUF_GEN_RECS (uint), per chunk: GEN_REC_UINTS per (sector job j, brick b) at (j * 64 + b) * 8:
//   {kind (0 uniform, 1 sparse, 2 dense, 3 not stored), value, leaves, palette size, payload words,
//    leaf base, payload base, brick slot}. The measure pass writes [0, 5), the alloc pass [5, 8).
constexpr uint32_t GEN_REC_UINTS = 8;
// BUF_GEN_DELTAS (uint): GEN_MAX_OPS heads, op i's at [i]: 1 + where its data starts in what follows (0: none; a
// Delta op without data changes nothing), then the data, edit_ops.h EditDelta's `gpu` uints as they are:
//   first loose pieces' (cut out, written back), one after another as they join the log. Those past
//   GEN_PIECE_UINTS are not sent (the CPU stops making them before);
constexpr uint32_t GEN_PIECE_UINTS = 1u << 22;  // 16 MB
//   then two halves of GEN_DELTA_UINTS each for the log's compacted head (B4). A new one is uploaded into the
//   half not in use, then the ops switch to it. Its op's head is 1 + GEN_PIECE_UINTS + half * GEN_DELTA_UINTS.
constexpr uint32_t GEN_DELTA_UINTS = 1u << 23;  // 32 MB a half
// The objects pass's pool of loose pieces' grids (core/body_grid.h, gpu_uints each). A big piece and the fragments it will break
// into are in it together (Docs/BreakPlan.md): a painted 45 m tower takes 11 MB, and as much again.
constexpr uint32_t OBJECT_POOL_UINTS = 12u << 20;  // 48 MB

struct GenLayout {
	uint32_t first_ring = 0;   // 0: no GPU generation
	uint32_t slot_base = 0, slots = 0;  // global sector slots generated on the GPU
	uint32_t brick_pages = 0, leaf_pages = 0, payload_pages = 0;
	uint32_t refs_base = 0, bricks_base = 0, leaves_base = 0, payload_base = 0;  // pool elements
	uint32_t state_uints() const { return GEN_HEADER + brick_pages + leaf_pages + payload_pages + slots * GEN_SLOT_LIST; }
	uint32_t brick_stack() const { return GEN_HEADER; }
	uint32_t leaf_stack() const { return GEN_HEADER + brick_pages; }
	uint32_t payload_stack() const { return GEN_HEADER + brick_pages + leaf_pages; }
	uint32_t slot_lists() const { return GEN_HEADER + brick_pages + leaf_pages + payload_pages; }
};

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
