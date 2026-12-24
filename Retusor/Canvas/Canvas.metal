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

/// The picture's alpha isn't multiplied in; what's clear shows the canvas behind.
fragment float4 canvas_fragment(Placed in [[stage_in]], texture2d<float> picture [[texture(0)]], constant float4 &background [[buffer(0)]],
                                constant bool &isSmooth [[buffer(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge), exact(filter::nearest, address::clamp_to_edge);
    float4 color = isSmooth ? picture.sample(smooth, in.place) : picture.sample(exact, in.place);
    return float4(mix(background.rgb, color.rgb, saturate(color.a)), 1);
}
