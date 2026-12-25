import Foundation
import simd

/// What keeps grain from changing tones. More light goes through an uneven film than through an even one of the same mean
/// density, and a paper's curve bends besides, so the mean of what's printed drifts. Datasheets measure that mean, so it's
/// the one that has to come out: the light on the paper is shifted by as much as it takes.
public struct GrainTone: Sendable {
    public static let points = 128
    /// By the density of each layer, evenly from none to `range`. With a film: how much to add to the logarithm of light.
    /// Without one: how uneven the layer is.
    public let values: [SIMD4<Float>]
    /// With a film: how much of the grain there is on the print. Less where paper is at its black or its white, and specks
    /// one way have nothing to make up for them. By density as well.
    public let amounts: [SIMD4<Float>]
    public let range: Float

    /// `share` is the part of a square micrometer's variance that's left on a pixel once dye has spread.
    public init(_ curves: FilmCurves, print: PrintSetup, crystals: CrystalModel, share: Double) {
        // The gray scale from the least exposure to the most, closer where the film is used.
        let count = 44, first = curves.range.lowerBound, across = curves.range.upperBound - first, single = crystals.groups.count == 1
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
                Stray(crystals, layer: layer, density: step.density[layer], share: share)
            }
            /// The shift with a part of the grain, and how far the mean still is from the wanted color, as the eye sees it.
            func solved(_ amount: Double) -> (shift: SIMD3<Double>, error: Double) {
                // The light the layers' crystals make together, each by its own chance.
                var places: [(light: SIMD3<Double>, weight: Double)] = [(.zero, 1)]
                for (layer, stray) in strays.enumerated() {
                    places = places.flatMap { place in
                        stray.places.compactMap { value, weight in
                            place.weight * weight < 0.0005 ? nil : (place.light + answers[layer] * (value * amount), place.weight * weight)
                        }
                    }
                }
                let weights = places.reduce(0) { $0 + $1.weight }
                var shift = SIMD3<Double>(), mean = SIMD3<Double>()
                for round in 0..<6 {
                    mean = places.reduce(SIMD3<Double>.zero) { $0 + print.seen(light: step.light + shift + $1.light) * $1.weight } / weights
                    guard round < 5 else { break }
                    for layer in 0..<3 {
                        let slope = (after.color[layer] - before.color[layer]) / nonZero(after.light[layer] - before.light[layer])
                        let least = 0.05 + step.color[layer] * 0.5, steep = slope < 0 ? min(slope, -least) : max(slope, least)
                        shift[layer] = min(1, max(-1, shift[layer] + (step.color[layer] - mean[layer]) / steep))
                    }
                }
                let error = (0..<3).map { abs(cbrt(max(0, mean[$0])) - cbrt(max(0, step.color[$0]))) }.max()!
                return (shift, error)
            }
            var best = (shift: solved(1), amount: 1.0)
            if best.shift.error > Self.tolerance {
                var low = 0.0, high = 1.0
                for _ in 0..<5 {
                    let middle = (low + high) / 2, found = solved(middle)
                    if found.error > Self.tolerance { high = middle } else { (low, best) = (middle, (found, middle)) }
                }
                if low == 0 { best = ((.zero, 0), 0) }
            }
            return Correction(shift: best.shift.shift, amount: best.amount)
        }
        range = Float(crystals.densityRange)
        var values = [SIMD4<Float>](repeating: .zero, count: Self.points), amounts = values
        for layer in 0..<3 {
            let known = zip(scale, shifts).map { ($0.density[layer], $1.shift[layer]) }.sorted { $0.0 < $1.0 }, parts = zip(scale, shifts).map { ($0.density[layer], $1.amount) }.sorted { $0.0 < $1.0 }
            for index in values.indices {
                let density = Double(index) / Double(Self.points - 1) * crystals.densityRange
                values[index][layer] = Float(Self.value(known, at: density))
                amounts[index][layer] = Float(Self.value(parts, at: density))
            }
        }
        (self.values, self.amounts) = (values, amounts)
    }

    /// For the emulsion without a film, whose light the shader works out by itself.
    public init(_ crystals: CrystalModel, share: Double) {
        range = Float(crystals.densityRange)
        values = (0..<Self.points).map { index in
            let density = Double(index) / Double(Self.points - 1) * crystals.densityRange
            func deviation(_ layer: Int) -> Float { Float((crystals.variance(layer: layer, density: density) * share).squareRoot()) }
            return SIMD4(deviation(0), deviation(1), deviation(2), 0)
        }
        amounts = [SIMD4<Float>](repeating: .one, count: Self.points)
    }

    /// Of cube roots, which are close to how the eye sees steps.
    private static let tolerance = 0.007

    private struct Correction { var shift: SIMD3<Double>, amount: Double }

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

    /// Where chance takes the density of a layer: a few places that stand for all there are.
    private struct Stray {
        typealias Place = (value: Double, weight: Double)
        private(set) var places: [Place] = [(0, 1)]

        init(_ crystals: CrystalModel, layer: Int, density: Double, share: Double) {
            let chance = crystals.chance(layer: layer, density: density)
            var even = 0.0
            for (index, group) in crystals.groups[layer].enumerated() {
                // A pixel, as large as the dye makes it.
                let count = group.perArea / share, one = group.density * share, developed = count * chance[index]
                guard developed > 0 else { continue }
                if developed > 6 {
                    even += developed * (1 - chance[index]) * one * one
                } else {
                    // Few enough to be told apart, and what makes specks.
                    let numbers = Self.developed(count, chance[index])
                    var next: [Place] = []
                    for place in places {
                        for (number, weight) in numbers { next.append((place.value + (Double(number) - developed) * one, place.weight * weight)) }
                    }
                    places = Self.fewer(next, than: 12)
                }
            }
            if even > 1e-8 {
                let spread = (3 * even).squareRoot()
                var next: [Place] = []
                for place in places { next += [(place.value - spread, place.weight / 6), (place.value, place.weight * 2 / 3), (place.value + spread, place.weight / 6)] }
                places = next
            }
            places = Self.fewer(places, than: 8)
        }

        /// How likely each number of crystals is, as the shader draws it: some pixels have one more than others.
        private static func developed(_ count: Double, _ chance: Double) -> [(Int, Double)] {
            let whole = Int(count), more = count - Double(whole)
            func binomial(_ count: Int) -> [Double] {
                var weight = pow(1 - chance, Double(count)), result: [Double] = []
                for number in 0...min(count, 24) {
                    result.append(weight)
                    weight *= Double(count - number) / Double(number + 1) * chance / (1 - chance)
                }
                return result
            }
            let one = binomial(whole), two = binomial(whole + 1)
            var result: [(Int, Double)] = []
            for number in two.indices {
                let weight = (number < one.count ? one[number] : 0) * (1 - more) + two[number] * more
                if weight > 1e-5 { result.append((number, weight)) }
            }
            return result
        }

        /// The same mean from fewer places: those that are nearest, for what they weigh, become one.
        private static func fewer(_ places: [Place], than most: Int) -> [Place] {
            var places = places.sorted { $0.value < $1.value }
            while places.count >= most {
                let nearest = (0..<places.count - 1).min { cost(places[$0], places[$0 + 1]) < cost(places[$1], places[$1 + 1]) }!
                let one = places[nearest], two = places[nearest + 1], weight = one.weight + two.weight
                places[nearest] = ((one.value * one.weight + two.value * two.weight) / weight, weight)
                places.remove(at: nearest + 1)
            }
            return places
        }

        private static func cost(_ one: Place, _ two: Place) -> Double {
            one.weight * two.weight / (one.weight + two.weight) * pow(two.value - one.value, 2)
        }
    }
}

private func nonZero(_ value: Double) -> Double { abs(value) < 1e-6 ? (value < 0 ? -1e-6 : 1e-6) : value }
