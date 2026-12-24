#pragma once
#include <metal_stdlib>
using namespace metal;

/// How much of each channel the eye sees as brightness, in linear Rec.2020.
constant float3 luminanceWeights = float3(0.2627, 0.6780, 0.0593);

inline float luminance(float3 color) { return dot(color, luminanceWeights); }

/// How bright a color looks to the tone sliders. Gray is its own value; a pure blue counts as bright, though the eye
/// sees little of it, or lifting shadows would burn out every blue sky.
inline float brightness(float3 color) {
    float sum = color.r + color.g + color.b;
    return sum > 0 ? dot(color, color) / sum : 0;
}

/// Stops above or below white, ending at −12 for black.
inline float stops(float value) { return log2(max(value, 0.0) + 1.0 / 4096); }

/// What the surroundings of each rendered pixel are like, cut out along with the picture.
struct Surroundings {
    /// Stops of the area around the pixel.
    float base;
    /// Stops the HDR version adds.
    float gain;
    /// The part of the light that's haze.
    float haze;
    /// Stops of the pixel above its surroundings.
    float detail;

    explicit Surroundings(float4 value) : base(value.x), gain(value.y), haze(value.z), detail(value.w) {}
};
