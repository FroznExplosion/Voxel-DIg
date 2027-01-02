#[compute]
#version 450

// The lamp pass (Docs/Lamp.md): the light of the lantern the player carries, of torches and flashlights in the hand and
// put down, on the ground and on loose pieces. It runs only while one is lit, in two dispatches:
// - LIGHT, after the marches and the objects pass and before the sky and ambient passes: what the lamps give each
//   pixel, into its own image. The voxel's own colour is worked out from the ambient light on it, which the colour
//   image holds whole until the ambient pass darkens it (so the marches store nothing for this). With FLAG_SHADOWS a ray goes
//   from each pixel in reach to the lamp, through the same voxels as the sun's (light_ray.glslinc), and ends there.
// - ADD, after the ambient and sun passes and before the water: that light on top. A cave with no light of its own
//   shows what the lamp shows. Also the sun's part when neither of those passes ran to add it.
//
// Without light thrown back (FLAG_THROWN, voxel_sky.glsl) a little of it (FILL) goes round corners, so that its shadows are not holes. With it none
// does: a flashlight was seen through whole walls by it.
//
// MANY LIGHTS. Each 8 x 8 pixels first find the lights that reach them. Of those a pixel's RAYS strongest (fewer in a crowd) get a ray each,
// as one light does; then come MAPPED more by their shadow maps (SHADOW_MAPS, the planet: lights.glslinc), which are
// also all there is from MAPS_FROM metres away on, but for a light in the hand; then one of all the others, picked by chance
// for as much light as all of them give (FSR2 averages it): what a pixel costs has a bound however many lights there are.
// LIGHT_MAP: another program of this file: it makes one light's shadow map, a ray a texel, starting at the light.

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
// The light as it leaves the voxel.
layout(rgba16f, set = 0, binding = 7) uniform restrict image2D lamp_image;

#define LIGHTS_BINDING 8
#define MAPS_BINDING 9
#ifdef PLANET
#define SHADOW_MAPS
#endif
#ifdef LIGHT_MAP
#define MAPS_ACCESS writeonly
#else
// The light as it falls on each pixel, for the water before it (the water passes).
layout(rgba16f, set = 0, binding = 10) uniform restrict writeonly image2D fall_image;
#endif
#include "lights.glslinc"

#define VOXEL_SET 1
#include "voxel_layout.glslinc"

struct RingWindow {
	ivec4 lo;  // w: level
	ivec4 hi;
};
layout(set = 1, binding = 7, std430) restrict readonly buffer Rings { RingWindow rings[]; };

// VoxelRenderer::run_lamp, LampPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;       // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;   // camera position minus cam (level-0 voxels); w = voxel size (m)
	uvec4 many;      // how many lights, the frame, RAYS or fewer (tests); LIGHT_MAP: which light, its map's slot
	vec4 sky_color;  // ambient from above, as the marches have it here (the planet's night in it)
	vec4 ground_color;  // ambient from below
	vec4 chart;      // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;
	uint flags;      // FLAG_*
	uint objects;    // loose pieces in objects[]
} pc;

#define FLAG_ADD 1u      // the second dispatch
#define FLAG_ADD_SUN 2u  // with it, the sun's part
#define FLAG_SHADOWS 4u
#define FLAG_THROWN 16u  // what the light falls on throws it back (voxel_sky.glsl BOUNCE)
#define FLAG_FOGGED 8u   // the flat world, whose march puts Godot's fog over the colour

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
float g_ray_end = 0.0;  // metres: where a ray stops, just short of the lamp
#define RAY_END g_ray_end
#define RAY_CAP 256u
#ifdef LIGHT_MAP
#define RAY_KEEP
#define PIECE_KEEP
#endif
#include "object_grid.glslinc"
#include "light_ray.glslinc"
#ifdef LIGHT_MAP
#include "ring_cells.glslinc"
#else
#include "blue_noise.glslinc"
#endif

