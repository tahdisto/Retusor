#include "Common.h"
#include "Tones.h"

struct PrintUniforms {
    /// The highest density each table goes to.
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
};

struct TableUniforms {
    float range;
    /// Whether it holds logarithms of light, or cube roots of color, which is close to how the eye sees steps.
    uint isLogarithm;
};

constant int waves = 41;

/// The light that gets through dyes of every density, added up over all wavelengths. Its logarithm hardly bends, so few
/// points are enough; what bends, the paper's curve, comes between the two tables.
kernel void print_table(texture3d<float, access::write> table [[texture(0)]], constant TableUniforms &u [[buffer(0)]], constant float4 *dyes [[buffer(1)]],
                        constant float4 *light [[buffer(2)]], uint3 position [[thread_position_in_grid]]) {
    float3 density = float3(position) / (table.get_width() - 1) * u.range, sum = 0;
    for (int wave = 0; wave < waves; wave++) { sum += exp2(-max(dot(density, dyes[wave].rgb), 0.0) * 3.32192809) * light[wave].rgb; }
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
                       constant GrainUniforms &g [[buffer(2)]], uint2 position [[thread_position_in_grid]]) {
    uint2 place = uint2(int2(position) + g.offset);
    float4 pixel = source.read(place);
    if (g.hasGrain) { pixel.rgb += grain.read(place).rgb; }
    float3 color = looked(film, pixel.rgb / u.filmRange);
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
                        texture2d<float, access::read> grain [[texture(2)]], constant DevelopUniforms &u [[buffer(0)]], constant float *apple [[buffer(1)]],
                        constant GrainUniforms &g [[buffer(2)]], uint2 position [[thread_position_in_grid]]) {
    uint2 place = uint2(int2(position) + g.offset);
    float4 pixel = source.read(place);
    if (g.hasGrain) { pixel.rgb = max((pixel.rgb + g.toe) * exp2(grain.read(place).rgb / g.slope * 3.32192809) - g.toe, 0.0); }
    target.write(float4(developed(pixel.rgb, u, apple), pixel.a), position);
}
