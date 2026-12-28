/// A part of the edits that's copied, or kept in a preset, as a whole.
public enum EditGroup: String, CaseIterable, Codable, Sendable {
    // Written to files by these names.
    case light, whiteBalance, color, curve, mixer, grading, effects, detail, optics, film, halation, grain, crop, masks, retouch, background

    /// What Copy takes. The crop, masks and the retouching belong to one photo.
    public static let usual = Set(copied).subtracting([.crop, .masks, .retouch])
    /// What it can take. The subject of a photo is never where it was on another.
    public static let copied = allCases.filter { $0 != .background }
    /// What a preset can hold.
    public static let inPresets = copied.filter { ![.optics, .crop, .masks, .retouch].contains($0) }
    /// What makes a look. In every new preset, changed or not: one preset after another gives what the last gives alone.
    public static let look: Set<Self> = [.color, .curve, .mixer, .grading, .effects, .film, .halation, .grain]

    public var title: String {
        switch self {
        case .light: "Light"
        case .whiteBalance: "White Balance"
        case .color: "Color"
        case .curve: "Curve"
        case .mixer: "Color Mixer"
        case .grading: "Color Grading"
        case .effects: "Effects"
        case .detail: "Detail"
        case .optics: "Optics"
        case .film: "Film"
        case .halation: "Halation"
        case .grain: "Grain"
        case .crop: "Crop"
        case .masks: "Masks"
        case .retouch: "Retouching"
        case .background: "Background"
        }
    }

    public func isChanged(in settings: EditSettings) -> Bool { !isSame(in: settings, EditSettings()) }

    public func isSame(in one: EditSettings, _ other: EditSettings) -> Bool {
        var changed = one
        changed.take(self, from: other)
        return changed == one
    }
}

extension EditSettings {
    /// Only this group, as it is in others.
    public mutating func take(_ group: EditGroup, from other: Self) {
        switch group {
        // The switch for HDR is in Light.
        case .light: (light, hdr) = (other.light, other.hdr)
        case .whiteBalance: color.whiteBalance = other.color.whiteBalance
        case .color: (color.vibrance, color.saturation) = (other.color.vibrance, other.color.saturation)
        case .curve: curve = other.curve
        case .mixer: mixer = other.mixer
        case .grading: grading = other.grading
        case .effects: effects = other.effects
        case .detail: detail = other.detail
        case .optics: optics = other.optics
        case .film: film = other.film
        case .halation: halation = other.halation
        case .grain: grain = other.grain
        case .crop: geometry = other.geometry
        case .masks: masks = other.masks
        case .retouch: retouch = other.retouch
        case .background: cutout = other.cutout
        }
    }

    /// Where they aren't the same.
    public func differences(from other: Self) -> Set<EditGroup> { Set(EditGroup.allCases.filter { !$0.isSame(in: self, other) }) }

    /// Takes back what led from `before` to `after`, and leaves what was changed since then.
    public func undoing(from before: Self, to after: Self) -> Self {
        var result = self
        for group in after.differences(from: before) where group.isSame(in: self, after) { result.take(group, from: before) }
        return result
    }
}
