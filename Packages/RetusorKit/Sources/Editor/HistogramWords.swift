import Foundation

/// What the marks at the ends of the histogram say.
public enum HistogramWords {
    public enum End: Sendable { case shadows, highlights }

    /// A few pixels are no loss.
    public static func isLost(_ share: Double?) -> Bool { (share ?? 0) > 0.0002 }

    /// `share` is the part of the photo that's lost, 0…1. A print has no tones as white or as black as a screen's.
    public static func help(_ end: End, share: Double?, isPrint: Bool = false, isOn: Bool) -> String {
        let (place, color) = end == .shadows ? ("shadows", "blue") : ("highlights", "red")
        guard let share, isLost(share) else {
            return "Nothing is clipped in the \(place). " + (isPrint ? "The \(end == .shadows ? "black" : "white") of the paper isn't counted. " : "") + (isOn ? "Click to stop marking such places in \(color)." : "Click to mark such places in \(color) as soon as there are any.")
        }
        let part = share < 0.001 ? "less than 0.1%" : (share * 100).formatted(.number.precision(.fractionLength(share < 0.1 ? 0...1 : 0...0)).locale(Locale(identifier: "en_US"))) + "%"
        return "Detail is lost in the \(place), on \(part) of the photo. " + (isOn ? "Click to stop marking it in \(color)." : "Click to mark it in \(color).")
    }
}
