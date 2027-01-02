#[compute]
#version 450

// The sky pass (Docs/Handoff-Lighting.md step 3): how much of the open sky each voxel face sees. It runs before the
// ambient pass (voxel_ambient.glsl), which darkens the ambient light by it.
//
// Two dispatches, at half the width and height:
// - TRACE: a ray from one pixel of each 2 x 2 (another of them each time; every other frame, by tiles, once a face
//   has a few) into the half dome over its face, denser
//   towards its middle as the light falls on it, through the rings and the loose pieces as far as they go
//   (light_ray.glslinc). It meets something or it does not. That is averaged over the frames, here and not by FSR2,
//   which cannot smooth a picture that is all noise: each texel looks up what was found for its own face
//   (surface_id: the very plane) where that was last frame, if it was there (was_there.glslinc).
// - SOFT: what the texels around on the same face found, together.
// BOUNCE (the planet, setting bounce_light): a ray that meets ground looks from there to the sun; what the sun lights
// throws its colour back. Averaged and smoothed with the open sky, in images of its own, as a share of the ambient light
// this face would have in the open, so the ambient pass needs no colours. What the lamps light throws theirs back too, looked
// for from the lamps' side (lamps_thrown): their shadow maps (lights.glslinc) say where their light falls. (Looked for by the
// rays into the half dome, a flashlight's small bright spot was met by one ray in many: grain that swam as the player moved.)
// The sun's spots in caves the same way, from its map (sun_map.glslinc; sun_thrown): met by chance, they stood as blots of light on the walls.
// And the sky's own light goes on from the ground a ray meets (sky_back), or caves went black two steps inside their mouths.
// Near what was just dug or built the average starts nearly afresh (pc.changed). Where light changes otherwise (a piece
// falls), a second, quick average runs away from the long one, and the long one starts again.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"
#ifdef PLANET
#include "planet.glslinc"
#endif

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(r32f, set = 0, binding = 1) uniform restrict readonly image2D in_depth;
layout(rgba8, set = 0, binding = 2) uniform restrict readonly image2D in_normal;
layout(rg16f, set = 0, binding = 3) uniform restrict readonly image2D in_velocity;
// (32 bits: 16-bit floats, rounded down at every step of a 48-ray average, sank by 0.02 in some hundred frames.)
// The averages: the long one, the quick one, the rays in the long one, the face (surface_id).
layout(rgba32f, set = 0, binding = 4) uniform restrict image2D sky_now;
layout(rgba32f, set = 0, binding = 7) uniform restrict readonly image2D sky_before;
layout(rg16f, set = 0, binding = 8) uniform restrict writeonly image2D sky_soft;  // open sky, the face

layout(r32f, set = 0, binding = 9) uniform restrict readonly image2D in_prev_depth;
#ifdef BOUNCE
layout(rgba32f, set = 0, binding = 10) uniform restrict image2D bounce_now;
layout(rgba32f, set = 0, binding = 11) uniform restrict readonly image2D bounce_before;
layout(rgba16f, set = 0, binding = 12) uniform restrict writeonly image2D bounce_soft;
layout(set = 0, binding = 13, std140) uniform DayLight {  // VoxelRenderer::run_sky
	vec4 sun_dir;
	vec4 sun_color;
	vec4 sky_color;
	vec4 ground_color;  // w: dark_eyes
	uvec4 lamps;  // how many lights there are (lights.glslinc); the most rays in the light's average, 0: as the sky's
} light;
#define LIGHTS_BINDING 14
#define MAPS_BINDING 15
#define SHADOW_MAPS
#include "lights.glslinc"
#define SUN_MAP_BINDING 16
#include "sun_map.glslinc"
#include "dark_eyes.glslinc"
#define RAY_KEEP
#define RING_VALUES
#endif

#ifdef PLANET
#define CELLS_BINDING 17
#include "light_cells.glslinc"
#define CELL_FRAMES 100.0  // in a cell's mean of light thrown back
#endif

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

