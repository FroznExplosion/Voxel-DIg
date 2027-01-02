#include "godot/voxel_renderer.h"

#include "core/planet_body.h"

#include "core/cloud_noise.h"
#include "core/terrain_gen.h"

#include <godot_cpp/classes/texture.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/framebuffer_cache_rd.hpp>
#include <godot_cpp/classes/rd_framebuffer_pass.hpp>
#include <godot_cpp/classes/rd_pipeline_color_blend_state.hpp>
#include <godot_cpp/classes/rd_pipeline_color_blend_state_attachment.hpp>
#include <godot_cpp/classes/rd_pipeline_depth_stencil_state.hpp>
#include <godot_cpp/classes/rd_pipeline_multisample_state.hpp>
#include <godot_cpp/classes/rd_pipeline_rasterization_state.hpp>
#include <godot_cpp/classes/rd_sampler_state.hpp>
#include <godot_cpp/classes/rd_shader_source.hpp>
#include <godot_cpp/classes/rd_shader_spirv.hpp>
#include <godot_cpp/classes/rd_texture_format.hpp>
#include <godot_cpp/classes/rd_texture_view.hpp>
#include <godot_cpp/classes/rd_uniform.hpp>
#include <godot_cpp/classes/render_data.hpp>
#include <godot_cpp/classes/render_scene_buffers_rd.hpp>
#include <godot_cpp/classes/render_scene_data_rd.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/uniform_set_cache_rd.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>

namespace godot {

namespace {

double ms_since(std::chrono::steady_clock::time_point t0) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

void free_rid_list(const Array &rids) {
	RenderingDevice *rd = RenderingServer::get_singleton()->get_rendering_device();
	if (!rd) {
		return;
	}
	for (int i = 0; i < rids.size(); ++i) {
		const RID r = rids[i];
		if (r.is_valid()) {
			rd->free_rid(r);
		}
	}
}

Ref<RDUniform> make_uniform(RenderingDevice::UniformType type, int binding, const RID &id) {
	Ref<RDUniform> u;
	u.instantiate();
	u->set_uniform_type(type);
	u->set_binding(binding);
	u->add_id(id);
	return u;
}

// A sampled texture.
Ref<RDUniform> make_sampled(int binding, const RID &sampler, const RID &texture) {
	Ref<RDUniform> u;
	u.instantiate();
	u->set_uniform_type(RenderingDevice::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE);
	u->set_binding(binding);
	u->add_id(sampler);
	u->add_id(texture);
	return u;
}

// voxel_air.glsl's Params, a uniform block (std140, 160 bytes).
struct AirParams {
	float sun_dir[4], sun_color[4], sky_color[4], ground_color[4];
	float air[4];  // clouds.glslinc
	int32_t cam[4];  // with the next two: RingsPush's camera, the planet's chart
	float cam_frac[4], chart[4];
	int32_t size[2];
	float dark[2];
	uint32_t objects, pad[3];
};
static_assert(sizeof(AirParams) == 160, "uniform block layout");
constexpr uint32_t SPACE_BYTES = (16 * 4 + 5 + 17 + 12 + 2 + 8) * 16;  // voxel_air.glsl SpaceBodies
constexpr uint32_t SUN_EDGE = 256, SUN_LIST = 16384, SUN_HEAD = 80;  // sun_map.glslinc
constexpr uint32_t LIGHT_CELLS = 131072, LIGHT_CELL_BYTES = 80;  // light_cells.glslinc
constexpr double SUN_WIDE = 96.0;            // ... metres
constexpr uint32_t BEAMS_X = 96, BEAMS_Y = 60, BEAMS_Z = 40;  // voxel_air.glsl BEAMS
constexpr int AIR_BEFORE = 1, AIR_GLASS = 2, AIR_THICK = 4, AIR_SHAFTS = 8;  // there
constexpr float FLAT_HIGHEST_M = 485.0f;  // the flat world's highest ground over its sea (664 m, the sea at 180)
constexpr double CLOUD_WIND = 6.283185307179586 / 3600.0;  // radians a second, ~4 m/s: once round while pass_time goes through its hour

// Push constants of voxel_march.glsl (std430, 112 bytes).
struct MarchPush {
	int32_t grid[4];
	float origin[4];
	float sun_dir[4];
	float sun_color[4];
	float sky_color[4];
	float ground_color[4];
	int32_t size[2];
	uint32_t frame;
	uint32_t flags;
};
static_assert(sizeof(MarchPush) == 112, "push constant layout");

// Push constants of voxel_rings_march.glsl (std430, 112 bytes).
struct RingsPush {
	int32_t cam[4];
	float cam_frac[4];
	float sun_dir[4];
	float sun_color[4];
	float sky_color[4];
	float ground_color[4];
	int32_t size[2];
	uint32_t frame;
	uint32_t flags;
};
static_assert(sizeof(RingsPush) == 112, "push constant layout");
constexpr uint32_t RINGS_FLAG_SUN_SPLIT = 2u;  // FLAG_SUN_SPLIT in the march and objects shaders
constexpr int DEBUG_VIEW_SHADOW = 7;           // setting debug_view "Shadow": the sun pass draws it

// Push constants of voxel_shadow.glsl (std430, 96 bytes): RingsPush's camera and sun, the planet's chart.
struct ShadowPush {
	int32_t cam[4];
	float cam_frac[4];
	float sun_dir[4];
	float chart[4];
	int32_t size[2];
	uint32_t view, objects;
	uint32_t soft, frame;
	float clouds[2];  // clouds.glslinc air.xy
};
static_assert(sizeof(ShadowPush) == 96, "push constant layout");

// Push constants of voxel_sky.glsl (std430, 96 bytes).
struct SkyPush {
	int32_t cam[4];
	float cam_frac[4];
	float chart[4];
	int32_t size[2];
	uint32_t frame, objects;
	uint32_t before, soft, rays, pad;
	float changed[4];  // the middle of what was dug or built just now, from cam (level-0 voxels); w: how far round it, 0 nothing
};
static_assert(sizeof(SkyPush) == 96, "push constant layout");

constexpr int SKY_CHANGE_FRAMES = 8;           // so long a change is told to the sky pass and the composite (its voxels come a frame or few later)
constexpr double SKY_CHANGE_REACH_M = 30.0;    // and so far around it the light may have changed

// Push constants of voxel_ambient.glsl (std430, 112 bytes).
struct AmbientPush {
	int32_t cam[4];
	float cam_frac[4];
	float sun_dir[4];    // w: the share left (tests)
	float sun_color[4];  // w: how much darker the darkest corner is
	float chart[4];
	int32_t size[2];
	uint32_t flags;      // AMBIENT_*
	uint32_t objects;
	float sky[4];        // x: the light left where no sky is seen; y: eye_open
};
static_assert(sizeof(AmbientPush) == 112, "push constant layout");
constexpr uint32_t AMBIENT_ADD_SUN = 1u, AMBIENT_FOGGED = 2u, AMBIENT_VIEW = 4u, AMBIENT_SKY = 8u, AMBIENT_BOUNCE = 16u, AMBIENT_VIEW_BOUNCE = 32u;  // FLAG_* there
constexpr int DEBUG_VIEW_BOUNCE = 9;   // "Bounce light": the light thrown back, alone
constexpr int DEBUG_VIEW_AMBIENT = 8;  // setting debug_view "Ambient": the ambient pass draws the share it leaves

// Push constants of voxel_sun_map.glsl (std430, 64 bytes).
struct SunMapPush {
	int32_t cam[4];
	float cam_frac[4];
	float chart[4];
	uint32_t objects, map_s, pad[2];
};
static_assert(sizeof(SunMapPush) == 64, "push constant layout");

// Push constants of voxel_lamp.glsl (std430, 112 bytes).
struct LampPush {
	int32_t cam[4];
	float cam_frac[4];
	uint32_t many[4];
	float sky_color[4];
	float ground_color[4];
	float chart[4];
	int32_t size[2];
	uint32_t flags;         // LAMP_*
	uint32_t objects;
};
static_assert(sizeof(LampPush) == 112, "push constant layout");
// A light as voxel_lamp.glsl reads it (Light there).
struct GpuLight {
	float at[4], colour[4], way[4], core[4];
};
constexpr int LIGHT_MAP_EDGE = 64;  // lights.glslinc MAP_EDGE
constexpr uint32_t LAMP_ADD = 1u, LAMP_ADD_SUN = 2u, LAMP_SHADOWS = 4u, LAMP_FOGGED = 8u, LAMP_THROWN = 16u;  // FLAG_* there
// The water passes' flags: img_lamp_, img_sky_soft_ hold this frame's; bits 8-15 sky_floor, 16-23 eye_open.
constexpr uint32_t WATER_LAMP = 1u, WATER_SKY = 2u;

// The planet's march (shaders/voxel_planet_march.glsl): RingsPush and the rings' chart (core/planet.h:
// a rotation quaternion x, y, z, w).
struct PlanetRingsPush {
	RingsPush r;
	float chart[4];
};
static_assert(sizeof(PlanetRingsPush) == 128, "push constant layout");

// Push constants of shaders/gen_common.glslinc (std430, 80 bytes): the last 16 the planet's chart.
struct GenPush {
	uint32_t seed, n_col, n_sec, ring_mask;
	uint32_t slot_base, refs_base, bricks_base, leaves_base;
	uint32_t payload_base, brick_pages, leaf_pages, payload_pages;
	uint32_t slots, mode, op_lists, pad2;  // op_lists: 1 when the chunk has BUF_GEN_OPLIST lists
	float chart[4];  // the planet: the rings' chart (core/planet.h), a rotation quaternion
};
static_assert(sizeof(GenPush) == 80, "push constant layout");

// One body for shaders/voxel_objects.glsl (std430, 192 bytes): rows of the object-to-world
// matrix with the grid corner relative to the camera (m) in w, the same for the last frame (corner
// relative to this frame's camera), dims + the grid's shift, pool offsets of its directory and its data + the grid's id.
struct ObjectRow {
	float rot[12];
	float prev_rot[12];
	uint32_t dims[4];
	uint32_t offs[4];
	float inv[12];  // rows of the matrix's inverse (w unused)
	float up[4];    // w: 1 on the planet
};
static_assert(sizeof(ObjectRow) == 192, "object row layout");
constexpr uint32_t OBJECTS_MAX = 64;             // drawn per frame (BodySet caps live bodies at 32)
constexpr uint32_t POOL_UINTS = vox::OBJECT_POOL_UINTS;  // of grids

void quat_rows(const float q[4], const double corner[3], float out[12]) {
	const float x = q[0], y = q[1], z = q[2], w = q[3];
	const float m[3][3] = {
		{ 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w) },
		{ 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w) },
		{ 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y) },
	};
	for (int r = 0; r < 3; ++r) {
		out[r * 4 + 0] = m[r][0];
		out[r * 4 + 1] = m[r][1];
		out[r * 4 + 2] = m[r][2];
		out[r * 4 + 3] = float(corner[r]);
	}
}

// The planet: a body's matrix (rows, as quat_rows, whose corner is in the grid's metres here) taken to
// the world: times the grid's own frame at the body's middle (the grid is a few percent stretched
// sideways, core/planet.h), so it sits among the voxels as in its grid. `inv` (optional): its inverse.
void planet_rows(const vox::PlanetFace &F, const vox::BodyGrid &g, const double cam[3], float m[12], float *inv, float *up) {
	const double vs = vox::VOXEL_SIZE_M;
	double corner[3], mid[3], w[3], J[3][3];
	for (int r = 0; r < 3; ++r) {
		corner[r] = double(m[r * 4 + 3]);
		mid[r] = corner[r];
		for (int k = 0; k < 3; ++k) {
			mid[r] += double(m[r * 4 + k]) * g.dims[k] * vs * 0.5;
		}
	}
	const double gm[3] = { mid[0] / vs, mid[1] / vs, mid[2] / vs };
	vox::planet_to_world(F, gm, w);
	for (int k = 0; k < 3; ++k) {
		double a[3] = { gm[0], gm[1], gm[2] }, b[3] = { gm[0], gm[1], gm[2] }, wa[3], wb[3];
		a[k] -= 1.0;
		b[k] += 1.0;
		vox::planet_to_world(F, a, wa);
		vox::planet_to_world(F, b, wb);
		for (int r = 0; r < 3; ++r) {
			J[r][k] = (wb[r] - wa[r]) / (2.0 * vs);
		}
	}
	double M[3][3];
	for (int r = 0; r < 3; ++r) {
		double c = w[r] - cam[r];
		for (int k = 0; k < 3; ++k) {
			M[r][k] = J[r][0] * m[k] + J[r][1] * m[4 + k] + J[r][2] * m[8 + k];
			c += J[r][k] * (corner[k] - mid[k]);
		}
		m[r * 4 + 3] = float(c);  // read above for every row already (corner)
		w[r] = c;
	}
	for (int r = 0; r < 3; ++r) {
		for (int k = 0; k < 3; ++k) {
			m[r * 4 + k] = float(M[r][k]);
		}
	}
	if (inv) {
		const double det = M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1]) - M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0]) + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0]);
		for (int r = 0; r < 3; ++r) {
			for (int k = 0; k < 3; ++k) {
				const int r1 = (k + 1) % 3, r2 = (k + 2) % 3, c1 = (r + 1) % 3, c2 = (r + 2) % 3;
				inv[r * 4 + k] = float((M[r1][c1] * M[r2][c2] - M[r1][c2] * M[r2][c1]) / det);
			}
			inv[r * 4 + 3] = 0.f;
		}
	}
	if (up) {
		const double len = std::sqrt(J[0][1] * J[0][1] + J[1][1] * J[1][1] + J[2][1] * J[2][1]);
		for (int r = 0; r < 3; ++r) {
			up[r] = float(J[r][1] / len);
		}
		up[3] = 1.f;
	}
}

// Async read-back callbacks (buffer_get_data_async) may arrive after the renderer is freed (at quit:
// a callable_mp on `this` then calls into a dead object). They carry the renderer's instance id and
// find it again, or drop the data.
VoxelRenderer *renderer_of(int64_t id) {
	return Object::cast_to<VoxelRenderer>(ObjectDB::get_instance(uint64_t(id)));
}
void async_stats(const PackedByteArray &data, int64_t id) {
	if (VoxelRenderer *r = renderer_of(id)) {
		r->on_stats(data);
	}
}
void async_gen_stats(const PackedByteArray &data, int64_t id) {
	if (VoxelRenderer *r = renderer_of(id)) {
		r->on_gen_stats(data);
	}
}
void async_samples(const PackedByteArray &data, int64_t id) {
	if (VoxelRenderer *r = renderer_of(id)) {
		r->on_samples(data);
	}
}

// Read a shader source under res://shaders/, expanding `#include "file"` (relative to that folder).
String load_source(const String &path, int depth = 0) {
	const String text = FileAccess::get_file_as_string(path);
	if (text.is_empty()) {
		UtilityFunctions::push_error("VoxelRenderer: cannot read ", path);
		return String();
	}
	if (depth > 8) {
		return text;
	}
	const String dir = path.get_base_dir();
	PackedStringArray lines = text.split("\n");
	String out;
	for (const String &line : lines) {
		const String s = line.strip_edges();
		if (s.begins_with("#include")) {
			const String name = s.get_slice("\"", 1);
			out += load_source(dir.path_join(name), depth + 1);
			out += "\n";
		} else {
			out += line;
			out += String("\n");
		}
	}
	return out;
}

} // namespace

void VoxelRenderer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_world", "world"), &VoxelRenderer::set_world);
	ClassDB::bind_method(D_METHOD("get_world"), &VoxelRenderer::get_world);
	ClassDB::bind_method(D_METHOD("set_rings", "rings"), &VoxelRenderer::set_rings);
	ClassDB::bind_method(D_METHOD("set_hidden", "hidden"), &VoxelRenderer::set_hidden);
	ClassDB::bind_method(D_METHOD("prepare"), &VoxelRenderer::prepare);
	ClassDB::bind_method(D_METHOD("set_rocks", "rocks"), &VoxelRenderer::set_rocks);
	ClassDB::bind_method(D_METHOD("set_space", "bodies", "colour", "shape"), &VoxelRenderer::set_space);
	ClassDB::bind_method(D_METHOD("is_prepared"), &VoxelRenderer::is_prepared);
	ClassDB::bind_method(D_METHOD("get_hidden"), &VoxelRenderer::get_hidden);
	ClassDB::bind_method(D_METHOD("get_rings"), &VoxelRenderer::get_rings);
	ClassDB::bind_method(D_METHOD("set_physics", "physics"), &VoxelRenderer::set_physics);
	ClassDB::bind_method(D_METHOD("get_physics"), &VoxelRenderer::get_physics);
	ClassDB::bind_method(D_METHOD("set_object_pool_room", "uints"), &VoxelRenderer::set_object_pool_room);
	ClassDB::bind_method(D_METHOD("set_object_bytes_per_frame", "bytes"), &VoxelRenderer::set_object_bytes_per_frame);
	ClassDB::bind_method(D_METHOD("set_physics_ahead", "physics"), &VoxelRenderer::set_physics_ahead);
	ClassDB::bind_method(D_METHOD("set_water", "water"), &VoxelRenderer::set_water);
	ClassDB::bind_method(D_METHOD("get_water"), &VoxelRenderer::get_water);
	ClassDB::bind_method(D_METHOD("set_planet", "planet"), &VoxelRenderer::set_planet);
	ClassDB::bind_method(D_METHOD("get_planet"), &VoxelRenderer::get_planet);
	ClassDB::bind_method(D_METHOD("set_step_cap", "steps"), &VoxelRenderer::set_step_cap);
	ClassDB::bind_method(D_METHOD("get_step_cap"), &VoxelRenderer::get_step_cap);
	ClassDB::bind_method(D_METHOD("set_debug_view", "view"), &VoxelRenderer::set_debug_view);
	ClassDB::bind_method(D_METHOD("get_debug_view"), &VoxelRenderer::get_debug_view);
	ClassDB::bind_method(D_METHOD("set_march_flags", "flags"), &VoxelRenderer::set_march_flags);
	ClassDB::bind_method(D_METHOD("get_march_flags"), &VoxelRenderer::get_march_flags);
	ClassDB::bind_method(D_METHOD("set_far_smooth", "on"), &VoxelRenderer::set_far_smooth);
	ClassDB::bind_method(D_METHOD("get_far_smooth"), &VoxelRenderer::get_far_smooth);
	ClassDB::bind_method(D_METHOD("set_sun_shadows", "mode"), &VoxelRenderer::set_sun_shadows);
	ClassDB::bind_method(D_METHOD("get_sun_shadows"), &VoxelRenderer::get_sun_shadows);
	ClassDB::bind_method(D_METHOD("set_ambient_shade", "mode"), &VoxelRenderer::set_ambient_shade);
	ClassDB::bind_method(D_METHOD("get_ambient_shade"), &VoxelRenderer::get_ambient_shade);
	ClassDB::bind_method(D_METHOD("set_corner_dark", "amount"), &VoxelRenderer::set_corner_dark);
	ClassDB::bind_method(D_METHOD("get_corner_dark"), &VoxelRenderer::get_corner_dark);
	ClassDB::bind_method(D_METHOD("set_sky_floor", "amount"), &VoxelRenderer::set_sky_floor);
	ClassDB::bind_method(D_METHOD("get_sky_floor"), &VoxelRenderer::get_sky_floor);
	ClassDB::bind_method(D_METHOD("set_eye_open", "share"), &VoxelRenderer::set_eye_open);
	ClassDB::bind_method(D_METHOD("get_eye_open"), &VoxelRenderer::get_eye_open);
	ClassDB::bind_method(D_METHOD("set_sky_rays", "rays"), &VoxelRenderer::set_sky_rays);
	ClassDB::bind_method(D_METHOD("get_sky_rays"), &VoxelRenderer::get_sky_rays);
	ClassDB::bind_method(D_METHOD("set_clouds", "amount"), &VoxelRenderer::set_clouds);
	ClassDB::bind_method(D_METHOD("get_clouds"), &VoxelRenderer::get_clouds);
	ClassDB::bind_method(D_METHOD("set_ground_fog", "amount"), &VoxelRenderer::set_ground_fog);
	ClassDB::bind_method(D_METHOD("get_ground_fog"), &VoxelRenderer::get_ground_fog);
	ClassDB::bind_method(D_METHOD("set_cloud_turn", "radians"), &VoxelRenderer::set_cloud_turn);
	ClassDB::bind_method(D_METHOD("set_light_shafts", "on"), &VoxelRenderer::set_light_shafts);
	ClassDB::bind_method(D_METHOD("get_light_shafts"), &VoxelRenderer::get_light_shafts);
	ClassDB::bind_method(D_METHOD("set_glass", "on"), &VoxelRenderer::set_glass);
	ClassDB::bind_method(D_METHOD("get_glass"), &VoxelRenderer::get_glass);
	ClassDB::bind_method(D_METHOD("set_bounce_light", "on"), &VoxelRenderer::set_bounce_light);
	ClassDB::bind_method(D_METHOD("get_bounce_light"), &VoxelRenderer::get_bounce_light);
	ClassDB::bind_method(D_METHOD("set_lamp", "mode", "offset", "strength", "reach_m"), &VoxelRenderer::set_lamp);
	ClassDB::bind_method(D_METHOD("set_lights", "mode", "lights"), &VoxelRenderer::set_lights);
	ClassDB::bind_method(D_METHOD("set_light_rays", "count"), &VoxelRenderer::set_light_rays);
	ClassDB::bind_method(D_METHOD("get_light_rays"), &VoxelRenderer::get_light_rays);
	ClassDB::bind_method(D_METHOD("get_lamp_mode"), &VoxelRenderer::get_lamp_mode);
	ClassDB::bind_method(D_METHOD("set_ambient_share", "share"), &VoxelRenderer::set_ambient_share);
	ClassDB::bind_method(D_METHOD("get_ambient_share"), &VoxelRenderer::get_ambient_share);
	ClassDB::bind_method(D_METHOD("set_new_reactive", "amount"), &VoxelRenderer::set_new_reactive);
	ClassDB::bind_method(D_METHOD("get_new_reactive"), &VoxelRenderer::get_new_reactive);
	ClassDB::bind_method(D_METHOD("set_lod_distance", "metres"), &VoxelRenderer::set_lod_distance);
	ClassDB::bind_method(D_METHOD("get_lod_distance"), &VoxelRenderer::get_lod_distance);
	ClassDB::bind_method(D_METHOD("set_gather_stats", "on"), &VoxelRenderer::set_gather_stats);
	ClassDB::bind_method(D_METHOD("set_gen_bricks", "on"), &VoxelRenderer::set_gen_bricks);
	ClassDB::bind_method(D_METHOD("get_gen_bricks"), &VoxelRenderer::get_gen_bricks);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "gen_bricks"), "set_gen_bricks", "get_gen_bricks");
	ClassDB::bind_method(D_METHOD("get_gather_stats"), &VoxelRenderer::get_gather_stats);
	ClassDB::bind_method(D_METHOD("set_lighting", "sun_dir", "sun_color", "sky_color", "ground_color"), &VoxelRenderer::set_lighting);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelRenderer::get_stats);
	ClassDB::bind_method(D_METHOD("request_samples", "points"), &VoxelRenderer::request_samples);
	ClassDB::bind_method(D_METHOD("get_samples"), &VoxelRenderer::get_samples);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "step_cap"), "set_step_cap", "get_step_cap");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "debug_view"), "set_debug_view", "get_debug_view");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "gather_stats"), "set_gather_stats", "get_gather_stats");
}

