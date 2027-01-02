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
// SKY (FLAG_SKY): the share of open sky over each face (voxel_sky.glsl, worked out just before) darkens the rest: caves,
// overhangs, pits.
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
layout(rg16f, set = 0, binding = 7) uniform restrict readonly image2D in_sky;  // half as wide and high: open sky, surface_id
layout(rgba16f, set = 0, binding = 8) uniform restrict readonly image2D in_bounce;  // the same size: FLAG_BOUNCE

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
	vec4 sky;        // x: the light left where no sky is seen (FLAG_SKY); y: how much sky there is at the camera
} pc;

#define FLAG_ADD_SUN 1u  // add the sun's part (its shadows are off)
#define FLAG_FOGGED 2u   // the flat world, whose march puts Godot's fog over the colour
#define FLAG_SKY 8u      // darken by the sky seen (voxel_sky.glsl)
#define FLAG_BOUNCE 16u  // add the sun's light other ground throws back (voxel_sky.glsl BOUNCE)
#define FLAG_VIEW_BOUNCE 32u  // the debug view "Bounce light": it alone, as a share of the ambient light in the open
#define FLAG_VIEW 4u     // the debug view "Ambient": the share itself, grey

#ifdef PLANET
// (voxel_air.glsl's block: what of it is needed here is the end.)
layout(set = 0, binding = 9, std140) uniform SpaceBodies {
	vec4 space_balls[64];
	vec4 space_sun;
	vec4 space_misc;
	vec4 space_stars;
	vec4 space_shade;
	vec4 space_eye;
	vec4 space_glow[17];
	vec4 space_ring[12];
	vec4 space_pole;
	vec4 space_curtain;
	vec4 space_meteor[8];
};
#include "space_shade.gdshaderinc"
#define CELLS_BINDING 10
#include "light_cells.glslinc"
vec3 g_place;  // the pixel's, from the planet's middle
uint g_way;  // which way its face looks, as the cells name it; 255: a loose piece's
#endif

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
#include "surface.glslinc"
#include "sky_here.glslinc"

// By a 5 cm voxel's width whatever the ring: a coarser ring's first voxels are twice as wide as the last of the ring
// before, and by their own width the shade would come back there, in a band.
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

// The sky's light: the share of the half dome over the point's face that is open (voxel_sky.glsl worked it out for one
// pixel in four), from the texels around that are on the same face.
vec3 g_thrown = vec3(0.0);  // sky_share's other answer: the light thrown back, a share of the ambient light in the open

vec3 thrown_at(ivec2 q) {
	return (pc.flags & FLAG_BOUNCE) != 0u ? imageLoad(in_bounce, q).rgb : vec3(0.0);
}

