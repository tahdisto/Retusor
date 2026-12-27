import Edits

extension WhiteBalanceMath {
    /// A white balance given in kelvins as a shift from the light its photo was taken in, for photos that don't know theirs.
    public static func shift(_ balance: WhiteBalance, asShot: WhitePoint) -> WhiteBalance {
        guard case .kelvin(let temperature, let tint) = balance else { return balance }
        func clamp(_ value: Double) -> Double { min(SettingRange.tone.upperBound, max(SettingRange.tone.lowerBound, value)) }
        return .relative(temperature: clamp((1e6 / asShot.temperature - 1e6 / temperature) / relativeReach.mireds * 100), tint: clamp((tint - asShot.tint) / relativeReach.tint * 100))
    }

    /// What the sliders show for a photo that knows its light, however its white balance is given.
    public static func white(_ balance: WhiteBalance, asShot: WhitePoint) -> WhitePoint {
        switch balance {
        case .original: asShot
        case .kelvin(let temperature, let tint): WhitePoint(temperature: temperature, tint: tint)
        case .relative(let temperature, let tint):
            WhitePoint(temperature: 1e6 / max(10, 1e6 / asShot.temperature - temperature / 100 * relativeReach.mireds), tint: asShot.tint + tint / 100 * relativeReach.tint)
        }
    }
}
