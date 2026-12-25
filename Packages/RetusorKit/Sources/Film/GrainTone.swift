import Foundation
import simd

/// What keeps grain from changing tones. More light goes through an uneven film than through an even one of the same mean
/// density, and a paper's curve bends besides, so the mean of what's printed drifts. Datasheets measure that mean, so it's
/// the one that has to come out: the light on the paper is shifted by as much as it takes.
public struct GrainTone: Sendable {
    public static let points = 64
    /// By the density of each layer, evenly from none to `range`. With a film: how much to add to the logarithm of light.
    /// Without one: how uneven the layer is.
    public let values: [SIMD4<Float>]
    public let range: Float

    /// `share` is the part of a square micrometer's variance that's left on a pixel once dye has spread.
    public init(_ curves: FilmCurves, print: PrintSetup, crystals: CrystalModel, share: Double) {
        // The gray scale from the least exposure to the most, closer where the film is used.
        let count = 26, first = curves.range.lowerBound, across = curves.range.upperBound - first, single = crystals.groups.count == 1
        let scale = (0..<count).map { step in
            let place = Double(step) / Double(count - 1), density = curves.densities(SIMD3(repeating: first + across * place * (0.4 + 0.6 * place))), light = print.light(density: density)
            return Step(density: density, light: light, color: print.seen(light: light))
        }
        let shifts = scale.indices.map { index in
            let step = scale[index], before = scale[max(0, index - 1)], after = scale[min(count - 1, index + 1)]
            // How the light on each layer of the paper answers to each layer of the film.
            let answers = (0..<3).map { layer in
                var more = step.density
                more[layer] += 0.01
                return (print.light(density: more) - step.light) / 0.01
            }
            let strays = (0..<(single ? 1 : 3)).map { layer in
                Stray(density: step.density[layer], deviation: (crystals.variance(layer: layer, density: step.density[layer]) * share).squareRoot())
            }
            // The light the layers' crystals make together, each by its own chance.
            var places: [(light: SIMD3<Double>, weight: Double)] = [(.zero, 1)]
            for (layer, stray) in strays.enumerated() {
                places = places.flatMap { place in
                    zip(stray.values, Stray.weights).compactMap { value, weight in
                        place.weight * weight < 0.002 ? nil : (place.light + answers[layer] * value, place.weight * weight)
                    }
                }
            }
            let weights = places.reduce(0) { $0 + $1.weight }
            var shift = SIMD3<Double>()
            for _ in 0..<6 {
                let mean = places.reduce(SIMD3<Double>.zero) { $0 + print.seen(light: step.light + shift + $1.light) * $1.weight } / weights
                for layer in 0..<3 {
                    let slope = (after.color[layer] - before.color[layer]) / nonZero(after.light[layer] - before.light[layer])
                    let least = 0.05 + step.color[layer] * 0.5, steep = slope < 0 ? min(slope, -least) : max(slope, least)
                    shift[layer] = min(1, max(-1, shift[layer] + (step.color[layer] - mean[layer]) / steep))
                }
            }
            return shift
        }
        range = Float(crystals.densityRange)
        var values = [SIMD4<Float>](repeating: .zero, count: Self.points)
        for layer in 0..<3 {
            let known = zip(scale, shifts).map { ($0.density[layer], $1[layer]) }.sorted { $0.0 < $1.0 }
            for index in values.indices { values[index][layer] = Float(Self.value(known, at: Double(index) / Double(Self.points - 1) * crystals.densityRange)) }
        }
        self.values = values
    }

    /// For the emulsion without a film, whose light the shader works out by itself.
    public init(_ crystals: CrystalModel, share: Double) {
        range = Float(crystals.densityRange)
        values = (0..<Self.points).map { index in
            let density = Double(index) / Double(Self.points - 1) * crystals.densityRange
            func deviation(_ layer: Int) -> Float { Float((crystals.variance(layer: layer, density: density) * share).squareRoot()) }
            return SIMD4(deviation(0), deviation(1), deviation(2), 0)
        }
    }

    private struct Step { var density, light, color: SIMD3<Double> }

    private static func value(_ points: [(Double, Double)], at place: Double) -> Double {
        var low = 0, high = points.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if points[middle].0 <= place { low = middle } else { high = middle }
        }
        let across = points[high].0 - points[low].0
        return points[low].1 + (points[high].1 - points[low].1) * (across > 1e-9 ? min(1, max(0, (place - points[low].0) / across)) : 0)
    }

    /// Where chance takes the density of a layer: five places that have the same mean and spread as all there are.
    private struct Stray {
        static let weights = [0.011257, 0.222076, 0.533333, 0.222076, 0.011257]
        private static let places = [-2.856970, -1.355626, 0, 1.355626, 2.856970]
        let values: [Double]

        init(density: Double, deviation: Double) {
            // Density comes in whole crystals and can't be less than none, so it strays farther up than down: its root is
            // what's spread evenly.
            let total = max(density, 0) + CrystalModel.fog, spread = deviation / (2 * total.squareRoot()), root = max(0, total - spread * spread).squareRoot()
            values = Self.places.map { pow(max(0, root + $0 * spread), 2) - total }
        }
    }
}

private func nonZero(_ value: Double) -> Double { abs(value) < 1e-6 ? (value < 0 ? -1e-6 : 1e-6) : value }
