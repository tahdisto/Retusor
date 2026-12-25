import Edits
import Metal

/// Brings light of any brightness into what a screen can show, 0…1.
struct DevelopStage: RenderStage {
    let stage = Stage.develop

    private struct Uniforms {
        /// The tone that becomes the brightest there is, `peak`.
        var white: Float
        var peak: Float
        var encoding: UInt32
        /// The Hill curve of a neutral development.
        var steepness: Float
        var half: Float
        var top: Float
    }

    private struct Key: Hashable {
        var white: Double
        var peak: Double
        var encoding: SourceImage.Encoding
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        if plan.showsSharpenMask { return nil }
        // An untouched picture is already what a screen can show.
        if plan.source.encoding == .display && !ToneStage.adjusts(plan) && !EffectsStage.adjusts(plan.settings) { return nil }
        return Key(white: ToneCurves.brightestWhite(plan.settings.light, source: plan.source, peak: plan.peak), peak: plan.peak, encoding: plan.source.encoding)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let white = ToneCurves.brightestWhite(plan.settings.light, source: plan.source, peak: plan.peak)
        // y = top · xⁿ / (xⁿ + half), through middle gray and through the peak at `white`.
        let most = min(plan.peak, white)
        let steepness = 1.35, gray = pow(0.18, steepness), end = pow(white, steepness)
        let half = (most - 0.18) * gray / (0.18 - most * gray / end)
        let encoding: UInt32 = switch plan.source.encoding { case .display: 0; case .sceneNeutral: 1; case .sceneApple: 2 }
        let uniforms = Uniforms(white: Float(white), peak: Float(plan.peak), encoding: encoding, steepness: Float(steepness), half: Float(half), top: Float(most * (1 + half / end)))
        let table = try gpu.buffer(plan.source.toneCurve ?? ToneCurves.apple)
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("develop", on: encoder, textures: [input.color.texture, color.texture], buffers: [table], uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
