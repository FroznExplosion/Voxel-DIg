// The sun and the other planets, moons and rocks as they are seen from afar (Docs/Space.md): balls with the hills and colours their
// own generators give (VoxelPlanet.bake_ball), as cube maps. Shared by the sky (planet_sky.gdshader) and by the pass for clouds and
// glass, which draws the same sky behind them (voxel_air.glsl): written so that both languages take it. Places are metres from the
// middle of the planet the player is at, along its own axes.
// (Before it space_shade.gdshaderinc.) The includer has (Space.frame): vec4 space_at[] (middle, radius), space_turn[] (a quaternion: from here to its own axes),
// space_air[] (its air's colour, how much of it), space_more[] (the highest ground over the radius, its layer, the air's height over
// the radius, how near the player is to it, 0 to 1), space_sun (the sun's middle, radius; 0: none of this), space_misc (how many, the sun's light here, a pixel's
// angle, the radius of the planet here), space_stars (a quaternion: from here to where the stars are), space_glow[] (what the planet or
// moon beside it throws on it of the sun's light: direction times strength; the last: on the planet here); samplerCubeArray space_colour, space_shape.
#define SPACE_MOST 16

vec3 space_rotate(vec4 q, vec3 v) {
	return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

// The same at the point p of ball `me`, past all the others and the planet here (Space.sun_seen: the same on the CPU).
float space_sun_seen(vec3 p, int me) {
	vec3 s = space_sun.xyz - p;
	float far = length(s);
	s /= far;
	float wide = space_sun.w / far;
	float seen = 1.0;
	int n = int(space_misc.x);
	for (int i = -1; i < n; i++) {
		if (i == me) {
			continue;
		}
		vec4 b = i < 0 ? vec4(0.0, 0.0, 0.0, space_misc.w) : space_at[i];
		// These planets are so big beside their moons' ways that every full moon stood in its planet's shadow, and there was none to see: from afar
		// that shadow is a third as wide, and passes over the moon in a minute or two. Near the moon it is what it is.
		bool planets = b.w > space_at[me].w;
		float edge = planets ? 0.4 : SHADE_EDGE;
		b.w *= planets ? mix(0.35, 1.0, space_more[me].w) : 1.0;
		vec3 to = b.xyz - p;
		float along = dot(to, s);
		if (along <= 0.0 || along >= far) {
			continue;
		}
		float off = length(to - s * along);
		if (off < b.w * (1.0 + edge) + along * wide) {
			seen *= space_past(off, b.w, along * wide, edge);
		}
	}
	return seen;
}

// What of them the ray o + t d meets: their light, and how much of what is behind shows (1: all of it). `met`: metres to it; 0: none.
vec4 space_look(vec3 o, vec3 d, vec3 sunlight, out float met) {
	met = 0.0;
	vec3 light = vec3(0.0);
	float through = 1.0;
	float nearest = 1e30;
	vec3 halo = vec3(0.0);
	int n = int(space_misc.x);
	for (int i = 0; i < n; i++) {
		vec3 to = space_at[i].xyz - o;
		float r = space_at[i].w;
		float mid = dot(to, d);
		vec3 perp = to - d * mid;  // (not from the squares of the distances: at 50 km those lose the planet)
		float d2 = dot(perp, perp);
		float top = r * space_more[i].x;
		float air = space_air[i].w;
		float reach = top + r * space_more[i].z * 5.0 * air;
		if (mid < -reach || d2 > reach * reach) {
			continue;
		}
		float hit = -1.0;
		if (d2 < top * top) {
			float half_way = sqrt(top * top - d2);
			float t = max(mid - half_way, 0.0);
			float lod = max(log2(max(space_misc.z * t, 1e-6) * 160.0 / r), 0.0);  // (256 texels to a quarter turn)
			for (int k = 0; k < 48 && t < mid + half_way; k++) {
				vec3 p = d * (t - mid) - perp;
				float l = length(p);
				float high = l - r * (textureLod(space_shape, vec4(space_rotate(space_turn[i], p / l), space_more[i].y), lod).a + 0.7);
				if (high < 0.0015 * r) {
					hit = t;
					break;
				}
				t += max(high * 0.6, 0.002 * r);
			}
			if (hit >= 0.0 && hit < nearest) {
				vec3 p = d * (hit - mid) - perp;
				vec3 up = normalize(p);
				vec3 own = space_rotate(space_turn[i], up);
				vec3 albedo = pow(textureLod(space_colour, vec4(own, space_more[i].y), lod).rgb, vec3(2.2));
				vec4 back = vec4(-space_turn[i].xyz, space_turn[i].w);
				vec3 normal = normalize(space_rotate(back, textureLod(space_shape, vec4(own, space_more[i].y), lod).rgb * 2.0 - 1.0));
				vec3 at = space_at[i].xyz + p;
				vec3 s = normalize(space_sun.xyz - at);
				float day = smoothstep(-0.08, 0.06, dot(up, s));
				float seen = day > 0.0 ? space_sun_seen(at, i) : 0.0;
				float near = space_more[i].w;
				if (air <= 0.0) {  // (PlanetScene.set_sun has 1.5; from afar a moon is the brightest thing of the night, and its dark plains are grey)
					albedo = mix(mix(albedo, vec3(0.30, 0.30, 0.31), 0.3) * 2.3, albedo, near);
				}
				vec3 c = albedo * sunlight * (air > 0.0 ? 1.0 : 1.5) *
						 (max(dot(normal, s), 0.0) * day * (vec3(seen) + (1.0 - seen) * (1.0 - near) * vec3(0.16, 0.05, 0.02))  // (in its planet's shadow: copper) + (air > 0.0 ? vec3(0.38, 0.46, 0.60) : vec3(0.08, 0.085, 0.10)) * (0.15 + 0.85 * day * seen)  // (its night as light as it is there)
						 + vec3(1.25, 1.4, 1.7) * max(dot(normal, space_glow[i].xyz), 0.0));
				// Its air before its ground: more of it towards the edge.
				float haze = air * (0.26 + 0.70 * pow(1.0 - max(-dot(d, up), 0.0), 3.0));
				c *= 1.0 + 0.35 * air;  // (the ground's own pass is so much lighter)
				c += air * vec3(0.004, 0.011, 0.016) * (0.4 + 7.0 * max(dot(up, space_glow[i].xyz), 0.0)) * (1.0 - day);  // (the sea has the night sky in it)
				c = c * (1.0 - 0.3 * haze) + space_air[i].rgb * sunlight * (0.62 * day * seen * haze);  // (light put to it, none taken: by night it was darker than the ground one came to)
				nearest = hit;
				met = hit;
				light = c;
				through = 0.0;
			}
		}
		if (hit < 0.0 && air > 0.0 && mid > 0.0) {
			// The air round its edge.
			float over = max(sqrt(d2) - r, 0.0) / (r * space_more[i].z);
			vec3 at = space_at[i].xyz - perp;
			vec3 s = normalize(space_sun.xyz - at);
			float day = smoothstep(-0.25, 0.06, dot(normalize(-perp), s));
			halo += space_air[i].rgb * sunlight * (0.85 * air * day * exp(-over * 0.8) * (1.0 - smoothstep(3.2, 4.4, over)));
		}
	}
	return vec4(light + halo * through, through);
}

// The sun's disc and its glare; `covered`: 0 where a ball is before it.
vec3 space_sunlight(vec3 o, vec3 d, vec3 colour, float covered) {
	vec3 to = space_sun.xyz - o;
	float mid = dot(to, d);
	float off = length(to - d * mid);
	float soft = max(mid * space_misc.z * 0.7, 1.0);
	float disc = mid > 0.0 ? 1.0 - smoothstep(space_sun.w - soft, space_sun.w + soft, off) : 0.0;
	float edge = clamp(off / space_sun.w, 0.0, 1.0);
	float mu = max(mid / length(to), 0.0);
	return colour * (disc * covered * 30.0 * (1.0 - 0.5 * edge * edge) + (pow(mu, 800.0) * 2.0 + pow(mu, 90.0) * 0.10) * (0.04 + 0.96 * covered));
}