VoxelRenderer::VoxelRenderer() {
	set_effect_callback_type(EFFECT_CALLBACK_TYPE_POST_OPAQUE);
	// Guarantees Godot keeps a velocity buffer for us to write into (spike 2).
	set_needs_motion_vectors(true);
}

void VoxelRenderer::_notification(int p_what) {
	if (p_what != NOTIFICATION_PREDELETE) {
		return;
	}
	for (Late *l : { &init_late_, &glass_late_, &rays_late_ }) {
		if (l->thread.joinable()) {
			l->thread.join();
		}
	}
	Array rids;
	for (const RID &r : { comp_pipeline_, comp_shader_, march_pipeline_, march_shader_, march64_pipeline_, march64_shader_, rings_pipeline_, rings_shader_, img_color_, img_depth_, img_prev_depth_, img_normal_, img_velocity_, img_sun_, img_lamp_, lamp_pipeline_, lamp_shader_, planet_lamp_pipeline_, planet_lamp_shader_, shadow_pipeline_, shadow_shader_, planet_shadow_pipeline_, planet_shadow_shader_, ambient_pipeline_, ambient_shader_, planet_ambient_pipeline_, planet_ambient_shader_, sky_pipeline_, sky_shader_, planet_sky_pipeline_, planet_sky_shader_, img_sky_, img_prev_sky_, img_sky_soft_, planet_bounce_pipeline_, planet_bounce_shader_, img_bounce_, img_prev_bounce_, img_bounce_soft_, bounce_light_buf_, air_pipeline_, air_shader_, cloud_noise_, cloud_sampler_, img_air_, img_prev_air_, img_way_, img_prev_way_, vol_beams_, vol_prev_beams_, vol_beams_sum_, img_glass_, img_glass_normal_, air_params_buf_, space_buf_, space_none_, space_sampler_, stats_buf_,
				 gen_passes_pipeline_, gen_passes_shader_, gen_sectors_pipeline_, gen_sectors_shader_, gen_bricks_pipeline_, gen_bricks_shader_, gen_state_read_buf_, sample_pipeline_, sample_shader_, sample_points_, sample_values_,
				 objects_pipeline_, objects_shader_, objects_buf_, pool_buf_, water_pipeline_, water_shader_, water_tiles_buf_, water_cols_buf_, water_far_buf_, lights_buf_, light_maps_buf_, sun_map_buf_, light_cells_buf_, img_lamp_fall_,
				 gen_sectors0_pipeline_, gen_sectors0_shader_, gen_bricks0_pipeline_, gen_bricks0_shader_, planet_pipeline_, planet_shader_, planet_map_buf_, planet_march_pipeline_, planet_march_shader_, planet_water_pipeline_, planet_water_shader_ }) {
		rids.push_back(r);
	}
	for (const RID &b : bufs_) {
		rids.push_back(b);
	}
	for (const auto &[face, v] : gen_planet_) {
		for (const RID &r : { v.passes_pipeline, v.passes_shader, v.sectors_pipeline, v.sectors_shader, v.bricks_pipeline, v.bricks_shader }) {
			rids.push_back(r);
		}
	}
	for (const MarchVariant &v : { glass_march_, glass_shadow_, glass_sky_, glass_bounce_, glass_lamp_, glass_objects_, glass_air_, rays_air_, light_map_, glass_light_map_, sun_map_, glass_sun_map_ }) {
		if (v.pipeline.is_valid()) {
			rids.push_back(v.pipeline);
		}
		if (v.shader.is_valid()) {
			rids.push_back(v.shader);
		}
	}
	for (const auto &[key, v] : variants_) {
		rids.push_back(v.pipeline);
		rids.push_back(v.shader);
	}
	RenderingServer *rs = RenderingServer::get_singleton();
	if (rs) {
		rs->call_on_render_thread(callable_mp_static(&free_rid_list).bind(rids));
	}
}

void VoxelRenderer::set_world(const Ref<VoxelWorld> &w) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	world_ = w;
}

Ref<VoxelWorld> VoxelRenderer::get_world() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return world_;
}

void VoxelRenderer::set_rings(const Ref<VoxelRings> &r) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	rings_ = r;
}

Ref<VoxelRings> VoxelRenderer::get_rings() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return rings_;
}

void VoxelRenderer::set_physics(const Ref<VoxelPhysics> &p) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	if (physics_.is_valid()) {
		physics_->set_drawn(false);
	}
	physics_ = p;
	if (physics_.is_valid()) {
		physics_->set_drawn(true);
	}
	physics_ahead_ = Ref<VoxelPhysics>();
}

void VoxelRenderer::set_physics_ahead(const Ref<VoxelPhysics> &p) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	physics_ahead_ = p;
}

Ref<VoxelPhysics> VoxelRenderer::get_physics() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return physics_;
}

void VoxelRenderer::set_water(const Ref<VoxelWater> &w) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	water_ = w;
}

Ref<VoxelWater> VoxelRenderer::get_water() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return water_;
}

void VoxelRenderer::set_planet(const Ref<VoxelPlanet> &p) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	planet_ = p;
	if (p.is_valid()) {
		const vox::PlanetUse use(p->state());
		planet_state_ = p->state();
		planet_defines_ = String(vox::planet_body_defines().c_str());
	} else {
		planet_defines_ = String();
	}
}

Ref<VoxelPlanet> VoxelRenderer::get_planet() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return planet_;
}

void VoxelRenderer::set_lighting(Vector3 sun_dir, Color sun, Color sky, Color ground) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	sun_dir_ = sun_dir.normalized();
	sun_color_ = sun;
	sky_color_ = sky;
	ground_color_ = ground;
}

void VoxelRenderer::set_lamp(int mode, Vector3 offset, float strength, float reach_m) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	lamp_mode_ = mode;
	lamp_offset_ = offset;
	lamp_strength_ = strength;
	lamp_reach_ = reach_m;
}

void VoxelRenderer::set_lights(int mode, const PackedFloat32Array &lights) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	lights_mode_ = mode;
	lights_ = lights;
}

int VoxelRenderer::get_lamp_mode() const {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	return lamp_mode_;
}

Dictionary VoxelRenderer::get_stats() const {
	std::lock_guard<std::mutex> lock(stats_mutex_);
	Dictionary d;
	d["status"] = status_;
	d["init_ms"] = init_ms_.load();
	d["march_gpu_ms"] = march_gpu_ms_;
	d["composite_gpu_ms"] = composite_gpu_ms_;
	d["objects_gpu_ms"] = objects_gpu_ms_;
	d["shadow_gpu_ms"] = shadow_gpu_ms_;
	d["ambient_gpu_ms"] = ambient_gpu_ms_;
	d["sky_gpu_ms"] = sky_gpu_ms_;
	d["sun_map_gpu_ms"] = sun_map_gpu_ms_;
	d["air_gpu_ms"] = air_gpu_ms_;
	d["glass_compile_ms"] = glass_late_.made.load() ? glass_ms_.load() : -1.0;  // -1: not made (yet)
	d["lamp_gpu_ms"] = lamp_gpu_ms_;
	d["objects_drawn"] = int64_t(objects_drawn_);
	d["objects_skipped"] = int64_t(objects_skipped_);
	d["objects_unseen"] = int64_t(objects_unseen_);
	d["objects_unseen_total"] = int64_t(objects_unseen_total_);
	d["objects_pool_uints"] = int64_t(pool_used_);
	d["water_gpu_ms"] = water_gpu_ms_;
	d["planet_gpu_ms"] = planet_gpu_ms_;
	d["planet_gen_shaders"] = int64_t(gen_planet_count_);  // faces whose generation passes are made
	d["planet_gen_shaders_ms"] = gen_planet_ms_;
	d["planet_pipeline"] = planet_pipeline_.is_valid();
	d["water_slots"] = int64_t(water_slots_);
	d["water_far_tiles"] = int64_t(water_far_tiles_);
	d["water_dist_entries"] = int64_t(water_dist_entries_);
	d["water_upload_bytes"] = int64_t(water_upload_bytes_);
	d["water_pipeline"] = water_pipeline_.is_valid();
	d["callback_cpu_ms"] = callback_cpu_ms_;
	d["upload_cpu_ms"] = upload_cpu_ms_;
	d["upload_bytes"] = int64_t(upload_bytes_);
	d["upload_ranges"] = int64_t(upload_ranges_);
	d["upload_total"] = int64_t(upload_total_);
	d["rays"] = int64_t(rays_);
	d["hits"] = int64_t(hits_);
	d["motion_px_avg"] = motion_px_avg_;
	d["group_max_avg"] = group_max_avg_;
	d["steps_avg"] = rays_ ? double(steps_sum_) / double(rays_) : 0.0;
	d["steps_max"] = int64_t(steps_max_);
	d["internal_size"] = internal_size_;
	d["gpu_pool_bytes"] = int64_t(cap_.total_bytes());
	d["int64_available"] = march64_pipeline_.is_valid();
	// GPU generation: GPU ms of this frame's passes, sectors and chunks sent, and (while gather_stats)
	// the generator's counters from an async copy: pages left, overflows, totals.
	d["gen_gpu_ms"] = gen_gpu_ms_;
	d["gen_sectors"] = int64_t(gen_sectors_frame_);
	{
		PackedFloat64Array pm;
		for (double v : gen_pass_ms_) {
			pm.push_back(v);
		}
		d["gen_pass_ms"] = pm;  // heights, free, measure, settle, pyramid, upload, alloc, write (gather_stats only)
	}
	d["gen_chunks"] = int64_t(gen_chunks_frame_);
	d["gen_pipelines"] = gen_sectors_pipeline_.is_valid() && gen_passes_pipeline_.is_valid();
	d["gen_brick_pages_free"] = int64_t(gen_header_[0]);
	d["gen_leaf_pages_free"] = int64_t(gen_header_[2]);
	d["gen_payload_pages_free"] = int64_t(gen_header_[4]);
	d["gen_overflow_bricks"] = int64_t(gen_header_[6]);
	d["gen_overflow_sectors"] = int64_t(gen_header_[7]);
	d["gen_bricks_made"] = int64_t(gen_header_[8]);
	d["gen_sectors_made"] = int64_t(gen_header_[9]);
	d["gen_brick_pages"] = int64_t(cap_.gen.brick_pages);
	d["gen_leaf_pages"] = int64_t(cap_.gen.leaf_pages);
	d["gen_payload_pages"] = int64_t(cap_.gen.payload_pages);
	return d;
}

RID VoxelRenderer::compile(const String &path, const String &name, const String &more) {
	String src = load_source(path);
	const String defines = planet_defines_ + more;
	if (!defines.is_empty()) {
		// After the #version line: defines and extensions must come before any code.
		const int v = src.find("#version");
		const int eol = v >= 0 ? src.find("\n", v) : -1;
		if (eol > 0) {
			src = src.substr(0, eol + 1) + defines + src.substr(eol + 1);
		}
	}
	if (src.is_empty()) {
		return RID();
	}
	Ref<RDShaderSource> source;
	source.instantiate();
	source->set_language(RenderingDevice::SHADER_LANGUAGE_GLSL);
	// Sections as Godot's own .glsl files: #[compute], #[vertex], #[fragment].
	struct Section {
		const char *tag;
		RenderingDevice::ShaderStage stage;
	};
	const Section sections[3] = { { "#[compute]", RenderingDevice::SHADER_STAGE_COMPUTE }, { "#[vertex]", RenderingDevice::SHADER_STAGE_VERTEX }, { "#[fragment]", RenderingDevice::SHADER_STAGE_FRAGMENT } };
	for (const Section &s : sections) {
		const int at = src.find(s.tag);
		if (at < 0) {
			continue;
		}
		int end = src.length();
		for (const Section &o : sections) {
			const int b = src.find(o.tag, at + 1);
			if (b > at && b < end) {
				end = b;
			}
		}
		source->set_stage_source(s.stage, src.substr(at + String(s.tag).length(), end - at - String(s.tag).length()));
	}
	// The SPIR-V of each source and defines, kept for the process: a second renderer (the planet's
	// next-face rings) creates its shaders without compiling them again.
	// Plain bytes per stage (no engine objects in a static: it outlives the engine at exit).
	static std::unordered_map<std::string, std::vector<std::vector<uint8_t>>> spirv_cache;
	const CharString key_utf8 = (path + String("\n") + defines).utf8();
	const std::string key(key_utf8.get_data());
	Ref<RDShaderSPIRV> spirv;
	// Compiled here, on the render thread, and on the threads of make_late, two renderers' at once: one at a time.
	static std::mutex spirv_mutex;
	const std::lock_guard<std::mutex> spirv_lock(spirv_mutex);
	const bool cached = spirv_cache.count(key) != 0;
	if (cached) {
		spirv.instantiate();
		const auto &stages = spirv_cache[key];
		for (const Section &s : sections) {
			const std::vector<uint8_t> &code = stages[size_t(s.stage)];
			if (!code.empty()) {
				PackedByteArray pba;
				pba.resize(int64_t(code.size()));
				std::memcpy(pba.ptrw(), code.data(), code.size());
				spirv->set_stage_bytecode(s.stage, pba);
			}
		}
	} else {
		spirv = rd_->shader_compile_spirv_from_source(source);
	}
	bool ok = spirv.is_valid();
	for (const Section &s : sections) {
		if (spirv.is_valid() && !spirv->get_stage_compile_error(s.stage).is_empty()) {
			UtilityFunctions::push_error("VoxelRenderer: ", path, " ", s.tag, ": ", spirv->get_stage_compile_error(s.stage));
			ok = false;
		}
	}
	if (!ok) {
		return RID();
	}
	if (!cached) {
		std::vector<std::vector<uint8_t>> stages(5);
		for (const Section &s : sections) {
			const PackedByteArray code = spirv->get_stage_bytecode(s.stage);
			stages[size_t(s.stage)].assign(code.ptr(), code.ptr() + code.size());
		}
		spirv_cache[key] = std::move(stages);
	}
	return rd_->shader_create_from_spirv(spirv, name);
}

// The generation passes compiled for the planet (the chart comes as a push constant), by cave level (0: none in
// ring 1), timed.
void VoxelRenderer::make_gen_planet(int caves) {
	const auto tc = std::chrono::steady_clock::now();
	const String def = vformat("#define TG_CAVE_MAX_LEVEL %d\n#define TG_PLANET\n", caves);
	GenVariant v;
	v.passes_shader = compile("res://shaders/gen_passes.glsl", vformat("VoxelGenPassesP%d", caves), def);
	v.sectors_shader = compile("res://shaders/gen_sectors.glsl", vformat("VoxelGenSectorsP%d", caves), def);
	v.bricks_shader = compile("res://shaders/gen_bricks.glsl", vformat("VoxelGenBricksP%d", caves), def);
	if (v.passes_shader.is_valid() && v.sectors_shader.is_valid() && v.bricks_shader.is_valid()) {
		v.passes_pipeline = rd_->compute_pipeline_create(v.passes_shader);
		v.sectors_pipeline = rd_->compute_pipeline_create(v.sectors_shader);
		v.bricks_pipeline = rd_->compute_pipeline_create(v.bricks_shader);
	}
	gen_planet_.emplace(caves, v);
	std::lock_guard<std::mutex> lock(stats_mutex_);
	gen_planet_count_ = int(gen_planet_.size());
	gen_planet_ms_ += ms_since(tc);
}

