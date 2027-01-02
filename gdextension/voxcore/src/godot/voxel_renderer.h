// The voxel renderer: a C++ CompositorEffect (Handoff-Phase0.md 4.4, spike 3).
#pragma once

#include "core/gpu_packer.h"
#include "godot/voxel_physics.h"
#include "godot/voxel_planet.h"
#include "godot/voxel_rings.h"
#include "godot/voxel_rocks.h"
#include "godot/voxel_water.h"
#include "godot/voxel_world.h"

#include <godot_cpp/classes/texture.hpp>
#include <godot_cpp/variant/packed_vector4_array.hpp>
#include <godot_cpp/classes/compositor_effect.hpp>
#include <godot_cpp/classes/render_data.hpp>
#include <godot_cpp/classes/render_scene_buffers_rd.hpp>
#include <godot_cpp/classes/render_scene_data_rd.hpp>
#include <godot_cpp/classes/rd_uniform.hpp>
#include <godot_cpp/classes/rendering_device.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <atomic>
#include <map>
#include <functional>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

// Runs at POST_OPAQUE (spike 1: the opaque pass clears colour, so PRE_OPAQUE output is lost):
//   1. applies the world's queued upload batches to its GPU pools (buffer_update, byte-capped by
//      VoxelWorld.pack_uploads; no read-backs),
//   2. dispatches the primary march (shaders/voxel_march.glsl) into its own storage images,
//   2b. draws the voxel bodies of `physics` over it (shaders/voxel_objects.glsl, run_objects),
//   2c. with ambient_shade on, takes away what is hidden of the ambient light (run_ambient),
//   2d. with sun_shadows on, adds the direct sun, which 2 and 2b then keep apart (run_shadow),
//   2e. with the lamp lit, adds its light (run_lamp, which looks at the colours before 2c),
//   3. draws a full-screen triangle into Godot's colour + velocity + depth framebuffer
//      (shaders/voxel_composite.glsl) with gl_FragDepth and a GREATER_OR_EQUAL depth test, so
//      Godot's meshes and voxels occlude each other, and FSR2/TAA get voxel motion vectors.
// All RenderingDevice work happens on the render thread inside _render_callback.
class VoxelRenderer : public CompositorEffect {
	GDCLASS(VoxelRenderer, CompositorEffect)

protected:
	static void _bind_methods();
	void _notification(int p_what);

public:
	VoxelRenderer();

	void _render_callback(int32_t p_effect_callback_type, RenderData *p_render_data) override;

