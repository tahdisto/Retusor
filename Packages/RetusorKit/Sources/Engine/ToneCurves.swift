import Edits
import Foundation

/// The numbers the tone and develop shaders share.
enum ToneCurves {
    /// How much of the gain map shows. In HDR it's what there's room for under the peak, as ISO 21496-1 has it. Without,
    /// it's none in an untouched photo, and more as highlights or exposure come down.
    /// On film it's all there: film has room for it.
    static func gainWeight(_ light: LightSettings, source: SourceImage, peak: Double, onFilm: Bool = false) -> Double {
        guard source.gain != nil else { return 0 }
        if onFilm { return 1 }
        let room = source.headroom > 1 ? log2(peak) / log2(Double(source.headroom)) : 0
        // A ProRAW's lights aren't clipped, so there's nothing to bring back.
        if source.encoding != .display { return min(1, max(0, room)) }
        return min(1, max(0, room, -light.highlights / 100, -light.exposure / 2))
    }

    /// Where the brightest white the photo can hold ends up, 1 at least. The roll-off brings it back to the peak.
    static func brightestWhite(_ light: LightSettings, source: SourceImage, peak: Double) -> Double {
        let weight = source.gain != nil ? gainWeight(light, source: source, peak: peak) : 1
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

    /// The light in front of the camera that leaves a tone in a finished photo, middle gray staying where it is. Brighter
    /// than white it goes on in step. What a phone does to each area can't be undone.
    static func sceneLight(_ tone: Double) -> Double {
        guard tone > 0 else { return 0 }
        let place = min(1, tone).squareRoot() * Double(sceneTable.count - 1), low = min(sceneTable.count - 2, Int(place)), part = place - Double(low)
        return (Double(sceneTable[low]) * (1 - part) + Double(sceneTable[low + 1]) * part) * max(1, tone)
    }

    /// 256 values for tones 0…1 whose square roots are evenly spaced.
    static let sceneTable: [Float] = {
        let scale = 0.18 / light(0.18, under: apple)
        return (0..<256).map { Float(light(pow(Double($0) / 255, 2), under: apple) * scale) }
    }()

    /// The light a curve of 64 values, with evenly spaced square roots, turns into a tone.
    static func light(_ tone: Double, under curve: [Float]) -> Double {
        let high = max(1, curve.firstIndex { Double($0) >= tone } ?? curve.count - 1), rise = Double(curve[high] - curve[high - 1])
        let part = rise > 0 ? (tone - Double(curve[high - 1])) / rise : 0
        return pow((Double(high - 1) + part) / Double(curve.count - 1), 2)
    }

    /// Apple's default RAW curve, 64 values for tones 0…1 whose square roots are evenly spaced. Read off the system's
    /// decoder on macOS 27 with a synthetic RAW.
    static let apple: [Float] = [
        0, 0.0002, 0.0008, 0.0018, 0.0031, 0.0053, 0.008, 0.0116, 0.0161, 0.0219, 0.0289, 0.0373,
        0.0474, 0.0594, 0.0732, 0.0889, 0.1067, 0.1265, 0.1483, 0.1719, 0.1969, 0.2233, 0.2506, 0.2788,
        0.3076, 0.3368, 0.366, 0.3951, 0.4239, 0.4521, 0.4797, 0.507, 0.5337, 0.5599, 0.5853, 0.6099,
        0.6338, 0.6568, 0.6791, 0.7005, 0.721, 0.7407, 0.7597, 0.7779, 0.7955, 0.8126, 0.829, 0.8448,
        0.8598, 0.8743, 0.8879, 0.9009, 0.913, 0.9245, 0.9351, 0.945, 0.9542, 0.9627, 0.9705, 0.9775,
        0.984, 0.9899, 0.9952, 1,
    ]
}