// VoxelRenderer::run_sky, SkyPush.
layout(push_constant, std430) uniform Params {
	ivec4 cam;      // camera position in level-0 voxels, floored; w = ring count
	vec4 cam_frac;  // camera position minus cam (level-0 voxels); w = voxel size (m)
	vec4 chart;     // PLANET: the rings' chart, a rotation quaternion
	ivec2 size;     // of the whole picture
	uint frame;
	uint objects;   // loose pieces in objects[]
	uint before;    // 1: sky_before is last frame's
	uint soft;      // 0: TRACE, 1: SOFT, 2 (between them): CELLS
	uint rays;      // the most rays in the long average
	uint pad;
	vec4 changed;   // the middle of what was dug or built just now, level-0 voxels from cam; w: how far round it, 0: nothing
} pc;

#define SLOTS_PER_RING 4096u
#define HEIGHTS_PER_RING 4369u
#define WALK_SUN
// The longest rays set the pass's time, and few are that long. One that has come so many steps without an answer is not
// counted: the share stays what it is with every ray walked to its end. (Counted as open, valleys got 0.1 too light.)
#ifdef GLASS
#define RAY_CAP 128u  // glass is gone through voxel by voxel: ground beside a big ball of it was too light at 64
#else
#define RAY_CAP 64u
#endif
#define RAY_LOST
#include "object_grid.glslinc"
#include "blue_noise.glslinc"
#include "light_ray.glslinc"
#include "ring_cells.glslinc"
#include "surface.glslinc"
#include "was_there.glslinc"

#define QUICK_RAYS 6.0  // in the quick average
#define DUG_RAYS 5.0    // left in the long one near what was just dug
#define SURE_RAYS 8.0   // in the long one: from here on a face gets a ray every other frame

ivec2 half_size() {
	return (pc.size + 1) / 2;
}

vec4 before_at(ivec2 q) {
	return imageLoad(sky_before, clamp(q, ivec2(0), half_size() - 1));
}

#ifdef BOUNCE
vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), greaterThan(c, vec3(0.04045)));
}

// The light of the day where `up` is (voxel_planet_march.glsl).
float day_at(vec3 up) {
	return smoothstep(-0.12, 0.05, dot(up, light.sun_dir.xyz));
}

#define LAMPS_ASKED 24u
#define THROWN_ON 1.6  // what is thrown back is thrown on again and again, in a cave most of all: not followed, but counted

#define SPOTS 12  // places the lamps light, looked at for each texel

// A place on a lamp's map: where its light falls there, metres from the camera.
vec3 map_spot(Light it, int slot, ivec2 q, out float dist) {
	q = clamp(q, ivec2(0), ivec2(MAP_EDGE - 1));
	dist = unpackHalf2x16(maps[slot * MAP_EDGE * MAP_EDGE + q.y * MAP_EDGE + q.x].x).x;
	return it.at.xyz + map_way(it, (vec2(q) + 0.5) / float(MAP_EDGE)) * dist;
}

// Of what a place throws back, so much comes by other walls, from everywhere: a face turned away from it is not black.
// (From all round: right at the spot no more than a metre off. Or the ground just behind a flashlight shone.)
#define ROUND 0.07
#define ROUND_M2 0.8

