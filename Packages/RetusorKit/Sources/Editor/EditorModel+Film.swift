import Edits
import Film

/// Film, halation and grain, which are switched on and chosen rather than only moved.
extension EditorModel {
    /// Whether the photo is shown on a film this version has.
    public var isOnFilm: Bool { FilmCatalog.shared.film(for: value(\.film)) != nil }

    /// The chosen one, whether it's on or not.
    public var film: FilmProfile? { FilmCatalog.shared.film(value(\.film.film)) }
    /// What it can be printed on.
    public var papers: [FilmProfile] { film.map(FilmCatalog.shared.papers) ?? [] }
    /// Nil for a slide on a light table.
    public var paper: FilmProfile? { film.flatMap { FilmCatalog.shared.paper(for: value(\.film), film: $0) } }

    /// Something to know about how the film is worked out.
    public var filmNote: String? {
        guard let film, !film.isMeasured(push: value(\.film.push)) else { return nil }
        return "Nobody measured this film pushed or pulled, so its look is worked out from films that were."
    }

    public func choose(film id: String) {
        guard let film = FilmCatalog.shared.film(id) else { return }
        change { settings in
            settings.film.isOn = true
            settings.film.film = id
            if !FilmCatalog.shared.papers(for: film).contains(where: { $0.id == settings.film.paper }) { settings.film.paper = nil }
        }
    }

    /// The base is as thick as such film usually has it, unless the person chose otherwise.
    public func choose(format: FilmFormat) {
        change { settings in
            if settings.halation.baseThickness == settings.film.format.baseThickness { settings.halation.baseThickness = format.baseThickness }
            settings.film.format = format
        }
    }

    public func isOn(_ section: EditSection) -> Bool { Self.switches[section].map { value($0) } ?? true }

    public func setOn(_ section: EditSection, _ isOn: Bool) {
        guard let path = Self.switches[section] else { return }
        change { $0[keyPath: path] = isOn }
    }

    // Key paths written in code hold nothing that changes.
    private nonisolated(unsafe) static let switches: [EditSection: WritableKeyPath<EditSettings, Bool>] = [.film: \.film.isOn, .halation: \.halation.isOn, .grain: \.grain.isOn]
}
