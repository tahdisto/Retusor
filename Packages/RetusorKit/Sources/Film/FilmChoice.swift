import Edits

public extension FilmCatalog {
    /// The film a photo is really shown on: nil when it's off, or when this version doesn't have it.
    func film(for settings: FilmSettings) -> FilmProfile? { settings.isOn ? film(settings.film) : nil }

    /// Nil for a slide on a light table. A paper that doesn't go with the film is passed over.
    func paper(for settings: FilmSettings, film: FilmProfile) -> FilmProfile? {
        papers(for: film).first { $0.id == settings.paper } ?? defaultPaper(for: film)
    }
}

public extension FilmFormat {
    /// How large a micrometer of the film is in pixels of a photo whose whole frame is `longSide` pixels long.
    func pixelsPerMicrometer(longSide pixels: Double) -> Double { pixels / (longSide * 1000) }
}
