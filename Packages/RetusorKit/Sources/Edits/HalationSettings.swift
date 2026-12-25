/// Light that goes through the film, is reflected by the back of it and exposes the film again.
public struct HalationSettings: SettingGroup {
    public var isOn = false
    /// How much is left of the layer that keeps light from coming back, 100 as on the film.
    public var antiHalation = 100.0
    /// Micrometers. The thicker the base, the wider the ring.
    public var baseThickness = 100.0
    /// How far light spreads inside the emulsion, in micrometers. Estimated, as are the ones below.
    public var scatter = 8.0
    /// How much of the returned light gets past the red layer to the green one, and from there to the blue one.
    public var penetration = 35.0
    /// Stops of light given back to what the camera clipped.
    public var highlightRecovery = 3.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.antiHalation, SettingRange.unit, 100),
        .init(\.baseThickness, 50...250, 100),
        .init(\.scatter, 0...40, 8),
        .init(\.penetration, SettingRange.unit, 35),
        .init(\.highlightRecovery, 0...8, 3),
    ]

    public var adjusts: Bool { isOn }
}
