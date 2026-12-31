// Engine-agnostic. NO Godot headers here.
#include "core/cloud_noise.h"

#include <algorithm>
#include <cmath>

namespace vox {

namespace {

uint32_t hash(int x, int y, int z, uint32_t salt) {
	uint32_t h = uint32_t(x) * 0x85EBCA77u ^ uint32_t(y) * 0x165667B1u ^ uint32_t(z) * 0xC2B2AE3Du ^ salt * 0x27D4EB2Fu;
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	h *= 0x297A2D39u;
	return h ^ (h >> 15);
}

float unit(uint32_t h) { return float(h & 0xFFFFu) / 65535.0f; }

// The slope at lattice point (x, y, z) of a cube of `n` cells that repeats, times the way (dx, dy, dz) to it.
float slope(int x, int y, int z, int n, uint32_t salt, float dx, float dy, float dz) {
	const uint32_t h = hash(x % n, y % n, z % n, salt);
	const float up = unit(h) * 2.0f - 1.0f, a = unit(h >> 16) * 6.2831853f, r = std::sqrt(std::max(0.0f, 1.0f - up * up));
	return r * std::cos(a) * dx + up * dy + r * std::sin(a) * dz;
}

float smooth(float t) { return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f); }

float gradient(float x, float y, float z, int n, uint32_t salt) {
	const int ix = int(x), iy = int(y), iz = int(z);
	const float fx = x - float(ix), fy = y - float(iy), fz = z - float(iz);
	const float wx = smooth(fx), wy = smooth(fy), wz = smooth(fz);
	float e[2][2];
	for (int j = 0; j < 2; ++j) {
		for (int k = 0; k < 2; ++k) {
			const float a = slope(ix, iy + j, iz + k, n, salt, fx, fy - float(j), fz - float(k));
			const float b = slope(ix + 1, iy + j, iz + k, n, salt, fx - 1.0f, fy - float(j), fz - float(k));
			e[k][j] = a + (b - a) * wx;
		}
	}
	const float c = e[0][0] + (e[0][1] - e[0][0]) * wy, d = e[1][0] + (e[1][1] - e[1][0]) * wy;
	return c + (d - c) * wz;
}

// 1 at a point, 0 a cell or more from the next one; a point in each of n^3 cells.
float heaps(float x, float y, float z, int n, uint32_t salt) {
	const int ix = int(x), iy = int(y), iz = int(z);
	float best = 1.0f;
	for (int k = -1; k <= 1; ++k) {
		for (int j = -1; j <= 1; ++j) {
			for (int i = -1; i <= 1; ++i) {
				const int cx = ix + i, cy = iy + j, cz = iz + k;
				const uint32_t h = hash((cx + n) % n, (cy + n) % n, (cz + n) % n, salt), g = hash((cx + n) % n, (cy + n) % n, (cz + n) % n, salt + 77u);
				const float dx = float(cx) + unit(h) - x, dy = float(cy) + unit(h >> 16) - y, dz = float(cz) + unit(g) - z;
				best = std::min(best, dx * dx + dy * dy + dz * dz);
			}
		}
	}
	return 1.0f - std::sqrt(best);
}

} // namespace

std::vector<uint8_t> cloud_noise_bytes() {
	constexpr int N = CLOUD_NOISE;
	std::vector<uint8_t> out(size_t(N) * N * N * 2);
	size_t at = 0;
	for (int z = 0; z < N; ++z) {
		for (int y = 0; y < N; ++y) {
			for (int x = 0; x < N; ++x) {
				const float u = (float(x) + 0.5f) / N, v = (float(y) + 0.5f) / N, w = (float(z) + 0.5f) / N;
				float g = 0.0f, h = 0.0f, weight = 1.0f;
				for (int o = 0; o < 3; ++o) {
					const int n = 4 << o;
					g += weight * gradient(u * float(n), v * float(n), w * float(n), n, uint32_t(o));
					h += weight * heaps(u * float(n), v * float(n), w * float(n), n, uint32_t(o) + 20u);
					weight *= 0.5f;
				}
				out[at++] = uint8_t(std::clamp(0.5f + g * 0.62f, 0.0f, 1.0f) * 255.0f + 0.5f);
				out[at++] = uint8_t(std::clamp((h / 1.75f - 0.15f) * 1.45f, 0.0f, 1.0f) * 255.0f + 0.5f);
			}
		}
	}
	return out;
}

} // namespace vox
