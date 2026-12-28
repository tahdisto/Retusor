#include "Common.h"
#include "MaskedTone.h"

// Everything between cutting the picture out and the finishing touches: tone and color, effects, and the development into
// what a screen can show. It's one pass over the pixels, or two with a blur between them where something looks at the
// pixels around. Reading and writing the whole picture costs more than most of the arithmetic.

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
    uint vertical;
    int radius;
};

/// The mixer, vibrance and saturation, all by OKLab hue and chroma.
static float3 recolored(float3 color, thread const ToneUniforms &u, constant float4 *mixer) {
    float3 lab = oklab(color);
    float chroma = length(lab.yz);
    if (chroma < 1e-5) { return color; }
    // Chroma grows with the light; what counts as colorful doesn't.
    float relative = chroma / max(lab.x, 1e-3), hue = atan2(lab.z, lab.y), scale = 1;
    if (u.mixes) {
        float place = fract(hue / (2 * M_PI_F) + 1) * 360;
        int low = int(place) % 360;
        float4 change = mix(mixer[low], mixer[(low + 1) % 360], fract(place));
        // Nearly gray pixels have a hue by accident.
        float colorful = smoothstep(0.0, 0.08, relative);
        hue += change.x * colorful * M_PI_F / 180;
        scale *= 1 + change.y * (change.y > 0 ? 0.6 : 1);
        lab.x *= 1 + 0.25 * change.z * colorful;
    }
    if (u.vibrance != 0) {
        // Muted colors first, and skin less than the rest.
        float muted = 0.15 + 0.85 * exp(-relative * relative / (0.16 * 0.16));
        float fromSkin = abs(fract((hue - 0.96) / (2 * M_PI_F) + 0.5) - 0.5) * 2 * M_PI_F;
        scale *= max(0.0, 1 + u.vibrance * muted * (u.vibrance > 0 ? 1 - 0.5 * exp(-fromSkin * fromSkin / 0.08) : 0.9));
    }
    scale *= 1 + u.saturation;
    return fromOklab(float3(lab.x, chroma * scale * cos(hue), chroma * scale * sin(hue)));
}

/// Keeps small differences and holds back big ones, which are edges and would get halos.
static float softened(float x, float most) { return x / (1 + abs(x) / most); }

/// White balance, exposure, the tone sliders, the mixer, dehaze and clarity.
static float3 toned(float3 color, Surroundings surroundings, float3 gain, thread const ToneUniforms &t, float dehaze, float clarity, constant float4 *mixer) {
    color = max(color, 0.0);
    float before = stops(brightness(color));
    color = max(t.whiteBalance * color * exp2(t.gainWeight * gain), 0.0) * exp2(t.exposure);
    float p = stops(brightness(color)), change = toneMoved(p, surroundings.base + p - before, t) - p;
    color *= exp2(change);
    if (t.mixes || t.vibrance != 0 || t.saturation != 0) { color = max(recolored(color, t, mixer), 0.0); }
    if (dehaze != 0) {
        // Haze was measured before the tone sliders, so it's taken out as it was then.
        float moved = exp2(t.gainWeight * surroundings.gain + t.exposure + change);
        float3 was = color / moved;
        float haze = clamp(surroundings.haze, 0.0, 0.8);
        if (dehaze > 0) {
            float air = 0.9 * dehaze * haze;
            was = max(was - air, 0.0) / (1 - air);
        } else {
            was = mix(was, float3(0.8), -dehaze * (0.15 + 0.5 * haze));
        }
        color = was * moved;
    }
    return color * exp2(0.6 * clarity * softened(surroundings.detail, 1.5));
}

static float vignetteDistance(float2 position, constant EffectsUniforms &u) {
    float2 halfSize = u.cropSize / 2, fromCenter = abs(position - u.cropOrigin - halfSize);
    // Rounder than the frame is a circle, squarer is a rectangle with soft corners.
    float2 reach = mix(halfSize, float2(length(halfSize) / M_SQRT2_F), max(0.0, u.vignetteRoundness));
    float power = 2 + 6 * max(0.0, -u.vignetteRoundness);
    float2 part = pow(fromCenter / reach, power);
    return pow((part.x + part.y) / 2, 1 / power);
}

/// In stops. `here` is the pixel's brightness.
static float vignette(float here, uint2 position, constant EffectsUniforms &u) {
    if (u.vignette == 0) { return 0; }
    float amount = smoothstep(u.vignetteStart, u.vignetteEnd, vignetteDistance(float2(int2(position) + u.origin) + 0.5, u));
    if (u.vignette < 0) { amount *= 1 - u.vignetteHighlights * smoothstep(-2.0, 0.0, here); }
    return u.vignette * amount * (u.vignette < 0 ? 2 : 1.5);
}

