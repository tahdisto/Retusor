import CoreGraphics
import Foundation

/// Where a stroke is copied from. It has one piece, or many if it's long and thin. None: there was nothing to copy from.
public struct RetouchSources: Hashable, Sendable {
    public struct Piece: Hashable, Sendable {
        public var index: Int
        /// How far away the copy is taken, in pixels.
        public var dx, dy: Int
        public init(index: Int, dx: Int, dy: Int) { (self.index, self.dx, self.dy) = (index, dx, dy) }
    }

    /// Of a piece: 0 when the stroke is one, otherwise 64 or 128.
    public var side: Int
    /// In the order they were healed.
    public var pieces: [Piece]
    public init(side: Int, pieces: [Piece]) { (self.side, self.pieces) = (side, pieces) }
}

/// A part of the photo that was painted over, to be restored from what's around it.
public struct RetouchStroke: Sendable, Identifiable {
    public static let diameters: ClosedRange<Double> = 2...20000

    /// Its own among the photo's strokes.
    public let id: Int
    /// Where the middle of the brush went, in pixels of the upright photo before any crop. One point for a click.
    public let points: [CGPoint]
    /// Of the brush, in the same pixels.
    public let diameter: Double
    /// The part of the brush, from its middle, that restores everything under it: 0…100. Toward the edge it fades out.
    public let hardness: Double
    /// Nil until it was worked out.
    public var sources: RetouchSources?

    /// In tenths of a pixel, as they are saved: what's read back has to be equal.
    public init(id: Int, points: [CGPoint], diameter: Double, hardness: Double, sources: RetouchSources? = nil) {
        self.id = id
        self.sources = sources
        self.points = points.map { CGPoint(x: Self.tenths($0.x), y: Self.tenths($0.y)) }
        self.diameter = Self.tenths(diameter)
        self.hardness = hardness.rounded()
    }

    private static func tenths(_ value: Double) -> Double { value.isFinite && abs(value) < 1e6 ? (value * 10).rounded() / 10 + 0 : .nan }

    var isUsable: Bool {
        // Room for the ones that come after it.
        (0..<1_000_000_000).contains(id) && !points.isEmpty && points.allSatisfy { $0.x.isFinite && $0.y.isFinite } && Self.diameters.contains(diameter) && (0...100).contains(hardness)
    }

    /// Everything it can change.
    public var bounds: CGRect {
        let across = points.map(\.x), down = points.map(\.y), reach = diameter / 2
        guard let left = across.min(), let right = across.max(), let top = down.min(), let bottom = down.max() else { return .null }
        return CGRect(x: left - reach, y: top - reach, width: right - left + diameter, height: bottom - top + diameter)
    }

    /// The fewest of the points whose line stays within `tolerance` of them all.
    public static func simplified(_ points: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard points.count > 2 else { return points.count == 2 && points[0] == points[1] ? [points[0]] : points }
        var keeps = [Bool](repeating: false, count: points.count), parts = [(0, points.count - 1)]
        (keeps[0], keeps[points.count - 1]) = (true, true)
        while let (first, last) = parts.popLast() {
            var furthest = tolerance, place: Int?
            for index in first + 1..<max(first + 1, last) {
                let distance = distance(points[index], points[first], points[last])
                if distance > furthest { (furthest, place) = (distance, index) }
            }
            guard let place else { continue }
            keeps[place] = true
            parts += [(first, place), (place, last)]
        }
        let kept = zip(points, keeps).filter(\.1).map(\.0)
        return kept.count == 2 && kept[0] == kept[1] ? [kept[0]] : kept
    }

    /// From a point to the line between two others. Not to where the line would go on: a brush goes back and forth.
    static func distance(_ point: CGPoint, _ start: CGPoint, _ end: CGPoint) -> Double {
        let dx = end.x - start.x, dy = end.y - start.y, length = dx * dx + dy * dy
        let t = length > 0 ? min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length)) : 0
        return hypot(point.x - start.x - t * dx, point.y - start.y - t * dy)
    }
}

/// Without the sources: they follow from the rest and from the photo, so finding them is no edit.
extension RetouchStroke: Hashable {
    public static func == (one: Self, other: Self) -> Bool {
        one.id == other.id && one.diameter == other.diameter && one.hardness == other.hardness && one.points == other.points
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(points.count)
        hasher.combine(points.first?.x)
        hasher.combine(points.first?.y)
    }
}

/// The points as one short string, each as tenths of a pixel from the one before: as a list, every number would have a
/// line of its own in the file.
extension RetouchStroke: Codable {
    private enum Key: String, CodingKey { case id, path, diameter, hardness, from }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self), path = try values.decode(String.self, forKey: .path)
        let numbers = path.split(separator: " ").map { Int($0) }
        guard !numbers.isEmpty, numbers.count % 2 == 0, numbers.allSatisfy({ $0.map { abs($0) < 10_000_000 } ?? false }) else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: values, debugDescription: "Not a list of points")
        }
        var points: [CGPoint] = [], x = 0, y = 0
        for index in stride(from: 0, to: numbers.count, by: 2) {
            x += numbers[index]!
            y += numbers[index + 1]!
            points.append(CGPoint(x: Double(x) / 10, y: Double(y) / 10))
        }
        self.init(id: try values.decode(Int.self, forKey: .id), points: points, diameter: try values.decode(Double.self, forKey: .diameter), hardness: try values.decode(Double.self, forKey: .hardness),
                  sources: try values.decodeIfPresent(String.self, forKey: .from).flatMap(RetouchSources.init(text:)))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self), last = (x: 0, y: 0)
        let path = points.map { point in
            let x = Int((point.x * 10).rounded()), y = Int((point.y * 10).rounded())
            defer { last = (x, y) }
            return "\(x - last.x) \(y - last.y)"
        }.joined(separator: " ")
        try values.encode(id, forKey: .id)
        try values.encode(path, forKey: .path)
        try values.encode(diameter, forKey: .diameter)
        try values.encode(hardness, forKey: .hardness)
        try values.encodeIfPresent(sources?.text, forKey: .from)
    }
}

private extension RetouchSources {
    /// The side, then three numbers for each piece.
    var text: String { ([side] + pieces.flatMap { [$0.index, $0.dx, $0.dy] }).map(String.init).joined(separator: " ") }

    /// Nil for what can't be: then they're looked for again.
    init?(text: String) {
        let parts = text.split(separator: " "), numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.count % 3 == 1, [0, 64, 128].contains(numbers[0]) else { return nil }
        self.init(side: numbers[0], pieces: stride(from: 1, to: numbers.count, by: 3).map { Piece(index: numbers[$0], dx: numbers[$0 + 1], dy: numbers[$0 + 2]) })
        guard pieces.allSatisfy({ $0.index >= 0 && abs($0.dx) < 100_000 && abs($0.dy) < 100_000 }) else { return nil }
    }
}

public struct RetouchSettings: SettingGroup {
    /// In the order they were painted: each is restored from the photo as the ones before it left it.
    public var strokes: [RetouchStroke] = []

    public init() {}

    public static let fields: [SettingField<Self>] = []
    public var adjusts: Bool { !strokes.isEmpty }
    /// For the next stroke.
    public var nextID: Int { (strokes.map(\.id).max() ?? 0) + 1 }

    /// Left alone when there's nothing to repair, which is at every step of every slider.
    public mutating func repair() {
        var known = Set<Int>()
        if strokes.allSatisfy({ $0.isUsable && known.insert($0.id).inserted }) { return }
        known = []
        strokes = strokes.filter { $0.isUsable && known.insert($0.id).inserted }
    }
}
