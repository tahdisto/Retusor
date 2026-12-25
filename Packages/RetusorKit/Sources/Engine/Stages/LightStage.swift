import Film
import Foundation
import Metal
import simd

/// The exposure each layer of the film gets, and how far the light spreads in it.
struct LightStage: RenderStage {
    let stage = Stage.light

    private struct Key: Hashable {
        var film: String?
        var exposure: Double
        var pixelsPerMicrometer: Double
        var encoding: SourceImage.Encoding
    }

    private struct Uniforms {
        /// From the input's pixels to the result's.
        var offset: SIMD2<Int32>
        var undoesCurve: UInt32
        var radius: Int32
        /// The coarse copy: how many pixels one of it covers, and where it begins, in its own pixels.
        var coarse: Int32
        var coarseOrigin: SIMD2<Int32>
        var origin: SIMD2<Int32>
        /// How much of the widest bell is taken off, by layer.
        var wide: SIMD3<Float>
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard let emulsion = plan.emulsion else { return nil }
        return Key(film: emulsion.film?.id, exposure: emulsion.settings.exposure, pixelsPerMicrometer: emulsion.pixelsPerMicrometer, encoding: plan.source.encoding)
    }

    /// Three bells for each layer, in rendered pixels.
    private struct Spread {
        let bells: [FilmProfile.Sharpness]
        let radius: Int
        let coarse: Int
        let coarseRadius: Int

        init(_ emulsion: Emulsion, film: FilmProfile) {
            let scale = emulsion.pixelsPerMicrometer
            bells = (0..<3).map { film.sharpness[min($0, film.layers - 1)] }
            radius = min(LightStage.largestRadius, Int((3 * scale * bells.map { max($0.s1, $0.s2) }.max()!).rounded(.up)) + 2)
            coarse = max(1, Int(scale * bells.map(\.s3).min()! / 2))
            coarseRadius = Int((3 * scale * bells.map(\.s3).max()! / Double(coarse)).rounded(.up)) + 1
        }

        /// How far around a pixel all of it reaches.
        var margin: Int { max(radius, (coarseRadius + 2) * coarse) }
    }

    static let largestRadius = 63

    func margin(_ plan: RenderPlan) -> Int {
        guard let emulsion = plan.emulsion, let film = emulsion.film else { return 0 }
        return Spread(emulsion, film: film).margin
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!, film = emulsion.film!, spread = Spread(emulsion, film: film)
        let size = (width: input.grid.width, height: input.grid.height), coarse = spread.coarse, scale = emulsion.pixelsPerMicrometer
        func down(_ value: Int) -> Int { Int((Double(value) / Double(coarse)).rounded(.down)) }
        let first = SIMD2(down(input.grid.x), down(input.grid.y))
        // Counted from the picture's corner, not the region's, so that every tile sees the same coarse copy.
        let small = (width: down(input.grid.x + input.grid.width - 1) - first.x + 1, height: down(input.grid.y + input.grid.height - 1) - first.y + 1)
        var uniforms = Uniforms(offset: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)), undoesCurve: plan.source.encoding == .display ? 1 : 0,
                                radius: Int32(spread.radius), coarse: Int32(coarse), coarseOrigin: SIMD2(Int32(first.x), Int32(first.y)),
                                origin: SIMD2(Int32(input.grid.x), Int32(input.grid.y)), wide: .zero)
        for layer in 0..<3 { uniforms.wide[layer] = Float(spread.bells[layer].a) }

        let table = try gpu.buffer(gpu.film.exposure(emulsion, film).values), undone = try gpu.buffer(ToneCurves.sceneTable)
        let exposed = try gpu.pool.texture(size.width, size.height)
        try gpu.run("light_expose", on: encoder, textures: [input.color.texture, exposed.texture], buffers: [table, undone], uniforms: uniforms, size: size)

        let shrunk = try gpu.pool.texture(small.width, small.height), halfway = try gpu.pool.texture(small.width, small.height), wide = try gpu.pool.texture(small.width, small.height)
        try gpu.run("light_shrink", on: encoder, textures: [exposed.texture, shrunk.texture], uniforms: uniforms, size: small)
        let bell = try gpu.buffer(Self.weights(spread.bells.map { $0.s3 * scale / Double(coarse) }, shares: [1, 1, 1], radius: spread.coarseRadius))
        var blur = SIMD2(Int32(spread.coarseRadius), 0)
        try gpu.run("light_blur", on: encoder, textures: [shrunk.texture, halfway.texture], buffers: [bell], uniforms: blur, size: small)
        blur.y = 1
        try gpu.run("light_blur", on: encoder, textures: [halfway.texture, wide.texture], buffers: [bell], uniforms: blur, size: small)

        // The shares go in on the way across; down, the bells only add up.
        let fine = spread.bells.map { ($0.s1 * scale, (1 + $0.a) * $0.w) }, broad = spread.bells.map { ($0.s2 * scale, (1 + $0.a) * (1 - $0.w)) }
        func pair(_ shares: Bool) throws -> MTLBuffer {
            try gpu.buffer([fine, broad].flatMap { bells in Self.weights(bells.map(\.0), shares: bells.map { shares ? $0.1 : 1 }, radius: spread.radius) })
        }
        let one = try gpu.pool.texture(size.width, size.height), two = try gpu.pool.texture(size.width, size.height), result = try gpu.pool.texture(grid.width, grid.height)
        try gpu.run("light_across", on: encoder, textures: [exposed.texture, one.texture, two.texture], buffers: [pair(true)], uniforms: uniforms, size: size)
        try gpu.run("light_down", on: encoder, textures: [one.texture, two.texture, wide.texture, result.texture], buffers: [pair(false)], uniforms: uniforms, size: (grid.width, grid.height))
        return StageImage(color: result, surroundings: nil, grid: grid)
    }

    /// Weights from the middle pixel out whose effect on every wave up to two pixels long is exactly the bell's, for each
    /// layer. Taking the bell's height at each pixel would soften narrow ones too much.
    static func weights(_ sigmas: [Double], shares: [Double], radius: Int) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>](repeating: .zero, count: radius + 1)
        let steps = 64
        for (layer, sigma) in sigmas.enumerated() {
            let response = (0..<steps).map { exp(-2 * pow(.pi * (Double($0) + 0.5) / Double(2 * steps) * sigma, 2)) }
            let taps = (0...radius).map { tap in
                response.enumerated().reduce(0) { $0 + $1.element * cos(2 * .pi * (Double($1.offset) + 0.5) / Double(2 * steps) * Double(tap)) } / Double(steps)
            }
            let sum = taps[0] + 2 * taps.dropFirst().reduce(0, +)
            for tap in 0...radius { result[tap][layer] = Float(taps[tap] / sum * shares[layer]) }
        }
        return result
    }
}
