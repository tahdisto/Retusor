import Edits
import Engine

/// What the Temperature and Tint sliders show and set: Kelvin when the photo knows its light, as a RAW does, and
/// warmer or cooler than it is otherwise.
public struct WhiteBalanceScale: Equatable, Sendable {
    public let isKelvin: Bool
    public let temperature: Double
    public let tint: Double

    public init(_ balance: WhiteBalance, asShot: WhitePoint?) {
        isKelvin = asShot != nil
        switch balance {
        case .kelvin(let temperature, let tint) where isKelvin: (self.temperature, self.tint) = (temperature, tint)
        case .relative(let temperature, let tint) where !isKelvin: (self.temperature, self.tint) = (temperature, tint)
        // Pasted from a photo that didn't know its light.
        default: if let asShot { let white = WhiteBalanceMath.white(balance, asShot: asShot); (temperature, tint) = (white.temperature, white.tint) } else { (temperature, tint) = (0, 0) }
        }
    }

    public var temperatureRange: ClosedRange<Double> { isKelvin ? WhiteBalance.kelvinRange : SettingRange.tone }
    public var tintRange: ClosedRange<Double> { isKelvin ? WhiteBalance.kelvinTintRange : SettingRange.tone }

    public func with(temperature: Double) -> WhiteBalance { balance(temperature, tint) }
    public func with(tint: Double) -> WhiteBalance { balance(temperature, tint) }

    private func balance(_ temperature: Double, _ tint: Double) -> WhiteBalance {
        isKelvin ? .kelvin(temperature: temperature, tint: tint) : .relative(temperature: temperature, tint: tint)
    }
}
