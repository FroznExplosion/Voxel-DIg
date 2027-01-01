shader_type spatial;
// A torch or a flashlight far off (CarriedLights): a round point of light, never under three pixels wide, behind the ground
// that is before it. It comes in from 40 m on, where the lamp itself gets too small to see.
render_mode unshaded, blend_add, depth_draw_never, shadows_disabled, fog_disabled, cull_disabled;

varying float shine;

void vertex() {
	vec3 at = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float dist = length(at);
	float pixel = 2.0 * dist / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	float wide = max(0.35, pixel * 5.0);
	// As it shrinks no further it grows fainter.
	shine = smoothstep(40.0, 70.0, dist) * (1.0 - smoothstep(2000.0, 3000.0, dist)) * mix(1.0, 0.35, smoothstep(100.0, 1500.0, dist));
	// A little before its wall.
	at *= 1.0 - min(0.4 / dist, 0.5);
	POSITION = PROJECTION_MATRIX * vec4(at + vec3(VERTEX.xy * wide, 0.0), 1.0);
}

void fragment() {
	float r = length(UV * 2.0 - 1.0);
	float core = exp(-r * r * 5.0) * (1.0 - smoothstep(0.8, 1.0, r));
	ALBEDO = COLOR.rgb * core * shine * 1.2;
}
