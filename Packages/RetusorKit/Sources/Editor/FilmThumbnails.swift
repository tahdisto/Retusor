import CoreGraphics
import Edits
import Film
import Observation

/// The open photo on every film.
@MainActor public final class FilmThumbnails {
    /// The long side, in pixels.
    public static let side = 160

    private let pictures: LookThumbnails<String>
    var drawn: Int { pictures.drawn }

    public init(delay: Duration = .milliseconds(300)) { pictures = LookThumbnails(delay: delay) }

    /// Nil until it's drawn.
    public subscript(id: String) -> CGImage? { pictures[id] }

    /// To be called whenever the photo or its settings may have changed, while the films are on screen.
    public func update(from model: EditorModel) {
        pictures.update(from: model) {
            var settings = model.settings
            // The film is what differs, and grain and halos are too small to see.
            (settings.halation, settings.grain) = (HalationSettings(), GrainSettings())
            (settings.film.isOn, settings.film.format) = (true, .small)
            let push = settings.film.push
            return FilmCatalog.shared.films.map { film in
                settings.film.film = film.id
                // As it would be if it was chosen.
                settings.film.push = min(push, EditorModel.pushRange(film).upperBound)
                return (film.id, settings)
            }
        }
    }

    /// The films are out of sight.
    public func stop() { pictures.stop() }

    func settle() async { await pictures.settle() }
}