const VoxelRenderer::MarchVariant *VoxelRenderer::variant(uint32_t flags, int debug_view, bool stats) {
	const uint32_t key = (flags & 0xFFu) | (uint32_t(debug_view & 0xF) << 8) | (stats ? 1u << 12 : 0u);
	auto it = variants_.find(key);
	if (it == variants_.end()) {
		String defines = vformat("#define STATIC_FLAGS %du\n#define STATIC_DEBUG_VIEW %d\n#define STATIC_STATS %d\n", int64_t(flags & ~(16u | 64u)), debug_view, stats ? 1 : 0);
		if (flags & 16u) {
			defines = String("#extension GL_ARB_gpu_shader_int64 : require\n#define USE_INT64\n") + defines;
		}
		MarchVariant v;
		v.shader = compile("res://shaders/voxel_march.glsl", vformat("VoxelMarch_%x", int64_t(key)), defines);
		if (v.shader.is_valid()) {
			v.pipeline = rd_->compute_pipeline_create(v.shader);
		}
		it = variants_.emplace(key, v).first;
	}
	return it->second.pipeline.is_valid() ? &it->second : nullptr;
}

void VoxelRenderer::set_space(const PackedVector4Array &bodies, const Ref<Texture> &colour, const Ref<Texture> &shape) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	space_bodies_ = bodies;
	space_colour_ = colour;
	space_shape_ = shape;
}

void VoxelRenderer::prepare() {
	rd_ = RenderingServer::get_singleton()->get_rendering_device();
	if (rd_ && !shaders_done_) {
		preparing_ = true;
		make_late(init_late_, [this]() {
			init();
			if (shaders_done_) {
				make_gen_planet(5);
			}
		});
	}
}

bool VoxelRenderer::is_prepared() const {
	return init_late_.made.load();
}

bool VoxelRenderer::ensure_init() {
	if (init_done_) {
		return true;
	}
	if ((preparing_ && !init_late_.made.load()) || !init()) {
		return false;
	}
	init_buffers();
	return true;
}

bool VoxelRenderer::init() {
	if (shaders_done_) {
		return true;
	}
	if (init_failed_) {
		return false;
	}
	const auto t_init = std::chrono::steady_clock::now();
	rd_ = RenderingServer::get_singleton()->get_rendering_device();
	if (!rd_) {
		init_failed_ = true;
		status_ = "no RenderingDevice (Compatibility renderer or headless)";
		return false;
	}
	march_shader_ = compile("res://shaders/voxel_march.glsl", "VoxelMarch");
	comp_shader_ = compile("res://shaders/voxel_composite.glsl", "VoxelComposite");
	if (!march_shader_.is_valid() || !comp_shader_.is_valid()) {
		init_failed_ = true;
		std::lock_guard<std::mutex> lock(stats_mutex_);
		status_ = "shader compile failed (see errors)";
		return false;
	}
	march_pipeline_ = rd_->compute_pipeline_create(march_shader_);
	rings_shader_ = compile("res://shaders/voxel_rings_march.glsl", "VoxelRingsMarch");
	if (rings_shader_.is_valid()) {
		rings_pipeline_ = rd_->compute_pipeline_create(rings_shader_);
	}
	march64_shader_ = compile("res://shaders/voxel_march.glsl", "VoxelMarch64", "#extension GL_ARB_gpu_shader_int64 : require\n#define USE_INT64\n");
	if (march64_shader_.is_valid()) {
		march64_pipeline_ = rd_->compute_pipeline_create(march64_shader_);
	}
	// GPU terrain generation and the probe sampler (optional: without them rings stay CPU-only).
	gen_passes_shader_ = compile("res://shaders/gen_passes.glsl", "VoxelGenPasses");
	gen_sectors_shader_ = compile("res://shaders/gen_sectors.glsl", "VoxelGenSectors");
	gen_bricks_shader_ = compile("res://shaders/gen_bricks.glsl", "VoxelGenBricks");
	if (gen_passes_shader_.is_valid() && gen_sectors_shader_.is_valid() && gen_bricks_shader_.is_valid()) {
		gen_passes_pipeline_ = rd_->compute_pipeline_create(gen_passes_shader_);
		gen_sectors_pipeline_ = rd_->compute_pipeline_create(gen_sectors_shader_);
		gen_bricks_pipeline_ = rd_->compute_pipeline_create(gen_bricks_shader_);
	}
	objects_shader_ = compile("res://shaders/voxel_objects.glsl", "VoxelObjects");
	if (objects_shader_.is_valid()) {
		objects_pipeline_ = rd_->compute_pipeline_create(objects_shader_);
	}
	if (objects_shader_.is_valid()) {
		shadow_shader_ = compile("res://shaders/voxel_shadow.glsl", "VoxelShadow");
		planet_shadow_shader_ = compile("res://shaders/voxel_shadow.glsl", "VoxelShadowPlanet", "#define PLANET\n");
	}
	if (shadow_shader_.is_valid()) {
		shadow_pipeline_ = rd_->compute_pipeline_create(shadow_shader_);
	}
	if (planet_shadow_shader_.is_valid()) {
		planet_shadow_pipeline_ = rd_->compute_pipeline_create(planet_shadow_shader_);
	}
	if (objects_shader_.is_valid()) {
		ambient_shader_ = compile("res://shaders/voxel_ambient.glsl", "VoxelAmbient");
		planet_ambient_shader_ = compile("res://shaders/voxel_ambient.glsl", "VoxelAmbientPlanet", "#define PLANET\n");
	}
	if (objects_shader_.is_valid()) {
		sky_shader_ = compile("res://shaders/voxel_sky.glsl", "VoxelSky");
		planet_sky_shader_ = compile("res://shaders/voxel_sky.glsl", "VoxelSkyPlanet", "#define PLANET\n");
		planet_bounce_shader_ = compile("res://shaders/voxel_sky.glsl", "VoxelSkyBouncePlanet", "#define PLANET\n#define BOUNCE\n");
	}
	if (sky_shader_.is_valid()) {
		sky_pipeline_ = rd_->compute_pipeline_create(sky_shader_);
	}
	if (planet_bounce_shader_.is_valid()) {
		planet_bounce_pipeline_ = rd_->compute_pipeline_create(planet_bounce_shader_);
	}
	if (planet_sky_shader_.is_valid()) {
		planet_sky_pipeline_ = rd_->compute_pipeline_create(planet_sky_shader_);
	}
	if (ambient_shader_.is_valid()) {
		ambient_pipeline_ = rd_->compute_pipeline_create(ambient_shader_);
	}
	if (planet_ambient_shader_.is_valid()) {
		planet_ambient_pipeline_ = rd_->compute_pipeline_create(planet_ambient_shader_);
	}
	if (objects_shader_.is_valid()) {
		lamp_shader_ = compile("res://shaders/voxel_lamp.glsl", "VoxelLamp");
		planet_lamp_shader_ = compile("res://shaders/voxel_lamp.glsl", "VoxelLampPlanet", "#define PLANET\n");
		make_variant(sun_map_, "res://shaders/voxel_sun_map.glsl", "VoxelSunMap", "#define PLANET\n");
		make_variant(light_map_, "res://shaders/voxel_lamp.glsl", "VoxelLightMap", "#define PLANET\n#define LIGHT_MAP\n");
	}
	if (lamp_shader_.is_valid()) {
		lamp_pipeline_ = rd_->compute_pipeline_create(lamp_shader_);
	}
	if (planet_lamp_shader_.is_valid()) {
		planet_lamp_pipeline_ = rd_->compute_pipeline_create(planet_lamp_shader_);
	}
	water_shader_ = compile("res://shaders/voxel_water.glsl", "VoxelWater");
	if (water_shader_.is_valid()) {
		water_pipeline_ = rd_->compute_pipeline_create(water_shader_);
	}
	planet_water_shader_ = compile("res://shaders/voxel_planet_water.glsl", "VoxelPlanetWater");
	if (planet_water_shader_.is_valid()) {
		planet_water_pipeline_ = rd_->compute_pipeline_create(planet_water_shader_);
	}
	air_shader_ = compile("res://shaders/voxel_air.glsl", "VoxelAir");
	if (air_shader_.is_valid()) {
		air_pipeline_ = rd_->compute_pipeline_create(air_shader_);
	}
	planet_march_shader_ = compile("res://shaders/voxel_planet_march.glsl", "VoxelPlanetMarch");
	if (planet_march_shader_.is_valid()) {
		planet_march_pipeline_ = rd_->compute_pipeline_create(planet_march_shader_);
	}
	planet_shader_ = compile("res://shaders/voxel_planet.glsl", "VoxelPlanet");
	if (planet_shader_.is_valid()) {
		planet_pipeline_ = rd_->compute_pipeline_create(planet_shader_);
	}
	sample_shader_ = compile("res://shaders/voxel_sample.glsl", "VoxelSample");
	if (sample_shader_.is_valid()) {
		sample_pipeline_ = rd_->compute_pipeline_create(sample_shader_);
	}
	init_ms_ = ms_since(t_init);
	shaders_done_ = true;
	return true;
}

// The buffers and pictures that do not depend on the view's size: on the render thread (made on another while this one draws, the
// driver crashed; shaders and pipelines may be).
void VoxelRenderer::init_buffers() {
	auto zeros = [](uint32_t n) {
		PackedByteArray z;
		z.resize(n);
		z.fill(0);
		return z;
	};
	stats_buf_ = rd_->storage_buffer_create(32);  // 7 uints used
	objects_buf_ = rd_->storage_buffer_create(OBJECTS_MAX * sizeof(ObjectRow));
	pool_buf_ = rd_->storage_buffer_create(POOL_UINTS * 4u);
	pool_free_.push_back({ 0, POOL_UINTS });
	bounce_light_buf_ = rd_->uniform_buffer_create(80);
	sun_map_buf_ = rd_->storage_buffer_create(SUN_HEAD + SUN_EDGE * SUN_EDGE * 8u + SUN_LIST * 4u, zeros(SUN_HEAD + SUN_EDGE * SUN_EDGE * 8u + SUN_LIST * 4u));
	light_cells_buf_ = rd_->storage_buffer_create(LIGHT_CELLS * LIGHT_CELL_BYTES, zeros(LIGHT_CELLS * LIGHT_CELL_BYTES));
	lights_buf_ = rd_->storage_buffer_create(uint32_t(sizeof(GpuLight)) * MAX_LIGHTS);
	light_maps_buf_ = rd_->storage_buffer_create(uint32_t(LIGHT_MAPS * LIGHT_MAP_EDGE * LIGHT_MAP_EDGE * 8));
	light_slots_.clear();
	for (int k = LIGHT_MAPS - 1; k >= 0; --k) {
		light_slots_.push_back(k);
	}
	water_tiles_buf_ = rd_->storage_buffer_create(vox::WATER_TABLE_UVEC4 * 16u, zeros(vox::WATER_TABLE_UVEC4 * 16u));
	water_cols_buf_ = rd_->storage_buffer_create(vox::WATER_POOL_UINTS * 4u);
	water_far_buf_ = rd_->storage_buffer_create(vox::WATER_FAR_UINTS * 4u, zeros(vox::WATER_FAR_UINTS * 4u));
	{
		static const std::vector<uint8_t> n = vox::cloud_noise_bytes();  // (100 ms: once)
		PackedByteArray b;
		b.resize(int64_t(n.size()));
		std::memcpy(b.ptrw(), n.data(), n.size());
		Ref<RDTextureFormat> f;
		f.instantiate();
		f->set_texture_type(RenderingDevice::TEXTURE_TYPE_3D);
		f->set_format(RenderingDevice::DATA_FORMAT_R8G8_UNORM);
		f->set_width(vox::CLOUD_NOISE);
		f->set_height(vox::CLOUD_NOISE);
		f->set_depth(vox::CLOUD_NOISE);
		f->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_CAN_UPDATE_BIT);
		Ref<RDTextureView> v;
		v.instantiate();
		TypedArray<PackedByteArray> data;
		data.push_back(b);
		cloud_noise_ = rd_->texture_create(f, v, data);
		Ref<RDSamplerState> ss;
		ss.instantiate();
		ss->set_min_filter(RenderingDevice::SAMPLER_FILTER_LINEAR);
		ss->set_mag_filter(RenderingDevice::SAMPLER_FILTER_LINEAR);
		ss->set_repeat_u(RenderingDevice::SAMPLER_REPEAT_MODE_REPEAT);
		ss->set_repeat_v(RenderingDevice::SAMPLER_REPEAT_MODE_REPEAT);
		ss->set_repeat_w(RenderingDevice::SAMPLER_REPEAT_MODE_REPEAT);
		cloud_sampler_ = rd_->sampler_create(ss);
	}
	air_params_buf_ = rd_->uniform_buffer_create(sizeof(AirParams));
	// No other planets: none counted, the sun's light whole.
	PackedByteArray none = zeros(SPACE_BYTES);
	none.encode_float(69 * 16 - 28, 1.0);
	none.encode_float(69 * 16 - 4, 1.0);
	space_buf_ = rd_->uniform_buffer_create(SPACE_BYTES, none);
	Ref<RDTextureFormat> cf;
	cf.instantiate();
	cf->set_texture_type(RenderingDevice::TEXTURE_TYPE_CUBE_ARRAY);
	cf->set_format(RenderingDevice::DATA_FORMAT_R8G8B8A8_UNORM);
	cf->set_width(4);
	cf->set_height(4);
	cf->set_array_layers(6);
	cf->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT);
	Ref<RDTextureView> cv;
	cv.instantiate();
	TypedArray<PackedByteArray> cd;
	for (int f = 0; f < 6; ++f) {
		cd.push_back(zeros(64));
	}
	space_none_ = rd_->texture_create(cf, cv, cd);
	Ref<RDSamplerState> cs;
	cs.instantiate();
	cs->set_min_filter(RenderingDevice::SAMPLER_FILTER_LINEAR);
	cs->set_mag_filter(RenderingDevice::SAMPLER_FILTER_LINEAR);
	cs->set_mip_filter(RenderingDevice::SAMPLER_FILTER_LINEAR);
	space_sampler_ = rd_->sampler_create(cs);
	gen_state_read_buf_ = rd_->storage_buffer_create(64);
	init_done_ = true;
}

void VoxelRenderer::free_images() {
	prev_air_ok_ = false;
	prev_beams_ok_ = false;
	prev_sky_ok_ = false;
	prev_depth_ok_ = false;
	for (RID *r : { &img_sky_, &img_prev_sky_, &img_sky_soft_, &img_bounce_, &img_prev_bounce_, &img_bounce_soft_, &img_air_, &img_prev_air_, &img_way_, &img_prev_way_, &vol_beams_, &vol_prev_beams_, &vol_beams_sum_, &img_glass_, &img_glass_normal_, &img_color_, &img_depth_, &img_prev_depth_, &img_normal_, &img_velocity_, &img_sun_, &img_lamp_, &img_lamp_fall_ }) {
		if (r->is_valid()) {
			rd_->free_rid(*r);
			*r = RID();
		}
	}
	img_size_ = Vector2i();
}

void VoxelRenderer::ensure_images(Vector2i size) {
	if (size == img_size_ && img_color_.is_valid()) {
		return;
	}
	free_images();
	auto make = [&](RenderingDevice::DataFormat format, bool half = false) {
		Ref<RDTextureFormat> f;
		f.instantiate();
		f->set_format(format);
		f->set_width(half ? (size.x + 1) / 2 : size.x);
		f->set_height(half ? (size.y + 1) / 2 : size.y);
		f->set_usage_bits(RenderingDevice::TEXTURE_USAGE_STORAGE_BIT | RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_CAN_COPY_FROM_BIT);
		Ref<RDTextureView> v;
		v.instantiate();
		return rd_->texture_create(f, v);
	};
	img_color_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_depth_ = make(RenderingDevice::DATA_FORMAT_R32_SFLOAT);
	img_prev_depth_ = make(RenderingDevice::DATA_FORMAT_R32_SFLOAT);
	img_normal_ = make(RenderingDevice::DATA_FORMAT_R8G8B8A8_UNORM);
	img_velocity_ = make(RenderingDevice::DATA_FORMAT_R16G16_SFLOAT);
	img_sun_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_lamp_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_lamp_fall_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_sky_ = make(RenderingDevice::DATA_FORMAT_R32G32B32A32_SFLOAT, true);
	img_prev_sky_ = make(RenderingDevice::DATA_FORMAT_R32G32B32A32_SFLOAT, true);
	img_sky_soft_ = make(RenderingDevice::DATA_FORMAT_R16G16_SFLOAT, true);
	img_bounce_ = make(RenderingDevice::DATA_FORMAT_R32G32B32A32_SFLOAT, true);
	img_prev_bounce_ = make(RenderingDevice::DATA_FORMAT_R32G32B32A32_SFLOAT, true);
	img_bounce_soft_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT, true);
	img_air_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT, true);
	img_prev_air_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT, true);
	img_way_ = make(RenderingDevice::DATA_FORMAT_R32G32_SFLOAT, true);
	img_prev_way_ = make(RenderingDevice::DATA_FORMAT_R32G32_SFLOAT, true);
	img_glass_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_glass_normal_ = make(RenderingDevice::DATA_FORMAT_R8G8B8A8_UNORM);
	for (RID *r : { &vol_beams_, &vol_prev_beams_, &vol_beams_sum_ }) {
		Ref<RDTextureFormat> f;
		f.instantiate();
		f->set_texture_type(RenderingDevice::TEXTURE_TYPE_3D);
		f->set_format(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
		f->set_width(BEAMS_X);
		f->set_height(BEAMS_Y);
		f->set_depth(BEAMS_Z);
		f->set_usage_bits(RenderingDevice::TEXTURE_USAGE_STORAGE_BIT);
		Ref<RDTextureView> v;
		v.instantiate();
		*r = rd_->texture_create(f, v);
	}
	img_size_ = size;
}

void VoxelRenderer::free_buffers() {
	for (RID &b : bufs_) {
		if (b.is_valid()) {
			rd_->free_rid(b);
			b = RID();
		}
	}
}

