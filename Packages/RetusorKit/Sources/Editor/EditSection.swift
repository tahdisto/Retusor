import Edits

/// The sections of the panel, each a group of the settings.
public enum EditSection: String, CaseIterable, Identifiable, Sendable {
    case light = "Light", color = "Color", curve = "Curve", mixer = "Color Mixer", grading = "Color Grading"
    case effects = "Effects", detail = "Detail", optics = "Optics", geometry = "Crop"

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
        }
    }

    public func isChanged(in settings: EditSettings) -> Bool {
        var plain = settings
        reset(&plain)
        return plain != settings
    }
}
