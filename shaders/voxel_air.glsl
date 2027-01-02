#[compute]
#version 450

// Clouds, ground fog and glass on the planet (Docs/PlanetPlan.md section 25), over everything the other passes drew.
//
// MARCH (pc.air.w = 0), at half the width and height: from the eye to what a pixel shows, through the fog that lies on the
// ground and the shell of clouds: the light they send here and how much they let through. One ray a texel, its steps moved
// by blue noise, averaged over the frames here (each texel looks up where its cloud, or its ground, was last frame).
// APPLY (1), whole size: laid over the picture, by the texels around that end at the same distance; then glass
// (what the march found before the pixel: tint, face): what is behind it in its colour, the sky mirrored in it.
// Godot draws the sky after us, and only where nothing is: where a cloud or glass is before the sky, this draws the same sky
// under it (planet_sky.gdshader: change both together).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

//
// FLAT: the flat world (clouds.glslinc FLAT_AIR): the ground is the rings' column heights, the haze Godot's fog, the sky flat_sky.gdshader.
// RAYS: the rings and loose pieces are at hand (set 1), and with AIR_SHAFTS one ray a texel goes from the fog it sees to the
// sun: past hills and through holes. And there is a little dust in the air under a roof (DUST), seen only where the sun gets
// in: a shaft of light through a cave's mouth, a window, a pane of coloured glass (GLASS).
//
// BEAMS (2, 3): that dust's light, in a grid of BEAMS boxes over the view, the nearer the smaller; then the light from the eye to each
// box is summed up, and APPLY reads it once. On the planet a box looks at some places in it on the sun's map (sun_map.glslinc): the same
// every frame, so there is no grain and nothing to smear. The flat world has no such map: there each box asks the sun by one ray
// every other frame, from another point in it each time, averaged where the box's middle was last frame.

#include "scene_data.glslinc"
#ifndef FLAT
#include "planet.glslinc"
#endif

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
#ifndef FLAT
layout(set = 0, binding = 5, std430) restrict readonly buffer Map { uint map[]; };
#endif
layout(set = 0, binding = 6) uniform sampler3D cloud_noise;
layout(rgba16f, set = 0, binding = 7) uniform restrict image2D air_now;  // light, share let through
layout(rgba16f, set = 0, binding = 8) uniform restrict readonly image2D air_before;
layout(rg32f, set = 0, binding = 9) uniform restrict image2D way_now;  // metres to what the texel shows (0: sky), to its cloud or fog
layout(rg32f, set = 0, binding = 10) uniform restrict readonly image2D way_before;
layout(rgba16f, set = 0, binding = 11) uniform restrict readonly image2D in_glass;  // voxel_planet_march.glsl out_glass
layout(rgba8, set = 0, binding = 12) uniform restrict readonly image2D in_glass_normal;

layout(push_constant, std430) uniform Step {
	int apply;  // 0 MARCH, 1 APPLY, 2 and 3 BEAMS
	int beams_before;  // last frame's are there
	int pad1, pad2;
} which;

layout(set = 0, binding = 13, std140) uniform Params {  // VoxelRenderer::run_air, AirParams
	vec4 sun_dir;       // towards the sun; w: frame
	vec4 sun_color;     // w: AIR_*
	vec4 sky_color;     // w: map size S
	vec4 ground_color;  // w: the highest ground, metres over the sea
	vec4 air;           // clouds.glslinc
	ivec4 cam;          // RAYS: as RingsPush
	vec4 cam_frac;
	vec4 chart;
	ivec2 size;
	vec2 dark;          // x: the light left where no sky is seen; y: the sky at the camera
	uint objects;       // RAYS: loose pieces
	uint pad0, pad1, pad2;
} pc;

#ifndef FLAT
// The other planets and the sun (space_bodies.gdshaderinc, as planet_sky.gdshader has them).
layout(set = 0, binding = 19, std140) uniform SpaceBodies {
	vec4 space_at[16];
	vec4 space_turn[16];
	vec4 space_air[16];
	vec4 space_more[16];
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
layout(set = 0, binding = 20) uniform samplerCubeArray space_colour;
layout(set = 0, binding = 21) uniform samplerCubeArray space_shape;
#include "space_bodies.gdshaderinc"
#include "space_sky.gdshaderinc"
#endif

#ifdef RAYS
struct Object {  // as voxel_objects.glsl
	vec4 rot[3];
	vec4 prev_rot[3];
	uvec4 dims;
	uvec4 offs;
	vec4 inv[3];
	vec4 up;
};
layout(set = 0, binding = 14, std430) restrict readonly buffer Objects { Object objects[]; };
layout(set = 0, binding = 15, std430) restrict readonly buffer Pool { uint pool[]; };
#define VOXEL_SET 1
#include "voxel_layout.glslinc"
struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };
#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
#ifdef GLASS
#define RAY_CAP 224u
#else
#define RAY_CAP 160u
#endif
#define RAY_LOST
#include "object_grid.glslinc"
#ifndef FLAT
#define PLANET
#endif
#include "light_ray.glslinc"
#include "ring_cells.glslinc"
#ifndef FLAT
#define SUN_MAP_BINDING 22
#include "sun_map.glslinc"
#endif
#define BEAMS ivec3(96, 60, 40)  // VoxelRenderer BEAMS_X, _Y, _Z
// Light from the sun in the box, and how much of it is air. beams_sum: from the eye to the box's far side.
layout(rgba16f, set = 0, binding = 16) uniform restrict image3D beams_now;
layout(rgba16f, set = 0, binding = 17) uniform restrict readonly image3D beams_before;
layout(rgba16f, set = 0, binding = 18) uniform restrict image3D beams_sum;
#endif

