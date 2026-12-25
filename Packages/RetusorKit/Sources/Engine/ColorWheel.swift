import Edits
import Foundation

/// Between the hues people know, red at 0° and blue at 240°, and OKLab's, where equal steps look equal.
enum ColorWheel {
    /// OKLab hues of `MixerSettings.centers`, measured on sRGB's pure colors, and red once more a turn later.
    private static let known = MixerSettings.centers + [360]
    private static let even = [29.23, 52.77, 109.79, 142.51, 194.81, 264.06, 293.77, 328.35, 389.23]

    static func even(_ hue: Double) -> Double {
        // The end of a range that goes all the way round.
        if hue == 360 { return even[8] }
        let hue = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let next = known.firstIndex { $0 > hue } ?? 8
        return even[next - 1] + (even[next] - even[next - 1]) * (hue - known[next - 1]) / (known[next] - known[next - 1])
    }

    /// What the mixer does to each whole degree of OKLab hue: turn in degrees, saturation and luminance −1…1. Neighbors
    /// share the colors between them along a cosine, so there's no seam and the shares add up to one.
    static func mixerTable(_ mixer: MixerSettings) -> [SIMD4<Float>] {
        (0..<360).map { degree in
            let hue = Double(degree) < even[0] ? Double(degree) + 360 : Double(degree)
            let next = even.firstIndex { $0 > hue } ?? 8
            let t = (hue - even[next - 1]) / (even[next] - even[next - 1])
            let share = 0.5 - 0.5 * cos(t * .pi)
            func mixed(_ values: [Double]) -> Float { Float((values[next - 1] * (1 - share) + values[next % 8] * share) / 100) }
            return SIMD4(mixed(mixer.hue) * 30, mixed(mixer.saturation), mixed(mixer.luminance), 0)
        }
    }
}
