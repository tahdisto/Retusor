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
    uint hasColorGain;
    /// How much larger the lens drew red and blue.
    float2 aberration;
    /// As bright as the camera could tell, where halation asks what was brighter. 0 when nothing does.
    float most;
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
            // Not one that hardly counts, which rounding could put on either side.
            if (across[x] > 0.001 && down[y] > 0.001) { low = min(low, value); high = max(high, value); }
        }
    }
    return clamp(sum, low, high);
}

/// The same curve stretched over all the pixels that go into this one, read from a halving that's still well larger: the
/// halvings themselves are soft and yet let patterns through. It keeps the detail the screen can show, and what's finer
/// leaves no pattern of its own.
static float4 shrunk(texture2d<float> source, float2 point, float level) {
    uint halving = min(uint(max(0.0, level - 0.5)), source.get_num_mip_levels() - 1);
    float stretch = min(exp2(level - halving), 2.9);
    int2 size = int2(source.get_width(halving), source.get_height(halving));
    point *= float2(size) / float2(source.get_width(), source.get_height());
    // At most twelve pixels each way.
    int2 first = int2(floor(point - 0.5 - 2 * stretch)) + 1;
    float across[12], down[12];
    for (int index = 0; index < 12; index++) {
        float2 away = abs(float2(first + index) + 0.5 - point) / stretch;
        float2 inner = 1 + away * away * (1.5 * away - 2.5), outer = 2 + away * (-4 + away * (2.5 - 0.5 * away));
        float2 weight = select(select(float2(0), outer, away < 2), inner, away < 1);
        across[index] = weight.x;
        down[index] = weight.y;
    }
    float4 sum = 0, low = INFINITY, high = -INFINITY;
    float total = 0;
    for (int y = 0; y < 12; y++) {
        if (down[y] == 0) { continue; }
        for (int x = 0; x < 12; x++) {
            if (across[x] == 0) { continue; }
            float weight = across[x] * down[y];
            float4 value = source.read(uint2(clamp(first + int2(x, y), int2(0), size - 1)), halving);
            sum += value * weight;
            total += weight;
            // Only those in the middle say how bright it may be, so a lamp gets no dark ring. Not the ones at the very end of
            // it, which rounding could put on either side.
            if (across[x] > 0.001 && down[y] > 0.001) {
                low = min(low, value);
                high = max(high, value);
            }
        }
    }
    return clamp(sum / total, low, high);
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
    level = max(0.0, level + log2(ratio.x));
    return level > 0.001 ? shrunk(source, inside * ratio, level) : bicubic(source, inside * ratio);
}

/// What's around a clear place, for the stages that look at a pixel's neighbors: clear isn't black.
static float3 nearby(texture2d<float> whole, float2 place, float level) {
    float4 sum = 0;
    for (float halving = level + 1; halving < whole.get_num_mip_levels() && sum.a < 0.5; halving++) { sum += whole.sample(smooth, place, metal::level(halving)) * (1 - sum.a); }
    return sum.a > 0 ? sum.rgb / sum.a : 0;
}

/// Of the photo's own pixels under this one: the share the camera clipped, and in stops how much brighter they are together
/// with the gain map. In a smaller picture a lamp's edge is mixed with the dark beside it, and neither can be told anymore.
static float2 lamps(texture2d<float> whole, texture2d<float> gain, float2 point, float level, constant GeometryUniforms &u) {
    // At most sixteen pixels each way.
    uint halving = min(uint(max(0.0, floor(level) - 3)), whole.get_num_mip_levels() - 1);
    float2 size = float2(whole.get_width(halving), whole.get_height(halving)), ratio = size / u.sourceSize;
    float2 half_ = max(0.5, min(exp2(level) * ratio, 16.0) / 2), low = point * ratio - half_, high = low + 2 * half_;
    float share = 0, area = 0, plain = 1e-6, lit = 1e-6;
    float gainLevel = u.hasGain ? max(0.0, float(halving) + log2(gain.get_width() / u.sourceSize.x)) : 0;
    for (float y = floor(low.y); y < high.y; y++) {
        for (float x = floor(low.x); x < high.x; x++) {
            float2 pixel = float2(x, y), part = min(pixel + 1, high) - max(pixel, low), inside = clamp(pixel, 0.0, size - 1);
            float4 color = whole.read(uint2(inside), halving);
            float weight = part.x * part.y, light = max3(color.r, color.g, color.b);
            area += weight;
            share += weight * color.a * smoothstep(0.9, 1.0, light / max(color.a, 1e-4) / u.most);
            if (u.hasGain) {
                plain += weight * light;
                lit += weight * light * exp2(gain.sample(smooth, (inside + 0.5) / size, metal::level(gainLevel)).r);
            }
        }
    }
    return float2(share / area, log2(lit / plain));
}

kernel void geometry_color(texture2d<float> source [[texture(0)]], texture2d<float> local [[texture(1)]],
                           texture2d<float> gain [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                           texture2d<float, access::write> surroundings [[texture(4)]], texture2d<float> colorGain [[texture(5)]],
                           texture2d<float, access::write> gains [[texture(6)]], texture2d<float> whole [[texture(7)]],
                           texture2d<float, access::write> bright [[texture(8)]], constant GeometryUniforms &u [[buffer(0)]], uint2 position [[thread_position_in_grid]]) {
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
    if (u.hasAlpha) { color.rgb = color.a > 0.001 ? color.rgb / color.a : nearby(whole, point / u.sourceSize, level); } else { color.a = 1; }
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
    if (u.hasColorGain) { gains.write(colorGain.sample(smooth, place, metal::level(max(0.0, level + log2(colorGain.get_width() / u.sourceSize.x)))), position); }
    if (u.most > 0) { bright.write(float4(lamps(whole, gain, point, level, u), 0, 0), position); }
    surroundings.write(float4(base, added, max(0.0, line.z * light + line.w), light - base), position);
}
