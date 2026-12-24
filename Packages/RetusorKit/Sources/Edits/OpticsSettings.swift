public struct OpticsSettings: SettingGroup {
    /// The lens's own correction from the file, where it has one. Applied while the RAW is decoded.
    public var lensProfile = true
    public var removeChromaticAberration = false
    public var purpleAmount = 0.0
    public var purpleHueLow = 270.0
    public var purpleHueHigh = 310.0
    public var greenAmount = 0.0
    public var greenHueLow = 60.0
    public var greenHueHigh = 120.0
    /// Positive straightens a barrel, negative a pincushion.
    public var distortion = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.purpleAmount, SettingRange.unit),
        .init(\.purpleHueLow, SettingRange.hue, 270),
        .init(\.purpleHueHigh, SettingRange.hue, 310),
        .init(\.greenAmount, SettingRange.unit),
        .init(\.greenHueLow, SettingRange.hue, 60),
        .init(\.greenHueHigh, SettingRange.hue, 120),
        .init(\.distortion, SettingRange.tone),
    ]

    public var defringes: Bool { purpleAmount != 0 || greenAmount != 0 }
    public var adjusts: Bool { !lensProfile || removeChromaticAberration || defringes || distortion != 0 }

    public mutating func repair() {
        if purpleHueLow > purpleHueHigh { swap(&purpleHueLow, &purpleHueHigh) }
        if greenHueLow > greenHueHigh { swap(&greenHueLow, &greenHueHigh) }
    }
}
