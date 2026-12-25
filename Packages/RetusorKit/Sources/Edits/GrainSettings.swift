/// The crystals the film's picture is made of.
public struct GrainSettings: SettingGroup {
    public var isOn = false
    /// Times the size of the film's own crystals.
    public var crystalSize = 1.0
    /// How much the crystals differ in size, 50 as on the film.
    public var sizeVariation = 50.0
    /// The width of the dye around a developed crystal, in micrometers. Estimated.
    public var dyeCloud = 6.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.crystalSize, 0.5...3, 1),
        .init(\.sizeVariation, SettingRange.unit, 50),
        .init(\.dyeCloud, 2...20, 6),
    ]

    public var adjusts: Bool { isOn }
}
