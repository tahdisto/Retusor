import Edits
import Foundation
import Metal
import simd

/// The curve and color grading, on the finished tones. Over them, to see where it is, a mask. And then the background goes, so that
/// the subject looks as it did with it.
struct FinishStage: RenderStage {
    let stage = Stage.finish

    private struct Uniforms {
        var shadows: SIMD4<Float>
        var midtones: SIMD4<Float>
        var highlights: SIMD4<Float>
        var balance: Float
        var hasCurve: UInt32
        var hasGrading: UInt32
        var mask: Int32 = -1
        var offset = SIMD2<Int32>.zero
        var matrix: simd_float3x3
        var sourceSize: SIMD2<Float>
        var origin: SIMD2<Int32>
        var distortionK: Float
        var hasCutout: UInt32
    }

    private struct Key: Hashable {
        var curve: CurveSettings?
        var grading: GradingSettings?
        var mask: Mask?
        var cutout: FoundMask?
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        let curve = plan.settings.curve, grading = plan.settings.grading, cutout = plan.settings.cutout
        let shown = plan.masks.first { $0.id == plan.shownMask }
        guard curve.adjusts || grading.adjusts || shown != nil || cutout != nil, !plan.showsSharpenMask else { return nil }
        return Key(curve: curve.adjusts ? curve : nil, grading: grading.adjusts ? grading : nil, mask: shown, cutout: cutout)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let curve = plan.settings.curve, grading = plan.settings.grading, size = plan.source.size
        let cutout = try plan.settings.cutout.map { try gpu.masks.picture($0, of: plan.source.photo, gpu: gpu) }
        func wheel(_ wheel: GradeWheel) -> SIMD4<Float> {
            let hue = ColorWheel.even(wheel.hue) * .pi / 180, amount = wheel.saturation / 100 * 0.1
            return SIMD4(Float(cos(hue) * amount), Float(sin(hue) * amount), Float(wheel.luminance / 100 * 0.3), 0)
        }
        var uniforms = Uniforms(shadows: wheel(grading.shadows), midtones: wheel(grading.midtones), highlights: wheel(grading.highlights),
                                balance: Float(exp2(-grading.balance / 100)), hasCurve: curve.adjusts ? 1 : 0, hasGrading: grading.adjusts ? 1 : 0,
                                matrix: plan.sourceMatrix, sourceSize: SIMD2(Float(size.width), Float(size.height)), origin: SIMD2(Int32(grid.x), Int32(grid.y)),
                                distortionK: plan.transform.distortionK, hasCutout: cutout == nil ? 0 : 1)
        var weights: MaskWeights.Weights?
        if plan.masks.contains(where: { $0.id == plan.shownMask }) {
            weights = try gpu.masks.weights(plan, grid: grid, gpu: gpu, encoder: encoder)
            if let weights, let index = weights.masks.firstIndex(where: { $0.id == plan.shownMask }) { (uniforms.mask, uniforms.offset) = (Int32(index), weights.offset) }
        }
        let tables = curve.tables(count: 1024)
        let table = try gpu.buffer((0..<1024).map { SIMD4(tables.red[$0], tables.green[$0], tables.blue[$0], 0) })
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("finish", on: encoder, textures: [input.color.texture, color.texture, weights?.texture.texture, cutout], buffers: [table], uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
