#include "Common.h"
#include "MaskedTone.h"

struct PrintUniforms {
    /// Where the film's table begins, and how much density each of the two covers.
    float filmFirst;
    float filmRange;
    float paperRange;
    float paperFirst;
    float paperStep;
    /// None when the film itself is looked at.
    int paperPoints;
};

struct GrainUniforms {
    int2 offset;
    uint hasGrain;
    float slope;
    float toe;
    float step;
};

constant int tonePoints = 128;

/// What GrainTone has for a density of each layer.
static float3 toneAt(float3 density, constant float4 *tone, constant GrainUniforms &g) {
    float3 place = clamp(density * g.step, 0.0, float(tonePoints - 1));
    int3 low = min(int3(place), tonePoints - 2);
    return mix(float3(tone[low.x].r, tone[low.y].g, tone[low.z].b), float3(tone[low.x + 1].r, tone[low.y + 1].g, tone[low.z + 1].b), place - float3(low));
}

struct TableUniforms {
    float first;
    float range;
    /// Whether it holds logarithms of light, or cube roots of color, which is close to how the eye sees steps.
    uint isLogarithm;
};

constant int waves = 41;

/// The light that gets through dyes of every density, added up over all wavelengths. Its logarithm hardly bends, so few
/// points are enough; what bends, the paper's curve, comes between the two tables.
kernel void print_table(texture3d<float, access::write> table [[texture(0)]], constant TableUniforms &u [[buffer(0)]], constant float4 *dyes [[buffer(1)]],
                        constant float4 *light [[buffer(2)]], uint3 position [[thread_position_in_grid]]) {
    float3 density = u.first + float3(position) / (table.get_width() - 1) * u.range, sum = 0;
    for (int wave = 0; wave < waves; wave++) { sum += exp2(-dot(density, dyes[wave].rgb) * 3.32192809) * light[wave].rgb; }
    table.write(float4(u.isLogarithm ? log10(max(sum, 1e-5)) : pow(max(sum, 0.0), 1.0 / 3), 1), position);
}

/// A color of the table, between the four of its points around the density. Between all eight, gray would take on the colors
/// next to it.
static float3 looked(texture3d<float, access::read> table, float3 place) {
    int last = table.get_width() - 1;
    place = clamp(place * last, 0.0, float(last));
    int3 low = min(int3(place), last - 1);
    float3 part = place - float3(low);
    // From one corner to the opposite one, first along the axis with the largest part.
    int3 first = part.x >= part.y ? (part.x >= part.z ? int3(1, 0, 0) : int3(0, 0, 1)) : (part.y >= part.z ? int3(0, 1, 0) : int3(0, 0, 1));
    int3 least = part.x < part.y ? (part.x < part.z ? int3(1, 0, 0) : int3(0, 0, 1)) : (part.y < part.z ? int3(0, 1, 0) : int3(0, 0, 1));
    float most = max3(part.x, part.y, part.z), fewest = min3(part.x, part.y, part.z), between = part.x + part.y + part.z - most - fewest;
    return table.read(uint3(low)).rgb * (1 - most) + table.read(uint3(low + first)).rgb * (most - between)
        + table.read(uint3(low + 1 - least)).rgb * (between - fewest) + table.read(uint3(low + 1)).rgb * fewest;
}

kernel void print_film(texture2d<float, access::read> source [[texture(0)]], texture3d<float, access::read> film [[texture(1)]],
                       texture3d<float, access::read> paper [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                       texture2d<float, access::read> grain [[texture(4)]], constant PrintUniforms &u [[buffer(0)]], constant float3 *curves [[buffer(1)]],
                       constant GrainUniforms &g [[buffer(2)]], constant float4 *tone [[buffer(3)]], uint2 position [[thread_position_in_grid]]) {
    uint2 place = uint2(int2(position) + g.offset);
    float4 pixel = source.read(place);
    float3 shift = 0;
    if (g.hasGrain) {
        shift = toneAt(pixel.rgb, tone, g);
        pixel.rgb += grain.read(place).rgb * toneAt(pixel.rgb, tone + tonePoints, g);
    }
    float3 color = looked(film, (pixel.rgb - u.filmFirst) / u.filmRange);
    // The table has logarithms of light, or cube roots of it.
    if (g.hasGrain) { color = u.paperPoints > 0 ? color + shift : color * exp2(shift * 1.10730936); }
    if (u.paperPoints > 0) {
        float3 at = clamp((color - u.paperFirst) * u.paperStep, 0.0, float(u.paperPoints - 1));
        int3 low = min(int3(at), u.paperPoints - 2);
        float3 from = float3(curves[low.x].r, curves[low.y].g, curves[low.z].b), to = float3(curves[low.x + 1].r, curves[low.y + 1].g, curves[low.z + 1].b);
        color = looked(paper, mix(from, to, at - float3(low)) / u.paperRange);
    }
    // Paper has nothing brighter than its white.
    target.write(float4(saturate(color * color * color), pixel.a), position);
}

/// The picture without a film: the light that would leave the density its crystals have, developed the usual way.
kernel void print_light(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                        texture2d<float, access::read> grain [[texture(2)]], texture2d_array<float, access::read> weights [[texture(3)]],
                        constant DevelopUniforms &development [[buffer(0)]], constant float *apple [[buffer(1)]], constant GrainUniforms &g [[buffer(2)]],
                        constant float4 *tone [[buffer(3)]], constant Masked &m [[buffer(4)]], constant float4x4 *changes [[buffer(5)]], uint2 position [[thread_position_in_grid]]) {
    uint2 place = uint2(int2(position) + g.offset);
    float4 pixel = source.read(place);
    DevelopUniforms u = development;
    float4x4 sliders;
    if (masked(int2(position), m, weights, changes, sliders)) {
        ToneUniforms t = {};
        takeLight(t, sliders, m);
        develop(u, t, m);
    }
    if (g.hasGrain) {
        float3 light = max(pixel.rgb, 0.0), spread = toneAt(g.slope * log10(1 + light / g.toe), tone, g);
        // Nothing is brighter than white, so toward it there's less and less for crystals to do, as on a print.
        float3 room = g.slope * max(log10((u.white + g.toe) / (light + g.toe)), 0.0), part = min(room / max(2 * spread, 1e-6), 1.0);
        // Uneven density lets more light through than its mean does. Taking that off keeps the tone.
        float3 even = part * spread, change = part * grain.read(place).rgb - 1.15129255 / g.slope * even * even;
        pixel.rgb = max((light + g.toe) * exp2(change / g.slope * 3.32192809) - g.toe, 0.0);
    }
    target.write(float4(developed(pixel.rgb, u, apple), pixel.a), position);
}