#define FILL ((pc.flags & FLAG_THROWN) != 0u ? 0.0 : 0.05)
#define RAYS 3
#define MAPPED 5
#define MAPS_FROM 25.0  // metres from the camera: between these two more and more pixels
#define MAPS_ONLY 33.0
#define FAINT 0.1       // of the strongest light on a pixel: under it a light gets no ray of its own

#ifdef LIGHT_MAP
void main() {
	const ivec2 at = ivec2(gl_GlobalInvocationID.xy);
	const Light it = lights[pc.many.x];
	const vec3 way = map_way(it, (vec2(at) + 0.5) / float(MAP_EDGE));
	const vec3 rel = it.at.xyz;
	g_ray_end = it.at.w;
	float dist = 2.0 * it.at.w;
#ifdef GLASS
	g_glass_tau = vec3(0.0);
#endif
	if (ground_in_the_way(rel, vec3(0.0), 255u, way)) {
		dist = g_hit.t;
	}
	vec3 tint = vec3(1.0);
	float from = 1e4;
#ifdef GLASS
	if (g_glass_t >= 0.0) {
		tint = sqrt(glass_left());
		from = g_glass_t;
	}
#endif
	if (piece_in_the_way(rel, way, way)) {
		dist = min(dist, g_piece_t);
	}
	// A light in ground that is only coarse there (a cave too far off to be drawn) is under it: a ray that starts in rock goes
	// on to where it ends, and would shine out of the hillside.
	const float away = length(rel);
	// (ground_in_the_way left its grid's start at the light: back to the camera's.)
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
	const float vox = pc.cam_frac.w;
	ivec3 cell = pc.cam.xyz + ivec3(floor(grid_rel(pray_make(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz, rel / max(away, 1e-3)), away)));
	const int L = ring_of(cell);
	if (L > 0 && L < pc.cam.w && ring_solid(L, cell)) {
		const vec3 q = rel + way * (2.5 * vox * float(1 << L));
		const float far = length(q);
		ivec3 there = pc.cam.xyz + ivec3(floor(grid_rel(pray_make(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz, q / max(far, 1e-3)), far)));
		const int M = ring_of(there);
		if (M < pc.cam.w && ring_solid(M, there)) {
			dist = 0.0;
		}
	}
	maps[pc.many.y * uint(MAP_EDGE * MAP_EDGE) + uint(at.y * MAP_EDGE + at.x)] = uvec2(packHalf2x16(vec2(dist, from)), packUnorm4x8(vec4(tint, 1.0)));
}
#else

// The lights that reach this 8 x 8 (LIGHT): their box in steps of 1/64 m.
#define MOST_LIGHTS 256
shared ivec3 s_lo, s_hi;
shared uint s_found;
shared uint s_near[MOST_LIGHTS];

float chance(uvec3 p) {  // 0 to 1
	uint h = p.x * 0x85EBCA77u ^ p.y * 0x165667B1u ^ p.z * 0xC2B2AE3Du;
	h ^= h >> 15u;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12u;
	h *= 0x297A2D39u;
	h ^= h >> 15u;
	return float(h >> 8u) / 16777216.0;
}

// The light that comes through to `rel` by a ray: 0 to 1 a colour.
vec3 ray_light(vec3 rel, vec3 n, uint code, int L, vec3 way, float dist) {
	// A coarser ring's voxels (ground still on its way) may stand where the lamp is.
	g_ray_end = dist - pc.cam_frac.w * (L == 0 ? 0.1 : 2.0 * float(1 << L));
#ifdef GLASS
	g_glass_tau = vec3(0.0);  // the light before this one went through other glass
#endif
	if (g_ray_end <= 0.0) {
		return vec3(1.0);
	}
	if (ground_in_the_way(rel, n, code, way) || piece_in_the_way(rel, n, way)) {
		return vec3(0.0);
	}
#ifdef GLASS
	return glass_left();
#else
	return vec3(1.0);
#endif
}

