#include "Common.h"

struct DevelopUniforms {
    float white;
    float peak;
    uint encoding;
    float steepness;
    float half_;
    float top;
};

/// Leaves tones alone up to a knee and bends the rest so that `white` lands on `peak`.
static float3 rolledOff(float3 x, float white, float peak) {
    if (white <= peak) { return min(x, peak); }
    x /= peak;
    white /= peak;
    float knee = 1 - 0.3 * (1 - 1 / white);
    float3 z = max(x - knee, 0.0) / (1 - knee);
    float m = (white - knee) / (1 - knee);
    return select(min(knee + (1 - knee) * z * (1 + z / (m * m)) / (1 + z), 1.0), x, x <= knee) * peak;
}

static float3 curve(float3 x, constant DevelopUniforms &u, constant float *apple) {
    switch (u.encoding) {
        case 0: return rolledOff(x, u.white, u.peak);
        case 1: {
            float3 power = pow(x, u.steepness);
            return min(u.top * power / (power + u.half_), u.peak);
        }
        default: {
            float3 light = rolledOff(x, u.white, u.peak);
            float3 place = sqrt(saturate(light)) * 63;
            int3 low = min(int3(place), 62);
            float3 from = float3(apple[low.x], apple[low.y], apple[low.z]), to = float3(apple[low.x + 1], apple[low.y + 1], apple[low.z + 1]);
            // The curve ends at white. What's brighter goes on as it is.
            return mix(from, to, place - float3(low)) + max(light - 1, 0.0);
        }
    }
}

kernel void develop(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                    constant DevelopUniforms &u [[buffer(0)]], constant float *apple [[buffer(1)]], uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 color = clamp(pixel.rgb, 0.0, 65504.0);
    float3 each = curve(color, u, apple);
    if (u.encoding != 2) {
        // Bending each channel by itself pales a bright color toward white and shifts its hue; bending all by the
        // brightest one does neither. Halfway looks like light.
        float brightest = max3(color.r, color.g, color.b);
        if (brightest > 0) { each = mix(each, color * (curve(float3(brightest), u, apple).r / brightest), 0.5); }
    }
    target.write(float4(clamp(each, 0.0, u.peak), pixel.a), position);
}