#define AIR_BEFORE 1  // air_before is last frame's
#define AIR_GLASS 2   // in_glass is this frame's
#define AIR_THICK 4   // there are clouds, fog or shafts
#define AIR_SHAFTS 8

#ifdef FLAT
#define FLAT_AIR
#include "clouds.glslinc"

vec3 sun_transmit(vec3 p) {
	return vec3(1.0);
}

// Godot's fog, as on the voxels (voxel_rings_march.glsl).
void atmosphere(vec3 o, vec3 d, float t, out vec3 inscatter, out vec3 transmit) {
	const float fog = (scene.data.flags & 16u) != 0u ? 1.0 - exp(-t * scene.data.fog_density) : 0.0;  // SCENE_DATA_FLAGS_USE_FOG
	inscatter = (scene.data.fog_light_color + pc.sun_color.rgb * pow(max(dot(d, normalize(pc.sun_dir.xyz)), 0.0), 8.0) * scene.data.fog_sun_scatter) * fog;
	transmit = vec3(1.0 - fog);
}

// The ground's height (world metres) in the rings' columns, 0.8 m wide near the camera, evened out between their middles.
float land_y(vec3 p) {
	const vec2 v = vec2(pc.cam.xz) + pc.cam_frac.xz + (p.xz - g_air_cam.xz) / pc.cam_frac.w;  // (level-0 voxels: fine to 0.1 m at 400 km)
	int L = 0;
	for (; L < pc.cam.w; L++) {
		const ivec2 s = ivec2(floor(v)) >> (L + 6);
		if (all(greaterThan(s, rings[L].lo.xz)) && all(lessThan(s, rings[L].hi.xz - 1))) {
			break;
		}
	}
	if (L >= pc.cam.w) {
		return -1e6;
	}
	const vec2 at = v / float(16 << L) - 0.5, f = fract(at);
	const ivec2 c = ivec2(floor(at)) * 16;
	const vec4 h = vec4(column_height(L, 0, c), column_height(L, 0, c + ivec2(16, 0)), column_height(L, 0, c + ivec2(0, 16)), column_height(L, 0, c + 16));
	return mix(mix(h.x, h.y, f.x), mix(h.z, h.w, f.x), f.y) * float(1 << L) * pc.cam_frac.w;
}
#else
#define MAP_S int(pc.sky_color.w)
#include "planet_map.glslinc"
#include "atmosphere.glslinc"
#include "clouds.glslinc"
#endif
#include "blue_noise.glslinc"

#define FOG_HIGH 14.0     // metres over the ground: gone by there
#define FOG_FAR 1400.0    // so far it is followed
#ifdef FLAT
#define FOG_FINE 125.0
#else
#define FOG_FINE 130.0
#endif
#define FOG_THICK 0.035   // per metre, the densest

struct Ray {
	vec3 cam, rd;
	float near;  // metres to the near plane
};

Ray ray_of(ivec2 px) {
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 pn = scene.data.inv_projection_matrix * vec4(ndc, 1.0, 1.0), pm = scene.data.inv_projection_matrix * vec4(ndc, 0.5, 1.0);
	const vec3 vn = pn.xyz / pn.w;
	Ray r;
	r.cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	r.rd = normalize(mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (pm.xyz / pm.w - vn));
	r.near = length(vn);
	return r;
}

// Metres along a ray to the shell the clouds are in: where the sky is taken to be.
float shell_way(vec3 o, vec3 rd) {
	const vec2 shell = air_shell(o, rd, CLOUD_LOW), over = air_shell(o, rd, CLOUD_HIGH);
	return shell.y > 0.0 ? (shell.x > 0.0 ? max(over.x, 1.0) : shell.y) : (over.y > 0.0 ? max(over.x, 0.5 * over.y) : 5000.0);
}

