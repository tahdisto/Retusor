#include "Common.h"

inline bool isClippedBright(float3 color, float peak) { return max3(color.r, color.g, color.b) >= 0.999 * peak; }
inline bool isClippedDark(float3 color) { return min3(color.r, color.g, color.b) <= 0.0002; }

/// Red, green, blue and luminance, 256 bins each with HDR light in the last, then pixels clipped bright, clipped dark, and all of them.
kernel void histogram(texture2d<float, access::read> source [[texture(0)]], constant float &peak [[buffer(0)]], device atomic_uint *bins [[buffer(1)]],
                      uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    if (pixel.a <= 0) { return; }
    float4 values = saturate(float4(pixel.rgb, luminance(pixel.rgb)));
    float4 seen = select(1.055 * pow(values, 1 / 2.4) - 0.055, values * 12.92, values <= 0.0031308);
    uint4 places = min(uint4(seen * 256), 255u);
    for (uint channel = 0; channel < 4; channel++) { atomic_fetch_add_explicit(&bins[channel * 256 + places[channel]], 1, memory_order_relaxed); }
    if (isClippedBright(pixel.rgb, peak)) { atomic_fetch_add_explicit(&bins[1024], 1, memory_order_relaxed); }
    if (isClippedDark(pixel.rgb)) { atomic_fetch_add_explicit(&bins[1025], 1, memory_order_relaxed); }
    atomic_fetch_add_explicit(&bins[1026], 1, memory_order_relaxed);
}

struct ClippingUniforms {
    uint highlights;
    uint shadows;
    float peak;
};

/// Paints what's clipped: too bright red, too dark blue.
kernel void overlay_clipping(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> judged [[texture(1)]],
                             texture2d<float, access::write> target [[texture(2)]], constant ClippingUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 whole = judged.read(position).rgb;
    if (pixel.a > 0 && u.highlights && isClippedBright(whole, u.peak)) {
        pixel.rgb = float3(0.8, 0.02, 0.02);
    } else if (pixel.a > 0 && u.shadows && isClippedDark(whole)) {
        pixel.rgb = float3(0.02, 0.08, 0.9);
    }
    target.write(pixel, position);
}
