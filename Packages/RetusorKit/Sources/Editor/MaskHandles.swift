import CoreGraphics
import Edits

/// What a gradient is dragged by, and the lines that show it, on the canvas.
public struct MaskHandles: Equatable, Sendable {
    public enum Part: String, CaseIterable, Sendable {
        /// Of a linear one: where all of the mask begins, where nothing is left of it, and what moves both.
        case full, empty, middle
        /// Of an ellipse. The names of its sides are from before it's turned.
        case center, left, top, right, bottom, angle
    }

    public struct Handle: Identifiable, Equatable, Sendable {
        public let part: Part
        public let place: CGPoint
        public var id: Part { part }
    }

    public let all: [Handle]
    public let lines: [[CGPoint]]
    /// Less important ones.
    public let faint: [[CGPoint]]

    /// In units. Shorter than that, a gradient couldn't be taken hold of again.
    private static let least = 10.0
    /// How far beyond the edge the handle for the angle is, in points of the screen.
    private static let stem = 28.0

    /// Nil for a shape that has none.
    init?(_ shape: MaskShape, _ places: PhotoPlaces, pixelsPerPoint: Double) {
        switch shape {
        case .none, .found: return nil
        case .linear(let line):
            let middle = Self.middle(line)
            let full = places.onCanvas(units: line.full), empty = places.onCanvas(units: line.none)
            all = [Handle(part: .full, place: full), Handle(part: .empty, place: empty), Handle(part: .middle, place: places.onCanvas(units: middle))]
            let along = CGVector(dx: line.none.x - line.full.x, dy: line.none.y - line.full.y)
            lines = [line.full, line.none].compactMap { Self.across($0, along, places) }
            faint = [Self.across(middle, along, places), [full, empty]].compactMap(\.self)
        case .radial(let ellipse):
            let center = places.onCanvas(units: ellipse.center), right = places.onCanvas(units: Self.side(ellipse, 1, 0)), length = hypot(right.x - center.x, right.y - center.y)
            let out = Self.stem * pixelsPerPoint / max(1e-6, length), angle = CGPoint(x: right.x + (right.x - center.x) * out, y: right.y + (right.y - center.y) * out)
            all = [Handle(part: .center, place: center), Handle(part: .left, place: places.onCanvas(units: Self.side(ellipse, -1, 0))), Handle(part: .top, place: places.onCanvas(units: Self.side(ellipse, 0, -1))),
                   Handle(part: .right, place: right), Handle(part: .bottom, place: places.onCanvas(units: Self.side(ellipse, 0, 1))), Handle(part: .angle, place: angle)]
            func ring(_ size: Double) -> [CGPoint] {
                (0...96).map { step in
                    let turn = Double(step) / 96 * 2 * .pi
                    return places.onCanvas(units: Self.side(ellipse, size * cos(turn), size * sin(turn)))
                }
            }
            lines = [ring(1)]
            faint = (ellipse.feather < 99.5 ? [ring(1 - ellipse.feather / 100)] : []) + [[right, angle]]
        }
    }

    /// The nearest one that's no further than `reach`.
    func handle(at point: CGPoint, reach: Double) -> Handle? {
        all.map { ($0, hypot($0.place.x - point.x, $0.place.y - point.y)) }.filter { $0.1 <= reach }.min { $0.1 < $1.1 }?.0
    }

