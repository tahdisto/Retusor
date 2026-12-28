import Edits
import Foundation
import Metal
import simd

/// The curve and color grading, on the finished tones. Over them, to see where it is, a mask. And then the background goes, so that
/// the subject looks as it did with it, except at its edge, which is part background: it gets the subject's color.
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
        var margin: SIMD2<Int32>
        var reach: Float
    }

    private struct CutoutUniforms {
        var matrix: simd_float3x3
        var sourceSize: SIMD2<Float>
        var origin: SIMD2<Int32>
        var distortionK: Float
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

    /// How far around a pixel the subject's color is looked for: about as far as its mask is soft. In a small picture it's the
    /// next pixel.
    private func reach(_ plan: RenderPlan) -> Double {
        plan.settings.cutout.map { max(1, 3 * Double(plan.source.size.longSide) / Double($0.size.longSide) * plan.scale) } ?? 0
    }

    func margin(_ plan: RenderPlan) -> Int {
        let reach = reach(plan)
        // It takes five steps of half of that to each side, and reads between pixels.
        return reach > 0 ? Int((2.5 * reach).rounded(.up)) + 1 : 0
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let curve = plan.settings.curve, grading = plan.settings.grading, size = plan.source.size
        var share: PooledTexture?
        if let cutout = plan.settings.cutout {
            let made = try gpu.pool.texture(input.grid.width, input.grid.height, .r16Unorm)
            let uniforms = CutoutUniforms(matrix: plan.sourceMatrix, sourceSize: SIMD2(Float(size.width), Float(size.height)), origin: SIMD2(Int32(input.grid.x), Int32(input.grid.y)),
                                          distortionK: plan.transform.distortionK)
            try gpu.run("cutout_share", on: encoder, textures: [gpu.masks.picture(cutout, of: plan.source.photo, gpu: gpu), made.texture], uniforms: uniforms, size: (input.grid.width, input.grid.height))
            share = made
        }
        func wheel(_ wheel: GradeWheel) -> SIMD4<Float> {
            let hue = ColorWheel.even(wheel.hue) * .pi / 180, amount = wheel.saturation / 100 * 0.1
            return SIMD4(Float(cos(hue) * amount), Float(sin(hue) * amount), Float(wheel.luminance / 100 * 0.3), 0)
        }
        var uniforms = Uniforms(shadows: wheel(grading.shadows), midtones: wheel(grading.midtones), highlights: wheel(grading.highlights),
                                balance: Float(exp2(-grading.balance / 100)), hasCurve: curve.adjusts ? 1 : 0, hasGrading: grading.adjusts ? 1 : 0,
                                margin: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)), reach: Float(reach(plan)))
        var weights: MaskWeights.Weights?
        if plan.masks.contains(where: { $0.id == plan.shownMask }) {
            weights = try gpu.masks.weights(plan, grid: grid, gpu: gpu, encoder: encoder)
            if let weights, let index = weights.masks.firstIndex(where: { $0.id == plan.shownMask }) { (uniforms.mask, uniforms.offset) = (Int32(index), weights.offset) }
        }
        let tables = curve.tables(count: 1024)
        let table = try gpu.buffer((0..<1024).map { SIMD4(tables.red[$0], tables.green[$0], tables.blue[$0], 0) })
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("finish", on: encoder, textures: [input.color.texture, color.texture, weights?.texture.texture, share?.texture], buffers: [table], uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
