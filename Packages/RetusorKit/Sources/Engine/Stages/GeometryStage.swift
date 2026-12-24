import CoreGraphics
import Edits
import Metal
import simd

/// Cuts the picture out of the source: crop, turn, perspective, distortion and size in one resampling.
struct GeometryStage {
    private struct Uniforms {
        var matrix: simd_float3x3
        var sourceSize: SIMD2<Float>
        var partOrigin: SIMD2<Float>
        var partSize: SIMD2<Float>
        var origin: SIMD2<Int32>
        var distortionK: Float
        var hasAlpha: UInt32
        var exact: UInt32
        var clearsOutside: UInt32
    }

    private struct Key: Hashable {
        var geometry: GeometrySettings
        var distortion: Double
        var grid: GridRect
        var scale: Double
        var showsWholeFrame: Bool
    }

    func key(_ plan: RenderPlan, grid: GridRect) -> AnyHashable {
        Key(geometry: plan.settings.geometry, distortion: plan.settings.optics.distortion, grid: grid, scale: plan.scale,
            showsWholeFrame: plan.showsWholeFrame)
    }

    /// `source` is the photo itself, or a cleaned-up copy that may be smaller.
    func encode(_ source: MTLTexture, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let full = plan.source.size
        let size = SIMD2(Float(full.width), Float(full.height))
        let isExact = plan.scale == 1 && plan.transform.isRightAngled && source.width == full.width
        var matrix = plan.transform.matrix
        if isExact {
            // A crop that starts between two pixels starts at one of them, rather than blurring the whole photo.
            matrix.columns.2.x = matrix.columns.2.x.rounded(.down)
            matrix.columns.2.y = matrix.columns.2.y.rounded(.down)
        }
        let step = Float(1 / plan.scale)
        var uniforms = Uniforms(matrix: matrix * simd_float3x3(diagonal: SIMD3(step, step, 1)), sourceSize: size, partOrigin: .zero, partSize: size,
                                origin: SIMD2(Int32(grid.x), Int32(grid.y)), distortionK: plan.transform.distortionK,
                                hasAlpha: plan.source.hasAlpha ? 1 : 0, exact: isExact ? 1 : 0, clearsOutside: plan.showsWholeFrame ? 1 : 0)
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("geometry_color", on: encoder, textures: [source, color.texture], uniforms: uniforms, size: (grid.width, grid.height))
        var gain: PooledTexture?
        if let map = plan.source.gain {
            uniforms.exact = 0
            let cut = try gpu.pool.texture(grid.width, grid.height, .r16Float)
            try gpu.run("geometry_gain", on: encoder, textures: [map, cut.texture], uniforms: uniforms, size: (grid.width, grid.height))
            gain = cut
        }
        return StageImage(color: color, gain: gain, grid: grid)
    }
}
