// The shadow another planet or a moon throws on this one (Docs/Space.md): at each place the share of the sun that is seen past it, so that in an eclipse a
// round shadow with a soft edge runs over ground, sea, clouds and air. Shared by the sky and the passes, as space_bodies.gdshaderinc.
// The includer has vec4 space_shade (the ball in the sun's way: middle, radius; radius 0: none), space_sun (the sun's middle, radius) and
// space_eye (x: the share of the sun's light at the camera, y: space_soft of it). Space.light_left: the same on the CPU.

// So much further out than the sun's own width makes it, in the ball's radii, the shadow's edge runs: these planets are so small that from the
// dark middle of an eclipse one sees past its edge, and there it was broad day.
#define SHADE_EDGE 1.9

// How much of the sun's light a ball leaves to be seen: `off` how far its middle is off the line to the sun, `sun_r` how wide the sun is there.
float space_past(float off, float r, float sun_r, float edge) {
	return max(smoothstep(r - sun_r, r + sun_r + edge * r, off), 1.0 - min((r * r) / (sun_r * sun_r), 1.0));
}

float space_shadow(vec3 p) {
	if (space_shade.w <= 0.0) {
		return 1.0;
	}
	vec3 s = space_sun.xyz - p;
	float far = length(s);
	s /= far;
	vec3 to = space_shade.xyz - p;
	float along = dot(to, s);
	if (along <= 0.0 || along >= far) {
		return 1.0;
	}
	return space_past(length(to - s * along), space_shade.w, along * space_sun.w / far, SHADE_EDGE);
}

// What is left of the sky's light where so much of the sun is seen: in the shadow the sky is still lit from all round its edge.
float space_soft(float seen) {
	return 0.07 + 0.93 * seen;
}

// The light a moon or a planet in the night sky throws on ground at p that looks along n, over the night's own light from the sky: `glow` its direction
// times its strength (Space._shine), sun: towards the sun. No shadows of its own, but none where it is under the horizon.
float space_moonlight(vec4 glow, vec3 p, vec3 n, vec3 sun) {
	float strong = length(glow.xyz);
	if (strong < 0.001) {
		return 0.0;
	}
	vec3 up = normalize(p), m = glow.xyz / strong;
	float day = smoothstep(-0.12, 0.05, dot(up, sun));
	return strong * max(dot(n, m), 0.0) * smoothstep(-0.03, 0.12, dot(up, m)) * 0.15 / (0.15 + 0.85 * day);
}