	void set_world(const Ref<VoxelWorld> &w);
	Ref<VoxelWorld> get_world() const;
	// The Phase 1 LOD rings; when set, they are drawn instead of the world (shaders/voxel_rings_march.glsl).
	void set_rings(const Ref<VoxelRings> &r);
	Ref<VoxelRings> get_rings() const;
	// Voxel bodies to draw (Docs/IslandPlan.md step 4): each frame the render thread takes
	// physics.objects_snapshot(), uploads a body's grid once (by id) and frees it when the id is gone.
	void set_physics(const Ref<VoxelPhysics> &p);
	// Another physics whose bodies this renderer will soon draw (the planet's area switch): their grids are
	// sent now, so none is missing when they come. Gone with the next set_physics.
	void set_physics_ahead(const Ref<VoxelPhysics> &p);
	// The most of the loose pieces' voxels sent to the GPU in a frame (4 MB; probes make it small).
	// How much of the pool may be taken (all of it; probes make it small, to see pieces wait for room).
	void set_object_pool_room(int64_t uints) { object_pool_room_ = uint64_t(std::max<int64_t>(uints, 0)); }
	void set_object_bytes_per_frame(int64_t bytes) { object_bytes_per_frame_ = uint64_t(std::max<int64_t>(bytes, 4)); }
	Ref<VoxelPhysics> get_physics() const;
	// Water (Docs/WaterPlan.md step 2): each frame the render thread takes its packed tile uploads and,
	// when a tile near the camera holds water, draws it over the march (shaders/voxel_water.glsl).
	void set_water(const Ref<VoxelWater> &w);
	Ref<VoxelWater> get_water() const;
	// The planet (Docs/PlanetPlan.md): its pass draws the planet's map past the voxels, the sea and the
	// atmosphere's haze. Without rings or a world it draws the planet alone.
	void set_planet(const Ref<VoxelPlanet> &p);
	Ref<VoxelPlanet> get_planet() const;
	void set_step_cap(int v) { step_cap_ = v; }
	int get_step_cap() const { return step_cap_; }
	void set_debug_view(int v) { debug_view_ = v; }
	int get_debug_view() const { return debug_view_; }
	// MarchExperiments.md switches: 1 exposed faces only, 2 column height skip, 4 leaf/brick LOD,
	// 8 row-major threads, 16 int64 masks (a second pipeline), 32 node cache, 64 specialised
	// pipelines (switches, debug view and stats compiled in; one compile per combination).
	void set_march_flags(int v) { march_flags_ = v; }
	int get_march_flags() const { return march_flags_; }
	// The planet: ground far from the camera is lit as the smooth hill it is, not voxel face by voxel face.
	void set_far_smooth(bool on) { far_smooth_ = on; }
	bool get_far_smooth() const { return far_smooth_; }
	// Sun shadows (Docs/Handoff-SunShadows.md), rings only: 0 off, the march and the objects pass light
	// everything themselves; 1 they keep the sun's part apart (img_sun_) and the sun pass
	// (shaders/voxel_shadow.glsl) adds it where a ray towards the sun meets nothing; 2 soft: the rays spread over the sun's
	// disc, one a frame, for FSR2 or TAA to average (without them as 1).
	void set_sun_shadows(int v) { sun_shadows_ = v; }
	int get_sun_shadows() const { return sun_shadows_; }
	// Ambient light (Docs/Handoff-Lighting.md), rings only: 0 off, the marches' own, the same everywhere; 1 the ambient
	// pass (shaders/voxel_ambient.glsl) darkens the corners of voxels near the camera, the darkest by corner_dark (0..1);
	// 2 and also by how much open sky each face sees (shaders/voxel_sky.glsl): what sees none keeps sky_floor (0..1)
	// of its ambient light. sky_rays: the most rays in a face's average.
	void set_sky_floor(float v) { sky_floor_ = v; }
	float get_sky_floor() const { return sky_floor_; }
	// How much sky there is where the camera is, 0..1 (the caller finds out: scripts/light/eye_light.gd): in a cave the haze
	// and the water are dark too (shaders/sky_here.glslinc).
	void set_eye_open(float v) { eye_open_ = v; }
	float get_eye_open() const { return eye_open_; }
	void set_sky_rays(int v) { sky_rays_ = v; }
	int get_sky_rays() const { return sky_rays_; }
	// The planet: sunlit ground throws its light on what is around it (voxel_sky.glsl BOUNCE). With ambient_shade 2 only.
	void set_bounce_light(bool on) { bounce_light_ = on; }
	bool get_bounce_light() const { return bounce_light_; }
	// The planet's air (shaders/voxel_air.glsl, clouds.glslinc): how much of the sky is clouded, 0 to 1; fog on the ground, 0 none,
	// 1 plenty. set_cloud_turn: how far the wind has turned the clouds, held there (tests); under 0: by the clock.
	void set_clouds(float v) { clouds_ = v; }
	float get_clouds() const { return clouds_; }
	void set_ground_fog(float v) { ground_fog_ = v; }
	float get_ground_fog() const { return ground_fog_; }
	void set_cloud_turn(float v) { cloud_turn_ = v; }
	// The sun's rays through the fog, and through a little dust under a roof (voxel_air.glsl RAYS): a ray or three a texel.
	void set_light_shafts(bool on) { light_shafts_ = on; }
	bool get_light_shafts() const { return light_shafts_; }
	// There is glass among the voxels (GMAT_GLASS): rays go through it. Off, they stop there, and nothing is paid.
	void set_glass(bool on) { glass_ = on; }
	bool get_glass() const { return glass_; }
	void set_ambient_shade(int v) { ambient_shade_ = v; }
	int get_ambient_shade() const { return ambient_shade_; }
	void set_corner_dark(float v) { corner_dark_ = v; }
	float get_corner_dark() const { return corner_dark_; }
	// The light the player carries (Docs/Lamp.md), rings only: mode 0 out, 1 lit, 2 lit and it casts shadows
	// (shaders/voxel_lamp.glsl). `offset`: where it is, metres in the camera's own axes, so that it moves with the picture
	// it is drawn in whatever thread draws; the caller keeps it out of the ground. `strength`: its light at the flame.
	void set_lamp(int mode, Vector3 offset, float strength, float reach_m);
	int get_lamp_mode() const;
	// The other lights, torches and flashlights in the hand or put down (Docs/Lamp.md): LIGHT_FLOATS numbers each, the
	// nearest first, at most MAX_LIGHTS - 1 (the rest left out): x, y, z; 1 where that is in the camera's own axes, 0 in the world; its reach (m);
	// the distance it is half as strong at; r, g, b times its strength; a beam's direction (in the same axes), the cosine of its edge (-1:
	// all round) and of its whole part; a number of its own (whole, over 0: its shadow map is kept by it). mode as set_lamp's.
	void set_lights(int mode, const PackedFloat32Array &lights);
	// Of the lights on a pixel so many, the strongest, get a ray each on the planet, the others go by their shadow maps.
	void set_light_rays(int n) { light_rays_ = std::clamp(n, 0, 3); }
	int get_light_rays() const { return light_rays_; }
	static constexpr int LIGHT_FLOATS = 15, MAX_LIGHTS = 256;
	static constexpr int LIGHT_MAPS = 192, MAPS_A_FRAME = 6;  // shadow maps kept; made anew a frame, beside those in the hand
	// TESTS ONLY: 0..1, the share of the ambient light the pass leaves everywhere (1 changes nothing); below 0 (the
	// default) not asked for.
	void set_ambient_share(float v) { ambient_share_ = v; }
	float get_ambient_share() const { return ambient_share_; }
	// With FSR2: how reactive a surface that was not there last frame is (voxel_composite.glsl), so that the ground
	// dug away does not show in the hole. 0: never, as it was (tests).
	void set_new_reactive(float v) { new_reactive_ = v; }
	float get_new_reactive() const { return new_reactive_; }
	void set_lod_distance(float m) { lod_distance_ = m; }  // metres; the leaf LOD starts here
	float get_lod_distance() const { return lod_distance_; }
	// The GPU sector pass: false (default) = one workgroup per sector (gen_sectors.glsl); true =
	// per brick (gen_bricks.glsl: measure, alloc, write). The A/B of 2026-12-11 (Status.md) kept the
	// sector pass: faster in the uncapped flight, and neither carries ring-1 caves through the gate.
	void set_gen_bricks(bool v) { gen_bricks_ = v; }
	bool get_gen_bricks() const { return gen_bricks_; }
	void set_gather_stats(bool v) { gather_stats_ = v; }
	bool get_gather_stats() const { return gather_stats_; }
	// Hidden: the renderer takes its rings' uploads and runs their GPU generation but draws nothing (the
	// planet builds the next face's rings this way while the current ones are still drawn). A renderer
	// with neither rings nor a world frees its pools.
	void set_hidden(bool v) { hidden_ = v; }
	// Its shaders made ahead on a thread of their own (after set_planet, before the compositor has it): it draws once they are.
	void prepare();
	void set_rocks(const Ref<VoxelRocks> &rocks);  // those that float round the planet, drawn with its loose pieces
	// The other planets and the sun, for the sky drawn behind clouds and glass: 67 vectors (voxel_air.glsl SpaceBodies), two cube map arrays.
	void set_space(const PackedVector4Array &bodies, const Ref<Texture> &colour, const Ref<Texture> &shape);
	bool is_prepared() const;
	bool get_hidden() const { return hidden_; }
	void set_lighting(Vector3 sun_dir, Color sun, Color sky, Color ground);

