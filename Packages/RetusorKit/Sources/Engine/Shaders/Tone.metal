#include "Common.h"

struct ToneUniforms {
    float3x3 whiteBalance;
    /// Stops.
    float exposure;
    /// How much of the HDR version's extra light to use, 0…1.
    float gainWeight;
    /// −1…1 each.
    float contrast;
    float highlights;
    float shadows;
    float whites;
    float blacks;
};

/// Where the sliders move a tone, in stops. Highlights and Shadows go by the brightness around the pixel, so what's
/// inside a bright or dark area keeps its contrast; the rest go by the pixel. `ToneCurves.moved` is the same in Swift.
static float toneMoved(float p, float base, constant ToneUniforms &u) {
    float before = p;
    float above = max(0.0, base + 2);
    p += u.highlights * 0.5 * above * above / (above + 0.8);
    base += p - before;
    p += u.shadows * 1.6 * (1 - smoothstep(-5.5, -1.0, base));
    p += u.whites * 0.7 * smoothstep(-3.0, 0.3, p);
    p += u.blacks * (u.blacks > 0 ? 1.5 : 4) * (1 - smoothstep(-9.0, -3.2, p));
    // An S through middle gray that leaves white and black where they are.
    float pivot = log2(0.18), d = p - pivot, across = d / (d > 0 ? -pivot : 6.5);
    if (abs(across) < 1) { p += u.contrast * 0.6 * d * (1 - across * across) * (1 - across * across); }
    return p;
}

kernel void tone(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> around [[texture(1)]],
                 texture2d<float, access::write> target [[texture(2)]], constant ToneUniforms &u [[buffer(0)]],
                 uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    Surroundings surroundings(around.read(position));
    float3 color = max(pixel.rgb, 0.0);
    float before = stops(brightness(color));
    color = max(u.whiteBalance * color * exp2(u.gainWeight * surroundings.gain), 0.0) * exp2(u.exposure);
    float p = stops(brightness(color));
    color *= exp2(toneMoved(p, surroundings.base + p - before, u) - p);
    target.write(float4(color, pixel.a), position);
}
