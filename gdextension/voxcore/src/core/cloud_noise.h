// Engine-agnostic. NO Godot headers here.
//
// The noise the planet's clouds and ground fog are made of (shaders/clouds.glslinc): a cube of CLOUD_NOISE^3 texels that
// repeats in every direction, two bytes each. The first: gradient noise of three octaves (billows). The second: how near the
// next of some scattered points is, three octaves (round heaps).
#pragma once

#include <cstdint>
#include <vector>

namespace vox {

constexpr int CLOUD_NOISE = 64;

std::vector<uint8_t> cloud_noise_bytes();  // x first, then y, then z

} // namespace vox
