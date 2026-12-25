import CoreGraphics
import Edits
import Foundation
import TestSupport
import Testing
@testable import Engine

/// What an audit found, each as it was met by a person using the app.
@Suite struct AuditTests {
    private let renderer = try! Renderer(device: TestGPU.device)

    /// Past some tint the light would have no blue at all, and gray turned from vivid blue to green in one step.
    @Test func tintNeverTurnsTheOtherWay() async throws {
        for (temperature, start) in [(2700.0, 10.0), (3200, 0), (5200, 0), (7000, 0), (9500, -20)] {
            let raw = TestImages.source(PixelSize(width: 8, height: 8), encoding: .sceneNeutral, asShot: WhitePoint(temperature: temperature, tint: start)) { _, _ in TestImages.gray(0.18) }
            for chosen in [2000.0, temperature] {
                var last: Float?
                for tint in stride(from: 0.0, through: 150, by: 10) {
                    var settings = EditSettings()
                    settings.color.whiteBalance = .kelvin(temperature: chosen, tint: tint)
                    let pixel = try await renderer.whole(raw, settings)[4, 4]
                    // Toward magenta there's ever less green.
                    if let last { #expect(pixel.y <= last + 0.004, "as shot \(temperature), \(chosen) K, tint \(tint): \(pixel)") }
                    last = pixel.y
                    // Colder than it was taken, a photo goes blue, never green.
                    #expect(pixel.min() >= 0 && (tint <= start || pixel.y <= pixel.z + 0.004), "as shot \(temperature), \(chosen) K, tint \(tint): \(pixel)")
                }
            }
        }
    }

    @Test func theWholeCircleOfHuesEndsWhereItBegan() {
        #expect(ColorWheel.even(360) == 389.23 && ColorWheel.even(0) == 29.23)
        #expect(stride(from: 0.0, to: 360, by: 1).allSatisfy { ColorWheel.even($0) < ColorWheel.even($0 + 1) })
    }

    /// Pixels a code or two apart in the dark, which look the same, have to go on looking the same.
    @Test func hazeOverADarkSkyHasNoSpecks() async throws {
        let codes: [Float] = [0, 1 / 255 / 12.92, 2 / 255 / 12.92]
        let sky = TestImages.source(PixelSize(width: 64, height: 64)) { x, y in TestImages.gray(codes[Int(TestImages.noise(x, y) * 2.999)]) }
        for (exposure, shadows) in [(1.0, 0.0), (0, 50), (2, 100)] {
            var settings = EditSettings()
            settings.effects.dehaze = -20
            settings.light.exposure = exposure
            settings.light.shadows = shadows
            let values = try await renderer.whole(sky, settings).values.map { 1.055 * pow($0.y, 1 / 2.4) - 0.055 }
            #expect(values.max()! - values.min()! < 6 / 255, "exposure \(exposure), shadows \(shadows): \(values.min()! * 255) to \(values.max()! * 255)")
        }
    }

    /// A dragged crop starts between two pixels.
    @Test func fixingAberrationLeavesACroppedPhotoSharp() async throws {
        let size = PixelSize(width: 2000, height: 1200)
        // Soft-edged squares, red a little larger than the rest, and a fine pattern in green.
        func scene(_ x: Double, _ y: Double) -> Float {
            func edge(_ value: Double) -> Float { let part = value / 50 - floor(value / 50); return Float(min(1, max(0, min(part, 1 - part) * 50 - 7.5))) }
            return 0.08 + edge(x) * edge(y) * (0.3 + 0.4 * TestImages.noise(Int(floor(x / 50)) + 50, Int(floor(y / 50)) + 50))
        }
        let fringed = TestImages.source(size) { x, y in
            let (x0, y0) = (Double(x) + 0.5 - 1000, Double(y) + 0.5 - 600)
            return SIMD4(scene(x0 / 1.0015, y0 / 1.0015), scene(x0, y0) + (x % 2 == 0 ? 0.02 : -0.02), scene(x0, y0), 1)
        }
        #expect(ChromaticAberration.measure(fringed) != .none)
        var settings = EditSettings()
        settings.geometry.crop = CGRect(x: 100.5 / 2000, y: 0.25, width: 0.5, height: 0.5)
        let plain = try await renderer.whole(fringed, settings)
        settings.optics.removeChromaticAberration = true
        let fixed = try await renderer.whole(fringed, settings)
        func contrast(_ picture: PixelBuffer) -> Float { (20..<900).reduce(0) { $0 + abs(picture[$1, 300].y - picture[$1 + 1, 300].y) } / 880 }
        #expect(contrast(plain) > 0.035 && contrast(fixed) > contrast(plain) * 0.95, "\(contrast(plain)) and \(contrast(fixed))")
    }

    /// Fine detail at the size of the window, compared with what a good filter keeps.
    @Test func aPhotoFittedToTheWindowKeepsItsDetail() async throws {
        for width in [1200, 1680] {
            let scale = 600 / Double(width)
            let photo = TestImages.source(PixelSize(width: width, height: 64)) { x, _ in TestImages.gray(0.4 + 0.2 * sin(Float(x) * Float(scale) * 0.23 * 2 * .pi)) }
            let row = try await renderer.whole(photo, EditSettings(), scale: scale)
            let values = (100..<500).map { row[$0, row.size.height / 2].y }
            #expect((values.max()! - values.min()!) / 0.4 > 0.9, "\(width): \((values.max()! - values.min()!) / 0.4)")
        }
    }

    /// Fabric, roofs and leaves have detail too fine for the screen, which would show as patterns that aren't there.
    @Test func detailTooFineForTheWindowMakesNoPattern() async throws {
        for width in [1010, 1200, 1680, 2100] {
            let scale = 600 / Double(width)
            for cycles in [0.6, 0.7] {
                let photo = TestImages.source(PixelSize(width: width, height: 64)) { x, _ in TestImages.gray(0.4 + 0.2 * sin(Float(x) * Float(scale * cycles) * 2 * .pi)) }
                let row = try await renderer.whole(photo, EditSettings(), scale: scale), values = (100..<500).map { row[$0, row.size.height / 2].y }
                #expect((values.max()! - values.min()!) / 0.4 < 0.33, "\(width), \(cycles): \((values.max()! - values.min()!) / 0.4)")
            }
        }
    }

    @Test func afterAFailedRenderTheNextIsRight() async throws {
        let photo = TestImages.source(PixelSize(width: 256, height: 256)) { x, y in TestImages.gray(0.05 + 0.5 * TestImages.noise(x / 32, y / 32)) }
        var settings = EditSettings()
        settings.light.shadows = 60
        settings.effects.clarity = 60
        await #expect(throws: EngineError.self) {
            _ = try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 17000, height: 10), scale: 1), source: photo)
        }
        let after = try await renderer.whole(photo, settings), fresh = try await Renderer(device: TestGPU.device).whole(photo, settings)
        #expect(after.difference(from: fresh) < 0.001)
    }

    // MARK: Work that needn't be done again

    private func request(_ settings: EditSettings, _ photo: SourceImage, scale: Double) -> RenderRequest {
        RenderRequest(settings: settings, region: CGRect(origin: .zero, size: renderer.outputSize(settings, source: photo).cgSize), scale: scale)
    }

    /// The filter's input is the same wherever perspective puts it.
    @Test func perspectiveDoesNotCleanThePhotoAgain() async throws {
        let photo = TestImages.source(PixelSize(width: 1600, height: 1200)) { x, y in TestImages.gray(TestImages.noise(x, y)) }
        var settings = EditSettings()
        settings.detail.noiseLuminance = 40
        for vertical in [5.0, 9, 14, 20] {
            settings.geometry.vertical = vertical
            let frame = try await renderer.render(request(settings, photo, scale: 0.5), source: photo)
            #expect(frame.computed.contains(.denoise) == (vertical == 5), "\(vertical)")
        }
    }

    /// The histogram's small copy keeps its own results and leaves the screen's alone.
    @Test func theHistogramsCopyIsCachedApart() async throws {
        let photo = TestImages.source(PixelSize(width: 800, height: 600)) { x, y in TestImages.gray(TestImages.noise(x, y)) }
        var settings = EditSettings()
        settings.light.exposure = 0.5
        settings.curve.lights = 10
        _ = try await renderer.render(request(settings, photo, scale: 1), source: photo)
        var small = request(settings, photo, scale: 0.25)
        small.caching = .histogram
        _ = try await renderer.render(small, source: photo)
        settings.curve.lights = 20
        small.settings = settings
        #expect(try await renderer.render(small, source: photo).computed == [.finish])
        #expect(try await renderer.render(request(settings, photo, scale: 1), source: photo).computed == [.finish])
    }
}
