import Edits
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct OpticsTests {
    /// Where a dark-to-bright step along `row` crosses its middle, near `x`.
    private func crossing(_ row: [Float], near x: Int, reach: Int = 12) -> Float {
        let part = Array(row[(x - reach)...(x + reach)]), middle = (part.min()! + part.max()!) / 2
        for index in 1..<part.count where (part[index - 1] - middle) * (part[index] - middle) <= 0 && part[index] != part[index - 1] {
            return Float(x - reach + index - 1) + (middle - part[index - 1]) / (part[index] - part[index - 1])
        }
        return .nan
    }

    @Test func aberrationIsMeasuredAndRemoved() async throws {
        let size = PixelSize(width: 2000, height: 1200), center = SIMD2<Float>(1000, 600)
        // Soft-edged squares of different brightness; red is the same picture a little larger, blue a little smaller.
        func scene(_ point: SIMD2<Float>) -> Float {
            func edge(_ value: Float) -> Float {
                let cell = value / 50, part = cell - floor(cell)
                return min(1, max(0, min(part, 1 - part) * 50 - 8 + 0.5))
            }
            return 0.08 + edge(point.x) * edge(point.y) * (0.3 + 0.4 * TestImages.noise(Int(point.x / 50), Int(point.y / 50)))
        }
        let photo = TestImages.source(size) { x, y in
            let point = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - center
            return SIMD4(0.9 * scene(center + point / 1.0015), scene(center + point), 0.7 * scene(center + point / 0.999), 1)
        }
        func shift(_ settings: EditSettings) async throws -> (red: Float, blue: Float) {
            let row = try await Shared.renderer.whole(photo, settings).row(625)
            let red = row.map(\.x), green = row.map(\.y), blue = row.map(\.z)
            let places = [58, 1908, 1958]
            return (places.map { abs(crossing(red, near: $0) - crossing(green, near: $0)) }.max()!, places.map { abs(crossing(blue, near: $0) - crossing(green, near: $0)) }.max()!)
        }
        let before = try await shift(EditSettings()), after = try await shift(settings { $0.optics.removeChromaticAberration = true })
        #expect(before.red > 1 && before.blue > 0.7)
        #expect(after.red < 0.2 && after.blue < 0.2)
    }

    @Test func aCleanPhotoHasNoAberration() {
        let photo = TestImages.source(PixelSize(width: 800, height: 600)) { x, y in TestImages.gray(0.1 + 0.6 * TestImages.noise(x / 20, y / 20)) }
        let found = ChromaticAberration.measure(photo)
        #expect(abs(found.red - 1) < 0.0002 && abs(found.blue - 1) < 0.0002)
        let flat = TestImages.source(PixelSize(width: 300, height: 200)) { _, _ in TestImages.gray(0.4) }
        #expect(ChromaticAberration.measure(flat) == ChromaticAberration(red: 1, blue: 1))
        #expect(ChromaticAberration.measure(TestImages.source(PixelSize(width: 3, height: 2)) { _, _ in TestImages.gray(0.4) }) == ChromaticAberration(red: 1, blue: 1))
    }

    @Test func defringeRemovesPurpleEdgeOnly() async throws {
        let purple = SIMD3<Float>(0.28, 0.12, 0.6)
        let photo = TestImages.source(PixelSize(width: 400, height: 200)) { x, _ in
            // Dark branch, three pixels of fringe, white sky; and a purple shirt far from any edge.
            switch x { case ..<100: SIMD4(0.03, 0.03, 0.03, 1); case 100..<103: SIMD4(purple, 1); case 103..<200: SIMD4(0.9, 0.9, 0.9, 1); default: SIMD4(purple, 1) }
        }
        let result = try await Shared.renderer.whole(photo, settings { $0.optics.purpleAmount = 100 })
        func chroma(_ color: SIMD4<Float>) -> Float { max(color.x, color.y, color.z) - min(color.x, color.y, color.z) }
        #expect(chroma(result[101, 100]) <= 0.4 * chroma(SIMD4(purple, 0)))
        #expect(abs(result[300, 100] - SIMD4(purple, 1)).max() <= 0.01)
        let green = try await Shared.renderer.whole(photo, settings { $0.optics.greenAmount = 100 })
        #expect(abs(green[101, 100] - SIMD4(purple, 1)).max() <= 0.01)
    }

    @Test func distortionStraightensAGrid() async throws {
        let size = PixelSize(width: 1200, height: 800)
        let bend = GeometryTransform(uncropped: GeometrySettings(), distortion: 70, source: size)
        // Straight lines as a lens with the opposite distortion would draw them.
        let photo = TestImages.source(size) { x, y in
            let straight = bend.outputPoint(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
            return TestImages.gray(Float(max(0, 1 - abs(straight.y - 120) / 3)))
        }
        func bow(_ settings: EditSettings) async throws -> Float {
            var request = RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 1200, height: 800), scale: 1)
            request.showsWholeFrame = true
            let result = try await Shared.renderer.render(request, source: photo).read()
            let heights = stride(from: 100, to: 1100, by: 50).map { x -> Float in
                let column = (40..<200).map { result[x, $0].y }, sum = column.reduce(0, +)
                return zip(40..<200, column).reduce(0) { $0 + Float($1.0) * $1.1 } / sum
            }
            return heights.max()! - heights.min()!
        }
        #expect(try await bow(EditSettings()) > 5)
        #expect(try await bow(settings { $0.optics.distortion = 70 }) < 0.5)
    }
}