// Metres from the eye of what a pixel shows; 0: the sky.
float shown_at(ivec2 px) {
	const float d = imageLoad(out_depth, px).r;
	if (d <= 0.0) {
		return 0.0;
	}
	const vec4 v = scene.data.inv_projection_matrix * vec4((vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0, d, 1.0);
	return length(v.xyz / v.w);
}

// Fog lies on the ground, in banks, more of it low down; per metre, at p.
float fog_at(vec3 p) {
#ifdef FLAT
	const float land = max(land_y(p) - FLAT_SEA_M, 0.0), over = p.y - FLAT_SEA_M - land;
#else
	const float r = length(p);
	const float land = max(ground_radius(p / r) - PL_RADIUS_M, 0.0), over = r - PL_RADIUS_M - land;
#endif
	if (over < -1.5 || over > FOG_HIGH) {
		return 0.0;  // (under the ground: a cave)
	}
	const vec3 q = cloud_turned(p, pc.air.y * FOG_DRIFT);
	const float n = textureLod(cloud_noise, q / 900.0, 0.0).r * 0.65 + textureLod(cloud_noise, q / FOG_FINE, 0.0).r * 0.35;
	const float low = 1.0 - smoothstep(5.0, 110.0, land);
	const float bank = smoothstep(0.66 - 0.30 * low * pc.air.z, 0.80, n + 0.10 * (pc.air.z - 1.0));
	const float up = 1.0 - clamp(over / (FOG_HIGH * (0.35 + 0.65 * n)), 0.0, 1.0);
	return FOG_THICK * pc.air.z * bank * up * up;
}

// How much light goes on forwards and back from where it came (Henyey-Greenstein, two of them).
float lobes(float mu) {
	const float a = 0.65, b = -0.25;
	const float f = (1.0 - a * a) / pow(1.0 + a * a - 2.0 * a * mu, 1.5), k = (1.0 - b * b) / pow(1.0 + b * b - 2.0 * b * mu, 1.5);
	return mix(k, f, 0.55);
}

struct Air {
	vec3 light;
	float left;
	float far, weight;  // the mean distance of what was met, times its weight
};

void lay(inout Air a, vec3 light, float thick, float t) {
	const float let = exp(-thick);
	a.light += a.left * (1.0 - let) * light;
	a.far += a.left * (1.0 - let) * t;
	a.weight += a.left * (1.0 - let);
	a.left *= let;
}

#ifdef RAYS
#define DUST 0.055       // per metre, of the sun's light
#define DUST_FAR 48.0    // metres it is looked for
#define ROOF_VOXELS 40   // so far under the top of its column (0.8 m wide) a place counts as under a roof

// What gets from the sun to the point `rel` (metres from the camera). `lost`: when the ray found no end.
vec3 sun_reaches(vec3 rel, vec3 sun, float lost) {
	if (ground_in_the_way(rel, sun, IN_AIR, sun)) {
		return vec3(0.0);
	}
	const bool unknown = g_lost;
	if (piece_in_the_way(rel, sun, sun)) {
		return vec3(0.0);
	}
#ifdef GLASS
	return glass_left() * (unknown ? lost : 1.0);
#else
	return vec3(unknown ? lost : 1.0);
#endif
}

// Is a point in the air under a roof (1), in the open (0), or in the ground (-1)?
int dark_air(vec3 cam, vec3 rel) {
#ifdef FLAT
	ivec3 cell = pc.cam.xyz + ivec3(floor(pc.cam_frac.xyz + rel / pc.cam_frac.w));
#else
	pl_chart(pc.chart, g_N, g_U, g_V);
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
	const float t = length(rel);
	ivec3 cell = pc.cam.xyz + ivec3(floor(grid_rel(pray_make(cam, rel / t), t)));
#endif
	const int L = ring_of(cell);
	if (L >= pc.cam.w) {
		return 0;
	}
	// (A column with no ground in the ring's reach is INT_MIN high: nothing may be taken from that. Open air over deep water
	// was a cave, with a shaft of light in it.)
	if (column_height(L, 0, cell.xz) <= cell.y + (ROOF_VOXELS >> L)) {
		return 0;
	}
	return ring_solid(L, cell) ? -1 : 1;
}

float beam_far(float z) {  // metres to box z's near side
	return DUST_FAR * pow(z / float(BEAMS.z), 1.5);
}

// The ray of a place on the screen (0 to 1), not of a pixel.
vec3 way_of(vec2 uv) {
	const vec4 pn = scene.data.inv_projection_matrix * vec4(uv * 2.0 - 1.0, 1.0, 1.0), pm = scene.data.inv_projection_matrix * vec4(uv * 2.0 - 1.0, 0.5, 1.0);
	return normalize(mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (pm.xyz / pm.w - pn.xyz / pn.w));
}

#ifndef FLAT
// How much the air there is under a roof, 0 to 1: by how deep it is under the tops of the columns round it, so that no shaft starts at a line.
float covered(vec3 cam, vec3 rel) {
	pl_chart(pc.chart, g_N, g_U, g_V);
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
	const float t = length(rel);
	const ivec3 mid = pc.cam.xyz + ivec3(floor(grid_rel(pray_make(cam, rel / t), t)));
	float sum = 0.0;
	for (int k = 0; k < 5; k++) {
		ivec3 cell = mid + (k == 0 ? ivec3(0) : ivec3(k == 1 ? 32 : k == 2 ? -32 : 0, 0, k == 3 ? 32 : k == 4 ? -32 : 0));
		const int L = ring_of(cell);
		if (L < pc.cam.w) {
			const int top = column_height(L, 0, cell.xz);
			sum += top < -0x3FFFFFF ? 0.0 : clamp((float(top - cell.y) * float(1 << L) - 20.0) / 50.0, 0.0, 1.0);
		}
	}
	return sum / 5.0;
}

void beam_box(ivec3 b) {
	const vec3 o = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz, sun = normalize(pc.sun_dir.xyz);
	const vec3 mid = way_of((vec2(b.xy) + 0.5) / vec2(BEAMS.xy)) * beam_far(float(b.z) + 0.5);
	const vec3 p = o + mid;
	vec4 now = vec4(0.0, 0.0, 0.0, 1.0);
	const float high = dot(air_up(p), sun);
	if (high > -0.05 && sun_mid.w > 0.0) {
		const int N = 6;
		vec3 sum = vec3(0.0);
		float air = 0.0;
		for (int k = 0; k < N; k++) {
			const vec3 by = fract(vec3(0.5) + float(k + 1) * vec3(0.8191725134, 0.6710436067, 0.5497004779));
			const vec3 rel = way_of((vec2(b.xy) + by.xy) / vec2(BEAMS.xy)) * beam_far(float(b.z) + by.z);
			vec3 at;
			if (sun_place(o + rel, at)) {
				const vec3 c = sun_comes(at, 0.0);
				sum += c;
				air += c.r + c.g + c.b > 0.0 || dark_air(o, rel) >= 0 ? 1.0 : 0.0;  // (not what of the box is in the rock)
			}
		}
		const float roof = sum == vec3(0.0) ? 0.0 : covered(o, mid);
		if (roof > 0.0) {
			now.rgb = sum / max(air, 1.0) * roof * pc.sun_color.rgb * sun_transmit(p) * cloud_shadow(p, sun, pc.air) * smoothstep(-0.05, 0.15, high);
		}
	}
	imageStore(beams_now, b, now);
}
#endif

#ifdef FLAT
void beam_box(ivec3 b) {
	const vec3 o = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz, sun = normalize(pc.sun_dir.xyz);
	const vec3 mid = way_of((vec2(b.xy) + 0.5) / vec2(BEAMS.xy)) * beam_far(float(b.z) + 0.5);
	const int frame = int(pc.sun_dir.w) & 1023;
	// Where its middle was.
	vec4 old = vec4(0.0);
	bool known = false;
	if (which.beams_before != 0) {
		const vec3 rel = mid + o - scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		const vec4 clip = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * rel, 1.0);
		const vec3 at = vec3((clip.xy / clip.w * 0.5 + 0.5) * vec2(BEAMS.xy), pow(length(rel) / DUST_FAR, 1.0 / 1.5) * float(BEAMS.z)) - 0.5;
		if (clip.w > 0.0 && all(greaterThan(at, vec3(-1.0))) && all(lessThan(at, vec3(BEAMS)))) {
			const ivec3 base = ivec3(floor(at));
			const vec3 f = at - vec3(base);
			for (int k = 0; k < 8; k++) {
				const ivec3 c = ivec3(k & 1, (k >> 1) & 1, k >> 2);
				const vec3 w = mix(1.0 - f, f, vec3(c));
				old += w.x * w.y * w.z * imageLoad(beams_before, clamp(base + c, ivec3(0), BEAMS - 1));
			}
			known = true;
		}
	}
	if (known && ((b.x + b.y + b.z + frame) & 1) != 0) {
		imageStore(beams_now, b, old);
		return;
	}
	const float k = float(frame >> 1);
	const vec3 by = fract(vec3(blue_noise(b.xy + ivec2(7, 3) * b.z), blue_noise(b.xy + ivec2(31, 17) + ivec2(5, 11) * b.z), blue_noise(b.xy + ivec2(13, 41) + ivec2(3, 9) * b.z)) + k * vec3(0.8191725134, 0.6710436067, 0.5497004779));
	const float t = max(beam_far(float(b.z) + by.z), 0.06);
	const vec3 rel = way_of((vec2(b.xy) + by.xy) / vec2(BEAMS.xy)) * t;
	const vec3 p = o + rel;
	vec4 now = vec4(0.0, 0.0, 0.0, 1.0);
	const float high = dot(air_up(p), sun);
	const int dark = high > -0.05 ? dark_air(o, rel) : 0;
	if (dark < 0) {
		now = vec4(0.0);
	} else if (dark > 0) {
		now.rgb = pc.sun_color.rgb * sun_transmit(p) * cloud_shadow(p, sun, pc.air) * smoothstep(-0.05, 0.15, high) * sun_reaches(rel, sun, 0.0);
	}
	imageStore(beams_now, b, known ? mix(old, now, 0.14) : now);
}

