import Edits
import Engine
import TestSupport
import Testing
@testable import Engine

@Suite struct WhiteBalanceCopyTests {
    @Test func aShiftIsTheSameLight() throws {
        let size = PixelSize(width: 4, height: 4), pixels = [Float16](repeating: 0.5, count: 64), light = WhitePoint(temperature: 5200, tint: 6)
        let raw = try SourceImage(device: TestGPU.device, size: size, pixels: pixels, encoding: .sceneNeutral, asShot: light)
        for balance in [WhiteBalance.kelvin(temperature: 6200, tint: 10), .kelvin(temperature: 4600, tint: -20)] {
            let shift = WhiteBalanceMath.shift(balance, asShot: light), one = try #require(WhiteBalanceMath.matrix(balance, source: raw)), other = try #require(WhiteBalanceMath.matrix(shift, source: raw))
            for column in 0..<3 { for row in 0..<3 { #expect(abs(one[column][row] - other[column][row]) < 1e-4, "\(balance) \(shift)") } }
            let shown = WhiteBalanceMath.white(shift, asShot: light)
            guard case .kelvin(let temperature, let tint) = balance else { return }
            #expect(abs(shown.temperature - temperature) < 1 && abs(shown.tint - tint) < 0.01)
        }
    }
}
