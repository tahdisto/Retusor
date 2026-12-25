#include "Common.h"

// Light on the film: from the picture's color to what each of the three layers gets, and its spread in the emulsion.
// Alpha is carried along.

struct LightUniforms {
    int2 offset;
    uint undoesCurve;
    int radius;
    int coarse;
    int2 coarseOrigin;
    int2 origin;
    float3 wide;
};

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
kernel void light_expose(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant LightUniforms &u [[buffer(0)]], constant float4 *table [[buffer(1)]], constant float *undone [[buffer(2)]],
                         uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 color = clamp(pixel.rgb, 0.0, 65504.0);
    if (u.undoesCurve) { color = sceneLight(color, undone); }
    float3 xyz = xyzFromRGB * color;
    float sum = xyz.x + xyz.y + xyz.z;
    float3 layers = 0;
    if (sum > 1e-9) {
        float2 place = xyz.xy / sum * (tableSide - 1);
        int2 low = clamp(int2(place), 0, tableSide - 2);
        float2 part = place - float2(low);
        float3 right = table[(low.x + 1) * tableSide + low.y].rgb, up = table[low.x * tableSide + low.y + 1].rgb;
        layers = part.x + part.y <= 1 ? right * part.x + up * part.y + table[low.x * tableSide + low.y].rgb * (1 - part.x - part.y)
                                      : right * (1 - part.y) + up * (1 - part.x) + table[(low.x + 1) * tableSide + low.y + 1].rgb * (part.x + part.y - 1);
    }
    target.write(float4(min(layers * sum, 65504.0), pixel.a), position);
}

/// A coarse copy: the mean of `coarse` by `coarse` pixels, or of those of them that are there.
kernel void light_shrink(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant LightUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int2 from = (int2(position) + u.coarseOrigin) * u.coarse - u.origin, size = int2(source.get_width(), source.get_height());
    int2 first = max(from, 0), last = min(from + u.coarse, size);
    float3 sum = 0;
    for (int y = first.y; y < last.y; y++) {
        for (int x = first.x; x < last.x; x++) { sum += source.read(uint2(x, y)).rgb; }
    }
    target.write(float4(sum / max(1, (last.x - first.x) * (last.y - first.y)), 1), position);
}

/// One bell for each layer, one way.
kernel void light_blur(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                       constant int2 &blur [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = blur.y ? int2(0, 1) : int2(1, 0), place = int2(position);
    float4 middle = source.read(position);
    float3 sum = middle.rgb * weights[0].rgb;
    for (int tap = 1; tap <= blur.x; tap++) {
        sum += (source.read(uint2(clamp(place - step * tap, 0, last))).rgb + source.read(uint2(clamp(place + step * tap, 0, last))).rgb) * weights[tap].rgb;
    }
    target.write(float4(sum, middle.a), position);
}

/// The two narrow bells at once.
kernel void light_across(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> one [[texture(1)]],
                         texture2d<float, access::write> two [[texture(2)]], constant LightUniforms &u [[buffer(0)]],
                         constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int last = source.get_width() - 1, x = position.x;
    float4 middle = source.read(position);
    constant float4 *broad = weights + u.radius + 1;
    float3 a = middle.rgb * weights[0].rgb, b = middle.rgb * broad[0].rgb;
    for (int tap = 1; tap <= u.radius; tap++) {
        float3 both = source.read(uint2(max(x - tap, 0), position.y)).rgb + source.read(uint2(min(x + tap, last), position.y)).rgb;
        a += both * weights[tap].rgb;
        b += both * broad[tap].rgb;
    }
    one.write(float4(a, middle.a), position);
    two.write(float4(b, middle.a), position);
}

/// Adds them up on the way down, and takes off the wide one: where the film is developed next to much light, there's less
/// developer left, which makes edges crisper.
kernel void light_down(texture2d<float, access::read> one [[texture(0)]], texture2d<float, access::read> two [[texture(1)]],
                       texture2d<float> wide [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                       constant LightUniforms &u [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
    int2 place = int2(position) + u.offset;
    int last = one.get_height() - 1;
    float4 middle = one.read(uint2(place));
    constant float4 *broad = weights + u.radius + 1;
    float3 sum = middle.rgb * weights[0].rgb + two.read(uint2(place)).rgb * broad[0].rgb;
    for (int tap = 1; tap <= u.radius; tap++) {
        uint2 above = uint2(place.x, max(place.y - tap, 0)), below = uint2(place.x, min(place.y + tap, last));
        sum += (one.read(above).rgb + one.read(below).rgb) * weights[tap].rgb + (two.read(above).rgb + two.read(below).rgb) * broad[tap].rgb;
    }
    float2 coarse = ((float2(place + u.origin) + 0.5) / u.coarse - float2(u.coarseOrigin)) / float2(wide.get_width(), wide.get_height());
    sum -= wide.sample(smooth, coarse).rgb * u.wide;
    target.write(float4(max(sum, 0.0), middle.a), position);
}
