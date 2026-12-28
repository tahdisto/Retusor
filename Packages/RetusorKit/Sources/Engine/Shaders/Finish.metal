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
    /// Rendered pixels to source pixels, to find a pixel's place in the picture of the subject.
    float3x3 matrix;
    float2 sourceSize;
    int2 origin;
    float distortionK;
    uint hasCutout;
};

static float3 encoded(float3 x) { return select(1.055 * pow(max(x, 0.0), 1 / 2.4) - 0.055, x * 12.92, x <= 0.0031308); }
static float3 decoded(float3 x) { return select(pow((max(x, 0.0) + 0.055) / 1.055, 2.4), x / 12.92, x <= 0.04045); }

kernel void finish(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                   texture2d_array<float, access::read> weights [[texture(2)]], texture2d<float> cutout [[texture(3)]], constant FinishUniforms &u [[buffer(0)]],
                   constant float4 *table [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    // Everything here is made for 0…1. HDR light past that gets what white gets, and its extra brightness back.
    float3 color = max(pixel.rgb, 0.0);
    float extra = max(1.0, max3(color.r, color.g, color.b));
    color /= extra;
    if (u.hasCurve) {
        float3 place = saturate(encoded(color)) * 1023;
        int3 low = min(int3(place), 1022);
        float3 from = float3(table[low.x].r, table[low.y].g, table[low.z].b), to = float3(table[low.x + 1].r, table[low.y + 1].g, table[low.z + 1].b);
        color = decoded(mix(from, to, place - float3(low)));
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
    if (u.hasCutout) {
        float2 place = float2(int2(position) + u.origin) + 0.5, source = sourcePoint(place, u.matrix, u.sourceSize, u.distortionK);
        float2 across = sourcePoint(place + float2(1, 0), u.matrix, u.sourceSize, u.distortionK) - source;
        float2 down = sourcePoint(place + float2(0, 1), u.matrix, u.sourceSize, u.distortionK) - source;
        pixel.a *= mean(cutout, source / u.sourceSize, across / u.sourceSize, down / u.sourceSize).r;
    }
    target.write(float4(color, pixel.a), position);
}
