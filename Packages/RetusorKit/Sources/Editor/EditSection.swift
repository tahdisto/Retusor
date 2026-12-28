import Edits

/// The sections of the panel, each a group of the settings.
public enum EditSection: String, CaseIterable, Identifiable, Sendable {
    case light = "Light", color = "Color", curve = "Curve", mixer = "Color Mixer", grading = "Color Grading"
    case effects = "Effects", detail = "Detail", optics = "Optics", geometry = "Crop", masks = "Masks", retouch = "Retouch"
    case film = "Film", halation = "Halation", grain = "Grain"

    /// The ones on the Edit tab, and on the Film tab.
    public static let edit: [Self] = [.light, .color, .curve, .mixer, .grading, .effects, .detail, .optics]
    public static let onFilm: [Self] = [.film, .halation, .grain]

    public var id: Self { self }
    public var title: String { rawValue }

    public func reset(_ settings: inout EditSettings) {
        switch self {
        case .light:
            settings.light = .init()
            // Its switch is in this section.
            settings.hdr = nil
        case .color: settings.color = .init()
        case .curve: settings.curve = .init()
        case .mixer: settings.mixer = .init()
        case .grading: settings.grading = .init()
        case .effects: settings.effects = .init()
        case .detail: settings.detail = .init()
        case .optics: settings.optics = .init()
        case .geometry: settings.geometry = .init()
        case .masks: settings.masks = .init()
        case .retouch: settings.retouch = .init()
        case .film:
            let format = settings.film.format
            settings.film = .init()
            // Halation and grain go by the format as well.
            if settings.halation.isOn || settings.grain.isOn {
                settings.film.format = format
            } else if settings.halation.baseThickness == format.baseThickness {
                settings.halation.baseThickness = settings.film.format.baseThickness
            }
        case .halation:
            settings.halation = .init()
            settings.halation.baseThickness = settings.film.format.baseThickness
        case .grain: settings.grain = .init()
        }
    }

    public func isChanged(in settings: EditSettings) -> Bool {
        var plain = settings
        reset(&plain)
        return plain != settings
    }
}
