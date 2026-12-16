#[compute]
#version 450

// The water pass (Docs/WaterPlan.md step 2, 3.4; PerfAndVisuals V15): ring-0 water drawn over the
// ring march's output (after the objects pass, before the composite). Per pixel a 2D DDA walks the
// water columns (column_vox level-0 voxels wide) along the ray in x and z, a dry tile (64 x 64 voxels)
// in one step; the first column whose water box the ray enters before what the march wrote (its
// depth: terrain or a body) is the water's surface. There the pixel is the terrain seen through the
// water (tinted by the depth travelled in it, absorption) mixed with the sky by fresnel, animated
// normals on top faces and a sun glint, then fogged as the march fogs. Depth, normal and velocity
// become the water surface's, so TAA and the upscaler see it (it does not move: velocity is the
// camera's, as for terrain).
//
// Buffers (layout authority: core/gpu_layout.h, "Water"):
//   tiles[256] uvec4 {tx, tz, flags (bit 0: water), column_vox}, slot (tx & 15) + 16 * (tz & 15);
//   cols: WATER_SLOT_UINTS uints per slot, column (lx, lz) at (lz * n + lx) * 2, two spans, each
//         bits 0-19 bottom (signed), 20-29 depth, 30-31 kind; 0 = none.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "scene_data.glslinc"

layout(set = 0, binding = 0, std140) uniform SceneDataBlock {
	SceneData data;
	SceneData prev_data;
} scene;

layout(rgba16f, set = 0, binding = 1) uniform restrict image2D out_color;
layout(r32f, set = 0, binding = 2) uniform restrict image2D out_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D out_normal;
layout(rg16f, set = 0, binding = 4) uniform restrict writeonly image2D out_velocity;
layout(set = 0, binding = 5, std430) restrict readonly buffer Tiles { uvec4 tiles[]; };
layout(set = 0, binding = 6, std430) restrict readonly buffer Cols { uint cols[]; };

#define WATER_SLOT_UINTS 2048u  // gpu_layout.h WATER_SLOT_UINTS

layout(push_constant, std430) uniform Params {
	ivec4 cam;           // camera position in level-0 voxels, floored; w = column_vox
	vec4 cam_frac;       // camera position minus cam; w = voxel size (m)
	vec4 sun_dir;        // towards the sun; w = time (s)
	vec4 sun_color;      // w: unused
	vec4 sky_color;      // ambient from above; w = debug view
	vec4 ground_color;   // ambient from below; w = how far water is looked for (level-0 voxels)
	ivec2 size;
	uint frame;
	uint flags;
} pc;

#define DEBUG_SHADED 0
#define DEBUG_NORMALS 2
#define DEBUG_DEPTH 3

int floor_div(int a, int b) {
	return a >= 0 ? a / b : -((-a + b - 1) / b);
}

