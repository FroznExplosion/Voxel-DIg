shader_type sky;

// The flat world's sky: a ProceduralSkyMaterial's, written out so that shaders/voxel_air.glsl (sky_behind, FLAT) can draw the
// same one behind clouds and glass: change both together. Colours are linear, a quarter of the haze's colour mixed in.

void sky() {
	vec3 d = normalize(EYEDIR);
	float c = 1.0 - acos(clamp(d.y, -1.0, 1.0)) / 1.57079633;
	vec3 col = mix(vec3(0.4131, 0.5314, 0.7064), vec3(0.1615, 0.2737, 0.5654), clamp(1.0 - pow(1.0 - max(c, 0.0), 1.0 / 0.15), 0.0, 1.0));
	float off = acos(clamp(dot(d, normalize(LIGHT0_DIRECTION)), -1.0, 1.0));
	if (d.y > 0.0 && off < 0.5235988) {
		col = mix(vec3(1.1, 1.0023, 0.8232), col, clamp(1.0 - pow(1.0 - off / 0.5235988, 1.0 / 0.15), 0.0, 1.0));
	}
	COLOR = col;
}
