import Edits
import Foundation
import simd

/// How exposure becomes density in the three layers of a film, developed as asked. The layers hold each other back while
/// they develop: a layer's density comes from its own exposure less what all of them gave off.
public struct FilmCurves: Sendable {
    public static let count = 1024
    static let mostInhibition = 1.6
    /// How much contrast a stop of push adds where nobody measured: what the measured films gain, on average.
    static let contrastPerStop = 1.2
    /// Log exposures the curves go over, evenly.
    public let range: ClosedRange<Double>
    /// Density before the layers hold each other back, which says how much they do.
    public let before: [SIMD3<Float>]
    /// Density after it.
    public let after: [SIMD3<Float>]
    /// How much log exposure a unit of density takes from every layer.
    public let inhibition: Double
    /// A slide's dyes form where the first developer left crystals, so it's the missing density that holds back.
    public let isReversal: Bool
    /// The highest density before, by layer.
    public let most: SIMD3<Double>
    /// The highest density any layer can end up with.
    public let mostDensity: Double
    /// The density of a unit of each layer, by wavelength, and of the base.
    let dyes: [SIMD3<Double>]
    let base: [Double]
    let isBlackAndWhite: Bool

    public init(_ film: FilmProfile, settings: FilmSettings) {
        // Masking is as the film has it. The slider is for what the layers do to each other: in the middle as on this film, at
        // the end twice that, or as much as there can be before colors fall apart.
        let own = film.separation ?? 0.5, most = max(own, min(2 * own, Self.mostInhibition)), place = settings.separation / 50
        self.init(film, push: settings.push, inhibition: place <= 1 ? own * place : own + (most - own) * (place - 1), masking: 0.5)
    }

    public init(_ film: FilmProfile, push: Double, inhibition strength: Double, masking: Double) {
        isBlackAndWhite = film.layers == 1
        isReversal = film.group == .slide
        let strength = isBlackAndWhite ? 0 : strength, masking = film.group == .negative ? masking : 0
        let wanted = (isReversal ? 0.2 : 0.15) / film.gamma * strength

        let developed = Developed(film, push: push)
        let first = film.curves[0].logExposure[0], last = film.curves[0].logExposure[1], step = (last - first) / Double(Self.count - 1)
        let exposures = (0..<Self.count).map { first + Double($0) * step }
        var densities = exposures.map(developed.density)
        most = densities.reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }

        // The colored mask of a negative makes up for what each dye takes from the light of the other two.
        let mask = Self.mask(film, masking: masking, inhibition: wanted, strength: strength)
        densities = densities.map { mask.inverse * $0 }
        dyes = (0..<Spectra.count).map { wave in
            film.layers == 1 ? SIMD3(1, 0, 0) : mask.transpose * SIMD3(film.dyes[0][wave], film.dyes[1][wave], film.dyes[2][wave])
        }
        base = developed.base

