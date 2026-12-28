import CoreGraphics
import Edits
import Film
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

func halation(_ change: (inout EditSettings) -> Void = { _ in }) -> EditSettings {
    settings {
        $0.halation.isOn = true
        change(&$0)
    }
}

@Suite struct HalationTests {
    /// A frame of 24 megapixels, but only a strip of it, with a lamp of 3 × 3 pixels in the middle.
    private static let strip = PixelSize(width: 5712, height: 256)
    private func lamp(_ light: SIMD3<Float> = SIMD3(repeating: 400), at: SIMD2<Int> = SIMD2(2856, 128), around: Float = 0.02) -> SourceImage {
        TestImages.source(Self.strip) { x, y in abs(x - at.x) <= 1 && abs(y - at.y) <= 1 ? SIMD4(light, 1) : TestImages.gray(around) }
    }

    private func render(_ source: SourceImage, _ settings: EditSettings, _ region: CGRect = CGRect(x: 2728, y: 0, width: 256, height: 256), scale: Double = 1) async throws -> PixelBuffer {
        var request = RenderRequest(settings: settings, region: region, scale: scale)
        request.caching = .none
        return try await Shared.renderer.render(request, source: source).read()
    }

    private let bare: (inout EditSettings) -> Void = { $0.halation.antiHalation = 0; $0.halation.scatter = 0; $0.halation.highlightRecovery = 0 }

