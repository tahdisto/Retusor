#include "Common.h"

struct FinishUniforms {
    /// OKLab a and b to add, and how much lighter, for shadows, midtones and highlights.
    float4 wheels[3];
    /// The power that moves the border between shadows and highlights.
    float balance;
    uint hasCurve;
    uint hasGrading;
    /// The one that's shown over the picture, or -1, and where its weights begin.
    int mask;
    int2 offset;
    /// Where the pixels that were asked for begin in what's read. There are more around them when the background goes.
    int2 margin;
    /// How far around a pixel at the subject's edge its color is looked for. 0 when the background stays.
    float reach;
};

struct CutoutUniforms {
    /// Rendered pixels to source pixels, to find a pixel's place in the picture of the subject.
    float3x3 matrix;
    float2 sourceSize;
    int2 origin;
    float distortionK;
};

static float3 encoded(float3 x) { return select(1.055 * pow(max(x, 0.0), 1 / 2.4) - 0.055, x * 12.92, x <= 0.0031308); }
static float3 decoded(float3 x) { return select(pow((max(x, 0.0) + 0.055) / 1.055, 2.4), x / 12.92, x <= 0.04045); }

/// How much of each pixel is the subject.
kernel void cutout_share(texture2d<float> cutout [[texture(0)]], texture2d<float, access::write> target [[texture(1)]], constant CutoutUniforms &u [[buffer(0)]],
                         uint2 position [[thread_position_in_grid]]) {
    float2 place = float2(int2(position) + u.origin) + 0.5, source = sourcePoint(place, u.matrix, u.sourceSize, u.distortionK);
    float2 across = sourcePoint(place + float2(1, 0), u.matrix, u.sourceSize, u.distortionK) - source;
    float2 down = sourcePoint(place + float2(0, 1), u.matrix, u.sourceSize, u.distortionK) - source;
    target.write(mean(cutout, source / u.sourceSize, across / u.sourceSize, down / u.sourceSize).r, position);
}

constexpr sampler beside(coord::pixel, address::clamp_to_edge, filter::linear);

/// Of a pixel at the subject's edge, which has some of the old background's color: the one the subject has beside it, where it's
/// solid. With nothing solid near, as in thin hair, the pixel stays as it is.
static float3 withoutBackground(texture2d<float> source, texture2d<float> share, float3 color, float own, float2 place, float reach) {
    float4 sum = 0;
    float all = 0;
    for (int y = -5; y <= 5; y++) {
        for (int x = -5; x <= 5; x++) {
            float near = exp(-0.125 * (x * x + y * y));
            float2 there = place + 0.5 * reach * float2(x, y);
            float4 other = source.sample(beside, there);
            sum += float4(other.rgb, 1) * near * other.a * smoothstep(0.8, 1.0, share.sample(beside, there).r);
            all += near;
        }
    }
    if (sum.a <= 0) { return color; }
    float part = sum.a / all;
    return mix(color, sum.rgb / sum.a, (1 - smoothstep(0.8, 1.0, own)) * part / (part + 0.001));
}

kernel void finish(texture2d<float> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                   texture2d_array<float, access::read> weights [[texture(2)]], texture2d<float> share [[texture(3)]], constant FinishUniforms &u [[buffer(0)]],
                   constant float4 *table [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    uint2 place = uint2(int2(position) + u.margin);
    float4 pixel = source.read(place);
    if (u.reach > 0) {
        float own = share.read(place).r;
        if (own > 0 && own < 1) { pixel.rgb = withoutBackground(source, share, pixel.rgb, own, float2(place) + 0.5, u.reach); }
        pixel.a *= own;
    }
    // Everything here is made for 0…1. HDR light past that gets what white gets, and its extra brightness back.
    float3 color = max(pixel.rgb, 0.0);
    float extra = max(1.0, max3(color.r, color.g, color.b));
    color /= extra;
    if (u.hasCurve) {
        float3 step = saturate(encoded(color)) * 1023;
        int3 low = min(int3(step), 1022);
        float3 from = float3(table[low.x].r, table[low.y].g, table[low.z].b), to = float3(table[low.x + 1].r, table[low.y + 1].g, table[low.z + 1].b);
        color = decoded(mix(from, to, step - float3(low)));
    }
    if (u.hasGrading) {
        float3 lab = oklab(color);
        float tone = pow(saturate(lab.x), u.balance);
        float shadows = 1 - smoothstep(0.0, 0.6, tone), highlights = smoothstep(0.4, 1.0, tone);
        float4 change = u.wheels[0] * shadows + u.wheels[1] * max(0.0, 1 - shadows - highlights) + u.wheels[2] * highlights;
        // Black has no color to take.
        lab.yz += change.xy * smoothstep(0.0, 0.15, lab.x);
        lab.x *= 1 + change.z;
        color = saturate(fromOklab(lab));
    }
    color *= extra;
    if (u.mask >= 0) {
        // A red like that of sRGB, half of it where the mask is full.
        color = mix(color, float3(0.6274, 0.0691, 0.0164), 0.5 * weights.read(uint2(int2(position) + u.offset), u.mask / 4)[u.mask % 4]);
    }
    target.write(float4(color, pixel.a), position);
}
