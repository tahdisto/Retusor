import Foundation

public struct CurvePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A smooth curve through points that never overshoots between them.
struct SmoothCurve {
    private let points: [CurvePoint]
    private let slopes: [Double]

    /// `points` run left to right, two at least.
    init(_ points: [CurvePoint]) {
        self.points = points
        let steps = zip(points, points.dropFirst()).map { ($1.y - $0.y) / ($1.x - $0.x) }
        slopes = points.indices.map { index in
            if index == 0 { return steps[0] }
            if index == points.count - 1 { return steps[steps.count - 1] }
            let before = steps[index - 1], after = steps[index]
            return before * after <= 0 ? 0 : 2 / (1 / before + 1 / after)
        }
    }

    func callAsFunction(_ x: Double) -> Double {
        let index = min(points.count - 2, max(0, points.lastIndex { $0.x <= x } ?? 0))
        let from = points[index], to = points[index + 1]
        let width = to.x - from.x
        let t = min(1, max(0, (x - from.x) / width))
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * from.y + (t3 - 2 * t2 + t) * width * slopes[index]
            + (-2 * t3 + 3 * t2) * to.y + (t3 - t2) * width * slopes[index + 1]
        return min(1, max(0, y))
    }
}

/// The parametric curve and the point curves. Points use 0…1 on both axes.
public struct CurveSettings: SettingGroup {
    public var shadows = 0.0
    public var darks = 0.0
    public var lights = 0.0
    public var highlights = 0.0
    /// Where each parametric slider hands off to the next, in percent.
    public var shadowSplit = 25.0
    public var darkSplit = 50.0
    public var lightSplit = 75.0
    public var rgb = linear
    public var red = linear
    public var green = linear
    public var blue = linear

    public static let linear = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.shadows, SettingRange.tone),
        .init(\.darks, SettingRange.tone),
        .init(\.lights, SettingRange.tone),
        .init(\.highlights, SettingRange.tone),
        .init(\.shadowSplit, 5...90),
        .init(\.darkSplit, 7...95),
        .init(\.lightSplit, 9...98),
    ]

    public var adjusts: Bool {
        isParametric || rgb != Self.linear || red != Self.linear || green != Self.linear || blue != Self.linear
    }

    private var isParametric: Bool { shadows != 0 || darks != 0 || lights != 0 || highlights != 0 }

    public mutating func repair() {
        rgb = Self.repaired(rgb)
        red = Self.repaired(red)
        green = Self.repaired(green)
        blue = Self.repaired(blue)
        let usual = Self()
        if !shadowSplit.isFinite { shadowSplit = usual.shadowSplit }
        if !darkSplit.isFinite { darkSplit = usual.darkSplit }
        if !lightSplit.isFinite { lightSplit = usual.lightSplit }
        shadowSplit = min(90, max(5, shadowSplit))
        darkSplit = min(95, max(shadowSplit + 2, darkSplit))
        lightSplit = min(98, max(darkSplit + 2, lightSplit))
    }

    private static func repaired(_ points: [CurvePoint]) -> [CurvePoint] {
        let sorted = points.filter { $0.x.isFinite && $0.y.isFinite }
            .map { CurvePoint(x: $0.x, y: min(1, max(0, $0.y))) }
            .sorted { $0.x < $1.x }
        guard let first = sorted.first, let last = sorted.last, sorted.count >= 2 else { return linear }
        var kept = [CurvePoint(x: 0, y: first.y)]
        for point in sorted.dropFirst().dropLast() where point.x > kept[kept.count - 1].x + 0.004 && point.x < 0.996 {
            kept.append(point)
        }
        kept.append(CurvePoint(x: 1, y: last.y))
        return kept
    }

    /// The whole curve, one table for each channel, `count` entries from black to white.
    public func tables(count: Int) -> (red: [Float], green: [Float], blue: [Float]) {
        let parametric = isParametric ? parametricCurve() : nil
        let all = SmoothCurve(rgb)
        let tones = (0..<count).map { index -> Double in
            let tone = Double(index) / Double(count - 1)
            return all(parametric?(tone) ?? tone)
        }
        func table(_ points: [CurvePoint]) -> [Float] {
            guard points != Self.linear else { return tones.map { Float($0) } }
            let curve = SmoothCurve(points)
            return tones.map { Float(curve($0)) }
        }
        return (table(red), table(green), table(blue))
    }

    /// Darks bends the whole range below the middle divider and Lights the whole range above it, Shadows and
    /// Highlights just the ranges past the outer dividers. Each bend is a gamma curve across its range, which keeps the
    /// curve rising however far the sliders go; the smooth curve through the result joins the halves without a corner.
    private func parametricCurve() -> SmoothCurve {
        SmoothCurve((0...32).map { index in
            let x = Double(index) / 32
            let ends = Self.bend(x, lower: shadowSplit / 100, shadows, upper: lightSplit / 100, highlights)
            return CurvePoint(x: x, y: Self.bend(ends, lower: darkSplit / 100, darks, upper: darkSplit / 100, lights))
        })
    }

    /// Bends the tones below `lower` by `low` and above `upper` by `high`, leaving black, white and the dividers in place.
    private static func bend(_ tone: Double, lower: Double, _ low: Double, upper: Double, _ high: Double) -> Double {
        let strength = 1.66
        if tone < lower {
            return lower * pow(tone / lower, pow(2, -low / 100 * strength))
        }
        if tone > upper {
            let rest = 1 - upper
            return 1 - rest * pow((1 - tone) / rest, pow(2, high / 100 * strength))
        }
        return tone
    }
}