void VoxelRenderer::sync_world() {
	Ref<VoxelWorld> w;
	Ref<VoxelRings> rg;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		w = world_;
		rg = rings_;
	}
	if (w.is_null() && rg.is_null()) {
		return;  // the pools stay, for the next rings (reused when the size matches)
	}
	const auto t0 = std::chrono::steady_clock::now();
	batches_.clear();
	uint64_t gen = 0;
	vox::GpuCapacity cap;
	if (rg.is_valid()) {
		gen_seed_ = uint32_t(rg->get_seed());
		gen_cave_level_ = rg->get_cave_max_level();
		gen_is_planet_ = rg->is_planet();
		std::memcpy(gen_chart_, rg->planet_chart_q(), sizeof(gen_chart_));
		if (gen_cost_sectors_ > 0) {
			rg->report_gen_cost(gen_cost_ms_, gen_cost_sectors_);
			gen_cost_sectors_ = 0;
		}
		rg->take_batches(batches_, gen, cap);
		int32_t lo[3], hi[3];
		if (rg->take_changed(lo, hi)) {
			std::copy(lo, lo + 3, changed_lo_);
			std::copy(hi, hi + 3, changed_hi_);
			changed_frames_ = dug_frames_ = SKY_CHANGE_FRAMES;
			ground_changed_ = light_frame_;
		}
		gen |= 1ull << 63;  // rings and a world never share a generation number
	} else {
		w->take_batches(batches_, gen, cap);
	}
	if (gen != world_generation_ || cap.total_bytes() != cap_.total_bytes() || !bufs_[0].is_valid()) {
		if (cap.refs == 0) {
			return;  // no pools sized yet (pack_uploads sizes them)
		}
		// New rings of the same size (the planet's next face, a jump) take over the pools as they are:
		// creating ~300 MB of buffers stalls a frame. Only what a new pool starts with is cleared below.
		bool reuse = bufs_[0].is_valid() && cap.gen.first_ring == cap_.gen.first_ring;
		for (int b = 0; b < vox::BUF_ALL && reuse; ++b) {
			reuse = cap.bytes(vox::GpuBuffer(b)) == cap_.bytes(vox::GpuBuffer(b));
		}
		if (!reuse) {
			free_buffers();
		}
		cap_ = cap;
		world_generation_ = gen;
		for (int b = 0; b < vox::BUF_ALL && !reuse; ++b) {
			const uint64_t bytes = std::max<uint64_t>(16, cap_.bytes(vox::GpuBuffer(b)));
			bufs_[b] = rd_->storage_buffer_create(uint32_t(bytes));
			if (!bufs_[b].is_valid()) {
				std::lock_guard<std::mutex> lock(stats_mutex_);
				status_ = vformat("storage buffer %d of %d bytes failed", b, int64_t(bytes));
				free_buffers();
				return;
			}
		}
		// Sectors start empty; every slot is also written by the first full upload. Reused pools: no
		// ring windows (the old rings' would hide the planet's map where the new ones are not yet) and
		// no column heights either.
		rd_->buffer_clear(bufs_[vox::BUF_SECTORS], 0, uint32_t(std::max<uint64_t>(16, cap_.bytes(vox::BUF_SECTORS))));
		if (reuse) {
			for (vox::GpuBuffer b : { vox::BUF_RINGS, vox::BUF_HEIGHTS }) {
				const uint64_t n = cap_.bytes(b);
				if (n >= 4) {
					rd_->buffer_clear(bufs_[b], 0, uint32_t(n & ~3ull));
				}
			}
		}
		if (cap_.gen.first_ring) {
			// Page lists empty, counters zero (the first batch fills the stacks).
			rd_->buffer_clear(bufs_[vox::BUF_GEN_STATE], 0, uint32_t(cap_.bytes(vox::BUF_GEN_STATE)));
			// The column-heights cache empty (tag zero: no column held).
			rd_->buffer_clear(bufs_[vox::BUF_GEN_SCRATCH], 0, uint32_t(cap_.bytes(vox::BUF_GEN_SCRATCH)));
			// No op has data yet (heads zero).
			rd_->buffer_clear(bufs_[vox::BUF_GEN_DELTAS], 0, vox::GEN_MAX_OPS * 4);
		}
		std::memset(gen_header_, 0, sizeof(gen_header_));
	}
	uint64_t bytes = 0, ranges = 0;
	uint32_t gen_sectors = 0, gen_chunks = 0;
	bool gen_started = false;
	PackedByteArray pba;
	for (const vox::UploadBatch &batch : batches_) {
		for (const vox::UploadRange &r : batch.ranges) {
			const uint64_t limit = cap_.bytes(vox::GpuBuffer(r.buffer));
			if (uint64_t(r.offset) + r.bytes.size() > limit) {
				continue;  // cannot happen with a matching capacity; never write out of bounds
			}
			pba.resize(int64_t(r.bytes.size()));
			std::memcpy(pba.ptrw(), r.bytes.data(), r.bytes.size());
			rd_->buffer_update(bufs_[r.buffer], r.offset, uint32_t(r.bytes.size()), pba);
			bytes += r.bytes.size();
			ranges++;
		}
		// The batch's generation work, after its uploads (window changes, stacks) and before the
		// next batch's: ordered as the main thread sent it.
		if (!batch.gen.empty() && cap_.gen.first_ring && gen_sectors_pipeline_.is_valid() && gen_passes_pipeline_.is_valid()) {
			if (!gen_started) {
				rd_->capture_timestamp("VoxelGen begin");
				gen_started = true;
			}
			for (const vox::GenChunk &c : batch.gen) {
				run_gen_chunk(c);
				gen_sectors += c.n_sec;
				gen_chunks++;
			}
		}
	}
	if (gen_started) {
		rd_->capture_timestamp(vformat("VoxelGen end %d", int64_t(gen_sectors)));  // the count travels with the timing
	}
	std::lock_guard<std::mutex> lock(stats_mutex_);
	gen_sectors_frame_ = gen_sectors;
	gen_chunks_frame_ = gen_chunks;
	if (!gen_started) {
		gen_gpu_ms_ = 0.0;
	}
	upload_bytes_ = bytes;
	upload_ranges_ = ranges;
	upload_total_ += bytes;
	upload_cpu_ms_ = ms_since(t0);
}

void VoxelRenderer::run_gen_chunk(const vox::GenChunk &c) {
	if (c.n_sec == 0 || c.jobs.size() != size_t(c.n_col + c.n_sec) * 4 || c.n_col > vox::GEN_MAX_SECTORS || c.n_sec > vox::GEN_MAX_SECTORS) {
		return;
	}
	PackedByteArray jobs;
	jobs.resize(int64_t(c.jobs.size() * 4));
	std::memcpy(jobs.ptrw(), c.jobs.data(), c.jobs.size() * 4);
	rd_->buffer_update(bufs_[vox::BUF_GEN_JOBS], 0, uint32_t(jobs.size()), jobs);

	const vox::GenLayout &g = cap_.gen;
	GenPush p{};
	p.seed = gen_seed_;
	p.n_col = c.n_col;
	p.n_sec = c.n_sec;
	p.ring_mask = c.ring_mask;
	p.slot_base = g.slot_base;
	p.refs_base = g.refs_base;
	p.bricks_base = g.bricks_base;
	p.leaves_base = g.leaves_base;
	p.payload_base = g.payload_base;
	p.brick_pages = g.brick_pages;
	p.leaf_pages = g.leaf_pages;
	p.payload_pages = g.payload_pages;
	p.slots = g.slots;
	p.op_lists = 0;
	if (!c.op_list.empty() && c.op_list.size() <= vox::GEN_OPLIST_MAX) {
		PackedByteArray lists;
		lists.resize(int64_t(c.op_list.size() * 4));
		std::memcpy(lists.ptrw(), c.op_list.data(), c.op_list.size() * 4);
		rd_->buffer_update(bufs_[vox::BUF_GEN_OPLIST], 0, uint32_t(lists.size()), lists);
		p.op_lists = 1;
	}

	auto sets = [&](const RID &shader, RID &set0, RID &set1) {
		TypedArray<Ref<RDUniform>> u0;
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 0, bufs_[vox::BUF_GEN_STATE]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 1, bufs_[vox::BUF_GEN_JOBS]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 2, bufs_[vox::BUF_GEN_SCRATCH]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 3, bufs_[vox::BUF_GEN_OPS]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 4, bufs_[vox::BUF_GEN_OPLIST]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, bufs_[vox::BUF_GEN_RECS]));
		u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, bufs_[vox::BUF_GEN_DELTAS]));
		TypedArray<Ref<RDUniform>> u1;
		for (int b = 0; b <= vox::BUF_HEIGHTS; ++b) {
			u1.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, b, bufs_[b]));
		}
		set0 = UniformSetCacheRD::get_cache(shader, 0, u0);
		set1 = UniformSetCacheRD::get_cache(shader, 1, u1);
	};
	RID pa0, pa1, se0, se1;
	// The sector passes as compiled for the rings' cave level (the 0 variant on first use).
	RID sec_shader = gen_sectors_shader_, sec_pipeline = gen_sectors_pipeline_;
	RID bri_shader = gen_bricks_shader_, bri_pipeline = gen_bricks_pipeline_;
	if (gen_cave_level_ == 0) {
		const String def = "#define TG_CAVE_MAX_LEVEL 0\n";
		if (!gen_sectors0_shader_.is_valid()) {
			gen_sectors0_shader_ = compile("res://shaders/gen_sectors.glsl", "VoxelGenSectors0", def);
			gen_bricks0_shader_ = compile("res://shaders/gen_bricks.glsl", "VoxelGenBricks0", def);
			if (gen_sectors0_shader_.is_valid() && gen_bricks0_shader_.is_valid()) {
				gen_sectors0_pipeline_ = rd_->compute_pipeline_create(gen_sectors0_shader_);
				gen_bricks0_pipeline_ = rd_->compute_pipeline_create(gen_bricks0_shader_);
			}
		}
		if (gen_sectors0_pipeline_.is_valid() && gen_bricks0_pipeline_.is_valid()) {
			sec_shader = gen_sectors0_shader_;
			sec_pipeline = gen_sectors0_pipeline_;
			bri_shader = gen_bricks0_shader_;
			bri_pipeline = gen_bricks0_pipeline_;
		}
	}
	RID pas_shader = gen_passes_shader_, pas_pipeline = gen_passes_pipeline_;
	if (gen_is_planet_) {
		// The planet (Docs/PlanetPlan.md sections 5, 12): the passes compiled for it; the
		// rings' chart in the push constant.
		std::memcpy(p.chart, gen_chart_, sizeof(p.chart));
		const int caves = gen_cave_level_ == 0 ? 0 : 2;
		auto it = gen_planet_.find(caves);
		if (it == gen_planet_.end()) {
			make_gen_planet(caves);
			it = gen_planet_.find(caves);
		}
		const GenVariant &v = it->second;
		if (!v.passes_pipeline.is_valid() || !v.sectors_pipeline.is_valid() || !v.bricks_pipeline.is_valid()) {
			return;  // never the flat world's terrain on the planet
		}
		pas_shader = v.passes_shader;
		pas_pipeline = v.passes_pipeline;
		sec_shader = v.sectors_shader;
		sec_pipeline = v.sectors_pipeline;
		bri_shader = v.bricks_shader;
		bri_pipeline = v.bricks_pipeline;
	}
	sets(pas_shader, pa0, pa1);
	sets(gen_bricks_ ? bri_shader : sec_shader, se0, se1);
	// One compute list per pass: the render graph orders them by the buffers they share.
	auto dispatch = [&](const RID &pipeline, const RID &set0, const RID &set1, uint32_t mode, uint32_t groups, int pass) {
		if (groups == 0) {
			return;
		}
		p.mode = mode;
		PackedByteArray push;
		push.resize(sizeof(GenPush));
		std::memcpy(push.ptrw(), &p, sizeof(GenPush));
		const int64_t cl = rd_->compute_list_begin();
		rd_->compute_list_bind_compute_pipeline(cl, pipeline);
		rd_->compute_list_bind_uniform_set(cl, set0, 0);
		rd_->compute_list_bind_uniform_set(cl, set1, 1);
		rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
		rd_->compute_list_dispatch(cl, groups, 1, 1);
		rd_->compute_list_end();
		if (gather_stats_) {
			rd_->capture_timestamp(vformat("VoxelGen p%d", int64_t(pass)));  // per-pass GPU ms (stats only)
		}
	};
	if (gather_stats_) {
		rd_->capture_timestamp("VoxelGen p5");  // the job upload and uniform sets: pass 5
	}
	dispatch(pas_pipeline, pa0, pa1, 0, c.n_col * 16, 0);           // column heights
	dispatch(pas_pipeline, pa0, pa1, 1, (c.n_sec + 255) / 256, 1);  // free old pages
	// Per-brick sector pass (shaders/gen_bricks.glsl): measure every brick, allocate per sector,
	// write every stored brick. One workgroup per brick instead of a sector walking its 64.
	if (gen_bricks_) {
		dispatch(bri_pipeline, se0, se1, 0, c.n_sec * 64, 2);  // measure
		dispatch(bri_pipeline, se0, se1, 2, c.n_sec, 6);       // allocate
		dispatch(bri_pipeline, se0, se1, 1, c.n_sec * 64, 7);  // write
	} else {
		dispatch(sec_pipeline, se0, se1, 0, c.n_sec, 2);      // generate + encode, per sector
	}
	dispatch(pas_pipeline, pa0, pa1, 2, 1, 3);                       // settle the stacks
	dispatch(pas_pipeline, pa0, pa1, 3, vox::MAX_RINGS, 4);          // height pyramids
}

void VoxelRenderer::on_gen_stats(const PackedByteArray &data) {
	gen_stats_in_flight_ = false;
	if (data.size() < 64) {
		return;
	}
	std::lock_guard<std::mutex> lock(stats_mutex_);
	std::memcpy(gen_header_, data.ptr(), 64);
}

void VoxelRenderer::request_samples(const PackedInt32Array &points) {
	std::lock_guard<std::mutex> lock(stats_mutex_);
	sample_request_ = points;
	sample_result_ = PackedInt32Array();
}

PackedInt32Array VoxelRenderer::get_samples() {
	std::lock_guard<std::mutex> lock(stats_mutex_);
	PackedInt32Array r = sample_result_;
	sample_result_ = PackedInt32Array();
	return r;
}

void VoxelRenderer::run_samples() {
	PackedInt32Array pts;
	{
		std::lock_guard<std::mutex> lock(stats_mutex_);
		if (sample_in_flight_ || sample_request_.is_empty()) {
			return;
		}
		pts = sample_request_;
		sample_request_ = PackedInt32Array();
	}
	if (!sample_pipeline_.is_valid() || pts.size() < 4) {
		return;
	}
	const uint32_t count = uint32_t(pts.size() / 4);
	for (RID *r : { &sample_points_, &sample_values_ }) {
		if (r->is_valid()) {
			rd_->free_rid(*r);
		}
	}
	PackedByteArray bytes;
	bytes.resize(int64_t(count) * 16);
	std::memcpy(bytes.ptrw(), pts.ptr(), size_t(count) * 16);
	sample_points_ = rd_->storage_buffer_create(count * 16, bytes);
	sample_values_ = rd_->storage_buffer_create(count * 4);
	TypedArray<Ref<RDUniform>> u0;
	u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 0, sample_points_));
	u0.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 1, sample_values_));
	TypedArray<Ref<RDUniform>> u1;
	for (int b = 0; b < vox::BUF_COUNT; ++b) {
		u1.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, b, bufs_[b]));
	}
	const RID set0 = UniformSetCacheRD::get_cache(sample_shader_, 0, u0);
	const RID set1 = UniformSetCacheRD::get_cache(sample_shader_, 1, u1);
	const uint32_t push_v[4] = { count, 0, 0, 0 };
	PackedByteArray push;
	push.resize(16);
	std::memcpy(push.ptrw(), push_v, 16);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, sample_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	rd_->compute_list_set_push_constant(cl, push, 16);
	rd_->compute_list_dispatch(cl, (count + 63) / 64, 1, 1);
	rd_->compute_list_end();
	sample_in_flight_ = true;
	rd_->buffer_get_data_async(sample_values_, callable_mp_static(&async_samples).bind(int64_t(get_instance_id())), 0, count * 4);
}

void VoxelRenderer::on_samples(const PackedByteArray &data) {
	PackedInt32Array r;
	r.resize(data.size() / 4);
	std::memcpy(r.ptrw(), data.ptr(), size_t(r.size()) * 4);
	std::lock_guard<std::mutex> lock(stats_mutex_);
	sample_in_flight_ = false;
	sample_result_ = r;
}

void VoxelRenderer::read_timestamps() {
	const uint32_t n = rd_->get_captured_timestamps_count();
	uint64_t t_begin = 0, t_march = 0, t_obj = 0, t_lamp = 0, t_lamp_add = 0, t_sun = 0, t_sky = 0, t_air = 0, t_ambient = 0, t_shadow = 0, t_water = 0, t_comp = 0, g_begin = 0, g_end = 0, p_begin = 0, p_end = 0;
	int64_t g_sectors = 0;
	double pass_ms[8] = {};
	uint64_t prev = 0;
	for (uint32_t i = 0; i < n; ++i) {
		const String name = rd_->get_captured_timestamp_name(i);
		if (name.begins_with("VoxelGen p")) {
			// Each pass's time since the timestamp before it (the gen timestamps are in order).
			const uint64_t t = rd_->get_captured_timestamp_gpu_time(i);
			const int k = name.substr(10).to_int();
			if (prev && t >= prev && k >= 0 && k < 8) {
				pass_ms[k] += double(t - prev) / 1.0e6;
			}
			prev = t;
			continue;
		}
		if (name.begins_with("VoxelGen")) {
			prev = rd_->get_captured_timestamp_gpu_time(i);
		}
		if (name == "VoxelGen begin") {
			g_begin = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name.begins_with("VoxelGen end")) {
			g_end = rd_->get_captured_timestamp_gpu_time(i);
			g_sectors = name.get_slice(" ", 2).to_int();
		} else if (name == "VoxelMarch begin") {
			t_begin = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelMarch end") {
			t_march = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelPlanet begin") {
			p_begin = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelPlanet end") {
			p_end = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelObjects end") {
			t_obj = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelLamp end") {
			t_lamp = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelLampAdd end") {
			t_lamp_add = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelSunMap end") {
			t_sun = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelSky end") {
			t_sky = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == String("VoxelAir begin")) {  // the flat world: no planet pass before it
			p_begin = p_end = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == String("VoxelAir end")) {
			t_air = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelAmbient end") {
			t_ambient = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelShadow end") {
			t_shadow = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelWater end") {
			t_water = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelComposite end") {
			t_comp = rd_->get_captured_timestamp_gpu_time(i);
		}
	}
	if (g_begin && g_end >= g_begin) {
		std::lock_guard<std::mutex> lock(stats_mutex_);
		gen_gpu_ms_ = double(g_end - g_begin) / 1.0e6;
		gen_cost_ms_ = gen_gpu_ms_;
		gen_cost_sectors_ = uint32_t(g_sectors);  // handed to the rings by sync_world
		for (int k = 0; k < 8; ++k) {
			gen_pass_ms_[k] = pass_ms[k];
		}
	}
	// The planet pass (after the march, the objects and the water, or alone): its own time; the
	// composite is timed from its end.
	const double planet_ms = (p_begin && p_end >= p_begin) ? double(p_end - p_begin) / 1.0e6 : 0.0;
	if (p_begin && p_end >= p_begin) {
		std::lock_guard<std::mutex> lock(stats_mutex_);
		planet_gpu_ms_ = planet_ms;
		const uint64_t a_end = std::max(p_end, t_air);
		air_gpu_ms_ = double(a_end - p_end) / 1.0e6;
		if (!t_begin) {
			march_gpu_ms_ = 0.0;
			if (t_comp >= a_end) {
				composite_gpu_ms_ = double(t_comp - a_end) / 1.0e6;
			}
		}
	}
	if (t_begin && t_march >= t_begin) {
		std::lock_guard<std::mutex> lock(stats_mutex_);
		march_gpu_ms_ = double(t_march - t_begin) / 1.0e6;  // nanoseconds
		const uint64_t t_before_lamp = t_obj >= t_march ? t_obj : t_march;
		const uint64_t t_before_sky = std::max(t_before_lamp, t_lamp), t_map = std::max(t_before_sky, t_sun);
		sky_gpu_ms_ = t_sky >= t_map ? double(t_sky - t_map) / 1.0e6 : 0.0;
		if (t_sun) {  // (every other frame)
			sun_map_gpu_ms_ = double(t_map - t_before_sky) / 1.0e6;
		}
		const uint64_t t_before_ambient = std::max(t_map, t_sky);
		ambient_gpu_ms_ = t_ambient >= t_before_ambient ? double(t_ambient - t_before_ambient) / 1.0e6 : 0.0;
		const uint64_t t_before_shadow = std::max(t_before_ambient, t_ambient);
		shadow_gpu_ms_ = t_shadow >= t_before_shadow ? double(t_shadow - t_before_shadow) / 1.0e6 : 0.0;
		const uint64_t t_before_add = std::max(t_before_shadow, t_shadow);
		const uint64_t t_before_water = std::max(t_before_add, t_lamp_add);
		lamp_gpu_ms_ = double((t_before_sky - t_before_lamp) + (t_before_water - t_before_add)) / 1.0e6;  // both its dispatches
		water_gpu_ms_ = t_water >= t_before_water ? double(t_water - t_before_water) / 1.0e6 : 0.0;
		const uint64_t t_before_comp = std::max(std::max(p_end, t_air), t_water >= t_before_water ? t_water : t_before_water);
		objects_gpu_ms_ = t_obj >= t_march ? double(t_obj - t_march) / 1.0e6 : 0.0;
		if (t_comp >= t_before_comp) {
			composite_gpu_ms_ = double(t_comp - t_before_comp) / 1.0e6;
		}
	}
}