        let curve = zip(exposures, densities).map { ($0, $1) }
        let adjusted = strength == 0 ? nil : Self.adjusted(curve, inhibition: wanted, isReversal: isReversal, most: most), moved = adjusted?.curve
        // Steep curves take only a part of it. It has to be the same part here and in the curve, or gray would drift.
        inhibition = wanted * (adjusted?.share ?? 1)
        let from = min(first, moved?.first ?? first), to = max(last, moved?.last ?? last), across = (to - from) / Double(Self.count - 1)
        range = from...to
        let places = (0..<Self.count).map { from + Double($0) * across }
        before = places.map { SIMD3<Float>(Self.value(densities, at: ($0 - first) / step)) }
        after = moved.map { moved in places.map { SIMD3<Float>(moved.density($0)) } } ?? before
        mostDensity = after.reduce(0) { max($0, Double($1.max())) }
    }

    /// The densities log exposures leave, as the shader works them out.
    public func densities(_ logExposure: SIMD3<Double>) -> SIMD3<Double> {
        let first = Self.value(before, at: place(logExposure))
        let source = isReversal ? most - first : first
        let taken = inhibition * simd_max(source, .zero).sum()
        return Self.value(after, at: place(logExposure - taken))
    }

    private func place(_ logExposure: SIMD3<Double>) -> SIMD3<Double> {
        (logExposure - range.lowerBound) / (range.upperBound - range.lowerBound) * Double(Self.count - 1)
    }

    private static func value(_ curve: [SIMD3<Double>], at place: Double) -> SIMD3<Double> {
        let place = min(Double(curve.count - 1), max(0, place)), low = min(curve.count - 2, Int(place))
        return simd_mix(curve[low], curve[low + 1], SIMD3(repeating: place - Double(low)))
    }

    private static func value(_ curve: [SIMD3<Float>], at place: SIMD3<Double>) -> SIMD3<Double> {
        var result = SIMD3<Double>()
        for layer in 0..<3 {
            let place = min(Double(curve.count - 1), max(0, place[layer])), low = min(curve.count - 2, Int(place)), part = place - Double(low)
            result[layer] = Double(curve[low][layer]) * (1 - part) + Double(curve[low + 1][layer]) * part
        }
        return result
    }

    private static func mask(_ film: FilmProfile, masking: Double, inhibition: Double, strength: Double) -> simd_double3x3 {
        guard masking > 0, let rows = film.unmixing else { return matrix_identity_double3x3 }
        let unmixing = simd_double3x3(rows: rows.map { SIMD3($0[0], $0[1], $0[2]) })
        // Leaves a little of what the layers do to each other, or the mask would undo it.
        let across = -inhibition / (1 + 0.5 * strength) * 0.25
        let coupling = simd_double3x3(rows: [SIMD3(1, across, across), SIMD3(across, 1, across), SIMD3(across, across, 1)])
        return matrix_identity_double3x3 * (1 - masking) + unmixing * coupling * masking
    }

    /// The curves from which holding back leads to the measured ones where all layers are exposed alike.
    private static func adjusted(_ curve: [(Double, SIMD3<Double>)], inhibition: Double, isReversal: Bool, most: SIMD3<Double>) -> (curve: Moved, share: Double) {
        let taken = curve.map { simd_max(isReversal ? most - $0.1 : $0.1, .zero).sum() * inhibition }
        // Exposure has to go on rising along the curve.
        var share = 1.0
        for index in 1..<curve.count {
            let step = curve[index].0 - curve[index - 1].0, change = taken[index] - taken[index - 1], least = max(step * 0.15, 1e-5)
            if step - change < least, change > 1e-8 { share = min(share, max(0, (step - least) / change)) }
        }
        return (Moved(exposures: zip(curve, taken).map { $0.0 - $1 * share }, densities: curve.map(\.1)), share)
    }

    /// A curve whose points aren't evenly spaced, smooth and without waves between them.
    private struct Moved {
        let exposures: [Double]
        let densities: [SIMD3<Double>]
        private let slopes: [SIMD3<Double>]

        var first: Double { exposures[0] }
        var last: Double { exposures[exposures.count - 1] }

        init(exposures: [Double], densities: [SIMD3<Double>]) {
            (self.exposures, self.densities) = (exposures, densities)
            let steps = zip(exposures.dropFirst(), exposures).map { $0 - $1 }
            let rises = steps.indices.map { (densities[$0 + 1] - densities[$0]) / steps[$0] }
            slopes = exposures.indices.map { index in
                guard index > 0 else { return rises[0] }
                guard index < rises.count else { return rises[index - 1] }
                let (a, b) = (rises[index - 1], rises[index]), (h, k) = (steps[index - 1], steps[index])
                var slope = SIMD3<Double>()
                for layer in 0..<3 where a[layer] * b[layer] > 0 {
                    slope[layer] = 3 * (h + k) / ((2 * k + h) / a[layer] + (k + 2 * h) / b[layer])
                }
                return slope
            }
        }

        func density(_ exposure: Double) -> SIMD3<Double> {
            let x = min(last, max(first, exposure))
            var low = 0, high = exposures.count - 1
            while high - low > 1 {
                let middle = (low + high) / 2
                if exposures[middle] <= x { low = middle } else { high = middle }
            }
            let step = exposures[high] - exposures[low], t = (x - exposures[low]) / step, u = 1 - t
            return densities[low] * ((1 + 2 * t) * u * u) + slopes[low] * (step * t * u * u) + densities[high] * (t * t * (3 - 2 * t)) - slopes[high] * (step * t * t * u)
        }
    }
}

/// The film's curve when it's shot faster or slower than it is and developed to match, over the exposure the scene gives.
private struct Developed {
    private let from: FilmProfile.Curve
    private let to: FilmProfile.Curve
    private let part: Double
    /// How much steeper than the last measured one.
    private let stretch: Double
    private let reference: Double

    init(_ film: FilmProfile, push: Double) {
        reference = film.curves[0].logReference[0]
        let last = film.curves[film.curves.count - 1]
        if film.isMeasured(push: push), push != 0, let high = film.curves.firstIndex(where: { $0.at >= push }) {
            (from, to) = (film.curves[high - 1], film.curves[high])
            part = (push - from.at) / (to.at - from.at)
            stretch = 1
        } else {
            let base = push > 0 ? last : film.curves[0]
            (from, to, part, stretch) = (base, base, 0, pow(FilmCurves.contrastPerStop, push - base.at))
        }
    }

    var base: [Double] { zip(from.baseDensity, to.baseDensity).map { $0 + ($1 - $0) * part } }

    func density(_ logExposure: Double) -> SIMD3<Double> {
        let fromGray = (logExposure - reference) * stretch
        let first = value(from, fromGray)
        return part == 0 ? first : simd_mix(first, value(to, fromGray), SIMD3(repeating: part))
    }

    private func value(_ curve: FilmProfile.Curve, _ fromGray: Double) -> SIMD3<Double> {
        // Shot at twice the speed, the film gets half the light.
        let exposure = reference - curve.at * log10(2) + fromGray, last = curve.density[0].count - 1
        let place = min(Double(last), max(0, (exposure - curve.logExposure[0]) / (curve.logExposure[1] - curve.logExposure[0]) * Double(last)))
        let low = min(last - 1, Int(place)), part = place - Double(low)
        var result = SIMD3<Double>()
        for layer in 0..<3 {
            let density = curve.density[min(layer, curve.density.count - 1)]
            result[layer] = density[low] + (density[low + 1] - density[low]) * part
        }
        return result
    }
}
