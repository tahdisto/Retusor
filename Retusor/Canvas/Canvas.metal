#include <metal_stdlib>
using namespace metal;

struct Placed {
    float4 position [[position]];
    float2 place;
};

/// A rectangle given by its edges in clip space: left, top, right, bottom.
vertex Placed canvas_vertex(uint index [[vertex_id]], constant float4 &edges [[buffer(0)]]) {
    float2 place = float2(index & 1, index >> 1);
    return { float4(mix(edges.xy, edges.zw, place), 0, 1), place };
}

/// The picture's alpha isn't multiplied in. What's clear shows the canvas behind, or squares of two grays with `clear.z` pixels
/// on a side, so that one sees where the picture ends.
fragment float4 canvas_fragment(Placed in [[stage_in]], texture2d<float> picture [[texture(0)]], constant float4 &background [[buffer(0)]],
                                constant bool &isSmooth [[buffer(1)]], constant float4 &clear [[buffer(2)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge), exact(filter::nearest, address::clamp_to_edge);
    float4 color = isSmooth ? picture.sample(smooth, in.place) : picture.sample(exact, in.place);
    float3 behind = background.rgb;
    if (clear.z > 0) {
        uint2 square = uint2(in.position.xy / clear.z);
        behind = (square.x + square.y) % 2 == 0 ? clear.x : clear.y;
    }
    return float4(mix(behind, color.rgb, saturate(color.a)), 1);
}
