import Edits
import Foundation
import Metal
import simd

/// White balance, exposure, the tone sliders, the color mixer, dehaze, clarity, texture, sharpening and the vignette, all in
/// linear light of any brightness, and then its development into what a screen can show. Together, as passing the picture
/// from one to the next would cost more than most of them. Sizes are in pixels of the full-size picture, so the photo
/// fitted into the window looks as it will at full size.
struct LookStage: RenderStage {
    let stage = Stage.look

    private struct ToneUniforms {
        var whiteBalance: simd_float3x3
        var exposure: Float
        var gainWeight: Float
        var contrast: Float
        var highlights: Float
        var shadows: Float
        var whites: Float
        var blacks: Float
        var vibrance: Float
        var saturation: Float
        var mixes: UInt32
        var hasColorGain: UInt32
    }

    private struct EffectsUniforms {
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
        var vertical: UInt32
        var radius: Int32
    }

    struct DevelopUniforms {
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
        var light: LightSettings
        var color: ColorSettings
        var mixer: MixerSettings
        var effects: EffectsSettings
        var sharpening: [Double]
        var showsMask: Bool
        /// Only where the vignette goes by it.
        var crop: CGRect?
        var peak: Double
        var encoding: SourceImage.Encoding
        /// Film is developed later, by its own curves.
        var isDeveloped: Bool
        /// Film takes all of the gain map, whatever the light settings say.
        var gainWeight: Double
        var detail: Double
        var masks: [Mask]
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        let settings = plan.settings, detail = settings.detail, masks = plan.masks.filter(\.acts)
        guard !isUntouched(plan) || !masks.isEmpty else { return nil }
        return Key(light: settings.light, color: settings.color, mixer: settings.mixer, effects: settings.effects,
                   sharpening: detail.adjustsSharpening || plan.showsSharpenMask || masks.contains { $0.changes.sharpness > 0 } ? [detail.sharpenAmount, detail.sharpenRadius, detail.sharpenMasking] : [],
                   showsMask: plan.showsSharpenMask, crop: settings.effects.vignetteAmount == 0 ? nil : plan.crop, peak: plan.peak, encoding: plan.source.encoding, isDeveloped: plan.emulsion == nil, gainWeight: Self.gainWeight(plan), detail: plan.detailScale / plan.scale, masks: masks)
    }

    /// Without masks. Such a picture is already what a screen can show.
    private func isUntouched(_ plan: RenderPlan) -> Bool {
        let settings = plan.settings, isToned = settings.light.adjusts || settings.color.adjusts || settings.mixer.adjusts || Self.gainWeight(plan) > 0
        return (plan.source.encoding == .display || plan.emulsion != nil) && !isToned && !settings.effects.adjusts && !settings.detail.adjustsSharpening && !plan.showsSharpenMask
    }

    static func gainWeight(_ plan: RenderPlan) -> Double { ToneCurves.gainWeight(plan.settings.light, source: plan.source, peak: plan.peak, onFilm: plan.emulsion?.film != nil) }

    /// Whether anything looks at the pixels around.
    private func looksAround(_ plan: RenderPlan) -> Bool {
        looksAroundItself(plan) || plan.masks.contains { $0.acts && ($0.changes.texture != 0 || $0.changes.sharpness > 0) }
    }

    private func looksAroundItself(_ plan: RenderPlan) -> Bool { plan.settings.effects.texture != 0 || plan.settings.detail.adjustsSharpening || plan.showsSharpenMask }

    /// The blurs, in pixels of the full-size picture: texture's finest and broadest detail, and sharpening's.
    private func sigmas(_ plan: RenderPlan) -> [Double] {
        [0.6, 3, 0.5 + 2.5 * plan.settings.detail.sharpenRadius / 100].map { $0 * plan.detailScale }
    }

    private func radius(_ plan: RenderPlan) -> Int { Int((3 * 3 * plan.detailScale).rounded(.up)) }

