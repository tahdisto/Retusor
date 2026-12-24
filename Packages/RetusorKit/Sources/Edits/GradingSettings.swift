/// A color laid into one range of tones.
public struct GradeWheel: Codable, Hashable, Sendable {
    public var hue = 0.0
    public var saturation = 0.0
    public var luminance = 0.0

    public init() {}
    var adjusts: Bool { saturation != 0 || luminance != 0 }
}

public struct GradingSettings: SettingGroup {
    public var shadows = GradeWheel()
    public var midtones = GradeWheel()
    public var highlights = GradeWheel()
    /// Negative gives the shadows' color more of the picture, positive the highlights'.
    public var balance = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.shadows.hue, SettingRange.hue),
        .init(\.shadows.saturation, SettingRange.unit),
        .init(\.shadows.luminance, SettingRange.tone),
        .init(\.midtones.hue, SettingRange.hue),
        .init(\.midtones.saturation, SettingRange.unit),
        .init(\.midtones.luminance, SettingRange.tone),
        .init(\.highlights.hue, SettingRange.hue),
        .init(\.highlights.saturation, SettingRange.unit),
        .init(\.highlights.luminance, SettingRange.tone),
        .init(\.balance, SettingRange.tone),
    ]

    public var adjusts: Bool { shadows.adjusts || midtones.adjusts || highlights.adjusts }
}