// What the places the lamps light send to the face at `rel`, normal n, as light that falls there. Each of SPOTS places, spread
// evenly over a lamp's light, is a small light itself; one of them, the likelier the more it gives, is asked whether it is in
// sight, and what colour it has. `at`: 0 to 1, by chance.
vec3 lamps_thrown(vec3 rel, vec3 n, vec3 at, float round_) {
	const uint count = min(light.lamps.x, LAMPS_ASKED);
	float upto[LAMPS_ASKED];
	float all_w = 0.0;
	for (uint i = 0u; i < count; i++) {
		const Light it = lights[i];
		const float d = length(it.at.xyz - rel);
		all_w += it.core.y > 0.0 && d < 2.0 * it.at.w ? light_bright(it) / (1.0 + d * d * 0.05) : 0.0;
		upto[i] = all_w;
	}
	if (all_w <= 0.0) {
		return vec3(0.0);
	}
	const vec3 from = rel + n * 0.05;
	float sum = 0.0, one = 0.0;
	vec3 colour = vec3(0.0), spot = vec3(0.0);
	float pick = at.z;
	bool aside = false;  // the chosen one is behind the face: asked from a little way out
	for (int s = 0; s < SPOTS; s++) {
		const float u = (float(s) + at.z) / float(SPOTS) * all_w;
		uint i = 0u;
		while (i + 1u < count && upto[i] <= u) {
			i++;
		}
		const Light it = lights[i];
		const float share = (upto[i] - (i > 0u ? upto[i - 1u] : 0.0)) / all_w;
		if (share <= 0.0) {
			continue;
		}
		const int slot = int(it.core.y) - 1;
		const ivec2 q = ivec2(fract(at.xy + float(s) * vec2(0.7548776662, 0.5698402910)) * float(MAP_EDGE));
		float dist, da, db;
		const vec3 p = map_spot(it, slot, q, dist);
		if (dist >= it.at.w || dist < 0.02) {
			continue;  // nothing there in its reach
		}
		vec3 way;
		float d2;
		const float strong = light_strength(it, p, way, d2);
		vec3 to = p - from;
		const float r2 = max(dot(to, to), 1e-4);
		to /= sqrt(r2);
		const float here = dot(n, to);
		if (strong <= 0.0) {
			continue;
		}
		// The ground's slope there, by the places a little to the sides.
		const ivec2 step_q = ivec2(q.x < MAP_EDGE - 4 ? 3 : -3, q.y < MAP_EDGE - 4 ? 3 : -3);
		vec3 slope = cross(map_spot(it, slot, q + ivec2(step_q.x, 0), da) - p, map_spot(it, slot, q + ivec2(0, step_q.y), db) - p);
		slope = abs(da - dist) + abs(db - dist) < 0.6 * dist && dot(slope, slope) > 1e-12 ? normalize(slope) : way;
		slope = dot(slope, way) < 0.0 ? -slope : slope;
		const float there = max(-dot(slope, to), 0.0);
		// The light in the map's texel: its solid angle (an octahedron's faces, or the plane the beam meets), by the area it falls on.
		const bool beam = it.way.w > -1.0;
		const vec3 d = -way;
		const float flat_way = beam ? dot(d, it.way.xyz) : abs(d.x) + abs(d.y) + abs(d.z);
		const float angle = 4.0 * (beam ? it.core.z * it.core.z : 1.0) * flat_way * flat_way * flat_way;
		// (The lamp's whole light, however near: light_strength stops growing near the lamp, where the spot it lights grows small.)
		const float gives = strong * (dist * dist + it.colour.w * it.colour.w) * angle * (max(here, 0.0) * there / (r2 + 0.1) + round_ / (r2 + ROUND_M2)) / 3.14159265 / share;
		const float w = gives * light_bright(it);
		if (w <= 0.0) {
			continue;
		}
		sum += w;
		const float take = w / sum;
		if (pick < take) {
			aside = here < 0.05;
			pick /= take;
			one = w;
			spot = p;
			const uvec2 t = maps[slot * MAP_EDGE * MAP_EDGE + q.y * MAP_EDGE + q.x];
			const vec3 tint = unpackUnorm4x8(t.y).rgb;
			colour = it.colour.rgb / light_bright(it) * (unpackHalf2x16(t.x).y < dist ? tint * tint : vec3(1.0));
		} else {
			pick = (pick - take) / (1.0 - take);
		}
	}
	if (one <= 0.0 || sum / float(SPOTS) < 1e-5) {
		return vec3(0.0);
	}
	const vec3 eye = aside ? from + n * 0.6 : from;
	const vec3 to = spot - eye;
	const float dist = max(length(to), 1e-3);
	vec3 albedo = vec3(0.25);
	if (ground_in_the_way(eye, n, 255u, to / dist)) {
		if (g_hit.t < dist - 0.25 - 0.03 * dist) {
			return vec3(0.0);
		}
		albedo = srgb_to_linear(value_rgb(ring_value(g_hit.level, g_hit.cell)));
	}
	return colour * albedo * (sum / float(SPOTS) * THROWN_ON);
}

// Rays (thrown_back) look for the spots nearer than this, where they are big; sun_thrown for the others.
float sun_near() {
	return clamp(sqrt(float(sun_count) * 0.03), 0.6, 10.0);
}

