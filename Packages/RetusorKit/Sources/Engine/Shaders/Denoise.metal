#include "Common.h"

struct DenoiseUniforms {
    int2 origin;
    uint level;
    int step;
    /// The difference that still counts as noise, for brightness and for color. 0 leaves it alone.
    float luminance;
    float chroma;
    /// Amount 0…1 and the ends of the hues, in OKLab degrees.
    float3 purple;
    float3 green;
    int fringeStep;
};

/// Square roots, in which sensor noise is about as strong in shadows as in highlights: of luminance, then red's and
/// blue's less that. Green is what's left of the luminance, so smoothing color can't change it.
kernel void denoise_open(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant DenoiseUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(uint2(int2(position) + u.origin), u.level);
    float3 color = max(pixel.rgb, 0.0);
    float light = sqrt(luminance(color));
    target.write(float4(light, sqrt(color.r) - light, sqrt(color.b) - light, pixel.a), position);
}

/// One scale of an à trous filter that averages each pixel with those around it that differ by no more than noise does.
kernel void denoise_pass(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant DenoiseUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    constexpr float spline[3] = { 0.375, 0.25, 0.0625 };
    int2 last = int2(source.get_width(), source.get_height()) - 1;
    float4 here = source.read(position);
    float light = 0, lightWeight = 0, colorWeight = 0;
    float2 color = 0;
    // Asked inside the loop too, which on Apple's GPUs makes it several times faster, also when both are on.
    bool hasLight = u.luminance > 0, hasColor = u.chroma > 0;
    float lightScale = hasLight ? 1 / (u.luminance * u.luminance) : 0, colorScale = hasColor ? 1 / (u.chroma * u.chroma) : 0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            float4 there = source.read(uint2(clamp(int2(position) + int2(x, y) * u.step, int2(0), last)));
            float weight = spline[abs(x)] * spline[abs(y)], away = there.x - here.x;
            if (hasLight) {
                float w = weight * exp(-away * away * lightScale);
                light += there.x * w;
                lightWeight += w;
            }
            if (hasColor) {
                float2 awayColor = there.yz - here.yz;
                float c = weight * exp(-dot(awayColor, awayColor) * colorScale - away * away / (0.15 * 0.15));
                color += there.yz * c;
                colorWeight += c;
            }
        }
    }
    target.write(float4(hasLight ? light / lightWeight : here.x, hasColor ? color / colorWeight : here.yz, here.a), position);
}

static float3 opened(float3 value) {
    float red = max(value.x + value.y, 0.0), blue = max(value.x + value.z, 0.0);
    red *= red;
    blue *= blue;
    return float3(red, max(0.0, (value.x * value.x - luminanceWeights.r * red - luminanceWeights.b * blue) / luminanceWeights.g), blue);
}

/// How much of a color lies between two hues, fading out over a few degrees.
static float within(float hue, float3 range) { return smoothstep(range.y - 12, range.y, hue) * (1 - smoothstep(range.z, range.z + 12, hue)); }

/// Back to light, with colored fringes along strong edges turned gray.
kernel void denoise_close(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                          constant DenoiseUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    float4 here = source.read(position);
    float3 color = opened(here.xyz);
    if (u.purple.x > 0 || u.green.x > 0) {
        float3 lab = oklab(color);
        float hue = atan2(lab.z, lab.y) * 180 / M_PI_F;
        // Counted from red, as ColorWheel does.
        hue += hue < 29.23 ? 360 : 0;
        float amount = max(u.purple.x * within(hue, u.purple), u.green.x * within(hue, u.green));
        if (amount > 0) {
            int2 last = int2(source.get_width(), source.get_height()) - 1;
            float low = here.x, high = here.x;
            for (int y = -2; y <= 2; y++) {
                for (int x = -2; x <= 2; x++) {
                    float light = source.read(uint2(clamp(int2(position) + int2(x, y) * u.fringeStep, int2(0), last))).x;
                    low = min(low, light);
                    high = max(high, light);
                }
            }
            // In stops: these are square roots.
            float contrast = 2 * log2((high + 0.02) / (low + 0.02));
            color = fromOklab(float3(lab.x, lab.yz * (1 - amount * smoothstep(1.0, 2.5, contrast))));
        }
    }
    target.write(float4(color, here.a), position);
}
