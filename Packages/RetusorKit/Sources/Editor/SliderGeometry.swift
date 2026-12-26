import CoreGraphics
import Foundation

/// Where along the track a value sits, and which value a point on the track stands for.
public enum SliderGeometry {
    public static let knobSize = CGSize(width: 20, height: 14)
    /// The track's thickness: a color track is a little thicker, so its colors read.
    public static let plainTrack: CGFloat = 4
    public static let colorTrack: CGFloat = 5

    /// The fraction whose knob is centered at `x` on a track `width` wide: the knob's center travels from half a knob
    /// in from one end to half a knob in from the other.
    public static func fraction(atX x: CGFloat, width: CGFloat) -> Double {
        let travel = width - knobSize.width
        guard travel > 0 else { return 0 }
        return Double(min(1, max(0, (x - knobSize.width / 2) / travel)))
    }

    /// How far the fill reaches: to the knob's center, as macOS's own sliders do, except over the last few points at
    /// each end, where it ramps quickly to empty and to full, so the glass knob shows none at the minimum and all at
    /// the maximum.
    public static func fillWidth(fraction: Double, width: CGFloat) -> CGFloat {
        let half = knobSize.width / 2, travel = max(0, width - knobSize.width)
        let position = CGFloat(fraction) * travel, ramp = min(6, travel / 2)
        guard ramp > 0 else { return CGFloat(fraction) * width }
        if position < ramp { return position / ramp * (ramp + half) }
        let remaining = travel - position
        if remaining < ramp { return width - remaining / ramp * (ramp + half) }
        return position + half
    }

    public static func knobCenter(fraction: Double, width: CGFloat) -> CGFloat {
        knobSize.width / 2 + CGFloat(fraction) * max(0, width - knobSize.width)
    }
}

/// How values are spread along a track.
public enum SliderScale: Sendable {
    case linear
    /// Kelvin by their inverse, which is how evenly the eye sees them.
    case mired
    /// Each step a part of the value: from a dot to a palm.
    case logarithmic

    public func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let low = placed(range.lowerBound), high = placed(range.upperBound), value = placed(value)
        guard low != high, value.isFinite else { return 0 }
        return min(1, max(0, (value - low) / (high - low)))
    }

    public func value(at fraction: Double, in range: ClosedRange<Double>) -> Double {
        let low = placed(range.lowerBound), high = placed(range.upperBound)
        return min(range.upperBound, max(range.lowerBound, taken(low + fraction * (high - low))))
    }

    /// The value next to one, a twentieth of the track away and a step at least, among the multiples of `step`.
    public func stepped(_ value: Double, up: Bool, in range: ClosedRange<Double>, step: Double) -> Double {
        let far = (self.value(at: fraction(of: value, in: range) + (up ? 0.05 : -0.05), in: range) / step).rounded() * step
        let next = up ? max(far, value + step) : min(far, value - step)
        return min(range.upperBound, max(range.lowerBound, next))
    }

    private func placed(_ value: Double) -> Double {
        switch self { case .linear: value; case .mired: 1 / value; case .logarithmic: log(value) }
    }

    private func taken(_ place: Double) -> Double {
        switch self { case .linear: place; case .mired: 1 / place; case .logarithmic: exp(place) }
    }
}
