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
        var hasGain: UInt32
        var hasColorGain: UInt32
        var aberration: SIMD2<Float>
        var most: Float
    }

    private struct Key: Hashable {
        var geometry: GeometrySettings
        var distortion: Double
        var grid: GridRect
        var scale: Double
        var showsWholeFrame: Bool
        var removesAberration: Bool
        var findsLamps: Bool
    }

    private static func findsLamps(_ plan: RenderPlan) -> Bool { plan.emulsion?.halation != nil }

    func key(_ plan: RenderPlan, grid: GridRect) -> AnyHashable {
        Key(geometry: plan.settings.geometry, distortion: plan.settings.optics.distortion, grid: grid, scale: plan.scale,
            showsWholeFrame: plan.showsWholeFrame, removesAberration: plan.settings.optics.removeChromaticAberration, findsLamps: Self.findsLamps(plan))
    }

    /// `part` is the photo itself, or a cleaned-up piece of it that may be smaller.
    func encode(_ part: SourcePart, local: MTLTexture, aberration: ChromaticAberration, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let full = plan.source.size
        let size = SIMD2(Float(full.width), Float(full.height))
        let isAligned = plan.scale == 1 && plan.transform.isRightAngled
        let isExact = isAligned && Double(part.texture.width) == part.rect.width && aberration == .none
        var matrix = plan.transform.matrix
        if isAligned {
            // A crop that starts between two pixels starts at one of them, rather than blurring the whole photo.
            matrix.columns.2.x = matrix.columns.2.x.rounded(.down)
            matrix.columns.2.y = matrix.columns.2.y.rounded(.down)
        }
        let step = Float(1 / plan.scale)
        let uniforms = Uniforms(matrix: matrix * simd_float3x3(diagonal: SIMD3(step, step, 1)), sourceSize: size,
                                partOrigin: SIMD2(Float(part.rect.minX), Float(part.rect.minY)), partSize: SIMD2(Float(part.rect.width), Float(part.rect.height)),
                                origin: SIMD2(Int32(grid.x), Int32(grid.y)), distortionK: plan.transform.distortionK,
                                hasAlpha: plan.source.hasAlpha ? 1 : 0, exact: isExact ? 1 : 0, clearsOutside: plan.showsWholeFrame ? 1 : 0,
                                hasGain: plan.source.gain == nil ? 0 : 1, hasColorGain: plan.source.colorGain == nil ? 0 : 1,
                                aberration: SIMD2(aberration.red, aberration.blue), most: Self.findsLamps(plan) ? plan.source.most : 0)
        let color = try gpu.pool.texture(grid.width, grid.height), surroundings = try gpu.pool.texture(grid.width, grid.height)
        let colorGain = plan.source.colorGain == nil ? nil : try gpu.pool.texture(grid.width, grid.height)
        let bright = Self.findsLamps(plan) ? try gpu.pool.texture(grid.width, grid.height) : nil
        try gpu.run("geometry_color", on: encoder,
                    textures: [part.texture, local, plan.source.gain ?? local, color.texture, surroundings.texture, plan.source.colorGain, colorGain?.texture, plan.source.color, bright?.texture],
                    uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: surroundings, colorGain: colorGain, grid: grid, cut: CutPicture(color: color, surroundings: surroundings, bright: bright, grid: grid))
    }
}
