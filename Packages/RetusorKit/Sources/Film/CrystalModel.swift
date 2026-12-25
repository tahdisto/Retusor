import Edits
import Foundation

/// The crystals a film's picture is made of. Each layer has large, medium and small ones. How many of each an exposure
/// develops is a matter of chance, and that's the grain: there's no noise to add. The sizes are found from the granularity
/// in the datasheets, and so is the part each size plays at each density.
public struct CrystalModel: Sendable {
    /// Crystals of one size.
    public struct Group: Sendable {
        /// Of them, on a square micrometer.
        public let perArea: Double
        /// What one of them adds to the density of a square micrometer when it develops.
        public let density: Double
    }

    /// Densities the chances are given for, evenly from none to `densityRange`.
    public static let points = 64
    /// Some crystals develop without any light. The curves are without them, so they're taken off again.
    public static let fog = 0.06
    /// The emulsion without a film: its slope, and the light below which it hardly responds.
    public static let neutralSlope = 0.6
    public static let neutralToe = 0.18 / 512
    /// What brighter light than white goes up to on it, in density.
    private static let neutralRange = 3.0

    /// By layer, from large to small.
    public let groups: [[Group]]
    /// By layer: the share of each group that develops at each density.
    public let probability: [[SIMD3<Double>]]
    public let densityRange: Double

    /// `film` is nil for the emulsion without one, which has the crystals of Portra 400.
    public init(_ film: FilmProfile?, push: Double, settings: GrainSettings) {
        let source = film ?? FilmCatalog.shared.film("kodak-portra-400")!
        let range = film == nil ? Self.neutralRange : source.curves[0].granularity!.density[1]
        // Middle gray is as dense on the neutral emulsion as it says here; on the film it's at its own place.
        let shift = film == nil ? Self.neutralDensity(0.18) - Self.grayDensity(source) : 0
        let measured = Measured(source, push: film == nil ? 0 : push)
        densityRange = range
        var groups: [[Group]] = [], probability: [[SIMD3<Double>]] = []
        for layer in 0..<source.layers {
            let sigma = (0..<Self.points).map { measured.sigma(layer: layer, density: max(0, Double($0) / Double(Self.points - 1) * range - shift)) }
            let solved = Self.solve(sigma, range: range)
            // More variation spreads the sizes from the middle one, on a scale of ratios.
            let spread = 0.5 + settings.sizeVariation / 100, middle = solved.sizes[1], area = settings.crystalSize * settings.crystalSize
            groups.append((0..<3).map { index in
                let density = middle * pow(solved.sizes[index] / middle, spread) * area
                return Group(perArea: solved.most[index] / density, density: density)
            })
            probability.append(solved.shares.map { $0 / solved.most })
        }
        (self.groups, self.probability) = (groups, probability)
    }

    /// How uneven the density of an evenly lit film is through a round hole, in micrometers across.
    public func deviation(layer: Int, density: Double, aperture: Double) -> Double {
        let place = min(1, max(0, density / densityRange)) * Double(Self.points - 1), low = min(Self.points - 2, Int(place))
        let chance = probability[layer][low] + (probability[layer][low + 1] - probability[layer][low]) * (place - Double(low))
        let variance = (0..<3).reduce(0) { sum, index in
            let group = groups[layer][index]
            return sum + group.perArea * chance[index] * (1 - chance[index]) * group.density * group.density
        }
        return (variance / (.pi * aperture * aperture / 4)).squareRoot()
    }

    /// The density light leaves on the emulsion without a film. Middle gray is 0.18.
    public static func neutralDensity(_ light: Double) -> Double { neutralSlope * log10(1 + light / neutralToe) }

    private static func grayDensity(_ film: FilmProfile) -> Double {
        let curve = film.curves[0], layer = min(1, film.layers - 1)
        let place = (curve.logReference[layer] - curve.logExposure[0]) / (curve.logExposure[1] - curve.logExposure[0]) * 255
        return curve.density[layer][Int(place.rounded())]
    }

    /// Three sizes, and how much of the density each makes at each point, so that chance alone gives the measured unevenness.
    private static func solve(_ sigma: [Double], range: Double) -> (sizes: SIMD3<Double>, shares: [SIMD3<Double>], most: SIMD3<Double>) {
        let hole = Double.pi * 24 * 24
        let densities = sigma.indices.map { Double($0) / Double(points - 1) * range + fog }, variances = sigma.map { $0 * $0 * hole }
        // The size that would do it alone at each density, if few of the crystals developed.
        let alone = zip(variances, densities).map { $0 / $1 }
        let large = alone.max()! * 2.2, small = alone.min()! * 0.6, sizes = SIMD3(large, (large * small).squareRoot(), small)
        var wanted = alone, shares = [SIMD3<Double>](), most = SIMD3<Double>(repeating: 0)
        for _ in 0..<400 {
            shares = zip(wanted, densities).map { size, density in
                // Between the two sizes next to it.
                if size > sizes[1] {
                    let part = (size - sizes[1]) / (sizes[0] - sizes[1])
                    return SIMD3(part, 1 - part, 0) * density
                }
                let part = (size - sizes[2]) / (sizes[1] - sizes[2])
                return SIMD3(0, part, 1 - part) * density
            }
            // At most half of a group ever develops.
            most = shares.reduce(SIMD3(repeating: 1e-6)) { SIMD3(max($0.x, 2 * $1.x), max($0.y, 2 * $1.y), max($0.z, 2 * $1.z)) }
            var worst = 0.0
            for index in shares.indices {
                let share = shares[index], found = (share * (SIMD3(repeating: 1) - share / most) * sizes).sum(), ratio = variances[index] / found
                worst = max(worst, abs(ratio - 1))
                wanted[index] = min(sizes[0], max(sizes[2], wanted[index] * ratio.squareRoot()))
            }
            if worst < 1e-4 { break }
        }
        return (sizes, shares, most)
    }

    /// The granularity of a film developed as asked.
    private struct Measured {
        let from: FilmProfile.Granularity
        let to: FilmProfile.Granularity
        let part: Double
        let factor: Double

        init(_ film: FilmProfile, push: Double) {
            let known = film.curves.filter { $0.granularity != nil }, low = known.last { $0.at <= max(0, push) }!, high = known.first { $0.at >= push && $0.at > low.at }
            from = low.granularity!
            to = (push > 0 ? high : nil)?.granularity ?? from
            part = push > 0 ? high.map { (push - low.at) / ($0.at - low.at) } ?? 0 : 0
            // Where nobody measured, grain grows with contrast, as it does in the film that was.
            factor = push > 0 && high != nil ? 1 : pow(FilmCurves.contrastPerStop, push - low.at)
        }

        func sigma(layer: Int, density: Double) -> Double {
            func value(_ data: FilmProfile.Granularity) -> Double {
                let sigma = data.sigma[layer], place = min(1, max(0, (density - data.density[0]) / (data.density[1] - data.density[0]))) * Double(sigma.count - 1)
                let low = min(sigma.count - 2, Int(place))
                return sigma[low] + (sigma[low + 1] - sigma[low]) * (place - Double(low))
            }
            return (value(from) * (1 - part) + value(to) * part) * factor
        }
    }
}
