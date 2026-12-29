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

    /// What it's for, in a sentence or two.
    public var help: String {
        switch self {
        case .light: "How bright the photo is, and how its light and dark parts relate."
        case .color: "The color of the light the photo was taken in, and how strong its colors are."
        case .curve: "Lifts or lowers tones from black on the left to white on the right, for all colors together or for red, green and blue alone."
        case .mixer: "Changes one color without the others: what hue it has, how strong it is and how light."
        case .grading: "Lays a color into the shadows, the midtones and the highlights. Drag in a wheel to choose it, and under the wheel to make those tones lighter or darker."
        case .effects: "Detail, haze, and darker or lighter edges."
        case .detail: "Sharpens edges and smooths noise. Look at the photo at 100% to judge it."
        case .optics: "Corrects what the lens did: bent lines and colored edges."
        case .geometry: "What part of the photo is kept, and how it's turned."
        case .masks: "A mask changes light, color and sharpness in one part of the photo: where you paint, across a gradient, or on a subject or people the app finds."
        case .retouch: "Removes spots and small things: paint over one, and it's restored from what's around it."
        case .film: "Works out how the photo would look taken on this film, as a print or a slide: its colors, its contrast and how it treats bright light."
        case .halation: "The glow around bright lights, red on color film. Light passes through the film, comes back from behind and exposes it a second time."
        case .grain: "The crystals a film's picture is made of. Which of them develop is a matter of chance, worked out from the film's data. Best judged at 100%."
        }
    }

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
