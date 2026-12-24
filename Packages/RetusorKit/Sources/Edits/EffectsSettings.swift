public struct EffectsSettings: SettingGroup {
    /// Local contrast. Texture is the fine detail, Clarity the broad shapes.
    public var texture = 0.0
    public var clarity = 0.0
    public var dehaze = 0.0
    /// Negative darkens the edges, positive lightens them.
    public var vignetteAmount = 0.0
    public var vignetteMidpoint = 50.0
    public var vignetteRoundness = 0.0
    public var vignetteFeather = 50.0
    /// How much bright spots are spared by a dark vignette.
    public var vignetteHighlights = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.texture, SettingRange.tone),
        .init(\.clarity, SettingRange.tone),
        .init(\.dehaze, SettingRange.tone),
        .init(\.vignetteAmount, SettingRange.tone),
        .init(\.vignetteMidpoint, SettingRange.unit, 50),
        .init(\.vignetteRoundness, SettingRange.tone),
        .init(\.vignetteFeather, SettingRange.unit, 50),
        .init(\.vignetteHighlights, SettingRange.unit),
    ]

    public var adjusts: Bool { texture != 0 || clarity != 0 || dehaze != 0 || vignetteAmount != 0 }
}
