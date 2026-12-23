// The "Night sea" picture, ported from the approved mockup.
//
// Places in the picture are 0...1 from left to right and 0...1 from the bottom up. Places on the water are
// those of Fluid.metal. Colours are what the screen is to show: they are mixed as in the mockup, without
// regard to how light adds up, and written as sRGB values.

constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);

/// How far up the picture the horizon is.
constant float horizon = 0.6;

struct Scene {
    /// Frequencies of the pad's pitches as multiples of the lowest.
    float3 padRatios;
    float2 lightningPlace;
    /// Seconds of song time.
    float time;
    float lightning;
    float padLevel;
    /// Of the sky and water, for the loudness of the song.
    float brightness;
    /// Of the whole picture.
    float fade;
    uint frame;
    uint rippleCount;
};

struct Ripple {
    float3 colour;
    /// On the water.
    float2 place;
    float radius;
};

struct Corner {
    float4 position [[position]];
    float2 place;
};

/// One triangle that covers the whole picture.
vertex Corner coverPicture(uint index [[vertex_id]]) {
    float2 place = float2(index == 1 ? 2 : 0, index == 2 ? 2 : 0);
    return { float4(place * 2 - 1, 0, 1), place };
}

// MARK: - Sky

/// Clouds, lit from behind by lightning. `lit` is how much of the lightning shows.
static float3 clouds(float2 p, float lit, constant Scene &scene) {
    float broad = layeredNoise(p * float2(2.2, 4.2) + float2(scene.time * 0.018, 0));
    float fine = layeredNoise(p * float2(4.5, 8) - float2(scene.time * 0.012, 3));
    float cover = smoothstep(0.32, 0.75, broad * 0.7 + fine * 0.35);
    float3 colour = mix(float3(0.014, 0.034, 0.135), float3(0.030, 0.062, 0.20), cover) * scene.brightness;

    float2 away = (p - scene.lightningPlace) * float2(1.1, 1.9);
    float glow = exp(-dot(away, away) * 5);
    // The edges of the clouds catch the most light.
    float edge = 1 - smoothstep(0.3, 0.75, abs(cover - 0.45) * 2);
    return colour + float3(0.34, 0.42, 0.95) * scene.lightning * glow * (0.12 + 0.55 * edge * (1 - cover * 0.5)) * lit;
}

// MARK: - Pad

/// The pad's waveform slowed down, about -1...1.
static float padWave(float x, float phase, constant Scene &scene) {
    x *= 2 * M_PI_F;
    float3 ratios = scene.padRatios;
    return (sin(x * ratios.x * 2 + phase) + 0.7 * sin(x * ratios.y * 2 - phase * 1.31)
            + 0.55 * sin(x * ratios.z * 2 + phase * 0.77) + 0.25 * sin(x * ratios.x * 6 - phase * 1.9)) / 2.5;
}

/// How high the pad's waves may rise across the picture: nothing at its edges.
static float padReach(float x) {
    return pow(max(0.0, sin(M_PI_F * saturate(x))), 0.6);
}

/// Four glowing lines that follow the pad's waveform.
static float3 padLines(float2 p, constant Scene &scene) {
    float3 colour = 0;
    float reach = padReach(p.x) * scene.padLevel;
    for (int line = 0; line < 4; line++) {
        float wave = padWave(p.x * (1 + line * 0.13) + line * 0.07, scene.time * (0.9 + line * 0.23) + line, scene);
        float away = abs(p.y - (horizon + 0.055 + wave * (0.075 - line * 0.012) * reach));
        float light = exp(-away * away * 220000) * 0.85 + exp(-away * 46) * 0.10;
        colour += mix(float3(0.25, 0.95, 0.95), float3(0.62, 0.38, 1), line / 3.0) * light * (1 - line * 0.2);
    }
    return colour * scene.padLevel;
}

// MARK: - Water

/// Rings that widen around whatever has just landed.
static float3 ripples(float2 place, constant Scene &scene, constant Ripple *list) {
    float3 colour = 0;
    for (uint index = 0; index < scene.rippleCount; index++) {
        float away = length((place - list[index].place) * float2(aspect, 1)) - list[index].radius;
        // Beyond this there is nothing to see.
        if (abs(away) > 0.06) { continue; }
        float fall = away * 48;
        colour += list[index].colour * max(sin(away * 260) * exp(-fall * fall), 0.0);
    }
    return colour;
}

