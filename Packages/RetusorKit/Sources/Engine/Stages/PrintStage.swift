import Edits
import Film
import Metal
import simd

/// From the film's density to the picture: the enlarger's light through the film, the paper's curve, and the light the print
/// is looked at in.
struct PrintStage: RenderStage {
    let stage = Stage.print
    /// Points on each side of a table.
    static let side = 33

    private struct Key: Hashable {
        /// Nil without a film.
        var settings: FilmSettings?
        var light: LightSettings?
        var peak: Double
        var grain: GrainSettings?
        var pixelsPerMicrometer: Double
    }

    private struct GrainUniforms {
        /// From the result's pixels to the input's.
        var offset: SIMD2<Int32>
        var hasGrain: UInt32
        /// Of the emulsion without a film.
        var slope: Float
        var toe: Float
        /// Points of the tone table for each unit of density.
        var step: Float
    }

    /// The table begins at `first`: with grain there may be less density than none, by the fog that's been taken off.
    private struct TableUniforms { var first, range: Float, isLogarithm: UInt32 }

    private struct Uniforms {
        var filmFirst: Float
        var filmRange: Float
        var paperRange: Float
        var paperFirst: Float
        /// Points of the paper's curve for each unit of log exposure.
        var paperStep: Float
        var paperPoints: Int32
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        plan.emulsion.map { emulsion in
            let scale = emulsion.grain == nil ? 0 : emulsion.pixelsPerMicrometer
            return emulsion.film == nil ? Key(light: plan.settings.light, peak: plan.peak, grain: emulsion.grain, pixelsPerMicrometer: scale)
                : Key(settings: emulsion.settings, peak: 1, grain: emulsion.grain, pixelsPerMicrometer: scale)
        }
    }

    /// The sigma of a dye cloud in pixels. Its diameter holds nearly all of it.
    private func cloud(_ plan: RenderPlan) -> Double? {
        plan.emulsion.flatMap { emulsion in emulsion.grain.map { $0.dyeCloud * $0.crystalSize / 4 * emulsion.pixelsPerMicrometer } }
    }

    private func radius(_ cloud: Double) -> Int { cloud < 0.1 ? 0 : min(LightStage.largestRadius, Int((3 * cloud).rounded(.up)) + (cloud < 0.35 ? 1 : 2)) }

    /// In steps, or a slider that moves it would have all the stages before this one run again.
    func margin(_ plan: RenderPlan) -> Int { cloud(plan).map { max(1, (radius($0) + 15) / 16) * 16 } ?? 0 }

    /// The crystals with their dye spread around them. The picture itself isn't: the film's sharpness was measured with the
    /// clouds in it. And what's needed for them to leave tones as they are.
    private func clouds(_ input: StageImage, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> (grain: PooledTexture, tone: GrainTone)? {
        guard let grain = input.grain, let cloud = cloud(plan), let emulsion = plan.emulsion, let settings = emulsion.grain else { return nil }
        let radius = radius(cloud), size = (width: input.grid.width, height: input.grid.height), weights = LightStage.weights([cloud, cloud, cloud], shares: [1, 1, 1], radius: radius)
        // A pixel's crystals are shared with the ones around, which evens them out.
        let along = weights.enumerated().reduce(0) { $0 + pow(Double($1.element.x), 2) * ($1.offset == 0 ? 1 : 2) }
        let tone = gpu.film.tone(emulsion, settings, share: along * along * pow(emulsion.pixelsPerMicrometer, 2))
        guard radius > 0 else { return (grain, tone) }
        let taps = try gpu.buffer(weights), halfway = try gpu.pool.texture(size.width, size.height), result = try gpu.pool.texture(size.width, size.height)
        var blur = SIMD2(Int32(radius), 0)
        try gpu.run("light_blur", on: encoder, textures: [grain.texture, halfway.texture], buffers: [taps], uniforms: blur, size: size)
        blur.y = 1
        try gpu.run("light_blur", on: encoder, textures: [halfway.texture, result.texture], buffers: [taps], uniforms: blur, size: size)
        return (result, tone)
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!, clouds = try clouds(input, plan: plan, gpu: gpu, encoder: encoder), grain = clouds?.grain
        let grainUniforms = try gpu.buffer([GrainUniforms(offset: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)), hasGrain: grain == nil ? 0 : 1,
                                                          slope: Float(CrystalModel.neutralSlope), toe: Float(CrystalModel.neutralToe),
                                                          step: clouds.map { Float(GrainTone.points - 1) / $0.tone.range } ?? 0)])
        let tone = try gpu.buffer(clouds.map { $0.tone.values + $0.tone.amounts } ?? [.zero])
        guard let profile = emulsion.film else { return try develop(input, grain: grain, [grainUniforms, tone], grid: grid, plan: plan, gpu: gpu, encoder: encoder) }
        let setup = gpu.film.print(emulsion, profile), points = setup.paperCurves.count, hasPaper = points > 0
        func table(_ dyes: [SIMD4<Float>], _ light: [SIMD4<Float>], first: Float = 0, range: Float, isLogarithm: Bool) throws -> MTLTexture {
            let table = try gpu.table(Self.side)
            try gpu.run("print_table", on: encoder, textures: [table], buffers: [gpu.buffer(dyes), gpu.buffer(light)],
                        uniforms: TableUniforms(first: first, range: range, isLogarithm: isLogarithm ? 1 : 0), size: (Self.side, Self.side), depth: Self.side)
            return table
        }
        let film = try table(setup.negative, setup.light, first: -Float(CrystalModel.fog), range: setup.densityRange + Float(CrystalModel.fog), isLogarithm: hasPaper)
        let paperRange = max(0.1, setup.paperCurves.reduce(0) { max($0, $1.max()) })
        let paper = hasPaper ? try table(setup.paper, setup.viewing, range: paperRange, isLogarithm: false) : film
        let uniforms = Uniforms(filmFirst: -Float(CrystalModel.fog), filmRange: setup.densityRange + Float(CrystalModel.fog), paperRange: paperRange, paperFirst: setup.paperRange.lowerBound,
                                paperStep: Float(max(1, points - 1)) / (setup.paperRange.upperBound - setup.paperRange.lowerBound), paperPoints: Int32(points))
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("print_film", on: encoder, textures: [input.color.texture, film, paper, color.texture, (grain ?? input.color).texture],
                    buffers: [gpu.buffer(hasPaper ? setup.paperCurves : [.zero]), grainUniforms, tone],
                    uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }

    /// Without a film the light is developed as it would have been before it.
    private func develop(_ input: StageImage, grain: PooledTexture?, _ grainBuffers: [MTLBuffer], grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let color = try gpu.pool.texture(grid.width, grid.height), masked = try MaskedTone(plan, grid: grid, gpu: gpu, encoder: encoder)
        try gpu.run("print_light", on: encoder, textures: [input.color.texture, color.texture, (grain ?? input.color).texture, masked.weights?.texture],
                    buffers: [gpu.buffer(plan.source.toneCurve ?? ToneCurves.apple)] + grainBuffers + masked.buffers,
                    uniforms: LookStage.developUniforms(plan), size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
