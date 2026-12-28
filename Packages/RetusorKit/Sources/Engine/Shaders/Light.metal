#include "MaskedTone.h"

// Light on the film: from the picture's color to what each of the three layers gets, and its spread in the emulsion. Up to
// where the spread is added up, layers are multiplied by alpha: what's clear has no light to give, and isn't black either.

struct Coarse {
    int2 origin;
    int size;
    int unused;
    int2 last;
};

struct LightUniforms {
    Coarse wide;
    Coarse halo;
    int2 origin;
    int2 offset;
    int2 cutOffset;
    uint undoesCurve;
    int radius;
    float3 wideShare;
    float3 returned;
    float recovery;
    float most;
    float shownGain;
    uint hasGain;
    int taps;
    float filmLift;
};

constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);

/// A pixel's place in a coarse copy, for the sampler.
static float2 placed(int2 position, Coarse coarse, texture2d<float> copy) {
    return ((float2(position) + 0.5) / coarse.size - float2(coarse.origin)) / float2(copy.get_width(), copy.get_height());
}

constant int tableSide = 33;
constant float3x3 xyzFromRGB = float3x3(float3(0.6369580, 0.2627002, 0), float3(0.1446169, 0.6779981, 0.0280727), float3(0.1688810, 0.0593017, 1.0609851));

/// What was in front of the camera, as far as the picture tells. 256 values for tones whose square roots are evenly spaced.
static float3 sceneLight(float3 color, constant float *table) {
    float3 place = sqrt(saturate(color)) * 255;
    int3 low = min(int3(place), 254);
    float3 from = float3(table[low.x], table[low.y], table[low.z]), to = float3(table[low.x + 1], table[low.y + 1], table[low.z + 1]);
    return mix(from, to, place - float3(low)) * max(color, 1.0);
}

/// The table holds each layer's exposure by chromaticity. A color is between three of its points.
static float3 exposure(float3 color, constant LightUniforms &u, constant float4 *table, constant float *undone) {
    color = clamp(color, 0.0, 65504.0);
    if (u.undoesCurve) { color = sceneLight(color, undone); }
    color *= u.filmLift;
    float3 xyz = xyzFromRGB * color;
    float sum = xyz.x + xyz.y + xyz.z;
    if (sum <= 1e-9) { return 0; }
    float2 place = xyz.xy / sum * (tableSide - 1);
    int2 low = clamp(int2(place), 0, tableSide - 2);
    float2 part = place - float2(low);
    float3 right = table[(low.x + 1) * tableSide + low.y].rgb, up = table[low.x * tableSide + low.y + 1].rgb;
    float3 layers = part.x + part.y <= 1 ? right * part.x + up * part.y + table[low.x * tableSide + low.y].rgb * (1 - part.x - part.y)
                                         : right * (1 - part.y) + up * (1 - part.x) + table[(low.x + 1) * tableSide + low.y + 1].rgb * (part.x + part.y - 1);
    return min(layers * sum, 65504.0);
}

/// How much more light there was than the camera had room for, or the picture shows. A gain map knows how bright a light was, so
/// what's guessed for lights without one only counts where it's more.
static float lift(uint2 position, texture2d<float, access::read> cut, texture2d<float, access::read> around, texture2d<float, access::read> bright, constant LightUniforms &u, float shownGain, constant float *undone) {
    uint2 there = uint2(int2(position) + u.cutOffset);
    float3 camera = cut.read(there).rgb;
    float2 lamps = bright.read(there).rg;
    // The clipped share of a pixel was as bright as the camera could tell, and the rest of it stays as it was. On a film the two
    // are apart in the light there was, which a mix of them on the picture's curve doesn't give.
    float here = max(max3(camera.r, camera.g, camera.b), 1e-4), rest = max(0.0, here - lamps.x * u.most) / max(1 - lamps.x, 1e-4);
    float3 light = float3(u.most, rest, here);
    if (u.undoesCurve) { light = max(sceneLight(light, undone), 1e-6); }
    float guessed = lamps.x > 0 ? max(1.0, mix(light.y, light.x * exp2(u.recovery), lamps.x) / light.z) : 1;
    return u.hasGain ? max(guessed, exp2(lamps.y)) * exp2(-shownGain * around.read(there).g) : guessed;
}