    /// The shape with a handle at another place of the canvas. `isStraight` turns in steps of 15° as they're seen, and makes a
    /// circle of an ellipse. Nil where it can't be.
    static func dragged(_ shape: MaskShape, _ part: Part, to point: CGPoint, isStraight: Bool, _ places: PhotoPlaces) -> MaskShape? {
        switch shape {
        case .none, .found: return nil
        case .linear(var line):
            switch part {
            case .full, .empty:
                let other = part == .full ? line.none : line.full, from = places.onCanvas(units: other)
                guard let end = places.inUnits(isStraight ? stepped(point, around: from) : point), hypot(end.x - other.x, end.y - other.y) >= least else { return nil }
                if part == .full { line.full = end } else { line.none = end }
            case .middle:
                guard let to = places.inUnits(point) else { return nil }
                let from = middle(line)
                line = MaskLine(full: CGPoint(x: line.full.x + to.x - from.x, y: line.full.y + to.y - from.y), none: CGPoint(x: line.none.x + to.x - from.x, y: line.none.y + to.y - from.y))
            default: return nil
            }
            return .linear(line)
        case .radial(var ellipse):
            switch part {
            case .center:
                guard let to = places.inUnits(point) else { return nil }
                ellipse.center = to
            case .left, .right, .top, .bottom:
                guard let to = places.inUnits(point) else { return nil }
                let isWide = part == .left || part == .right, angle = (ellipse.angle + (isWide ? 0 : 90)) * .pi / 180
                let radius = max(least, abs((to.x - ellipse.center.x) * cos(angle) + (to.y - ellipse.center.y) * sin(angle)))
                if isWide || isStraight { ellipse.radii.width = radius }
                if !isWide || isStraight { ellipse.radii.height = radius }
            case .angle:
                let center = places.onCanvas(units: ellipse.center), side = places.onCanvas(units: side(ellipse, 1, 0)), radius = hypot(side.x - center.x, side.y - center.y)
                let to = isStraight ? stepped(point, around: center) : point, length = hypot(to.x - center.x, to.y - center.y)
                // Only its direction counts, and at the edge it's the one that's seen.
                guard length >= 1, let edge = places.inUnits(CGPoint(x: center.x + (to.x - center.x) / length * radius, y: center.y + (to.y - center.y) / length * radius)),
                      hypot(edge.x - ellipse.center.x, edge.y - ellipse.center.y) > 0 else { return nil }
                ellipse.angle = atan2(edge.y - ellipse.center.y, edge.x - ellipse.center.x) * 180 / .pi
            default: return nil
            }
            return .radial(ellipse)
        }
    }

    private static func middle(_ line: MaskLine) -> CGPoint { CGPoint(x: (line.full.x + line.none.x) / 2, y: (line.full.y + line.none.y) / 2) }

    /// `across` and `down` are parts of the radii.
    private static func side(_ ellipse: MaskEllipse, _ across: Double, _ down: Double) -> CGPoint {
        let angle = ellipse.angle * .pi / 180, x = across * ellipse.radii.width, y = down * ellipse.radii.height
        return CGPoint(x: ellipse.center.x + x * cos(angle) - y * sin(angle), y: ellipse.center.y + x * sin(angle) + y * cos(angle))
    }

    /// As far away as it was, in the nearest of 24 directions.
    private static func stepped(_ point: CGPoint, around center: CGPoint) -> CGPoint {
        let step = Double.pi / 12, length = hypot(point.x - center.x, point.y - center.y), angle = (atan2(point.y - center.y, point.x - center.x) / step).rounded() * step
        return CGPoint(x: center.x + length * cos(angle), y: center.y + length * sin(angle))
    }

    /// The line through a point at right angles to `along`, as far as the photo goes. Nil if it's beside it.
    private static func across(_ point: CGPoint, _ along: CGVector, _ places: PhotoPlaces) -> [CGPoint]? {
        let size = places.size
        var from = -Double.infinity, to = Double.infinity
        for (start, step, end) in [(point.x, -along.dy, size.width), (point.y, along.dx, size.height)] {
            if abs(step) < 1e-9 {
                guard (0...end).contains(start) else { return nil }
            } else {
                let ends = [-start / step, (end - start) / step]
                (from, to) = (max(from, ends.min()!), min(to, ends.max()!))
            }
        }
        guard from < to, from.isFinite, to.isFinite else { return nil }
        // Bent by the lens, it isn't straight here.
        return (0...24).map { step in
            let t = from + (to - from) * Double(step) / 24
            return places.onCanvas(units: CGPoint(x: point.x - along.dy * t, y: point.y + along.dx * t))
        }
    }
}

extension PhotoPlaces {
    /// Of masks, for a pixel of the photo.
    var unit: Double { MaskSettings.longSide / Double(transform.source.longSide) }
    /// Of the photo, in units.
    var size: CGSize { CGSize(width: Double(transform.source.width) * unit, height: Double(transform.source.height) * unit) }

    /// Nil past the horizon of a strong perspective, and just before it: masks can't hold places so far away.
    func inUnits(_ point: CGPoint) -> CGPoint? { units(inPhoto(point)) }
    func units(_ source: CGPoint) -> CGPoint? {
        let point = CGPoint(x: source.x * unit, y: source.y * unit)
        return abs(point.x) < 3e5 && abs(point.y) < 3e5 ? point : nil
    }

    func onCanvas(units point: CGPoint) -> CGPoint { onCanvas(CGPoint(x: point.x / unit, y: point.y / unit)) }
}
