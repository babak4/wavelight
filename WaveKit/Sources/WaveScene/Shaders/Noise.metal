// Shared by the other shaders, and placed before them when they are compiled.
#include <metal_stdlib>
using namespace metal;

/// Width of the picture as a multiple of its height.
constant float aspect = 16.0 / 9.0;

/// A repeatable number, 0..<1, for a place. It repeats every 1024 so that it stays random late in a long
/// song, where the places grow too large for a float to hold their fractions.
static float hash(float2 p) {
    p -= 1024 * floor(p / 1024);
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

/// Smooth noise, 0...1, with features about one unit across.
static float noise(float2 p) {
    float2 cell = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(cell), hash(cell + float2(1, 0)), f.x),
               mix(hash(cell + float2(0, 1)), hash(cell + float2(1, 1)), f.x), f.y);
}

/// Five layers of noise, each finer and fainter than the last.
static float layeredNoise(float2 p) {
    float sum = 0, strength = 0.5;
    for (int layer = 0; layer < 5; layer++) {
        sum += strength * noise(p);
        p = p * 2.03 + float2(17.1, 9.2);
        strength *= 0.5;
    }
    return sum;
}
