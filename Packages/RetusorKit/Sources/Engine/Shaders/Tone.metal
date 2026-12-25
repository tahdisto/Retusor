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
    float vibrance;
    float saturation;
    uint mixes;
    uint tellsMoved;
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

/// The mixer, vibrance and saturation, all by OKLab hue and chroma.
static float3 recolored(float3 color, constant ToneUniforms &u, constant float4 *mixer) {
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

kernel void tone(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::read> around [[texture(1)]],
                 texture2d<float, access::write> target [[texture(2)]], texture2d<float, access::write> moved [[texture(3)]], constant ToneUniforms &u [[buffer(0)]],
                 constant float4 *mixer [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    Surroundings surroundings(around.read(position));
    float3 color = max(pixel.rgb, 0.0);
    float before = stops(brightness(color));
    color = max(u.whiteBalance * color * exp2(u.gainWeight * surroundings.gain), 0.0) * exp2(u.exposure);
    float p = stops(brightness(color));
    float change = toneMoved(p, surroundings.base + p - before, u) - p;
    color *= exp2(change);
    if (u.tellsMoved) { moved.write(float4(u.gainWeight * surroundings.gain + u.exposure + change), position); }
    if (u.mixes || u.vibrance != 0 || u.saturation != 0) { color = recolored(color, u, mixer); }
    target.write(float4(color, pixel.a), position);
}