	// Last measured numbers (render thread writes, any thread reads). GPU times come from the
	// RenderingDevice timestamps of an earlier frame; steps from an async (non-blocking) copy of a
	// small stats buffer, only while gather_stats is on (the F1 overlay, measurement passes).
	Dictionary get_stats() const;

	// PROBES ONLY (a read-back): the values the GPU pools hold at {x, y, z, ring} points (ring-level
	// voxel coordinates), sampled after the next frame's generation passes (shaders/voxel_sample.glsl).
	// get_samples() is empty until the result arrives (a few frames), then returns it once.
	// 0xFFFFFFFF (-1): outside the ring's render window.
	void request_samples(const PackedInt32Array &points);
	PackedInt32Array get_samples();

	// Async read-back results (render thread), reached through the renderer's instance id so a
	// late callback after the renderer is freed is dropped (voxel_renderer.cpp, async_*).
	void on_stats(const PackedByteArray &data);
	void on_gen_stats(const PackedByteArray &data);
	void on_samples(const PackedByteArray &data);

private:
	void make_gen_planet(int caves);  // render thread
	double gen_planet_ms_ = 0.0;     // under stats_mutex_: time spent making them
	int gen_planet_count_ = 0;       // under stats_mutex_: faces made
	Ref<VoxelWorld> world_;
	Ref<VoxelRings> rings_;
	uint32_t water_seed_ = 0;  // render thread: the rings' terrain seed (the sea in the water pass)
	mutable std::mutex settings_mutex_;
	std::atomic<int> step_cap_{ 512 };
	std::atomic<int> debug_view_{ 0 };
	std::atomic<bool> gather_stats_{ false };
	std::atomic<bool> hidden_{ false };
	std::atomic<int> march_flags_{ 0 };
	std::atomic<bool> far_smooth_{ true };
	std::atomic<int> sun_shadows_{ 0 };
	std::atomic<float> new_reactive_{ 0.9f };
	std::atomic<int> ambient_shade_{ 0 };
	std::atomic<float> corner_dark_{ 0.5f };
	std::atomic<float> sky_floor_{ 0.15f };
	std::atomic<int> sky_rays_{ 48 };
	std::atomic<bool> bounce_light_{ false };
	std::atomic<float> clouds_{ 0.0f }, ground_fog_{ 0.0f }, cloud_turn_{ -1.0f };
	std::atomic<bool> glass_{ false };
	bool glass_seen_ = false;  // this frame's rays go through glass
	std::atomic<bool> light_shafts_{ false };
	bool flat_in_sea_ = false;  // the flat world: the camera is under the sea
	// Shaders made when first needed, on a thread of their own.
	struct Late {
		std::thread thread;
		std::atomic<bool> made{ false };
	};
	Late init_late_, glass_late_, rays_late_;
	bool preparing_ = false;
	std::atomic<double> init_ms_{ 0.0 };
	bool init();  // the shaders: on any thread
	bool shaders_done_ = false;
	void init_buffers();
	vox::PlanetState planet_state_;  // set_planet's
	bool make_late(Late &l, std::function<void()> make);
	bool prev_air_ok_ = false;
	std::atomic<double> glass_ms_{ 0.0 };
	double air_gpu_ms_ = 0.0;
	bool bounce_seen_ = false;  // the last sky pass had it
	std::atomic<float> eye_open_{ 1.0f };
	std::atomic<float> ambient_share_{ -1.0f };
	std::atomic<float> lod_distance_{ 40.0f };
	Vector3 sun_dir_ = Vector3(0.4f, 0.8f, 0.3f);
	Color sun_color_ = Color(1.0f, 0.95f, 0.85f);
	Color sky_color_ = Color(0.38f, 0.46f, 0.6f);
	Color ground_color_ = Color(0.22f, 0.2f, 0.18f);
	int lamp_mode_ = 0;  // under settings_mutex_, as the three after it
	Vector3 lamp_offset_;
	float lamp_strength_ = 0.0f, lamp_reach_ = 0.0f;
	int lights_mode_ = 0;
	std::atomic<int> light_rays_{ 3 };
	PackedFloat32Array lights_;

