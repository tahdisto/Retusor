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

/// From a rendered pixel to the photo's. `matrix` leads to where it would be without the lens's distortion.
inline float2 sourcePoint(float2 pixel, float3x3 matrix, float2 sourceSize, float distortionK) {
    float3 mapped = matrix * float3(pixel, 1);
    // Past the horizon there's nothing to see.
    if (mapped.z <= 1e-6) { return float2(-1e6); }
    float2 point = mapped.xy / mapped.z;
    if (distortionK == 0) { return point; }
    float2 center = sourceSize / 2, offset = point - center;
    return center + offset * (1 + distortionK * dot(offset, offset) / dot(center, center));
}

constexpr sampler between(coord::normalized, address::clamp_to_edge, filter::linear);

/// The mean over a rendered pixel, which may lie over many of the picture's.
inline float2 mean(texture2d<float> picture, float2 place, float2 across, float2 down) {
    float2 size = float2(picture.get_width(), picture.get_height());
    int steps = clamp(int(ceil(max(length(across * size), length(down * size)))), 1, 8);
    float2 sum = 0;
    for (int y = 0; y < steps; y++) {
        for (int x = 0; x < steps; x++) {
            float2 offset = (float2(x, y) + 0.5) / steps - 0.5;
            sum += picture.sample(between, place + offset.x * across + offset.y * down, level(0)).rg;
        }
    }
    return sum / (steps * steps);
}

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

// OKLab, from linear Rec.2020. Gray has no a or b, and scaling the light only scales L.
constant float3x3 conesFromRGB = float3x3(float3(0.61675579, 0.26513306, 0.10010263), float3(0.36019840, 0.63583937, 0.20390652),
                                          float3(0.02304581, 0.09902757, 0.69599085));
constant float3x3 rgbFromCones = float3x3(float3(2.13990672, -0.88473583, -0.04857375), float3(-1.24638950, 2.16323094, -0.45450314),
                                          float3(0.10648278, -0.27849511, 1.50307689));
constant float3x3 labFromRoots = float3x3(float3(0.21045426, 1.97799850, 0.02590402), float3(0.79361779, -2.42859221, 0.78277175),
                                          float3(-0.00407205, 0.45059371, -0.80867578));
constant float3x3 rootsFromLab = float3x3(float3(1, 1, 1), float3(0.39633779, -0.10556134, -0.08948419),
                                          float3(0.21580376, -0.06385417, -1.29148552));

inline float3 oklab(float3 color) { return labFromRoots * pow(max(conesFromRGB * color, 0.0), 1.0 / 3); }

/// Back to light. A color no light can have pales, at the same brightness, until one can.
inline float3 fromOklab(float3 lab) {
    float3 roots = rootsFromLab * lab;
    float3 color = rgbFromCones * (roots * roots * roots);
    float lowest = min3(color.r, color.g, color.b);
    if (lowest >= 0) { return color; }
    float gray = lab.x * lab.x * lab.x;
    return gray > lowest ? max(mix(float3(gray), color, gray / (gray - lowest)), 0.0) : float3(0);
}
