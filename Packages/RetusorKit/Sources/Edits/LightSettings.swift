public struct LightSettings: SettingGroup {
    /// Stops of linear light.
    public var exposure = 0.0
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var whites = 0.0
    public var blacks = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.exposure, -5...5),
        .init(\.contrast, SettingRange.tone),
        .init(\.highlights, SettingRange.tone),
        .init(\.shadows, SettingRange.tone),
        .init(\.whites, SettingRange.tone),
        .init(\.blacks, SettingRange.tone),
    ]

    public var adjusts: Bool { self != Self() }
}