#endif

void beam_sum(ivec2 b) {
	const float mu = dot(way_of((vec2(b) + 0.5) / vec2(BEAMS.xy)), normalize(pc.sun_dir.xyz));
	const float gives = DUST * (0.35 + 0.22 * lobes(mu));
	vec3 sum = vec3(0.0);
	for (int z = 0; z < BEAMS.z; z++) {
		const vec4 v = imageLoad(beams_now, ivec3(b, z));
		const float way = beam_far(float(z) + 1.0) - beam_far(float(z));
		// (A box with rock in it: by the air in it.) Gone softly at the far end.
		sum += v.rgb / max(v.a, 0.25) * gives * way * (1.0 - smoothstep(0.75, 1.0, float(z) / float(BEAMS.z)));
		imageStore(beams_sum, ivec3(b, z), vec4(sum, 0.0));
	}
}

// The light in the air from the eye to `t` metres along the ray of the place uv of the screen.
vec3 beams_at(vec2 uv, float t) {
	const vec3 at = vec3(uv * vec2(BEAMS.xy) - 0.5, pow(min(t, DUST_FAR) / DUST_FAR, 1.0 / 1.5) * float(BEAMS.z) - 1.0);
	const ivec3 base = ivec3(floor(at));
	const vec3 f = at - vec3(base);
	vec3 sum = vec3(0.0);
	for (int k = 0; k < 8; k++) {
		const ivec3 c = ivec3(k & 1, (k >> 1) & 1, k >> 2), q = base + c;
		if (q.z < 0) {
			continue;  // at the eye: nothing yet
		}
		const vec3 w = mix(1.0 - f, f, vec3(c));
		sum += w.x * w.y * w.z * imageLoad(beams_sum, clamp(q, ivec3(0), BEAMS - 1)).rgb;
	}
	return sum;
}
#endif