void VoxelRenderer::on_stats(const PackedByteArray &data) {
	stats_in_flight_ = false;
	if (data.size() < 28) {
		return;
	}
	uint32_t v[7];
	std::memcpy(v, data.ptr(), 28);
	std::lock_guard<std::mutex> lock(stats_mutex_);
	steps_sum_ = v[0];
	steps_max_ = v[1];
	rays_ = v[2];
	hits_ = v[3];
	group_max_avg_ = v[6] ? double(v[5]) / double(v[6]) : 0.0;
	motion_px_avg_ = v[3] ? double(v[4]) / 16.0 / double(v[3]) : 0.0;
}

void VoxelRenderer::_render_callback(int32_t p_type, RenderData *p_render_data) {
	if (p_type != EFFECT_CALLBACK_TYPE_POST_OPAQUE || !p_render_data) {
		return;
	}
	const vox::PlanetUse use(planet_state_);
	const auto t0 = std::chrono::steady_clock::now();
	if (!ensure_init()) {
		return;
	}
	Ref<RenderSceneBuffersRD> rb = p_render_data->get_render_scene_buffers();
	RenderSceneDataRD *sd = Object::cast_to<RenderSceneDataRD>(p_render_data->get_render_scene_data());
	if (rb.is_null() || !sd) {
		return;
	}
	const Vector2i size = rb->get_internal_size();
	if (size.x <= 0 || size.y <= 0) {
		return;
	}
	read_timestamps();
	// On the planet, every face's generation passes are made in the first frames, one face a frame:
	// rings moving to a face (built by a hidden renderer) never wait for them (~10-35 ms a face).
	{
		bool on_planet;
		{
			std::lock_guard<std::mutex> lock(settings_mutex_);
			on_planet = planet_.is_valid();
		}
		if (on_planet && gen_planet_.empty()) {
			make_gen_planet(5);
		}
	}
	sync_world();
	send_grids();
	if (hidden_) {
		prev_depth_ok_ = false;
		prev_sky_ok_ = false;
		std::lock_guard<std::mutex> lock(stats_mutex_);
		callback_cpu_ms_ = ms_since(t0);
		status_ = "ok (hidden)";
		return;
	}
	{
		// The planet alone (no rings, no world): its pass draws every pixel.
		bool planet_only = false;
		float sun_dir[4], sun_color[4], sky_color[4], ground_color[4];
		{
			std::lock_guard<std::mutex> lock(settings_mutex_);
			planet_only = planet_.is_valid() && world_.is_null() && rings_.is_null();
			const float l[4][4] = { { sun_dir_.x, sun_dir_.y, sun_dir_.z, 0 }, { sun_color_.r, sun_color_.g, sun_color_.b, 0 },
				{ sky_color_.r, sky_color_.g, sky_color_.b, 0 }, { ground_color_.r, ground_color_.g, ground_color_.b, 0 } };
			std::memcpy(sun_dir, l[0], 16);
			std::memcpy(sun_color, l[1], 16);
			std::memcpy(sky_color, l[2], 16);
			std::memcpy(ground_color, l[3], 16);
		}
		if (planet_only) {
			ensure_images(size);
			run_planet(sd, size, false, sun_dir, sun_color, sky_color, ground_color);
			const bool vel = run_composite(rb, sd, size);
			std::lock_guard<std::mutex> lock(stats_mutex_);
			callback_cpu_ms_ = ms_since(t0);
			internal_size_ = size;
			status_ = vel ? "ok (planet)" : "ok (planet, no velocity buffer)";
			return;
		}
	}
	if (!bufs_[0].is_valid()) {
		return;
	}
	run_samples();
	if (gather_stats_ && cap_.gen.first_ring && !gen_stats_in_flight_ && bufs_[vox::BUF_GEN_STATE].is_valid()) {
		gen_stats_in_flight_ = true;
		rd_->buffer_copy(bufs_[vox::BUF_GEN_STATE], gen_state_read_buf_, 0, 0, 64);
		rd_->buffer_get_data_async(gen_state_read_buf_, callable_mp_static(&async_gen_stats).bind(int64_t(get_instance_id())), 0, 64);
	}
	ensure_images(size);

	Ref<VoxelWorld> w;
	Ref<VoxelRings> rg;
	MarchPush pc{};
	Lamp lamp;
	lamp_lit_ = false;
	lights_seen_ = 0;
	light_frame_++;
	update_space();
	sky_seen_ = false;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		w = world_;
		rg = rings_;
		lamp = { std::max(lamp_mode_, lights_mode_), lamp_offset_, lamp_mode_ != 0 ? lamp_strength_ : 0.0f, lamp_reach_, lights_mode_ != 0 ? lights_ : PackedFloat32Array() };
		pc.sun_dir[0] = sun_dir_.x;
		pc.sun_dir[1] = sun_dir_.y;
		pc.sun_dir[2] = sun_dir_.z;
		pc.sun_color[0] = sun_color_.r;
		pc.sun_color[1] = sun_color_.g;
		pc.sun_color[2] = sun_color_.b;
		pc.sky_color[0] = sky_color_.r;
		pc.sky_color[1] = sky_color_.g;
		pc.sky_color[2] = sky_color_.b;
		pc.ground_color[0] = ground_color_.r;
		pc.ground_color[1] = ground_color_.g;
		pc.ground_color[2] = ground_color_.b;
	}
	if (w.is_null() && rg.is_null()) {
		return;
	}
	const bool rings_mode = rg.is_valid() && rings_pipeline_.is_valid();
	if (rg.is_valid() && !rings_mode) {
		return;
	}
	if (rings_mode) {
		w = Ref<VoxelWorld>();
	}
	glass_seen_ = false;
	bool sun_split = false;  // the march and the objects keep the sun's part apart, run_shadow or run_ambient adds it
	bool shadows = false;    // run_shadow runs
	bool ambient = false;    // run_ambient runs
	PackedByteArray push;
	PackedByteArray march_push;  // what the march gets (the planet's: push and the chart)
	RID shader, pipeline;
	RID map_buf;  // the planet's height map, for its march
	int nbufs = vox::BUF_RINGS;  // the Phase 0 march has no ring windows
	if (rings_mode) {
		RingsPush rp{};
		const double vs = rg->get_voxel_size();
		const Vector3 cam = sd->get_cam_transform().origin;
		// The camera in the rings' grid (on a planet: the face's grid, core/planet.h).
		double c[3];
		rg->to_grid(cam, c);
		const bool planet = rg->is_planet();
		for (int a = 0; a < 3; ++a) {
			rp.cam[a] = int32_t(std::floor(c[a]));
			rp.cam_frac[a] = float(c[a] - std::floor(c[a]));
		}
		rp.cam[3] = rg->get_ring_count();
		rp.cam_frac[3] = float(vs);
		water_seed_ = uint32_t(rg->get_seed());
		std::memcpy(rp.sun_dir, pc.sun_dir, sizeof(rp.sun_dir));
		std::memcpy(rp.sun_color, pc.sun_color, sizeof(rp.sun_color));
		std::memcpy(rp.sky_color, pc.sky_color, sizeof(rp.sky_color));
		std::memcpy(rp.ground_color, pc.ground_color, sizeof(rp.ground_color));
		rp.sun_dir[3] = float(std::max(1, int(step_cap_)));
		rp.sun_color[3] = gather_stats_ ? 1.0f : 0.0f;
		rp.sky_color[3] = float(int(debug_view_));
		rp.size[0] = size.x;
		rp.size[1] = size.y;
		rp.frame = frame_++;
		// The other debug views draw what they show whole: nothing is kept apart for them.
		const int view = int(rp.sky_color[3]);
		shadows = sun_shadows_ != 0 && (view == 0 || view == DEBUG_VIEW_SHADOW) && (planet ? planet_shadow_pipeline_ : shadow_pipeline_).is_valid();
		ambient = (ambient_shade_ != 0 || ambient_share_ >= 0.0f) && (view == 0 || view == DEBUG_VIEW_AMBIENT || view == DEBUG_VIEW_BOUNCE) && (planet ? planet_ambient_pipeline_ : ambient_pipeline_).is_valid();
		lamp_lit_ = lamp.mode != 0 && ((lamp.strength > 0.0f && lamp.reach > 0.0f) || lamp.others.size() >= LIGHT_FLOATS) && view == 0 && (planet ? planet_lamp_pipeline_ : lamp_pipeline_).is_valid();
		sun_split = shadows || ambient || lamp_lit_;
		rp.flags = (uint32_t(int(march_flags_)) & ~RINGS_FLAG_SUN_SPLIT) | (sun_split ? RINGS_FLAG_SUN_SPLIT : 0u);
		push.resize(sizeof(RingsPush));
		glass_seen_ = glass_ && make_glass(planet);
		shader = glass_seen_ && !planet ? glass_march_.shader : rings_shader_;
		pipeline = glass_seen_ && !planet ? glass_march_.pipeline : rings_pipeline_;
		std::memcpy(push.ptrw(), &rp, sizeof(RingsPush));
		march_push = push;
		if (planet) {
			if (!planet_march_pipeline_.is_valid()) {
				return;
			}
			// The planet's march: the rings' chart after RingsPush (the water and bodies passes keep
			// RingsPush alone).
			PlanetRingsPush pp{};
			pp.r = rp;
			std::memcpy(pp.chart, rg->planet_chart_q(), sizeof(pp.chart));
			Ref<VoxelPlanet> on;
			{
				std::lock_guard<std::mutex> lock(settings_mutex_);
				on = planet_;
			}
			if (on.is_valid() && on->get_map_size() > 0) {
				update_planet_map(on);
				if (far_smooth_ && planet_map_buf_.is_valid()) {
					pp.r.flags |= uint32_t(on->get_map_size()) << 8;  // bits 8-23: the map's size, 0: no smooth shading
				}
			}
			map_buf = planet_map_buf_.is_valid() ? planet_map_buf_ : water_tiles_buf_;
			march_push.resize(sizeof(PlanetRingsPush));
			std::memcpy(march_push.ptrw(), &pp, sizeof(PlanetRingsPush));
			shader = glass_seen_ ? glass_march_.shader : planet_march_shader_;
			pipeline = glass_seen_ ? glass_march_.pipeline : planet_march_pipeline_;
		}
		nbufs = vox::BUF_COUNT;
	}
	if (!rings_mode) {
	const Vector3i sectors = w->get_size_sectors();
	const Vector3 origin = w->get_origin();
	const bool stats = gather_stats_;
	pc.grid[0] = sectors.x;
	pc.grid[1] = sectors.y;
	pc.grid[2] = sectors.z;
	pc.grid[3] = debug_view_;
	pc.origin[0] = origin.x;
	pc.origin[1] = origin.y;
	pc.origin[2] = origin.z;
	pc.origin[3] = w->get_voxel_size();
	pc.sun_dir[3] = float(std::max(1, int(step_cap_)));
	pc.sun_color[3] = stats ? 1.0f : 0.0f;
	pc.size[0] = size.x;
	pc.size[1] = size.y;
	pc.frame = frame_++;
	const int mflags = march_flags_;
	pc.flags = uint32_t(mflags) & ~16u;  // bit 16 picks the int64 pipeline instead
	pc.sky_color[3] = lod_distance_ / std::max(1e-6f, w->get_voxel_size());
	const bool use64 = (mflags & 16) && march64_pipeline_.is_valid();
	shader = use64 ? march64_shader_ : march_shader_;
	pipeline = use64 ? march64_pipeline_ : march_pipeline_;
	if (mflags & 64) {
		const uint32_t vflags = uint32_t(mflags) & (use64 ? ~0u : ~16u);
		if (const MarchVariant *v = variant(vflags, debug_view_, gather_stats_)) {
			shader = v->shader;
			pipeline = v->pipeline;
		}
	}
	push.resize(sizeof(MarchPush));
	std::memcpy(push.ptrw(), &pc, sizeof(MarchPush));
	}
	const bool stats = gather_stats_;

	TypedArray<Ref<RDUniform>> frame_uniforms;
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_depth_));
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_normal_));
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_velocity_));
	frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, stats_buf_));
	if (rings_mode) {
		frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_sun_));
	}
	if (glass_seen_) {
		frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 9, img_glass_));
		frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_glass_normal_));
	}
	if (map_buf.is_valid()) {
		frame_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 8, map_buf));
	}
	TypedArray<Ref<RDUniform>> world_uniforms;
	for (int b = 0; b < nbufs; ++b) {
		world_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, b, bufs_[b]));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, frame_uniforms);
	const RID set1 = UniformSetCacheRD::get_cache(shader, 1, world_uniforms);

	if (stats && !stats_in_flight_) {
		rd_->buffer_clear(stats_buf_, 0, 32);
	}
	const uint32_t tiles = uint32_t((size.x + 7) / 8) * uint32_t((size.y + 7) / 8);
	rd_->capture_timestamp("VoxelMarch begin");
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, pipeline);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	if (march_push.is_empty()) {
		march_push = push;
	}
	rd_->compute_list_set_push_constant(cl, march_push, uint32_t(march_push.size()));
	rd_->compute_list_dispatch(cl, tiles, 1, 1);
	rd_->compute_list_end();
	rd_->capture_timestamp("VoxelMarch end");
	if (stats && !stats_in_flight_) {
		stats_in_flight_ = true;
		rd_->buffer_get_data_async(stats_buf_, callable_mp_static(&async_stats).bind(int64_t(get_instance_id())), 0, 32);
	}

	// Voxel bodies over the march's output (rings mode only).
	if (rings_mode) {
		const float *chart = rg->is_planet() ? rg->planet_chart_q() : nullptr;
		const uint32_t drawn = run_objects(sd, push, size, chart);
		if (drawn > 0) {
			rd_->capture_timestamp("VoxelObjects end");
		}
		if (!lamp_lit_ && !light_maps_.empty()) {  // all out
			for (const auto &m : light_maps_) {
				light_slots_.push_back(m.second.slot);
			}
			light_maps_.clear();
			lights_changed_ = light_frame_;
		}
		if (lamp_lit_) {
			run_lamp(sd, push, world_uniforms, size, drawn, lamp, false, false, chart);
			rd_->capture_timestamp("VoxelLamp end");
		}
		if (chart) {
			run_sun_map(sd, push, world_uniforms, drawn, chart);
		}
		if (ambient) {
			const bool sky = ambient_shade_ == 2 && run_sky(sd, push, world_uniforms, size, drawn, chart);
			sky_seen_ = sky;
			if (sky) {
				rd_->capture_timestamp("VoxelSky end");
			}
			run_ambient(sd, push, world_uniforms, size, drawn, !shadows, sky, chart);
			rd_->capture_timestamp("VoxelAmbient end");
		}
		if (!ambient || ambient_shade_ != 2) {
			prev_sky_ok_ = false;
		}
		if (shadows) {
			run_shadow(sd, push, world_uniforms, size, drawn, chart);
			rd_->capture_timestamp("VoxelShadow end");
		}
		if (lamp_lit_) {
			run_lamp(sd, push, world_uniforms, size, drawn, lamp, true, !shadows && !ambient, chart);
			rd_->capture_timestamp("VoxelLampAdd end");
		}
		if (run_water(sd, push, size, chart)) {
			rd_->capture_timestamp("VoxelWater end");
		}
		// The planet past the voxels, the sea over them all, the haze.
		const AirRays rays{ push, world_uniforms, drawn, chart };
		if (chart) {
			run_planet(sd, size, true, pc.sun_dir, pc.sun_color, pc.sky_color, pc.ground_color, &rays);
		} else {
			rd_->capture_timestamp("VoxelAir begin");
			run_air(sd, size, pc.sun_dir, pc.sun_color, pc.sky_color, pc.ground_color, FLAT_HIGHEST_M, 0.0f, &rays);
		}
	}

	const bool velocity_ok = run_composite(rb, sd, size);

	std::lock_guard<std::mutex> lock(stats_mutex_);
	callback_cpu_ms_ = ms_since(t0);
	internal_size_ = size;
	status_ = velocity_ok ? "ok" : "ok (no velocity buffer)";
}

bool VoxelRenderer::run_composite(const Ref<RenderSceneBuffersRD> &rb, RenderSceneDataRD *sd, Vector2i size) {
	// Composite into Godot's own framebuffer: colour, velocity, depth.
	const RID color = rb->get_color_texture();
	const RID depth = rb->get_depth_texture();
	const RID velocity = rb->get_velocity_texture();
	if (color.is_valid() && depth.is_valid() && velocity.is_valid()) {
		TypedArray<RID> attachments;
		attachments.push_back(color);
		attachments.push_back(velocity);
		attachments.push_back(depth);
		const RID fb = FramebufferCacheRD::get_cache_multipass(attachments, TypedArray<RDFramebufferPass>(), 1);
		const int64_t fmt = rd_->framebuffer_get_format(fb);
		if (fmt != comp_fb_format_ || !comp_pipeline_.is_valid()) {
			if (comp_pipeline_.is_valid()) {
				rd_->free_rid(comp_pipeline_);
			}
			Ref<RDPipelineRasterizationState> raster;
			raster.instantiate();
			Ref<RDPipelineMultisampleState> ms;
			ms.instantiate();
			Ref<RDPipelineDepthStencilState> ds;
			ds.instantiate();
			ds->set_enable_depth_test(true);
			ds->set_enable_depth_write(true);
			ds->set_depth_compare_operator(RenderingDevice::COMPARE_OP_GREATER_OR_EQUAL);  // reverse Z
			Ref<RDPipelineColorBlendState> blend;
			blend.instantiate();
			TypedArray<RDPipelineColorBlendStateAttachment> atts;
			for (int i = 0; i < 2; ++i) {
				Ref<RDPipelineColorBlendStateAttachment> a;
				a.instantiate();
				atts.push_back(a);
			}
			blend->set_attachments(atts);
			comp_pipeline_ = rd_->render_pipeline_create(comp_shader_, fmt, -1, RenderingDevice::RENDER_PRIMITIVE_TRIANGLES, raster, ms, ds, blend);
			comp_fb_format_ = fmt;
		}
		TypedArray<Ref<RDUniform>> comp_uniforms;
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 0, img_color_));
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_depth_));
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_velocity_));
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 3, sd->get_uniform_buffer()));
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_prev_depth_));
		comp_uniforms.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 5, img_normal_));
		const RID cset = UniformSetCacheRD::get_cache(comp_shader_, 0, comp_uniforms);
		struct CompositePush {
			int32_t size[2];
			float reactive;
			uint32_t dug;
		} cp{ { size.x, size.y }, prev_depth_ok_ && rb->get_scaling_3d_mode() == RenderingServer::VIEWPORT_SCALING_3D_MODE_FSR2 ? new_reactive_.load() : 0.0f, dug_frames_ > 0 ? 1u : 0u };
		dug_frames_ = std::max(0, dug_frames_ - 1);
		static_assert(sizeof(CompositePush) == 16, "push constant layout");
		PackedByteArray push;
		push.resize(sizeof(CompositePush));
		std::memcpy(push.ptrw(), &cp, sizeof(CompositePush));
		const int64_t dl = rd_->draw_list_begin(fb, RenderingDevice::DRAW_DEFAULT_ALL);
		rd_->draw_list_bind_render_pipeline(dl, comp_pipeline_);
		rd_->draw_list_bind_uniform_set(dl, cset, 0);
		rd_->draw_list_set_push_constant(dl, push, uint32_t(push.size()));
		rd_->draw_list_draw(dl, false, 1, 3);
		rd_->draw_list_end();
		rd_->capture_timestamp("VoxelComposite end");
		std::swap(img_depth_, img_prev_depth_);  // for the next frame's composite
		prev_depth_ok_ = true;
	}

	return velocity.is_valid();
}

