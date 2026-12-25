#include "Common.h"

/// Copies a texture as it is.
kernel void copy_texture(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         uint2 position [[thread_position_in_grid]]) {
    target.write(source.read(position), position);
}

/// How many stops the HDR version of a photo adds to the ordinary one.
kernel void gain_from_hdr(texture2d<float, access::read> hdr [[texture(0)]], texture2d<float, access::read> sdr [[texture(1)]],
                          texture2d<float, access::write> target [[texture(2)]], texture2d<float, access::write> colors [[texture(3)]],
                          uint2 position [[thread_position_in_grid]]) {
    float3 bright = hdr.read(position).rgb, plain = sdr.read(position).rgb;
    float from = max3(plain.r, plain.g, plain.b), to = max3(bright.r, bright.g, bright.b);
    // Next to black any difference would look enormous.
    float gain = clamp(log2((max(to, 0.0) + 1.0 / 256) / (max(from, 0.0) + 1.0 / 256)), 0.0, 8.0);
    target.write(gain, position);
    float3 each = clamp(log2((max(bright, 0.0) + 1.0 / 1024) / (max(plain, 0.0) + 1.0 / 1024)), -8.0, 8.0);
    // Where there's hardly any of a channel, what it does says nothing about the map.
    float3 apart = select(float3(0), abs(each - gain), plain > 1.0 / 32);
    colors.write(float4(each, max3(apart.r, apart.g, apart.b)), position);
}
