import Edits
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct EffectsTests {

    /// Smooth blotches of several sizes, like a photo out of focus.
    private func scenery(_ size: PixelSize) -> SourceImage {
        func smooth(_ x: Int, _ y: Int, _ cell: Int, _ seed: UInt64) -> Float {
            let fx = Float(x % cell) / Float(cell), fy = Float(y % cell) / Float(cell), i = x / cell, j = y / cell
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            let top = TestImages.noise(i, j, seed: seed) * (1 - sx) + TestImages.noise(i + 1, j, seed: seed) * sx
            let bottom = TestImages.noise(i, j + 1, seed: seed) * (1 - sx) + TestImages.noise(i + 1, j + 1, seed: seed) * sx
            return top * (1 - sy) + bottom * sy
        }
        return TestImages.source(size) { x, y in
            let light = 0.05 + 0.5 * smooth(x, y, 160, 1) + 0.2 * smooth(x, y, 40, 2) + 0.08 * smooth(x, y, 8, 3)
            return SIMD4(light, light * (0.7 + 0.3 * smooth(x, y, 90, 4)), light * (0.5 + 0.5 * smooth(x, y, 120, 5)), 1)
        }
    }

    @Test func flatFieldIsUntouched() async throws {
        let everything = settings { $0.effects.texture = 100; $0.effects.clarity = 100; $0.detail.sharpenAmount = 150; $0.detail.sharpenRadius = 100 }
        #expect(abs(try await developed(0.3, everything) - 0.3) <= 0.001)
    }

    @Test func textureAndClarityWorkOnTheirScale() async throws {
        func contrast(period: Float, _ settings: EditSettings) async throws -> Float {
            let waves = TestImages.source(PixelSize(width: 1600, height: 240)) { x, _ in TestImages.gray(0.3 + 0.03 * sin(Float(x) / period * 2 * .pi)) }
            let row = try await Shared.renderer.whole(waves, settings).row(120)[640..<960].map(\.y)
            return deviation(row)
        }
        let texture = settings { $0.effects.texture = 100 }, clarity = settings { $0.effects.clarity = 100 }
        let fine = try await contrast(period: 5, EditSettings()), broad = try await contrast(period: 80, EditSettings())
        #expect(try await contrast(period: 5, texture) >= 1.2 * fine)
        #expect(try await contrast(period: 80, clarity) >= 1.15 * broad)
        #expect(try await contrast(period: 80, texture) <= 1.1 * broad)
        #expect(try await contrast(period: 5, settings { $0.effects.texture = -100 }) < 0.8 * fine)
    }

    @Test func clarityLeavesNoHalo() async throws {
        let edge = TestImages.source(PixelSize(width: 800, height: 200)) { x, _ in TestImages.gray(x < 400 ? 0.05 : 0.7) }
        let row = try await Shared.renderer.whole(edge, settings { $0.effects.clarity = 100 }).row(100).map(\.y)
        #expect(row[0..<395].allSatisfy { abs($0 / 0.05 - 1) < 0.08 } && row[405...].allSatisfy { abs($0 / 0.7 - 1) < 0.08 })
    }

    @Test func dehazeRestoresContrast() async throws {
        let hazy = TestImages.source(PixelSize(width: 600, height: 400)) { x, y in TestImages.gray(0.5 * TestImages.noise(x / 6, y / 6) + 0.4) }
        func range(_ settings: EditSettings) async throws -> Float {
            let pixels = try await Shared.renderer.whole(hazy, settings)
            #expect(pixels.values.allSatisfy { $0.min() >= 0 })
            let sorted = pixels.values.map(\.y).sorted()
            return sorted[sorted.count * 95 / 100] - sorted[sorted.count * 5 / 100]
        }
        let before = try await range(EditSettings())
        #expect(try await range(settings { $0.effects.dehaze = 100 }) >= 1.3 * before)
        #expect(try await range(settings { $0.effects.dehaze = -100 }) < 0.9 * before)
    }

    @Test func sharpenMaskingProtectsFlatNoise() async throws {
        let step = TestImages.source(PixelSize(width: 400, height: 200)) { x, y in
            TestImages.gray((x < 200 ? 0.2 : 0.5) * (1 + 0.04 * (TestImages.noise(x, y) - 0.5)))
        }
        func measure(_ settings: EditSettings) async throws -> (noise: Float, edge: Float) {
            let result = try await Shared.renderer.whole(step, settings)
            let flat = (20..<120).flatMap { x in (50..<150).map { result[x, $0].y } }
            func column(_ x: Int) -> Float { (50..<150).map { result[x, $0].y }.reduce(0, +) / 100 }
            return (deviation(flat), column(200) - column(199))
        }
        var sharp = settings { $0.detail.sharpenAmount = 100 }
        let before = try await measure(EditSettings()), open = try await measure(sharp)
        #expect(open.noise > 1.2 * before.noise && open.edge > 1.05 * before.edge)
        sharp.detail.sharpenMasking = 100
        let masked = try await measure(sharp)
        #expect(masked.noise <= 1.05 * before.noise)
        #expect(masked.edge >= 1.05 * before.edge)
    }

    @Test func sharpenMaskIsShownAsGray() async throws {
        let step = TestImages.source(PixelSize(width: 200, height: 100)) { x, _ in TestImages.gray(x < 100 ? 0.2 : 0.5) }
        var request = RenderRequest(settings: settings { $0.detail.sharpenAmount = 40; $0.detail.sharpenMasking = 80 },
                                    region: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1)
        request.overlay = .sharpenMask
        let mask = try await Shared.renderer.render(request, source: step).read()
        #expect(mask[100, 50].x > 0.9 && mask[20, 50] == SIMD4(0, 0, 0, 1))
    }

    @Test func vignetteFollowsTheCrop() async throws {
        let white = TestImages.source(PixelSize(width: 600, height: 400)) { _, _ in TestImages.gray(0.8) }
        let dark = settings { $0.effects.vignetteAmount = -100; $0.geometry.crop = CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5) }
        let result = try await Shared.renderer.whole(white, dark)
        #expect(result.size == PixelSize(width: 300, height: 200))
        #expect(abs(result[150, 100].y - 0.8) <= 0.002)
        #expect(result[0, 0].y <= 0.4)
        for (x, y) in [(3, 5), (40, 20), (90, 90)] {
            #expect(abs(result[x, y].y - result[299 - x, y].y) < 0.002 && abs(result[x, y].y - result[x, 199 - y].y) < 0.002)
        }
        // The Crop tab shows the same vignette in the same place.
        var request = RenderRequest(settings: dark, region: CGRect(x: 0, y: 0, width: 600, height: 400), scale: 1)
        request.showsWholeFrame = true
        let whole = try await Shared.renderer.render(request, source: white).read()
        #expect(abs(whole[450, 200].y - 0.8) <= 0.002 && abs(whole[300, 100].y - result[0, 0].y) < 0.002)
    }

    @Test func fitLooksLikeFullSize() async throws {
        let everything = settings {
            $0.effects.texture = 60; $0.effects.clarity = 50; $0.effects.dehaze = 40; $0.effects.vignetteAmount = -40
            $0.detail.sharpenAmount = 80; $0.detail.sharpenRadius = 30
        }
        let photo = scenery(PixelSize(width: 1200, height: 800))
        let full = try await Shared.renderer.whole(photo, everything), fit = try await Shared.renderer.whole(photo, everything, scale: 0.25)
        var difference: Float = 0
        for y in 0..<200 {
            for x in 0..<300 {
                var sum = SIMD4<Float>.zero
                for dy in 0..<4 { for dx in 0..<4 { sum += full[x * 4 + dx, y * 4 + dy] } }
                difference += abs(sum / 16 - fit[x, y]).max()
            }
        }
        #expect(difference / 60000 <= 0.02)
    }

    /// What's clear isn't black: there's nothing there to set the edge off from.
    @Test(arguments: [1, 0.5, 0.3]) func aCutoutHasNoRim(scale: Double) async throws {
        let disk = TestImages.source(PixelSize(width: 600, height: 400)) { x, y in SIMD4(0.6, 0.6, 0.6, Float(min(1, max(0, 120.5 - hypot(Double(x) - 300, Double(y) - 200))))) }
        let changes: [(String, (inout EditSettings) -> Void)] = [
            ("dehaze", { $0.effects.dehaze = 100 }), ("texture", { $0.effects.texture = 100 }), ("less texture", { $0.effects.texture = -100 }), ("clarity", { $0.effects.clarity = 100 }),
            ("sharpening", { $0.detail.sharpenAmount = 100 }), ("noise", { $0.detail.noiseLuminance = 100 }), ("noise and texture", { $0.detail.noiseLuminance = 100; $0.effects.texture = 100 }),
        ]
        for (name, change) in changes {
            let picture = try await Shared.renderer.whole(disk, settings(change), scale: scale), row = Int(200 * scale), middle = picture[Int(300 * scale), row].y
            for x in stride(from: 330, through: 417, by: 3) { #expect(abs(picture[Int(Double(x) * scale), row].y - middle) < 0.02, "\(name) at \(x)") }
        }
    }

    @Test func tilesMatchTheWholePicture() async throws {
        let everything = settings { $0.effects.texture = 80; $0.effects.clarity = 60; $0.detail.sharpenAmount = 120; $0.detail.sharpenRadius = 100; $0.detail.sharpenMasking = 30 }
        let photo = scenery(PixelSize(width: 500, height: 300))
        let full = try await Shared.renderer.whole(photo, everything)
        var request = RenderRequest(settings: everything, region: CGRect(x: 130, y: 70, width: 100, height: 90), scale: 1)
        request.caching = .none
        let tile = try await Shared.renderer.render(request, source: photo).read()
        #expect(tile.difference(from: full.cropped(x: 130, y: 70, width: 100, height: 90)) <= 0.002)
    }
}
