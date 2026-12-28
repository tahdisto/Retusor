import Edits
import Film
import Foundation
import Metal
import simd

/// The exposure each layer of the film gets, how far the light spreads in it, and what comes back from behind.
struct LightStage: RenderStage {
    let stage = Stage.light
    static let largestRadius = 63

    private struct Key: Hashable {
        var film: String?
        var exposure: Double
        var halation: HalationSettings?
        /// The part of the gain map the picture itself has already.
        var gainWeight: Double
        var pixelsPerMicrometer: Double
    }

    /// A copy in which one pixel covers `size` by `size`, counted from the picture's corner and not the region's, so that
    /// every tile sees the same one.
    private struct Coarse {
        var origin: SIMD2<Int32>
        var size: Int32
        private var unused: Int32 = 0

        init(_ grid: GridRect, by size: Int) {
            func down(_ value: Int) -> Int32 { Int32((Double(value) / Double(size)).rounded(.down)) }
            origin = SIMD2(down(grid.x), down(grid.y))
            self.size = Int32(size)
            last = SIMD2(down(grid.x + grid.width - 1), down(grid.y + grid.height - 1))
        }

        private var last: SIMD2<Int32>
        var pixels: (width: Int, height: Int) { (Int(last.x - origin.x) + 1, Int(last.y - origin.y) + 1) }
    }

    private struct Uniforms {
        /// The copies for the widest bell and for halation.
        var wide: Coarse
        var halo: Coarse
        /// The first pixel of the input, and how far from it the result and the cut picture begin.
        var origin: SIMD2<Int32>
        var offset: SIMD2<Int32>
        var cutOffset: SIMD2<Int32>
        var undoesCurve: UInt32 = 0
        var radius: Int32 = 0
        /// How much crisper detail gets than its surroundings, by layer.
        var wideShare = SIMD3<Float>.zero
        /// How much of its exposure each layer gets again.
        var returned = SIMD3<Float>.zero
        /// Stops given back to what's as bright as `most`, the most the source can hold.
        var recovery: Float = 0
        var most: Float = 1
        /// How much of the gain map is in the picture already.
        var shownGain: Float = 0
        var hasGain: UInt32 = 0
        var taps: Int32 = 0
        /// Of the light that exposes the film.
        var filmLift: Float = 1
    }

    func key(_ plan: RenderPlan) -> AnyHashable? {
        guard let emulsion = plan.emulsion, emulsion.film != nil || emulsion.halation != nil else { return nil }
        return Key(film: emulsion.film?.id, exposure: emulsion.film == nil ? 0 : emulsion.settings.exposure, halation: emulsion.halation,
                   gainWeight: LookStage.gainWeight(plan), pixelsPerMicrometer: emulsion.pixelsPerMicrometer)
    }

    /// The film's sharpness: three bells for each layer.
    private struct Spread {
        let bells: [FilmProfile.Sharpness]
        let radius: Int
        let coarse: Int
        let coarseRadius: Int

        init(_ film: FilmProfile, scale: Double) {
            bells = (0..<3).map { film.sharpness[min($0, film.layers - 1)] }
            radius = min(LightStage.largestRadius, Int((3 * scale * bells.map { max($0.s1, $0.s2) }.max()!).rounded(.up)) + 2)
            // A bell a pixel wide is still drawn well.
            coarse = max(1, Int(scale * bells.map(\.s3).min()! / 0.9))
            coarseRadius = Int((3 * scale * bells.map(\.s3).max()! / Double(coarse)).rounded(.up)) + 1
        }

        /// How far around a pixel all of it reaches.
        var margin: Int { max(radius, (coarseRadius + 2) * coarse) }
    }

    /// Halation on a copy just fine enough to show the ring.
    private struct Halo {
        let model: HalationModel
        let coarse: Int
        let micrometersPerPixel: Double
        private let scale: Double

