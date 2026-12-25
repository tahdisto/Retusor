import Edits
import Foundation
import simd

/// Light that went through the emulsion and the base, was reflected by the back of the film, and exposes the emulsion again
/// from behind. Seen from there the emulsion glows like a matte surface. Up to the critical angle most of the light leaves
/// the film; past it all of it is reflected, and that's why a halo is a ring.
public struct HalationModel: Sendable {
    /// Of cellulose triacetate, which films are coated on.
    public static let refractiveIndex = 1.48
    /// The density of the layer that keeps light from getting to the back and out again. Not in the datasheets. Estimated, so that
    /// a lamp the camera clipped has a halo one can see, and a lit wall hardly any.
    public static let layerDensity = 0.35
    /// The part of the light that gets through the emulsion into the base. Estimated.
    public static let passing = 0.4

    private let thickness: Double
    private let density: Double
    private let scatter: Double
    /// How much of the light in the base comes back.
    public let share: Double
    /// How much of its own exposure each layer gets again: red is next to the base, then green, then blue.
    public let returned: SIMD3<Double>

    public init(_ settings: HalationSettings) {
        thickness = settings.baseThickness
        density = Self.layerDensity * settings.antiHalation / 100
        scatter = settings.scatter
        let steps = 1000, density = density
        share = (0..<steps).reduce(0) { sum, step in
            let angle = (Double(step) + 0.5) / Double(steps) * .pi / 2
            return sum + 2 * Self.reflected(angle) * cos(angle) * sin(angle) * pow(10, -2 * density / cos(angle))
        } * .pi / 2 / Double(steps)
        let deep = settings.penetration / 100, red = share * Self.passing
        returned = SIMD3(red, red * deep, red * deep * deep)
    }

    /// Where the ring begins, in micrometers from the light.
    public var ringRadius: Double { 2 * thickness * tan(asin(1 / Self.refractiveIndex)) }

    /// How much of the light that got into the base at a point comes back at a distance from it, for each square micrometer.
    public func irradiance(at radius: Double) -> Double {
        let angle = atan(radius / (2 * thickness)), down = cos(angle)
        return Self.reflected(angle) * pow(down, 4) / (.pi * pow(2 * thickness, 2)) * pow(10, -2 * density / down)
    }

    /// Fresnel's law, from inside the film out into the air.
    private static func reflected(_ angle: Double) -> Double {
        let outside = refractiveIndex * sin(angle)
        guard outside < 1 else { return 1 }
        let inside = cos(angle), out = (1 - outside * outside).squareRoot()
        let across = (refractiveIndex * inside - out) / (refractiveIndex * inside + out), along = (inside - refractiveIndex * out) / (inside + refractiveIndex * out)
        return (across * across + along * along) / 2
    }

    /// How far from a pixel its light is looked for, in micrometers: where all but a hundredth of it is, and four times the
    /// ring's radius at most. What's farther out is spread over what's nearer.
    private var extent: Double {
        let most = 4 * ringRadius, steps = 200
        var sum = 0.0
        for step in 0..<steps {
            let radius = (Double(step) + 0.5) / Double(steps) * most
            sum += irradiance(at: radius) * 2 * .pi * radius * most / Double(steps)
            if sum >= 0.99 * share { return max(radius, 1.5 * ringRadius) }
        }
        return most
    }

    /// The farthest any setting of the layer and of scatter makes light reach, in micrometers.
    public var farthest: Double { 4 * ringRadius + 2 * HalationSettings.fields.first { $0.path == \.scatter }!.range.upperBound }

    /// Where to look for light and how much to take of it: x and y in pixels, z the weight. Together they're 1. Each one is
    /// between four pixels and takes something of all of them.
    public func kernel(micrometersPerPixel size: Double) -> [SIMD3<Float>] {
        let reach = Int(((extent + 2 * scatter) / size).rounded(.up)) + 1, side = 2 * reach + 1, fine = 5
        // The ring's edge is sharper than a pixel, so each is looked at in several places.
        var plane = [Double](repeating: 0, count: side * side)
        for y in 0...reach {
            for x in 0...y where x * x + y * y <= reach * reach {
                var sum = 0.0
                for index in 0..<fine * fine {
                    let dx = Double(x) + (Double(index % fine) + 0.5) / Double(fine) - 0.5, dy = Double(y) + (Double(index / fine) + 0.5) / Double(fine) - 0.5
                    sum += irradiance(at: hypot(dx, dy) * size)
                }
                for (a, b) in [(x, y), (y, x)] {
                    for (i, j) in [(a, b), (-a, b), (a, -b), (-a, -b)] { plane[(j + reach) * side + i + reach] = sum }
                }
            }
        }
        plane = blurred(plane, side: side, sigma: scatter / size)
        let total = plane.reduce(0, +)
        var result: [SIMD3<Float>] = []
        for y in stride(from: 0, to: side, by: 2) {
            for x in stride(from: 0, to: side, by: 2) {
                var weight = 0.0, place = SIMD2<Double>.zero
                for (i, j) in [(x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1)] where i < side && j < side {
                    weight += plane[j * side + i]
                    place += SIMD2(Double(i - reach), Double(j - reach)) * plane[j * side + i]
                }
                if weight > 1e-7 * total { result.append(SIMD3(SIMD2<Float>(place / weight), Float(weight / total))) }
            }
        }
        return result
    }

    private func blurred(_ plane: [Double], side: Int, sigma: Double) -> [Double] {
        guard sigma > 0.05 else { return plane }
        let reach = Int((3 * sigma).rounded(.up)), weights = (-reach...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }, sum = weights.reduce(0, +)
        func along(_ plane: [Double], _ step: Int, _ place: (Int) -> Int) -> [Double] {
            plane.indices.map { index in
                let at = place(index)
                return weights.indices.reduce(0) { total, tap in
                    let offset = tap - reach
                    return at + offset >= 0 && at + offset < side ? total + plane[index + offset * step] * weights[tap] : total
                } / sum
            }
        }
        return along(along(plane, 1) { $0 % side }, side) { $0 / side }
    }
}
