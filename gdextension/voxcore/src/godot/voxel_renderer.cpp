#include "godot/voxel_renderer.h"

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/framebuffer_cache_rd.hpp>
#include <godot_cpp/classes/rd_framebuffer_pass.hpp>
#include <godot_cpp/classes/rd_pipeline_color_blend_state.hpp>
#include <godot_cpp/classes/rd_pipeline_color_blend_state_attachment.hpp>
#include <godot_cpp/classes/rd_pipeline_depth_stencil_state.hpp>
#include <godot_cpp/classes/rd_pipeline_multisample_state.hpp>
#include <godot_cpp/classes/rd_pipeline_rasterization_state.hpp>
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
#include <godot_cpp/variant/utility_functions.hpp>

#include <chrono>
#include <cstring>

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
	ClassDB::bind_method(D_METHOD("get_rings"), &VoxelRenderer::get_rings);
	ClassDB::bind_method(D_METHOD("set_step_cap", "steps"), &VoxelRenderer::set_step_cap);
	ClassDB::bind_method(D_METHOD("get_step_cap"), &VoxelRenderer::get_step_cap);
	ClassDB::bind_method(D_METHOD("set_debug_view", "view"), &VoxelRenderer::set_debug_view);
	ClassDB::bind_method(D_METHOD("get_debug_view"), &VoxelRenderer::get_debug_view);
	ClassDB::bind_method(D_METHOD("set_march_flags", "flags"), &VoxelRenderer::set_march_flags);
	ClassDB::bind_method(D_METHOD("get_march_flags"), &VoxelRenderer::get_march_flags);
	ClassDB::bind_method(D_METHOD("set_lod_distance", "metres"), &VoxelRenderer::set_lod_distance);
	ClassDB::bind_method(D_METHOD("get_lod_distance"), &VoxelRenderer::get_lod_distance);
	ClassDB::bind_method(D_METHOD("set_gather_stats", "on"), &VoxelRenderer::set_gather_stats);
	ClassDB::bind_method(D_METHOD("get_gather_stats"), &VoxelRenderer::get_gather_stats);
	ClassDB::bind_method(D_METHOD("set_lighting", "sun_dir", "sun_color", "sky_color", "ground_color"), &VoxelRenderer::set_lighting);
	ClassDB::bind_method(D_METHOD("get_stats"), &VoxelRenderer::get_stats);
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
	Array rids;
	for (const RID &r : { comp_pipeline_, comp_shader_, march_pipeline_, march_shader_, march64_pipeline_, march64_shader_, rings_pipeline_, rings_shader_, img_color_, img_depth_, img_normal_, img_velocity_, stats_buf_ }) {
		rids.push_back(r);
	}
	for (const RID &b : bufs_) {
		rids.push_back(b);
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

void VoxelRenderer::set_lighting(Vector3 sun_dir, Color sun, Color sky, Color ground) {
	std::lock_guard<std::mutex> lock(settings_mutex_);
	sun_dir_ = sun_dir.normalized();
	sun_color_ = sun;
	sky_color_ = sky;
	ground_color_ = ground;
}

Dictionary VoxelRenderer::get_stats() const {
	std::lock_guard<std::mutex> lock(stats_mutex_);
	Dictionary d;
	d["status"] = status_;
	d["march_gpu_ms"] = march_gpu_ms_;
	d["composite_gpu_ms"] = composite_gpu_ms_;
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
	return d;
}

RID VoxelRenderer::compile(const String &path, const String &name, const String &defines) {
	String src = load_source(path);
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
	Ref<RDShaderSPIRV> spirv = rd_->shader_compile_spirv_from_source(source);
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
	return rd_->shader_create_from_spirv(spirv, name);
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

bool VoxelRenderer::ensure_init() {
	if (init_done_) {
		return true;
	}
	if (init_failed_) {
		return false;
	}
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
	stats_buf_ = rd_->storage_buffer_create(32);  // 7 uints used
	init_done_ = true;
	return true;
}

void VoxelRenderer::free_images() {
	for (RID *r : { &img_color_, &img_depth_, &img_normal_, &img_velocity_ }) {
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
	auto make = [&](RenderingDevice::DataFormat format) {
		Ref<RDTextureFormat> f;
		f.instantiate();
		f->set_format(format);
		f->set_width(size.x);
		f->set_height(size.y);
		f->set_usage_bits(RenderingDevice::TEXTURE_USAGE_STORAGE_BIT | RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_CAN_COPY_FROM_BIT);
		Ref<RDTextureView> v;
		v.instantiate();
		return rd_->texture_create(f, v);
	};
	img_color_ = make(RenderingDevice::DATA_FORMAT_R16G16B16A16_SFLOAT);
	img_depth_ = make(RenderingDevice::DATA_FORMAT_R32_SFLOAT);
	img_normal_ = make(RenderingDevice::DATA_FORMAT_R8G8B8A8_UNORM);
	img_velocity_ = make(RenderingDevice::DATA_FORMAT_R16G16_SFLOAT);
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
		return;
	}
	const auto t0 = std::chrono::steady_clock::now();
	batches_.clear();
	uint64_t gen = 0;
	vox::GpuCapacity cap;
	if (rg.is_valid()) {
		rg->take_batches(batches_, gen, cap);
		gen |= 1ull << 63;  // rings and a world never share a generation number
	} else {
		w->take_batches(batches_, gen, cap);
	}
	if (gen != world_generation_ || cap.total_bytes() != cap_.total_bytes() || !bufs_[0].is_valid()) {
		if (cap.refs == 0) {
			return;  // no pools sized yet (pack_uploads sizes them)
		}
		free_buffers();
		cap_ = cap;
		world_generation_ = gen;
		for (int b = 0; b < vox::BUF_COUNT; ++b) {
			const uint64_t bytes = std::max<uint64_t>(16, cap_.bytes(vox::GpuBuffer(b)));
			bufs_[b] = rd_->storage_buffer_create(uint32_t(bytes));
			if (!bufs_[b].is_valid()) {
				std::lock_guard<std::mutex> lock(stats_mutex_);
				status_ = vformat("storage buffer %d of %d bytes failed", b, int64_t(bytes));
				free_buffers();
				return;
			}
		}
		// Sectors start empty; every slot is also written by the first full upload.
		rd_->buffer_clear(bufs_[vox::BUF_SECTORS], 0, uint32_t(std::max<uint64_t>(16, cap_.bytes(vox::BUF_SECTORS))));
	}
	uint64_t bytes = 0, ranges = 0;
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
	}
	std::lock_guard<std::mutex> lock(stats_mutex_);
	upload_bytes_ = bytes;
	upload_ranges_ = ranges;
	upload_total_ += bytes;
	upload_cpu_ms_ = ms_since(t0);
}

void VoxelRenderer::read_timestamps() {
	const uint32_t n = rd_->get_captured_timestamps_count();
	uint64_t t_begin = 0, t_march = 0, t_comp = 0;
	for (uint32_t i = 0; i < n; ++i) {
		const String name = rd_->get_captured_timestamp_name(i);
		if (name == "VoxelMarch begin") {
			t_begin = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelMarch end") {
			t_march = rd_->get_captured_timestamp_gpu_time(i);
		} else if (name == "VoxelComposite end") {
			t_comp = rd_->get_captured_timestamp_gpu_time(i);
		}
	}
	if (t_begin && t_march >= t_begin) {
		std::lock_guard<std::mutex> lock(stats_mutex_);
		march_gpu_ms_ = double(t_march - t_begin) / 1.0e6;  // nanoseconds
		if (t_comp >= t_march) {
			composite_gpu_ms_ = double(t_comp - t_march) / 1.0e6;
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
	sync_world();
	if (!bufs_[0].is_valid()) {
		return;
	}
	ensure_images(size);

	Ref<VoxelWorld> w;
	Ref<VoxelRings> rg;
	MarchPush pc{};
	{
		std::lock_guard<std::mutex> lock(settings_mutex_);
		w = world_;
		rg = rings_;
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
	PackedByteArray push;
	RID shader, pipeline;
	int nbufs = vox::BUF_RINGS;  // the Phase 0 march has no ring windows
	if (rings_mode) {
		RingsPush rp{};
		const double vs = rg->get_voxel_size();
		const Vector3 cam = sd->get_cam_transform().origin;
		const double c[3] = { double(cam.x) / vs, double(cam.y) / vs, double(cam.z) / vs };
		for (int a = 0; a < 3; ++a) {
			rp.cam[a] = int32_t(std::floor(c[a]));
			rp.cam_frac[a] = float(c[a] - std::floor(c[a]));
		}
		rp.cam[3] = rg->get_ring_count();
		rp.cam_frac[3] = float(vs);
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
		rp.flags = uint32_t(int(march_flags_));
		push.resize(sizeof(RingsPush));
		std::memcpy(push.ptrw(), &rp, sizeof(RingsPush));
		shader = rings_shader_;
		pipeline = rings_pipeline_;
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
	rd_->compute_list_set_push_constant(cl, push, uint32_t(push.size()));
	rd_->compute_list_dispatch(cl, tiles, 1, 1);
	rd_->compute_list_end();
	rd_->capture_timestamp("VoxelMarch end");
	if (stats && !stats_in_flight_) {
		stats_in_flight_ = true;
		rd_->buffer_get_data_async(stats_buf_, callable_mp(this, &VoxelRenderer::on_stats), 0, 32);
	}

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
		const RID cset = UniformSetCacheRD::get_cache(comp_shader_, 0, comp_uniforms);
		const int64_t dl = rd_->draw_list_begin(fb, RenderingDevice::DRAW_DEFAULT_ALL);
		rd_->draw_list_bind_render_pipeline(dl, comp_pipeline_);
		rd_->draw_list_bind_uniform_set(dl, cset, 0);
		rd_->draw_list_draw(dl, false, 1, 3);
		rd_->draw_list_end();
		rd_->capture_timestamp("VoxelComposite end");
	}

	std::lock_guard<std::mutex> lock(stats_mutex_);
	callback_cpu_ms_ = ms_since(t0);
	internal_size_ = size;
	status_ = velocity.is_valid() ? "ok" : "ok (no velocity buffer)";
}

} // namespace godot
