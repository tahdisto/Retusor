import Edits
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct ToneTests {
    @Test func exposureIsInStops() async throws {
        #expect(abs(try await developed(0.2, settings { $0.light.exposure = 1 }) - 0.4) < 0.002)
        #expect(abs(try await developed(0.2, settings { $0.light.exposure = -1 }) - 0.1) < 0.002)
    }

    @Test func highlightsRecoverTheGainMap() async throws {
        func lamps(_ highlights: Double) async throws -> (Float, Float) {
            let settings = settings { $0.light.highlights = highlights }
            return (try await developed(1, settings, headroom: 4, gain: 1), try await developed(1, settings, headroom: 4, gain: 2))
        }
        let untouched = try await lamps(0), recovered = try await lamps(-100)
        #expect(untouched.0 == untouched.1)
        #expect(recovered.1 - recovered.0 >= 0.05)
        #expect(recovered.1 <= 1)
    }

    @Test func loweringExposureRevealsTheGainMap() async throws {
        let darker = settings { $0.light.exposure = -2 }
        let dim = try await developed(1, darker, headroom: 4, gain: 0), lamp = try await developed(1, darker, headroom: 4, gain: 2)
        #expect(abs(dim - 0.25) < 0.002 && lamp > 0.9)
    }

    @Test func gainMapFadesInWithoutAJump() async throws {
        let before = try await developed(1, EditSettings(), headroom: 8, gain: 3)
        #expect(abs(try await developed(1, settings { $0.light.highlights = -1 }, headroom: 8, gain: 3) - before) <= 0.01)
        // Two hundredths of a stop darker is 0.014 by itself.
        #expect(abs(try await developed(1, settings { $0.light.exposure = -0.02 }, headroom: 8, gain: 3) - before) <= 0.015)
    }

    @Test(arguments: [\LightSettings.contrast, \.highlights, \.shadows, \.whites, \.blacks], [-100.0, 100])
    func toneSlidersKeepGrayNeutralAndMonotone(_ slider: WritableKeyPath<LightSettings, Double> & Sendable, _ value: Double) async throws {
        let row = try await Shared.renderer.whole(ramp(), settings { $0.light[keyPath: slider] = value }).row(16)
        #expect(row.allSatisfy { abs($0.x - $0.y) <= 0.002 && abs($0.y - $0.z) <= 0.002 })
        #expect(zip(row, row.dropFirst()).allSatisfy { $1.y >= $0.y - 0.0005 })
        #expect(row[0].y == 0)
    }

    @Test func eachSliderMovesItsOwnTones() async throws {
        func change(_ gray: Float, _ slider: WritableKeyPath<LightSettings, Double> & Sendable) async throws -> Float {
            try await developed(gray, settings { $0.light[keyPath: slider] = 60 }) / gray
        }
        #expect(try await change(0.6, \.highlights) > 1.1)
        #expect(abs(try await change(0.03, \.highlights) - 1) < 0.02)
        #expect(try await change(0.7, \.whites) > 1.05)
        #expect(try await change(0.004, \.blacks) > 1.3)
        #expect(abs(try await change(0.5, \.blacks) - 1) < 0.02)
        #expect(try await change(0.4, \.contrast) > 1.05)
        #expect(try await change(0.06, \.contrast) < 0.9)
        #expect(abs(try await change(0.18, \.contrast) - 1) < 0.01)
    }

    @Test func shadowsLiftShadowsOnly() async throws {
        let lifted = settings { $0.light.shadows = 100 }
        #expect(try await developed(0.02, lifted) >= 0.03)
        #expect(abs(try await developed(0.9, lifted) - 0.9) <= 0.018)
    }

    @Test func shadowsKeepTheirTexture() async throws {
        // Fine stripes in a dark field next to a bright one: the field rises, the stripes keep their contrast.
        let source = TestImages.source(PixelSize(width: 512, height: 256)) { x, _ in
            TestImages.gray(x < 256 ? (x / 2 % 2 == 0 ? 0.02 : 0.03) : 0.8)
        }
        let row = try await Shared.renderer.whole(source, settings { $0.light.shadows = 100 }).row(128)
        #expect(row[100].y > 0.04 || row[102].y > 0.04)
        let ratio = max(row[100].y, row[102].y) / min(row[100].y, row[102].y)
        #expect(ratio > 1.4 && ratio < 1.6)
        #expect(abs(row[400].y - 0.8) < 0.02)
    }

    @Test func extremeSettingsStayFinite() async throws {
        let colors: [SIMD3<Float>] = [.zero, SIMD3(repeating: 1e-6), SIMD3(repeating: 1), SIMD3(repeating: 16), SIMD3(0, 0.5, 16), SIMD3(16, 0, 0), SIMD3(0, 0, 1e-6)]
        for encoding in [SourceImage.Encoding.display, .sceneNeutral, .sceneApple] {
            for pattern in 0..<4 {
                var extreme = EditSettings()
                for (index, field) in LightSettings.fields.enumerated() {
                    let high = pattern == 1 || (pattern == 2 && index % 2 == 0) || (pattern == 3 && index % 2 == 1)
                    extreme.light[keyPath: field.path] = high ? field.range.upperBound : field.range.lowerBound
                }
                for color in colors {
                    let result = try await developed(color, extreme, encoding: encoding, headroom: 4, gain: 2)
                    #expect((0..<3).allSatisfy { result[$0].isFinite && result[$0] >= 0 && result[$0] <= 1 }, "\(encoding) \(pattern) \(color) → \(result)")
                }
            }
        }
    }
}