/// Ink as it looks from above: its colour, already multiplied by how much light it gives, and in alpha how
/// much it covers what is beneath.
static float4 inkLight(float2 place, texture2d<float> ink) {
    float4 here = ink.sample(smooth, place);
    float most = max(here.r, max(here.g, here.b)) + 1e-4;
    float3 colour = here.rgb * (1 - exp(-most * 1.7)) * 1.08 / most;

    // Thick ink is lit from one side. The step is a cell and a half of the full field of ink, whatever the
    // size of the texture, which is a single texel when there is no ink. The size is `inkSize` in
    // FluidSimulation.swift.
    float2 step = 1.5 / float2(1536, 864);
    float across = ink.sample(smooth, place + float2(step.x, 0)).a - ink.sample(smooth, place - float2(step.x, 0)).a;
    float along = ink.sample(smooth, place + float2(0, step.y)).a - ink.sample(smooth, place - float2(0, step.y)).a;
    return float4(colour * clamp(1 + (along - across) * 2.2, 0.55, 1.7), 1 - exp(-here.a * 1.6));
}

// MARK: - Picture

static float3 skyPicture(float2 p, constant Scene &scene) {
    float3 colour = clouds(p, 1, scene);
    colour += float3(0.02, 0.05, 0.13) * exp(-(p.y - horizon) * 14) * scene.brightness;
    return colour + padLines(p, scene);
}

static float3 waterPicture(float2 p, constant Scene &scene, constant Ripple *rippleList, texture2d<float> ink) {
    // 0 at the horizon to 1 at the bottom of the picture.
    float nearness = (horizon - p.y) / horizon;
    // The perspective, which `place(of:)` in FluidSimulation.swift works out with the same numbers.
    float scale = 1 / (nearness + 0.45);
    float2 place = float2(0.5 + (p.x - 0.5) * scale / 2.222, (scale - 0.6897) / 1.5326);

    float swell = layeredNoise(place * float2(14, 26) + scene.time * float2(0.25, -0.5)) - 0.5;
    // What the water reflects here.
    float2 reflected = float2(p.x + swell * 0.035 * (0.3 + nearness),
                              2 * horizon - p.y + swell * 0.07 * (0.2 + nearness));

    float3 colour = clouds(reflected, 0.7, scene) * 0.85 * (1 - 0.3 * nearness);
    colour += float3(0.04, 0.09, 0.22) * max(0.0, swell) * 0.8 * (1 - 0.4 * nearness) * scene.brightness;
    colour += padLines(reflected, scene) * 0.5 * (1 - nearness);
    colour += ripples(place, scene, rippleList);

    // Ink is lost in the haze at the horizon.
    float clearness = smoothstep(0.0, 0.16, nearness);
    float4 light = inkLight(place, ink);
    return colour * (1 - light.a * 0.6 * clearness) + light.rgb * clearness;
}

/// Noise, 0..<1, that is different for every pixel and frame.
static float grain(uint2 pixel, uint frame) {
    // PCG's mixing of bits, once for each number.
    uint value = 0;
    for (uint part : { frame, pixel.y, pixel.x }) {
        value = (value + part) * 747796405u + 2891336453u;
        value = ((value >> ((value >> 28) + 4)) ^ value) * 277803737u;
        value = (value >> 22) ^ value;
    }
    return (value >> 8) * 0x1p-24;
}

fragment float4 drawPicture(Corner in [[stage_in]],
                            constant Scene &scene [[buffer(0)]],
                            constant Ripple *rippleList [[buffer(1)]],
                            texture2d<float> ink [[texture(0)]]) {
    float2 p = in.place;
    float3 colour = p.y > horizon ? skyPicture(p, scene) : waterPicture(p, scene, rippleList, ink);

    float2 fromMiddle = p - 0.5;
    colour *= 1 - dot(fromMiddle, fromMiddle) * 0.55;
    // Without grain, compressing a video would leave bands in the dark blues.
    colour += (grain(uint2(in.position.xy), scene.frame) - 0.5) / 200;
    return float4(pow(max(colour, 0.0), 0.88) * scene.fade, 1);
}
