import Edits
import Film

/// Film, halation and grain, which are switched on and chosen rather than only moved.
extension EditorModel {
    /// Whether the photo is shown on a film this version has.
    public var isOnFilm: Bool { value(\.film.isOn) && film != nil }

    /// The chosen one, whether it's on or not.
    public var film: FilmProfile? { FilmCatalog.shared.film(value(\.film.film)) }
    /// What it can be printed on.
    public var papers: [FilmProfile] { film.map(FilmCatalog.shared.papers) ?? [] }
    /// Nil for a slide on a light table.
    public var paper: FilmProfile? { film.flatMap { FilmCatalog.shared.paper(value(\.film.paper), for: $0) } }

    /// Stops a film can be pushed or pulled. Color films don't stand as much.
    public var pushRange: ClosedRange<Double> { Self.pushRange(film) }
    private static func pushRange(_ film: FilmProfile?) -> ClosedRange<Double> { -1...(film?.group == .bw ? 3 : 2) }

    /// Something to know about how the film is worked out.
    public var filmNote: String? {
        guard let film, !film.isMeasured(push: value(\.film.push)) else { return nil }
        let most = Int(film.curves[film.curves.count - 1].at)
        return most > 0 ? "This film was measured pushed by up to \(most) stops. Here its look is worked out from that."
            : "Nobody measured this film at this push, so its look is worked out from films that were."
    }

    public func choose(film id: String) {
        guard let film = FilmCatalog.shared.film(id) else { return }
        change { settings in
            settings.film.isOn = true
            settings.film.film = id
            settings.film.push = min(settings.film.push, Self.pushRange(film).upperBound)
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
