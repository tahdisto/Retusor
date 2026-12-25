#include "Common.h"

struct FilmUniforms {
    /// The first log exposure of the curves, and how many of their points there are for each unit.
    float first;
    float step;
    float inhibition;
    uint isReversal;
    float3 most;
};

constant int curvePoints = 1024;

static float3 density(float3 logExposure, constant float3 *curve, constant FilmUniforms &u) {
    float3 place = clamp((logExposure - u.first) * u.step, 0.0, float(curvePoints - 1));
    int3 low = min(int3(place), curvePoints - 2);
    float3 from = float3(curve[low.x].r, curve[low.y].g, curve[low.z].b), to = float3(curve[low.x + 1].r, curve[low.y + 1].g, curve[low.z + 1].b);
    return mix(from, to, place - float3(low));
}

/// The film's curves. While the layers develop they hold each other back: each unit of density takes exposure from all.
kernel void develop(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                    constant FilmUniforms &u [[buffer(0)]], constant float3 *before [[buffer(1)]], constant float3 *after [[buffer(2)]],
                    uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 logExposure = log10(max(pixel.rgb, 1e-5));
    float3 first = density(logExposure, before, u);
    float3 given = max(u.isReversal ? u.most - first : first, 0.0);
    logExposure -= u.inhibition * (given.r + given.g + given.b);
    target.write(float4(density(logExposure, after, u), pixel.a), position);
}

struct CrystalUniforms {
    int2 origin;
    uint seed;
    uint layers;
    float step;
    float fog;
    float slope;
    float toe;
};

constant int chancePoints = 64;

/// Three numbers that look like chance and are the same every time (PCG3D).
static uint3 mixed(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    return v;
}

static float3 chance(uint3 v) { return (float3(v >> 8u) + 0.5) / 16777216.0; }

/// The whole number of crystals on a pixel. Where there are fewer than one, or a fraction more, the rest are laid out evenly
/// over the film (the R2 sequence): only their development is a matter of chance.
static float whole(float count, uint2 place, uint start) {
    float share = float((place.x * 3242174889u + place.y * 2447445414u + start) >> 8u) / 16777216.0;
    return floor(count) + (share < fract(count) ? 1 : 0);
}

/// How many of `count` crystals develop when each does with `probability`: one by one while they're few, and by the bell
/// that many of them come to when they aren't.
static float developed(float count, float probability, float one, float two) {
    float mean = count * probability;
    if (mean <= 0) { return 0; }
    if (mean > 12) {
        float bell = sqrt(-2 * log(one)) * cos(2 * M_PI_F * two);
        return clamp(mean + sqrt(mean * (1 - probability)) * bell, 0.0, count);
    }
    float term = pow(1 - probability, count), sum = term, odds = probability / (1 - probability), number = 0;
    while (one > sum && number < count && number < 48) {
        term *= (count - number) / (number + 1) * odds;
        number += 1;
        sum += term;
    }
    return number;
}

/// The crystals of each layer on each pixel. What's written is how far the density they give is from the one the exposure
/// gives on average. The numbers go by the pixel's place in the picture, so the grain is the same in any part of it.
kernel void develop_crystals(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                             constant CrystalUniforms &u [[buffer(0)]], constant float2 *groups [[buffer(1)]], constant float3 *chances [[buffer(2)]],
                             uint2 position [[thread_position_in_grid]]) {
    float3 density = source.read(position).rgb;
    if (u.slope > 0) { density = u.slope * log10(1 + max(density, 0.0) / u.toe); }
    uint2 place = uint2(int2(position) + u.origin);
    float3 result = 0;
    for (uint layer = 0; layer < u.layers; layer++) {
        float expected = max(density[layer], 0.0), at = min(expected * u.step, float(chancePoints - 1));
        int low = min(int(at), chancePoints - 2);
        float3 probability = mix(chances[layer * chancePoints + low], chances[layer * chancePoints + low + 1], at - low);
        uint3 numbers = mixed(uint3(place.x, place.y, u.seed ^ (layer * 0x9E3779B9u)));
        float3 one = chance(numbers), two = chance(mixed(numbers));
        uint3 starts = mixed(uint3(u.seed, layer, 7));
        float sum = 0, mean = 0;
        for (int group = 0; group < 3; group++) {
            float2 crystals = groups[layer * 3 + group];
            sum += developed(whole(crystals.x, place, starts[group]), probability[group], one[group], two[group]) * crystals.y;
            mean += crystals.x * probability[group] * crystals.y;
        }
        result[layer] = sum - mean;
    }
    if (u.layers == 1) { result = result.rrr; }
    target.write(float4(result, 0), position);
}
