import Film
import Metal
import simd

/// From exposure to the density of the three layers.
struct DevelopStage: RenderStage {
    let stage = Stage.develop

    private struct Uniforms {
        var first: Float
        var step: Float
        var inhibition: Float
        var isReversal: UInt32
        var most: SIMD3<Float>
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard let emulsion = plan.emulsion, let film = emulsion.film else { return nil }
        return FilmTables.CurvesKey(film: film.id, push: emulsion.settings.push, separation: emulsion.settings.separation)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!, curves = gpu.film.curves(emulsion, emulsion.film!), color = try gpu.pool.texture(grid.width, grid.height)
        let uniforms = Uniforms(first: Float(curves.range.lowerBound), step: Float(Double(FilmCurves.count - 1) / (curves.range.upperBound - curves.range.lowerBound)),
                                inhibition: Float(curves.inhibition), isReversal: curves.isReversal ? 1 : 0, most: SIMD3<Float>(curves.most))
        try gpu.run("develop", on: encoder, textures: [input.color.texture, color.texture], buffers: [gpu.buffer(curves.before), gpu.buffer(curves.after)],
                    uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
