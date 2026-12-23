"""Writes shaders/blue_noise.glslinc: a 64 x 64 tile of blue noise (void and cluster, Ulichney 1993), one byte a
texel, four to a uint. Neighbours differ as much as they can, every value equally often.
    python tools/blue_noise.py"""
import math
import os
import random

N = 64
SIGMA = 1.9
R = 9  # the Gaussian is under 2e-5 past it
KERNEL = [(dx, dy, math.exp(-(dx * dx + dy * dy) / (2 * SIGMA * SIGMA))) for dx in range(-R, R + 1) for dy in range(-R, R + 1)]


def spread(energy, i, sign):
    x, y = i % N, i // N
    for dx, dy, e in KERNEL:
        energy[(y + dy) % N * N + (x + dx) % N] += sign * e


def tightest(energy, on):
    return max((i for i in range(N * N) if on[i]), key=lambda i: energy[i])


def emptiest(energy, on):
    return min((i for i in range(N * N) if not on[i]), key=lambda i: energy[i])


def main():
    rng = random.Random(1)
    on = [False] * (N * N)
    energy = [0.0] * (N * N)
    for i in rng.sample(range(N * N), N * N // 10):
        on[i] = True
        spread(energy, i, 1)
    while True:  # even the first points out
        a = tightest(energy, on)
        on[a] = False
        spread(energy, a, -1)
        b = emptiest(energy, on)
        on[b] = True
        spread(energy, b, 1)
        if a == b:
            break
    rank = [0] * (N * N)
    first = sum(on)
    on2, energy2 = on[:], energy[:]
    for r in range(first - 1, -1, -1):
        a = tightest(energy2, on2)
        on2[a] = False
        spread(energy2, a, -1)
        rank[a] = r
    for r in range(first, N * N):
        b = emptiest(energy, on)
        on[b] = True
        spread(energy, b, 1)
        rank[b] = r
    byte = [r * 256 // (N * N) for r in rank]
    words = [byte[i] | byte[i + 1] << 8 | byte[i + 2] << 16 | byte[i + 3] << 24 for i in range(0, N * N, 4)]
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "shaders", "blue_noise.glslinc")
    with open(out, "w", newline="\n") as f:
        f.write("// A 64 x 64 tile of blue noise, made by tools/blue_noise.py: a byte a texel, four to a uint.\n")
        f.write("const uint BLUE_NOISE[%d] = uint[%d](\n" % (len(words), len(words)))
        for i in range(0, len(words), 8):
            f.write("\t" + ", ".join("0x%08Xu" % w for w in words[i:i + 8]) + ("," if i + 8 < len(words) else "") + "\n")
        f.write(");\n\n// 0 to 1, the middle of one of 256 steps.\nfloat blue_noise(ivec2 px) {\n")
        f.write("\tconst uint i = uint(px.x & 63) + 64u * uint(px.y & 63);\n")
        f.write("\treturn (float((BLUE_NOISE[i >> 2] >> (8u * (i & 3u))) & 255u) + 0.5) / 256.0;\n}\n")


main()
