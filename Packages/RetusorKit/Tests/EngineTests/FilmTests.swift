import CoreGraphics
import Edits
import Film
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

func film(_ id: String = "kodak-portra-400", _ change: (inout EditSettings) -> Void = { _ in }) -> EditSettings {
    settings {
        $0.film.isOn = true
        $0.film.film = id
        change(&$0)
    }
}

@Suite struct FilmTests {
    private let gray = SIMD3<Float>(repeating: 0.18)

    /// 24 patches across and 7 exposures down, through the shaders, against the source of the data.
    @Test func filmMatchesTheReference() async throws {
        let reference = FilmReference.shared, block = 16
        let toRec2020 = simd_double3x3(rows: [SIMD3(1.7166512, -0.3556708, -0.2533663), SIMD3(-0.6666844, 1.6164812, 0.0157685), SIMD3(0.0176399, -0.0427706, 0.9421031)])
        let source = TestImages.source(PixelSize(width: 24 * block, height: 7 * block), encoding: .sceneNeutral) { x, y in
            let patch = reference.patches[x / block], color = toRec2020 * SIMD3(patch[0], patch[1], patch[2]) * pow(2, reference.exposures[y / block])
            return SIMD4(SIMD3<Float>(color), 1)
        }
        for result in reference.results where result.couplers == 0.5 && result.film != "kodak-tri-x-400" {
            // The source takes 0.5 for every film.
            let own = try #require(FilmCatalog.shared.film(result.film)?.separation)
            let picture = try await Shared.renderer.whole(source, film(result.film) { $0.film.paper = result.paper; $0.film.separation = 25 / own })
            let differences = result.xyz.enumerated().map { index, expected in
                let pixel = picture[(index % 24) * block + block / 2, (index / 24) * block + block / 2]
                return Lab(rec2020: SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))).difference(Lab(xyz: SIMD3(expected[0], expected[1], expected[2])))
            }
            let mean = differences.reduce(0, +) / Double(differences.count), most = differences.max() ?? 0
            #expect(mean <= 0.5 && most <= 1.5, "\(result.film) on \(result.paper ?? "light"): \(mean), \(most)")
        }
    }

    @Test func blackAndWhiteFilmHasNoColor() async throws {
        let red = try await developed(SIMD3(0.4, 0.05, 0.05), film("kodak-tri-x-400"), encoding: .sceneNeutral), middle = try await developed(gray, film("kodak-tri-x-400"), encoding: .sceneNeutral)
        #expect(red.max() - red.min() < 0.002 && abs(middle.y - 0.18) < 0.01)
    }

    @Test func filmOffChangesNothing() async throws {
        let source = ramp(), edited = settings { $0.light.contrast = 30; $0.film.exposure = 2; $0.film.film = "fuji-velvia-50"; $0.grain.crystalSize = 3; $0.halation.scatter = 40 }
        let plain = settings { $0.light.contrast = 30 }
        #expect(try await Shared.renderer.whole(source, edited).difference(from: Shared.renderer.whole(source, plain)) == 0)
        let frame = try await Shared.renderer.render(RenderRequest(settings: edited, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1), source: source)
        #expect(Set(frame.computed).isDisjoint(with: [.light, .develop, .print]))
    }

    /// A film this version doesn't have leaves the photo as it is.
    @Test func anUnknownFilmDoesNothing() async throws {
        #expect(try await Shared.renderer.whole(ramp(), film("agfa-optima")).difference(from: Shared.renderer.whole(ramp(), EditSettings())) == 0)
        let odd = try await developed(gray, film("fuji-velvia-50") { $0.film.paper = "kodak-endura-premier" }), usual = try await developed(gray, film("fuji-velvia-50"))
        #expect(simd_distance(odd, usual) == 0)
    }

    @Test func undoingTheCameraCurveKeepsGray() {
        #expect(abs(ToneCurves.sceneLight(0.18) - 0.18) < 0.001 && ToneCurves.sceneLight(0) == 0)
        #expect(abs(log2(ToneCurves.sceneLight(1) / 0.18) - 3.4) < 0.1)
        let values = stride(from: 0.0, through: 8, by: 0.004).map(ToneCurves.sceneLight)
        #expect(zip(values, values.dropFirst()).allSatisfy { $1 > $0 })
    }

    /// A phone's photo and a RAW of the same gray card print alike.
    @Test func grayPrintsAsGrayFromEveryKindOfFile() async throws {
        for encoding in [SourceImage.Encoding.display, .sceneNeutral, .sceneApple] {
            // A ProRAW's gray card is as light as it's shown, which takes its curve.
            let light = encoding == .sceneApple ? gray / SourceImage.lift(for: ToneCurves.apple) : gray
            let lab = Lab(rec2020: SIMD3<Double>(try await developed(light, film(), encoding: encoding)))
            #expect(abs(lab.a) <= 1 && abs(lab.b) <= 1 && abs(lab.l - 54) < 1.5, "\(encoding): \(lab)")
        }
    }

    @Test func filmHasNoHDR() async throws {
        let source = TestImages.source(PixelSize(width: 32, height: 32), headroom: 8, gain: { _, _ in 3 }) { _, _ in TestImages.gray(0.9) }
        var request = RenderRequest(settings: film(), region: CGRect(x: 0, y: 0, width: 32, height: 32), scale: 1)
        request.peak = 8
        let frame = try await Shared.renderer.render(request, source: source)
        #expect(frame.peak == 1 && frame.read().values.allSatisfy { max($0.x, $0.y, $0.z) <= 1 })
        #expect(!source.isHDR(film()) && source.isHDR(EditSettings()) && source.isHDR(film("agfa-optima")))
    }

    /// The gain map holds light the picture itself has lost, and film has room for it.
    @Test func theGainMapExposesTheFilm() async throws {
        let bright = film("fuji-velvia-50") { $0.film.exposure = -2 }
        #expect(try await developed(0.9, bright, headroom: 8, gain: 3) > developed(0.9, bright) + 0.05)
    }

    @Test func blackWhiteAndClearPixels() async throws {
        let source = TestImages.source(PixelSize(width: 48, height: 16)) { x, _ in x < 16 ? TestImages.gray(0) : x < 32 ? TestImages.gray(1) : SIMD4(0.5, 0.5, 0.5, Float(x % 2) * 0.5) }
        for profile in FilmCatalog.shared.films {
            let picture = try await Shared.renderer.whole(source, film(profile.id))
            #expect(picture.values.allSatisfy { [$0.x, $0.y, $0.z, $0.w].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 } }, "\(profile.id)")
            #expect(picture[4, 8].y < 0.05 && picture[24, 8].y > 0.55 && picture[40, 8].w == 0 && picture[41, 8].w == 0.5, "\(profile.id): \(picture[4, 8].y), \(picture[24, 8].y)")
        }
    }

    /// 40 cycles a millimeter against 10, on a 35 mm frame of 5760 pixels, as the datasheet has it.
    @Test(arguments: ["kodak-portra-400", "kodak-tri-x-400"]) func sharpnessFollowsTheProfile(id: String) async throws {
        func contrast(_ period: Int) async throws -> Double {
            let source = TestImages.source(PixelSize(width: 5760, height: 8), encoding: .sceneNeutral) { x, _ in TestImages.gray(0.18 * (1 + 0.1 * Float(cos(2 * .pi * (Double(x) + 0.5) / Double(period))))) }
            let request = RenderRequest(settings: film(id), region: CGRect(x: 2560, y: 0, width: 320, height: 8), scale: 1)
            let row = try await Shared.renderer.render(request, source: source).read().row(4).map { Double($0.y) }
            let waves = row.enumerated().reduce(SIMD2<Double>.zero) { $0 + SIMD2(cos(2 * .pi * Double($1.offset) / Double(period)), sin(2 * .pi * Double($1.offset) / Double(period))) * $1.element }
            return simd_length(waves)
        }
        let profile = try #require(FilmCatalog.shared.film(id)), layer = profile.sharpness[min(1, profile.layers - 1)]
        func expected(_ f: Double) -> Double {
            func bell(_ s: Double) -> Double { exp(-2 * pow(.pi * f * s / 1000, 2)) }
            return (1 + layer.a) * (layer.w * bell(layer.s1) + (1 - layer.w) * bell(layer.s2)) - layer.a * bell(layer.s3)
        }
        let found = try await contrast(4) / contrast(16)
        #expect(abs(found - expected(40) / expected(10)) < 0.05, "\(found) \(expected(40) / expected(10))")
        let flat = try await developed(gray, film(id), encoding: .sceneNeutral), small = try await developed(gray, film(id) { $0.film.format = .sheet }, encoding: .sceneNeutral)
        #expect(simd_distance(flat, small) < 0.002)
    }

    /// Detail comes out crisper, but not at the price of black lines around lamps and the sun.
    @Test(arguments: ["kodak-portra-400", "fuji-velvia-50", "fuji-provia-100f", "fuji-superia-reala"]) func brightLightLeavesNoDarkLineAround(id: String) async throws {
        for side in [1500, 5712] {
            let source = TestImages.source(PixelSize(width: side, height: 48), encoding: .sceneNeutral) { x, _ in TestImages.gray(x < side / 2 ? 60 : 0.18) }
            let request = RenderRequest(settings: film(id), region: CGRect(x: side / 2 - 20, y: 0, width: 120, height: 48), scale: 1)
            let row = try await Shared.renderer.render(request, source: source).read().row(24).map { Double($0.y) }, plain = row[115]
            // A third of a stop or so on the print is what edges get.
            #expect(row.min()! > 0.55 * plain, "\(side): \(row.min()!) beside \(plain)")
        }
    }

    /// Nothing kept from before the switch may show: what comes before film also depends on whether there is one.
    @Test func switchingFilmWithHalationOnStartsAfresh() async throws {
        let renderer = try Renderer(device: TestGPU.device)
        let source = TestImages.source(PixelSize(width: 600, height: 400), headroom: 8, gain: { x, _ in x < 300 ? 0 : 2 }) { x, _ in TestImages.gray(0.1 + 0.8 * Float(x) / 600) }
        var edits = settings { $0.light.contrast = 10; $0.halation.isOn = true; $0.grain.isOn = true; $0.hdr = false }
        for isOn in [false, true, false, true] {
            edits.film.isOn = isOn
            var request = RenderRequest(settings: edits, region: CGRect(x: 0, y: 0, width: 600, height: 400), scale: 1)
            let kept = try await renderer.render(request, source: source).read()
            request.caching = .none
            #expect(try await renderer.render(request, source: source).read().difference(from: kept) == 0, "\(isOn)")
        }
    }

    /// What's clear is nothing, not black: it doesn't darken the edge of what's cut out.
    @Test func cutOutPicturesHaveNoDarkOutline() async throws {
        let source = TestImages.source(PixelSize(width: 8000, height: 64)) { x, _ in x < 4000 ? SIMD4(0.5, 0.5, 0.5, 1) : SIMD4(0, 0, 0, 0) }
        for edits in [film { $0.film.format = .half }, film("fuji-velvia-50") { $0.film.format = .half; $0.halation.isOn = true }] {
            let request = RenderRequest(settings: edits, region: CGRect(x: 3900, y: 0, width: 200, height: 64), scale: 1)
            let row = try await Shared.renderer.render(request, source: source).read().row(32)
            for x in 60..<100 { #expect(abs(row[x].y / row[5].y - 1) < 0.02 && row[x].w == 1, "\(x): \(row[x].y) of \(row[5].y)") }
            #expect(row[100].w == 0)
        }
    }

    @Test func printSlidersRerunOnlyThePrint() async throws {
        let renderer = try Renderer(device: TestGPU.device), source = ramp()
        func computed(_ settings: EditSettings) async throws -> [Stage] {
            try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1), source: source).computed
        }
        #expect(try await computed(film()) == [.geometry, .light, .develop, .print])
        #expect(try await computed(film { $0.film.paper = "fuji-crystal-archive-dpii" }) == [.print])
        #expect(try await computed(film { $0.film.magenta = 10 }) == [.print])
        #expect(try await computed(film { $0.film.push = 1 }) == [.develop, .print])
        #expect(try await computed(film { $0.film.push = 1; $0.grading.balance = 10; $0.grading.shadows.saturation = 20 }) == [.finish])
    }

    @Test func tilesMeet() async throws {
        let source = TestImages.source(PixelSize(width: 600, height: 200), encoding: .sceneNeutral) { x, y in
            TestImages.gray(TestImages.noise(x / 7, y / 7) + (x > 290 && x < 310 && y > 90 && y < 110 ? 30 : 0))
        }
        let edits = film("fuji-superia-xtra-400") { $0.film.format = .half }, whole = try await Shared.renderer.whole(source, edits)
        for x in [0, 300] {
            var request = RenderRequest(settings: edits, region: CGRect(x: x, y: 0, width: 300, height: 200), scale: 1)
            request.caching = .none
            #expect(try await Shared.renderer.render(request, source: source).read().difference(from: whole.cropped(x: x, y: 0, width: 300, height: 200)) <= 0.001)
        }
    }
}