	// Render-thread state.
	RenderingDevice *rd_ = nullptr;
	bool init_done_ = false, init_failed_ = false;
	RID march_shader_, march_pipeline_;
	RID march64_shader_, march64_pipeline_;  // USE_INT64 variant
	RID rings_shader_, rings_pipeline_;      // the LOD rings march
	// Specialised march pipelines (switch S = 64), by key flags | debug_view << 8 | stats << 12.
	struct MarchVariant {
		RID shader, pipeline;
	};
	std::map<uint32_t, MarchVariant> variants_;
	MarchVariant glass_march_, glass_shadow_, glass_sky_, glass_bounce_, glass_lamp_, glass_objects_, glass_air_, rays_air_;
	void make_variant(MarchVariant &v, const char *file, const String &name, const String &defines);
	bool make_glass(bool planet);
	bool make_rays(bool planet);
	const MarchVariant *variant(uint32_t flags, int debug_view, bool stats);
	RID comp_shader_, comp_pipeline_;
	// The objects pass: an Object row per body and a pool of uints holding the grids (core/body_grid.h: dir,
	// then the bricks), first-fit ranges by grid id.
	Ref<VoxelPhysics> physics_;
	RID objects_shader_, objects_pipeline_, objects_buf_, pool_buf_;
	struct PoolRange {
		uint32_t off = 0, len = 0;
	};
	struct GridOnGpu {
		PoolRange range;
		uint32_t sent = 0;  // uints of it there; drawn once that is all
		std::weak_ptr<const vox::BodyGrid> grid;
	};
	std::unordered_map<uint32_t, GridOnGpu> obj_grids_;
	Ref<VoxelPhysics> physics_ahead_;
	std::atomic<uint64_t> object_bytes_per_frame_{ 4u << 20 };
	std::atomic<uint64_t> object_pool_room_{ UINT64_MAX };
	void send_grids();
	bool send_grid(const std::shared_ptr<const vox::BodyGrid> &g, uint64_t &left);
	std::vector<PoolRange> pool_free_;
	std::vector<vox::ObjectView> obj_views_;
	uint32_t objects_drawn_ = 0, objects_skipped_ = 0, pool_used_ = 0;
	std::unordered_set<uint32_t> obj_unseen_;  // bodies without room in the pool now (solid, not drawn)
	uint32_t objects_unseen_ = 0;
	uint64_t objects_unseen_total_ = 0;        // ... each counted once
	// chart: the planet's (the bodies are in its grid's metres, drawn where that lies in the world), or null.
	uint32_t run_objects(RenderSceneDataRD *sd, const PackedByteArray &rings_push, Vector2i size, const float *chart);
	// The sun pass: adds img_sun_ to img_color_ where neither the rings nor a loose piece hides the sun.
	// rings_push is the march's, world_uniforms its buffers, objects run_objects' count, chart the planet's.
	RID shadow_shader_, shadow_pipeline_;
	RID planet_shadow_shader_, planet_shadow_pipeline_;
	void run_shadow(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const float *chart);
	// The lamp pass: before the sky and ambient passes what the lamp gives each pixel (into img_lamp_), after the sun pass
	// (add) that on top of img_color_, and the sun's part with it when nothing else added it (add_sun).
	RID lamp_shader_, lamp_pipeline_, planet_lamp_shader_, planet_lamp_pipeline_;
	RID img_lamp_;
	struct Lamp {
		int mode = 0;
		Vector3 offset;
		float strength = 0.0f, reach = 0.0f;
		PackedFloat32Array others;  // set_lights
	};
	String planet_defines_;  // what set_planet's planet is like, for every shader (core/planet_body.h); set once, before the first frame
	RID lights_buf_;
	uint32_t lights_seen_ = 0;  // in lights_buf_ this frame
	// The lights' shadow maps on the planet (shaders/lights.glslinc), by the light's own number.
	struct LightMap {
		int slot = -1;
		Vector3 at, way;
		uint64_t made = 0;   // the frame, 0: never
		uint64_t asked = 0;  // the frame it was last among the lights
	};
	std::unordered_map<int64_t, LightMap> light_maps_;
	std::vector<int> light_slots_;  // free
	uint64_t light_frame_ = 0, lights_changed_ = 0;
	uint64_t ground_changed_ = 0;  // the frame something was dug or built last
	bool light_held_ = false;      // one is in the hand
	uint64_t light_swung_ = 0;     // the frame that one moved last
	MarchVariant light_map_, glass_light_map_, sun_map_, glass_sun_map_;
	RID light_cells_buf_;  // shaders/light_cells.glslinc
	RID sun_map_buf_;  // shaders/sun_map.glslinc
	bool sun_map_ok_ = false;
	double sun_map_gpu_ms_ = 0.0;  // under stats_mutex_
	Vector3 sun_map_at_, sun_map_from_;
	void run_sun_map(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, uint32_t objects, const float *chart);
	RID light_maps_buf_, img_lamp_fall_;
	bool sky_seen_ = false;  // this frame: img_sky_soft_ holds the sky seen
	bool lamp_lit_ = false;  // this frame: img_lamp_ holds its light
	void run_lamp(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const Lamp &lamp, bool add, bool add_sun, const float *chart);
	// The ambient pass, before the sun pass: takes the hidden part of the ambient light out of img_color_, and adds
	// img_sun_ itself when add_sun (shadows off). The rest as run_shadow's.
	RID ambient_shader_, ambient_pipeline_;
	RID planet_ambient_shader_, planet_ambient_pipeline_;
	void run_ambient(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, bool add_sun, bool sky, const float *chart);
	// The sky pass, before it: open sky over each face at half the width and height, averaged in img_sky_ (this frame's)
	// and img_prev_sky_, and smoothed into img_sky_soft_.
	RID sky_shader_, sky_pipeline_, planet_sky_shader_, planet_sky_pipeline_;
	RID air_shader_, air_pipeline_, cloud_noise_, cloud_sampler_, img_air_, img_prev_air_, img_way_, img_prev_way_, img_glass_, img_glass_normal_, air_params_buf_;
	Ref<VoxelRocks> rocks_;  // under settings_mutex_
	VoxelRocks::Seen rocks_seen_;
	PackedVector4Array space_bodies_;  // under settings_mutex_
	Ref<Texture> space_colour_, space_shape_;
	RID space_buf_, space_none_, space_sampler_;
	void space_balls(RID out[2]);
	void update_space();
	float eye_sun_ = 1.0f, eye_soft_ = 1.0f;  // an eclipse: the share of the sun seen at the camera, what is left of the sky's light there
	RID vol_beams_, vol_prev_beams_, vol_beams_sum_;  // the sun in the air of dark places (voxel_air.glsl BEAMS)
	bool prev_beams_ok_ = false;
	RID planet_bounce_shader_, planet_bounce_pipeline_, img_bounce_, img_prev_bounce_, img_bounce_soft_, bounce_light_buf_;
	RID img_sky_, img_prev_sky_, img_sky_soft_;
	int32_t changed_lo_[3] = {}, changed_hi_[3] = {};  // what was dug or built last, level-0 voxels
	int changed_frames_ = 0;                          // frames it is still told to the sky pass
	int dug_frames_ = 0;                              // and to the composite
	bool prev_sky_ok_ = false;  // the frame before ran it, at this size
	bool run_sky(RenderSceneDataRD *sd, const PackedByteArray &rings_push, const TypedArray<Ref<RDUniform>> &world_uniforms, Vector2i size, uint32_t objects, const float *chart);
	// The water pass: its buffers (core/gpu_layout.h, "Water"), the last uploads taken.
	Ref<VoxelWater> water_;
	Ref<VoxelPlanet> planet_;
	RID planet_shader_, planet_pipeline_, planet_map_buf_;
	RID planet_march_shader_, planet_march_pipeline_;  // the rings march on a planet face's grid
	uint64_t planet_map_version_ = 0;
	double planet_gpu_ms_ = 0.0;
	// The planet pass over the images (keep_voxels: the march drew first). Push: sun, sky, ground.
	void update_planet_map(const Ref<VoxelPlanet> &planet);
	// The voxels, for the air pass's rays; chart null: the flat world.
	struct AirRays {
		const PackedByteArray &rings_push;
		const TypedArray<Ref<RDUniform>> &world_uniforms;
		uint32_t objects;
		const float *chart;
	};
	void run_air(RenderSceneDataRD *sd, Vector2i size, const float sun_dir[4], const float sun_color[4], const float sky_color[4], const float ground_color[4], float highest, float map_size, const AirRays *rays);
	float cloud_turn() const;
	bool run_planet(RenderSceneDataRD *sd, Vector2i size, bool keep_voxels, const float sun_dir[4], const float sun_color[4], const float sky_color[4], const float ground_color[4], const AirRays *rays = nullptr);
	// Into Godot's framebuffer: the images' colour, velocity and depth. False without a velocity buffer.
	bool run_composite(const Ref<RenderSceneBuffersRD> &rb, RenderSceneDataRD *sd, Vector2i size);
	RID water_shader_, water_pipeline_, water_tiles_buf_, water_cols_buf_, water_far_buf_;
	std::vector<vox::WaterUpload> water_ups_;
	std::vector<vox::WaterFarUpload> water_far_ups_;
	uint32_t water_far_tiles_ = 0;
	uint32_t water_dist_entries_ = 0;  // distant water entries drawn (WaterPlan section 19)
	uint32_t water_slots_ = 0;
	uint64_t water_upload_bytes_ = 0;
	bool run_water(RenderSceneDataRD *sd, const PackedByteArray &rings_push, Vector2i size, const float *chart);
	RID planet_water_shader_, planet_water_pipeline_;  // ponds and streams on the planet's grid
	uint32_t planet_water_ = 0;  // what the planet pass is told of the water (voxel_planet.glsl, pc.water)
	bool pool_alloc(uint32_t len, uint32_t &off);
	void pool_free(PoolRange r);
	int64_t comp_fb_format_ = -1;
	RID bufs_[vox::BUF_ALL];
	// GPU terrain generation (Docs/GpuGenPlan.md step 3).
	RID gen_passes_shader_, gen_passes_pipeline_, gen_sectors_shader_, gen_sectors_pipeline_, gen_bricks_shader_, gen_bricks_pipeline_;
	bool gen_bricks_ = false;
	// The same two passes compiled with TG_CAVE_MAX_LEVEL 0 (no ring-1 caves), made when first needed.
	RID gen_sectors0_shader_, gen_sectors0_pipeline_, gen_bricks0_shader_, gen_bricks0_pipeline_;
	int gen_cave_level_ = 5;  // the rings' TerrainGen::cave_max_level, read in sync_world
	bool gen_is_planet_ = false;   // the rings are the planet's (Docs/PlanetPlan.md section 5), read in sync_world
	float gen_chart_[4] = { 0, 0, 0, 1 };  // their chart (section 12)
	struct GenVariant {
		RID passes_shader, passes_pipeline, sectors_shader, sectors_pipeline, bricks_shader, bricks_pipeline;
	};
	std::map<int, GenVariant> gen_planet_;  // the generation passes compiled for a planet face
	RID gen_state_read_buf_;
	bool gen_stats_in_flight_ = false;
	uint32_t gen_seed_ = 0;
	void run_gen_chunk(const vox::GenChunk &c);
	// Probe sampling.
	RID sample_shader_, sample_pipeline_, sample_points_, sample_values_;
	PackedInt32Array sample_request_, sample_result_;
	bool sample_in_flight_ = false;
	void run_samples();
	vox::GpuCapacity cap_;
	uint64_t world_generation_ = 0;
	RID img_color_, img_depth_, img_normal_, img_velocity_;
	RID img_prev_depth_;          // last frame's img_depth_ (they change places)
	bool prev_depth_ok_ = false;  // the frame before was drawn here, at this size
	RID img_sun_;  // rgba16f: the sun's part while it is kept apart (RINGS_FLAG_SUN_SPLIT)
	Vector2i img_size_;
	RID stats_buf_;
	bool stats_in_flight_ = false;
	uint32_t frame_ = 0;
	std::vector<vox::UploadBatch> batches_;

