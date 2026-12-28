import CoreGraphics
import Edits
import Foundation
import Metal
import TestSupport
import Testing
import simd
@testable import Engine

/// A photo without its background.
@Suite struct CutoutTests {
    private static let size = PixelSize(width: 320, height: 240)
    private static let source = TestImages.source(size) { x, y in SIMD4(0.1 + 0.6 * Float(x) / 319, 0.1 + 0.6 * Float(y) / 239, (x / 20 + y / 20) % 2 == 0 ? 0.2 : 0.5, 1) }
    /// The left half of the photo.
    private static let left = half { x, _ in x < 40 }

    private static func half(_ isIn: (Int, Int) -> Bool) -> FoundMask {
        FoundMask(kind: .subject, size: PixelSize(width: 80, height: 60), weights: (0..<80 * 60).map { isIn($0 % 80, $0 / 80) ? 255 : 0 })!
    }

    private func frame(_ settings: EditSettings, _ source: SourceImage = source, scale: Double = 1, whole: Bool = false, overlay: Overlay? = nil) async throws -> RenderedFrame {
        let size = whole ? source.size : Shared.renderer.outputSize(settings, source: source)
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: scale, overlay: overlay)
        (request.caching, request.showsWholeFrame) = (.none, whole)
        return try await Shared.renderer.render(request, source: source)
    }

    @Test func onlyTheSubjectIsLeft() async throws {
        var settings = EditSettings()
        let plain = try await frame(settings)
        settings.cutout = Self.left
        let cut = try await frame(settings), before = plain.read(), after = cut.read()
        #expect(!plain.hasAlpha && cut.hasAlpha)
        for (x, y) in [(5, 5), (100, 120), (150, 230), (170, 10), (250, 120), (315, 235)] {
            #expect(after[x, y].w == (x < 160 ? 1 : 0), "\(x) \(y)")
            // Its color too, for whoever looks at pixels that are half there.
            #expect(simd_reduce_max(abs(after[x, y] - before[x, y]) * SIMD4(1, 1, 1, 0)) < 0.001)
        }
        // It fades over the edge of the mask, without steps.
        for x in 1..<320 { #expect(after[x, 100].w <= after[x - 1, 100].w + 0.001) }
        #expect((158...161).contains { after[$0, 100].w > 0.1 && after[$0, 100].w < 0.9 })
    }

    /// Light, film and what spreads in it are as they were with the background there.
    @Test(arguments: [false, true]) func theSubjectLooksAsItDid(isOnFilm: Bool) async throws {
        var settings = EditSettings()
        (settings.light.exposure, settings.effects.clarity, settings.curve.lights, settings.grading.shadows.saturation) = (0.5, 40, 20, 30)
        (settings.film.isOn, settings.halation.isOn, settings.grain.isOn) = (isOnFilm, isOnFilm, isOnFilm)
        let before = try await frame(settings).read()
        settings.cutout = Self.left
        let after = try await frame(settings).read()
        for y in stride(from: 2, to: 240, by: 9) { for x in stride(from: 2, to: 156, by: 7) { #expect(after[x, y] == before[x, y], "\(x) \(y)") } }
    }

    /// How much of a pixel is the subject, where neither the lens nor the mask is quite sharp.
    private static func soft(_ x: Double) -> Double { min(1, max(0, (166 - x) / 12)) }
    /// A red subject on blue, or on whatever it is, and what's between them is a bit of both.
    private static func fringed(_ behind: SIMD4<Float> = SIMD4(0.05, 0.3, 0.9, 1), gain: Float? = nil) -> SourceImage {
        TestImages.source(size, headroom: gain == nil ? 1 : 4, gain: gain.map { gain in { _, _ in gain } }) { x, _ in
            let share = Float(soft(Double(x) + 0.5))
            return subject * share + behind * (1 - share)
        }
    }
    private static let subject = SIMD4<Float>(0.6, 0.05, 0.03, 1)
    private static let softly = FoundMask(kind: .subject, size: PixelSize(width: 80, height: 60), weights: (0..<80 * 60).map { UInt8((soft(Double($0 % 80) * 4 + 2) * 255).rounded()) })!

    /// Hardly anything of the old background's color, which was up to half of it and more, is left where a pixel is only partly
    /// the subject: whatever it was, however large the picture is and whichever way it lies.
    @Test(arguments: [1, 0.5, 0.2, 0.08], [0, 12.0]) func theEdgeHasTheSubjectsColor(scale: Double, angle: Double) async throws {
        var settings = EditSettings()
        settings.geometry.angle = angle
        settings.grading.shadows.saturation = 20
        let red = TestImages.source(Self.size) { _, _ in Self.subject }, own = try await frame(settings, red, scale: scale).read()
        settings.cutout = Self.softly
        for behind in [SIMD4<Float>(0.05, 0.3, 0.9, 1), SIMD4(1, 1, 1, 1), SIMD4(0, 0, 0, 1)] {
            let cut = try await frame(settings, Self.fringed(behind), scale: scale).read()
            var worst: Float = 0, partly = 0
            for y in 0..<cut.size.height {
                for x in 0..<cut.size.width where cut[x, y].w > 0.05 {
                    if cut[x, y].w < 0.95 { partly += 1 }
                    worst = max(worst, simd_reduce_max(abs(cut[x, y] - own[x, y]) * SIMD4(1, 1, 1, 0)) * min(1, 2 * cut[x, y].w))
                }
            }
            #expect(partly > cut.size.height / 2 && worst < 0.08, "\(behind) \(worst)")
        }
    }

    /// Light above white stays as bright.
    @Test func theEdgeIsAsBrightAsTheSubject() async throws {
        var settings = EditSettings()
        settings.cutout = Self.softly
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: Self.size.cgSize), scale: 1)
        (request.caching, request.peak) = (.none, 4)
        let picture = try await Shared.renderer.render(request, source: Self.fringed(gain: 2)).read()
        #expect(picture[100, 100].x > 1.5 && picture[160, 100].w > 0.4 && picture[160, 100].w < 0.6)
        #expect(simd_reduce_max(abs(picture[160, 100] - picture[100, 100]) * SIMD4(1, 1, 1, 0)) < 0.15)
    }

    /// A photo is exported in pieces, and looks as if it weren't.
    @Test func piecesOfTheEdgeMeet() async throws {
        var settings = EditSettings()
        settings.cutout = Self.softly
        let whole = try await frame(settings, Self.fringed()).read()
        for left in [130, 155, 160] {
            var request = RenderRequest(settings: settings, region: CGRect(x: left, y: 90, width: 30, height: 40), scale: 1)
            request.caching = .none
            let piece = try await Shared.renderer.render(request, source: Self.fringed()).read()
            for y in 0..<40 { for x in 0..<30 { #expect(simd_reduce_max(abs(piece[x, y] - whole[left + x, 90 + y])) < 0.001, "\(left) \(x) \(y)") } }
        }
    }

    /// Hair that's nowhere solid has nothing beside it to take a color from.
    @Test func whatIsThinKeepsItsColor() async throws {
        var settings = EditSettings()
        let before = try await frame(settings).read()
        settings.cutout = FoundMask(kind: .subject, size: PixelSize(width: 80, height: 60), weights: (0..<80 * 60).map { $0 % 80 == 40 ? 150 : 0 })
        let after = try await frame(settings).read()
        for x in 159...164 { #expect(after[x, 100].w > 0.1 && simd_reduce_max(abs(after[x, 100] - before[x, 100]) * SIMD4(1, 1, 1, 0)) < 0.001) }
    }

    /// Whichever way the photo lies.
    @Test func itGoesWithTheCrop() async throws {
        var settings = EditSettings()
        settings.cutout = Self.left
        settings.geometry.quarterTurns = 1
        // Clockwise: what was on the left is on top.
        let turned = try await frame(settings).read()
        #expect(turned[120, 20].w == 1 && turned[120, 300].w == 0)
        settings.geometry = GeometrySettings()
        settings.geometry.crop = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        let cropped = try await frame(settings).read()
        #expect(cropped[70, 100].w == 1 && cropped[90, 100].w == 0)
        // All of the photo, as while cropping, and a small version of it.
        let whole = try await frame(settings, whole: true).read(), small = try await frame(settings, scale: 0.25).read()
        #expect(whole[150, 100].w == 1 && whole[170, 100].w == 0 && small[17, 25].w == 1 && small[23, 25].w == 0)
        settings.optics.distortion = 60
        settings.geometry.crop = GeometrySettings().crop
        let bent = try await frame(settings).read()
        #expect(bent[10, 10].w == 1 && bent[310, 10].w == 0)
    }

    @Test func clearPhotosStayClear() async throws {
        let clear = TestImages.source(Self.size) { x, y in SIMD4(0.4, 0.4, 0.4, 1) * (y < 120 ? 1 : 0) }
        var settings = EditSettings()
        #expect(try await frame(settings, clear).hasAlpha)
        settings.cutout = Self.left
        let picture = try await frame(settings, clear).read()
        #expect(picture[50, 50].w == 1 && picture[250, 50].w == 0 && picture[50, 200].w == 0 && picture[250, 200].w == 0)
    }

    /// What isn't there anymore has no tones, and isn't clipped.
    @Test func theHistogramIsOfWhatIsLeft() async throws {
        let two = TestImages.source(Self.size) { x, _ in TestImages.gray(x < 160 ? 0.2 : 1) }
        var settings = EditSettings()
        #expect(try await Shared.renderer.histogram(frame(settings, two)).clippedHighlights == 0.5)
        settings.cutout = Self.left
        let histogram = try await Shared.renderer.histogram(frame(settings, two))
        #expect(histogram.clippedHighlights < 0.02 && histogram.luminance[255] < 0.02)
        let marked = try await frame(settings, two, overlay: .clipping(highlights: true, shadows: true)).read()
        #expect(marked[250, 100].w == 0)
    }

    /// The same photo with another subject, and then with all of it.
    @Test func anotherSubjectIsSeenAtOnce() async throws {
        func corner(_ cutout: FoundMask?) async throws -> Float {
            var settings = EditSettings()
            settings.cutout = cutout
            let request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: Self.size.cgSize), scale: 1)
            return try await Shared.renderer.render(request, source: Self.source).read()[20, 20].w
        }
        #expect(try await corner(Self.left) == 1)
        #expect(try await corner(Self.half { x, _ in x >= 40 }) == 0)
        #expect(try await corner(nil) == 1)
        #expect(try await corner(Self.half { x, _ in x >= 40 }) == 0)
    }
}