    func margin(_ plan: RenderPlan) -> Int { looksAround(plan) ? radius(plan) + 1 : 0 }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let tone = toneUniforms(plan)
        var develop = Self.developUniforms(plan)
        // Left for later.
        if plan.emulsion != nil { develop.encoding = 3 }
        var effects = effectsUniforms(plan, input: input, grid: grid)
        let mixer = try gpu.buffer(ColorWheel.mixerTable(plan.settings.mixer)), curve = try gpu.buffer(plan.source.toneCurve ?? ToneCurves.apple)
        let color = try gpu.pool.texture(grid.width, grid.height), masked = try MaskedTone(plan, grid: input.grid, isUntouched: isUntouched(plan), isAlone: !looksAroundItself(plan), gpu: gpu, encoder: encoder)
        guard looksAround(plan) else {
            try gpu.run("look", on: encoder, textures: [input.color.texture, input.surroundings?.texture, color.texture, nil, input.colorGain?.texture, masked.weights?.texture],
                        buffers: [mixer, gpu.buffer([effects]), gpu.buffer([develop]), curve] + masked.buffers, uniforms: tone, size: (grid.width, grid.height))
            return StageImage(color: color, surroundings: nil, grid: grid)
        }
        let size = (width: input.grid.width, height: input.grid.height)
        let clear = try gpu.pool.texture(size.width, size.height), light = try gpu.pool.texture(size.width, size.height, .r16Float)
        try gpu.run("look_before", on: encoder, textures: [input.color.texture, input.surroundings?.texture, clear.texture, light.texture, input.colorGain?.texture, masked.weights?.texture],
                    buffers: [mixer, gpu.buffer([effects]), gpu.buffer([develop]), curve] + masked.buffers, uniforms: tone, size: size)
        let weights = try gpu.buffer(gaussians(sigmas(plan), radius: radius(plan)))
        let across = try gpu.pool.texture(size.width, size.height), down = try gpu.pool.texture(size.width, size.height)
        try gpu.run("look_blur", on: encoder, textures: [light.texture, across.texture], buffers: [weights], uniforms: effects, size: size)
        effects.vertical = 1
        try gpu.run("look_blur", on: encoder, textures: [across.texture, down.texture], buffers: [weights], uniforms: effects, size: size)
        try gpu.run("look_after", on: encoder, textures: [clear.texture, light.texture, down.texture, color.texture, masked.weights?.texture], buffers: [gpu.buffer([develop]), curve] + masked.buffers,
                    uniforms: effects, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }

    private func toneUniforms(_ plan: RenderPlan) -> ToneUniforms {
        let light = plan.settings.light, look = plan.settings.color
        return ToneUniforms(whiteBalance: WhiteBalanceMath.matrix(look.whiteBalance, source: plan.source) ?? matrix_identity_float3x3,
                            exposure: Float(light.exposure), gainWeight: Float(Self.gainWeight(plan)),
                            contrast: Float(light.contrast / 100), highlights: Float(light.highlights / 100), shadows: Float(light.shadows / 100),
                            whites: Float(light.whites / 100), blacks: Float(light.blacks / 100),
                            vibrance: Float(look.vibrance / 100), saturation: Float(look.saturation / 100), mixes: plan.settings.mixer.adjusts ? 1 : 0, hasColorGain: plan.source.colorGain == nil ? 0 : 1)
    }

    private func effectsUniforms(_ plan: RenderPlan, input: StageImage, grid: GridRect) -> EffectsUniforms {
        let effects = plan.settings.effects, detail = plan.settings.detail
        let middle = 0.3 + 0.6 * effects.vignetteMidpoint / 100, feather = 0.05 + 0.5 * effects.vignetteFeather / 100
        return EffectsUniforms(origin: SIMD2(Int32(grid.x), Int32(grid.y)), offset: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)),
                               cropOrigin: SIMD2(Float(plan.crop.minX * plan.scale), Float(plan.crop.minY * plan.scale)),
                               cropSize: SIMD2(Float(plan.crop.width * plan.scale), Float(plan.crop.height * plan.scale)), scale: Float(plan.detailScale),
                               texture: Float(effects.texture / 100), clarity: Float(effects.clarity / 100), dehaze: Float(effects.dehaze / 100),
                               sharpen: Float(detail.sharpenAmount / 100), maskEdge: Float(pow(detail.sharpenMasking / 100, 2) * 0.08),
                               vignette: Float(effects.vignetteAmount / 100), vignetteStart: Float(max(0.02, middle - feather)), vignetteEnd: Float(middle + feather),
                               vignetteRoundness: Float(effects.vignetteRoundness / 100), vignetteHighlights: Float(effects.vignetteHighlights / 100),
                               showsMask: plan.showsSharpenMask ? 1 : 0, vertical: 0, radius: Int32(looksAround(plan) ? radius(plan) : 0))
    }

    /// How the photo's light becomes a picture. Also for the stage that does it when there's halation or grain before it.
    static func developUniforms(_ plan: RenderPlan) -> DevelopUniforms {
        let white = ToneCurves.brightestWhite(plan.settings.light, source: plan.source, peak: plan.peak)
        // y = top · xⁿ / (xⁿ + half), through middle gray and through the peak at `white`.
        let most = min(plan.peak, white)
        let steepness = 1.35, gray = pow(0.18, steepness), end = pow(white, steepness)
        let half = (most - 0.18) * gray / (0.18 - most * gray / end)
        let encoding: UInt32 = switch plan.source.encoding { case .display: 0; case .sceneNeutral: 1; case .sceneApple: 2 }
        return DevelopUniforms(white: Float(white), peak: Float(plan.peak), encoding: encoding, steepness: Float(steepness), half: Float(half), top: Float(most * (1 + half / end)))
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
