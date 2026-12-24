import Metal

/// What the brightness around each part of the photo is, without blurring across edges.
///
/// Made once for a photo from a copy up to 1024 pixels: a guided filter, kept as its coefficients so that applying them
/// to the full-size photo follows its edges exactly.
struct LocalLuminance {
    static let side = 1024

    private struct Uniforms {
        var radius: Int32
        var vertical: UInt32
        var level: Float
    }

    /// Red and green: slope and offset from a pixel's brightness to its surroundings'. Blue and alpha: the same for haze.
    static func encode(_ source: SourceImage, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> PooledTexture {
        let full = source.size
        let shrink = max(1, Double(full.longSide) / Double(side))
        let size = (width: max(1, Int((Double(full.width) / shrink).rounded())), height: max(1, Int((Double(full.height) / shrink).rounded())))
        let radius = Int32(max(2, max(size.width, size.height) / 50))
        // Squares of stops need more than half precision.
        func texture() throws -> PooledTexture { try gpu.pool.texture(size.width, size.height, .rgba32Float) }
        func bothWays(_ name: String, _ input: PooledTexture, _ radius: Int32) throws -> PooledTexture {
            let across = try texture(), down = try texture()
            try gpu.run(name, on: encoder, textures: [input.texture, across.texture], uniforms: Uniforms(radius: radius, vertical: 0, level: 0), size: size)
            try gpu.run(name, on: encoder, textures: [across.texture, down.texture], uniforms: Uniforms(radius: radius, vertical: 1, level: 0), size: size)
            return down
        }
        func blurred(_ input: PooledTexture) throws -> PooledTexture { try bothWays("local_blur", input, radius) }
        let moments = try texture(), slopes = try texture()
        let level = Float(max(0, log2(shrink)))
        try gpu.run("local_moments", on: encoder, textures: [source.color, moments.texture], uniforms: Uniforms(radius: radius, vertical: 0, level: level), size: size)
        try gpu.run("local_slopes", on: encoder, textures: [try blurred(try bothWays("local_least", moments, max(1, radius / 2))).texture, slopes.texture], uniforms: Uniforms(radius: radius, vertical: 0, level: 0), size: size)
        let smooth = try blurred(slopes), result = try gpu.pool.texture(size.width, size.height)
        try gpu.run("copy_texture", on: encoder, textures: [smooth.texture, result.texture], uniforms: UInt32(0), size: size)
        return result
    }
}
