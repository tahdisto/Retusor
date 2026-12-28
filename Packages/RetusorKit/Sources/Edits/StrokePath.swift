import CoreGraphics

/// The points of a stroke as one short string, each as tenths from the one before: as a list, every number would have a line
/// of its own in the file.
enum StrokePath {
    /// What's read back has to be equal, so points are in tenths from the start.
    static func tenths(_ value: Double) -> Double { value.isFinite && abs(value) < 1e6 ? (value * 10).rounded() / 10 + 0 : .nan }

    static func text(_ points: [CGPoint]) -> String {
        var last = (x: 0, y: 0)
        return points.map { point in
            let x = Int((point.x * 10).rounded()), y = Int((point.y * 10).rounded())
            defer { last = (x, y) }
            return "\(x - last.x) \(y - last.y)"
        }.joined(separator: " ")
    }

    /// Nil for what isn't a list of points.
    static func points(_ text: String) -> [CGPoint]? {
        let numbers = text.split(separator: " ").map { Int($0) }
        guard !numbers.isEmpty, numbers.count % 2 == 0, numbers.allSatisfy({ $0.map { $0.magnitude < 30_000_000 } ?? false }) else { return nil }
        var points: [CGPoint] = [], x = 0, y = 0
        for index in stride(from: 0, to: numbers.count, by: 2) {
            x += numbers[index]!
            y += numbers[index + 1]!
            points.append(CGPoint(x: Double(x) / 10, y: Double(y) / 10))
        }
        return points
    }
}