/// All of it, when no pixel needs its neighbors.
kernel void look(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> around [[texture(1)]],
                 texture2d<float, access::write> target [[texture(2)]], texture2d<float, access::read> gains [[texture(4)]],
                 texture2d_array<float, access::read> weights [[texture(5)]], constant ToneUniforms &whole [[buffer(0)]], constant float4 *mixer [[buffer(1)]],
                 constant EffectsUniforms &u [[buffer(2)]], constant DevelopUniforms &development [[buffer(3)]], constant float *apple [[buffer(4)]],
                 constant Masked &m [[buffer(5)]], constant float4x4 *changes [[buffer(6)]], constant float3 *balances [[buffer(7)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    ToneUniforms t = whole;
    DevelopUniforms v = development;
    float dehaze = u.dehaze, clarity = u.clarity;
    float4x4 sliders;
    if (masked(int2(position), m, weights, changes, sliders)) {
        takeLight(t, sliders, m);
        takeColor(t, sliders, m, balances);
        if (v.encoding != 3) { develop(v, t, m); }
        dehaze = sliders[3].x;
        clarity = sliders[2].w;
    } else if (m.isUntouched) {
        target.write(pixel, position);
        return;
    }
    Surroundings surroundings(around.read(position));
    float3 gain = t.hasColorGain ? gains.read(position).rgb : float3(surroundings.gain);
    float3 color = toned(pixel.rgb, surroundings, gain, t, dehaze, clarity, mixer);
    color *= exp2(vignette(stops(brightness(color)), position, u));
    target.write(float4(developed(color, v, apple), pixel.a), position);
}

/// What comes before the blurs, and the brightness they're made of.
kernel void look_before(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> around [[texture(1)]],
                        texture2d<float, access::write> target [[texture(2)]], texture2d<float, access::write> light [[texture(3)]],
                        texture2d<float, access::read> gains [[texture(4)]], texture2d_array<float, access::read> weights [[texture(5)]],
                        constant ToneUniforms &whole [[buffer(0)]], constant float4 *mixer [[buffer(1)]], constant EffectsUniforms &u [[buffer(2)]],
                        constant DevelopUniforms &development [[buffer(3)]], constant float *apple [[buffer(4)]],
                        constant Masked &m [[buffer(5)]], constant float4x4 *changes [[buffer(6)]], constant float3 *balances [[buffer(7)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    ToneUniforms t = whole;
    float dehaze = u.dehaze, clarity = u.clarity;
    float4x4 sliders;
    bool isMasked = masked(int2(position), m, weights, changes, sliders);
    if (isMasked) {
        takeLight(t, sliders, m);
        takeColor(t, sliders, m, balances);
        dehaze = sliders[3].x;
        clarity = sliders[2].w;
    }
    Surroundings surroundings(around.read(position));
    float3 gain = t.hasColorGain ? gains.read(position).rgb : float3(surroundings.gain);
    float3 color = !isMasked && m.isUntouched ? pixel.rgb : toned(pixel.rgb, surroundings, gain, t, dehaze, clarity, mixer);
    light.write(float4(stops(brightness(color))), position);
    if (!isMasked && !m.isUntouched && m.count > 0 && m.isAlone) {
        DevelopUniforms v = development;
        color *= exp2(vignette(stops(brightness(color)), uint2(int2(position) - u.offset), u));
        color = developed(color, v, apple);
    }
    target.write(float4(color, pixel.a), position);
}

static float4 read(texture2d<float, access::read> source, int2 place, constant EffectsUniforms &u) {
    float4 value = source.read(uint2(place));
    return u.vertical ? value : value.rrrr;
}

/// Three blurs of brightness at once, one way.
kernel void look_blur(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                         constant EffectsUniforms &u [[buffer(0)]], constant float4 *weights [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    int2 last = int2(source.get_width(), source.get_height()) - 1, step = u.vertical ? int2(0, 1) : int2(1, 0);
    // Brightness comes in one channel; the blurs of it are three.
    float4 sum = read(source, int2(position), u) * weights[0];
    for (int offset = 1; offset <= u.radius; offset++) {
        float4 before = read(source, clamp(int2(position) - step * offset, int2(0), last), u);
        float4 after = read(source, clamp(int2(position) + step * offset, int2(0), last), u);
        sum += (before + after) * weights[offset];
    }
    target.write(sum, position);
}

/// What comes after them: texture, sharpening, the vignette and the development.
kernel void look_after(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> light [[texture(1)]],
                       texture2d<float, access::read> blurred [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                       texture2d_array<float, access::read> weights [[texture(4)]], constant EffectsUniforms &u [[buffer(0)]], constant DevelopUniforms &development [[buffer(1)]],
                       constant float *apple [[buffer(2)]], constant Masked &m [[buffer(3)]], constant float4x4 *changes [[buffer(4)]], uint2 position [[thread_position_in_grid]]) {
    int2 place = int2(position) + u.offset, last = int2(source.get_width(), source.get_height()) - 1;
    float4 pixel = source.read(uint2(place));
    float here = light.read(uint2(place)).r, mask = 1;
    float3 blur = blurred.read(uint2(place)).rgb;
    if (u.maskEdge > 0) {
        float left = blurred.read(uint2(clamp(place - int2(1, 0), int2(0), last))).g, right = blurred.read(uint2(clamp(place + int2(1, 0), int2(0), last))).g;
        float above = blurred.read(uint2(clamp(place - int2(0, 1), int2(0), last))).g, below = blurred.read(uint2(clamp(place + int2(0, 1), int2(0), last))).g;
        mask = smoothstep(0.3 * u.maskEdge, u.maskEdge, length(float2(right - left, below - above)) / 2 * u.scale);
    }
    if (u.showsMask) {
        target.write(float4(float3(mask), 1), position);
        return;
    }
    DevelopUniforms v = development;
    float texture = u.texture, sharpen = u.sharpen;
    float4x4 sliders;
    if (masked(place, m, weights, changes, sliders)) {
        ToneUniforms t = {};
        takeLight(t, sliders, m);
        if (v.encoding != 3) { develop(v, t, m); }
        texture = sliders[2].z;
        sharpen = sliders[3].y;
    } else if (m.count > 0 && m.isAlone) {
        target.write(pixel, position);
        return;
    }
    float change = 0.8 * texture * softened(blur.r - blur.g, 0.5) + 1.2 * sharpen * mask * softened(here - blur.b, 0.8) + vignette(here, position, u);
    target.write(float4(developed(pixel.rgb * exp2(change), v, apple), pixel.a), position);
}
