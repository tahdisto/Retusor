public struct DetailSettings: SettingGroup {
    public var sharpenAmount = 0.0
    public var sharpenRadius = 10.0
    public var sharpenMasking = 0.0
    public var noiseLuminance = 0.0
    public var noiseColor = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.sharpenAmount, 0...150),
        .init(\.sharpenRadius, SettingRange.unit, 10),
        .init(\.sharpenMasking, SettingRange.unit),
        .init(\.noiseLuminance, SettingRange.unit),
        .init(\.noiseColor, SettingRange.unit),
    ]

    public var adjustsSharpening: Bool { sharpenAmount != 0 }
    public var adjustsNoise: Bool { noiseLuminance != 0 || noiseColor != 0 }
    public var adjusts: Bool { adjustsSharpening || adjustsNoise }
}
