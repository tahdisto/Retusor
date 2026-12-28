import CoreGraphics
import Edits

/// The curves the panel shows one at a time.
public enum CurvePage: String, CaseIterable, Identifiable, Sendable {
    case parametric = "Parametric", rgb = "RGB", red = "Red", green = "Green", blue = "Blue"

    public var id: Self { self }

    /// Nil for the parametric curve, which has no points.
    var points: WritableKeyPath<CurveSettings, [CurvePoint]>? {
        switch self {
        case .parametric: nil
        case .rgb: \.rgb
        case .red: \.red
        case .green: \.green
        case .blue: \.blue
        }
    }

    public func points(of curve: CurveSettings) -> [CurvePoint] { points.map { curve[keyPath: $0] } ?? [] }

    /// This page's curve alone, from black to white, 0…1.
    public func samples(of curve: CurveSettings, count: Int) -> [Double] {
        var alone = CurveSettings()
        if let points {
            alone.rgb = curve[keyPath: points]
        } else {
            alone = curve
            (alone.rgb, alone.red, alone.green, alone.blue) = (CurveSettings.linear, CurveSettings.linear, CurveSettings.linear, CurveSettings.linear)
        }
        return alone.tables(count: count).red.map(Double.init)
    }

    /// Takes away the point nearest to a double click. The ends stay.
    public func removePoint(at place: CGPoint, from curve: inout CurveSettings) {
        guard let points else { return }
        let all = curve[keyPath: points]
        guard let index = CurveDrag.nearest(to: place, in: all), index > 0, index < all.count - 1 else { return }
        curve[keyPath: points].remove(at: index)
    }

    /// Puts a point on the curve in the middle of its widest gap.
    public func addPoint(to curve: inout CurveSettings) {
        guard let points else { return }
        let all = curve[keyPath: points]
        guard all.count < CurveDrag.mostPoints, let gap = (1..<all.count).max(by: { all[$0].x - all[$0 - 1].x < all[$1].x - all[$1 - 1].x }) else { return }
        let x = (all[gap - 1].x + all[gap].x) / 2, samples = samples(of: curve, count: 1025)
        curve[keyPath: points].insert(CurvePoint(x: x, y: samples[Int((x * 1024).rounded())]), at: gap)
    }

    /// Up or down, 0…1.
    public func movePoint(_ index: Int, by amount: Double, in curve: inout CurveSettings) {
        guard let points, curve[keyPath: points].indices.contains(index) else { return }
        curve[keyPath: points][index].y = min(1, max(0, curve[keyPath: points][index].y + amount))
    }
}

/// What a drag in the graph moves, picked where it starts and kept until it ends. Places are 0…1 with black at the
/// bottom left.
public struct CurveDrag: Sendable {
    private enum Grip: Sendable {
        case point(Int)
        case divider(Int)
        case tones(Int, from: Double)
    }

    private let page: CurvePage
    private let start: CGPoint
    private let grip: Grip
    /// With another number of points, by Undo for one, the grip's is another point.
    private let count: Int

    private static let reach = 0.055
    private static let gap = 0.01
    static let mostPoints = 16
    // Key paths written in code hold nothing that changes.
    nonisolated(unsafe) private static let tones: [WritableKeyPath<CurveSettings, Double>] = [\.shadows, \.darks, \.lights, \.highlights]

    /// The point being dragged, if it's a point.
    public var point: Int? { if case .point(let index) = grip { index } else { nil } }

    /// Pressing a point takes it; anywhere else adds one there and takes that. On the parametric curve, the bottom edge
    /// takes the nearest divider, and the rest the tones under the pointer. Nil where there's nothing to take.
    public init?(at place: CGPoint, page: CurvePage, curve: inout CurveSettings) {
        self.page = page
        start = place
        guard let points = page.points else {
            count = 0
            let splits = [curve.shadowSplit, curve.darkSplit, curve.lightSplit], tone = place.x * 100
            if place.y < 0.12 {
                grip = .divider(splits.indices.min { abs(splits[$0] - tone) < abs(splits[$1] - tone) } ?? 0)
            } else {
                let index = splits.firstIndex { tone < $0 } ?? 3
                grip = .tones(index, from: curve[keyPath: Self.tones[index]])
            }
            return
        }
        var all = curve[keyPath: points]
        if let index = Self.nearest(to: place, in: all) {
            (grip, count) = (.point(index), all.count)
            return
        }
        let new = CurvePoint(x: place.x, y: min(1, max(0, place.y)))
        guard all.count < Self.mostPoints, new.x > Self.gap, new.x < 1 - Self.gap, all.allSatisfy({ abs($0.x - new.x) > Self.gap }) else { return nil }
        let index = all.firstIndex { $0.x > new.x } ?? all.count
        all.insert(new, at: index)
        curve[keyPath: points] = all
        (grip, count) = (.point(index), all.count)
    }

    static func nearest(to place: CGPoint, in points: [CurvePoint]) -> Int? {
        func distance(_ index: Int) -> Double { hypot(points[index].x - place.x, points[index].y - place.y) }
        return points.indices.min { distance($0) < distance($1) }.flatMap { distance($0) < reach ? $0 : nil }
    }

    public func move(to place: CGPoint, curve: inout CurveSettings) {
        switch grip {
        case .point(let index):
            guard let points = page.points, curve[keyPath: points].count == count else { return }
            var all = curve[keyPath: points]
            all[index].y = min(1, max(0, place.y))
            if index > 0, index < all.count - 1 {
                all[index].x = min(all[index + 1].x - Self.gap, max(all[index - 1].x + Self.gap, place.x))
            }
            curve[keyPath: points] = all
        case .divider(let index):
            let tone = (place.x * 100).rounded()
            switch index {
            case 0: curve.shadowSplit = min(curve.darkSplit - 2, max(5, tone))
            case 1: curve.darkSplit = min(curve.lightSplit - 2, max(curve.shadowSplit + 2, tone))
            default: curve.lightSplit = min(98, max(curve.darkSplit + 2, tone))
            }
        case .tones(let index, let from):
            curve[keyPath: Self.tones[index]] = min(100, max(-100, (from + (place.y - start.y) * 200).rounded()))
        }
    }
}
