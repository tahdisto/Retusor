import Edits
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

func gaussian(_ x: Int, _ y: Int, seed: UInt64) -> Float {
    let u = max(1e-6, TestImages.noise(x, y, seed: seed)), v = TestImages.noise(x, y, seed: seed &+ 1000)
    return sqrt(-2 * log(u)) * cos(2 * .pi * v)
}

func deviation(_ values: some Collection<Float>) -> Float {
    let mean = values.reduce(0, +) / Float(values.count)
    return sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count))
}

private func light(_ color: SIMD4<Float>) -> Float { color.x * 0.2627 + color.y * 0.6780 + color.z * 0.0593 }

@Suite struct DenoiseTests {
    private let noisyStep = TestImages.source(PixelSize(width: 400, height: 300)) { x, y in
        TestImages.gray(max(0, (x < 200 ? 0.2 : 0.6) + 0.03 * gaussian(x, y, seed: 7)))
    }

    @Test func denoiseSmoothsNoiseAndKeepsEdges() async throws {
        let result = try await Shared.renderer.whole(noisyStep, settings { $0.detail.noiseLuminance = 50 })
        let flat = (20..<180).flatMap { x in (20..<280).map { result[x, $0].y } }
        #expect(deviation(flat) <= 0.015)
        func column(_ x: Int) -> Float { (20..<280).map { result[x, $0].y }.reduce(0, +) / 260 }
        #expect(column(201) - column(198) >= 0.95 * 0.4)
        #expect(abs(column(100) - 0.2) < 0.01)
    }

    @Test func colorNoiseLeavesLuminance() async throws {
        let source = TestImages.source(PixelSize(width: 300, height: 300)) { x, y in
            let red = 0.03 * gaussian(x, y, seed: 3), blue = 0.05 * gaussian(x, y, seed: 5)
            // Color noise with no luminance in it.
            return SIMD4(0.3 + red, 0.3 - (0.2627 * red + 0.0593 * blue) / 0.6780, 0.3 + blue, 1)
        }
        let before = try await Shared.renderer.whole(source, EditSettings())
        let after = try await Shared.renderer.whole(source, settings { $0.detail.noiseColor = 100 })
        func chroma(_ picture: PixelBuffer) -> Float { deviation((40..<260).flatMap { x in (40..<260).map { picture[x, $0].x - picture[x, $0].y } }) }
        #expect(chroma(after) <= 0.3 * chroma(before))
        for index in stride(from: 0, to: before.values.count, by: 97) { #expect(abs(light(after.values[index]) - light(before.values[index])) <= 0.005) }
    }

    @Test func aFittedPhotoIsCleanedTheSameWay() async throws {
        let edits = settings { $0.detail.noiseLuminance = 60 }
        let full = try await Shared.renderer.whole(noisyStep, edits), fit = try await Shared.renderer.whole(noisyStep, edits, scale: 0.5)
        #expect(fit.size == PixelSize(width: 200, height: 150))
        var difference: Float = 0
        for y in 0..<150 { for x in 0..<200 {
            let sum = full[2 * x, 2 * y] + full[2 * x + 1, 2 * y] + full[2 * x, 2 * y + 1] + full[2 * x + 1, 2 * y + 1]
            difference += abs(sum.y / 4 - fit[x, y].y)
        } }
        #expect(difference / 30000 < 0.01)
    }

    /// At exactly half size a point falls on a pixel, and rounding may put it on either side.
    @Test func aHalvedTileIsCleanedLikeTheWhole() async throws {
        let size = PixelSize(width: 389, height: 428), edits = settings { $0.detail.noiseLuminance = 80 }
        let photo = TestImages.source(size) { x, y in
            let block = (x / 37 + y / 23) % 3
            return TestImages.gray(block == 0 ? 0 : block == 1 ? 0.08 : 0.75)
        }
        func render(_ region: CGRect) async throws -> PixelBuffer {
            var request = RenderRequest(settings: edits, region: region, scale: 0.5)
            request.caching = .none
            return try await Shared.renderer.render(request, source: photo).read()
        }
        let whole = try await render(CGRect(origin: .zero, size: size.cgSize))
        for start in stride(from: 40, through: 120, by: 2) {
            let part = try await render(CGRect(x: start, y: start, width: 156, height: 172))
            #expect(part.difference(from: whole.cropped(x: start / 2, y: start / 2, width: part.size.width, height: part.size.height)) < 0.002, "\(start)")
        }
    }

    @Test func aRegionIsCleanedLikeTheWhole() async throws {
        let edits = settings { $0.detail.noiseLuminance = 60; $0.detail.noiseColor = 40; $0.geometry.angle = 4 }
        let full = try await Shared.renderer.whole(noisyStep, edits)
        var request = RenderRequest(settings: edits, region: CGRect(x: 150, y: 100, width: 80, height: 60), scale: 1)
        request.caching = .none
        let part = try await Shared.renderer.render(request, source: noisyStep)
        #expect(part.computed == [.denoise, .geometry])
        #expect(part.read().difference(from: full.cropped(x: 150, y: 100, width: 80, height: 60)) <= 0.002)
    }
}
