import Edits
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct WhiteBalanceTests {
    private let daylight = WhitePoint(temperature: 5200, tint: 8)

    private func raw(_ color: SIMD3<Float>) -> SourceImage {
        TestImages.source(PixelSize(width: 24, height: 24), encoding: .sceneNeutral, asShot: daylight) { _, _ in SIMD4(color, 1) }
    }

    @Test func theCamerasOwnBalanceChangesNothing() async throws {
        let color = SIMD3<Float>(0.3, 0.2, 0.1)
        let untouched = try await developed(color, EditSettings(), encoding: .sceneNeutral, asShot: daylight)
        let same = try await developed(color, settings { $0.color.whiteBalance = .kelvin(temperature: 5200, tint: 8) }, encoding: .sceneNeutral, asShot: daylight)
        #expect(abs(same - untouched).max() < 0.001)
    }

    @Test func warmerAndMagentaGoTheRightWay() async throws {
        let warm = try await developed(SIMD3(repeating: 0.3), settings { $0.color.whiteBalance = .relative(temperature: 50, tint: 0) })
        #expect(warm.x > 0.31 && warm.z < 0.29)
        #expect(abs(luminance(warm) - 0.3) < 0.003)
        let magenta = try await developed(SIMD3(repeating: 0.3), settings { $0.color.whiteBalance = .relative(temperature: 0, tint: 50) })
        #expect(magenta.y < magenta.x && magenta.y < magenta.z)
        let hotter = try await developed(SIMD3(repeating: 0.3), settings { $0.color.whiteBalance = .kelvin(temperature: 9000, tint: 8) }, encoding: .sceneNeutral, asShot: daylight)
        #expect(hotter.x > hotter.z)
    }

    @Test func theEyedropperMakesGray() async throws {
        let cast = SIMD3<Float>(0.4, 0.3, 0.2)
        let balance = try #require(WhiteBalanceMath.neutralizing(cast, source: raw(cast)))
        guard case .kelvin = balance else { Issue.record("a RAW is balanced in Kelvin"); return }
        let result = try await developed(cast, settings { $0.color.whiteBalance = balance }, encoding: .sceneNeutral, asShot: daylight)
        #expect(result.max() - result.min() < 0.003)

        let slight = SIMD3<Float>(0.33, 0.3, 0.28)
        let photo = TestImages.source(PixelSize(width: 8, height: 8)) { _, _ in SIMD4(slight, 1) }
        let relative = try #require(WhiteBalanceMath.neutralizing(slight, source: photo))
        guard case .relative = relative else { Issue.record("a finished picture is balanced relative to itself"); return }
        let gray = try await developed(slight, settings { $0.color.whiteBalance = relative })
        #expect(gray.max() - gray.min() < 0.003)
    }

    @Test func theEyedropperIgnoresBlack() {
        #expect(WhiteBalanceMath.neutralizing(.zero, source: raw(.zero)) == nil)
        #expect(WhiteBalanceMath.neutralizing(SIMD3(.nan, 1, 1), source: raw(.zero)) == nil)
    }

    @Test func locusIsWhereItShouldBe() {
        // CIE 1931 chromaticities of a black body.
        for (kelvin, x, y) in [(2856.0, 0.4476, 0.4074), (6500, 0.3135, 0.3237), (10000, 0.2807, 0.2884)] {
            let point = WhiteBalanceMath.chromaticity(WhitePoint(temperature: kelvin, tint: 0))
            #expect(abs(point.x - x) < 0.003 && abs(point.y - y) < 0.003, "\(kelvin): \(point)")
        }
        for white in [WhitePoint(temperature: 2100, tint: 40), WhitePoint(temperature: 5200, tint: 8), WhitePoint(temperature: 30000, tint: -90)] {
            let found = WhiteBalanceMath.whitePoint(WhiteBalanceMath.chromaticity(white))
            #expect(abs(found.temperature / white.temperature - 1) < 0.01 && abs(found.tint - white.tint) < 1, "\(white) → \(found)")
        }
    }

    @Test func autoFindsACast() async throws {
        let cast = SIMD3<Float>(1.12, 1, 0.86)
        let photo = TestImages.source(PixelSize(width: 256, height: 256)) { x, y in
            // Mostly gray things, one saturated one.
            let gray = 0.1 + 0.6 * TestImages.noise(x / 32, y / 32)
            return SIMD4(x > 200 && y > 200 ? SIMD3(0.05, 0.1, 0.7) : cast * gray, 1)
        }
        let balance = try #require(try await WhiteBalanceMath.auto(photo))
        let result = try await developed(cast * 0.4, settings { $0.color.whiteBalance = balance })
        #expect((result.max() - result.min()) / result.max() < 0.05)
        let blue = TestImages.source(PixelSize(width: 64, height: 64)) { _, _ in SIMD4(0.05, 0.1, 0.7, 1) }
        #expect(try await WhiteBalanceMath.auto(blue) == nil)
    }
}

private func luminance(_ color: SIMD3<Float>) -> Float { (color * SIMD3(0.2627, 0.6780, 0.0593)).sum() }
