/// Eight colors, each with its own hue, saturation and luminance shift.
public struct MixerSettings: SettingGroup {
    public static let names = ["Reds", "Oranges", "Yellows", "Greens", "Aquas", "Blues", "Purples", "Magentas"]
    /// Where each color sits on the wheel, in degrees.
    public static let centers = [0.0, 30, 60, 120, 180, 240, 270, 300]

    public var hue = none
    public var saturation = none
    public var luminance = none

    private static let none = [Double](repeating: 0, count: 8)

    public init() {}

    public static let fields: [SettingField<Self>] = (0..<8).flatMap { index in
        [SettingField(\Self.hue[index], SettingRange.tone),
         SettingField(\Self.saturation[index], SettingRange.tone),
         SettingField(\Self.luminance[index], SettingRange.tone)]
    }

    public var adjusts: Bool { self != Self() }

    public mutating func repair() {
        func eight(_ values: [Double]) -> [Double] { Array((values + Self.none).prefix(8)) }
        hue = eight(hue)
        saturation = eight(saturation)
        luminance = eight(luminance)
    }
}
