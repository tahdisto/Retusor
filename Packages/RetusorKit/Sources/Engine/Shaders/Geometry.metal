#include "Common.h"

struct GeometryUniforms {
    /// Rendered pixels, from the picture's top left, to source pixels with the distortion taken out.
    float3x3 matrix;
    float2 sourceSize;
    /// The part of the source the texture holds.
    float2 partOrigin;
    float2 partSize;
    int2 origin;
    float distortionK;
    uint hasAlpha;
    /// Pixels land on pixels, so nothing is resampled.
    uint exact;
    /// Clears what lies outside the photo instead of repeating its edge.
    uint clearsOutside;
    uint hasGain;
    /// How much larger the lens drew red and blue.
    float2 aberration;
};

constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

static float2 sourcePoint(float2 pixel, constant GeometryUniforms &u) {
    float3 mapped = u.matrix * float3(pixel, 1);
    // Past the horizon there's nothing to see.
    if (mapped.z <= 1e-6) { return float2(-1e6); }
    float2 point = mapped.xy / mapped.z;
    if (u.distortionK == 0) { return point; }
    float2 center = u.sourceSize / 2, offset = point - center;
    return center + offset * (1 + u.distortionK * dot(offset, offset) / dot(center, center));
}

/// Catmull–Rom, kept within the four nearest pixels so a lamp gets no dark ring.
static float4 bicubic(texture2d<float> source, float2 point) {
    float2 corner = floor(point - 0.5), t = point - 0.5 - corner;
    float2 w0 = t * (-0.5 + t * (1 - 0.5 * t)), w1 = 1 + t * t * (-2.5 + 1.5 * t);
    float2 w2 = t * (0.5 + t * (2 - 1.5 * t)), w3 = t * t * (-0.5 + 0.5 * t);
    float4 across = float4(w0.x, w1.x, w2.x, w3.x), down = float4(w0.y, w1.y, w2.y, w3.y);
    int2 last = int2(source.get_width(), source.get_height()) - 1;
    float4 sum = 0, low = INFINITY, high = -INFINITY;
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            float4 value = source.read(uint2(clamp(int2(corner) + int2(x, y) - 1, int2(0), last)));
            sum += value * across[x] * down[y];
            if ((x == 1 || x == 2) && (y == 1 || y == 2)) { low = min(low, value); high = max(high, value); }
        }
    }
    return clamp(sum, low, high);
}

/// How many times the picture is halved at this pixel: 0 where one rendered pixel covers one of the source's.
static float levelOfDetail(float2 pixel, float2 point, constant GeometryUniforms &u) {
    float2 across = sourcePoint(pixel + float2(1, 0), u) - point, down = sourcePoint(pixel + float2(0, 1), u) - point;
    return max(0.0, 0.5 * log2(max(dot(across, across), dot(down, down))));
}

static float4 sampleSource(texture2d<float> source, float2 point, float level, constant GeometryUniforms &u) {
    // A smaller texture stands in for the source when it's already been made at the size it's shown.
    float2 ratio = float2(source.get_width(), source.get_height()) / u.partSize;
    float2 inside = point - u.partOrigin;
    // Half a level sharper than it takes to have none of the detail that's too fine for the screen: with it all gone, a lot
    // of what isn't too fine goes too.
    level = max(0.0, level + log2(ratio.x) - 0.5);
    if (level >= 1 && source.get_num_mip_levels() > 1) { return source.sample(smooth, inside / u.partSize, metal::level(level)); }
    float4 sharp = bicubic(source, inside * ratio);
    if (level <= 0.001) { return sharp; }
    float4 soft;
    if (source.get_num_mip_levels() > 1) {
        soft = source.sample(smooth, inside / u.partSize, metal::level(1));
    } else {
        // No smaller copy to read, so the four pixels around stand in for it.
        float2 texel = 0.5 / float2(source.get_width(), source.get_height());
        soft = (source.sample(smooth, inside / u.partSize - texel) + source.sample(smooth, inside / u.partSize + texel)
                + source.sample(smooth, inside / u.partSize + float2(texel.x, -texel.y)) + source.sample(smooth, inside / u.partSize + float2(-texel.x, texel.y))) / 4;
    }
    return mix(sharp, soft, min(level, 1.0));
}

kernel void geometry_color(texture2d<float> source [[texture(0)]], texture2d<float> local [[texture(1)]],
                           texture2d<float> gain [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                           texture2d<float, access::write> surroundings [[texture(4)]],
                           constant GeometryUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
    float2 pixel = float2(int2(position) + u.origin) + 0.5;
    float2 point = sourcePoint(pixel, u);
    float4 color;
    float level = levelOfDetail(pixel, point, u);
    if (u.exact) {
        int2 last = int2(source.get_width(), source.get_height()) - 1;
        color = source.read(uint2(clamp(int2(floor(point - u.partOrigin)), int2(0), last)));
    } else {
        color = sampleSource(source, point, level, u);
        if (any(u.aberration != 1)) {
            float2 center = u.sourceSize / 2;
            color.r = sampleSource(source, center + (point - center) * u.aberration.x, level, u).r;
            color.b = sampleSource(source, center + (point - center) * u.aberration.y, level, u).b;
        }
    }
    if (u.hasAlpha) { color.rgb = color.a > 0 ? color.rgb / color.a : 0; } else { color.a = 1; }
    if (u.clearsOutside) {
        // Smooth edges: how much of the pixel the photo covers.
        float2 edge = min(point, u.sourceSize - point) / exp2(level);
        color.a *= saturate(min(edge.x, edge.y) + 0.5);
    }
    target.write(color, position);

    float2 place = point / u.sourceSize;
    float4 line = local.sample(smooth, place, metal::level(0));
    float light = stops(brightness(max(color.rgb, 0.0)));
    float base = line.x * light + line.y;
    float added = u.hasGain ? gain.sample(smooth, place, metal::level(max(0.0, level + log2(gain.get_width() / u.sourceSize.x)))).r : 0;
    surroundings.write(float4(base, added, max(0.0, line.z * light + line.w), light - base), position);
}
