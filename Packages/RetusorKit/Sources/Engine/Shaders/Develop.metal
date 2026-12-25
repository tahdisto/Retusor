#include "Common.h"

struct FilmUniforms {
    /// The first log exposure of the curves, and how many of their points there are for each unit.
    float first;
    float step;
    float inhibition;
    uint isReversal;
    float3 most;
};

constant int curvePoints = 1024;

static float3 density(float3 logExposure, constant float3 *curve, constant FilmUniforms &u) {
    float3 place = clamp((logExposure - u.first) * u.step, 0.0, float(curvePoints - 1));
    int3 low = min(int3(place), curvePoints - 2);
    float3 from = float3(curve[low.x].r, curve[low.y].g, curve[low.z].b), to = float3(curve[low.x + 1].r, curve[low.y + 1].g, curve[low.z + 1].b);
    return mix(from, to, place - float3(low));
}

/// The film's curves. While the layers develop they hold each other back: each unit of density takes exposure from all.
kernel void develop(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> target [[texture(1)]],
                    constant FilmUniforms &u [[buffer(0)]], constant float3 *before [[buffer(1)]], constant float3 *after [[buffer(2)]],
                    uint2 position [[thread_position_in_grid]]) {
    float4 pixel = source.read(position);
    float3 logExposure = log10(max(pixel.rgb, 1e-5));
    float3 first = density(logExposure, before, u);
    float3 given = max(u.isReversal ? u.most - first : first, 0.0);
    logExposure -= u.inhibition * (given.r + given.g + given.b);
    target.write(float4(density(logExposure, after, u), pixel.a), position);
}