float sky_share(ivec2 px, float id, float wide) {
	const vec2 at = (vec2(px) + 0.5) * 0.5 - 0.5;
	const ivec2 base = ivec2(floor(at)), last = (pc.size + 1) / 2 - 1;
	const vec2 f = at - vec2(base);
	float sum = 0.0, weights = 0.0;
	for (int j = 0; j < 2; j++) {
		for (int i = 0; i < 2; i++) {
			const ivec2 q = clamp(base + ivec2(i, j), ivec2(0), last);
			const vec2 t = imageLoad(in_sky, q).rg;
			const float w = (i == 0 ? 1.0 - f.x : f.x) * (j == 0 ? 1.0 - f.y : f.y) * same_surface(id, t.g, wide);
			g_thrown += w * thrown_at(q);
			sum += w * t.r;
			weights += w;
		}
	}
	if (weights > 0.02) {
		g_thrown /= weights;
		return sum / weights;
	}
	// None of the four: a face a pixel or two wide.
#ifdef PLANET
	// In a cave the cells know its light; by whichever face was near on the screen it flickered.
	if (g_way < 8u) {
		float sure;
		vec3 lamps;
		const vec4 c = cell_light(g_place, g_way, distance(g_place, scene_mat3x4(scene.data.inv_view_matrix)[3].xyz), sure, lamps);
		if (sure >= 1.0 && c.w < 0.4) {
			g_thrown = (pc.flags & FLAG_BOUNCE) != 0u ? c.rgb * dark_eyes(c.w, pc.sky.y) + lamps : vec3(0.0);
			return c.w;
		}
	}
#endif
	// Any near it, and the nearest in height most.
	sum = 0.0;
	weights = 0.0;
	g_thrown = vec3(0.0);
	for (int j = -2; j <= 3; j++) {
		for (int i = -2; i <= 3; i++) {
			const ivec2 q = clamp(base + ivec2(i, j), ivec2(0), last);
			const vec2 t = imageLoad(in_sky, q).rg;
			// (Before any other, one that looks the same way: in a cave those near by have the same light, and thin edges flickered by the others'.)
			const float w = t.g < 0.0 ? 0.0 : same_surface(id, t.g, wide) + (int(t.g) >> 8 == int(id) >> 8 ? 0.02 / (1.0 + float(i * i + j * j)) : 1e-5);
			g_thrown += w * thrown_at(q);
			sum += w * t.r;
			weights += w;
		}
	}
	g_thrown = weights > 0.0 ? g_thrown / weights : vec3(0.0);
	return weights > 0.0 ? sum / weights : 1.0;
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
	float corner = 1.0;
	float moon = 0.0;  // what a moon or a planet in the night sky adds
	float air = 1.0;  // the fog's light: it is the sky's too
	const bool sky = (pc.flags & FLAG_SKY) != 0u;
	const float wide = voxel_wide(length(rel));
	const float corners = pc.sun_color.w * smoothstep(CORNER_NONE_PX, CORNER_FULL_PX, wide);
#ifdef PLANET
	if (pc.sun_dir.w >= 1.0 && space_glow[16].xyz != vec3(0.0)) {
		moon = space_moonlight(space_glow[16], scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel, normalize(imageLoad(in_normal, px).xyz * 2.0 - 1.0), normalize(pc.sun_dir.xyz));
	}
#endif
	if (sky || corners > 0.0) {
#ifdef PLANET
		pl_chart(pc.chart, g_N, g_U, g_V);
#endif
		const vec4 normal = imageLoad(in_normal, px);
#ifdef PLANET
		const uint code = uint(round(normal.a * 255.0));
		g_place = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel;
		g_way = code == 255u ? 255u : (code >> 3u) & 7u;
#endif
		const Surface s = surface_at(rel, normalize(normal.xyz * 2.0 - 1.0), uint(round(normal.a * 255.0)));
		if (s.found && corners > 0.0) {
			corner = 1.0 - corners * corner_dark(s.piece, s.L, s.cell, s.at, s.axis);
			share *= corner;
		}
		if (sky) {
			const float open = sky_share(px, surface_id(s), wide);
			g_thrown *= corner;
			moon *= corner * smoothstep(0.0, 0.5, open);
			share *= mix(pc.sky.x, 1.0, min(open * dark_eyes(open, pc.sky.y), 1.0));
			air = (pc.flags & FLAG_FOGGED) == 0u ? 1.0 : air_light(open_around(px, open), pc.sky.y, pc.sky.x);
		}
	}
	if ((pc.flags & FLAG_VIEW) != 0u) {
		imageStore(out_color, px, vec4(vec3(share), 1.0));
		return;
	}
	if ((pc.flags & FLAG_VIEW_BOUNCE) != 0u) {
		imageStore(out_color, px, vec4(g_thrown, 1.0));
		return;
	}
	bool add_sun = (pc.flags & FLAG_ADD_SUN) != 0u;
	float seen = 1.0;
#ifdef PLANET
	seen = space_shadow(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel);  // (an eclipse)
#endif
	if (share >= 1.0 && !add_sun && g_thrown == vec3(0.0) && moon == 0.0 && seen >= 1.0) {
		return;  // nothing is hidden
	}
	vec4 color = imageLoad(out_color, px);
	vec3 fog = vec3(0.0);
	if ((pc.flags & FLAG_FOGGED) != 0u && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
		fog = fog_part(rel);
	}
	color.rgb -= (1.0 - share - g_thrown - moon * vec3(0.9, 1.0, 1.1)) * max(color.rgb - fog, vec3(0.0)) + (1.0 - air) * fog;
#ifdef PLANET
	color.rgb *= space_soft(seen);
#endif
	if (add_sun) {
		color.rgb += imageLoad(in_sun, px).rgb * seen;
	}
	imageStore(out_color, px, color);
}
