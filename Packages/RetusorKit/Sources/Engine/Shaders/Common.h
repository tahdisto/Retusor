#pragma once
#include <metal_stdlib>
using namespace metal;

/// How much of each channel the eye sees as brightness, in linear Rec.2020.
constant float3 luminanceWeights = float3(0.2627, 0.6780, 0.0593);

inline float luminance(float3 color) { return dot(color, luminanceWeights); }
