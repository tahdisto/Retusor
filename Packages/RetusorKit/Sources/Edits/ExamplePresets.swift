import Foundation

extension Preset {
    /// Put into the person's folder the first time, and theirs from then on. All hold the whole look, so that trying one
    /// after another never mixes two.
    public static let examples: [Preset] = [
        example(1, "Soft Portrait", "For people in soft light: gentle contrast and natural skin.", "kodak-portra-400") {
            $0.film.format = .medium67; $0.film.exposure = 1; $0.film.paper = "kodak-portra-endura"
        },
        example(2, "Summer Print", "For holidays and sun: warm, as from the photo shop.", "kodak-gold-200") { $0.film.exposure = 0.5; $0.film.yellow = 3 },
        example(3, "Airy Pastel", "For weddings, snow and beaches: light and pale.", "fuji-pro-160s") {
            $0.film.format = .medium645; $0.film.exposure = 1.5; $0.film.printExposure = 0.35
        },
        example(4, "Deep Landscape", "For skies, forests and sunsets: a dark slide with deep colors. Not for faces.", "fuji-velvia-50") {
            $0.film.format = .sheet; $0.halation.baseThickness = 190; $0.film.exposure = -0.3; $0.film.separation = 75; $0.color.vibrance = 15
        },
        example(5, "Sixties Slide", "For travel and old towns: cool shadows, warm lights and darker corners.", "kodak-kodachrome-64") {
            $0.film.separation = 75; $0.color.vibrance = 15; $0.grading.highlights.hue = 45; $0.grading.highlights.saturation = 12
            $0.effects.vignetteAmount = -12; $0.effects.vignetteFeather = 80
        },
        example(6, "City Night", "For lamps and shop windows after dark: red halos and coarse grain.", "fuji-natura-1600") {
            $0.halation.antiHalation = 10; $0.halation.highlightRecovery = 4
        },
        example(7, "Classic B&W", "For everything: soft gray tones and fine grain.", "kodak-tri-x-400") { $0.film.format = .medium67 },
        example(8, "Grainy Street", "For streets and concerts: hard contrast and coarse grain.", "kodak-tri-x-400") {
            $0.film.format = .half; $0.film.push = 1; $0.film.grade = 3; $0.effects.clarity = 15; $0.effects.vignetteAmount = -15; $0.effects.vignetteFeather = 70
        },
    ]

    private static func example(_ number: UInt8, _ name: String, _ note: String, _ film: String, _ change: (inout EditSettings) -> Void) -> Preset {
        var settings = EditSettings()
        (settings.film.isOn, settings.film.film, settings.halation.isOn, settings.grain.isOn) = (true, film, true, true)
        change(&settings)
        // Always the same, to know which are missing.
        let id = UUID(uuid: (0x52, 0x45, 0x54, 0x55, 0x53, 0x4F, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, number))
        return Preset(id: id, name: name, note: note, edits: EditCopy(settings, groups: EditGroup.look))
    }
}
