import CoreGraphics
import Edits
import simd

/// Whole pixels of the photo, the last column and row not included.
struct PixelBox: Hashable, Sendable {
    var x0, y0, x1, y1: Int

    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
    var isEmpty: Bool { x1 <= x0 || y1 <= y0 }

    func grown(_ by: Int) -> Self { Self(x0: x0 - by, y0: y0 - by, x1: x1 + by, y1: y1 + by) }
    func moved(_ dx: Int, _ dy: Int) -> Self { Self(x0: x0 + dx, y0: y0 + dy, x1: x1 + dx, y1: y1 + dy) }
    func clipped(_ width: Int, _ height: Int) -> Self { Self(x0: max(0, x0), y0: max(0, y0), x1: min(width, x1), y1: min(height, y1)) }
    func meets(_ other: Self) -> Bool { x0 < other.x1 && other.x0 < x1 && y0 < other.y1 && other.y0 < y1 }
}

/// Numbers in a box, row by row. A class of its own, as arrays check every index, and these are read a billion times.
final class Plane<Value>: @unchecked Sendable {
    let width, height: Int
    let at: UnsafeMutablePointer<Value>
    var count: Int { width * height }

    init(_ width: Int, _ height: Int, _ value: Value) {
        (self.width, self.height) = (width, height)
        at = .allocate(capacity: max(1, width * height))
        at.initialize(repeating: value, count: max(1, width * height))
    }

    deinit { at.deallocate() }
}

/// How much of each pixel a stroke restores, 0…1, over the part of the photo it touches.
struct StrokeCoverage {
    let box: PixelBox
    let plane: Plane<Float>

    static func box(_ stroke: RetouchStroke, in size: PixelSize) -> PixelBox {
        let points = stroke.points.map { SIMD2(Float($0.x), Float($0.y)) }, reach = Float(stroke.diameter / 2) + 1
        guard let first = points.first else { return PixelBox(x0: 0, y0: 0, x1: 0, y1: 0) }
        let low = points.reduce(first) { simd_min($0, $1) } - reach, high = points.reduce(first) { simd_max($0, $1) } + reach
        return PixelBox(x0: Int(low.x.rounded(.down)), y0: Int(low.y.rounded(.down)), x1: Int(high.x.rounded(.up)), y1: Int(high.y.rounded(.up))).clipped(size.width, size.height)
    }

    /// From the distance to the line. Dabs along it would show as beads.
    init(_ stroke: RetouchStroke, in size: PixelSize) {
        box = Self.box(stroke, in: size)
        plane = Plane(max(0, box.width), max(0, box.height), 0)
        guard !box.isEmpty else { return }
        let points = stroke.points.map { SIMD2(Float($0.x), Float($0.y)) }, radius = Float(stroke.diameter / 2)
        let soft = max(1, radius * (1 - Float(stroke.hardness / 100)))
        for index in 0..<max(1, points.count - 1) {
            let start = points[index], end = points[min(index + 1, points.count - 1)], line = end - start, length = max(1e-6, simd_length_squared(line))
            let left = max(box.x0, Int(min(start.x, end.x) - radius - 1)), right = max(left, min(box.x1, Int(max(start.x, end.x) + radius + 2)))
            let top = max(box.y0, Int(min(start.y, end.y) - radius - 1)), bottom = max(top, min(box.y1, Int(max(start.y, end.y) + radius + 2)))
            for y in top..<bottom {
                for x in left..<right {
                    let from = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - start, t = min(1, max(0, simd_dot(from, line) / length))
                    let u = min(1, max(0, (radius + 0.5 - simd_length(from - t * line)) / soft)), place = (y - box.y0) * box.width + x - box.x0
                    plane.at[place] = max(plane.at[place], u * u * (3 - 2 * u))
                }
            }
        }
    }

    subscript(x: Int, y: Int) -> Float {
        x >= box.x0 && y >= box.y0 && x < box.x1 && y < box.y1 ? plane.at[(y - box.y0) * box.width + x - box.x0] : 0
    }
}

/// How a stroke is taken apart. Long thin ones are healed in pieces, as what's around them changes along the way.
struct StrokeShape {
    static let usualSide = 128
    /// For a stroke so large that nothing in one piece fits.
    static let smallSide = 64

    let box: PixelBox
    /// The pieces are the cells of a grid over the box.
    let cells, columns: Int
    let side: Int
    /// How far around a piece it's compared with other places, and how far away these may be.
    let ring, reach: Int

    init(_ coverage: StrokeCoverage, side wanted: Int = 0) {
        box = coverage.box
        let size = max(box.width, box.height), thickness = Self.thickness(coverage.plane)
        let isLong = wanted == Self.smallSide || (size > Self.usualSide && size > 4 * thickness)
        side = wanted == Self.smallSide ? wanted : isLong ? Self.usualSide : size
        ring = min(14, max(5, (isLong ? min(side, 4 * thickness) : size) / 6))
        columns = isLong ? (box.width + side - 1) / side : 1
        cells = columns * (isLong ? (box.height + side - 1) / side : 1)
        reach = isLong ? 3 * side : max(96, min(max(900, size * 8 / 5), 3 * size))
    }

    func cell(_ index: Int) -> PixelBox {
        guard cells > 1 else { return box }
        let x = box.x0 + index % columns * side, y = box.y0 + index / columns * side
        return PixelBox(x0: x, y0: y, x1: min(box.x1, x + side), y1: min(box.y1, y + side))
    }

    /// Across the thickest part, by a coarse distance to the edge.
    private static func thickness(_ coverage: Plane<Float>) -> Int {
        let w = coverage.width, h = coverage.height
        var distance = [Int32](repeating: 0, count: coverage.count), most: Int32 = 0
        distance.withUnsafeMutableBufferPointer { d in
            for y in 0..<h {
                for x in 0..<w where coverage.at[y * w + x] > 0 {
                    let p = y * w + x
                    d[p] = min(x > 0 ? d[p - 1] : 0, y > 0 ? d[p - w] : 0, x > 0 && y > 0 ? d[p - w - 1] + 1 : 0) + 3
                }
            }
            for y in stride(from: h - 1, through: 0, by: -1) {
                for x in stride(from: w - 1, through: 0, by: -1) {
                    let p = y * w + x
                    guard d[p] > 0 else { continue }
                    d[p] = min(d[p], x + 1 < w ? d[p + 1] + 3 : 3, y + 1 < h ? d[p + w] + 3 : 3)
                    most = max(most, d[p])
                }
            }
        }
        return Int(most) * 2 / 3
    }
}
