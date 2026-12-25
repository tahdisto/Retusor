import Edits
import Foundation
import Metal

/// Dehaze, clarity, texture, sharpening and the vignette. Sizes are in pixels of the full-size picture, so the photo
/// fitted into the window looks as it will at full size.
struct EffectsStage: RenderStage {
    let stage = Stage.effects

    private struct Uniforms {
        var origin: SIMD2<Int32>
        var offset: SIMD2<Int32>
        /// The crop in rendered pixels.
        var cropOrigin: SIMD2<Float>
        var cropSize: SIMD2<Float>
        var scale: Float
        var texture: Float
        var clarity: Float
        var dehaze: Float
        var sharpen: Float
        var maskEdge: Float
        var vignette: Float
        var vignetteStart: Float
        var vignetteEnd: Float
        var vignetteRoundness: Float
        var vignetteHighlights: Float
        var showsMask: UInt32
        var hasMoved: UInt32
        var vertical: UInt32
        var radius: Int32
    }

    private struct Key: Hashable {
        var effects: EffectsSettings
        var detail: [Double]
        var showsMask: Bool
        var crop: CGRect
    }

    static func adjusts(_ settings: EditSettings) -> Bool { settings.effects.adjusts || settings.detail.adjustsSharpening }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard Self.adjusts(plan.settings) || plan.showsSharpenMask else { return nil }
        let detail = plan.settings.detail
        return Key(effects: plan.settings.effects, detail: detail.adjustsSharpening || plan.showsSharpenMask ? [detail.sharpenAmount, detail.sharpenRadius, detail.sharpenMasking] : [],
                   showsMask: plan.showsSharpenMask, crop: plan.crop)
    }

    /// Whether anything looks at the pixels around.
    private func looksAround(_ plan: RenderPlan) -> Bool {
        plan.settings.effects.texture != 0 || plan.settings.detail.adjustsSharpening || plan.showsSharpenMask
    }

    /// The blurs, in pixels of the full-size picture: texture's finest and broadest detail, and sharpening's.
    private func sigmas(_ plan: RenderPlan) -> [Double] {
        [0.6, 3, 0.5 + 2.5 * plan.settings.detail.sharpenRadius / 100].map { $0 * plan.scale }
    }

    private func radius(_ plan: RenderPlan) -> Int { Int((3 * 3 * plan.scale).rounded(.up)) }

    func margin(_ plan: RenderPlan) -> Int { looksAround(plan) ? radius(plan) + 1 : 0 }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let effects = plan.settings.effects, detail = plan.settings.detail
        let middle = 0.3 + 0.6 * effects.vignetteMidpoint / 100, feather = 0.05 + 0.5 * effects.vignetteFeather / 100
        var uniforms = Uniforms(origin: SIMD2(Int32(grid.x), Int32(grid.y)), offset: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)),
                                cropOrigin: SIMD2(Float(plan.crop.minX * plan.scale), Float(plan.crop.minY * plan.scale)),
                                cropSize: SIMD2(Float(plan.crop.width * plan.scale), Float(plan.crop.height * plan.scale)), scale: Float(plan.scale),
                                texture: Float(effects.texture / 100), clarity: Float(effects.clarity / 100), dehaze: Float(effects.dehaze / 100),
                                sharpen: Float(detail.sharpenAmount / 100), maskEdge: Float(pow(detail.sharpenMasking / 100, 2) * 0.08),
                                vignette: Float(effects.vignetteAmount / 100), vignetteStart: Float(max(0.02, middle - feather)), vignetteEnd: Float(middle + feather),
                                vignetteRoundness: Float(effects.vignetteRoundness / 100), vignetteHighlights: Float(effects.vignetteHighlights / 100),
                                showsMask: plan.showsSharpenMask ? 1 : 0, hasMoved: input.moved == nil ? 0 : 1, vertical: 0, radius: Int32(looksAround(plan) ? radius(plan) : 0))
        let size = (width: input.grid.width, height: input.grid.height)
        let clear = try gpu.pool.texture(size.width, size.height), light = try gpu.pool.texture(size.width, size.height)
        try gpu.run("effects_prepare", on: encoder, textures: [input.color.texture, input.surroundings?.texture, clear.texture, light.texture, input.moved?.texture],
                    uniforms: uniforms, size: size)
        var blurred = light
        if looksAround(plan) {
            let weights = try gpu.buffer(gaussians(sigmas(plan), radius: radius(plan)))
            let across = try gpu.pool.texture(size.width, size.height), down = try gpu.pool.texture(size.width, size.height)
            try gpu.run("effects_blur", on: encoder, textures: [light.texture, across.texture], buffers: [weights], uniforms: uniforms, size: size)
            uniforms.vertical = 1
            try gpu.run("effects_blur", on: encoder, textures: [across.texture, down.texture], buffers: [weights], uniforms: uniforms, size: size)
            blurred = down
        }
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("effects_apply", on: encoder, textures: [clear.texture, light.texture, blurred.texture, color.texture], uniforms: uniforms,
                    size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }

    /// Weights from the middle pixel out, one blur in each channel. They add up to one over both sides.
    private func gaussians(_ sigmas: [Double], radius: Int) -> [SIMD4<Float>] {
        var weights = [SIMD4<Float>](repeating: .zero, count: radius + 1)
        for (channel, sigma) in sigmas.enumerated() {
            // The share of the bell over each pixel, which holds for blurs well under a pixel too.
            let shares = (0...radius).map { index -> Double in
                let from = (Double(index) - 0.5) / (sigma * 2.0.squareRoot()), to = (Double(index) + 0.5) / (sigma * 2.0.squareRoot())
                return (erf(to) - erf(from)) / 2
            }
            let sum = shares[0] + 2 * shares.dropFirst().reduce(0, +)
            for index in 0...radius { weights[index][channel] = Float(shares[index] / sum) }
        }
        return weights
    }
}
