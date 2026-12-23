#[compute]
#version 450

// The ambient pass (Docs/Handoff-Lighting.md): takes away the part of the ambient light that something hides
// from the voxels. It runs after the marches and the objects pass and before the sun pass, the water and the
// planet pass, so that sunlight, refraction, fog on water and haze go over what it leaves.
//
// While it runs the sun's part is apart (FLAG_SUN_SPLIT; img_sun_) whatever the shadows are, and the colour image
// holds the ambient part and, in the flat world, the fog over it (the planet's haze comes later). That fog is
// worked out here again, from the depth, and what is left of the colour is the ambient part. So the marches store
// nothing for it (one more number carried through the flat one took it 1% longer), and light that nothing hides is
// not touched: a share of 1 gives the picture back to the bit. With the sun's shadows off this pass also adds the
// sun's part.
//
// CORNERS (pc.corner_dark > 0): voxels around the face that was hit darken its corners. Each corner of a face is
// shared by the four cells in front of the face's plane; the more of them are solid the darker it is, evenly in
// between. A face alone in the open is not touched, so this gives edges and contacts, not dark caves. It fades
// out before voxels are a pixel wide. A loose piece's faces look at the piece's own voxels.
//
// PLANET: the rings are curved (planet_ray.glslinc); the normal image's alpha holds the face's axis and side.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#ifdef PLANET
#include "planet.glslinc"
#endif

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(rgba16f, set = 0, binding = 2) uniform restrict readonly image2D in_sun;
layout(r32f, set = 0, binding = 3) uniform restrict readonly image2D in_depth;

layout(rgba8, set = 0, binding = 4) uniform restrict readonly image2D in_normal;

