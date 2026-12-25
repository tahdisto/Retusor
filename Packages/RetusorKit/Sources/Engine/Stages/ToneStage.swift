import Edits
import Metal
import simd

/// White balance, exposure, the tone sliders and the color mixer, in linear light.
struct ToneStage: RenderStage {
    let stage = Stage.tone

    private struct Uniforms {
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
        var tellsMoved: UInt32
    }

    private struct Key: Hashable {
        var light: LightSettings
        var color: ColorSettings
        var mixer: MixerSettings
        var gainWeight: Double
        var tellsMoved: Bool
    }

    static func adjusts(_ plan: RenderPlan) -> Bool {
        let settings = plan.settings
        return settings.light.adjusts || settings.color.adjusts || settings.mixer.adjusts || gainWeight(plan) > 0
    }

    private static func gainWeight(_ plan: RenderPlan) -> Double { ToneCurves.gainWeight(plan.settings.light, source: plan.source, peak: plan.peak) }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard Self.adjusts(plan) else { return nil }
        return Key(light: plan.settings.light, color: plan.settings.color, mixer: plan.settings.mixer, gainWeight: Self.gainWeight(plan),
                   tellsMoved: plan.settings.effects.dehaze != 0)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let tellsMoved = plan.settings.effects.dehaze != 0
        let light = plan.settings.light, look = plan.settings.color, mixer = plan.settings.mixer
        let uniforms = Uniforms(whiteBalance: WhiteBalanceMath.matrix(look.whiteBalance, source: plan.source) ?? matrix_identity_float3x3,
                                exposure: Float(light.exposure), gainWeight: Float(Self.gainWeight(plan)),
                                contrast: Float(light.contrast / 100), highlights: Float(light.highlights / 100), shadows: Float(light.shadows / 100),
                                whites: Float(light.whites / 100), blacks: Float(light.blacks / 100),
                                vibrance: Float(look.vibrance / 100), saturation: Float(look.saturation / 100), mixes: mixer.adjusts ? 1 : 0, tellsMoved: tellsMoved ? 1 : 0)
        let table = try gpu.buffer(ColorWheel.mixerTable(mixer))
        let color = try gpu.pool.texture(grid.width, grid.height), moved = tellsMoved ? try gpu.pool.texture(grid.width, grid.height) : nil
        try gpu.run("tone", on: encoder, textures: [input.color.texture, input.surroundings?.texture, color.texture, moved?.texture], buffers: [table], uniforms: uniforms,
                    size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: input.surroundings, moved: moved, grid: grid)
    }
}