	// Results.
	mutable std::mutex stats_mutex_;
	double march_gpu_ms_ = 0.0, objects_gpu_ms_ = 0.0, shadow_gpu_ms_ = 0.0, ambient_gpu_ms_ = 0.0, sky_gpu_ms_ = 0.0, lamp_gpu_ms_ = 0.0, water_gpu_ms_ = 0.0, composite_gpu_ms_ = 0.0, callback_cpu_ms_ = 0.0, upload_cpu_ms_ = 0.0;
	double gen_gpu_ms_ = 0.0;
	double gen_cost_ms_ = 0.0;        // render thread: the last measured generation frame, for the rings' budget
	uint32_t gen_cost_sectors_ = 0;
	double gen_pass_ms_[8] = {};
	uint32_t gen_sectors_frame_ = 0, gen_chunks_frame_ = 0;
	uint32_t gen_header_[16] = {};
	uint64_t upload_bytes_ = 0, upload_ranges_ = 0, upload_total_ = 0;
	uint64_t steps_sum_ = 0, steps_max_ = 0, rays_ = 0, hits_ = 0;
	double motion_px_avg_ = 0.0;
	double group_max_avg_ = 0.0;  // mean over 8x8 tiles of the tile's slowest ray, in steps  // mean voxel motion vector length, internal pixels
	Vector2i internal_size_;
	String status_ = "not run";

	bool ensure_init();
	void ensure_images(Vector2i size);
	void sync_world();
	void free_buffers();
	void free_images();
	void read_timestamps();
	RID compile(const String &path, const String &name, const String &defines = String());
};

} // namespace godot
