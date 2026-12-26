import CoreGraphics
import Edits
import Foundation
import Testing
import TestSupport
@testable import Engine

@Suite struct DetailScaleTests {
    /// Fine stripes on gray, `scale` times as large as on a photo of 1200 pixels.
    private func stripes(_ scale: Double) throws -> SourceImage {
        try TestImages.source(PixelSize(width: Int(1200 * scale), height: Int(600 * scale))) { x, _ in
            TestImages.gray(Float(0.2 + 0.05 * sin(Double(x) / scale * 2 * .pi / 24)))
        }
    }

    private func render(_ source: SourceImage, _ settings: EditSettings, detail: Double) async throws -> [Float] {
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: source.size.cgSize), scale: 1)
        request.caching = .none
        request.detailScale = detail
        let picture = try await Shared.renderer.render(request, source: source).read()
        let y = source.size.height / 2
        return (source.size.width / 4..<source.size.width * 3 / 4).map { picture[$0, y].y }
    }

    /// How much stronger the stripes became.
    private func gain(_ scale: Double, detail: Double) async throws -> Double {
        var sharp = EditSettings()
        sharp.detail.sharpenAmount = 80
        sharp.effects.texture = 60
        let source = try stripes(scale), plain = try await render(source, EditSettings(), detail: detail), changed = try await render(source, sharp, detail: detail)
        return Double((changed.max()! - changed.min()!) / (plain.max()! - plain.min()!))
    }

    @Test func sharpeningFollowsTheScale() async throws {
        let photo = try await gain(1, detail: 1), frame = try await gain(1 / 3, detail: 1 / 3), wrong = try await gain(1 / 3, detail: 1)
        #expect(photo > 1.05 && abs((frame - 1) / (photo - 1) - 1) < 0.2, "\(photo) \(frame)")
        #expect(abs((wrong - 1) / (photo - 1) - 1) > 0.2, "\(wrong)")
    }

    @Test func oneIsWhatItWas() async throws {
        let source = try stripes(0.1)
        // Of what's drawn on the canvas at any zoom, radii are what they were before there was such a scale.
        for zoom in [1, 0.37, 1.0 / 3, 0.0625] {
            let plan = try RenderPlan(RenderRequest(settings: EditSettings(), region: CGRect(origin: .zero, size: source.size.cgSize), scale: zoom), source: source)
            #expect(plan.detailScale == plan.scale)
        }
    }
}
