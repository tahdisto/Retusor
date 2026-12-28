import CoreGraphics
import Edits

/// Where a brush has been since it was pressed. Places on the canvas are in the screen's own pixels.
struct BrushPath {
    /// In the photo's pixels.
    private(set) var points: [CGPoint]
    /// The same.
    let diameter: Double
    let start: CGPoint
    /// Whether it was a drag so far, and not a click.
    private(set) var hasMoved = false
    /// Of the brush, on the screen, in its points and in pixels.
    private let size, pixelsPerPoint: Double
    private var last: CGPoint
    /// Where a straight part began: how many points there were, and the place.
    private var line: (count: Int, from: CGPoint)?

    /// Nil where strong perspective shows nothing of the photo.
    init?(at point: CGPoint, size: Double, pixelsPerPoint: Double, diameters: ClosedRange<Double>, _ places: PhotoPlaces) {
        guard let source = PhotoPlaces.reached([places.inPhoto(point)]).first else { return nil }
        (points, start, last, self.size, self.pixelsPerPoint) = ([source], point, point, size, pixelsPerPoint)
        diameter = places.diameter(size * pixelsPerPoint, at: point, diameters)
    }

    /// `isStraight` draws a line from where it was first true, at any angle. False while it's still a click.
    @discardableResult mutating func drag(to point: CGPoint, isStraight: Bool, _ places: PhotoPlaces) -> Bool {
        // A hand that clicks moves a little.
        guard hasMoved || hypot(point.x - start.x, point.y - start.y) > min(3, size / 4) * pixelsPerPoint else { return false }
        hasMoved = true
        if isStraight {
            let line = line ?? (points.count, last)
            self.line = line
            points.removeSubrange(line.count...)
            points += PhotoPlaces.reached(places.straight(from: line.from, to: point))
        } else {
            line = nil
            points += PhotoPlaces.reached([places.inPhoto(point)])
        }
        last = point
        return true
    }

    /// As in other apps: click, then click with Shift, for a line between the two.
    func line(from end: CGPoint, _ places: PhotoPlaces) -> [CGPoint] { [end] + PhotoPlaces.reached(places.straight(from: places.onCanvas(end), to: start)) }

    /// Fewer points, off by half a point of the screen, which no one sees, and by not much for a small brush.
    func simplified(_ points: [CGPoint]) -> [CGPoint] { RetouchStroke.simplified(points, tolerance: max(0.3, diameter * min(0.04, 0.5 / size))) }
}

extension PhotoPlaces {
    /// Of a brush in the photo's pixels, from its size on the canvas.
    func diameter(_ size: Double, at point: CGPoint, _ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, length(size, at: point))) }

    /// A brush at a point of the canvas: its edge, and what's inside of it that has all of its strength. Round on the photo, it
    /// may be an oval here.
    func outline(at point: CGPoint, diameter: Double, hardness: Double) -> (edge: [CGPoint], core: [CGPoint])? {
        let center = inPhoto(point)
        guard !Self.reached([center]).isEmpty else { return nil }
        return (ring(center, diameter / 2), hardness < 100 ? ring(center, diameter / 2 * hardness / 100) : [])
    }
}
