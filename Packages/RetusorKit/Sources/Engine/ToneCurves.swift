import Edits
import Foundation

/// The numbers the tone and develop shaders share.
enum ToneCurves {
    /// How much of the gain map shows: none in an untouched photo, more as highlights or exposure come down.
    static func gainWeight(_ light: LightSettings, source: SourceImage) -> Double {
        source.gain == nil ? 0 : min(1, max(0, -light.highlights / 100, -light.exposure / 2))
    }

    /// Where the brightest white the photo can hold ends up, 1 at least. The roll-off brings it back to 1.
    static func brightestWhite(_ light: LightSettings, source: SourceImage) -> Double {
        let weight = source.encoding == .display ? gainWeight(light, source: source) : 1
        let stops = log2(Double(source.headroom)) * weight + light.exposure
        return max(1, exp2(moved(stops, by: light)))
    }

    /// `toneMoved` in Tone.metal, for a tone with nothing brighter or darker around it.
    static func moved(_ stops: Double, by light: LightSettings) -> Double {
        func smoothstep(_ low: Double, _ high: Double, _ x: Double) -> Double {
            let t = min(1, max(0, (x - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        var p = stops
        let above = max(0, p + 2)
        p += light.highlights / 100 * 0.5 * above * above / (above + 0.8)
        p += light.shadows / 100 * 1.6 * (1 - smoothstep(-5.5, -1, p))
        p += light.whites / 100 * 0.7 * smoothstep(-3, 0.3, p)
        p += light.blacks / 100 * (light.blacks > 0 ? 1.5 : 4) * (1 - smoothstep(-9, -3.2, p))
        let pivot = log2(0.18), d = p - pivot, u = d / (d > 0 ? -pivot : 6.5)
        if abs(u) < 1 { p += light.contrast / 100 * 0.6 * d * (1 - u * u) * (1 - u * u) }
        return p
    }

    /// Apple's default RAW curve, 64 values for tones 0…1 a square root apart.
    static let apple: [Float] = {
        let points: [(Double, Double)] = [(0, 0), (0.062, 0.094), (0.196, 0.421), (0.329, 0.637), (0.463, 0.776), (0.597, 0.870),
                                          (0.730, 0.934), (0.866, 0.975), (1, 1)]
        return (0..<64).map { index in
            let x = pow(Double(index) / 63, 2)
            let next = points.firstIndex { $0.0 >= x && $0.0 > 0 } ?? points.count - 1
            let (x0, y0) = points[next - 1], (x1, y1) = points[next]
            return Float(y0 + (y1 - y0) * (x - x0) / (x1 - x0))
        }
    }()
}
