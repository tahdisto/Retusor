import Edits
import Film
import Metal
import simd

/// From exposure to the density of the three layers, and the crystals it's made of.
struct DevelopStage: RenderStage {
    let stage = Stage.develop

    private struct Key: Hashable {
        var film: FilmTables.CurvesKey?
        /// Without the dye, which spreads later.
        var crystals: [Double]
        var pixelsPerMicrometer: Double
        var seed: UInt32
    }

    private struct FilmUniforms {
        var first: Float
        var step: Float
        var inhibition: Float
        var isReversal: UInt32
        var most: SIMD3<Float>
    }

    private struct CrystalUniforms {
        /// The first pixel, counted from the corner of the uncropped photo.
        var origin: SIMD2<Int32>
        var seed: UInt32
        var layers: UInt32
        /// Chances for each unit of density.
        var step: Float
        var fog: Float
        /// Of the emulsion without a film; 0 with one.
        var slope: Float
        var toe: Float
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard let emulsion = plan.emulsion, emulsion.film != nil || emulsion.grain != nil else { return nil }
        let film = emulsion.film.map { FilmTables.CurvesKey(film: $0.id, push: emulsion.settings.push, separation: emulsion.settings.separation) }
        guard let grain = emulsion.grain else { return Key(film: film, crystals: [], pixelsPerMicrometer: 0, seed: 0) }
        return Key(film: film, crystals: [grain.crystalSize, grain.sizeVariation], pixelsPerMicrometer: emulsion.pixelsPerMicrometer, seed: plan.seed)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!, size = (width: grid.width, height: grid.height)
        var color = input.color
        if let film = emulsion.film {
            let curves = gpu.film.curves(emulsion, film)
            color = try gpu.pool.texture(size.width, size.height)
            let uniforms = FilmUniforms(first: Float(curves.range.lowerBound), step: Float(Double(FilmCurves.count - 1) / (curves.range.upperBound - curves.range.lowerBound)),
                                        inhibition: Float(curves.inhibition), isReversal: curves.isReversal ? 1 : 0, most: SIMD3<Float>(curves.most))
            try gpu.run("develop", on: encoder, textures: [input.color.texture, color.texture], buffers: [gpu.buffer(curves.before), gpu.buffer(curves.after)],
                        uniforms: uniforms, size: size)
        }
        var result = StageImage(color: color, surroundings: nil, grid: grid)
        guard let grain = emulsion.grain else { return result }
        let model = gpu.film.crystals(emulsion, grain), area = 1 / (emulsion.pixelsPerMicrometer * emulsion.pixelsPerMicrometer)
        // How many crystals are on a pixel, and what one of them adds to its density.
        let groups = model.groups.flatMap { $0.map { SIMD2(Float($0.perArea * area), Float($0.density / area)) } }
        let uniforms = CrystalUniforms(origin: SIMD2(Int32(grid.x), Int32(grid.y)) &+ plan.frameOrigin, seed: plan.seed, layers: UInt32(model.groups.count),
                                       step: Float(Double(CrystalModel.points - 1) / model.densityRange), fog: Float(CrystalModel.fog),
                                       slope: emulsion.film == nil ? Float(CrystalModel.neutralSlope) : 0, toe: Float(CrystalModel.neutralToe))
        let crystals = try gpu.pool.texture(size.width, size.height)
        try gpu.run("develop_crystals", on: encoder, textures: [color.texture, crystals.texture],
                    buffers: [gpu.buffer(groups), gpu.buffer(model.probability.flatMap { $0.map { SIMD3<Float>($0) } })], uniforms: uniforms, size: size)
        result.grain = crystals
        return result
    }
}