void main() {
	const ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if ((pc.flags & FLAG_ADD) != 0u) {
		if (px.x >= pc.size.x || px.y >= pc.size.y) {
			return;
		}
		vec3 more = imageLoad(lamp_image, px).rgb;
		if ((pc.flags & FLAG_ADD_SUN) != 0u) {
			more += imageLoad(in_sun, px).rgb;
		}
		if (any(greaterThan(more, vec3(0.0)))) {
			const vec4 c = imageLoad(out_color, px);
			imageStore(out_color, px, vec4(c.rgb + more, c.a));
		}
		return;
	}
	const bool inside = px.x < pc.size.x && px.y < pc.size.y;
	const float depth = inside ? imageLoad(in_depth, px).r : 0.0;
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, max(depth, 1e-9), 1.0);
	const vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
	const uint me = gl_LocalInvocationIndex;
	if (me == 0u) {
		s_lo = ivec3(0x7FFFFFFF);
		s_hi = ivec3(-0x7FFFFFFF);
		s_found = 0u;
	}
	barrier();
	const float away = length(rel);
	if (depth > 0.0 && away < 20000.0) {
		const ivec3 q = ivec3(floor(rel * 64.0));
		atomicMin(s_lo.x, q.x);
		atomicMin(s_lo.y, q.y);
		atomicMin(s_lo.z, q.z);
		atomicMax(s_hi.x, q.x + 1);
		atomicMax(s_hi.y, q.y + 1);
		atomicMax(s_hi.z, q.z + 1);
	}
	barrier();
	const uint count = min(pc.many.x, uint(MOST_LIGHTS));
	if (s_lo.x <= s_hi.x) {
		const vec3 lo = vec3(s_lo) / 64.0, hi = vec3(s_hi) / 64.0;
		const vec3 mid = (lo + hi) * 0.5;
		const float ball = length(hi - lo) * 0.5;
		for (uint i = me; i < count; i += 64u) {
			const Light it = lights[i];
			const vec3 off = clamp(it.at.xyz, lo, hi) - it.at.xyz;
			bool near = dot(off, off) < it.at.w * it.at.w;
			if (near && it.way.w > -1.0) {  // the beam's cone against the ball round the box
				const vec3 to = mid - it.at.xyz;
				const float along = dot(to, it.way.xyz), aside = sqrt(max(dot(to, to) - along * along, 0.0));
				const float sine = sqrt(1.0 - it.way.w * it.way.w);
				near = aside * it.way.w - along * sine < ball && along > -ball;
			}
			if (near) {
				s_near[atomicAdd(s_found, 1u)] = i;
			}
		}
	}
	barrier();
	if (!inside) {
		return;
	}
	if (depth <= 0.0 || s_found == 0u) {
		imageStore(lamp_image, px, vec4(0.0));
		imageStore(fall_image, px, vec4(0.0));
		return;
	}
	const vec4 normal = imageLoad(in_normal, px);
	const vec3 n = normalize(normal.xyz * 2.0 - 1.0);
	const uint code = uint(round(normal.a * 255.0));
#ifdef PLANET
	const int L = code == 255u ? 0 : int(code & 7u);
#else
	const int L = code == 255u ? 0 : int(code);
