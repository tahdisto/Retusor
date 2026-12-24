import CoreGraphics

/// A line drawn along something that should stand upright or lie level. 0…1 across the photo, from its top left.
public struct PerspectiveGuide: Codable, Hashable, Sendable {
    public var start: CGPoint
    public var end: CGPoint

    public init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }
}

public enum CropAspect: Codable, Hashable, Sendable {
    case free
    case original
    case ratio(width: Double, height: Double)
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
            [guide.start.x, guide.start.y, guide.end.x, guide.end.y].allSatisfy(\.isFinite)
                && hypot(guide.end.x - guide.start.x, guide.end.y - guide.start.y) > 0.01
        }.prefix(Self.maximumGuides))
        if case .ratio(let width, let height) = aspect,
           !(width.isFinite && height.isFinite && width > 0 && height > 0) { aspect = .free }
        if let rect = crop,
           ![rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite) { crop = nil }
    }
}
