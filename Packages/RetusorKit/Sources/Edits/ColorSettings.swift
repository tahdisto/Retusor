/// Where the white of the light falls.
public enum WhiteBalance: Codable, Hashable, Sendable {
    /// As the camera chose.
    case original
    /// The color of the light in Kelvin and its green–magenta offset. For RAW.
    case kelvin(temperature: Double, tint: Double)
    /// Warmer or cooler than the picture is, −100…100 each. For pictures whose light isn't known.
    case relative(temperature: Double, tint: Double)

    public static let kelvinRange: ClosedRange<Double> = 2000...50000
    public static let kelvinTintRange: ClosedRange<Double> = -150...150

    func normalized() -> Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ initial: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : initial
        }
        switch self {
        case .original:
            return .original
        case .kelvin(let temperature, let tint):
            return .kelvin(temperature: clamp(temperature, Self.kelvinRange, 6500), tint: clamp(tint, Self.kelvinTintRange, 0))
        case .relative(let temperature, let tint):
            let result = (clamp(temperature, SettingRange.tone, 0), clamp(tint, SettingRange.tone, 0))
            return result == (0, 0) ? .original : .relative(temperature: result.0, tint: result.1)
        }
    }
}

public struct ColorSettings: SettingGroup {
    public var whiteBalance = WhiteBalance.original
    public var vibrance = 0.0
    public var saturation = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.vibrance, SettingRange.tone),
        .init(\.saturation, SettingRange.tone),
    ]

    public var adjusts: Bool { self != Self() }
    public mutating func repair() { whiteBalance = whiteBalance.normalized() }
}