// What the sun's spots in caves (the map's list) send to the face at `rel`, as lamps_thrown.
#define SUN_SPOTS 10
vec3 sun_thrown(vec3 rel, vec3 n, vec3 at, float round_) {
	if (sun_mid.w <= 0.0 || sun_count == 0u) {
		return vec3(0.0);
	}
	const vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	const uint count = min(sun_count, uint(SUN_LIST));
	const float least = sun_near();
	const vec3 from = rel + n * 0.05;
	float sum = 0.0, one = 0.0, pick = at.z;
	vec3 tint = vec3(1.0), spot = vec3(0.0);
	bool aside = false;
	for (int s = 0; s < SUN_SPOTS; s++) {
		const uint w2 = sun_list[min(uint(fract(at.x + (float(s) + at.y) / float(SUN_SPOTS)) * float(count)), count - 1u)];
		const ivec2 q = ivec2(w2 & 0xFFFFu, w2 >> 16);
		const uvec2 t = sun_texels[q.y * SUN_EDGE + q.x];
		const vec2 d = unpackHalf2x16(t.x);
		const vec3 p = sun_start(q) - sun_way.xyz * d.x - cam;
		vec3 to = p - from;
		const float r2 = dot(to, to);
		if (r2 < least * least) {
			continue;
		}
		to /= sqrt(r2);
		const float here = dot(n, to);
		// The ground's slope there.
		const float dx = unpackHalf2x16(sun_texels[q.y * SUN_EDGE + min(q.x + 2, SUN_EDGE - 1)].x).x - d.x, dy = unpackHalf2x16(sun_texels[min(q.y + 2, SUN_EDGE - 1) * SUN_EDGE + q.x].x).x - d.x;
		const vec3 slope = abs(dx) + abs(dy) < 6.0 ? normalize(sun_way.xyz + (sun_side.xyz * dx + sun_up.xyz * dy) / (2.0 * SUN_TEXEL)) : sun_way.xyz;
		const float w = max(here, 0.0) * max(-dot(slope, to), 0.0) / r2 + round_ / (r2 + ROUND_M2);
		sum += w;
		const float take = w / sum;
		if (pick < take) {
			pick /= take;
			aside = here < 0.05;
			one = w;
			spot = p;
			const vec3 c = unpackUnorm4x8(t.y).rgb;
			tint = d.y < d.x ? c * c : vec3(1.0);
		} else {
			pick = (pick - take) / (1.0 - take);
		}
	}
	if (one <= 0.0) {
		return vec3(0.0);
	}
	const vec3 eye = aside ? from + n * 0.6 : from;
	const vec3 to = spot - eye;
	const float dist = max(length(to), 1e-3);
	vec3 albedo = vec3(0.25);
	if (ground_in_the_way(eye, n, 255u, to / dist)) {
		if (g_hit.t < dist - 0.35 - 0.03 * dist) {
			return vec3(0.0);
		}
		albedo = srgb_to_linear(value_rgb(ring_value(g_hit.level, g_hit.cell)));
	}
	const vec3 sun = light.sun_color.rgb * day_at(normalize(cam + spot));
	return sun * tint * albedo * (sum / float(SUN_SPOTS) * float(sun_count) * SUN_TEXEL * SUN_TEXEL / 3.14159265 * THROWN_ON);
}

// Light that falls on a face at `rel`, normal n, over the ambient light it would have in the open.
vec3 as_share(vec3 falls, vec3 rel, vec3 n) {
	const vec3 up = normalize(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel);
	const vec3 ambient = mix(light.ground_color.rgb, light.sky_color.rgb, dot(n, up) * 0.5 + 0.5) * (0.15 + 0.85 * day_at(up));
	return falls / max(ambient, vec3(0.0005));
}