void march_air(ivec2 h) {
	const ivec2 px = min(h * 2, pc.size - 1);
	const float shown = shown_at(px);
	const Ray ray = ray_of(px);
	const vec3 o = ray.cam, rd = ray.rd, sun = normalize(pc.sun_dir.xyz);
	const float end = shown > 0.0 ? shown : 1e9;
	const float mu = dot(rd, sun);
	const float dither = fract(blue_noise(h) + float(int(pc.sun_dir.w) & 1023) * 0.7548776662);
	Air a;
	a.light = vec3(0.0);
	a.left = 1.0;
	a.far = 0.0;
	a.weight = 0.0;

	// Fog first: it is nearest wherever the eye is under the clouds.
	Air clouds = a;
	vec3 sunlit = vec3(0.0);  // what of the fog's light comes straight from the sun
	if (pc.air.z > 0.0) {
		float chosen = -1.0, sum = 0.0;  // one of the places it comes from, the brighter the likelier
		const vec2 top = air_shell(o, rd, pc.ground_color.w + FOG_HIGH);
		const float t0 = max(top.x, 0.0), t1 = min(min(top.y, end), t0 + FOG_FAR);
		if (top.y > 0.0 && t1 > t0) {
			const int N = 18;
			float from = t0;
			for (int i = 0; i < N && a.left > 0.02; i++) {
				const float u = float(i + 1) / float(N);
				const float to = mix(t0, t1, u * u);  // short steps near the eye
				const float t = mix(from, to, dither);
				const vec3 p = o + rd * t;
				const float d = fog_at(p);
				if (d > 0.0) {
					const vec3 up = air_up(p);
					const float day = smoothstep(-0.12, 0.05, dot(up, sun));
					const vec3 straight = pc.sun_color.rgb * sun_transmit(p) * cloud_shadow(p, sun, pc.air) * (0.30 + 0.22 * lobes(mu)) * smoothstep(-0.05, 0.25, dot(up, sun))
							* (a.left * (1.0 - exp(-d * (to - from))));
					lay(a, pc.sky_color.rgb * (0.10 + 0.90 * day) * 0.75, d * (to - from), t);
					sunlit += straight;
					sum += straight.g;
					if (fract(dither * 7.0 + float(i) * 0.61803399) * sum < straight.g) {
						chosen = t;
					}
				}
				from = to;
			}
		}
#ifdef RAYS
		if (chosen >= 0.0 && (int(pc.sun_color.w) & AIR_SHAFTS) != 0) {
			sunlit *= sun_reaches(rd * chosen, sun, 1.0);
		}
#endif
	}
	a.light += sunlit;

	if (pc.air.x > 0.0) {
		// The shell: up to two stretches of the ray are in it; the nearer one, or from under the horizon the far one, too.
		const vec2 out_s = air_shell(o, rd, CLOUD_HIGH), in_s = air_shell(o, rd, CLOUD_LOW);
		vec2 part[2] = vec2[2](vec2(0.0), vec2(0.0));
		if (out_s.y > 0.0) {
			if (in_s.y <= 0.0) {
				part[0] = vec2(max(out_s.x, 0.0), out_s.y);  // misses the air under them, or left it
			} else if (in_s.x <= 0.0) {
				part[0] = vec2(in_s.y, out_s.y);  // from under them
			} else {
				part[0] = vec2(max(out_s.x, 0.0), in_s.x);
				part[1] = vec2(in_s.y, out_s.y);
			}
		}
		for (int k = 0; k < 2; k++) {
			const float t0 = part[k].x, t1 = min(part[k].y, end);
			if (t1 <= t0) {
				continue;
			}
			const int N = k == 0 ? 30 : 16;
			const float dt = (t1 - t0) / float(N);
			for (int i = 0; i < N && clouds.left > 0.02; i++) {
				const float t = t0 + (float(i) + dither) * dt;
				const vec3 p = o + rd * t;
				const float d = cloud_at(p, pc.air, true);
				if (d <= 0.0) {
					continue;
				}
				// How much cloud is between here and the sun.
				float thick = 0.0;
				for (int j = 0; j < 4; j++) {
					const float s = 7.0 * exp2(float(j));
					thick += cloud_at(p + sun * s, pc.air, j < 2) * s * (j == 0 ? 1.4 : 1.0);
				}
				const vec3 up = air_up(p);
				const float high = clamp((air_over(p) - CLOUD_LOW) / (CLOUD_HIGH - CLOUD_LOW), 0.0, 1.0);
				const float day = smoothstep(-0.20, 0.10, dot(up, sun));
				// Light that went straight, and light that went many ways round (Wrenninge's octaves, two).
				const float straight = exp(-thick) * lobes(mu) + 0.55 * exp(-thick * 0.22) * lobes(mu * 0.5);
				const vec3 light = pc.sun_color.rgb * sun_transmit(p) * straight * 1.05 + pc.sky_color.rgb * (0.04 + 0.96 * day) * mix(0.40, 1.05, high);
				lay(clouds, light, d * dt, t);
			}
		}
		if (clouds.weight > 0.0) {
			// The haze before them.
			vec3 ins, tr;
			atmosphere(o, rd, clouds.far / clouds.weight, ins, tr);
			clouds.light = clouds.light * tr + ins * (1.0 - clouds.left);
		}
	}
	const float cloud_first = air_over(o) > CLOUD_LOW ? 1.0 : 0.0;  // looking down on both
	vec4 now = vec4(cloud_first > 0.0 ? clouds.light + clouds.left * a.light : a.light + a.left * clouds.light, a.left * clouds.left);
	const float weight = a.weight + clouds.weight;
	const float met = weight > 0.0 ? (a.far + clouds.far) / weight : 0.0;

	// Last frame's here: where the ground was, or the cloud: its own distance, never one with the fog before it averaged in
	// (a step to the side then looked up far beside it, and clouds left trails). No cloud: the shell they would be in.
	const float t_at = shown > 0.0 ? shown : (clouds.weight > 0.0 ? clouds.far / clouds.weight : shell_way(o, rd));
	if ((int(pc.sun_color.w) & AIR_BEFORE) != 0) {
		const vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		const vec4 clip = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * (rd * t_at + o - cam_prev), 1.0);
		const vec2 at = ((clip.xy / clip.w) * 0.5 + 0.5) * vec2(pc.size) * 0.5 - 0.25;  // texel h is at the middle of pixel 2 h
		const ivec2 last = (pc.size + 1) / 2 - 1, base = ivec2(floor(at));
		if (clip.w > 0.0 && all(greaterThanEqual(at, vec2(-0.5))) && all(lessThanEqual(at, vec2(last) + 0.5))) {
			vec4 old = vec4(0.0);
			float sum = 0.0;
			for (int j = 0; j < 4; j++) {
				const ivec2 q = clamp(base + ivec2(j & 1, j >> 1), ivec2(0), last);
				const vec2 f = abs(at - vec2(base + ivec2(j & 1, j >> 1)));
				const float was = imageLoad(way_before, q).r;
				const bool same = shown > 0.0 ? was > 0.0 && abs(was - shown) < 0.5 + 0.08 * shown : was <= 0.0;
				const float w = same ? max(1.0 - f.x, 0.0) * max(1.0 - f.y, 0.0) : 0.0;
				old += w * imageLoad(air_before, q);
				sum += w;
			}
			if (sum > 0.05) {
				now = mix(old / sum, now, 0.1);
			}
		}
	}
	imageStore(air_now, h, now);
	imageStore(way_now, h, vec4(shown, met, 0.0, 0.0));
}

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