// The water box of span `s` in column `col` (absolute column coords), camera-relative level-0 voxels.
// Returns the entry t (or a large value) and the entry face's axis.
float span_hit(vec3 o, vec3 inv_d, vec3 d, ivec2 col, int C, uint s, out int axis, out float t_exit) {
	int bottom = int(s << 12) >> 12;  // sign-extend bits 0-19
	int depth = int((s >> 20u) & 0x3FFu);
	vec3 lo = vec3(float(col.x * C - pc.cam.x), float(bottom - pc.cam.y), float(col.y * C - pc.cam.z));
	vec3 hi = lo + vec3(float(C), float(depth), float(C));
	vec3 t0 = (lo - o) * inv_d;
	vec3 t1 = (hi - o) * inv_d;
	vec3 tn = min(t0, t1);
	vec3 tf = max(t0, t1);
	float enter = max(max(tn.x, tn.y), tn.z);
	t_exit = min(min(tf.x, tf.y), tf.z);
	axis = (tn.x >= tn.y && tn.x >= tn.z) ? 0 : ((tn.y >= tn.z) ? 1 : 2);
	return enter <= t_exit ? enter : 1e30;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.size.x || px.y >= pc.size.y) {
		return;
	}
	mat4 proj = scene.data.projection_matrix;
	mat4 inv_proj = scene.data.inv_projection_matrix;
	mat3 inv_rot = mat3(scene_mat3x4(scene.data.inv_view_matrix));
	mat3 rot = mat3(scene_mat3x4(scene.data.view_matrix));
	vec2 ndc = (vec2(px) + 0.5) / vec2(pc.size) * 2.0 - 1.0;
	vec4 pn = inv_proj * vec4(ndc, 1.0, 1.0);
	vec4 pm = inv_proj * vec4(ndc, 0.5, 1.0);
	vec3 vn = pn.xyz / pn.w;
	vec3 vm = pm.xyz / pm.w;
	vec3 rd = normalize(inv_rot * (vm - vn));
	float vs = pc.cam_frac.w;
	vec3 o = pc.cam_frac.xyz + (inv_rot * vn) / vs;

	// What the march (and the objects pass) wrote: its distance along this ray.
	float max_t = pc.ground_color.w;
	float dz = imageLoad(out_depth, px).r;
	float t_end = max_t;
	if (dz > 1e-6) {
		vec4 pv = inv_proj * vec4(ndc, dz, 1.0);
		t_end = min((length(pv.xyz / pv.w) - length(vn)) / vs, max_t);
	}

	// 2D DDA over columns of C voxels, camera-relative: column = q + floor((p.xz + r) / C).
	int C = pc.cam.w;
	int n = 64 / C;
	ivec2 q = ivec2(floor_div(pc.cam.x, C), floor_div(pc.cam.z, C));
	vec2 r = vec2(pc.cam.xz - q * C);
	vec2 d2 = rd.xz;
	vec3 inv_d = 1.0 / max(abs(rd), vec3(1e-9)) * sign(rd + vec3(1e-30));
	ivec2 stp = ivec2(d2.x >= 0.0 ? 1 : -1, d2.y >= 0.0 ? 1 : -1);
	vec2 t_delta = vec2(float(C)) * abs(inv_d.xz);

	float t = 0.0;
	bool hit = false;
	float t_hit = 0.0;
	float t_out = 0.0;
	int axis = 1;
	uint kind = 1u;
	for (int i = 0; i < 96 && t <= t_end; i++) {
		vec2 u = (o.xz + d2 * t + r) / float(C);
		ivec2 col = q + ivec2(floor(u));
		// Next column boundary along each axis from here.
		vec2 cell_lo = vec2(col - q) * float(C) - r;  // the column's low corner, camera-relative
		vec2 next = mix(cell_lo, cell_lo + float(C), greaterThan(d2, vec2(0.0)));
		vec2 tm = (next - o.xz) * inv_d.xz;
		float t_col = max(min(tm.x, tm.y), t);
		ivec2 tile = ivec2(floor_div(col.x, n), floor_div(col.y, n));
		uint slot = uint(tile.x & 15) + 16u * uint(tile.y & 15);
		uvec4 h = tiles[slot];
		bool wet = int(h.x) == tile.x && int(h.y) == tile.y && (h.z & 1u) != 0u && int(h.w) == C;
		if (!wet) {
			// Leave the whole tile.
			vec2 tlo = vec2(tile * (n * C) - pc.cam.xz);
			vec2 tnext = mix(tlo, tlo + float(n * C), greaterThan(d2, vec2(0.0)));
			vec2 tt = (tnext - o.xz) * inv_d.xz;
			t = max(min(tt.x, tt.y), t) + 1e-3;
			continue;
		}
		ivec2 l = col - tile * n;
		uint base = slot * WATER_SLOT_UINTS + uint(l.y * n + l.x) * 2u;
		float best = 1e30;
		for (uint k = 0u; k < 2u; k++) {
			uint s = cols[base + k];
			if (s == 0u) {
				continue;
			}
			int ax;
			float te;
			float tn = span_hit(o, inv_d, rd, col, C, s, ax, te);
			if (te > 0.0 && tn < best) {
				best = tn;
				axis = ax;
				t_out = te;
				kind = (s >> 30u) & 3u;
			}
		}
		if (best < 1e29 && best < t_end) {
			hit = true;
			t_hit = max(best, 0.0);
			break;
		}
		t = t_col + 1e-3;
	}
	if (!hit) {
		return;
	}

	bool under = t_hit <= 0.0;  // the camera is in the water
	vec3 face = vec3(0.0);
	face[axis] = rd[axis] > 0.0 ? -1.0 : 1.0;
	vec3 p = o + rd * t_hit;               // camera-relative level-0 voxels
	vec3 rel = (p - pc.cam_frac.xyz) * vs; // metres from the camera
	vec3 wpos = (vec3(pc.cam.xyz) + p) * vs;
	float time = pc.sun_dir.w;

	// Animated normals on top faces (flowing water scrolls); sides stay flat.
	vec3 N = face;
	if (face.y > 0.5) {
		float flow = kind == 3u ? 2.5 : 0.0;
		float nx = 0.045 * sin(wpos.x * 2.3 + time * 1.3 + flow * time) + 0.025 * sin((wpos.x + wpos.z) * 5.9 + time * 2.1);
		float nz = 0.045 * cos(wpos.z * 2.6 + time * 1.1 + flow * time) + 0.025 * cos((wpos.x - wpos.z) * 4.8 - time * 1.7);
		N = normalize(vec3(nx, 1.0, nz));
	}

	vec3 behind = imageLoad(out_color, px).rgb;
	float thick = max(t_end - t_hit, 0.0) * vs;  // metres of water along the ray
	vec3 absorb = exp(-thick * vec3(0.95, 0.32, 0.22));
	vec3 deep = vec3(0.012, 0.05, 0.06) + pc.sky_color.rgb * 0.06;
	vec3 refr = behind * absorb + deep * (1.0 - absorb);
	vec3 color;
	if (under) {
		color = refr;
	} else {
		vec3 sun = normalize(pc.sun_dir.xyz);
		float cosv = max(dot(N, -rd), 0.0);
		float fres = 0.02 + 0.98 * pow(1.0 - cosv, 5.0);
		vec3 refl = reflect(rd, N);
		vec3 sky = mix(pc.sky_color.rgb * 1.25 + vec3(0.12), pc.sky_color.rgb * 1.6, clamp(refl.y, 0.0, 1.0));
		float glint = pow(max(dot(refl, sun), 0.0), 400.0) * (face.y > 0.5 ? 5.0 : 1.0);
		color = mix(refr, sky, fres) + pc.sun_color.rgb * glint;
		// Fog as the march does (voxel_rings_march.glsl): the water surface at its own distance.
		if ((scene.data.flags & 16u) != 0u) {
			vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
			float dist = length(rel);
			float fog = 1.0 - exp(min(0.0, -dist * scene.data.fog_density));
			if (abs(scene.data.fog_height_density) >= 0.0001) {
				float y = cam_now.y + rel.y;
				fog = max(fog, 1.0 - exp(min(0.0, (y - scene.data.fog_height) * scene.data.fog_height_density)));
			}
			vec3 fog_color = scene.data.fog_light_color;
			if (scene.data.fog_sun_scatter > 0.001) {
				fog_color += pc.sun_color.rgb * pow(max(dot(rd, sun), 0.0), 8.0) * scene.data.fog_sun_scatter;
			}
			color = mix(color, fog_color, fog);
		}
	}
	int debug_view = int(pc.sky_color.w);
	if (debug_view == DEBUG_NORMALS) {
		color = N * 0.5 + 0.5;
	} else if (debug_view == DEBUG_DEPTH) {
		color = mix(behind, vec3(0.0, 0.3, 1.0), 0.5);
	}
	imageStore(out_color, px, vec4(color, 1.0));
	if (!under) {
		vec4 clip = proj * vec4(rot * rel, 1.0);
		vec3 cam_now = scene_mat3x4(scene.data.inv_view_matrix)[3].xyz;
		vec3 cam_prev = scene_mat3x4(scene.prev_data.inv_view_matrix)[3].xyz;
		mat3 prev_rot = mat3(scene_mat3x4(scene.prev_data.view_matrix));
		vec4 prev_clip = scene.prev_data.projection_matrix * vec4(prev_rot * (rel + cam_now - cam_prev), 1.0);
		vec2 cur_uv = (clip.xy / clip.w - scene.data.taa_jitter) * 0.5;
		vec2 prev_uv = (prev_clip.xy / prev_clip.w - scene.prev_data.taa_jitter) * 0.5;
		imageStore(out_depth, px, vec4(clip.z / clip.w));
		imageStore(out_normal, px, vec4(N * 0.5 + 0.5, 1.0));
		imageStore(out_velocity, px, vec4(prev_uv - cur_uv, 0.0, 0.0));
	}
}