// The planet's height map brought up to date in this renderer's buffer: the march reads it (the smooth shading of
// far ground), then the planet pass.
void VoxelRenderer::update_planet_map(const Ref<VoxelPlanet> &planet) {
	bool full = false;
	std::vector<VoxelPlanet::MapUpload> ups;
	if (!planet_map_buf_.is_valid()) {
		planet_map_version_ = 0;
	}
	planet->take_map(planet_map_version_, full, ups);
	for (const VoxelPlanet::MapUpload &m : ups) {
		PackedByteArray b;
		b.resize(int64_t(m.data.size() * 4));
		std::memcpy(b.ptrw(), m.data.data(), m.data.size() * 4);
		if (full) {
			if (planet_map_buf_.is_valid()) {
				rd_->free_rid(planet_map_buf_);
			}
			planet_map_buf_ = rd_->storage_buffer_create(uint32_t(b.size()), b);
		} else {
			rd_->buffer_update(planet_map_buf_, m.offset * 4u, uint32_t(b.size()), b);
		}
	}
}

// Where the other bodies are, for all the passes (Space.frame).
void VoxelRenderer::update_space() {
	eye_sun_ = eye_soft_ = 1.0f;
	std::lock_guard<std::mutex> lock(settings_mutex_);
	if (space_bodies_.size() * 16 == SPACE_BYTES) {
		PackedByteArray b;
		b.resize(SPACE_BYTES);
		float *v = reinterpret_cast<float *>(b.ptrw());
		for (int64_t k = 0; k < space_bodies_.size(); ++k) {
			for (int c = 0; c < 4; ++c) {
				v[k * 4 + c] = float(space_bodies_[k][c]);
			}
		}
		rd_->buffer_update(space_buf_, 0, SPACE_BYTES, b);
	}
	if (space_bodies_.size() * 16 == SPACE_BYTES && space_bodies_[67].w > 0.0) {
		eye_sun_ = float(space_bodies_[68].x);
		eye_soft_ = float(space_bodies_[68].y);
	}
}

bool VoxelRenderer::run_planet(RenderSceneDataRD *sd, Vector2i size, bool keep_voxels, const float sun_dir[4], const float sun_color[4], const float sky_color[4], const float ground_color[4], const AirRays *rays) {
	const float *chart = rays ? rays->chart : nullptr;
	Ref<VoxelPlanet> planet;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		planet = planet_;
	}
	if (planet.is_null() || !planet_pipeline_.is_valid() || planet->get_map_size() <= 0 || !water_tiles_buf_.is_valid()) {
		return false;
	}
	// The height map: whole the first time, then only the stretches edits changed (section 15).
	update_planet_map(planet);
	struct PlanetPush {
		float sun_dir[4], sun_color[4], sky_color[4], ground_color[4];
		int32_t size[2];
		uint32_t seed, water;
		float chart[4];
		float air[4];   // clouds.glslinc
		float dark[4];  // x: 1 when img_sky_soft_ holds this frame's sky; y: sky_floor; z: eye_open
	} pp{};
	static_assert(sizeof(PlanetPush) == 128, "push constant layout");
	std::memcpy(pp.sun_dir, sun_dir, 16);
	std::memcpy(pp.sun_color, sun_color, 16);
	// (From the water on the sky's light is as it is at the camera; before it the ambient pass sees to an eclipse's shadow.)
	for (int k = 0; k < 3; ++k) {
		pp.sky_color[k] = sky_color[k] * eye_soft_;
		pp.ground_color[k] = ground_color[k] * eye_soft_;
	}
	float air_sky[4], air_ground[4];
	std::memcpy(air_sky, pp.sky_color, 16);
	std::memcpy(air_ground, pp.ground_color, 16);
	pp.sun_dir[3] = VoxelWater::pass_time();
	pp.sun_color[3] = keep_voxels ? 1.0f : 0.0f;
	pp.sky_color[3] = float(planet->get_map_size());
	pp.ground_color[3] = planet->get_radius() + planet->get_max_height();
	pp.size[0] = size.x;
	pp.size[1] = size.y;
	pp.seed = uint32_t(planet->get_seed());
	pp.water = chart ? planet_water_ : 0u;
	pp.chart[3] = 1.0f;
	pp.air[0] = clouds_;
	pp.air[1] = cloud_turn();
	pp.dark[0] = keep_voxels && sky_seen_ ? 1.0f : 0.0f;
	pp.dark[1] = sky_floor_;
	pp.dark[2] = eye_open_;
	if (chart) {
		std::memcpy(pp.chart, chart, 16);
	}
	PackedByteArray push;
	push.resize(sizeof(PlanetPush));
	std::memcpy(push.ptrw(), &pp, sizeof(PlanetPush));
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_velocity_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, planet_map_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, water_tiles_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 7, water_cols_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 8, img_sky_soft_));
	u.push_back(make_sampled(9, cloud_sampler_, cloud_noise_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 10, space_buf_));
	RID balls[2];
	space_balls(balls);
	u.push_back(make_sampled(11, space_sampler_, balls[0]));
	u.push_back(make_sampled(12, space_sampler_, balls[1]));
	const RID set0 = UniformSetCacheRD::get_cache(planet_shader_, 0, u);
	rd_->capture_timestamp("VoxelPlanet begin");
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, planet_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
	rd_->capture_timestamp("VoxelPlanet end");
	run_air(sd, size, sun_dir, sun_color, air_sky, air_ground, float(planet->get_max_height()), float(planet->get_map_size()), rays);
	return true;
}

float VoxelRenderer::cloud_turn() const {
	return cloud_turn_ >= 0.0f ? cloud_turn_.load() : float(std::fmod(double(VoxelWater::pass_time()) * CLOUD_WIND, 6.283185307179586));
}

// Makes what `make` makes on a thread of its own; true once it is done.
bool VoxelRenderer::make_late(Late &l, std::function<void()> make) {
	if (!l.thread.joinable() && !l.made.load()) {
		l.thread = std::thread([&l, make]() {
			make();
			l.made = true;
		});
	}
	return l.made.load();
}

void VoxelRenderer::make_variant(MarchVariant &v, const char *file, const String &name, const String &defines) {
	v.shader = compile(file, name, defines);
	if (v.shader.is_valid()) {
		v.pipeline = rd_->compute_pipeline_create(v.shader);
	}
}

// The passes that rays through glass need: made when there is glass for the first time (2 to 3 s of the driver's time).
// Until they are done glass is drawn as stone of its colour.
bool VoxelRenderer::make_glass(bool planet) {
	const bool made = make_late(glass_late_, [this, planet]() {
		const auto t0 = std::chrono::steady_clock::now();
		const String world = planet ? "Planet" : "Flat", def = planet ? "#define PLANET\n#define GLASS\n" : "#define GLASS\n";
		make_variant(glass_march_, planet ? "res://shaders/voxel_planet_march.glsl" : "res://shaders/voxel_rings_march.glsl", "VoxelMarchGlass" + world, "#define GLASS\n");
		make_variant(glass_objects_, "res://shaders/voxel_objects.glsl", "VoxelObjectsGlass", "#define GLASS\n");
		make_variant(glass_shadow_, "res://shaders/voxel_shadow.glsl", "VoxelShadowGlass" + world, def);
		make_variant(glass_sky_, "res://shaders/voxel_sky.glsl", "VoxelSkyGlass" + world, def);
		if (planet) {
			make_variant(glass_sun_map_, "res://shaders/voxel_sun_map.glsl", "VoxelSunMapGlass", def);
			make_variant(glass_light_map_, "res://shaders/voxel_lamp.glsl", "VoxelLightMapGlass", def + String("#define LIGHT_MAP\n"));
			make_variant(glass_bounce_, "res://shaders/voxel_sky.glsl", "VoxelSkyBounceGlass", def + String("#define BOUNCE\n"));
		}
		make_variant(glass_lamp_, "res://shaders/voxel_lamp.glsl", "VoxelLampGlass" + world, def);
		make_variant(glass_air_, "res://shaders/voxel_air.glsl", "VoxelAirGlass" + world, planet ? "#define RAYS\n#define GLASS\n" : "#define FLAT\n#define RAYS\n#define GLASS\n");
		glass_ms_ = ms_since(t0);
	});
	if (!made) {
		return false;
	}
	for (const MarchVariant *v : { &glass_march_, &glass_objects_, &glass_shadow_, &glass_sky_, &glass_lamp_, &glass_air_, planet ? &glass_bounce_ : &glass_air_ }) {
		if (!v->pipeline.is_valid()) {
			return false;
		}
	}
	return true;
}

// The air pass with the voxels at hand: for light shafts, and for all of the flat world's air.
bool VoxelRenderer::make_rays(bool planet) {
	return make_late(rays_late_, [this, planet]() {
		make_variant(rays_air_, "res://shaders/voxel_air.glsl", planet ? "VoxelAirRays" : "VoxelAirFlat", planet ? "#define RAYS\n" : "#define FLAT\n#define RAYS\n");
	}) && rays_air_.pipeline.is_valid();
}

// Clouds, fog, light shafts and glass over all the rest (voxel_air.glsl). `highest`: the highest ground, metres over the sea.
void VoxelRenderer::space_balls(RID out[2]) {
	out[0] = out[1] = space_none_;
	std::lock_guard<std::mutex> lock(settings_mutex_);
	if (space_colour_.is_valid() && space_shape_.is_valid()) {
		RenderingServer *rs = RenderingServer::get_singleton();
		const RID c = rs->texture_get_rd_texture(space_colour_->get_rid()), s = rs->texture_get_rd_texture(space_shape_->get_rid());
		if (c.is_valid() && s.is_valid()) {
			out[0] = c;
			out[1] = s;
		}
	}
}

void VoxelRenderer::run_air(RenderSceneDataRD *sd, Vector2i size, const float sun_dir[4], const float sun_color[4], const float sky_color[4], const float ground_color[4], float highest, float map_size, const AirRays *rays) {
	const bool flat = rays && !rays->chart;
	const bool in_sea = flat ? flat_in_sea_ : (planet_water_ & 512u) != 0u;
	const bool glass = glass_seen_ && debug_view_ == 0;
	bool shafts = light_shafts_ && rays && !in_sea && debug_view_ == 0;
	bool thick = (clouds_ > 0.0f || ground_fog_ > 0.0f || shafts) && !in_sea && debug_view_ == 0;
	const MarchVariant *with_rays = nullptr;
	if (glass) {
		with_rays = &glass_air_;
	} else if (thick && (flat || shafts) && make_rays(!flat)) {
		with_rays = &rays_air_;
	}
	if (!with_rays) {
		shafts = false;
		thick = thick && !flat && (clouds_ > 0.0f || ground_fog_ > 0.0f);
	}
	if (!air_pipeline_.is_valid() || (!thick && !glass)) {
		prev_air_ok_ = false;
		prev_beams_ok_ = false;
		return;
	}
	std::swap(img_air_, img_prev_air_);
	std::swap(img_way_, img_prev_way_);
	AirParams ap{};
	std::memcpy(ap.sun_dir, sun_dir, 16);
	std::memcpy(ap.sun_color, sun_color, 16);
	std::memcpy(ap.sky_color, sky_color, 16);
	std::memcpy(ap.ground_color, ground_color, 16);
	ap.sun_dir[3] = float(frame_ & 1023u);
	ap.sun_color[3] = float((prev_air_ok_ && thick ? AIR_BEFORE : 0) | (glass ? AIR_GLASS : 0) | (clouds_ > 0.0f || ground_fog_ > 0.0f ? (thick ? AIR_THICK : 0) : 0) | (shafts ? AIR_SHAFTS : 0));
	ap.sky_color[3] = map_size;
	ap.ground_color[3] = highest;
	ap.air[0] = clouds_;
	ap.air[1] = cloud_turn();
	ap.air[2] = ground_fog_;
	ap.size[0] = size.x;
	ap.size[1] = size.y;
	ap.dark[0] = sky_seen_ ? sky_floor_.load() : 1.0f;
	ap.dark[1] = eye_open_;
	if (rays) {
		RingsPush rp;
		std::memcpy(&rp, rays->rings_push.ptr(), sizeof(RingsPush));
		std::memcpy(ap.cam, rp.cam, sizeof(ap.cam));
		std::memcpy(ap.cam_frac, rp.cam_frac, sizeof(ap.cam_frac));
		if (rays->chart) {
			std::memcpy(ap.chart, rays->chart, sizeof(ap.chart));
		}
		ap.objects = rays->objects;
	}
	PackedByteArray params;
	params.resize(sizeof(AirParams));
	std::memcpy(params.ptrw(), &ap, sizeof(AirParams));
	rd_->buffer_update(air_params_buf_, 0, sizeof(AirParams), params);
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_velocity_));
	if (!flat) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, planet_map_buf_));
	}
	u.push_back(make_sampled(6, cloud_sampler_, cloud_noise_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_air_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 8, img_prev_air_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 9, img_way_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_prev_way_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 11, img_glass_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 12, img_glass_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 13, air_params_buf_));
	if (!flat) {
		RID balls[2];
		space_balls(balls);
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 19, space_buf_));
		u.push_back(make_sampled(20, space_sampler_, balls[0]));
		u.push_back(make_sampled(21, space_sampler_, balls[1]));
	}
	if (with_rays) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 14, objects_buf_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 15, pool_buf_));
		std::swap(vol_beams_, vol_prev_beams_);
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 16, vol_beams_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 17, vol_prev_beams_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 18, vol_beams_sum_));
		if (!flat) {
			u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 22, sun_map_buf_));
		}
	}
	const RID shader = with_rays ? with_rays->shader : air_shader_;
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	// (2, 3: the beams, before the two.)
	for (const int32_t step : { 2, 3, 0, 1 }) {
		if ((step >= 2 && !shafts) || (step == 0 && !(clouds_ > 0.0f || ground_fog_ > 0.0f))) {
			continue;
		}
		const int32_t which[4] = { step, shafts && prev_beams_ok_ ? 1 : 0, 0, 0 };
		PackedByteArray push;
		push.resize(sizeof(which));
		std::memcpy(push.ptrw(), which, sizeof(which));
		const int cell = step == 0 ? 16 : 8;
		const int64_t cl = rd_->compute_list_begin();
		rd_->compute_list_bind_compute_pipeline(cl, with_rays ? with_rays->pipeline : air_pipeline_);
		rd_->compute_list_bind_uniform_set(cl, set0, 0);
		if (with_rays) {
			rd_->compute_list_bind_uniform_set(cl, UniformSetCacheRD::get_cache(shader, 1, rays->world_uniforms), 1);
		}
		rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
		if (step >= 2) {
			rd_->compute_list_dispatch(cl, (BEAMS_X + 7) / 8, (BEAMS_Y + 7) / 8, step == 2 ? BEAMS_Z : 1);
		} else {
			rd_->compute_list_dispatch(cl, uint32_t((size.x + cell - 1) / cell), uint32_t((size.y + cell - 1) / cell), 1);
		}
		rd_->compute_list_end();
	}
	prev_beams_ok_ = shafts;
	prev_air_ok_ = clouds_ > 0.0f || ground_fog_ > 0.0f;
	rd_->capture_timestamp("VoxelAir end");
}

// The water pass (Docs/WaterPlan.md step 2): the water's packed tile uploads (buffer_update: uploads,
// never a read-back), then shaders/voxel_water.glsl over the march's images when any slot near the
// camera holds water. Returns true when it dispatched.
bool VoxelRenderer::run_water(RenderSceneDataRD *sd, const PackedByteArray &rings_push, Vector2i size, const float *chart) {
	flat_in_sea_ = false;
	Ref<VoxelWater> water;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		water = water_;
	}
	if (water.is_null() || !water_pipeline_.is_valid()) {
		water_slots_ = 0;
		planet_water_ = 0;
		return false;
	}
	water_ups_.clear();
	uint32_t with = 0;
	water->take_uploads(water_ups_, with);
	water_far_ups_.clear();
	uint32_t far = 0, dist = 0;
	water->take_far_uploads(water_far_ups_, far, dist);
	const int column_vox = water->get_column_voxels();
	const int32_t sea_level = water->sea_level_voxels();
	uint32_t splash[vox::WATER_EXTRA_UINTS];
	bool splashing = false;
	const bool splash_new = water->take_splashes(splash, splashing);
	const float waves = water->get_sea_waves();
	const bool cam_in_sea = water->camera_in_sea();
	water = Ref<VoxelWater>();
	if (splash_new) {
		PackedByteArray b;
		b.resize(int64_t(sizeof(splash)));
		std::memcpy(b.ptrw(), splash, sizeof(splash));
		rd_->buffer_update(water_tiles_buf_, vox::WATER_SPLASH_BASE * 16u, uint32_t(sizeof(splash)), b);
	}
	uint64_t bytes = 0;
	for (const vox::WaterUpload &u : water_ups_) {
		PackedByteArray h;
		h.resize(16);
		std::memcpy(h.ptrw(), u.header, 16);
		rd_->buffer_update(water_tiles_buf_, u.slot * 16u, 16, h);
		bytes += 16;
		const uint32_t pool = (u.header[2] >> 8) & 0xFFFu;  // gpu_layout.h: bits 8-19
		const uint32_t slot_uints = vox::water_slot_uints(column_vox);
		if (!u.cols.empty() && u.cols.size() <= slot_uints && pool < vox::water_pool_slots(column_vox)) {
			PackedByteArray c;
			c.resize(int64_t(u.cols.size() * 4));
			std::memcpy(c.ptrw(), u.cols.data(), u.cols.size() * 4);
			rd_->buffer_update(water_cols_buf_, pool * slot_uints * 4u, uint32_t(c.size()), c);
			bytes += uint64_t(c.size());
		}
	}
	for (const vox::WaterFarUpload &u : water_far_ups_) {
		if (u.data.empty() || u.offset + u.data.size() > vox::WATER_FAR_UINTS) {
			continue;
		}
		PackedByteArray c;
		c.resize(int64_t(u.data.size() * 4));
		std::memcpy(c.ptrw(), u.data.data(), u.data.size() * 4);
		rd_->buffer_update(water_far_buf_, u.offset * 4u, uint32_t(c.size()), c);
		bytes += uint64_t(c.size());
	}
	water_upload_bytes_ = bytes;
	water_slots_ = with;
	water_far_tiles_ = far;
	const bool sea = sea_level != INT32_MIN;
	water_dist_entries_ = dist;
	if (chart) {
		// The planet pass draws the sea and the splashes (voxel_planet.glsl).
		planet_water_ = uint32_t(column_vox) | (with > 0 ? 256u : 0u) | (cam_in_sea ? 512u : 0u) | (splashing ? 1024u : 0u) | (sea ? 2048u : 0u);
		if ((with == 0 && far == 0 && dist == 0) || !planet_water_pipeline_.is_valid()) {
			return false;
		}
	} else if (with == 0 && far == 0 && dist == 0 && !sea && !splashing) {
		return false;
	}
	// The ring march's push constants; cam.w the column width, sun_dir.w the time, ground_color.w how
	// far simulated water is looked for (the tile table's window), then the sea (WaterPlan step 4).
	PackedByteArray push = rings_push;
	int32_t cam[4];
	std::memcpy(cam, push.ptr(), 16);  // cam.w: the ring count
	// The sea (WaterPlan step 4): its level, the terrain's seed, the rings, flags (bit 0 slots with
	// water, bit 1 the sea, bit 2 the camera in the sea: under the level over the generated bed).
	// Bit 3: far water (WaterPlan section 13).
	// Bit 4: splashes to draw (WaterPlan section 16). Bit 5: distant water (section 19).
	int32_t sea_push[4] = { sea ? sea_level : 0, int32_t(water_seed_), cam[3], (with > 0 ? 1 : 0) | (far > 0 ? 8 : 0) | (splashing ? 16 : 0) | (dist > 0 ? 32 : 0) };
	if (sea && !chart) {
		sea_push[3] |= 2;
		const int32_t bed = vox::TerrainGen(water_seed_).height(cam[0], cam[2], 0);
		// Under the waves (section 18): the surface over the camera is the level and the swell there.
		const double vs = vox::VOXEL_SIZE_M;
		const double surface = double(sea_level) + double(vox::sea_wave(double(cam[0]) * vs, double(cam[2]) * vs, VoxelWater::pass_time(), waves)) / vs;
		if (double(cam[1]) + 0.5 < surface && bed < sea_level && cam[1] >= bed - 2) {
			sea_push[3] |= 4;
			flat_in_sea_ = true;
		}
	}
	push.resize(int64_t(sizeof(RingsPush) + 16));
	std::memcpy(push.ptrw() + sizeof(RingsPush), sea_push, 16);
	const int32_t c = column_vox;
	std::memcpy(push.ptrw() + 12, &c, 4);
	const float time = VoxelWater::pass_time();  // the splashes' clock too
	std::memcpy(push.ptrw() + 44, &time, 4);
	const float reach = float(vox::WATER_TABLE_EDGE / 2 - 1) * 64.0f;  // the table's window (gpu_layout.h)
	std::memcpy(push.ptrw() + 92, &reach, 4);
	if (chart) {
		std::memcpy(push.ptrw() + 80, chart, 16);  // in ground_color's place
	}
	RingsPush head;
	std::memcpy(&head, push.ptr(), sizeof(RingsPush));
	for (int k = 0; k < 3 && chart; ++k) {
		head.sun_color[k] *= eye_sun_;
		head.sky_color[k] *= eye_soft_;
	}
	const auto byte = [](float v) { return uint32_t(std::clamp(v, 0.0f, 1.0f) * 255.0f + 0.5f); };
	head.flags = (lamp_lit_ ? WATER_LAMP : 0u) | (sky_seen_ ? WATER_SKY : 0u) | (byte(sky_floor_) << 8) | (byte(eye_open_) << 16);  // the march's own mean nothing here
	std::memcpy(push.ptrw(), &head, sizeof(RingsPush));
	const RID shader = chart ? planet_water_shader_ : water_shader_;
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_velocity_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, water_tiles_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, water_cols_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 7, water_far_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 8, img_lamp_fall_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 9, img_sky_soft_));
	if (chart) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_lamp_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, chart ? planet_water_pipeline_ : water_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
	return true;
}

