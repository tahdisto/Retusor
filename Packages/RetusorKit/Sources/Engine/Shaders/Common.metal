#include <metal_stdlib>
using namespace metal;

/// Copies a texture as it is.
kernel void copy_texture(texture2d<half, access::read> source [[texture(0)]],
                         texture2d<half, access::write> target [[texture(1)]],
                         uint2 position [[thread_position_in_grid]]) {
    target.write(source.read(position), position);
}