#endif
	vec3 falls = vec3(0.0);
	// The strongest lights on this pixel, in order; one of the rest, picked by chance.
	const int KEPT = RAYS + MAPPED;
	float best[KEPT];
	uint which[KEPT];
	int kept = 0;
	float rest = 0.0, rest_one = 0.0;
	uint rest_which = 0u;
	const bool shadows = (pc.flags & FLAG_SHADOWS) != 0u;
	for (uint k = 0u; k < s_found; k++) {
		uint i = s_near[k];
		const Light it = lights[i];
		vec3 way;
		float dist;
		const float strong = light_strength(it, rel, way, dist);
		if (strong <= 0.0) {
			continue;
		}
		const float slope = dot(n, way);
		falls += it.colour.rgb * (strong * FILL * (slope * 0.5 + 0.5));
		if (slope <= 0.0) {
			continue;
		}
		float w = strong * slope * light_bright(it);
		if (shadows && FILL == 0.0 && w <= 0.0004) {
			continue;  // (too little to see, and no ray is asked for it)
		}
		if (!shadows || (w <= 0.002 && FILL > 0.0)) {
			falls += it.colour.rgb * (strong * slope * (1.0 - FILL));
			continue;
		}
		for (int j = 0; j < kept; j++) {
			if (w > best[j]) {
				const float a = best[j];
				const uint b = which[j];
				best[j] = w;
				which[j] = i;
				w = a;
				i = b;
			}
		}
		if (kept < KEPT) {
			best[kept] = w;
			which[kept] = i;
			kept++;
		} else {
			rest += w;
			if (chance(uvec3(px, pc.many.y * 311u + k)) * rest < w) {
				rest_which = i;
				rest_one = w;
			}
		}
	}
	// The more lights, the less one shadow shows: three rays for three, two for some more, one in a crowd.
	const uint rays = min(pc.many.z, kept <= RAYS ? uint(RAYS) : kept < KEPT ? 2u : 1u);
	const float noise = fract(blue_noise(px) + float(pc.many.y & 255u) * 0.618034);
	const bool far = away > mix(MAPS_FROM, MAPS_ONLY, noise);
	for (int j = 0; j < kept + 1; j++) {
		if (j == kept && rest <= 0.0) {
			break;
		}
		const bool by_chance = j == kept;
		const Light it = lights[by_chance ? rest_which : which[j]];
		vec3 way;
		float dist;
		const float strong = light_strength(it, rel, way, dist);
		vec3 through = vec3(0.0);
		bool ray = true;
#ifdef SHADOW_MAPS
		const bool mapped = it.core.y > 0.0;
		ray = uint(j) < rays && !by_chance && (!far || it.core.w > 0.0) && (best[j] > FAINT * best[0] || !mapped);
		if (!ray) {
			// (None yet: a light too many, or come just now. Far off it shines through, near by it waits.)
			through = mapped ? map_light(it, rel, n) : (far ? vec3(1.0) : vec3(0.0));
		}
#endif
		if (ray) {
			through = ray_light(rel, n, code, L, way, dist);
		}
		falls += it.colour.rgb * through * (strong * max(dot(n, way), 0.0) * (1.0 - FILL) * (by_chance ? rest / rest_one : 1.0));
	}
	imageStore(fall_image, px, vec4(falls, 0.0));
	if (falls.r + falls.g + falls.b <= 0.0) {
		imageStore(lamp_image, px, vec4(0.0));
		return;
	}

	// The voxel's own colour, from its ambient light (voxel_rings_march.glsl, voxel_planet_march.glsl). A loose piece's too.
#ifdef PLANET
	const vec3 up = normalize(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel);
#else
	const vec3 up = vec3(0.0, 1.0, 0.0);
#endif
	const vec3 ambient = mix(pc.ground_color.rgb, pc.sky_color.rgb, dot(n, up) * 0.5 + 0.5);
	vec3 color = imageLoad(out_color, px).rgb;
	float clear = 1.0;  // what the fog leaves (its sun scatter, at most 0.001 so near, not counted)
	if ((pc.flags & FLAG_FOGGED) != 0u && (scene.data.flags & 16u) != 0u) {  // SCENE_DATA_FLAGS_USE_FOG
		clear = exp(min(0.0, -length(rel) * scene.data.fog_density));
		if (abs(scene.data.fog_height_density) >= 0.0001) {
			const float y = scene_mat3x4(scene.data.inv_view_matrix)[3].y + rel.y;
			clear = min(clear, exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
		}
		color -= scene.data.fog_light_color * (1.0 - clear);
	}
	const vec3 albedo = clamp(color / max(ambient * clear, vec3(1e-4)), 0.0, 1.0);
	imageStore(lamp_image, px, vec4(albedo * falls * clear, 0.0));
}
#endif
