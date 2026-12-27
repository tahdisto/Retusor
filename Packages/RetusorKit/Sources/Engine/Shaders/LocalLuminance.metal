#include "Common.h"

struct LocalUniforms {
    int radius;
    uint vertical;
    float level;
};

/// Brightness in stops, its square, haze and their product: all the guided filter averages.
kernel void local_moments(texture2d<float> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                          constant LocalUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 place = (float2(position) + 0.5) / float2(target.get_width(), target.get_height());
    float4 color = source.sample(smooth, place, level(u.level));
    // Clear isn't black: it's filled with what's around it.
    for (float halving = u.level + 1; halving < source.get_num_mip_levels() && color.a < 0.5; halving++) { color += source.sample(smooth, place, level(halving)) * (1 - color.a); }
    color.rgb = max(color.rgb / max(color.a, 1e-4), 0.0);
    float light = stops(brightness(color.rgb)), haze = min3(color.r, color.g, color.b);
    target.write(float4(light, light * light, haze, light * haze), position);
}

/// The least haze nearby: something dark is always close by, so what's left of its light is the air in front of it.
kernel void local_least(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                        constant LocalUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = u.vertical ? int2(0, 1) : int2(1, 0);
    float4 value = source.read(position);
    for (int offset = -u.radius; offset <= u.radius; offset++) {
        value.z = min(value.z, source.read(uint2(clamp(int2(position) + step * offset, int2(0), last))).z);
    }
    value.w = value.x * value.z;
    target.write(value, position);
}

kernel void local_blur(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                       constant LocalUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = u.vertical ? int2(0, 1) : int2(1, 0);
    float4 sum = 0;
    for (int offset = -u.radius; offset <= u.radius; offset++) {
        sum += source.read(uint2(clamp(int2(position) + step * offset, int2(0), last)));
    }
    target.write(sum / (2 * u.radius + 1), position);
}

/// The line through each neighborhood. Differences well under half a stop are texture and are smoothed away; bigger
/// ones are edges and stay.
kernel void local_slopes(texture2d<float, access::read> mean [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         uint2 position [[thread_position_in_grid]]) {
    float4 m = mean.read(position);
    float variance = max(0.0, m.y - m.x * m.x), covariance = m.w - m.x * m.z;
    float slope = variance / (variance + 0.25), hazeSlope = covariance / (variance + 0.25);
    target.write(float4(slope, m.x * (1 - slope), hazeSlope, m.z - hazeSlope * m.x), position);
}
