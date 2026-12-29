import CoreGraphics
import Edits
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct HistogramTests {
    private func frame(_ source: SourceImage, _ settings: EditSettings = EditSettings(), overlay: Overlay? = nil) async throws -> RenderedFrame {
        let size = Shared.renderer.outputSize(settings, source: source)
        return try await Shared.renderer.render(RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: 1, overlay: overlay), source: source)
    }

    @Test func histogramCountsEveryPixel() async throws {
        let halves = TestImages.source(PixelSize(width: 101, height: 64)) { x, y in TestImages.gray((x + y * 101) % 2 == 0 ? 0 : 1) }
        let histogram = try await Shared.renderer.histogram(try await frame(halves))
        for channel in [histogram.red, histogram.green, histogram.blue, histogram.luminance] {
            #expect(channel.count == 256 && channel[0] == 1 && channel[255] == 1)
            #expect(channel[1..<255].allSatisfy { $0 == 0 })
        }
        #expect(abs(histogram.clippedHighlights - 0.5) < 1e-6 && abs(histogram.clippedShadows - 0.5) < 1e-6)
    }

    /// HDR light is all in the last bin, and more of red than of blue. That doesn't make the rest of red any less.
    @Test func channelsAreOnOneScale() async throws {
        let sunset = TestImages.source(PixelSize(width: 100, height: 20)) { x, _ in x < 60 ? SIMD4(1, 0.2, 0.2, 1) : TestImages.gray(0.2) }
        let histogram = try await Shared.renderer.histogram(try await frame(sunset))
        let gray = try #require(histogram.blue.firstIndex(of: 1))
        #expect(abs(histogram.red[gray] - 0.4) < 0.02 && abs(histogram.red[255] - 0.6) < 0.02)
    }

    @Test func histogramUsesTheScaleOfTheEye() async throws {
        // Middle gray sits near the middle, not at 18%.
        let gray = TestImages.source(PixelSize(width: 32, height: 32)) { _, _ in SIMD4(0.2140, 0.2140, 0.9, 1) }
        let histogram = try await Shared.renderer.histogram(try await frame(gray))
        #expect(abs(histogram.green.firstIndex(of: 1)! - 128) <= 1 && histogram.blue.firstIndex(of: 1)! > 235)
        #expect(histogram.clippedHighlights == 0 && histogram.clippedShadows == 0)
    }

    @Test func clippingOverlayMarksOnlyClipped() async throws {
        let bright = settings { $0.light.exposure = 0.5; $0.light.whites = 30 }, source = ramp()
        let plain = try await frame(source, bright).read(), marked = try await frame(source, bright, overlay: .clipping(highlights: true, shadows: true)).read()
        for x in 0..<512 {
            let isWhite = plain[x, 16].x >= 0.999, isBlack = plain[x, 16].x <= 0.0002
            #expect((marked[x, 16] == plain[x, 16]) == (!isWhite && !isBlack), "\(x)")
        }
        #expect(marked[511, 16].x > marked[511, 16].z && marked[0, 16].z > marked[0, 16].x)
        let highlightsOnly = try await frame(source, bright, overlay: .clipping(highlights: true, shadows: false)).read()
        #expect(highlightsOnly[0, 16] == plain[0, 16])
    }
}