        init(_ settings: HalationSettings, scale: Double) {
            self.scale = scale
            model = HalationModel(settings)
            coarse = max(1, Int((model.ringRadius * scale / 5).rounded(.up)))
            micrometersPerPixel = Double(coarse) / scale
        }

        var margin: Int { Int(model.farthest * scale) + 4 * coarse }
    }

    func margin(_ plan: RenderPlan) -> Int {
        guard let emulsion = plan.emulsion else { return 0 }
        let scale = emulsion.pixelsPerMicrometer
        let needed = max(emulsion.film.map { Spread($0, scale: scale).margin } ?? 0, emulsion.halation.map { Halo($0, scale: scale).margin } ?? 0)
        // In steps, or a slider that moves it would have all the stages before this one run again.
        return (needed + 31) / 32 * 32
    }

    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let emulsion = plan.emulsion!, scale = emulsion.pixelsPerMicrometer, size = (width: input.grid.width, height: input.grid.height)
        let spread = emulsion.film.map { Spread($0, scale: scale) }, halo = emulsion.halation.map { Halo($0, scale: scale) }, cut = input.cut!
        var uniforms = Uniforms(wide: Coarse(input.grid, by: spread?.coarse ?? 1), halo: Coarse(input.grid, by: halo?.coarse ?? 1),
                                origin: SIMD2(Int32(input.grid.x), Int32(input.grid.y)), offset: SIMD2(Int32(grid.x - input.grid.x), Int32(grid.y - input.grid.y)),
                                cutOffset: SIMD2(Int32(input.grid.x - cut.grid.x), Int32(input.grid.y - cut.grid.y)))
        if let halo, let settings = emulsion.halation {
            uniforms.returned = SIMD3<Float>(halo.model.returned)
            uniforms.recovery = Float(settings.highlightRecovery)
            uniforms.most = plan.source.most
            uniforms.hasGain = plan.source.gain == nil ? 0 : 1
            uniforms.shownGain = Float(LookStage.gainWeight(plan))
        }
        // All the light there was: the camera clips lamps and the sun, and a halo is made of just that light.
        let lifted = halo == nil ? nil : try gpu.pool.texture(size.width, size.height)
        var exposed = input.color
        if let film = emulsion.film {
            uniforms.undoesCurve = plan.source.encoding == .display ? 1 : 0
            uniforms.filmLift = plan.source.filmLift
            exposed = try gpu.pool.texture(size.width, size.height)
            try gpu.run(lifted == nil ? "light_expose" : "light_expose_lifted", on: encoder,
                        textures: [input.color.texture, exposed.texture, lifted?.texture, cut.color.texture, cut.surroundings.texture, cut.bright?.texture],
                        buffers: [gpu.buffer(gpu.film.exposure(emulsion, film).values), gpu.buffer(ToneCurves.sceneTable)], uniforms: uniforms, size: size)
        } else if let lifted {
            let masked = try MaskedTone(plan, grid: input.grid, gpu: gpu, encoder: encoder)
            try gpu.run("light_lift", on: encoder, textures: [input.color.texture, lifted.texture, cut.color.texture, cut.surroundings.texture, cut.bright?.texture, masked.weights?.texture],
                        buffers: masked.buffers, uniforms: uniforms, size: size)
        }
        var glow: PooledTexture?
        if let halo, let lifted {
            let kernel = halo.model.kernel(micrometersPerPixel: halo.micrometersPerPixel), small = uniforms.halo.pixels
            uniforms.taps = Int32(kernel.count)
            let shrunk = try gpu.pool.texture(small.width, small.height), spread = try gpu.pool.texture(small.width, small.height)
            try gpu.run("light_shrink_halo", on: encoder, textures: [lifted.texture, shrunk.texture], uniforms: uniforms, size: small)
            try gpu.run("light_halo", on: encoder, textures: [shrunk.texture, spread.texture], buffers: [gpu.buffer(kernel)], uniforms: uniforms, size: small)
            glow = spread
        }
        let result = try gpu.pool.texture(grid.width, grid.height)
        if let spread {
            try sharpen(spread, exposed, glow: glow, into: result, grid: grid, scale: scale, uniforms: &uniforms, size: size, gpu: gpu, encoder: encoder)
        } else {
            try gpu.run("light_add", on: encoder, textures: [exposed.texture, glow!.texture, result.texture], uniforms: uniforms, size: (grid.width, grid.height))
        }
        return StageImage(color: result, surroundings: nil, grid: grid)
    }

    private func sharpen(_ spread: Spread, _ exposed: PooledTexture, glow: PooledTexture?, into result: PooledTexture, grid: GridRect, scale: Double, uniforms: inout Uniforms,
                         size: (width: Int, height: Int), gpu: GPU, encoder: MTLComputeCommandEncoder) throws {
        for layer in 0..<3 { uniforms.wideShare[layer] = Float(spread.bells[layer].a) }
        uniforms.radius = Int32(spread.radius)
        let small = uniforms.wide.pixels
        let shrunk = try gpu.pool.texture(small.width, small.height), halfway = try gpu.pool.texture(small.width, small.height), wide = try gpu.pool.texture(small.width, small.height)
        try gpu.run("light_shrink", on: encoder, textures: [exposed.texture, shrunk.texture], uniforms: uniforms, size: small)
        let bell = try gpu.buffer(Self.weights(spread.bells.map { $0.s3 * scale / Double(spread.coarse) }, shares: [1, 1, 1], radius: spread.coarseRadius))
        var blur = SIMD2(Int32(spread.coarseRadius), 0)
        try gpu.run("light_blur", on: encoder, textures: [shrunk.texture, halfway.texture], buffers: [bell], uniforms: blur, size: small)
        blur.y = 1
        try gpu.run("light_blur", on: encoder, textures: [halfway.texture, wide.texture], buffers: [bell], uniforms: blur, size: small)

        // The shares go in on the way across; down, the bells only add up.
        let fine = spread.bells.map { ($0.s1 * scale, $0.w) }, broad = spread.bells.map { ($0.s2 * scale, 1 - $0.w) }
        func pair(_ shares: Bool) throws -> MTLBuffer {
            try gpu.buffer([fine, broad].flatMap { bells in Self.weights(bells.map(\.0), shares: bells.map { shares ? $0.1 : 1 }, radius: spread.radius) })
        }
        let one = try gpu.pool.texture(size.width, size.height), two = try gpu.pool.texture(size.width, size.height)
        try gpu.run("light_across", on: encoder, textures: [exposed.texture, one.texture, two.texture], buffers: [pair(true)], uniforms: uniforms, size: size)
        try gpu.run("light_down", on: encoder, textures: [one.texture, two.texture, wide.texture, result.texture, (glow ?? wide).texture, exposed.texture], buffers: [pair(false)],
                    uniforms: uniforms, size: (grid.width, grid.height))
    }

    /// Weights from the middle pixel out, for each layer: the share of the bell over each pixel. None is below zero, or a lamp
    /// would leave dark rings.
    static func weights(_ sigmas: [Double], shares: [Double], radius: Int) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>](repeating: .zero, count: radius + 1)
        for (layer, sigma) in sigmas.enumerated() {
            // Taking shares over whole pixels widens the bell by a twelfth of a pixel squared, which is taken off first.
            let narrow = max(sigma * sigma - 1.0 / 12, 1e-6).squareRoot() * 2.0.squareRoot()
            let taps = (0...radius).map { (erf((Double($0) + 0.5) / narrow) - erf((Double($0) - 0.5) / narrow)) / 2 }
            let sum = taps[0] + 2 * taps.dropFirst().reduce(0, +)
            for tap in 0...radius { result[tap][layer] = Float(taps[tap] / sum * shares[layer]) }
        }
        return result
    }
}
