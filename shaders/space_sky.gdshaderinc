// What else there is in the sky (Docs/Space.md "The sky's show"): the stars and the Milky Way, rings round planets, auroras, meteors. Shared by the sky
// (planet_sky.gdshader), the pass for clouds and glass (voxel_air.glsl) and the planet pass (voxel_planet.glsl), as space_bodies.gdshaderinc, after which it comes.
// The includer has (Space._light): vec4 space_ring[12] (four rings of three: middle, inner radius; the way it lies round, outer radius; the planet's radius,
// a number of its own, how much of it there is, -), space_pole (the planet here's axis; how strong its auroras are, 0: none), space_curtain (their lower and upper edge
// in metres over the sea, the time), space_meteor[8] (four of two: head, brightness; tail).

float sky_hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float sky_noise(vec3 p) {  // 0 to 1, even
	vec3 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(sky_hash(i), sky_hash(i + vec3(1.0, 0.0, 0.0)), f.x), mix(sky_hash(i + vec3(0.0, 1.0, 0.0)), sky_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
			mix(mix(sky_hash(i + vec3(0.0, 0.0, 1.0)), sky_hash(i + vec3(1.0, 0.0, 1.0)), f.x), mix(sky_hash(i + vec3(0.0, 1.0, 1.0)), sky_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y), f.z);
}

float sky_clouds(vec3 p) {
	return sky_noise(p) * 0.52 + sky_noise(p * 2.03 + 7.1) * 0.27 + sky_noise(p * 4.1 + 3.7) * 0.14 + sky_noise(p * 8.3 + 1.9) * 0.07;
}

// Stars, and the galaxy's band across them, which needs a darker sky. `d`: a direction among the stars; `night`: 0 to 1.
vec3 space_deep(vec3 d, float night) {
	vec3 over = normalize(vec3(0.46, 0.55, -0.70)), core = normalize(cross(over, vec3(0.2, 1.0, 0.35)));
	float off = dot(d, over), along = dot(d, core) * 0.5 + 0.5;
	float band = exp(-off * off * 22.0);
	vec3 light = vec3(0.0);
	if (band > 0.02) {
		float wide = sky_clouds(d * 3.1 + 11.0), fine = sky_clouds(d * 9.0 + 2.0);
		float glow = band * (0.25 + 0.75 * along) * smoothstep(0.18, 0.85, wide * 0.65 + fine * 0.35 + 0.18 * band);
		float bulge = exp(-off * off * 38.0) * pow(along, 7.0);
		// Dust before it: dark lanes along its middle.
		float dust = smoothstep(0.44, 0.68, sky_clouds(d * 5.3 + vec3(31.0, 5.0, 17.0))) * exp(-(off + 0.03) * (off + 0.03) * 120.0);
		light = (vec3(0.50, 0.58, 0.85) * glow + vec3(1.0, 0.76, 0.52) * bulge * (0.5 + 0.5 * fine)) * (1.0 - 0.85 * dust);
		light += vec3(0.75, 0.20, 0.38) * glow * smoothstep(0.66, 0.80, fine) * 0.5;  // (glowing gas)
	}
	vec3 cell = floor(d * 420.0);
	float s = sky_hash(cell), kind = sky_hash(cell + 7.0);
	vec3 tint = kind < 0.25 ? vec3(1.0, 0.80, 0.62) : (kind > 0.7 ? vec3(0.72, 0.83, 1.0) : vec3(1.0));
	light = light * (0.12 * night * night * night) + night * tint * (step(0.9975 - 0.005 * band, s) * (0.4 + 0.6 * kind) * 1.5);
	return light;
}

// The rings the ray meets before `far` metres: their light, and how much of what is behind shows.
vec4 space_rings(vec3 o, vec3 d, vec3 sunlight, float far) {
	vec4 sum = vec4(0.0, 0.0, 0.0, 1.0);
	for (int k = 0; k < 4; k++) {
		vec4 mid = space_ring[k * 3], n = space_ring[k * 3 + 1], more = space_ring[k * 3 + 2];
		if (more.z <= 0.0) {
			break;
		}
		float slant = dot(d, n.xyz);
		if (abs(slant) < 1e-5) {
			continue;
		}
		float t = dot(mid.xyz - o, n.xyz) / slant;
		if (t <= 0.0 || t >= far) {
			continue;
		}
		vec3 p = o + d * t - mid.xyz;
		float r = length(p);
		if (r <= mid.w || r >= n.w) {
			continue;
		}
		float x = (r - mid.w) / (n.w - mid.w);
		// Bands by the distance from the planet, evened out where a pixel holds many; a gap as Cassini's.
		float px = t * space_misc.z / (n.w - mid.w) / max(abs(slant), 0.05);
		float bands = mix(sky_noise(vec3(x * 130.0, more.y, 0.5)), 0.5, clamp(px * 90.0, 0.0, 1.0)) * 0.35 + mix(sky_noise(vec3(x * 34.0, more.y, 3.5)), 0.5, clamp(px * 24.0, 0.0, 1.0)) * 0.4
				+ sky_noise(vec3(x * 9.0, more.y, 9.5)) * 0.45;
		float there = smoothstep(0.0, 0.05, x) * smoothstep(1.0, 0.9, x) * (1.0 - 0.9 * smoothstep(0.016, 0.006, abs(x - 0.62)));
		float thick = there * smoothstep(0.18, 0.85, bands) * more.z;
		// So near that one is among its rocks it is no sheet any more.
		thick *= smoothstep(20.0, 260.0, t);
		thick = 1.0 - pow(1.0 - min(thick * 0.85, 0.95), 1.0 / max(abs(slant), 0.25) * 0.6 + 0.4);
		vec3 at = mid.xyz + p, s = normalize(space_sun.xyz - at);
		float back = dot(p, s);
		float shade = back < 0.0 ? smoothstep(more.x * 0.97, more.x * 1.04, length(p - s * back)) : 1.0;  // the planet's shadow across it
		bool lit_side = (dot(s, n.xyz) > 0.0) == (slant < 0.0);
		float light = (lit_side ? 0.85 : 0.40 * (1.0 - 0.5 * thick)) * (0.35 + 0.65 * sqrt(abs(dot(s, n.xyz)))) + 0.5 * pow(max(dot(d, s), 0.0), 12.0);
		vec3 tint = mix(vec3(0.62, 0.55, 0.47), vec3(0.80, 0.82, 0.86), sky_noise(vec3(x * 7.0, more.y, 21.0)));
		sum.rgb += sum.a * thick * tint * sunlight * (light * shade + 0.012);
		sum.a *= 1.0 - thick;
	}
	return sum;
}

vec2 sky_sphere(vec3 o, vec3 d, float r) {
	float b = dot(o, d), disc = b * b - dot(o, o) + r * r;
	return disc < 0.0 ? vec2(-1.0) : vec2(-b - sqrt(disc), -b + sqrt(disc));
}

// Auroras: curtains in an oval round each pole, by night, over what is `far` metres off.
vec3 space_aurora(vec3 o, vec3 d, vec3 sun, float far) {
	if (space_pole.w <= 0.0) {
		return vec3(0.0);
	}
	float R = space_misc.w, low = space_curtain.x, high = space_curtain.y, time = space_curtain.z;
	vec2 top = sky_sphere(o, d, R + high), under = sky_sphere(o, d, R + low);
	if (top.y <= 0.0) {
		return vec3(0.0);
	}
	float t0 = max(top.x, 0.0), t1 = min(top.y, far);
	if (length(o) < R + low) {
		t0 = max(t0, under.y);
	} else if (under.x > 0.0) {
		t1 = min(t1, under.x);
	}
	if (t1 <= t0) {
		return vec3(0.0);
	}
	vec3 side = normalize(cross(space_pole.xyz, abs(space_pole.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0))), ahead = cross(space_pole.xyz, side);
	const int N = 24;
	float dt = min(t1 - t0, (high - low) * 4.0) / float(N);
	float by = 0.25 + 0.5 * sky_hash(floor(d * 900.0));
	vec3 sum = vec3(0.0);
	for (int i = 0; i < N; i++) {
		vec3 p = o + d * (t0 + (float(i) + by) * dt);
		float l = length(p);
		vec3 u = p / l;
		float pole = dot(u, space_pole.xyz);
		float oval = exp(-pow((abs(pole) - 0.80) / 0.085, 2.0));
		float night = smoothstep(0.10, -0.12, dot(u, sun));
		if (oval * night < 0.01) {
			continue;
		}
		float h = (l - R - low) / (high - low);
		vec2 q = vec2(dot(u, side), dot(u, ahead)) * 9.0;
		float bend = sky_noise(vec3(q * 0.9, time * 0.05)) * 6.283;
		vec2 warp = vec2(cos(bend), sin(bend)) * 1.1;
		// Folds: where a slow field crosses its middle there is a curtain.
		float fold = sky_noise(vec3(q + warp, time * 0.035 + (pole > 0.0 ? 0.0 : 40.0)));
		float sheet = pow(max(1.0 - abs(fold - 0.5) * 11.0, 0.0), 2.0);
		if (sheet <= 0.0) {
			continue;
		}
		float rays = pow(sky_noise(vec3((q + warp * 0.4) * 16.0, time * 0.5)), 1.5) * 2.0 + 0.15;
		float fade = smoothstep(0.0, 0.07, h) * exp(-3.2 * h) * (1.0 - smoothstep(0.75, 1.0, h));
		vec3 tint = mix(vec3(0.10, 1.0, 0.45), vec3(0.62, 0.16, 0.75), smoothstep(0.16, 0.62, h)) + vec3(0.9, 0.12, 0.35) * smoothstep(0.10, 0.0, h) * 0.5;
		sum += tint * (oval * night * sheet * rays * fade);
	}
	return sum * (space_pole.w * 9.0 * dt / (high - low));
}

// Meteors: a bright head and the line it burns.
vec3 space_meteors(vec3 o, vec3 d) {
	vec3 sum = vec3(0.0);
	for (int k = 0; k < 4; k++) {
		vec4 head = space_meteor[k * 2], tail = space_meteor[k * 2 + 1];
		if (head.w <= 0.0) {
			continue;
		}
		vec3 a = head.xyz - o, line = tail.xyz - head.xyz;
		// The place on the line nearest to the ray.
		float dl = dot(d, line), ll = dot(line, line), da = dot(d, a), la = dot(line, a);
		float x = clamp((dl * da - la) / max(ll - dl * dl, 1e-3), 0.0, 1.0);
		vec3 p = a + line * x;
		float t = dot(p, d);
		if (t <= 0.0) {
			continue;
		}
		float off = length(p - d * t) / t / max(space_misc.z, 1e-5);  // pixels
		float wide = mix(2.4, 0.8, x);
		sum += (exp(-off * off / (wide * wide)) * (1.0 - x) * (1.0 - x) * vec3(0.75, 0.92, 1.0) + vec3(1.0, 0.85, 0.6) * exp(-off * off / 9.0) * smoothstep(0.03, 0.0, x) * 1.5) * head.w;
	}
	return sum;
}