// What the ray `way` met sends back of the sun, over the ambient light of the face it left (at `rel`, normal n).
vec3 thrown_back(vec3 rel, vec3 n, vec3 way, vec2 by) {
	if (!g_hit.hit) {
		return vec3(0.0);  // a loose piece: too small to matter
	}
	const Hit h = g_hit;
	const vec3 cam = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
	const vec3 p = g_from + way * h.t;
	const vec3 hn = hit_normal(h, cam + p);
#ifdef GLASS
	const vec3 through = glass_left();
#endif
	vec3 falls = vec3(0.0);
	const uint code = uint(h.level | (h.axis << 3) | (h.side > 0 ? 32 : 0));
	const float lit = dot(hn, light.sun_dir.xyz) * day_at(normalize(cam + p));
	if (lit > 0.0) {
		vec3 at;
		if (sun_place(cam + p + hn * 0.3, at)) {  // (the map knows: no ray)
			const bool listed = unpackUnorm4x8(sun_texels[int(at.y) * SUN_EDGE + int(at.x)].y).a > 0.5;
			falls += listed && h.t >= sun_near() ? vec3(0.0) : sun_comes(at, 0.25) * light.sun_color.rgb * lit;
		} else if (!ground_in_the_way(p, hn, code, light.sun_dir.xyz) && !piece_in_the_way(p, hn, light.sun_dir.xyz)) {
#ifdef GLASS
			falls += glass_left() * light.sun_color.rgb * lit;  // (glass from there to the sun)
#else
			falls += light.sun_color.rgb * lit;
#endif
		}
	}
	// The sky over that ground, by one ray more. What is thrown on again and again is not followed, but counted.
	{
		const float a = 6.28318531 * by.x;
		const vec3 side = normalize(cross(hn, abs(hn.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
		const vec3 up_way = normalize(sqrt(by.y) * (cos(a) * side + sin(a) * cross(hn, side)) + sqrt(max(1.0 - by.y, 1e-4)) * hn);
		if (!ground_in_the_way(p, hn, code, up_way) && !g_lost) {
			const vec3 up = normalize(cam + p);
			vec3 sky = mix(light.ground_color.rgb, light.sky_color.rgb, dot(hn, up) * 0.5 + 0.5) * (0.15 + 0.85 * day_at(up)) * 1.35;
#ifdef GLASS
			sky *= glass_left();
#endif
			falls += sky;
		}
	}
	if (falls == vec3(0.0)) {
		return vec3(0.0);
	}
	vec3 albedo = srgb_to_linear(value_rgb(ring_value(h.level, h.cell)));
#ifdef GLASS
	albedo *= through;  // (glass on the way to the ground)
#endif
	return as_share(albedo * falls, rel, n);
}
#endif

void trace(ivec2 h) {
	const uint turn = pc.frame >> 1u;
	const ivec2 px = min(h * 2 + ivec2((turn ^ (turn >> 1u)) & 1u, (turn >> 1u) & 1u), pc.size - 1);
	const float depth = imageLoad(in_depth, px).r;
	if (depth <= 0.0) {
		imageStore(sky_now, h, vec4(1.0, 1.0, 0.0, SURFACE_NONE));
#ifdef BOUNCE
		imageStore(bounce_now, h, vec4(0.0));
#endif
		return;
	}
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, depth, 1.0);
	const vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);  // metres from the camera
	const vec4 normal = imageLoad(in_normal, px);
	const vec3 n = normalize(normal.xyz * 2.0 - 1.0);
	const uint code = uint(round(normal.a * 255.0));
#ifdef PLANET
	pl_chart(pc.chart, g_N, g_U, g_V);
	g_cam = pc.cam.xyz;
	g_frac = pc.cam_frac.xyz;
#endif
	const Surface face = surface_at(rel, n, code);
	const float id = surface_id(face);
	const float wide = voxel_wide(length(rel));

	// What was found on this face before.
	vec4 old = vec4(0.0);
#ifdef BOUNCE
	vec3 thrown = vec3(0.0), thrown_around = vec3(0.0);
#endif
	float weights = 0.0;
	const vec2 motion = imageLoad(in_velocity, px).xy;
	if (pc.before != 0u && !is_new(px, depth, motion)) {
		const vec2 at = ((vec2(h) + 0.5) / vec2(half_size()) + motion) * vec2(half_size()) - 0.5;
		if (all(greaterThan(at, vec2(-1.0))) && all(lessThan(at, vec2(half_size())))) {
			const ivec2 base = ivec2(floor(at));
			const vec2 f = at - vec2(base);
			for (int j = 0; j < 2; j++) {
				for (int i = 0; i < 2; i++) {
					const vec4 t = before_at(base + ivec2(i, j));
					const float w = (i == 0 ? 1.0 - f.x : f.x) * (j == 0 ? 1.0 - f.y : f.y) * same_surface(id, t.a, wide);
					old += w * t;
#ifdef BOUNCE
					thrown += w * imageLoad(bounce_before, clamp(base + ivec2(i, j), ivec2(0), half_size() - 1)).rgb;
#endif
					weights += w;
				}
			}
			const ivec2 mid = ivec2(round(at));
			vec4 around = vec4(0.0);
			float all_w = 0.0;
			for (int j = -1; j <= 1; j++) {
				for (int i = -1; i <= 1; i++) {
					const vec4 t = before_at(mid + ivec2(i, j));
					const float w = same_surface(id, t.a, wide);
					around += w * t;
#ifdef BOUNCE
					thrown_around += w * imageLoad(bounce_before, clamp(mid + ivec2(i, j), ivec2(0), half_size() - 1)).rgb;
#endif
					all_w += w;
				}
			}
			if (weights < 0.1) {
#ifdef BOUNCE
				thrown = thrown_around;
#endif
				old = around;  // it shows another of its pixels now, a texel on
				weights = all_w;
			}
			if (weights > 0.1) {
				old /= weights;
#ifdef BOUNCE
				thrown /= weights;
#endif
				around /= max(all_w, 1e-4);
				// The two averages further apart around here than chance puts them: the light has changed.
				const float p = clamp(around.r, 0.0, 1.0);
				const float seen = all_w * 1.8 * QUICK_RAYS;
				const float chance = 8.0 / seen + 5.0 * sqrt(p * (1.0 - p) / seen);  // (few misses are not even about their middle)
				if (all_w > 2.0 && old.b >= SURE_RAYS && abs(around.r - around.g) > chance) {
					old.r = around.g;
					old.b = DUG_RAYS;
				}
			} else {
#ifdef BOUNCE
				thrown = vec3(0.0);
#endif
				old = vec4(0.0);
			}
		}
	}
	if (pc.changed.w > 0.0 && distance(face.piece < 0 ? vec3((face.cell << face.L) - pc.cam.xyz) : vec3(0.0), pc.changed.xyz) < pc.changed.w) {
		old.b = min(old.b, DUG_RAYS);
	}
	const ivec2 tile = h >> 3;
	float known = old.r;  // the sky this place sees
	bool swung = false;  // a light in the hand is on the move: what it lights throws back must keep up
	bool by_cells = false;  // (its light comes from the cells, which many texels feed: a ray of its own now and then is enough)
#ifdef PLANET
	const vec3 place = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel;
	const bool in_cells = face.piece < 0 && face.found && (old.r < 0.6 || old.b < 12.0);
	if (in_cells) {
		float sure;
		vec3 lamps;
		const vec4 c = cell_light(place, (code >> 3u) & 7u, length(rel), sure, lamps);
		known = mix(known, c.w, min(sure, 1.0));
		by_cells = sure >= 8.0 && c.w < 0.28;
	}
#endif
#ifdef BOUNCE
	imageStore(bounce_now, h, vec4(thrown, length(rel)));  // unless a ray adds to it, below
#endif
#ifdef BOUNCE
	swung = light.lamps.y > 0u && light.lamps.y < 5u;
	const bool lamps_on = light.lamps.y > 0u;
	const bool every = light.lamps.y > 0u && light.lamps.y < 10u;  // the light is changing: a ray every frame
#else
	const bool every = false, lamps_on = false;
#endif
	if (by_cells && !swung && ((uint(tile.x + 2 * tile.y) + pc.frame) & (every ? 1u : 3u)) != 0u) {
		// (One that had no ray yet has the cells' answer: without any it counted as open sky, and thin faces shone in the dark.)
		imageStore(sky_now, h, old.b >= 1.0 ? vec4(old.rgb, id) : vec4(known, known, 1.0, id));
		return;
	}
	if (!every && old.b >= SURE_RAYS && ((uint(tile.x + tile.y) ^ pc.frame) & 1u) != 0u) {
		imageStore(sky_now, h, vec4(old.rgb, id));
		return;
	}

	// Blue noise over the screen, each texel's own going on by the R2 sequence, as the soft sun's.
	// (By its own turns: every other point of the sequence is not even over the dome.)
	const float k = float((!every && old.b >= SURE_RAYS ? (by_cells ? pc.frame >> 2u : pc.frame >> 1u) : pc.frame) & 1023u);
	const float a = 6.28318531 * fract(blue_noise(h + ivec2(29, 37)) + k * 0.5698402910);
	const float r2 = fract(blue_noise(h) + k * 0.7548776662);
	const vec3 side = normalize(cross(n, abs(n.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
	const vec3 way = normalize(sqrt(r2) * (cos(a) * side + sin(a) * cross(n, side)) + sqrt(max(1.0 - r2, 1e-4)) * n);
	float open = ground_in_the_way(rel, n, code, way) || piece_in_the_way(rel, n, way) ? 0.0 : 1.0;
#ifdef GLASS
	if (open > 0.0) {
		open = dot(glass_left(), vec3(0.3, 0.5, 0.2));
	}
#endif
	if (open > 0.0 && g_lost) {
		imageStore(sky_now, h, vec4(old.rgb, id));  // a ray without an answer (nothing known yet: no rays in it)
		return;
	}

	const float rays = min(old.b + 1.0, float(pc.rays));
#ifdef BOUNCE
	// (In the dark what little comes is met by few rays: averaged over twice as many.)
	const float light_rays = light.lamps.y > 0u ? min(rays, float(light.lamps.y)) : rays >= float(pc.rays) && old.r < 0.1 ? 2.0 * rays : rays;
	const vec3 by = fract(vec3(blue_noise(h + ivec2(11, 53)), blue_noise(h + ivec2(47, 5)), blue_noise(h + ivec2(23, 31))) + k * vec3(0.8191725134, 0.6710436067, 0.5497004779));
	vec3 day = open > 0.0 ? vec3(0.0) : thrown_back(rel, n, way, by.xy), by_lamps = vec3(0.0);
	const float round_ = ROUND * (1.0 - smoothstep(0.05, 0.6, known));  // (under the open sky it goes off and does not come back)
	if (light.lamps.x > 0u) {
		by_lamps = as_share(lamps_thrown(rel, n, by, round_), rel, n);
	}
	day += as_share(sun_thrown(rel, n, by.yzx, round_), rel, n);
	const vec3 back = day * dark_eyes(known, light.ground_color.w) + by_lamps;  // (the cells keep it without: the eye is another a moment later)
	imageStore(bounce_now, h, vec4(mix(thrown, back, 1.0 / light_rays), length(rel)));
#endif
#ifdef PLANET
	if (in_cells) {
#ifdef BOUNCE
		cell_add(place, (code >> 3u) & 7u, length(rel), open, day, by_lamps, by.x);
#else
		cell_add(place, (code >> 3u) & 7u, length(rel), open, vec3(0.0), vec3(0.0), fract(r2 * 7.31));
#endif
	}
#endif
	imageStore(sky_now, h, vec4(mix(old.r, open, 1.0 / rays), mix(old.g, open, 1.0 / min(rays, QUICK_RAYS)), rays, id));
}

void soften(ivec2 h) {
	const vec4 here = imageLoad(sky_now, h);
	if (here.a < 0.0) {
		imageStore(sky_soft, h, vec4(1.0, SURFACE_NONE, 0.0, 0.0));
#ifdef BOUNCE
		imageStore(bounce_soft, h, vec4(0.0));
#endif
		return;
	}
	const ivec2 px = min(h * 2, pc.size - 1);
	const vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	const vec4 v = scene.data.inv_projection_matrix * vec4(ndc, max(imageLoad(in_depth, px).r, 1e-6), 1.0);
	const float wide = voxel_wide(length(v.xyz / v.w));
	const float narrow = mix(0.08, 0.8, clamp(here.b / float(pc.rays), 0.0, 1.0));  // the more it knows itself, the less it asks
	const int apart = here.b < 6.0 ? 3 : here.b < 16.0 ? 2 : 1;  // and the wider it asks: a face just come into view
	float sum = 0.0, weights = 0.0;
#ifdef BOUNCE
	vec3 thrown = vec3(0.0);
	float thrown_w = 0.0;
	const float far = imageLoad(bounce_now, h).a;
	const float spread = mix(3.0, 1.0, smoothstep(0.02, 0.2, here.r));  // wider in the dark, or it stands in blots on a cave's walls
	const float turn = 6.28318531 * blue_noise(h + ivec2(3, 19));
	const mat2 turned = spread > 1.5 ? mat2(cos(turn), sin(turn), -sin(turn), cos(turn)) : mat2(1.0);
#endif
	for (int j = -2; j <= 2; j++) {
		for (int i = -2; i <= 2; i++) {
			const ivec2 q = clamp(h + ivec2(i, j) * apart, ivec2(0), half_size() - 1);
			const vec4 t = imageLoad(sky_now, q);
			const float w = same_surface(here.a, t.a, wide) * exp(-narrow * float(i * i + j * j)) * t.b;
			sum += w * t.r;
			weights += w;
#ifdef BOUNCE
			// Light thrown back changes little from one step of the ground to the next: of every face that looks the same way near by.
			const ivec2 bq = clamp(h + ivec2(round(turned * (vec2(i, j) * max(float(apart), spread)))), ivec2(0), half_size() - 1);
			const vec4 b = imageLoad(bounce_now, bq), bt = imageLoad(sky_now, bq);
			const float e = (b.a - far) / (0.04 * far + 0.1);
			const float bw = bt.a >= 0.0 && (int(bt.a) >> 8) == (int(here.a) >> 8) ? exp(-0.12 * float(i * i + j * j)) * max(bt.b, 1.0) / (1.0 + e * e * e * e) : 0.0;
			thrown += bw * b.rgb;
			thrown_w += bw;
#endif
		}
	}
#ifdef BOUNCE
	thrown = thrown_w > 0.0 ? thrown / thrown_w : vec3(0.0);
#endif
	float open = weights > 0.0 ? sum / weights : 1.0;
#ifdef PLANET
	// In the dark by the cells (light_cells.glslinc): what one texel's rays found is all chance there.
	if (weights > 0.0 && open < 0.75 && here.a < 1536.0) {
		const vec3 rel = mat3(scene_mat3x4(scene.data.inv_view_matrix)) * (v.xyz / v.w);
		const uint looks = uint(here.a) >> 8u;  // (the face the texel was traced for: the pixel at px may show another)
		float sure;
		vec3 lamps;
		const vec4 c = cell_light(scene_mat3x4(scene.data.inv_view_matrix)[3].xyz + rel, (looks >> 1u) | ((looks & 1u) << 2u), length(rel), sure, lamps);
		sure = min(sure, 1.0) * (1.0 - smoothstep(0.3, 0.5, c.w));
		open = mix(open, c.w, sure);
#ifdef BOUNCE
		thrown = mix(thrown, c.rgb * dark_eyes(c.w, light.ground_color.w) + lamps, sure);
#endif
	}
#endif
#ifdef BOUNCE
	imageStore(bounce_soft, h, vec4(thrown, 0.0));
#endif
	imageStore(sky_soft, h, weights > 0.0 ? vec4(open, here.a, 0.0, 0.0) : vec4(1.0, SURFACE_NONE, 0.0, 0.0));
}

void main() {
	const ivec2 h = ivec2(gl_GlobalInvocationID.xy);
#ifdef PLANET
	if (pc.soft == 2u) {  // 512 x 256 of them
		float lamp_frames = 0.0;
#ifdef BOUNCE
		// (In the hand on the move; put down or out just now; in the hand, still; all put down.)
		lamp_frames = light.lamps.x == 0u ? 0.0 : light.lamps.y == 0u ? 60.0 : light.lamps.y < 5u ? 0.5 : light.lamps.y < 10u ? 2.0 : 10.0;
#endif
		cell_settle(uint(h.y) * 512u + uint(h.x), pc.frame, CELL_FRAMES, lamp_frames);
		return;
	}
#endif
	if (any(greaterThanEqual(h, half_size()))) {
		return;
	}
	if (pc.soft == 0u) {
		trace(h);
	} else {
		soften(h);
	}
}
