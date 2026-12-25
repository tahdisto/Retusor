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
    }

    private struct TableUniforms { var range: Float, isLogarithm: UInt32 }

    private struct Uniforms {
        var filmRange: Float
        var paperRange: Float
        var paperFirst: Float
        /// Points of the paper's curve for each unit of log exposure.
        var paperStep: Float
        var paperPoints: Int32
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        plan.emulsion.map { $0.film == nil ? Key(light: plan.settings.light, peak: plan.peak) : Key(settings: $0.settings, peak: 1) }
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!
        guard let profile = emulsion.film else { return try develop(input, grid: grid, plan: plan, gpu: gpu, encoder: encoder) }
        let setup = gpu.film.print(emulsion, profile), points = setup.paperCurves.count, hasPaper = points > 0
        func table(_ dyes: [SIMD4<Float>], _ light: [SIMD4<Float>], range: Float, isLogarithm: Bool) throws -> MTLTexture {
            let table = try gpu.table(Self.side)
            try gpu.run("print_table", on: encoder, textures: [table], buffers: [gpu.buffer(dyes), gpu.buffer(light)],
                        uniforms: TableUniforms(range: range, isLogarithm: isLogarithm ? 1 : 0), size: (Self.side, Self.side), depth: Self.side)
            return table
        }
        let film = try table(setup.negative, setup.light, range: setup.densityRange, isLogarithm: hasPaper)
        let paperRange = max(0.1, setup.paperCurves.reduce(0) { max($0, $1.max()) })
        let paper = hasPaper ? try table(setup.paper, setup.viewing, range: paperRange, isLogarithm: false) : film
        let uniforms = Uniforms(filmRange: setup.densityRange, paperRange: paperRange, paperFirst: setup.paperRange.lowerBound,
                                paperStep: Float(max(1, points - 1)) / (setup.paperRange.upperBound - setup.paperRange.lowerBound), paperPoints: Int32(points))
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("print_film", on: encoder, textures: [input.color.texture, film, paper, color.texture], buffers: [gpu.buffer(hasPaper ? setup.paperCurves : [.zero])],
                    uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }

    /// Without a film the light is developed as it would have been before it.
    private func develop(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let color = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("print_light", on: encoder, textures: [input.color.texture, color.texture], buffers: [gpu.buffer(plan.source.toneCurve ?? ToneCurves.apple)],
                    uniforms: LookStage.developUniforms(plan), size: (grid.width, grid.height))
        return StageImage(color: color, surroundings: nil, grid: grid)
    }
}