struct Object {  // as voxel_objects.glsl
	vec4 rot[3];
	vec4 prev_rot[3];
	uvec4 dims;
	uvec4 offs;
	vec4 inv[3];
	vec4 up;
};
layout(set = 0, binding = 5, std430) restrict readonly buffer Objects { Object objects[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Pool { uint pool[]; };

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// VoxelRenderer::run_ambient, AmbientPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 sun_dir;    // towards the sun; w = the share of the ambient light that is left (tests: VoxelRenderer.ambient_share)
	vec4 sun_color;  // w = how much darker the darkest corner is (0: no corner shade)
	vec4 chart;      // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;
	uint flags;      // FLAG_*
	uint objects;    // loose pieces in objects[]
} pc;

#define FLAG_ADD_SUN 1u  // add the sun's part (its shadows are off)
#define FLAG_FOGGED 2u   // the flat world, whose march puts Godot's fog over the colour
#define FLAG_VIEW 4u     // the debug view "Ambient": the share itself, grey

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
#include "object_grid.glslinc"
#ifdef PLANET
#include "planet_walk.glslinc"
#else
#include "rings_walk.glslinc"
#endif
#include "ring_cells.glslinc"

// Corner shade fades out between these widths of a 5 cm voxel on the screen, in pixels.
#define CORNER_NONE_PX 1.5
#define CORNER_FULL_PX 4.0

// What the fog adds to the colour of a point `rel` metres from the camera: voxel_rings_march.glsl's fog.
vec3 fog_part(vec3 rel) {
	float dist = length(rel);
	float fog = 1.0 - exp(min(0.0, -dist * scene.data.fog_density));
	if (abs(scene.data.fog_height_density) >= 0.0001) {
		float y = scene_mat3x4(scene.data.inv_view_matrix)[3].y + rel.y;
		fog = max(fog, 1.0 - exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
	}
	vec3 c = scene.data.fog_light_color;
	if (scene.data.fog_sun_scatter > 0.001) {
		c += pc.sun_color.rgb * pow(max(dot(rel / dist, normalize(pc.sun_dir.xyz)), 0.0), 8.0) * scene.data.fog_sun_scatter;
	}
	return c * fog;
}

// Whether cell c is solid: of the ground at ring level L (piece -1), or of a loose piece.
bool beside(int piece, int L, ivec3 c) {
	if (piece < 0) {
		return ring_solid(L, c);
	}
	const uvec4 dims = objects[piece].dims;
	if (any(lessThan(c, ivec3(0))) || any(greaterThanEqual(c, ivec3(dims.xyz)))) {
		return false;
	}
	const ivec3 shift = ivec3(dims.w & 15u, (dims.w >> 4u) & 15u, (dims.w >> 8u) & 15u);
	const ObjectGrid g = ObjectGrid(ivec3(dims.xyz), shift, objects[piece].offs.x, objects[piece].offs.y);
	const ivec3 nb = (g.dims + g.shift + 15) >> 4;
	const ivec3 v = c + shift, b = v >> 4;
	const uint rec = pool[g.dir + uint(b.x + nb.x * (b.y + nb.y * b.z))];
	return rec != 0u && object_voxel(g, rec, v) != 0u;
}

// How dark the point is, 0 to 1: in front of a face with axis `axis`, in cell `c`, `at` its place in the cell.
// The cell itself is one of a corner's four: where rounding names the cell beside the right one, the corners
// they share are the same.
float corner_dark(int piece, int L, ivec3 c, vec3 at, int axis) {
	const int u = (axis + 1) % 3, v = (axis + 2) % 3;
	uint m = 0u;
	for (int j = 0; j < 3; j++) {
		for (int i = 0; i < 3; i++) {
			ivec3 q = c;
			q[u] += i - 1;
			q[v] += j - 1;
			m |= beside(piece, L, q) ? 1u << uint(i + 3 * j) : 0u;
		}
	}
	if (m == 0u) {
		return 0.0;
	}
	vec4 dark;  // of the corners (0, 0), (1, 0), (0, 1), (1, 1)
	for (uint k = 0u; k < 4u; k++) {
		const uint four = m >> ((k & 1u) + 3u * (k >> 1u));  // bits 0, 1, 3, 4
		const int n = bitCount(four & 0x1Bu);
		// Two solid cells across the corner close it, whatever is between them.
		const bool shut = (four & 0x11u) == 0x11u || (four & 0x0Au) == 0x0Au;
		dark[k] = float(shut ? 3 : min(n, 3)) / 3.0;
	}
	return mix(mix(dark.x, dark.y, at[u]), mix(dark.z, dark.w, at[u]), at[v]);
}

// The loose piece whose face the point `rel` (metres from the camera, normal n) is on; the cell in front of it.
int piece_at(vec3 rel, vec3 n, out ivec3 cell, out vec3 at, out int axis) {
	for (int i = 0; i < int(pc.objects); ++i) {
		const mat3 inv_t = mat3(objects[i].inv[0].xyz, objects[i].inv[1].xyz, objects[i].inv[2].xyz);
		const vec3 o = ((rel - vec3(objects[i].rot[0].w, objects[i].rot[1].w, objects[i].rot[2].w)) * inv_t) / pc.cam_frac.w;
		if (any(lessThan(o, vec3(-0.1))) || any(greaterThan(o, vec3(objects[i].dims.xyz) + 0.1))) {
			continue;
		}
		for (axis = 0; axis < 3; axis++) {
			const float along = dot(normalize(inv_t[axis]), n);
			if (abs(along) < 0.999) {
				continue;
			}
			const float plane = round(o[axis]);
			cell = ivec3(floor(o));
			cell[axis] = int(plane) - (along < 0.0 ? 1 : 0);
			ivec3 behind = cell;
			behind[axis] += along < 0.0 ? 1 : -1;
			if (abs(o[axis] - plane) < 0.05 && beside(i, 0, behind)) {
				at = o - floor(o);
				return i;
			}
		}
	}
	return -1;
}

// The share of the ambient light the corners leave at a point `rel` metres from the camera.
float corner_share(ivec2 px, vec3 rel) {
	const vec4 normal = imageLoad(in_normal, px);
	const vec3 n = normalize(normal.xyz * 2.0 - 1.0);
	const uint code = uint(round(normal.a * 255.0));
#ifdef PLANET
	const int L = code == 255u ? 0 : int(code & 7u);
#else
	const int L = code == 255u ? 0 : int(code);
#endif
	const float dist = length(rel);
	// By a 5 cm voxel's width whatever the ring: a coarser ring's first voxels are twice as wide as the last of the
	// ring before, and by their own width the shade would come back there, in a band.
	const float px_wide = pc.cam_frac.w * abs(scene.data.projection_matrix[1][1]) * 0.5 * float(pc.size.y) / dist;
	const float near = smoothstep(CORNER_NONE_PX, CORNER_FULL_PX, px_wide);
	if (near <= 0.0) {
		return 1.0;
	}
	ivec3 cell;
	vec3 at;
	int axis;
	int piece = -1;
	if (code == 255u) {
		piece = piece_at(rel, n, cell, at, axis);
		if (piece < 0) {
			return 1.0;
		}
	} else {
		// The point in level-L cells from the camera's own.
#ifdef PLANET
		pl_chart(pc.chart, g_N, g_U, g_V);
		const vec3 g = grid_rel(pray_make(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz, rel / dist), dist);
		axis = int((code >> 3u) & 3u);
		const bool low = (code & 32u) != 0u;  // the low side of the cell that was hit
#else
		const vec3 g = pc.cam_frac.xyz + rel / pc.cam_frac.w;
		const vec3 a = abs(n);
		axis = a.x > a.y && a.x > a.z ? 0 : (a.y > a.z ? 1 : 2);
		const bool low = n[axis] < 0.0;
#endif
		const vec3 q = (g + vec3(pc.cam.xyz - ((pc.cam.xyz >> L) << L))) / float(1 << L);
		const ivec3 f = ivec3(floor(q));
		at = q - vec3(f);
		cell = (pc.cam.xyz >> L) + f;
		cell[axis] = (pc.cam.xyz[axis] >> L) + int(round(q[axis])) - (low ? 1 : 0);
	}
	return 1.0 - pc.sun_color.w * near * corner_dark(piece, L, cell, at, axis);
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		return;  // sky
	}
	vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
	vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
	float share = pc.sun_dir.w;
	if (pc.sun_color.w > 0.0) {
		share *= corner_share(px, rel);
	}
	if ((pc.flags & FLAG_VIEW) != 0u) {
		imageStore(out_color, px, vec4(vec3(share), 1.0));
		return;
	}
	bool add_sun = (pc.flags & FLAG_ADD_SUN) != 0u;
	if (share >= 1.0 && !add_sun) {
		return;  // nothing is hidden
	}
	vec4 color = imageLoad(out_color, px);
	vec3 fog = vec3(0.0);
	if ((pc.flags & FLAG_FOGGED) != 0u && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
		fog = fog_part(rel);
	}
	color.rgb -= (1.0 - share) * max(color.rgb - fog, vec3(0.0));
	if (add_sun) {
		color.rgb += imageLoad(in_sun, px).rgb;
	}
	imageStore(out_color, px, color);
}
