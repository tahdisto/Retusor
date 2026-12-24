import AppKit

/// What a slider's track is painted with.
public enum SliderTrack: Sendable {
    case plain
    case temperature
    case tint
    case chroma
    /// Neighboring hues around a color's center, in degrees.
    case hue(Double)
    /// Gray to that color.
    case saturation(Double)
    /// Dark to light in that color's hue.
    case luminance(Double)

    /// From left to right. Nil for the plain track.
    public var colors: [NSColor]? {
        switch self {
        case .plain:
            return nil
        case .temperature:
            return [NSColor(srgbRed: 0.22, green: 0.46, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.98, green: 0.82, blue: 0.18, alpha: 1)]
        case .tint:
            return [NSColor(srgbRed: 0.28, green: 0.70, blue: 0.34, alpha: 1), NSColor(srgbRed: 0.70, green: 0.40, blue: 0.64, alpha: 1)]
        case .chroma:
            return [NSColor(srgbRed: 0.62, green: 0.62, blue: 0.64, alpha: 1), NSColor(srgbRed: 0.86, green: 0.18, blue: 0.20, alpha: 1)]
        case .hue(let degrees):
            return [Self.color(degrees - 50, saturation: 0.85, brightness: 0.9), Self.color(degrees + 50, saturation: 0.85, brightness: 0.9)]
        case .saturation(let degrees):
            return [NSColor(srgbRed: 0.55, green: 0.55, blue: 0.56, alpha: 1), Self.color(degrees, saturation: 0.9, brightness: 0.9)]
        case .luminance(let degrees):
            return [Self.color(degrees, saturation: 0.55, brightness: 0.18), Self.color(degrees, saturation: 0.35, brightness: 0.95)]
        }
    }

    private static func color(_ degrees: Double, saturation: CGFloat, brightness: CGFloat) -> NSColor {
        let turns = degrees / 360
        return NSColor(hue: turns - turns.rounded(.down), saturation: saturation, brightness: brightness, alpha: 1)
    }
}