// planet_sky.gdshader's sky(), with its own sun_color (a colour as people see it, there made linear).
#define SKY_SUN vec3(1.0, 0.9131, 0.7874)
#ifdef FLAT
// flat_sky.gdshader's sky(): change both together.
vec3 sky_behind(vec3 o, vec3 d) {
	const float c = 1.0 - acos(clamp(d.y, -1.0, 1.0)) / 1.57079633;
	vec3 col = mix(vec3(0.4131, 0.5314, 0.7064), vec3(0.1615, 0.2737, 0.5654), clamp(1.0 - pow(1.0 - max(c, 0.0), 1.0 / 0.15), 0.0, 1.0));
	const float off = acos(clamp(dot(d, normalize(pc.sun_dir.xyz)), -1.0, 1.0));
	if (d.y > 0.0 && off < 0.5235988) {
		col = mix(vec3(1.1, 1.0023, 0.8232), col, clamp(1.0 - pow(1.0 - off / 0.5235988, 1.0 / 0.15), 0.0, 1.0));
	}
	return col;
}
#else
vec3 sky_behind(vec3 o, vec3 d) {
	const vec3 sun = normalize(pc.sun_dir.xyz);
	vec3 ins = vec3(0.0), tr = vec3(1.0);
	const vec2 g = sphere(o, d, PL_RADIUS_M);
	const bool blocked = g.x > 0.0;
	const vec2 a = sphere(o, d, PL_RADIUS_M + ATM_TOP);
	const float mu = dot(d, sun);
	if (a.y > 0.0) {
		const float t0 = max(a.x, 0.0), t1 = blocked ? g.x : a.y;
		if (t1 > t0) {
			const float dt = (t1 - t0) / 16.0;
			for (int i = 0; i < 16; i++) {
				const vec3 p = o + d * (t0 + (float(i) + 0.5) * dt);
				const vec3 ext = ATM_BETA * exp(-max(length(p) - PL_RADIUS_M, 0.0) / ATM_H) * dt;
				ins += tr * sun_transmit(p) * ext * 0.0596831 * (1.0 + mu * mu) * ATM_SUN;
				tr *= exp(-ext);
			}
		}
	}
	vec3 col = ins * SKY_SUN;
	if (!blocked) {
		float shows = 1.0;
		if (space_sun.w > 0.0) {
			float met;
			const vec4 balls = space_look(o, d, vec3(1.0, 0.96, 0.9), met);
			shows = balls.a;
			const vec4 rings = space_rings(o, d, vec3(1.0, 0.96, 0.9), met > 0.0 ? met : 1e9);
			col += tr * (rings.rgb + rings.a * (balls.rgb + space_sunlight(o, d, SKY_SUN, balls.a)));
			shows *= rings.a;
			col += space_aurora(o, d, sun, 1e9) + tr * space_meteors(o, d) * shows;
		} else {
			col += tr * SKY_SUN * (smoothstep(0.99955, 0.99975, mu) * 30.0 + pow(max(mu, 0.0), 800.0) * 2.0);
		}
		const float night = clamp(1.0 - dot(ins, vec3(6.0)), 0.0, 1.0) * shows;
		if (night > 0.0) {
			col += space_deep(space_rotate(space_stars, d), night) * tr;
		}
	}
	return col;
}
#endif

