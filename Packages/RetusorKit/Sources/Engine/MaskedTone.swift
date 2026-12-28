import Edits
import Metal
import simd

/// What the shaders need to work out the sliders where masks lie. The look stage knows all masks, so those after it, which
/// run whenever it does, needn't count them among what their own results depend on.
struct MaskedTone {
    /// `Masked` in MaskedTone.h.
    struct Uniforms {
        var count: UInt32 = 0
        var acts: UInt32 = 0
        var offset = SIMD2<Int32>.zero
        var whole, least, most: simd_float4x4
        var toCones, fromCones: simd_float3x3
        var even: SIMD3<Float>
        var side = Int32(WhiteBalanceMath.shiftSide)
        var gain: UInt32
        var room: Float
        var headroom: Float
        var isUntouched: UInt32 = 0
        var isAlone: UInt32 = 0

        init(_ plan: RenderPlan) {
            let settings = plan.settings, light = settings.light, effects = settings.effects
            var own = MaskChanges()
            (own.exposure, own.contrast, own.highlights, own.shadows, own.whites, own.blacks) = (light.exposure, light.contrast, light.highlights, light.shadows, light.whites, light.blacks)
            (own.vibrance, own.saturation, own.texture, own.clarity, own.dehaze) = (settings.color.vibrance, settings.color.saturation, effects.texture, effects.clarity, effects.dehaze)
            own.sharpness = settings.detail.sharpenAmount
            whole = MaskedTone.columns(own)
            let one = SIMD4<Float>(repeating: 1)
            var ends = simd_float4x4(one, one, one, one)
            ends[0].x = 5
            // The photo's sharpening goes further than a mask's, and what's taken from it never blurs.
            ends[3].y = 1.5
            (least, most) = (ends * -1, ends)
            least[3].y = 0
            (toCones, fromCones, even) = WhiteBalanceMath.cones
            let source = plan.source
            headroom = log2(source.headroom)
            // As `ToneCurves.gainWeight` has it.
            room = source.headroom > 1 ? Float(log2(plan.peak)) / headroom : 0
            gain = source.gain == nil ? 0 : plan.emulsion?.film != nil ? 1 : source.encoding != .display ? 2 : 3
        }
    }

    let weights: PooledTexture?
    /// The uniforms, what each mask changes, and the white balances.
    let buffers: [MTLBuffer]

    init(_ plan: RenderPlan, grid: GridRect, isUntouched: Bool = false, isAlone: Bool = false, gpu: GPU, encoder: MTLComputeCommandEncoder) throws {
        var uniforms = Uniforms(plan)
        guard plan.masks.contains(where: \.acts), let found = try gpu.masks.weights(plan, grid: grid, gpu: gpu, encoder: encoder) else {
            weights = nil
            buffers = try [gpu.buffer([uniforms])]
            return
        }
        weights = found.texture
        (uniforms.count, uniforms.offset) = (UInt32(found.masks.count), found.offset)
        (uniforms.isUntouched, uniforms.isAlone) = (isUntouched ? 1 : 0, isAlone ? 1 : 0)
        for (index, mask) in found.masks.enumerated() where mask.acts { uniforms.acts |= 1 << UInt32(index) }
        let hasBalance = found.masks.contains { $0.changes.temperature != 0 || $0.changes.tint != 0 }
        buffers = try [gpu.buffer([uniforms]), gpu.buffer(found.masks.map { Self.columns($0.changes) })] + (hasBalance ? [gpu.balances(plan.source)] : [])
    }

    private static func columns(_ changes: MaskChanges) -> simd_float4x4 {
        func column(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> SIMD4<Float> { SIMD4(Float(a), Float(b), Float(c), Float(d)) }
        let c = changes
        return simd_float4x4(column(c.exposure, c.contrast / 100, c.highlights / 100, c.shadows / 100), column(c.whites / 100, c.blacks / 100, c.temperature / 100, c.tint / 100),
                             column(c.vibrance / 100, c.saturation / 100, c.texture / 100, c.clarity / 100), column(c.dehaze / 100, c.sharpness / 100, 0, 0))
    }
}
