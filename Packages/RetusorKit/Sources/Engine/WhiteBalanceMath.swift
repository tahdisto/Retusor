import Edits
import Foundation
import Metal
import simd

/// The color of light and how to look past it.
public enum WhiteBalanceMath {
    /// What a finished picture is taken to be lit by, as nothing in it says.
    static let assumed = WhitePoint(temperature: 6500, tint: 0)
    /// The ends of the relative sliders, in mireds and in the tint of a Kelvin white point.
    static let relativeReach = (mireds: 60.0, tint: 60.0)
    private static let tintPerDuv = 3000.0

    // MARK: Black body

    /// The CIE 1931 observer in 5 nm steps, from the fits of Wyman, Sloan and Shirley (2013).
    private static let observer: [(meters: Double, xyz: SIMD3<Double>)] = stride(from: 380.0, through: 780, by: 5).map { nm in
        func lobe(_ center: Double, _ below: Double, _ above: Double) -> Double {
            let t = (nm - center) / (nm < center ? below : above)
            return exp(-0.5 * t * t)
        }
        return (nm * 1e-9, SIMD3(1.056 * lobe(599.8, 37.9, 31.0) + 0.362 * lobe(442.0, 16.0, 26.7) - 0.065 * lobe(501.1, 20.4, 26.2),
                                 0.821 * lobe(568.8, 46.9, 40.5) + 0.286 * lobe(530.9, 16.3, 31.1),
                                 1.217 * lobe(437.0, 11.8, 36.0) + 0.681 * lobe(459.0, 26.0, 13.8)))
    }

    /// CIE 1960 u, v of a black body.
    private static func locus(_ mireds: Double) -> SIMD2<Double> {
        let kelvin = 1e6 / mireds
        let sum = observer.reduce(SIMD3<Double>.zero) { sum, sample in
            sum + sample.xyz * (pow(sample.meters * 1e6, -5) / (exp(0.014387769 / (sample.meters * kelvin)) - 1))
        }
        return SIMD2(4 * sum.x, 6 * sum.y) / (sum.x + 15 * sum.y + 3 * sum.z)
    }

    /// The direction across the locus, toward green.
    private static func normal(_ mireds: Double) -> SIMD2<Double> {
        let along = simd_normalize(locus(mireds + 0.5) - locus(mireds - 0.5))
        let across = SIMD2(-along.y, along.x)
        return across.y > 0 ? across : -across
    }

    /// CIE 1931 x, y.
    static func chromaticity(_ white: WhitePoint) -> SIMD2<Double> { Glow(white.temperature).chromaticity(tint: white.tint) }

    /// A black body and the way across the locus there, which is what takes long to work out.
    private struct Glow {
        let place, across: SIMD2<Double>

        init(_ temperature: Double) { (place, across) = (locus(1e6 / temperature), normal(1e6 / temperature)) }

        func chromaticity(tint: Double) -> SIMD2<Double> {
            let uv = place + across * (tint / tintPerDuv)
            return SIMD2(3 * uv.x, 2 * uv.y) / (2 * uv.x - 8 * uv.y + 4)
        }

        func cones(tint: Double) -> SIMD3<Double> {
            let xy = chromaticity(tint: tint)
            return cat16 * SIMD3(xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y)
        }
    }

    static func whitePoint(_ xy: SIMD2<Double>) -> WhitePoint {
        let uv = SIMD2(4 * xy.x, 6 * xy.y) / (-2 * xy.x + 12 * xy.y + 3)
        func distance(_ mireds: Double) -> Double { simd_distance(locus(mireds), uv) }
        let nearest = stride(from: 10.0, through: 600, by: 10).min { distance($0) < distance($1) } ?? 150
        var low = max(5, nearest - 10), high = nearest + 10
        for _ in 0..<30 {
            let third = (high - low) / 3
            if distance(low + third) < distance(high - third) { high -= third } else { low += third }
        }
        let mireds = (low + high) / 2
        return WhitePoint(temperature: 1e6 / mireds, tint: simd_dot(uv - locus(mireds), normal(mireds)) * tintPerDuv)
    }

    // MARK: Adaptation

    private static let xyzFromRec2020 = simd_double3x3(rows: [
        SIMD3(0.636958, 0.144617, 0.168881), SIMD3(0.262700, 0.677998, 0.059302), SIMD3(0, 0.028073, 1.060985),
    ])
    private static let cat16 = simd_double3x3(rows: [
        SIMD3(0.401288, 0.650173, -0.051461), SIMD3(-0.250268, 1.204414, 0.045854), SIMD3(-0.002079, 0.048952, 0.953127),
    ])
    private static let conesFromRec2020 = cat16 * xyzFromRec2020
    private static let whiteCones = conesFromRec2020 * SIMD3(1, 1, 1)

    private static func cones(_ white: WhitePoint) -> SIMD3<Double> { Glow(white.temperature).cones(tint: white.tint) }

    /// Those of the chosen light, which always keeps some blue: far from the colors of glowing bodies, warm lights run out of
    /// real ones, and the picture would go vivid blue and then green. Nearing the least there may be, more tint does ever
    /// less. `from` is the light the photo was taken in.
    private static func cones(_ glow: Glow, tint: Double, from: SIMD3<Double>) -> SIMD3<Double> {
        let full = glow.cones(tint: tint), plain = glow.cones(tint: 0), least = min(0.2 * from.z, plain.z / 2)
        guard least > 0, full.z < 2 * least else { return full }
        let blue = least * (1 + exp(full.z / least - 2))
        // On the way from no tint to this one.
        return simd_mix(plain, full, SIMD3(repeating: (plain.z - blue) / (plain.z - full.z)))
    }