    @Test(arguments: [Float(0.05), 0.5, 0.85]) func aFlatFieldStaysAsItIs(gray: Float) async throws {
        for color in [SIMD3(repeating: gray), SIMD3(gray, gray / 3, gray / 9)] {
            for edits in [halation(), halation(bare)] { #expect(simd_distance(try await developed(color, edits), color) < 0.001 * gray + 0.0003) }
            let onFilm = try await developed(color, film { bare(&$0); $0.halation.isOn = true }), without = try await developed(color, film())
            #expect(simd_distance(onFilm, without) < 0.003)
        }
    }

    @Test(arguments: [(FilmFormat.small, 183.0, 36.0), (.medium67, 183, 70), (.sheet, 183, 120)])
    func theRingIsWhereItShouldBe(format: FilmFormat, micrometers: Double, side: Double) async throws {
        // On a larger film the same light is on fewer pixels. The ring has to stay under white.
        let picture = try await render(lamp(SIMD3(repeating: Float(4000 * pow(36 / side, 2)))), halation { bare(&$0); $0.film.format = format })
        let expected = micrometers / 1000 * Double(Self.strip.width) / side, row = (0..<120).map { Double(picture[128 + $0, 128].x) }
        // The steepest rise away from the lamp, within 5% or the pixel of the coarse copy it's worked out on.
        let from = Int(expected / 2), rises = (from..<118).map { row[$0 + 1] - row[$0 - 1] }
        let found = Double(from + (rises.firstIndex(of: rises.max()!) ?? 0)), coarse = (expected / 5).rounded(.up)
        #expect(abs(found - expected) <= max(min(coarse, 2), 0.05 * expected), "\(found) of \(expected)")
    }

    @Test func theHaloIsRedThenOrange() async throws {
        func ring(_ penetration: Double) async throws -> SIMD4<Float> {
            try await render(lamp(), halation { bare(&$0); $0.halation.penetration = penetration })[128 + 36, 128] - 0.02
        }
        let red = try await ring(0), orange = try await ring(60)
        #expect(red.x > 0.001 && abs(red.y) < 0.0005 && abs(red.z) < 0.0005, "\(red)")
        #expect(orange.x > orange.y && orange.y > orange.z && orange.z > 0.0002, "\(orange)")
        // Red light has nothing for the other layers.
        let lit = try await render(lamp(SIMD3(400, 0, 0)), halation { bare(&$0); $0.halation.penetration = 100 })[128 + 36, 128]
        #expect(lit.x > 0.021 && lit.y <= 0.0201)
    }

    @Test func noLightIsLost() async throws {
        let source = lamp(SIMD3(repeating: 0.9), around: 0), edits = halation { bare(&$0); $0.halation.antiHalation = 30; $0.halation.highlightRecovery = 0 }
        let whole = CGRect(x: 2600, y: 0, width: 512, height: 256)
        let before = try await render(source, EditSettings(), whole).values.reduce(0) { $0 + Double($1.x) }, after = try await render(source, edits, whole).values.reduce(0) { $0 + Double($1.x) }
        #expect(abs(after / before - 1) < 0.02, "\(after / before)")
    }

    @Test func theHaloIsTheSameInTilesAndZoomed() async throws {
        let edits = halation { $0.halation.antiHalation = 0; $0.halation.highlightRecovery = 2 }, source = lamp(SIMD3(repeating: 60)), whole = try await render(source, edits)
        for x in stride(from: 0, to: 256, by: 64) {
            let part = try await render(source, edits, CGRect(x: 2728 + x, y: 0, width: 64, height: 256))
            #expect(part.difference(from: whole.cropped(x: x, y: 0, width: 64, height: 256)) <= 0.002, "\(x)")
        }
        let small = try await render(source, edits, scale: 0.25)
        for (x, y) in [(32 + 8, 32), (32 + 10, 32), (32, 32 + 14), (4, 4)] {
            let mean = (0..<16).reduce(Float(0)) { $0 + whole[x * 4 + $1 % 4, y * 4 + $1 / 4].x } / 16
            #expect(abs(small[x, y].x - mean) < 0.004 + 0.1 * abs(mean - 0.02), "\(x), \(y): \(small[x, y].x) \(mean)")
        }
    }

    @Test func aLampOutsideTheTileStillLightsIt() async throws {
        let edits = halation(bare), source = lamp(), beside = try await render(source, edits, CGRect(x: 2870, y: 100, width: 64, height: 64))
        #expect(beside.values.map(\.x).max()! > 0.03)
    }

    /// The camera kept only that these were at least white.
    @Test func recoveryLiftsOnlyWhatWasClipped() async throws {
        func glow(_ light: Float, _ stops: Double) async throws -> Float {
            try await render(lamp(SIMD3(repeating: light)), halation { bare(&$0); $0.halation.highlightRecovery = stops })[128 + 36, 128].x - 0.02
        }
        let clipped = try await (glow(1, 0), glow(1, 3)), under = try await (glow(0.85, 0), glow(0.85, 3))
        #expect(clipped.1 > 4 * clipped.0 && abs(under.1 - under.0) < 0.0002, "\(clipped) \(under)")
    }

    /// On a film too, whose light is worked out from the picture's.
    @Test(arguments: [0.5, 0.25, 0.125]) func aHaloOnFilmIsAsStrongAtEveryZoom(scale: Double) async throws {
        let photo = TestImages.source(PixelSize(width: 3200, height: 2400)) { x, y in TestImages.gray(abs(x - 1600) < 40 && abs(y - 1200) < 40 ? 1 : 0.02) }
        for recovery in [0.0, 3] {
            let edits = film { $0.halation.isOn = true; $0.halation.antiHalation = 0; $0.halation.highlightRecovery = recovery }
            var without = edits
            without.halation.isOn = false
            func added(_ scale: Double) async throws -> Double {
                let region = CGRect(x: 1440, y: 1040, width: 320, height: 320), with = try await render(photo, edits, region, scale: scale), plain = try await render(photo, without, region, scale: scale)
                var sum = 0.0
                for y in 0..<with.size.height {
                    for x in 0..<with.size.width where max(abs((Double(x) + 0.5) / scale - 160), abs((Double(y) + 0.5) / scale - 160)) > 64 { sum += Double(with[x, y].x - plain[x, y].x) }
                }
                return sum / scale / scale
            }
            let ratio = try await added(scale) / added(1)
            #expect(abs(ratio - 1) < (scale < 0.2 ? 0.15 : 0.12), "\(recovery): \(ratio)")
        }
    }

    /// What was clipped is found on the photo's own pixels: at the edge of a lamp a smaller picture mixes it with the dark.
    @Test(arguments: [(0.5, 40), (0.25, 40), (0.125, 40), (0.3, 40), (0.25, 3)] as [(Double, Int)]) func aHaloIsAsStrongAtEveryZoom(scale: Double, half: Int) async throws {
        let size = PixelSize(width: 3200, height: 2400), edits = halation { $0.halation.antiHalation = 30 }
        var edge = 0.0
        for isMapped in [false, true] {
            let photo = TestImages.source(size, headroom: isMapped ? 16 : 1, gain: isMapped ? { x, y in abs(x - 1600) < half && abs(y - 1200) < half ? 4 : 0 } : nil) { x, y in
                abs(x - 1600) < half && abs(y - 1200) < half ? TestImages.gray(1) : TestImages.gray(0.02)
            }
            // The light added outside the lamp, over the same places.
            func added(_ scale: Double, _ recovery: Double) async throws -> Double {
                var edits = edits
                edits.hdr = false
                edits.halation.highlightRecovery = recovery
                let side = CGFloat(2 * half + 240), region = CGRect(x: 1600 - side / 2, y: 1200 - side / 2, width: side, height: side), picture = try await render(photo, edits, region, scale: scale)
                var sum = 0.0
                for y in 0..<picture.size.height {
                    for x in 0..<picture.size.width where max(abs((Double(x) + 0.5) / scale - side / 2), abs((Double(y) + 0.5) / scale - side / 2)) > Double(half) + 12 { sum += Double(picture[x, y].x) - 0.02 }
                }
                return sum / scale / scale
            }
            // Rendered pixels cut the ring's places elsewhere, whatever its light.
            if !isMapped { edge = try await added(scale, 0) / added(1, 0) }
            let ratio = try await added(scale, 3) / added(1, 3)
            #expect(abs(ratio / edge - 1) < 0.1, "\(scale) \(half) \(isMapped): \(ratio) \(edge)")
        }
    }

    /// Switched on and nothing else touched, it's there to see around a lamp the camera clipped, and doesn't take over.
    @Test func aLampHasAVisibleHaloAtOnce() async throws {
        func encoded(_ x: Float) -> Float { (x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055) * 255 }
        let source = TestImages.source(Self.strip) { x, y in hypot(Float(x - 2856), Float(y - 128)) < 28 ? TestImages.gray(1) : TestImages.gray(0.004) }
        for edits in [halation(), film { $0.halation.isOn = true }] {
            var without = edits
            without.halation.isOn = false
            let glow = try await render(source, edits)[128 + 34, 128], dark = try await render(source, without)[128 + 34, 128]
            let more = encoded(glow.x) - encoded(dark.x)
            #expect(more > 12 && more < 90 && encoded(glow.x) > encoded(glow.y) + 4, "\(more)")
        }
    }

    /// A ProRAW's lamp ends at white too, whatever its map says of it.
    @Test func recoveryWorksOnAProRAWWithAMap() async throws {
        func glow(_ stops: Double) async throws -> Float {
            let source = TestImages.source(Self.strip, encoding: .sceneApple, headroom: 8, gain: { x, y in abs(x - 2856) <= 5 && abs(y - 128) <= 5 ? 3 : 0 }) { x, y in
                abs(x - 2856) <= 3 && abs(y - 128) <= 3 ? TestImages.gray(1) : TestImages.gray(0.02)
            }
            return try await render(source, halation { bare(&$0); $0.halation.highlightRecovery = stops })[128 + 36, 128].x
        }
        #expect(try await glow(6) > glow(0) + 0.05)
    }

    /// The map says how bright the lamp was, so what's guessed for lamps without one isn't added to it.
    @Test func recoveryIsNotAddedToTheMap() async throws {
        func glow(_ stops: Double, isOnFilm: Bool) async throws -> Float {
            let source = TestImages.source(Self.strip, headroom: 16, gain: { x, y in abs(x - 2856) <= 5 && abs(y - 128) <= 5 ? 4 : 0 }) { x, y in
                abs(x - 2856) <= 3 && abs(y - 128) <= 3 ? TestImages.gray(1) : TestImages.gray(0.02)
            }
            return try await render(source, halation { bare(&$0); $0.halation.highlightRecovery = stops; $0.film.isOn = isOnFilm; $0.halation.antiHalation = 50 })[128 + 36, 128].x
        }
        for isOnFilm in [false, true] {
            #expect(abs(try await glow(3, isOnFilm: isOnFilm) - glow(0, isOnFilm: isOnFilm)) < 0.002, "\(isOnFilm)")
            #expect(try await glow(7, isOnFilm: isOnFilm) > glow(0, isOnFilm: isOnFilm) + 0.02, "\(isOnFilm)")
        }
    }

    /// The gain map knows how bright the lamp was, whether the photo is shown in HDR or not.
    @Test func theGainMapLightsTheHalo() async throws {
        let source = { (stops: Float) in
            TestImages.source(Self.strip, headroom: 16, gain: { x, y in abs(x - 2856) <= 4 && abs(y - 128) <= 4 ? stops : 0 }) { x, y in
                abs(x - 2856) <= 3 && abs(y - 128) <= 3 ? TestImages.gray(0.88) : TestImages.gray(0.02)
            }
        }
        let edits = halation { bare(&$0); $0.hdr = false }
        let plain = try await render(source(0), edits)[128 + 36, 128].x - 0.02, mapped = try await render(source(4), edits)[128 + 36, 128].x - 0.02
        #expect(mapped > 8 * plain && plain > 0, "\(mapped) \(plain)")
        #expect(abs(try await render(source(4), edits)[10, 10].x - 0.02) < 0.001)
    }

    @Test func hdrIsKept() async throws {
        let source = TestImages.source(PixelSize(width: 64, height: 64), headroom: 8, gain: { _, _ in 3 }) { _, _ in TestImages.gray(0.8) }
        var request = RenderRequest(settings: halation(), region: CGRect(x: 0, y: 0, width: 64, height: 64), scale: 1)
        request.peak = 8
        let frame = try await Shared.renderer.render(request, source: source)
        #expect(frame.peak == 8 && abs(log2(frame.read()[32, 32].y / 6.4)) < 0.1)
    }

    /// Nothing but the halo changes: a RAW is developed as it is without.
    @Test(arguments: [SourceImage.Encoding.display, .sceneNeutral, .sceneApple]) func developmentStaysAsItWas(encoding: SourceImage.Encoding) async throws {
        for gray in [Float(0.03), 0.18, 0.7] {
            let with = try await developed(gray, halation { $0.light.contrast = 20 }, encoding: encoding), without = try await developed(gray, settings { $0.light.contrast = 20 }, encoding: encoding)
            #expect(abs(with - without) < 0.002, "\(gray): \(with) \(without)")
        }
    }

    @Test func onlyTheStagesThatFollowRunAgain() async throws {
        let renderer = try Renderer(device: TestGPU.device), source = ramp()
        func computed(_ settings: EditSettings) async throws -> [Stage] {
            try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1), source: source).computed
        }
        #expect(try await computed(halation()) == [.geometry, .light, .print])
        #expect(try await computed(halation { $0.halation.scatter = 20 }) == [.light, .print])
        #expect(try await computed(halation { $0.halation.scatter = 20; $0.film.exposure = 2; $0.film.paper = "x" }) == [])
    }
}
