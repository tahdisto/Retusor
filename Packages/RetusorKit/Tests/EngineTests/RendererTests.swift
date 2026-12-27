import Edits
import Metal
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct RendererTests {
    private let renderer: Renderer
    private let noise = TestImages.source(PixelSize(width: 257, height: 131)) { x, y in
        SIMD4(TestImages.noise(x, y, seed: 1), TestImages.noise(x, y, seed: 2), TestImages.noise(x, y, seed: 3), 1)
    }

    init() throws { renderer = try Renderer(device: TestGPU.device) }

    private func smooth(_ size: PixelSize) -> SourceImage {
        TestImages.source(size) { x, y in
            SIMD4(0.5 + 0.4 * sin(Float(x) / 9), 0.5 + 0.4 * cos(Float(y) / 7), Float(x + y) / Float(size.width + size.height), 1)
        }
    }

    @Test func identityReturnsTheSource() async throws {
        let request = RenderRequest(settings: EditSettings(), region: CGRect(x: 0, y: 0, width: 257, height: 131), scale: 1)
        let frame = try await renderer.render(request, source: noise)
        #expect(frame.computed == [.geometry])
        let result = frame.read()
        #expect(result.size == PixelSize(width: 257, height: 131))
        var worst: Float = 0
        for y in 0..<131 {
            for x in 0..<257 {
                let expected = SIMD4(TestImages.noise(x, y, seed: 1), TestImages.noise(x, y, seed: 2), TestImages.noise(x, y, seed: 3), 1)
                worst = max(worst, abs(result[x, y] - expected).max())
            }
        }
        #expect(worst <= 0.0005)
    }

    @Test func regionMatchesFullRender() async throws {
        let source = smooth(PixelSize(width: 400, height: 300))
        var settings = EditSettings()
        settings.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.7, height: 0.7)
        settings.geometry.angle = 5
        settings.geometry.vertical = 20
        let full = try await renderer.whole(source, settings)
        let part = try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 100, y: 60, width: 64, height: 64), scale: 1), source: source).read()
        #expect(part.difference(from: full.cropped(x: 100, y: 60, width: 64, height: 64)) <= 0.002)
    }

    @Test func downscalingAveragesInsteadOfSkipping() async throws {
        // One-pixel stripes at a quarter of the size are an even gray.
        let stripes = TestImages.source(PixelSize(width: 512, height: 512)) { x, _ in TestImages.gray(x % 2 == 0 ? 0 : 1) }
        let small = try await renderer.whole(stripes, EditSettings(), scale: 0.25)
        #expect(small.size == PixelSize(width: 128, height: 128))
        for y in 8..<120 { #expect(abs(small[y, y].x - 0.5) < 0.02) }
    }

    @Test func rotationIsClockwiseAndCentered() async throws {
        // A white square right of the center moves below it after a quarter turn.
        let source = TestImages.source(PixelSize(width: 101, height: 101)) { x, y in TestImages.gray(x > 80 && abs(y - 50) < 8 ? 1 : 0) }
        var settings = EditSettings()
        settings.geometry.quarterTurns = 1
        let result = try await renderer.whole(source, settings)
        #expect(result[50, 90].x > 0.99 && result[90, 50].x < 0.01)
    }

    @Test func repeatedRequestIsFree() async throws {
        let request = RenderRequest(settings: EditSettings(), region: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1)
        let first = try await renderer.render(request, source: noise)
        let second = try await renderer.render(request, source: noise)
        #expect(second.computed.isEmpty)
        #expect(second.read().difference(from: first.read()) == 0)
        var moved = request
        moved.region.origin.x = 30
        #expect(try await renderer.render(moved, source: noise).computed == [.geometry])
    }

    @Test func overlappingRequestsBothFinish() async throws {
        let sources = [0.25, 0.75].map { value in TestImages.source(PixelSize(width: 300, height: 200)) { _, _ in TestImages.gray(Float(value)) } }
        let renderer = renderer
        try await withThrowingTaskGroup(of: (Int, Float).self) { group in
            for index in 0..<20 {
                group.addTask {
                    let region = CGRect(x: index, y: 0, width: 150, height: 150)
                    let frame = try await renderer.render(RenderRequest(settings: EditSettings(), region: region, scale: 1), source: sources[index % 2])
                    return (index, frame.read()[70, 70].x)
                }
            }
            for try await (index, value) in group { #expect(value == (index % 2 == 0 ? 0.25 : 0.75)) }
        }
    }

    @Test func alphaFollowsGeometry() async throws {
        let source = TestImages.source(PixelSize(width: 64, height: 32)) { x, _ in SIMD4(0.6, 0.4, 0.2, x < 32 ? 0.5 : 1) }
        var settings = EditSettings()
        settings.geometry.flippedHorizontally = true
        let result = try await renderer.whole(source, settings)
        #expect(abs(result[50, 16].w - 0.5) < 0.001 && result[10, 16].w == 1)
        #expect(abs(result[50, 16].x - 0.6) < 0.002)
    }

    @Test func cornersOutsideThePhotoAreClear() async throws {
        let source = TestImages.source(PixelSize(width: 100, height: 100)) { _, _ in TestImages.gray(1) }
        var settings = EditSettings()
        settings.geometry.angle = 45
        var request = RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1)
        request.showsWholeFrame = true
        let result = try await renderer.render(request, source: source).read()
        #expect(result[1, 1].w == 0 && result[50, 50].w == 1)
    }

    @Test func anEmptyRegionIsRefused() async {
        let request = RenderRequest(settings: EditSettings(), region: .zero, scale: 1)
        await #expect(throws: EngineError.self) { try await renderer.render(request, source: noise) }
    }
}