kernel void light_expose(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant LightUniforms &u [[buffer(0)]], constant float4 *table [[buffer(1)]], constant float *undone [[buffer(2)]],
                         uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    target.write(float4(exposure(pixel.rgb, u, table, undone) * pixel.a, pixel.a), position);
}

kernel void light_expose_lifted(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                                texture2d<float, access::write> lifted [[texture(2)]], texture2d<float, access::read> cut [[texture(3)]],
                                texture2d<float, access::read> around [[texture(4)]], texture2d<float, access::read> bright [[texture(5)]],
                                constant LightUniforms &u [[buffer(0)]], constant float4 *table [[buffer(1)]], constant float *undone [[buffer(2)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 layers = exposure(pixel.rgb, u, table, undone) * pixel.a;
    target.write(float4(layers, pixel.a), position);
    lifted.write(float4(min(layers * lift(position, cut, around, bright, u, u.shownGain, undone), 65504.0), 1), position);
}

/// The same without a film, whose layers are the picture's own colors.
kernel void light_lift(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> lifted [[texture(1)]],
                       texture2d<float, access::read> cut [[texture(2)]], texture2d<float, access::read> around [[texture(3)]],
                       texture2d<float, access::read> bright [[texture(4)]], texture2d_array<float, access::read> weights [[texture(5)]],
                       constant LightUniforms &u [[buffer(0)]], constant Masked &m [[buffer(1)]], constant float4x4 *changes [[buffer(2)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float shownGain = u.shownGain;
    float4x4 sliders;
    if (masked(int2(position), m, weights, changes, sliders)) {
        ToneUniforms t = {};
        takeLight(t, sliders, m);
        shownGain = t.gainWeight;
    }
    lifted.write(float4(min(pixel.rgb * pixel.a * lift(position, cut, around, bright, u, shownGain, nullptr), 65504.0), 1), position);
}

/// The pixels one of a coarse copy covers, of those that are there.
static int4 covered(uint2 position, Coarse coarse, int2 origin, int2 size) {
    int2 from = (int2(position) + coarse.origin) * coarse.size - origin;
    return int4(max(from, 0), min(from + coarse.size, size));
}

kernel void light_shrink(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant LightUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int4 part = covered(position, u.wide, u.origin, int2(source.get_width(), source.get_height()));
    float4 sum = 0;
    for (int y = part.y; y < part.w; y++) {
        for (int x = part.x; x < part.z; x++) { sum += source.read(uint2(x, y)); }
    }
    target.write(sum / max(1, (part.z - part.x) * (part.w - part.y)), position);
}

/// For the halo each pixel is shared between the coarse ones around it by how near they are, so a lamp's halo is centered on
/// the lamp and not on the coarse pixel it's in. Four pixels are read at once.
kernel void light_shrink_halo(texture2d<float> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                              constant LightUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    float2 size = float2(source.get_width(), source.get_height()), middle = (float2(int2(position) + u.halo.origin) + 0.5) * u.halo.size - float2(u.origin);
    int reach = u.halo.size;
    if (reach == 1) {
        target.write(source.read(uint2(clamp(middle, 0.0, size - 1))), position);
        return;
    }
    // Pairs of pixels on both sides of the middle, each pair read between its two by their shares.
    float4 sum = 0;
    float2 start = floor(middle - reach) + 0.5;
    for (int y = 0; y < 2 * reach; y += 2) {
        for (int x = 0; x < 2 * reach; x += 2) {
            float2 first = start + float2(x, y), near = max(1 - abs(first - middle) / reach, 0.0), far = max(1 - abs(first + 1 - middle) / reach, 0.0);
            float2 both = near + far;
            if (both.x <= 0 || both.y <= 0) { continue; }
            float2 place = first + far / both;
            if (any(place < 0) || any(place > size)) { continue; }
            sum += float4(source.sample(smooth, place / size).rgb, 1) * both.x * both.y;
        }
    }
    target.write(float4(sum.rgb / max(sum.a, 1e-6), 1), position);
}

/// What comes back to each place from everywhere around it.
kernel void light_halo(texture2d<float> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                       constant LightUniforms &u [[buffer(0)]], constant float3 *kernel_ [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    float2 pixel = 1 / float2(source.get_width(), source.get_height()), middle = (float2(position) + 0.5) * pixel;
    float3 sum = 0;
    for (int tap = 0; tap < u.taps; tap++) { sum += source.sample(smooth, middle + kernel_[tap].xy * pixel).rgb * kernel_[tap].z; }
    target.write(float4(sum, 1), position);
}

/// Adds the light that came back. An evenly lit film stays as it was: its speed was measured with that light in it.
static float3 lit(float3 layers, float3 glow, constant LightUniforms &u) { return (layers + glow * u.returned) / (1 + u.returned); }

/// Halation on an emulsion as sharp as the picture.
kernel void light_add(texture2d<float, access::read> source [[texture(0)]], texture2d<float> glow [[texture(1)]], texture2d<float, access::write> target [[texture(2)]],
                      constant LightUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int2 place = int2(position) + u.offset;
    float4 pixel = source.read(uint2(place));
    target.write(float4(lit(pixel.rgb, glow.sample(smooth, placed(place + u.origin, u.halo, glow)).rgb, u), pixel.a), position);
}

/// One bell for each layer, one way.
kernel void light_blur(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                       constant int2 &blur [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = blur.y ? int2(0, 1) : int2(1, 0), place = int2(position);
    // Alpha goes with the middle layer.
    float4 sum = source.read(position) * weights[0].rgbg;
    for (int tap = 1; tap <= blur.x; tap++) {
        sum += (source.read(uint2(clamp(place - step * tap, 0, last))) + source.read(uint2(clamp(place + step * tap, 0, last)))) * weights[tap].rgbg;
    }
    target.write(sum, position);
}

/// The two narrow bells at once.
kernel void light_across(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> one [[texture(1)]],
                         texture2d<float, access::write> two [[texture(2)]], constant LightUniforms &u [[buffer(0)]],
                         constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int last = source.get_width() - 1, x = position.x;
    float4 middle = source.read(position);
    constant float4 *broad = weights + u.radius + 1;
    float4 a = middle * weights[0].rgbg, b = middle * broad[0].rgbg;
    for (int tap = 1; tap <= u.radius; tap++) {
        float4 both = source.read(uint2(max(x - tap, 0), position.y)) + source.read(uint2(min(x + tap, last), position.y));
        a += both * weights[tap].rgbg;
        b += both * broad[tap].rgbg;
    }
    one.write(a, position);
    two.write(b, position);
}

/// Adds them up on the way down, and sets the result off from its surroundings, the wide bell: next to much light there's less
/// fresh developer, next to little there's more, which makes edges crisper. There's only so much developer to be had, so it
/// never comes to more than a third of a stop. For small differences it's (1 + a) of the one less a of the other, as measured.
kernel void light_down(texture2d<float, access::read> one [[texture(0)]], texture2d<float, access::read> two [[texture(1)]],
                       texture2d<float> wide [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                       texture2d<float> glow [[texture(4)]], texture2d<float, access::read> source [[texture(5)]], constant LightUniforms &u [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int2 place = int2(position) + u.offset;
    int last = one.get_height() - 1;
    constant float4 *broad = weights + u.radius + 1;
    float4 total = one.read(uint2(place)) * weights[0].rgbg + two.read(uint2(place)) * broad[0].rgbg;
    for (int tap = 1; tap <= u.radius; tap++) {
        uint2 above = uint2(place.x, max(place.y - tap, 0)), below = uint2(place.x, min(place.y + tap, last));
        total += (one.read(above) + one.read(below)) * weights[tap].rgbg + (two.read(above) + two.read(below)) * broad[tap].rgbg;
    }
    // Of what's there, and not of what's clear.
    float3 sum = total.rgb / max(total.a, 1e-4);
    float4 surroundings = wide.sample(smooth, placed(place + u.origin, u.wide, wide));
    float3 around = max(surroundings.rgb / max(surroundings.a, 1e-4), 1e-7), change = u.wideShare * log2(max(sum, 1e-7) / around);
    sum *= exp2(change / (1 + abs(change) / 0.35));
    if (u.taps > 0) { sum = lit(sum, glow.sample(smooth, placed(place + u.origin, u.halo, glow)).rgb, u); }
    target.write(float4(sum, source.read(uint2(place)).a), position);
}
