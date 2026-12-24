// The "Night sea" picture, ported from the approved mockup.
//
// Places in the picture are 0...1 from left to right and 0...1 from the bottom up. Places on the water are
// those of Fluid.metal. Colours are what the screen is to show: they are mixed as in the mockup, without
// regard to how light adds up, and written as sRGB values.

constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
/// The same, blending between mip levels too.
constexpr sampler mipped(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

/// How far up the picture the horizon is.
constant float horizon = 0.6;

/// The points in each line of sound on the horizon: `Waveform.windowCount`.
constant int wavePoints = 240;

struct Scene {
    float2 lightningPlace;
    /// Seconds of song time.
    float time;
    float lightning;
    /// Of the whole song at this moment, 0...1.
    float loudness;
    /// Of the sky and water, for the loudness of the song.
    float brightness;
    /// Of the whole picture.
    float fade;
    uint frame;
    uint rippleCount;
    /// The lines of sound on the horizon.
    uint waveCount;
    /// How far the title is across the picture, 0...1, or below 0 when it is hidden.
    float titleProgress;
    /// In pixels.
    float pictureWidth;
};

/// How one line of sound on the horizon shows. Its points are in another buffer.
struct WaveLine {
    /// 0 for the current sound, up to 1 at the horizon.
    float age;
    /// 0...1, before any fading with age.
    float strength;
};

/// The lines of sound on the horizon: how each shows, and the points of each in turn, -1...1.
struct Waves {
    constant WaveLine *lines;
    constant float *points;
};

/// One line of the credits.
struct CreditLine {
    /// The height of its middle.
    float centre;
    /// Of its box, as a share of the picture's.
    float width;
    /// How strongly it shows, 0...1: 0 when there is nothing to show.
    float level;
};

/// How the artist name and the address beneath it are laid out in the sky, about the place where they show.
struct ArtistLayout {
    /// How far the shafts of light go from their source, each way.
    float2 shaftReach;
    /// Of each one's box: the height of its middle above the place, and its width.
    float2 name, address;
    /// The width of the ink of each: 0 for one with nothing to show.
    float nameInk, addressInk;
    /// The font size of the address, as a share of the picture's height.
    float addressHeight;
};

/// The artist name and address as they return in the sky.
struct ArtistShowing {
    ArtistLayout layout;
    float2 place;
    /// How much of the lettering shows, 0...1.
    float level;
    /// Brightness of the light behind it.
    float light;
    /// How much of both the water reflects, 0...1.
    float reflection;
};

/// The artist name in the sky, with its lettering and the shafts of light from behind it.
struct ArtistName {
    constant ArtistShowing &showing;
    texture2d<float> name, address, shafts;
};

/// The song name as it returns under the water.
struct SongShowing {
    /// The middle of it in the picture.
    float2 place;
    /// Of its box there, as a share of the picture's.
    float width;
    /// How far the swell bends it, 0...1: less for small letters.
    float bend;
    /// How strongly it shows, 0...1.
    float level;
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

struct Clouds {
    float3 colour;
    /// How thick they are, 0...1.
    float cover;
    /// How near their edges are, 0...1. The edges catch the most light.
    float edge;
};

/// Clouds, lit from behind by lightning. `lit` is how much of the lightning shows.
static Clouds clouds(float2 p, float lit, constant Scene &scene) {
    float broad = layeredNoise(p * float2(2.2, 4.2) + float2(scene.time * 0.018, 0));
    float fine = layeredNoise(p * float2(4.5, 8) - float2(scene.time * 0.012, 3));
    float cover = smoothstep(0.32, 0.75, broad * 0.7 + fine * 0.35);
    float3 colour = mix(float3(0.014, 0.034, 0.135), float3(0.030, 0.062, 0.20), cover) * scene.brightness;

    float2 away = (p - scene.lightningPlace) * float2(1.1, 1.9);
    float glow = exp(-dot(away, away) * 5);
    float edge = 1 - smoothstep(0.3, 0.75, abs(cover - 0.45) * 2);
    colour += float3(0.34, 0.42, 0.95) * scene.lightning * glow * (0.12 + 0.55 * edge * (1 - cover * 0.5)) * lit;
    return { colour, cover, edge };
}

// MARK: - Waves

/// How high the waves may rise across the picture: nothing at its edges.
static float waveReach(float x) {
    return pow(max(0.0, sin(M_PI_F * saturate(x))), 0.6);
}

/// Glowing lines that follow the song's sound: this frame's, and earlier ones that the wind is taking away into
/// the horizon.
static float3 waveLines(float2 p, constant Scene &scene, Waves waves) {
    float3 colour = 0;
    for (uint line = 0; line < scene.waveCount; line++) {
        float age = waves.lines[line].age;
        // Each sinks towards the horizon as it goes, and grows less high.
        float middle = horizon + 0.10 * pow(1 - age, 1.5);
        // An earlier one is held well below and well inside the front one from the first, so that they do not
        // tangle. The height eases down, so that it does not jump as it is let go.
        float rise = 0.09 * (1 - 0.85 * age) * (1 - 0.55 * smoothstep(0.0, 0.2, age));
        float shows = (age == 0 ? 1 : 0.42 * pow(1 - age, 1.5)) * waves.lines[line].strength;
        // Beyond where its glow adds less than 1/2000 of full light there is nothing to see, and the fainter it
        // is the sooner that comes. Skipping the rest saves much time, above all on noise.
        float spread = log(max(200 * shows * (1 - age), 4.0)) / 46;
        if (abs(p.y - middle) > rise + spread) { continue; }

        // It narrows too, and drifts left with the clouds. `u` is the place along it, 0...1.
        float width = 1 - 0.3 * age;
        float u = (p.x - (0.5 - 0.18 * age)) / width + 0.5;
        if (age > 0) {
            // The ruffle cannot bring back what is this far off, and noise takes long to work out.
            if (u < -0.02 || u > 1.02) { continue; }
            u += 0.03 * age * (layeredNoise(float2(p.x * 6 + scene.time * 0.8, age * 3)) - 0.5);
            if (u < 0 || u > 1) { continue; }
        }
        // The front wave's ends carry on, for the water's swell to reflect.
        u = saturate(u);

        // The points are spread along it, with a Catmull-Rom curve through them: what each of the four around
        // here counts for, and how fast that changes from one point to the next.
        float along = u * (wavePoints - 1);
        int point = min(int(along), wavePoints - 2);
        float t = along - point, t2 = t * t, t3 = t2 * t;
        float4 weights = float4(-t3 + 2 * t2 - t, 3 * t3 - 5 * t2 + 2, -3 * t3 + 4 * t2 + t, t3 - t2) / 2;
        float4 slopes = float4(-3 * t2 + 4 * t - 1, 9 * t2 - 10 * t, -9 * t2 + 8 * t + 1, 3 * t2 - 2 * t) / 2;
        int4 around = clamp(point + int4(-1, 0, 1, 2), 0, wavePoints - 1);
        constant float *window = waves.points + line * wavePoints;
        float4 near = float4(window[around.x], window[around.y], window[around.z], window[around.w]);

        float reach = waveReach(u);
        float reachSlope = 0.6 * M_PI_F * cos(M_PI_F * u) * reach / max(sin(M_PI_F * u), 0.001);
        float value = dot(weights, near);
        float height = middle + value * rise * reach;
        // Measured square to the line, so that it is as thick where it is steep as where it is flat. A narrow
        // wave is the steeper for it.
        float slope = rise * (dot(slopes, near) * (wavePoints - 1) * reach + value * reachSlope) / (width * aspect);
        float away = abs(p.y - height) / sqrt(1 + slope * slope);
        // The line softens with age, and loses its glow. The glow goes by the height alone: measured square to
        // a steep part, it would reach in long streaks.
        float light = exp(-away * away * 220000 / (1 + 6 * age)) * 0.85
            + exp(-abs(p.y - height) * 46) * 0.10 * (1 - age);

        // An earlier wave's ends fade away. The front one runs to the edges of the picture.
        float ends = age == 0 ? 1 : smoothstep(0.0, 0.08, min(u, 1 - u));
        colour += mix(float3(0.25, 0.95, 0.95), float3(0.62, 0.38, 1), age) * light * shows * ends;
    }
    return colour * (0.35 + 0.65 * scene.loudness);
}

// MARK: - Lettering

/// The height of a line of text's box as a share of the picture's, for a box as wide as the picture. The box is
/// 8 times as wide as it is high, as `textTexture` in TextTexture.swift makes it.
constant float textHeight = aspect / 8;

constant float3 titleColour = float3(0.74, 0.86, 1);
/// Of all other lettering.
constant float3 textColour = float3(0.62, 0.74, 1);

/// How much of `p` a line of text covers, from a mip level of its texture, for a box `width` of the picture wide
/// centred on `centre`.
static float textCover(texture2d<float> text, float2 p, float2 centre, float width, float lod) {
    float2 q = (p - centre) / float2(width, width * textHeight) + 0.5;
    if (any(q < 0) || any(q > 1)) { return 0; }
    return text.sample(mipped, float2(q.x, 1 - q.y), level(lod)).r;
}

/// The mip level to draw text from: the one with about a texel a pixel, leaning to the sharper side.
static float sharpLevel(texture2d<float> text, float width, constant Scene &scene) {
    return max(log2(text.get_width() / (width * scene.pictureWidth)) - 0.5, 0.0);
}

/// The song title, gliding above the waves from right to left, a little higher when the song is loud, and
/// glowing.
static float3 title(float2 p, constant Scene &scene, texture2d<float> text) {
    if (scene.titleProgress < 0) { return 0; }
    const float width = 0.62;
    // From just off the right edge to just off the left.
    float2 centre = float2(mix(1 + width / 2, -width / 2, scene.titleProgress),
                           horizon + 0.215 + 0.03 * scene.loudness);
    // The glow is a mip level 128 texels wide.
    float light = textCover(text, p, centre, width, sharpLevel(text, width, scene)) * 0.85
        + textCover(text, p, centre, width, log2(text.get_width() / 128.0)) * 0.4;
    return titleColour * light * (0.8 + scene.lightning * 0.5);
}

// MARK: - Artist name

/// How far above the artist name's place its light comes from, as in NameLayout.swift.
constant float2 shaftSource = float2(0, 0.01);

/// How much of a place, measured from the artist name's, the name and address cover.
static float artistCover(float2 away, constant ArtistLayout &layout, texture2d<float> name, texture2d<float> address,
                         float nameLevel, float addressLevel) {
    return max(textCover(name, away, float2(0, layout.name.x), layout.name.y, nameLevel),
               textCover(address, away, float2(0, layout.address.x), layout.address.y, addressLevel));
}

/// The shafts of light that stream out from behind the lettering, for `LightShafts`: each place has the light of
/// what lies between it and their source.
fragment float4 drawShafts(Corner in [[stage_in]],
                           constant ArtistLayout &layout [[buffer(0)]],
                           texture2d<float> name [[texture(0)]],
                           texture2d<float> address [[texture(1)]]) {
    float2 fromSource = (in.place * 2 - 1) * layout.shaftReach;
    float sum = 0, most = 0;
    // Enough steps that thin letters far from the source do not come out as rows of dots.
    const int steps = 256;
    for (int i = 0; i < steps; i++) {
        float k = (i + 0.5) / steps;
        float2 away = shaftSource + fromSource * mix(1.0, 0.45, k);
        sum += (1 - k) * artistCover(away, layout, name, address, 2, 2);
        most += 1 - k;
    }
    return sum / most;
}

/// Clouds with the artist name before them, a silhouette against the light from behind it. `lit` is how
/// much of the lightning and of the name's light shows, and `shows` how much of the name with its light there is.
static float3 cloudsAndArtist(float2 p, float lit, float shows, constant Scene &scene, ArtistName artist) {
    Clouds behind = clouds(p, lit, scene);
    float3 colour = behind.colour;
    float light = artist.showing.light * shows * lit, letters = artist.showing.level * shows;
    if (light <= 0 && letters <= 0) { return colour; }

    constant ArtistLayout &layout = artist.showing.layout;
    float2 fromPlace = p - artist.showing.place;
    float halfInk = max(layout.nameInk, layout.addressInk) / 2;
    float2 away = fromPlace * float2(2.3 * min(1.0, 0.19 / halfInk), 5.5);
    float glow = exp(-dot(away, away) * 1.5) * (0.42 + 0.38 * behind.edge + 0.3 * (1 - behind.cover));
    colour += float3(0.36, 0.46, 1) * glow * light * 0.47;

    // Noise takes long to work out, so it is left out where no shaft reaches.
    float2 q = (fromPlace - shaftSource) / layout.shaftReach * 0.5 + 0.5;
    if (any(q < 0) || any(q > 1)) { return colour; }
    float shafts = artist.shafts.sample(smooth, float2(q.x, 1 - q.y)).r;
    if (shafts > 0) {
        float shimmer = 0.75 + 0.5 * layeredNoise(p * float2(9, 5) + scene.time * 0.15);
        colour += float3(0.5, 0.66, 1) * shafts * light * 1.28 * shimmer;
    }
    float cover = artistCover(fromPlace, layout, artist.name, artist.address,
                              sharpLevel(artist.name, layout.name.y, scene),
                              sharpLevel(artist.address, layout.address.y, scene));
    return mix(colour, float3(0.008, 0.016, 0.06), cover * letters * 0.96);
}

/// How much of the waves' light shows: less where they pass in front of the address, so that it can be read.
static float wavesBeforeAddress(float2 p, constant ArtistShowing &showing) {
    if (showing.level <= 0 || showing.layout.addressInk <= 0) { return 1; }
    float2 middle = showing.place + float2(0, showing.layout.address.x);
    float2 halfInk = float2(showing.layout.addressInk, showing.layout.addressHeight) / 2;
    float away = length(max(abs(p - middle) - halfInk, 0.0));
    return 1 - 0.67 * showing.level * (1 - smoothstep(0.0, 0.03, away));
}

// MARK: - Credits

/// How much of `p` one line of the credits lights, in the middle of the picture from side to side.
static float creditCover(float2 p, constant CreditLine &line, constant Scene &scene, texture2d<float> text) {
    if (line.level <= 0) { return 0; }
    return textCover(text, p, float2(0.5, line.centre), line.width, sharpLevel(text, line.width, scene)) * line.level;
}

/// How much of a place in a line of text's box, 0...1 from left to right and from the bottom up, the text covers, from
/// a whole mip level, but smooth where that shows the texels of so coarse a level as squares: a cubic B-spline through
/// them, taken from 4 linear samples.
static float softText(texture2d<float> text, float2 q, uint mip) {
    float2 size = float2(text.get_width(mip), text.get_height(mip));
    float2 at = float2(q.x, 1 - q.y) * size - 0.5;
    float2 first = floor(at), t = at - first, t2 = t * t, t3 = t2 * t;
    // What the four texels around count for, along each side. Each pair is had from one sample between them.
    float2 before = (1 - 3 * t + 3 * t2 - t3) / 6, here = (4 - 6 * t2 + 3 * t3) / 6, after = t3 / 6;
    float2 low = before + here, high = 1 - low;
    float2 a = (first - 0.5 + here / low) / size, b = (first + 1.5 + after / high) / size;
    return text.sample(mipped, a, level(mip)).r * low.x * low.y
        + text.sample(mipped, float2(b.x, a.y), level(mip)).r * high.x * low.y
        + text.sample(mipped, float2(a.x, b.y), level(mip)).r * low.x * high.y
        + text.sample(mipped, b, level(mip)).r * high.x * high.y;
}

/// As `textCover`, but smooth as `softText` is.
static float softCover(texture2d<float> text, float2 p, float2 centre, float width, uint mip) {
    float2 q = (p - centre) / float2(width, width * textHeight) + 0.5;
    if (any(q < 0) || any(q > 1)) { return 0; }
    return softText(text, q, mip);
}

/// What the song is and where to hear it, as the picture ends: its title, glowing, artist name, album and address.
static float3 credits(float2 p, constant Scene &scene, constant CreditLine *lines, texture2d<float> titleText,
                      texture2d<float> artistText, texture2d<float> albumText, texture2d<float> linkText) {
    float title = creditCover(p, lines[0], scene, titleText) * 0.95;
    float glow = 0;
    if (lines[0].level > 0) {
        // The mip level with about 512 texels to the picture's width, whatever that of the box, and the next, so
        // that the light falls away gently.
        uint fine = uint(max(round(log2(titleText.get_width() / (512 * lines[0].width))), 0.0));
        float2 centre = float2(0.5, lines[0].centre);
        glow = (softCover(titleText, p, centre, lines[0].width, fine)
            + softCover(titleText, p, centre, lines[0].width, fine + 1)) * 0.25 * lines[0].level;
    }
    float rest = creditCover(p, lines[1], scene, artistText) * 0.8
        + creditCover(p, lines[2], scene, albumText) * 0.65
        + creditCover(p, lines[3], scene, linkText) * 0.8;
    return titleColour * title + float3(0.4, 0.6, 1) * glow + textColour * rest;
}

// MARK: - Water

/// How far away the water at a height in the picture is, which is how small things there look. This and `waterPlace`
/// are the perspective, which `place(of:)` in FluidSimulation.swift works out with the same numbers.
static float waterScale(float height) {
    return 1 / ((horizon - height) / horizon + 0.45);
}

/// The place on the water that shows at `p` in the picture.
static float2 waterPlace(float2 p) {
    float scale = waterScale(p.y);
    return float2(0.5 + (p.x - 0.5) * scale / 2.222, (scale - 0.6897) / 1.5326);
}

/// The song name, pale and lying flat beneath the water at `place`, which shows at `p`: its light, and in alpha how
/// much its letters cover.
static float4 songName(float2 p, float2 place, float swell, constant Scene &scene, constant SongShowing &song,
                       texture2d<float> text) {
    if (song.level <= 0) { return 0; }
    // Its box on the water. In the middle it looks as wide as asked for, and 1.04 times as high as if it stood upright.
    float scale = waterScale(song.place.y);
    float2 size = float2(song.width * scale / 2.222,
                         1.04 * song.width * textHeight * scale * scale / (horizon * 1.5326));
    float2 bent = p + swell * float2(0.016, 0.030) * song.bend;
    float2 q = (waterPlace(bent) - waterPlace(song.place)) / size + 0.5;
    if (any(q < 0) || any(q > 1)) { return 0; }

    float letters = text.sample(mipped, float2(q.x, 1 - q.y), level(sharpLevel(text, song.width, scene))).r;
    // The mip level with about 256 texels to the picture's width.
    float softLetters = softText(text, q, uint(max(round(log2(text.get_width() / (256 * song.width))), 0.0)));
    // Noise takes long to work out, so it is left out where there is nothing to light.
    if (letters <= 0 && softLetters <= 0) { return 0; }
    float dapple = 0.72 + 0.6 * layeredNoise(place * float2(16, 22) - scene.time * float2(0.3, 0.2));
    float3 light = float3(0.60, 0.76, 1) * (letters * 0.62 * dapple + softLetters * 0.16);
    return float4(light, letters) * song.level;
}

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

static float3 skyPicture(float2 p, constant Scene &scene, Waves waves, texture2d<float> titleText, ArtistName artist) {
    float3 colour = cloudsAndArtist(p, 1, 1, scene, artist);
    colour += float3(0.02, 0.05, 0.13) * exp(-(p.y - horizon) * 14) * scene.brightness;
    return colour + waveLines(p, scene, waves) * wavesBeforeAddress(p, artist.showing) + title(p, scene, titleText);
}

static float3 waterPicture(float2 p, constant Scene &scene, constant Ripple *rippleList, Waves waves,
                           texture2d<float> ink, texture2d<float> titleText, ArtistName artist,
                           constant SongShowing &song) {
    // 0 at the horizon to 1 at the bottom of the picture.
    float nearness = (horizon - p.y) / horizon;
    float2 place = waterPlace(p);

    float swell = layeredNoise(place * float2(14, 26) + scene.time * float2(0.25, -0.5)) - 0.5;
    // What the water reflects here.
    float2 reflected = float2(p.x + swell * 0.035 * (0.3 + nearness),
                              2 * horizon - p.y + swell * 0.07 * (0.2 + nearness));

    // With the 0.85, the 0.7 has the water reflect the name's light at 0.6 of its brightness, as in the approved
    // mockup.
    float3 colour = cloudsAndArtist(reflected, 0.7, artist.showing.reflection, scene, artist)
        * 0.85 * (1 - 0.3 * nearness);
    colour += float3(0.04, 0.09, 0.22) * max(0.0, swell) * 0.8 * (1 - 0.4 * nearness) * scene.brightness;
    colour += waveLines(reflected, scene, waves) * 0.5 * (1 - nearness);
    colour += title(reflected, scene, titleText) * 0.4 * (1 - nearness);
    float4 name = songName(p, place, swell, scene, song, titleText);
    colour += name.rgb;
    colour += ripples(place, scene, rippleList);

    // Ink is lost in the haze at the horizon.
    float clearness = smoothstep(0.0, 0.16, nearness);
    float4 light = inkLight(place, ink);
    // It is thinner over the song name, so that the letters show through.
    return colour * (1 - light.a * 0.6 * clearness) + light.rgb * clearness * (1 - 0.35 * name.a);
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
                            constant WaveLine *waveList [[buffer(2)]],
                            constant float *wavePointList [[buffer(3)]],
                            constant CreditLine *creditList [[buffer(4)]],
                            constant ArtistShowing &artistShowing [[buffer(5)]],
                            constant SongShowing &song [[buffer(6)]],
                            texture2d<float> ink [[texture(0)]],
                            texture2d<float> titleText [[texture(1)]],
                            texture2d<float> artistText [[texture(2)]],
                            texture2d<float> albumText [[texture(3)]],
                            texture2d<float> linkText [[texture(4)]],
                            texture2d<float> shafts [[texture(5)]]) {
    float2 p = in.place;
    Waves waves = { waveList, wavePointList };
    ArtistName artist = { artistShowing, artistText, linkText, shafts };
    float3 colour = p.y > horizon ? skyPicture(p, scene, waves, titleText, artist)
                                  : waterPicture(p, scene, rippleList, waves, ink, titleText, artist, song);

    float2 fromMiddle = p - 0.5;
    colour *= 1 - dot(fromMiddle, fromMiddle) * 0.55;
    // Without grain, compressing a video would leave bands in the dark blues.
    colour += (grain(uint2(in.position.xy), scene.frame) - 0.5) / 200;
    // The picture fades, and the credits do not fade with it. The curve below is undone for the fade, so that it
    // darkens the finished picture evenly.
    colour = max(colour, 0.0) * pow(scene.fade, 1 / 0.88);
    colour += credits(p, scene, creditList, titleText, artistText, albumText, linkText);
    return float4(pow(colour, 0.88), 1);
}
