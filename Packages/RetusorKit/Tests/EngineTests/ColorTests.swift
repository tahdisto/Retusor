import Edits
import Foundation
import TestSupport
import Testing
import simd
@testable import Engine

/// An sRGB color as linear Rec.2020.
private func srgb(_ red: Float, _ green: Float, _ blue: Float) -> SIMD3<Float> {
    let linear = SIMD3(red, green, blue).map(decoded)
    return simd_float3x3(rows: [SIMD3(0.6274, 0.3293, 0.0433), SIMD3(0.0691, 0.9195, 0.0114), SIMD3(0.0164, 0.0880, 0.8956)]) * linear
}

private func decoded(_ value: Float) -> Float { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
private func encoded(_ value: Float) -> Float { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }
private func chroma(_ color: SIMD3<Float>) -> Float { color.max() - color.min() }
private extension SIMD3<Float> { func map(_ change: (Float) -> Float) -> Self { SIMD3(change(x), change(y), change(z)) } }

@Suite struct ColorTests {
    @Test func mixerTouchesOnlyItsColor() async throws {
        let settings = settings { $0.mixer.saturation[5] = -100; $0.mixer.luminance[5] = 40; $0.mixer.hue[5] = 30 }
        let blue = srgb(0.2, 0.3, 0.9), red = srgb(0.8, 0.2, 0.15), gray = SIMD3<Float>(repeating: 0.4)
        #expect(chroma(try await developed(blue, settings)) <= chroma(blue) * 0.1)
        #expect(abs(try await developed(red, settings) - red).max() <= 0.005)
        #expect(abs(try await developed(gray, settings) - gray).max() <= 0.005)
    }

    @Test func mixerHasNoSeams() async throws {
        let wheel = TestImages.source(PixelSize(width: 360, height: 24)) { x, _ in
            let part = Float(x) / 60, rising = 1 - abs(part.truncatingRemainder(dividingBy: 2) - 1)
            let color: SIMD3<Float> = switch x / 60 {
            case 0: SIMD3(1, rising, 0)
            case 1: SIMD3(rising, 1, 0)
            case 2: SIMD3(0, 1, rising)
            case 3: SIMD3(0, rising, 1)
            case 4: SIMD3(rising, 0, 1)
            default: SIMD3(1, 0, rising)
            }
            let soft = color * 0.5 + 0.25
            return SIMD4(srgb(soft.x, soft.y, soft.z), 1)
        }
        for (name, slider) in [("hue", \MixerSettings.hue), ("saturation", \.saturation), ("luminance", \.luminance)] {
            let row = try await Shared.renderer.whole(wheel, settings {
                $0.mixer[keyPath: slider] = (0..<8).map { $0 % 2 == 0 ? 100 : -100 }
            }).row(12)
            for x in 0..<360 {
                let jump = abs(row[x] - row[(x + 1) % 360]).max()
                #expect(jump <= 0.05, "\(name) \(x)°: \(jump)")
            }
        }
    }

    @Test func saturationMinusHundredIsGray() async throws {
        for color in [srgb(0.9, 0.3, 0.1), srgb(0.1, 0.2, 0.95), srgb(0.3, 0.8, 0.4)] {
            #expect(chroma(try await developed(color, settings { $0.color.saturation = -100 })) <= 0.002)
        }
    }

    @Test func saturationKeepsColorsInRange() async throws {
        let result = try await developed(srgb(1, 0.1, 0), settings { $0.color.saturation = 100; $0.color.vibrance = 100 })
        #expect(result.min() >= 0 && result.max() <= 1 && result.x > result.y)
    }

    @Test func vibranceFavorsMutedColors() async throws {
        let muted = srgb(0.45, 0.5, 0.58), vivid = srgb(0.1, 0.35, 0.95), vibrant = settings { $0.color.vibrance = 100 }
        let mutedGain = chroma(try await developed(muted, vibrant)) / chroma(muted) - 1
        let vividGain = chroma(try await developed(vivid, vibrant)) / chroma(vivid) - 1
        #expect(mutedGain > 0.2 && mutedGain >= 2 * vividGain)
    }

    @Test func curvePointLandsWhereItIsPut() async throws {
        let gray = decoded(0.5)
        var points = CurveSettings.linear
        points.insert(CurvePoint(x: 0.5, y: 0.7), at: 1)
        let all = try await developed(SIMD3(repeating: gray), settings { $0.curve.rgb = points })
        #expect((0..<3).allSatisfy { abs(encoded(all[$0]) - 0.7) < 0.005 })
        let red = try await developed(SIMD3(repeating: gray), settings { $0.curve.red = points })
        #expect(abs(encoded(red.x) - 0.7) < 0.005 && abs(red.y - gray) < 0.001 && abs(red.z - gray) < 0.001)
    }

    @Test func slidersRerunOnlyWhatFollows() async throws {
        let renderer = try Renderer(device: TestGPU.device), source = ramp()
        func computed(_ settings: EditSettings) async throws -> [Stage] {
            try await renderer.render(RenderRequest(settings: settings, region: CGRect(x: 0, y: 0, width: 512, height: 32), scale: 1), source: source).computed
        }
        var edits = settings { $0.light.exposure = 0.5 }
        _ = try await computed(edits)
        edits.grading.shadows.saturation = 40
        #expect(try await computed(edits) == [.finish])
        edits.light.exposure = 0.7
        #expect(try await computed(edits) == [.tone, .develop, .finish])
        // A wheel's hue with no saturation changes nothing.
        edits.grading.midtones.hue = 200
        #expect(try await computed(edits).contains(.geometry) == false)
    }

    @Test func gradingShadows() async throws {
        let blue = settings { $0.grading.shadows.hue = 240; $0.grading.shadows.saturation = 100 }
        let dark = try await developed(SIMD3(repeating: 0.03), blue), light = try await developed(SIMD3(repeating: 0.9), blue)
        #expect(dark.z - 0.03 >= 0.01 && dark.z > dark.x && dark.z > dark.y)
        #expect(abs(light - 0.9).max() <= 0.01)
        #expect(try await developed(SIMD3(repeating: 0), blue) == .zero)
    }

    @Test func gradingBalanceMovesTheBorder() async throws {
        func blue(_ balance: Double) async throws -> Float {
            let color = try await developed(SIMD3(repeating: 0.12), settings {
                $0.grading.shadows.hue = 240; $0.grading.shadows.saturation = 60; $0.grading.balance = balance
            })
            return color.z - color.x
        }
        #expect(try await blue(-80) > blue(0))
        #expect(try await blue(0) > blue(80))
    }
}
