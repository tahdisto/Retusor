#pragma once
#include "Common.h"
#include "Tones.h"

// The sliders where masks lie. What they add to the photo's own is summed up for each pixel and held to the sliders' ranges,
// and what the whole photo goes by is worked out from that anew: so masks over each other never do more than a slider can.

struct ToneUniforms {
    float3x3 whiteBalance;
    /// Stops.
    float exposure;
    /// How much of the HDR version's extra light to use, 0…1.
    float gainWeight;
    /// −1…1 each.
    float contrast;
    float highlights;
    float shadows;
    float whites;
    float blacks;
    float vibrance;
    float saturation;
    uint mixes;
    uint hasColorGain;
};

/// Sliders come as four columns: exposure, contrast, highlights, shadows; whites, blacks, temperature, tint; vibrance,
/// saturation, texture, clarity; dehaze and sharpness.
struct Masked {
    /// How many masks have weights, and a bit for each one that changes anything.
    uint count;
    uint acts;
    /// Where the pixels begin in the weights.
    int2 offset;
    /// The photo's own sliders, and the ends of each.
    float4x4 whole;
    float4x4 least;
    float4x4 most;
    /// Rec.2020 to cones and back, and what each cone's gain adds to the brightness of gray.
    float3x3 toCones;
    float3x3 fromCones;
    float3 even;
    /// Points on each side of the table of white balances.
    int side;
    /// 0: no gain map. 1: all of it, 2: as much as there's room for, 3: that, or as light comes down.
    uint gain;
    float room;
    /// The stops the photo has above white.
    float headroom;
    /// Without masks the picture would stay as it is.
    uint isUntouched;
    /// Only masks look at the pixels around, so where there's none a pixel is finished without them.
    uint isAlone;
};

/// Where the sliders move a tone, in stops. Highlights and Shadows go by the brightness around the pixel, so what's
/// inside a bright or dark area keeps its contrast; the rest go by the pixel. `ToneCurves.moved` is the same in Swift.
inline float toneMoved(float p, float base, thread const ToneUniforms &u) {
    float before = p;
    float above = max(0.0, base + 2);
    p += u.highlights * 0.5 * above * above / (above + 0.8);
    base += p - before;
    p += u.shadows * 1.6 * (1 - smoothstep(-5.5, -1.0, base));
    p += u.whites * 0.7 * smoothstep(-3.0, 0.3, p);
    p += u.blacks * (u.blacks > 0 ? 1.5 : 4) * (1 - smoothstep(-9.0, -3.2, p));
    // An S through middle gray that leaves white and black where they are.
    float pivot = log2(0.18), d = p - pivot, across = d / (d > 0 ? -pivot : 6.5);
    if (abs(across) < 1) { p += u.contrast * 0.6 * d * (1 - across * across) * (1 - across * across); }
    return p;
}

inline float4x4 held(float4x4 sum, constant Masked &m) {
    for (int column = 0; column < 4; column++) { sum[column] = clamp(m.whole[column] + sum[column], m.least[column], m.most[column]); }
    return sum;
}

/// The sliders at a place in the weights. False where no mask lies.
inline bool masked(int2 position, constant Masked &m, texture2d_array<float, access::read> weights, constant float4x4 *changes, thread float4x4 &sliders) {
    if (m.count == 0) { return false; }
    uint2 place = uint2(position + m.offset);
    float4x4 sum = float4x4(0);
    bool isAny = false;
    for (uint first = 0; first < m.count; first += 4) {
        float4 four = weights.read(place, first / 4);
        for (uint index = first; index < min(first + 4, m.count); index++) {
            float weight = four[index - first];
            if (weight <= 0 || !(m.acts >> index & 1)) { continue; }
            sum += weight * changes[index];
            isAny = true;
        }
    }
    if (!isAny) { return false; }
    sliders = held(sum, m);
    return true;
}

/// Exposure and tones, and how much of the gain map there is with them: `ToneCurves.gainWeight`.
inline void takeLight(thread ToneUniforms &t, float4x4 sliders, constant Masked &m) {
    t.exposure = sliders[0].x;
    t.contrast = sliders[0].y;
    t.highlights = sliders[0].z;
    t.shadows = sliders[0].w;
    t.whites = sliders[1].x;
    t.blacks = sliders[1].y;
    switch (m.gain) {
        case 0: t.gainWeight = 0; break;
        case 1: t.gainWeight = 1; break;
        case 2: t.gainWeight = saturate(m.room); break;
        default: t.gainWeight = saturate(max3(m.room, -t.highlights, -t.exposure / 2)); break;
    }
}

/// `ToneCurves.brightestWhite`.
inline float brightestWhite(thread const ToneUniforms &t, constant Masked &m) {
    float stops = m.headroom * (m.gain == 0 ? 1 : t.gainWeight) + t.exposure;
    return max(1.0, exp2(toneMoved(stops, stops, t)));
}

/// `LookStage.developUniforms`.
inline void develop(thread DevelopUniforms &v, thread const ToneUniforms &t, constant Masked &m) {
    v.white = brightestWhite(t, m);
    float most = min(v.peak, v.white), gray = pow(0.18, v.steepness), end = pow(v.white, v.steepness);
    v.half_ = (most - 0.18) * gray / (0.18 - most * gray / end);
    v.top = most * (1 + v.half_ / end);
}

/// Color as well, and the white balance on top of the photo's. `balances` holds the logarithms of what each cone gains.
inline void takeColor(thread ToneUniforms &t, float4x4 sliders, constant Masked &m, constant float3 *balances) {
    t.vibrance = sliders[2].x;
    t.saturation = sliders[2].y;
    float2 shift = sliders[1].zw;
    if (all(shift == 0)) { return; }
    float2 place = (shift + 1) / 2 * (m.side - 1);
    int2 low = clamp(int2(place), 0, m.side - 2);
    float2 part = place - float2(low);
    constant float3 *cooler = balances + low.x * m.side + low.y, *warmer = cooler + m.side;
    float3 gains = exp2(mix(mix(cooler[0], cooler[1], part.y), mix(warmer[0], warmer[1], part.y), part.x));
    // Gray stays as bright as it was.
    gains /= dot(gains, m.even);
    float3x3 toCones = m.toCones * t.whiteBalance;
    for (int column = 0; column < 3; column++) { toCones[column] *= gains; }
    t.whiteBalance = m.fromCones * toCones;
}