// The sun pass (Docs/Handoff-SunShadows.md): the sun's part, kept apart by the march and the objects
// pass, added to the colour where a ray towards the sun meets nothing solid.
void VoxelRenderer::run_shadow(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const float *chart) {
	RingsPush rp;
	std::memcpy(&rp, rings_push.ptr(), sizeof(RingsPush));
	ShadowPush sp{};
	std::memcpy(sp.cam, rp.cam, sizeof(sp.cam));
	std::memcpy(sp.cam_frac, rp.cam_frac, sizeof(sp.cam_frac));
	std::memcpy(sp.sun_dir, rp.sun_dir, sizeof(sp.sun_dir));  // w: the step cap
	sp.size[0] = size.x;
	sp.size[1] = size.y;
	sp.view = int(rp.sky_color[3]) == DEBUG_VIEW_SHADOW ? 1u : 0u;
	sp.objects = objects;
	sp.clouds[0] = clouds_;
	sp.clouds[1] = cloud_turn();
	sp.soft = sun_shadows_ == 2 ? 1u : 0u;
	sp.frame = rp.frame;
	if (chart) {
		std::memcpy(sp.chart, chart, sizeof(sp.chart));
	}
	PackedByteArray push;
	push.resize(sizeof(ShadowPush));
	std::memcpy(push.ptrw(), &sp, sizeof(ShadowPush));
	const RID shader = glass_seen_ ? glass_shadow_.shader : chart ? planet_shadow_shader_ : shadow_shader_;
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_sun_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, pool_buf_));
	u.push_back(make_sampled(7, cloud_sampler_, cloud_noise_));
	if (chart) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 8, space_buf_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	const RID set1 = UniformSetCacheRD::get_cache(shader, 1, world_uniforms);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, glass_seen_ ? glass_shadow_.pipeline : chart ? planet_shadow_pipeline_ : shadow_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
}

// The lamp pass (Docs/Lamp.md), one of its two dispatches: LIGHT, or ADD.
void VoxelRenderer::run_lamp(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const Lamp &lamp, bool add, bool add_sun, const float *chart) {
	RingsPush rp;
	std::memcpy(&rp, rings_push.ptr(), sizeof(RingsPush));
	LampPush lp{};
	std::memcpy(lp.cam, rp.cam, sizeof(lp.cam));
	std::memcpy(lp.cam_frac, rp.cam_frac, sizeof(lp.cam_frac));
	const Transform3D cam = sd->get_cam_transform();
	GpuLight lights[MAX_LIGHTS] = {};
	int64_t own[MAX_LIGHTS] = {};  // each one's number
	uint32_t count = 0;
	const auto put = [&](const Vector3 &p, float reach, float half, const float colour[3], const Vector3 &way, float edge, float core) {
		GpuLight &l = lights[count++];
		for (int a = 0; a < 3; ++a) {
			l.at[a] = float(p[a]);
			l.colour[a] = colour[a];
			l.way[a] = float(way[a]);
		}
		l.at[3] = reach;
		l.colour[3] = half;
		l.way[3] = edge;
		l.core[0] = core;
	};
	if (lamp.strength > 0.0f && lamp.reach > 0.0f) {  // the lantern
		const float c[3] = { 1.0f * lamp.strength, 0.74f * lamp.strength, 0.44f * lamp.strength };  // LAMP_TINT (lamp.glslinc)
		put(cam.basis.xform(lamp.offset), lamp.reach, 1.6f, c, Vector3(), -1.0f, 1.0f);
	}
	own[0] = -1;
	for (uint32_t k = 0; k < count; ++k) {
		lights[k].core[3] = 1.0f;
	}
	light_held_ = count > 0;
	for (int64_t k = 0; k + LIGHT_FLOATS <= lamp.others.size() && count < uint32_t(MAX_LIGHTS); k += LIGHT_FLOATS) {
		const float *f = lamp.others.ptr() + k;
		const Vector3 p(f[0], f[1], f[2]), way(f[9], f[10], f[11]);
		const bool held = f[3] > 0.5f;
		put(held ? cam.basis.xform(p) : p - cam.origin, f[4], f[5], f + 6, held ? cam.basis.xform(way) : way, f[12], f[13]);
		GpuLight &l = lights[count - 1];
		l.core[2] = f[12] > -1.0f ? 1.03f * std::sqrt(std::max(0.0f, 1.0f - f[12] * f[12])) / std::max(f[12], 0.05f) : 0.0f;
		l.core[3] = held ? 1.0f : 0.0f;
		own[count - 1] = int64_t(f[14]);
		light_held_ = light_held_ || held;
	}
	lights_seen_ = count;
	// Which shadow maps are made this frame: those in the hand, then those that have none or have moved, then the oldest, those
	// near by first once something was dug or built.
	struct Make {
		uint32_t light;
		int slot;
		uint64_t key;  // the smallest first
	};
	std::vector<Make> make;
	if (!add && chart && lamp.mode == 2) {
		for (uint32_t i = 0; i < count; ++i) {
			auto it = light_maps_.find(own[i]);
			if (it == light_maps_.end()) {
				if (light_slots_.empty()) {
					continue;
				}
				it = light_maps_.emplace(own[i], LightMap()).first;
				it->second.slot = light_slots_.back();
				light_slots_.pop_back();
				lights_changed_ = light_frame_;
			}
			LightMap &m = it->second;
			m.asked = light_frame_;
			const Vector3 at = Vector3(lights[i].at[0], lights[i].at[1], lights[i].at[2]), way(lights[i].way[0], lights[i].way[1], lights[i].way[2]);
			const bool held = lights[i].core[3] > 0.5f;
			if (held && ((at + cam.origin).distance_to(m.at) > 0.004 || way.distance_to(m.way) > 0.002)) {
				light_swung_ = light_frame_;
			}
			const bool moved = !held && ((at + cam.origin).distance_to(m.at) > 0.01 || way.distance_to(m.way) > 0.01);
			m.at = at + cam.origin;
			m.way = way;
			if (moved && m.made != 0) {
				lights_changed_ = light_frame_;
				m.made = 1;  // the next to be made
			}
			const bool dug = m.made <= ground_changed_ && at.length() < 60.0;
			make.push_back({ i, m.slot, held ? 0 : m.made <= 1 ? 1 + m.made : dug ? 3 : 16 + m.made });
		}
		for (auto it = light_maps_.begin(); it != light_maps_.end();) {
			if (it->second.asked != light_frame_) {
				light_slots_.push_back(it->second.slot);
				lights_changed_ = light_frame_;
				it = light_maps_.erase(it);
			} else {
				++it;
			}
		}
		std::stable_sort(make.begin(), make.end(), [](const Make &a, const Make &b) { return a.key < b.key; });
		size_t n = 0, others = 0;
		// (Of those with nothing known to have changed one a frame: a loose piece may have come between.)
		for (; n < make.size() && (make[n].key == 0 || others < (make[n].key < 16 ? size_t(MAPS_A_FRAME) : size_t(1))); ++n) {
			others += make[n].key != 0 ? 1 : 0;
			light_maps_[own[make[n].light]].made = std::max<uint64_t>(light_frame_, 2);
		}
		make.resize(n);
		for (uint32_t i = 0; i < count; ++i) {
			const auto it = light_maps_.find(own[i]);
			lights[i].core[1] = it != light_maps_.end() && it->second.made > 1 ? float(it->second.slot + 1) : 0.0f;
		}
	}
	if (!add) {
		PackedByteArray bytes;
		bytes.resize(sizeof(lights));
		std::memcpy(bytes.ptrw(), lights, sizeof(lights));
		rd_->buffer_update(lights_buf_, 0, uint32_t(bytes.size()), bytes);
	}
	// The ambient light here: the planet's by day and night (voxel_planet_march.glsl), the same within the lamp's reach.
	float night = 1.0f;
	if (chart) {
		std::memcpy(lp.chart, chart, sizeof(lp.chart));
		const float s = float(cam.origin.normalized().dot(Vector3(rp.sun_dir[0], rp.sun_dir[1], rp.sun_dir[2]).normalized()));
		const float t = std::clamp((s + 0.12f) / 0.17f, 0.0f, 1.0f);
		night = 0.15f + 0.85f * t * t * (3.0f - 2.0f * t);
	}
	for (int a = 0; a < 3; ++a) {
		lp.sky_color[a] = rp.sky_color[a] * night;
		lp.ground_color[a] = rp.ground_color[a] * night;
	}
	lp.size[0] = size.x;
	lp.size[1] = size.y;
	lp.flags = (add ? LAMP_ADD : 0u) | (add_sun ? LAMP_ADD_SUN : 0u) | (lamp.mode == 2 ? LAMP_SHADOWS : 0u) | (chart ? 0u : LAMP_FOGGED) | (chart && bounce_light_ && ambient_shade_ == 2 ? LAMP_THROWN : 0u);
	lp.many[0] = count;
	lp.many[1] = rp.frame;
	lp.many[2] = uint32_t(int(light_rays_));
	lp.objects = objects;
	PackedByteArray push;
	push.resize(sizeof(LampPush));
	std::memcpy(push.ptrw(), &lp, sizeof(LampPush));
	const RID shader = glass_seen_ ? glass_lamp_.shader : chart ? planet_lamp_shader_ : lamp_shader_;
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_sun_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, pool_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_lamp_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 8, lights_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_lamp_fall_));
	if (chart) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 9, light_maps_buf_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	const RID set1 = UniformSetCacheRD::get_cache(shader, 1, world_uniforms);
	const int64_t cl = rd_->compute_list_begin();
	if (!make.empty()) {
		const MarchVariant &v = glass_seen_ ? glass_light_map_ : light_map_;
		TypedArray<Ref<RDUniform>> mu;
		for (int k = 0; k < u.size(); ++k) {
			if (k != 9) {  // (all but img_lamp_fall_, which that program does not have)
				mu.push_back(u[k]);
			}
		}
		const RID mset0 = UniformSetCacheRD::get_cache(v.shader, 0, mu);
		const RID mset1 = UniformSetCacheRD::get_cache(v.shader, 1, world_uniforms);
		rd_->compute_list_bind_compute_pipeline(cl, v.pipeline);
		rd_->compute_list_bind_uniform_set(cl, mset0, 0);
		rd_->compute_list_bind_uniform_set(cl, mset1, 1);
		for (const Make &m : make) {
			LampPush one = lp;
			one.many[0] = m.light;
			one.many[1] = uint32_t(m.slot);
			PackedByteArray p;
			p.resize(sizeof(LampPush));
			std::memcpy(p.ptrw(), &one, sizeof(LampPush));
			rd_->compute_list_set_push_constant(cl, p, uint32_t(p.size()));
			rd_->compute_list_dispatch(cl, LIGHT_MAP_EDGE / 8, LIGHT_MAP_EDGE / 8, 1);
		}
		rd_->compute_list_add_barrier(cl);
	}
	rd_->compute_list_bind_compute_pipeline(cl, glass_seen_ ? glass_lamp_.pipeline : chart ? planet_lamp_pipeline_ : lamp_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
}

// The sun's map round the camera (voxel_sun_map.glsl), every other frame: for the shafts and the light thrown back.
void VoxelRenderer::run_sun_map(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, uint32_t objects, const float *chart) {
	const MarchVariant &v = glass_seen_ ? glass_sun_map_ : sun_map_;
	Ref<VoxelPlanet> planet;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		planet = planet_;
	}
	RingsPush rp;
	std::memcpy(&rp, rings_push.ptr(), sizeof(RingsPush));
	const Vector3 cam = sd->get_cam_transform().origin;
	const Vector3 sun = Vector3(rp.sun_dir[0], rp.sun_dir[1], rp.sun_dir[2]).normalized();
	const bool asked = light_shafts_ || (bounce_light_ && ambient_shade_ == 2);
	// Not by night, nor from high over all ground.
	const bool on = asked && v.pipeline.is_valid() && planet.is_valid() && planet_map_buf_.is_valid() && planet->get_map_size() > 0 &&
			sun.dot(cam.normalized()) > -0.1 && cam.length() < planet->get_radius() + planet->get_max_height() + 60.0;
	if (!on && !sun_map_ok_) {
		return;
	}
	if (on && sun_map_ok_ && (light_frame_ & 1u) != 0 && cam.distance_to(sun_map_at_) < 4.0) {
		return;
	}
	struct Head {
		float mid[4], side[4], up[4], way[4];
		uint32_t count, pad[3];
	} h{};
	static_assert(sizeof(Head) == SUN_HEAD, "buffer layout");
	const Vector3 side = sun.cross(std::fabs(sun.y) < 0.9 ? Vector3(0, 1, 0) : Vector3(1, 0, 0)).normalized(), up = sun.cross(side);
	// Its middle goes by whole texels, or the shafts' edges would shiver as the player walks.
	const double texel = SUN_WIDE / SUN_EDGE;
	// (Whole texels from a place near by, not from the planet's middle: the sun goes round, and two kilometres off a hair of its turn is half a texel, so
	// the grid slid under the shafts every frame and they shook.)
	if (!sun_map_ok_ || cam.distance_to(sun_map_from_) > 40.0) {
		sun_map_from_ = cam;
	}
	const Vector3 rel = cam - sun_map_from_;
	const double a = std::floor(double(rel.dot(side)) / texel + 0.5) * texel, b = std::floor(double(rel.dot(up)) / texel + 0.5) * texel;
	const Vector3 mid = sun_map_from_ + side * a + up * b + sun * rel.dot(sun);
	for (int k = 0; k < 3; ++k) {
		h.mid[k] = float(mid[k]);
		h.side[k] = float(side[k]);
		h.up[k] = float(up[k]);
		h.way[k] = float(sun[k]);
	}
	h.mid[3] = on ? 1.0f : 0.0f;
	PackedByteArray head;
	head.resize(SUN_HEAD);
	std::memcpy(head.ptrw(), &h, SUN_HEAD);
	rd_->buffer_update(sun_map_buf_, 0, SUN_HEAD, head);
	sun_map_ok_ = on;
	sun_map_at_ = cam;
	if (!on) {
		return;
	}
	SunMapPush sp{};
	std::memcpy(sp.cam, rp.cam, sizeof(sp.cam));
	std::memcpy(sp.cam_frac, rp.cam_frac, sizeof(sp.cam_frac));
	std::memcpy(sp.chart, chart, sizeof(sp.chart));
	sp.objects = objects;
	sp.map_s = uint32_t(planet->get_map_size());
	PackedByteArray push;
	push.resize(sizeof(SunMapPush));
	std::memcpy(push.ptrw(), &sp, sizeof(SunMapPush));
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 1, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 2, pool_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 3, planet_map_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 4, sun_map_buf_));
	const RID set0 = UniformSetCacheRD::get_cache(v.shader, 0, u);
	const RID set1 = UniformSetCacheRD::get_cache(v.shader, 1, world_uniforms);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, v.pipeline);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, SUN_EDGE / 8, SUN_EDGE / 8, 1);
	rd_->compute_list_end();
	rd_->capture_timestamp("VoxelSunMap end");
}

