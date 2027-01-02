shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, ambient_light_disabled, fog_disabled;

// The floating rocks past where their voxels are (RockBelt, Docs/Space.md): all of a belt in one mesh, lit as the voxels are (voxel_objects.glsl). Each fades in
// as it gets big enough to see, and gives way to its voxels, and comes back from them, by scattered points over half a second.

uniform sampler2D rocks : filter_nearest, repeat_disable;  // a column a rock: its middle and how much of it shows; its turn
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_color = vec3(1.0);
uniform vec3 sky_color = vec3(0.38, 0.46, 0.6);
uniform vec3 ground_color = vec3(0.22, 0.2, 0.18);
uniform float planet_radius = 2000.0;
uniform float all_show = 1.0;  // none from the ground: they made the sky busy

uniform vec4 space_shade = vec4(0.0);  // (an eclipse: as on the voxels)
uniform vec4 space_sun = vec4(0.0);
uniform vec4 space_eye = vec4(1.0);
#include "res://shaders/space_shade.gdshaderinc"

varying flat float show;
varying vec3 normal_w;
varying vec3 place;

vec3 turn(vec4 q, vec3 v) {
	return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

void vertex() {
	int i = int(UV.x + 0.5);
	vec4 mid = texelFetch(rocks, ivec2(i, 0), 0);
	vec4 q = texelFetch(rocks, ivec2(i, 1), 0);
	float far = length((MODEL_MATRIX * vec4(mid.xyz, 1.0)).xyz - CAMERA_POSITION_WORLD);
	float px = UV.y / far * abs(PROJECTION_MATRIX[1][1]) * 0.5 * VIEWPORT_SIZE.y;  // its radius on the screen
	VERTEX = mid.xyz + turn(q, VERTEX) * max(1.0, 0.7 / px);  // (or the far ones would flicker between two points of the picture)
	normal_w = mat3(MODEL_MATRIX) * turn(q, NORMAL);
	place = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	show = mid.w * all_show * smoothstep(0.22, 0.75, px);
	if (show <= 0.0) {
		VERTEX = vec3(0.0);  // (all its corners in one point: nothing is drawn)
	}
}

void fragment() {
	float n = fract(52.9829189 * fract(dot(FRAGCOORD.xy + 5.588238 * floor(mod(TIME * 60.0, 64.0)), vec2(0.06711056, 0.00583715))));
	if (n >= show) {
		discard;
	}
	vec3 c = COLOR.rgb;
	c = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), greaterThan(c, vec3(0.04045)));
	float along = dot(place, sun_dir);
	bool night = along < 0.0 && length(place - sun_dir * along) < planet_radius;
	vec3 w = normalize(normal_w);
	vec3 up = night ? -sun_dir : sun_dir;
	vec3 ambient = mix(ground_color, sky_color, dot(w, up) * 0.5 + 0.5) * (night ? 0.15 : 1.0);
	float seen = space_shadow(place);
	ALBEDO = c * (ambient * space_soft(seen) + seen * (night ? vec3(0.0) : sun_color * max(dot(w, sun_dir), 0.0)));
}
