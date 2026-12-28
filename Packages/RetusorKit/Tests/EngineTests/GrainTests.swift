import CoreGraphics
import Edits
import Film
import Foundation
import Metal
import TestSupport
import Testing
import simd
@testable import Engine

func grain(_ change: (inout EditSettings) -> Void = { _ in }) -> EditSettings {
    settings {
        $0.grain.isOn = true
        change(&$0)
    }
}

/// Mean and standard deviation.
private func statistics(_ values: [Double]) -> (mean: Double, deviation: Double) {
    let mean = values.reduce(0, +) / Double(values.count)
    return (mean, (values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)).squareRoot())
}

@Suite struct GrainTests {
    /// How much each pixel's density differs from what the exposure alone gives, on an evenly lit film: the crystals before
    /// their dye spreads. `pixel` is in micrometers.
    private func field(_ edits: EditSettings, exposure: Double, pixel: Double, size: PixelSize = PixelSize(width: 1024, height: 256)) throws -> (density: SIMD4<Float>, grain: PixelBuffer) {
        let gpu = try GPU(device: TestGPU.device), side = Int((36_000 / pixel).rounded())
        // Only the size of the frame matters for the plan.
        let frame = TestImages.source(PixelSize(width: side, height: 1), encoding: .sceneNeutral) { _, _ in .zero }
        let plan = try RenderPlan(RenderRequest(settings: edits, region: CGRect(origin: .zero, size: size.cgSize), scale: 1), source: frame)
        let lit = TestImages.source(size, encoding: .sceneNeutral) { _, _ in TestImages.gray(Float(exposure)) }
        let commands = gpu.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        let color = try gpu.pool.texture(size.width, size.height), grid = GridRect(x: 0, y: 0, width: size.width, height: size.height)
        try gpu.run("copy_texture", on: encoder, textures: [lit.color, color.texture], uniforms: UInt32(0), size: (size.width, size.height))
        let result = try DevelopStage().encode(StageImage(color: color, surroundings: nil, grid: grid), grid: grid, plan: plan, gpu: gpu, encoder: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return (PixelBuffer(result.color.texture)[0, 0], PixelBuffer(result.grain!.texture))
    }

    private func blocks(_ picture: PixelBuffer, _ side: Int, _ layer: Int = 1) -> [Double] {
        (0..<picture.size.height / side).flatMap { y in
            (0..<picture.size.width / side).map { x in
                (0..<side * side).reduce(0) { $0 + Double(picture[x * side + $1 % side, y * side + $1 / side][layer]) } / Double(side * side)
            }
        }
    }

    /// 48 µm holes, as squares of the same area: 4 pixels wide, or 16 finer ones where crystals are few.
    @Test(arguments: ["kodak-portra-400", "fuji-velvia-50", "kodak-tri-x-400", "fuji-natura-1600"]) func countedGrainMatchesTheDatasheet(id: String) throws {
        let profile = try #require(FilmCatalog.shared.film(id)), model = CrystalModel(profile, push: 0, settings: GrainSettings()), hole = 48 * (Double.pi / 4).squareRoot()
        for stops in [-2.0, 0, 2] {
            for across in [4, 16] {
                let edits = grain { $0.film.isOn = true; $0.film.film = id }
                let field = try field(edits, exposure: pow(10, profile.curves[0].logReference[0]) * pow(2, stops), pixel: hole / Double(across), size: PixelSize(width: 1024, height: across == 4 ? 256 : 1024))
                let found = statistics(blocks(field.grain, across)), layer = min(1, profile.layers - 1)
                let expected = model.deviation(layer: layer, density: Double(field.density[1]), aperture: 48)
                #expect(abs(found.deviation / expected - 1) < 0.1 && abs(found.mean) < 0.002, "\(stops) \(across): \(found) of \(expected)")
            }
        }
    }

    /// While pixels are large compared with the dye, half the pixels have half the grain, and a larger film is finer.
    @Test func grainFollowsTheAreaOfFilm() throws {
        let one = statistics(try field(grain(), exposure: 0.18, pixel: 12).grain.values.map { Double($0.y) }).deviation
        let two = statistics(try field(grain(), exposure: 0.18, pixel: 24).grain.values.map { Double($0.y) }).deviation
        let larger = statistics(try field(grain { $0.film.format = .medium67 }, exposure: 0.18, pixel: 12).grain.values.map { Double($0.y) }).deviation
        #expect(abs(two / one - 0.5) < 0.05 && abs(larger / one - 36.0 / 70) < 0.05, "\(two / one) \(larger / one)")
    }

    private func picture(_ edits: EditSettings, gray: Float = 0.18, size: PixelSize = PixelSize(width: 1200, height: 160), seed: UInt32 = 1, region: CGRect? = nil,
                         encoding: SourceImage.Encoding = .display) async throws -> PixelBuffer {
        let source = TestImages.source(size, encoding: encoding) { _, _ in TestImages.gray(gray) }
        var request = RenderRequest(settings: edits, region: region ?? CGRect(origin: .zero, size: size.cgSize), scale: 1)
        request.seed = seed
        request.caching = .none
        return try await Shared.renderer.render(request, source: source).read()
    }

    @Test(arguments: [FilmFormat.half, .small, .sheet]) func theToneStays(format: FilmFormat) async throws {
        for gray in [Float(0.02), 0.18, 0.7] {
            let found = statistics(try await picture(grain { $0.film.format = format }, gray: gray).values.map { Double($0.y) })
            #expect(abs(found.mean / Double(gray) - 1) < 0.03, "\(gray): \(found)")
            #expect(found.deviation > 0.002 * Double(gray))
        }
        let printed = statistics(try await picture(grain { $0.film.isOn = true; $0.film.format = format }).values.map { Double($0.y) })
        let clean = Double(try await developed(0.18, film { $0.film.format = format }))
        #expect(abs(printed.mean / clean - 1) < 0.05, "\(printed.mean) \(clean)")
    }

    /// Grain makes a tone uneven, not lighter or darker, however coarse it is, and at 100% as much as from afar. White is
    /// where there's nothing for crystals to do.
    @Test(arguments: ["", "kodak-portra-400", "kodak-tri-x-400", "fuji-velvia-50", "fuji-natura-1600"]) func theToneStaysHoweverCoarse(id: String) async throws {
        func mean(_ edits: EditSettings, _ gray: Float, scale: Double) async throws -> Double {
            let source = TestImages.source(PixelSize(width: 6000, height: 128)) { _, _ in TestImages.gray(gray) }
            var request = RenderRequest(settings: edits, region: CGRect(x: 1000, y: 0, width: 1024, height: 128), scale: scale)
            request.caching = .none
            return statistics(try await Shared.renderer.render(request, source: source).read().values.map { Double($0.y) }).mean
        }
        func lightness(_ y: Double) -> Double { Lab(rec2020: SIMD3(repeating: y)).l }
        for (format, size, variation) in [(FilmFormat.small, 1.0, 50.0), (.small, 2, 50), (.half, 3, 50), (.half, 3, 100)] {
            var edits = settings { $0.grain.isOn = true; $0.film.format = format; $0.grain.crystalSize = size; $0.grain.sizeVariation = variation }
            if !id.isEmpty { (edits.film.isOn, edits.film.film) = (true, id) }
            var clean = edits
            clean.grain.isOn = false
            for gray in [Float(0.02), 0.18, 0.7, 0.9, 1] {
                let plain = lightness(try await mean(clean, gray, scale: 1)), near = lightness(try await mean(edits, gray, scale: 1)), far = lightness(try await mean(edits, gray, scale: 0.25))
                // Paper has no black to make up for bright specks in the deepest shadows of the fastest film, once its crystals are
                // made larger than they are.
                let most = size > 1 && gray < 0.1 && id == "fuji-natura-1600" ? 4 : 1.0
                #expect(abs(near - plain) < most && abs(far - plain) < most, "\(format) \(size) \(variation) \(gray): \(plain) \(near) \(far)")
            }
        }
    }

    /// The blue layer is the coarsest, and in the shadows its specks have nothing to make up for them on black paper. Gray has
    /// to stay gray all the same.
    @Test(arguments: [("fuji-natura-1600", 0.0, FilmFormat.small), ("kodak-portra-800", 2, .small), ("kodak-portra-400", 0, .half), ("kodak-gold-200", 0, .small), ("fuji-velvia-50", 0, .small)])
    func grayStaysGray(id: String, push: Double, format: FilmFormat) async throws {
        func mean(_ edits: EditSettings, _ gray: Float) async throws -> Lab {
            let source = TestImages.source(PixelSize(width: 6000, height: 160)) { _, _ in TestImages.gray(gray) }
            var request = RenderRequest(settings: edits, region: CGRect(x: 1000, y: 0, width: 1024, height: 160), scale: 1)
            request.caching = .none
            let values = try await Shared.renderer.render(request, source: source).read().values
            return Lab(rec2020: values.reduce(SIMD3<Double>.zero) { $0 + SIMD3(Double($1.x), Double($1.y), Double($1.z)) } / Double(values.count))
        }
        let clean = film(id) { $0.film.push = push; $0.film.format = format }
        for gray in [Float(0), 0.02, 0.05, 0.18, 0.5, 0.9] {
            var edits = clean
            edits.grain.isOn = true
            let difference = try await mean(edits, gray).difference(mean(clean, gray))
            // In near black a difference of 4 can't be seen beside the grain itself.
            #expect(difference < (gray < 0.1 ? 4 : 3), "\(gray): \(difference)")
        }
    }

    /// Dye spreads into the pixels next to it.
    @Test func cloudsJoinNeighbors() async throws {
        func correlation(_ width: Int, _ cloud: Double) async throws -> Double {
            let values = try await picture(grain { $0.grain.dyeCloud = cloud }, size: PixelSize(width: width, height: 24)), row = { (y: Int) in values.row(y).map { Double($0.y) } }
            let all = statistics(values.values.map { Double($0.y) })
            let pairs = (0..<24).flatMap { y in zip(row(y), row(y).dropFirst()).map { ($0 - all.mean) * ($1 - all.mean) } }
            return pairs.reduce(0, +) / Double(pairs.count) / pow(all.deviation, 2)
        }
        let joined = try await correlation(12_000, 12), apart = try await correlation(3000, 2)
        #expect(joined >= 0.5 && abs(apart) <= 0.1, "\(joined) \(apart)")
    }

    @Test func theGrainStaysPut() async throws {
        for edits in [grain(), grain { $0.film.isOn = true; $0.halation.isOn = true }] {
            let whole = try await picture(edits), part = try await picture(edits, region: CGRect(x: 300, y: 40, width: 200, height: 90))
            #expect(part.difference(from: whole.cropped(x: 300, y: 40, width: 200, height: 90)) <= 0.001)
            #expect(try await picture(edits).difference(from: whole) == 0)
            #expect(try await picture(edits, seed: 2).difference(from: whole) > 0.01)
        }
    }

    /// The crystals are the film's. Cropping shows fewer of them, and not others.
    @Test func croppingLeavesTheGrainWhereItWas() async throws {
        let size = PixelSize(width: 600, height: 400), whole = try await picture(grain(), size: size)
        let edits = grain { $0.geometry.crop = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.5) }
        let part = try await picture(edits, size: size, region: CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(part.difference(from: whole.cropped(x: 150, y: 40, width: 300, height: 200)) == 0)
    }

    @Test func blackAndWhiteGrainHasNoColor() async throws {
        let values = try await picture(grain { $0.film.isOn = true; $0.film.film = "kodak-tri-x-400" }).values
        #expect(values.allSatisfy { max($0.x, $0.y, $0.z) - min($0.x, $0.y, $0.z) < 0.002 } && statistics(values.map { Double($0.y) }).deviation > 0.005)
        let color = try await picture(grain()).values
        #expect(color.contains { abs($0.x - $0.y) > 0.01 })
    }

    @Test func aNegativeIsCoarserInTheShadows() throws {
        func relative(_ stops: Double) throws -> Double { statistics(try field(grain { $0.film.isOn = true }, exposure: 0.03 * pow(2, stops), pixel: 12).grain.values.map { Double($0.y) }).deviation }
        #expect(try relative(-3) > 1.15 * relative(2))
    }

    @Test func blackWhiteAndHDRStayWithinBounds() async throws {
        for edits in [grain(), grain { $0.halation.isOn = true }, grain { $0.film.isOn = true; $0.film.push = 3; $0.film.format = .half; $0.grain.crystalSize = 3; $0.grain.sizeVariation = 100 }] {
            for gray in [Float(0), 1] {
                let values = try await picture(edits, gray: gray).values
                #expect(values.allSatisfy { [$0.x, $0.y, $0.z].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 } && $0.w == 1 })
            }
            #expect(statistics(try await picture(edits, gray: 0).values.map { Double($0.y) }).mean < 0.05)
        }
        let source = TestImages.source(PixelSize(width: 256, height: 64), headroom: 8, gain: { _, _ in 3 }) { _, _ in TestImages.gray(0.8) }
        var request = RenderRequest(settings: grain { $0.film.format = .sheet }, region: CGRect(x: 0, y: 0, width: 256, height: 64), scale: 1)
        request.peak = 8
        let bright = statistics(try await Shared.renderer.render(request, source: source).read().values.map { Double($0.y) })
        #expect(abs(log2(bright.mean / 6.4)) < 0.1, "\(bright)")
    }

    @Test func allEightCombinationsRunTheRightStages() async throws {
        for bits in 0..<8 {
            let edits = settings { $0.film.isOn = bits & 1 != 0; $0.halation.isOn = bits & 2 != 0; $0.grain.isOn = bits & 4 != 0 }
            var request = RenderRequest(settings: edits, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1)
            request.caching = .none
            let frame = try await Shared.renderer.render(request, source: ramp())
            let expected: [Stage] = [.geometry] + (bits & 3 != 0 ? [.light] : []) + (bits & 5 != 0 ? [.develop] : []) + (bits != 0 ? [.print] : [])
            #expect(frame.computed == expected, "\(bits)")
            #expect(frame.read().values.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
    }

    @Test func largerCrystalsHaveLargerClouds() async throws {
        func correlation(_ size: Double) async throws -> Double {
            let values = try await picture(grain { $0.grain.crystalSize = size }, size: PixelSize(width: 9000, height: 24)), all = statistics(values.values.map { Double($0.y) })
            let pairs = (0..<24).flatMap { y in zip(values.row(y), values.row(y).dropFirst()).map { (Double($0.y) - all.mean) * (Double($1.y) - all.mean) } }
            return pairs.reduce(0, +) / Double(pairs.count) / pow(all.deviation, 2)
        }
        #expect(try await correlation(3) > correlation(1) + 0.3)
    }

    @Test func grainRerunsOnlyWhatFollowsIt() async throws {
        let renderer = try Renderer(device: TestGPU.device), source = ramp()
        func computed(_ settings: EditSettings) async throws -> [Stage] {
            try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1), source: source).computed
        }
        #expect(try await computed(film { $0.grain.isOn = true }) == [.geometry, .light, .develop, .print])
        for size in [0.5, 2, 3] { #expect(try await computed(film { $0.grain.isOn = true; $0.grain.crystalSize = size }) == [.develop, .print], "\(size)") }
        _ = try await computed(film { $0.grain.isOn = true; $0.grain.crystalSize = 2 })
        #expect(try await computed(film { $0.grain.isOn = true; $0.grain.crystalSize = 2; $0.film.magenta = 5 }) == [.print])
    }
}