// The sky pass (Docs/Handoff-Lighting.md step 3): how much open sky each face sees, into img_sky_soft_. False: no pipeline.
bool VoxelRenderer::run_sky(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const float *chart) {
	const bool bounce = chart && bounce_light_ && planet_bounce_pipeline_.is_valid();
	if (bounce != bounce_seen_) {
		prev_sky_ok_ = false;  // (nothing thrown back is known for what the sky's average knows)
		rd_->buffer_clear(light_cells_buf_, 0, LIGHT_CELLS * LIGHT_CELL_BYTES);
	}
	bounce_seen_ = bounce;
	const bool glass = glass_seen_;
	const RID shader = glass ? (bounce ? glass_bounce_.shader : glass_sky_.shader) : bounce ? planet_bounce_shader_ : (chart ? planet_sky_shader_ : sky_shader_);
	const RID pipeline = glass ? (bounce ? glass_bounce_.pipeline : glass_sky_.pipeline) : bounce ? planet_bounce_pipeline_ : (chart ? planet_sky_pipeline_ : sky_pipeline_);
	if (!pipeline.is_valid()) {
		return false;
	}
	RingsPush rp;
	std::memcpy(&rp, rings_push.ptr(), sizeof(RingsPush));
	SkyPush sp{};
	std::memcpy(sp.cam, rp.cam, sizeof(sp.cam));
	std::memcpy(sp.cam_frac, rp.cam_frac, sizeof(sp.cam_frac));
	if (chart) {
		std::memcpy(sp.chart, chart, sizeof(sp.chart));
	}
	sp.size[0] = size.x;
	sp.size[1] = size.y;
	sp.frame = rp.frame;
	sp.objects = objects;
	sp.before = prev_sky_ok_ && prev_depth_ok_ ? 1u : 0u;
	sp.rays = uint32_t(std::max(1, int(sky_rays_)));
	if (changed_frames_ > 0) {
		changed_frames_--;
		double half = 0.0;
		for (int a = 0; a < 3; ++a) {
			sp.changed[a] = float((double(changed_lo_[a]) + double(changed_hi_[a])) * 0.5 - double(rp.cam[a]));
			half = std::max(half, (double(changed_hi_[a]) - double(changed_lo_[a])) * 0.5);
		}
		sp.changed[3] = float(half + SKY_CHANGE_REACH_M / vox::VOXEL_SIZE_M);
	}
	std::swap(img_sky_, img_prev_sky_);
	std::swap(img_bounce_, img_prev_bounce_);
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_velocity_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_sky_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, pool_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_prev_sky_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 8, img_sky_soft_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 9, img_prev_depth_));
	if (bounce) {
		PackedByteArray l;
		l.resize(80);
		float *v = reinterpret_cast<float *>(l.ptrw());
		const float len = std::max(1e-6f, std::sqrt(rp.sun_dir[0] * rp.sun_dir[0] + rp.sun_dir[1] * rp.sun_dir[1] + rp.sun_dir[2] * rp.sun_dir[2]));
		for (int k = 0; k < 4; ++k) {
			v[k] = k < 3 ? rp.sun_dir[k] / len : 0.0f;
			v[4 + k] = rp.sun_color[k] * (k < 3 ? eye_sun_ : 1.0f);
			v[8 + k] = rp.sky_color[k];
			v[12 + k] = rp.ground_color[k];
		}
		v[15] = eye_open_;
		// A light that moves with the hand, or one put down or put out just now: a short average, or it drags behind.
		const uint32_t lamps[4] = { lights_seen_, lights_seen_ > 0 && light_held_ && light_frame_ - light_swung_ < 12 ? 2u : lights_seen_ > 0 && light_held_ ? 14u : light_frame_ - lights_changed_ < 40 ? 6u : 0u, 0u, 0u };
		std::memcpy(l.ptrw() + 64, lamps, 16);
		rd_->buffer_update(bounce_light_buf_, 0, 80, l);
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 14, lights_buf_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 15, light_maps_buf_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 16, sun_map_buf_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_bounce_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 11, img_prev_bounce_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 12, img_bounce_soft_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 13, bounce_light_buf_));
	}
	if (chart) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 17, light_cells_buf_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	const RID set1 = UniformSetCacheRD::get_cache(shader, 1, world_uniforms);
	for (const uint32_t soft : { 0u, 2u, 1u }) {  // rays, the cells' means, what each texel gets
		if (soft == 2 && !chart) {
			continue;
		}
		sp.soft = soft;
		PackedByteArray push;
		push.resize(sizeof(SkyPush));
		std::memcpy(push.ptrw(), &sp, sizeof(SkyPush));
		const int64_t cl = rd_->compute_list_begin();
		rd_->compute_list_bind_compute_pipeline(cl, pipeline);
		rd_->compute_list_bind_uniform_set(cl, set0, 0);
		rd_->compute_list_bind_uniform_set(cl, set1, 1);
		rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
		rd_->compute_list_dispatch(cl, soft == 2 ? 64u : uint32_t((size.x + 15) / 16), soft == 2 ? 32u : uint32_t((size.y + 15) / 16), 1);
		rd_->compute_list_end();
	}
	prev_sky_ok_ = true;
	return true;
}

// The ambient pass (Docs/Handoff-Lighting.md): what is hidden of the ambient light, out of the colour.
void VoxelRenderer::run_ambient(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, bool add_sun, bool sky, const float *chart) {
	RingsPush rp;
	std::memcpy(&rp, rings_push.ptr(), sizeof(RingsPush));
	const bool view = int(rp.sky_color[3]) == DEBUG_VIEW_AMBIENT;
	const float share = ambient_share_;
	AmbientPush ap{};
	std::memcpy(ap.cam, rp.cam, sizeof(ap.cam));
	std::memcpy(ap.cam_frac, rp.cam_frac, sizeof(ap.cam_frac));
	std::memcpy(ap.sun_dir, rp.sun_dir, sizeof(ap.sun_dir));
	std::memcpy(ap.sun_color, rp.sun_color, sizeof(ap.sun_color));
	ap.sun_dir[3] = share >= 0.0f ? share : 1.0f;
	ap.sun_color[3] = ambient_shade_ != 0 ? corner_dark_.load() : 0.0f;
	ap.size[0] = size.x;
	ap.size[1] = size.y;
	ap.flags = (add_sun ? AMBIENT_ADD_SUN : 0u) | (chart ? 0u : AMBIENT_FOGGED) | (view ? AMBIENT_VIEW : 0u) | (sky ? AMBIENT_SKY : 0u) |
			(sky && bounce_seen_ ? AMBIENT_BOUNCE | (int(rp.sky_color[3]) == DEBUG_VIEW_BOUNCE ? AMBIENT_VIEW_BOUNCE : 0u) : 0u);
	ap.sky[0] = sky_floor_;
	ap.sky[1] = eye_open_;
	ap.objects = objects;
	if (chart) {
		std::memcpy(ap.chart, chart, sizeof(ap.chart));
	}
	PackedByteArray push;
	push.resize(sizeof(AmbientPush));
	std::memcpy(push.ptrw(), &ap, sizeof(AmbientPush));
	const RID shader = chart ? planet_ambient_shader_ : ambient_shader_;
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_sun_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, pool_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_sky_soft_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 8, img_bounce_soft_));
	if (chart) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 9, space_buf_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 10, light_cells_buf_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(shader, 0, u);
	const RID set1 = UniformSetCacheRD::get_cache(shader, 1, world_uniforms);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, chart ? planet_ambient_pipeline_ : ambient_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_bind_uniform_set(cl, set1, 1);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
}

bool VoxelRenderer::pool_alloc(uint32_t len, uint32_t &off) {
	for (size_t i = 0; i < pool_free_.size(); ++i) {
		PoolRange &r = pool_free_[i];
		if (r.len >= len) {
			off = r.off;
			r.off += len;
			r.len -= len;
			if (r.len == 0) {
				pool_free_.erase(pool_free_.begin() + std::ptrdiff_t(i));
			}
			pool_used_ += len;
			return true;
		}
	}
	return false;
}

void VoxelRenderer::pool_free(PoolRange r) {
	pool_used_ -= r.len;
	auto it = std::lower_bound(pool_free_.begin(), pool_free_.end(), r, [](const PoolRange &a, const PoolRange &b) { return a.off < b.off; });
	it = pool_free_.insert(it, r);
	// Merge with the neighbours.
	if (it + 1 != pool_free_.end() && it->off + it->len == (it + 1)->off) {
		it->len += (it + 1)->len;
		pool_free_.erase(it + 1);
	}
	if (it != pool_free_.begin() && (it - 1)->off + (it - 1)->len == it->off) {
		(it - 1)->len += it->len;
		pool_free_.erase(it);
	}
}

// Grids to the GPU's pool, object_bytes_per_frame_ of them a frame: the bodies' first, then the pieces still in
// the world that wait to be drawable (their grids are told, BodyGrid::gpu), then those of the physics ahead
// (set_physics_ahead: its bodies come here at an area switch). A grid's range is freed when nothing holds it
// any more. Every frame, hidden or not.
void VoxelRenderer::set_rocks(const Ref<VoxelRocks> &rocks) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	if (rocks_.is_valid() && rocks_ != rocks) {
		rocks_->set_drawn(false);
	}
	rocks_ = rocks;
	if (rocks_.is_valid()) {
		rocks_->set_drawn(true);
	}
}

void VoxelRenderer::send_grids() {
	Ref<VoxelPhysics> phys, ahead;
	Ref<VoxelRocks> rocks;
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		rocks = rocks_;
		phys = physics_;
		ahead = physics_ahead_;
	}
	for (auto it = obj_grids_.begin(); it != obj_grids_.end();) {
		if (it->second.grid.expired()) {
			pool_free(it->second.range);
			it = obj_grids_.erase(it);
		} else {
			++it;
		}
	}
	obj_views_.clear();
	rocks_seen_.views.clear();
	if ((phys.is_null() && ahead.is_null() && rocks.is_null()) || !objects_pipeline_.is_valid()) {
		return;
	}
	uint64_t left = object_bytes_per_frame_.load() / 4;
	std::vector<std::shared_ptr<const vox::BodyGrid>> offered;
	if (rocks.is_valid()) {
		rocks->seen(rocks_seen_);
		for (const auto &g : rocks_seen_.offered) {  // (a dug rock's parts first: it waits for them)
			const bool room = send_grid(g, left);
			const GridOnGpu *on = room ? &obj_grids_.at(g->id) : nullptr;
			g->gpu.store(!room ? vox::BodyGrid::NO_ROOM : (on->sent == on->range.len ? vox::BodyGrid::DRAWABLE : vox::BodyGrid::UNSENT));
		}
		for (const vox::ObjectView &o : rocks_seen_.views) {
			const bool room = send_grid(o.grid, left);
			const GridOnGpu *on = room ? &obj_grids_.at(o.grid->id) : nullptr;
			if (!room || on->sent == on->range.len) {  // (RockBelt: its far shape goes once it is drawn)
				o.grid->gpu.store(room ? vox::BodyGrid::DRAWABLE : vox::BodyGrid::NO_ROOM);
			}
		}
	}
	if (phys.is_valid()) {
		// What is offered first: a piece that becomes a body between the two is then in both, not in neither.
		phys->offered_snapshot(offered);
		phys->objects_snapshot(obj_views_);
		for (const vox::ObjectView &o : obj_views_) {
			send_grid(o.grid, left);
		}
		for (const auto &g : offered) {
			const bool room = send_grid(g, left);
			const GridOnGpu *on = room ? &obj_grids_.at(g->id) : nullptr;
			g->gpu.store(!room ? vox::BodyGrid::NO_ROOM : (on->sent == on->range.len ? vox::BodyGrid::DRAWABLE : vox::BodyGrid::UNSENT));
		}
	}
	if (ahead.is_valid()) {
		std::vector<vox::ObjectView> views;
		ahead->offered_snapshot(offered);
		ahead->objects_snapshot(views);
		for (const auto &g : offered) {
			send_grid(g, left);
		}
		for (const vox::ObjectView &o : views) {
			send_grid(o.grid, left);
		}
	}
}

// The next part of a grid, `left` uints at most (what it took is off it). False: no room in the pool.
bool VoxelRenderer::send_grid(const std::shared_ptr<const vox::BodyGrid> &g, uint64_t &left) {
	if (!g) {
		return false;
	}
	auto it = obj_grids_.find(g->id);
	if (it == obj_grids_.end()) {
		const uint64_t need = g->gpu_uints();
		uint32_t off = 0;
		if (need == 0 || need > POOL_UINTS || pool_used_ + need > object_pool_room_.load() || !pool_alloc(uint32_t(need), off)) {
			return false;
		}
		it = obj_grids_.emplace(g->id, GridOnGpu{ PoolRange{ off, uint32_t(need) }, 0, g }).first;
	}
	GridOnGpu &on = it->second;
	const uint32_t n = uint32_t(std::min<uint64_t>(left, on.range.len - on.sent));
	if (n == 0) {
		return true;
	}
	PackedByteArray bytes;
	bytes.resize(int64_t(n) * 4);
	uint8_t *dst = bytes.ptrw();
	// uints [sent, sent + n) of dir, then the bricks.
	const uint32_t n_dir = uint32_t(g->dir.size());
	const uint32_t from_dir = on.sent < n_dir ? std::min(n, n_dir - on.sent) : 0;
	if (from_dir) {
		std::memcpy(dst, g->dir.data() + on.sent, size_t(from_dir) * 4);
	}
	if (n > from_dir) {
		std::memcpy(dst + size_t(from_dir) * 4, g->delta->gpu.data() + (on.sent + from_dir - n_dir), size_t(n - from_dir) * 4);
	}
	rd_->buffer_update(pool_buf_, (on.range.off + on.sent) * 4u, n * 4u, bytes);
	on.sent += n;
	left -= n;
	return true;
}

// The objects pass (Docs/IslandPlan.md step 4): the bodies of physics_ (send_grids took them and sent their
// grids) drawn over the ring march's images. Returns the objects dispatched (0: no dispatch).
uint32_t VoxelRenderer::run_objects(RenderSceneDataRD *sd, const PackedByteArray &rings_push, Vector2i size, const float *chart) {
	for (auto it = obj_unseen_.begin(); it != obj_unseen_.end();) {
		const uint32_t id = *it;
		const auto is = [id](const vox::ObjectView &o) { return o.id == id; };
		const bool alive = std::any_of(obj_views_.begin(), obj_views_.end(), is) || std::any_of(rocks_seen_.views.begin(), rocks_seen_.views.end(), is);
		it = alive ? std::next(it) : obj_unseen_.erase(it);
	}
	objects_unseen_ = uint32_t(obj_unseen_.size());
	if (!objects_pipeline_.is_valid() || (obj_views_.empty() && rocks_seen_.views.empty())) {
		objects_drawn_ = 0;
		return 0;
	}
	const Vector3 cam = sd->get_cam_transform().origin;
	const double cam_w[3] = { double(cam.x), double(cam.y), double(cam.z) };
	// On the planet the poses are in the grid's metres: left whole here, taken to the world after.
	const double c[3] = { chart ? 0.0 : cam_w[0], chart ? 0.0 : cam_w[1], chart ? 0.0 : cam_w[2] };
	const vox::PlanetFace face = chart ? vox::planet_chart(chart) : vox::PlanetFace{};
	std::vector<ObjectRow> rows;
	rows.reserve(obj_views_.size() + rocks_seen_.views.size());
	uint32_t skipped = 0;
	const Basis turns[2] = { rocks_seen_.turn, rocks_seen_.was };
	const Quaternion turn_q[2] = { turns[0].get_rotation_quaternion(), turns[1].get_rotation_quaternion() };
	const size_t pieces = obj_views_.size();
	for (size_t n = 0; n < pieces + rocks_seen_.views.size(); ++n) {
		const bool rock = n >= pieces;
		const vox::ObjectView &o = rock ? rocks_seen_.views[n - pieces] : obj_views_[n];
		if (rows.size() >= OBJECTS_MAX || !o.grid) {
			skipped++;
			continue;
		}
		const vox::BodyGrid &g = *o.grid;
		const auto it = obj_grids_.find(g.id);
		if (it == obj_grids_.end()) {
			skipped++;
			objects_unseen_total_ += obj_unseen_.insert(o.id).second ? 1 : 0;
			continue;
		}
		obj_unseen_.erase(o.id);
		if (it->second.sent < it->second.range.len) {
			skipped++;  // still on its way
			continue;
		}
		const uint32_t off = it->second.range.off;
		ObjectRow r{};
		if (rock) {  // (straight, wherever it is)
			const vox::BodyPose *poses[2] = { &o.pose, &o.prev };
			Vector3 at;
			for (int w = 0; w < 2; ++w) {
				const Vector3 p = turns[w].xform(Vector3(float(poses[w]->pos[0]), float(poses[w]->pos[1]), float(poses[w]->pos[2])));
				const Quaternion q = (turn_q[w] * Quaternion(poses[w]->rot[0], poses[w]->rot[1], poses[w]->rot[2], poses[w]->rot[3])).normalized();
				const double rel[3] = { p.x - cam_w[0], p.y - cam_w[1], p.z - cam_w[2] };
				const float qf[4] = { float(q.x), float(q.y), float(q.z), float(q.w) };
				quat_rows(qf, rel, w == 0 ? r.rot : r.prev_rot);
				at = w == 0 ? p : at;
			}
			for (int i = 0; i < 3; ++i) {
				for (int k = 0; k < 3; ++k) {
					r.inv[i * 4 + k] = r.rot[k * 4 + i];
				}
			}
			// By day wherever the planet is not before the sun.
			const Vector3 s = sun_dir_;
			const bool night = at.dot(s) < 0.0 && (at - s * at.dot(s)).length() < planet_state_.radius_m;
			for (int k = 0; k < 3; ++k) {
				r.up[k] = float(night ? -s[k] : s[k]);
			}
			r.up[3] = 1.f;
		}
		const double now[3] = { o.pose.pos[0] - c[0], o.pose.pos[1] - c[1], o.pose.pos[2] - c[2] };
		const double prev[3] = { o.prev.pos[0] - c[0], o.prev.pos[1] - c[1], o.prev.pos[2] - c[2] };
		if (!rock) {
			quat_rows(o.pose.rot, now, r.rot);
			quat_rows(o.prev.rot, prev, r.prev_rot);
		}
		if (rock) {
		} else if (chart) {
			planet_rows(face, g, cam_w, r.rot, r.inv, r.up);
			planet_rows(face, g, cam_w, r.prev_rot, nullptr, nullptr);
		} else {
			for (int i = 0; i < 3; ++i) {
				for (int k = 0; k < 3; ++k) {
					r.inv[i * 4 + k] = r.rot[k * 4 + i];
				}
			}
			r.up[1] = 1.f;
		}
		r.dims[0] = uint32_t(g.dims[0]);
		r.dims[1] = uint32_t(g.dims[1]);
		r.dims[2] = uint32_t(g.dims[2]);
		r.dims[3] = uint32_t(g.shift[0] | (g.shift[1] << 4) | (g.shift[2] << 8));
		r.offs[0] = off;
		r.offs[1] = off + uint32_t(g.dir.size());
		r.offs[3] = g.id;  // the same for the piece's whole life (an area switch gives the body a new one)
		rows.push_back(r);
	}
	objects_skipped_ = skipped;
	objects_unseen_ = uint32_t(obj_unseen_.size());
	objects_drawn_ = uint32_t(rows.size());
	if (rows.empty()) {
		return 0;
	}
	PackedByteArray obytes;
	obytes.resize(int64_t(rows.size() * sizeof(ObjectRow)));
	std::memcpy(obytes.ptrw(), rows.data(), rows.size() * sizeof(ObjectRow));
	rd_->buffer_update(objects_buf_, 0, uint32_t(obytes.size()), obytes);

	// The ring march's push constants with the object count in cam.w.
	PackedByteArray push = rings_push;
	const int32_t count = int32_t(rows.size());
	std::memcpy(push.ptrw() + 12, &count, 4);
	TypedArray<Ref<RDUniform>> u;
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 0, sd->get_uniform_buffer()));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 1, img_color_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 2, img_depth_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 3, img_normal_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 4, img_velocity_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 5, objects_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 6, pool_buf_));
	u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 7, img_sun_));
	const bool glass = glass_seen_;
	if (glass) {
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 9, img_glass_));
		u.push_back(make_uniform(RenderingDevice::UNIFORM_TYPE_IMAGE, 10, img_glass_normal_));
	}
	const RID set0 = UniformSetCacheRD::get_cache(glass ? glass_objects_.shader : objects_shader_, 0, u);
	const int64_t cl = rd_->compute_list_begin();
	rd_->compute_list_bind_compute_pipeline(cl, glass ? glass_objects_.pipeline : objects_pipeline_);
	rd_->compute_list_bind_uniform_set(cl, set0, 0);
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	rd_->compute_list_end();
	return uint32_t(rows.size());
}

} // namespace godot
