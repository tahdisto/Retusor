#include "Common.h"

struct EffectsUniforms {
    int2 origin;
    int2 offset;
    float2 cropOrigin;
    float2 cropSize;
    float scale;
    float texture;
    float clarity;
    float dehaze;
    float sharpen;
    /// The slope of brightness, in stops for each full-size pixel, that counts as an edge. 0 sharpens everything.
    float maskEdge;
    float vignette;
    float vignetteStart;
    float vignetteEnd;
    float vignetteRoundness;
    float vignetteHighlights;
    uint showsMask;
    uint hasMoved;
    uint vertical;
    int radius;
};

/// Keeps small differences and holds back big ones, which are edges and would get halos.
static float held(float x, float most) { return x / (1 + abs(x) / most); }

/// Dehaze and clarity, and the brightness the later steps work on.
kernel void effects_prepare(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> around [[texture(1)]],
                            texture2d<float, access::write> target [[texture(2)]], texture2d<float, access::write> light [[texture(3)]],
                            texture2d<float, access::read> moved [[texture(4)]], constant EffectsUniforms &u [[buffer(0)]],
                            uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    Surroundings surroundings(around.read(position));
    float3 color = max(pixel.rgb, 0.0);
    if (u.dehaze != 0) {
        // Haze was measured before the tone sliders, so it's taken out as it was then.
        float change = u.hasMoved ? exp2(moved.read(position).r) : 1;
        float3 before = color / change;
        float haze = clamp(surroundings.haze, 0.0, 0.8);
        if (u.dehaze > 0) {
            float air = 0.9 * u.dehaze * haze;
            before = max(before - air, 0.0) / (1 - air);
        } else {
            before = mix(before, float3(0.8), -u.dehaze * (0.15 + 0.5 * haze));
        }
        color = before * change;
    }
    color *= exp2(0.6 * u.clarity * held(surroundings.detail, 1.5));
    target.write(float4(color, pixel.a), position);
    light.write(float4(float3(stops(brightness(color))), 0), position);
}

/// Three blurs of brightness at once, one way.
kernel void effects_blur(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant EffectsUniforms &u [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = u.vertical ? int2(0, 1) : int2(1, 0);
    float4 sum = source.read(position) * weights[0];
    for (int offset = 1; offset <= u.radius; offset++) {
        float4 before = source.read(uint2(clamp(int2(position) - step * offset, int2(0), last)));
        float4 after = source.read(uint2(clamp(int2(position) + step * offset, int2(0), last)));
        sum += (before + after) * weights[offset];
    }
    target.write(sum, position);
}

static float vignetteDistance(float2 position, constant EffectsUniforms &u) {
    float2 halfSize = u.cropSize / 2, fromCenter = abs(position - u.cropOrigin - halfSize);
    // Rounder than the frame is a circle, squarer is a rectangle with soft corners.
    float2 reach = mix(halfSize, float2(length(halfSize) / M_SQRT2_F), max(0.0, u.vignetteRoundness));
    float power = 2 + 6 * max(0.0, -u.vignetteRoundness);
    float2 part = pow(fromCenter / reach, power);
    return pow((part.x + part.y) / 2, 1 / power);
}

/// Texture, sharpening and the vignette.
kernel void effects_apply(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> light [[texture(1)]],
                          texture2d<float, access::read> blurred [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                          constant EffectsUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    int2 place = int2(position) + u.offset, last = int2(source.get_width(), source.get_height()) - 1;
    float4 pixel = source.read(uint2(place));
    float here = light.read(uint2(place)).r, change = 0;
    if (u.radius > 0) {
        float3 blur = blurred.read(uint2(place)).rgb;
        float mask = 1;
        if (u.maskEdge > 0) {
            float left = blurred.read(uint2(clamp(place - int2(1, 0), int2(0), last))).g, right = blurred.read(uint2(clamp(place + int2(1, 0), int2(0), last))).g;
            float above = blurred.read(uint2(clamp(place - int2(0, 1), int2(0), last))).g, below = blurred.read(uint2(clamp(place + int2(0, 1), int2(0), last))).g;
            mask = smoothstep(0.3 * u.maskEdge, u.maskEdge, length(float2(right - left, below - above)) / 2 * u.scale);
        }
        if (u.showsMask) {
            target.write(float4(float3(mask), 1), position);
            return;
        }
        change = 0.8 * u.texture * held(blur.r - blur.g, 0.5) + 1.2 * u.sharpen * mask * held(here - blur.b, 0.8);
    }
    if (u.vignette != 0) {
        float amount = smoothstep(u.vignetteStart, u.vignetteEnd, vignetteDistance(float2(int2(position) + u.origin) + 0.5, u));
        if (u.vignette < 0) { amount *= 1 - u.vignetteHighlights * smoothstep(-2.0, 0.0, here); }
        change += u.vignette * amount * (u.vignette < 0 ? 2 : 1.5);
    }
    target.write(float4(pixel.rgb * exp2(change), pixel.a), position);
}
