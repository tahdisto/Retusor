import CoreGraphics
import Edits
import Foundation
import TestSupport
import Testing
@testable import Engine

/// `peak` is how many times brighter than white the picture may get.
@Suite struct HDRTests {
    private let renderer = try! Renderer(device: TestGPU.device)
    private let size = PixelSize(width: 32, height: 16)

    /// A gray photo whose gain map adds 2 stops on the right.
    private func photo(_ light: Float = 0.9) -> SourceImage {
        TestImages.source(size, headroom: 4, gain: { x, _ in x < 16 ? 0 : 2 }) { _, _ in TestImages.gray(light) }
    }

    private func frame(_ source: SourceImage, _ settings: EditSettings = EditSettings(), peak: Double) async throws -> RenderedFrame {
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: source.size.cgSize), scale: 1)
        request.peak = peak
        return try await renderer.render(request, source: source)
    }

    private func light(_ source: SourceImage, _ settings: EditSettings = EditSettings(), peak: Double, x: Int = 28) async throws -> Float {
        try await frame(source, settings, peak: peak).read()[x, 8].y
    }

    @Test func aPhotoWithAGainMapShowsWhatTheScreenCan() async throws {
        let photo = photo()
        #expect(photo.isHDR(EditSettings()))
        #expect(abs(try await light(photo, peak: 4) - 3.6) < 0.01)
        // Half of the way there in stops, half of the map.
        #expect(abs(try await light(photo, peak: 2) - 1.8) < 0.01)
        #expect(abs(try await light(photo, peak: 1) - 0.9) < 0.002)
        #expect(abs(try await light(photo, peak: 4, x: 4) - 0.9) < 0.002)
        // No more than it has.
        #expect(abs(try await light(photo, peak: 16) - 3.6) < 0.01)
    }

    @Test func switchedOffItLooksAsItAlwaysDid() async throws {
        var settings = EditSettings()
        settings.hdr = false
        #expect(!photo().isHDR(settings))
        #expect(abs(try await light(photo(), settings, peak: 4) - 0.9) < 0.002)
    }

    @Test func anOrdinaryPhotoHasToBeAsked() async throws {
        let plain = TestImages.source(size) { _, _ in TestImages.gray(0.8) }
        var settings = EditSettings()
        settings.light.exposure = 1
        #expect(!plain.isHDR(settings))
        let before = try await light(plain, settings, peak: 4)
        settings.hdr = true
        let after = try await light(plain, settings, peak: 4)
        #expect(before <= 1 && abs(after - 1.6) < 0.02)
    }

    @Test func nothingGoesPastThePeak() async throws {
        let source = TestImages.source(PixelSize(width: 64, height: 8), headroom: 8, gain: { _, _ in 3 }) { x, _ in TestImages.gray(Float(x) / 63) }
        var settings = EditSettings()
        settings.light.exposure = 3
        settings.curve.lights = 40
        let picture = try await frame(source, settings, peak: 3).read()
        for x in 1..<64 {
            #expect(picture[x, 4].y <= 3.001 && picture[x, 4].y >= picture[x - 1, 4].y - 0.002, "\(x): \(picture[x, 4].y)")
        }
        #expect(picture[63, 4].y > 2.9)
    }

    @Test func rawKeepsItsGrayAndGainsItsLights() async throws {
        let raw = TestImages.source(PixelSize(width: 64, height: 8), encoding: .sceneNeutral, headroom: 6) { x, _ in TestImages.gray(x < 32 ? 0.18 : 6) }
        var settings = EditSettings()
        let ordinary = try await frame(raw, settings, peak: 4).read()
        #expect(ordinary[50, 4].y <= 1)
        settings.hdr = true
        let bright = try await frame(raw, settings, peak: 4).read(), limited = try await frame(raw, settings, peak: 1).read()
        #expect(abs(bright[10, 4].y - 0.18) < 0.004 && abs(bright[50, 4].y - 4) < 0.02)
        #expect(limited.difference(from: ordinary) < 0.002)
    }

    /// Curves and grading are made for 0…1. Brighter light takes what they do to white and keeps its extra stops.
    @Test func theLastStagesLeaveTheExtraLight() async throws {
        var settings = EditSettings()
        settings.curve.lights = 10
        settings.grading.shadows.hue = 220
        settings.grading.shadows.saturation = 30
        #expect(abs(try await light(photo(1), settings, peak: 4) - 4) < 0.05)
    }

    @Test func clippedMeansPastThePeak() async throws {
        let histogram = try await renderer.histogram(frame(photo(), peak: 4)), ordinary = try await renderer.histogram(frame(photo(1), peak: 1))
        #expect(histogram.clippedHighlights == 0 && ordinary.clippedHighlights == 1)
        #expect(try await renderer.histogram(frame(photo(1), peak: 4)).clippedHighlights == 0.5)
    }

    /// What a screen can't show at the moment is still in the photo and in its file. The marks agree with the histogram.
    @Test func whatIsClippedIsTheSameOnEveryScreen() async throws {
        func marked(_ light: Float, peak: Double) async throws -> [Bool] {
            let photo = photo(light)
            var request = RenderRequest(settings: EditSettings(), region: CGRect(origin: .zero, size: size.cgSize), scale: 1, overlay: .clipping(highlights: true, shadows: true))
            request.peak = peak
            let picture = try await renderer.render(request, source: photo).read(), plain = try await frame(photo, peak: peak).read()
            return [4, 28].map { picture[$0, 8] != plain[$0, 8] }
        }
        for peak in [1.0, 2, 4, 8] {
            // White, and 4 where the map brightens it: neither is the end of what HDR holds.
            #expect(try await marked(1, peak: peak) == [false, false], "\(peak)")
            #expect(try await marked(2, peak: peak) == [false, true], "\(peak)")
            #expect(try await marked(0, peak: peak) == [true, true], "\(peak)")
        }
    }

    /// Its map says how much brighter lights are, not how to bring back what was clipped: nothing was.
    @Test func aProRAWsMapIsForHDROnly() async throws {
        let size = PixelSize(width: 32, height: 16)
        let plain = TestImages.source(size, encoding: .sceneApple) { x, _ in TestImages.gray(Float(x) / 32) }
        let mapped = TestImages.source(size, encoding: .sceneApple, headroom: 2, gain: { x, _ in Float(x) / 32 }) { x, _ in TestImages.gray(Float(x) / 32) }
        for (exposure, highlights) in [(-1.0, 0.0), (0, -60), (1, 20)] {
            var settings = EditSettings()
            settings.light.exposure = exposure
            settings.light.highlights = highlights
            let one = try await frame(plain, settings, peak: 1).read(), other = try await frame(mapped, settings, peak: 1).read()
            #expect(one.difference(from: other) < 0.002, "\(exposure), \(highlights)")
        }
    }
}