    /// The light the photo is balanced for as decoded.
    private static func original(_ source: SourceImage) -> WhitePoint { source.asShot ?? assumed }

    private static func chosen(_ balance: WhiteBalance, _ source: SourceImage) -> WhitePoint? {
        balance == .original ? nil : white(balance, asShot: original(source))
    }

    /// Turns what's neutral under the chosen light gray. Nil when there's nothing to change.
    static func matrix(_ balance: WhiteBalance, source: SourceImage) -> simd_float3x3? {
        let from = original(source)
        guard let to = chosen(balance, source), to != from else { return nil }
        let taken = cones(from)
        let result = conesFromRec2020.inverse * simd_double3x3(diagonal: taken / cones(Glow(to.temperature), tint: to.tint, from: taken)) * conesFromRec2020
        // Gray stays as bright as it was.
        let brightness = simd_dot(result * SIMD3(1, 1, 1), SIMD3(0.262700, 0.677998, 0.059302))
        let columns = [result.columns.0, result.columns.1, result.columns.2].map { SIMD3<Float>($0 / brightness) }
        return simd_float3x3(columns[0], columns[1], columns[2])
    }

    /// Points on each side of the table of a mask's white balances.
    static let shiftSide = 41

    /// Rec.2020 to cones and back, and what each cone's gain adds to the brightness of gray.
    static var cones: (to: simd_float3x3, from: simd_float3x3, even: SIMD3<Float>) {
        let from = conesFromRec2020.inverse
        func float(_ matrix: simd_double3x3) -> simd_float3x3 { simd_float3x3(SIMD3<Float>(matrix.columns.0), SIMD3<Float>(matrix.columns.1), SIMD3<Float>(matrix.columns.2)) }
        return (float(conesFromRec2020), float(from), SIMD3<Float>((from.transpose * SIMD3(0.262700, 0.677998, 0.059302)) * whiteCones))
    }

    /// What each cone gains for every temperature and tint of the relative sliders, one tint after another, as logarithms:
    /// in between those bend little, and never go below zero.
    static func shifts(_ source: SourceImage) -> [SIMD3<Float>] {
        let from = original(source), taken = cones(from), steps = (0..<shiftSide).map { 200 * Double($0) / Double(shiftSide - 1) - 100 }
        return steps.flatMap { temperature in
            let glow = Glow(white(.relative(temperature: temperature, tint: 0), asShot: from).temperature)
            return steps.map { tint in
                let gains = taken / cones(glow, tint: white(.relative(temperature: temperature, tint: tint), asShot: from).tint, from: taken)
                return SIMD3(Float(log2(gains.x)), Float(log2(gains.y)), Float(log2(gains.z)))
            }
        }
    }

    /// The balance that makes `rgb` gray: linear Rec.2020, as it was before any white balance. Nil when it's too dark to tell.
    public static func neutralizing(_ rgb: SIMD3<Float>, source: SourceImage) -> WhiteBalance? {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite, rgb.min() > 1e-5 else { return nil }
        let from = original(source)
        let light = conesFromRec2020 * SIMD3<Double>(rgb) * cones(from) / whiteCones
        let xyz = cat16.inverse * light
        guard light.min() > 0, xyz.min() > 0 else { return nil }
        let white = whitePoint(SIMD2(xyz.x, xyz.y) / (xyz.x + xyz.y + xyz.z))
        guard source.asShot != nil else { return shift(.kelvin(temperature: white.temperature, tint: white.tint), asShot: from) }
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, value)) }
        return .kelvin(temperature: clamp(white.temperature, WhiteBalance.kelvinRange), tint: clamp(white.tint, WhiteBalance.kelvinTintRange))
    }

    /// The balance that makes the nearly gray things in the photo gray. None when there are none to go by.
    public static func auto(_ source: SourceImage) async throws -> WhiteBalance? {
        let pixels = source.thumbnail(side: 128)
        // How far red and blue are from green, in stops.
        let casts = pixels.compactMap { pixel -> SIMD2<Float>? in
            let color = SIMD3(pixel.x, pixel.y, pixel.z)
            guard pixel.w > 0.5, color.min() > 0.01, source.encoding != .display || color.max() < 0.97 else { return nil }
            return SIMD2(log2(color.x / color.y), log2(color.z / color.y))
        }
        var center = SIMD2<Float>.zero
        var weight: Float = 0
        for _ in 0..<20 {
            var sum = SIMD2<Float>.zero
            weight = 0
            for cast in casts {
                let near = exp(-simd_distance_squared(cast, center) / (0.35 * 0.35))
                sum += cast * near
                weight += near
            }
            guard weight > Float(pixels.count) * 0.02 else { return nil }
            center = sum / weight
        }
        return neutralizing(SIMD3(exp2(center.x), 1, exp2(center.y)) * 0.5, source: source)
    }
}

extension SourceImage {
    /// The photo read back at no more than `side` pixels across, alpha multiplied in.
    func thumbnail(side: Int) -> [SIMD4<Float>] {
        let level = (0..<color.mipmapLevelCount).first { max(color.width, color.height) >> $0 <= side } ?? color.mipmapLevelCount - 1
        let width = max(1, color.width >> level), height = max(1, color.height >> level)
        var halves = [SIMD4<Float16>](repeating: .zero, count: width * height)
        halves.withUnsafeMutableBytes {
            color.getBytes($0.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: level)
        }
        return halves.map { SIMD4<Float>($0) }
    }
}
