#include "Common.h"

// How much of each mask lies on each pixel: a shape, and over it what was painted. Places are in units, of which the photo's
// long side has 10,000, so they mean the same at any size.

struct MaskPlace {
    /// 0: nothing but strokes, 1: a line, 2: an ellipse, 3: a picture.
    uint kind;
    uint isInverted;
    uint hasStrokes;
    /// Of a line: where it's full, and where it ends. Of an ellipse: its middle and its radii.
    float2 first;
    float2 second;
    /// The cosine and sine of its angle.
    float2 turn;
    /// The part of the way from its middle that's full.
    float inner;
};

struct WeightUniforms {
    /// Rendered pixels to source pixels, as the picture itself is cut out.
    float3x3 matrix;
    float2 sourceSize;
    int2 origin;
    float distortionK;
    /// Units for each source pixel.
    float unit;
    uint count;
};

/// From 1 to 0 over `half_` on both sides of `middle`.
static float falling(float x, float middle, float half_) { return 1 - smoothstep(middle - half_, middle + half_, x); }

constexpr sampler between(coord::normalized, address::clamp_to_edge, filter::linear);

/// The mean over a rendered pixel, which may lie over many of the picture's.
static float2 mean(texture2d<float> picture, float2 place, float2 across, float2 down) {
    float2 size = float2(picture.get_width(), picture.get_height());
    int steps = clamp(int(ceil(max(length(across * size), length(down * size)))), 1, 8);
    float2 sum = 0;
    for (int y = 0; y < steps; y++) {
        for (int x = 0; x < steps; x++) {
            float2 offset = (float2(x, y) + 0.5) / steps - 0.5;
            sum += picture.sample(between, place + offset.x * across + offset.y * down, level(0)).rg;
        }
    }
    return sum / (steps * steps);
}

kernel void mask_weights(texture2d_array<float, access::write> target [[texture(0)]], array<texture2d<float>, 8> layers [[texture(1)]],
                         array<texture2d<float>, 8> pictures [[texture(9)]], constant WeightUniforms &u [[buffer(0)]], constant MaskPlace *places [[buffer(1)]],
                         uint2 position [[thread_position_in_grid]]) {
    float2 pixel = float2(int2(position) + u.origin) + 0.5;
    float2 source = sourcePoint(pixel, u.matrix, u.sourceSize, u.distortionK);
    float2 across = sourcePoint(pixel + float2(1, 0), u.matrix, u.sourceSize, u.distortionK) - source;
    float2 down = sourcePoint(pixel + float2(0, 1), u.matrix, u.sourceSize, u.distortionK) - source;
    float2 point = source * u.unit, place = source / u.sourceSize;
    // How large this pixel is. No edge is sharper than that, or it would have steps.
    float side = u.unit * max(length(across), length(down));
    float weights[8] = {};
    for (uint index = 0; index < u.count; index++) {
        constant MaskPlace &mask = places[index];
        float weight = 0;
        switch (mask.kind) {
            case 1: {
                float2 way = mask.second - mask.first;
                float reach = length(way);
                weight = falling(dot(point - mask.first, way) / (reach * reach), 0.5, max(0.5, side / reach / 2));
                break;
            }
            case 2: {
                float2 offset = point - mask.first;
                float2 part = float2(dot(offset, mask.turn), dot(offset, float2(-mask.turn.y, mask.turn.x))) / mask.second;
                // 1 at the edge, and how fast it grows there.
                float away = length(part), slope = away > 1e-6 ? length(part / mask.second) / away : 0;
                weight = falling(away, (1 + mask.inner) / 2, max((1 - mask.inner) / 2, side * slope / 2));
                break;
            }
            case 3: weight = mean(pictures[index], place, across / u.sourceSize, down / u.sourceSize).r; break;
            default: break;
        }
        if (mask.isInverted) { weight = 1 - weight; }
        if (mask.hasStrokes) {
            float2 painted = mean(layers[index], place, across / u.sourceSize, down / u.sourceSize);
            weight = weight * painted.x + painted.y;
        }
        weights[index] = weight;
    }
    for (uint slice = 0; slice < target.get_array_size(); slice++) {
        target.write(float4(weights[slice * 4], weights[slice * 4 + 1], weights[slice * 4 + 2], weights[slice * 4 + 3]), position, slice);
    }
}

struct StrokePlace {
    /// Its points, among those of all strokes.
    uint first;
    uint count;
    uint isErasing;
    float radius;
    /// 0…1.
    float hardness;
    /// Everything it can change.
    float2 low;
    float2 high;
};

struct LayerUniforms {
    /// The photo's size in units.
    float2 size;
    uint count;
    uint hasSource;
};

static float toPiece(float2 point, float2 start, float2 end) {
    float2 way = end - start;
    float2 away = point - start - way * saturate(dot(point - start, way) / max(dot(way, way), 1e-6));
    return dot(away, away);
}

/// What's painted, as two numbers: how much of the shape is left, and what's added to that. So a shape can be moved under its
/// strokes. By the distance to the line rather than by dabs along it, which would show in a soft stroke.
kernel void mask_strokes(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]], constant LayerUniforms &u [[buffer(0)]],
                         constant StrokePlace *strokes [[buffer(1)]], constant float2 *points [[buffer(2)]], uint2 position [[thread_position_in_grid]]) {
    float2 step = u.size / float2(target.get_width(), target.get_height()), point = (float2(position) + 0.5) * step;
    float side = max(step.x, step.y);
    float2 value = u.hasSource ? source.read(position).rg : float2(1, 0);
    for (uint index = 0; index < u.count; index++) {
        constant StrokePlace &stroke = strokes[index];
        if (any(point < stroke.low - side) || any(point > stroke.high + side)) { continue; }
        float nearest = INFINITY;
        for (uint piece = 0; piece < max(1u, stroke.count - 1); piece++) {
            nearest = min(nearest, toPiece(point, points[stroke.first + piece], points[stroke.first + min(piece + 1, stroke.count - 1)]));
        }
        float cover = falling(sqrt(nearest) / stroke.radius, (1 + stroke.hardness) / 2, max((1 - stroke.hardness) / 2, side / stroke.radius / 2));
        value *= 1 - cover;
        if (!stroke.isErasing) { value.g += cover; }
        // As it would be kept, so that strokes drawn one by one give the same as all at once.
        value = round(value * 65535) / 65535;
    }
    target.write(float4(value, 0, 0), position);
}