// The air over a pixel, from the texels around that end where it does.
vec4 air_over(ivec2 px, float shown, out float met) {
	const vec2 at = vec2(px) * 0.5;
	const ivec2 base = ivec2(floor(at)), last = (pc.size + 1) / 2 - 1;
	const vec2 f = at - vec2(base);
	vec4 sum = vec4(0.0);
	float weights = 0.0;
	met = 0.0;
	for (int j = 0; j < 4; j++) {
		const ivec2 q = clamp(base + ivec2(j & 1, j >> 1), ivec2(0), last);
		const vec2 way = imageLoad(way_now, q).rg;
		const float apart = (shown > 0.0) != (way.r > 0.0) ? 1e3 : abs(way.r - shown) / (0.3 + 0.05 * shown);
		const float w = ((j & 1) == 0 ? 1.0 - f.x : f.x) * ((j >> 1) == 0 ? 1.0 - f.y : f.y) / (1.0 + apart * apart) + 1e-7 / (1.0 + apart);
		sum += w * imageLoad(air_now, q);
		met += w * way.g;
		weights += w;
	}
	met /= weights;
	return sum / weights;
}

void apply(ivec2 px) {
	const int flags = int(pc.sun_color.w);
	const float shown = shown_at(px);
	const Ray ray = ray_of(px);
	float met = 0.0;
	const vec4 air = (flags & AIR_THICK) != 0 ? air_over(px, shown, met) : vec4(0.0, 0.0, 0.0, 1.0);
	const vec4 glass = (flags & AIR_GLASS) != 0 ? imageLoad(in_glass, px) : vec4(1.0, 1.0, 1.0, 0.0);
	vec3 beams = vec3(0.0);
#ifdef RAYS
	if ((flags & AIR_SHAFTS) != 0) {
		beams = beams_at((vec2(px) + 0.5) / vec2(pc.size), shown > 0.0 ? shown : DUST_FAR);
	}
#endif
	// Water or a loose piece before the glass hides it.
	const bool pane = glass.a > 0.0 && (shown <= 0.0 || shown > glass.a - 0.02);
	if (air.a > 0.998 && !pane && max(air.r, max(air.g, air.b)) < 0.001 && max(beams.r, max(beams.g, beams.b)) < 0.0005) {
		return;
	}
	const vec3 eye = ray.cam + ray.rd * ray.near;
	vec3 color = shown > 0.0 ? imageLoad(out_color, px).rgb : sky_behind(eye, ray.rd);
	color = color * air.a + air.rgb + beams;
	if (pane) {
		const vec3 n = normalize(imageLoad(in_glass_normal, px).xyz * 2.0 - 1.0);
		const vec3 p = ray.cam + ray.rd * glass.a, up = air_up(p), sun = normalize(pc.sun_dir.xyz);
		const float open = mix(pc.dark.x, 1.0, pc.dark.y);
		const float facing = clamp(-dot(ray.rd, n), 0.0, 1.0);
		const float mirror = 0.04 + 0.96 * pow(1.0 - facing, 5.0);
		vec3 seen = reflect(ray.rd, n);
		const float skyward = smoothstep(-0.05, 0.15, dot(seen, up));
		vec3 ins, tr;
#ifdef FLAT
		ins = sky_behind(p, seen);
		tr = vec3(1.0);
#else
		atmosphere(p + up * 0.5, seen, 1e9, ins, tr);
#endif
		seen = mix(pc.ground_color.rgb * 0.5, ins + pc.sun_color.rgb * tr * pow(max(dot(seen, sun), 0.0), 600.0) * 5.0, skyward) * open;
		// A little light its own body throws about, so that a pane before the dark is still there to see.
		const float day = smoothstep(-0.12, 0.05, dot(up, sun));
		const vec3 body = (vec3(1.0) - glass.rgb * 0.6) * glass.rgb * pc.sky_color.rgb * (0.15 + 0.85 * day) * open * 0.10;
		color = mix(color * glass.rgb + body, seen, mirror);
	}
	imageStore(out_color, px, vec4(color, 1.0));
	if (shown > 0.0) {
		return;
	}
	// The sky is ours now: it needs a place, for Godot's depth test and for FSR2. The clouds' shell, not the mean of
	// what the ray met: that is another number each frame.
	const float t = shell_way(ray.cam, ray.rd);
	const vec3 rel = ray.rd * t;
	const vec4 clip = scene.data.projection_matrix * vec4(mat3(scene_mat3x4(scene.data.view_matrix)) * rel, 1.0);
	const vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
	const vec4 prev = scene.prev_data.projection_matrix * vec4(mat3(scene_mat3x4(scene.prev_data.view_matrix)) * (rel + ray.cam - cam_prev), 1.0);
	imageStore(out_depth, px, vec4(max(clip.z / clip.w, 1e-9)));
	imageStore(out_normal, px, vec4(-ray.rd * 0.5 + 0.5, 1.0));
	imageStore(out_velocity, px, vec4((prev.xy / prev.w - scene.prev_data.taa_jitter) * 0.5 - (clip.xy / clip.w - scene.data.taa_jitter) * 0.5, 0.0, 0.0));
}

void main() {
	const ivec2 at = ivec2(gl_GlobalInvocationID.xy);
#ifdef FLAT
	g_air_cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
#endif
#ifdef RAYS
	if (which.apply == 2) {
		const ivec3 b = ivec3(gl_GlobalInvocationID.xyz);
		if (all(lessThan(b, BEAMS))) {
			beam_box(b);
		}
		return;
	}
	if (which.apply == 3) {
		if (all(lessThan(at, BEAMS.xy))) {
			beam_sum(at);
		}
		return;
	}
#endif
	if (which.apply == 0) {
		if (all(lessThan(at, (pc.size + 1) / 2))) {
			march_air(at);
		}
	} else if (all(lessThan(at, pc.size))) {
		apply(at);
	}
}
