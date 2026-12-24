import CoreGraphics
import Foundation

/// A line drawn along something that should stand upright or lie level. 0…1 across the photo, from its top left.
public struct PerspectiveGuide: Codable, Hashable, Sendable {
    public var start: CGPoint
    public var end: CGPoint

    public init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }

    /// Anything shorter is a click, not a line.
    public var isLongEnough: Bool { hypot(end.x - start.x, end.y - start.y) > 0.01 }
}

public enum CropAspect: Codable, Hashable, Sendable {
    case free
    case original
    case ratio(width: Double, height: Double)

    /// Width over height, or nil for any shape.
    public func shape(of frame: PixelSize) -> Double? {
        switch self {
        case .free: nil
        case .original: Double(frame.width) / Double(max(1, frame.height))
        case .ratio(let width, let height): width / height
        }
    }

    public static let presets: [Self] = [.free, .original] + [(1, 1), (4, 3), (3, 2), (16, 9), (4, 5), (9, 16)].map { .ratio(width: $0.0, height: $0.1) }

    public var title: String {
        switch self {
        case .free: return "Free"
        case .original: return "Original"
        case .ratio(var width, var height):
            if width == width.rounded(), height == height.rounded(), max(width, height) < 1e6 {
                var (a, b) = (width, height)
                while b > 0 { (a, b) = (b, a.truncatingRemainder(dividingBy: b)) }
                (width, height) = (width / a, height / a)
            }
            let format = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...3)).locale(Locale(identifier: "en_US_POSIX"))
            return "\(width.formatted(format)):\(height.formatted(format))"
        }
    }
}

public struct GeometrySettings: SettingGroup {
    /// Clockwise.
    public var quarterTurns = 0
    public var flippedHorizontally = false
    public var flippedVertically = false
    /// Degrees, clockwise.
    public var angle = 0.0
    public var vertical = 0.0
    public var horizontal = 0.0
    public var guides: [PerspectiveGuide] = []
    public var aspect = CropAspect.free
    /// 0…1 of the turned photo, from its top left. Nil is the largest crop with no empty corners.
    public var crop: CGRect?

    public static let maximumGuides = 4

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.angle, -45...45),
        .init(\.vertical, SettingRange.tone),
        .init(\.horizontal, SettingRange.tone),
    ]

    public var adjusts: Bool {
        quarterTurns != 0 || flippedHorizontally || flippedVertically || angle != 0 || vertical != 0 || horizontal != 0
            || crop != nil
    }

    public mutating func repair() {
        quarterTurns = ((quarterTurns % 4) + 4) % 4
        guides = Array(guides.filter { guide in
            [guide.start.x, guide.start.y, guide.end.x, guide.end.y].allSatisfy(\.isFinite) && guide.isLongEnough
        }.prefix(Self.maximumGuides))
        if case .ratio(let width, let height) = aspect,
           !(width.isFinite && height.isFinite && width > 0 && height > 0) { aspect = .free }
        if let rect = crop,
           ![rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite) { crop = nil }
    }
}
